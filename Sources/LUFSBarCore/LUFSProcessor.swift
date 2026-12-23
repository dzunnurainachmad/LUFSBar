import Foundation

/// Fixed-memory histogram for constant-space ITU-R BS.1770-4 integrated gating
/// and EBU Tech 3342 Loudness Range (LRA) computation, safe for 24/7 menu-bar operation.
private struct GatedLoudnessHistogram {
    private let minLUFS: Double = -70.0
    private let maxLUFS: Double = 12.0
    private let resolution: Double = 0.05 // 0.05 LU per bin -> 1640 bins
    private let binCount: Int

    private var counts: [UInt64]
    private var linearPowerSums: [Double]
    private var totalCount: UInt64 = 0
    private var totalPowerSum: Double = 0.0

    init() {
        let n = Int(((12.0 - (-70.0)) / 0.05).rounded()) + 1
        self.binCount = n
        self.counts = [UInt64](repeating: 0, count: n)
        self.linearPowerSums = [Double](repeating: 0.0, count: n)
    }

    mutating func addBlock(linearPower: Double, loudnessLUFS: Double) {
        guard loudnessLUFS > minLUFS, linearPower > 0, linearPower.isFinite else { return }
        let idx = binIndex(for: loudnessLUFS)
        counts[idx] &+= 1
        linearPowerSums[idx] += linearPower
        totalCount &+= 1
        totalPowerSum += linearPower
    }

    func integratedLUFS(relativeGateOffsetLU: Double = -10.0) -> Double {
        guard totalCount > 0, totalPowerSum > 0 else { return -.infinity }

        let absMeanPower = totalPowerSum / Double(totalCount)
        let absLoudness = -0.691 + 10.0 * log10(absMeanPower)
        let relThreshold = absLoudness + relativeGateOffsetLU

        let startBin = binIndex(for: relThreshold)
        var gatedCount: UInt64 = 0
        var gatedPowerSum = 0.0

        for i in startBin..<binCount {
            if counts[i] == 0 { continue }
            let binCenter = lufsForBin(i)
            if binCenter > relThreshold {
                gatedCount &+= counts[i]
                gatedPowerSum += linearPowerSums[i]
            }
        }

        guard gatedCount > 0, gatedPowerSum > 0 else { return -.infinity }
        let relMeanPower = gatedPowerSum / Double(gatedCount)
        return -0.691 + 10.0 * log10(relMeanPower)
    }

    /// EBU Tech 3342 Loudness Range (LRA): difference between 95th and 10th percentile
    /// of short-term loudness blocks above -70 LUFS and above (ungated mean - 20 LU).
    func loudnessRangeLU() -> Double {
        guard totalCount >= 2, totalPowerSum > 0 else { return 0.0 }

        let absMeanPower = totalPowerSum / Double(totalCount)
        let absLoudness = -0.691 + 10.0 * log10(absMeanPower)
        let relThreshold = absLoudness - 20.0

        let startBin = binIndex(for: relThreshold)
        var gatedTotal: UInt64 = 0
        for i in startBin..<binCount {
            if counts[i] > 0 && lufsForBin(i) > relThreshold {
                gatedTotal &+= counts[i]
            }
        }
        guard gatedTotal >= 2 else { return 0.0 }

        let lowTarget = Double(gatedTotal) * 0.10
        let highTarget = Double(gatedTotal) * 0.95

        var cumulative: Double = 0.0
        var p10: Double?
        var p95: Double?

        for i in startBin..<binCount {
            let c = counts[i]
            if c == 0 { continue }
            let val = lufsForBin(i)
            if val <= relThreshold { continue }

            cumulative += Double(c)
            if p10 == nil && cumulative >= lowTarget {
                p10 = val
            }
            if p95 == nil && cumulative >= highTarget {
                p95 = val
                break
            }
        }

        guard let low = p10, let high = p95 else { return 0.0 }
        return max(0.0, high - low)
    }

    mutating func reset() {
        for i in 0..<binCount {
            counts[i] = 0
            linearPowerSums[i] = 0.0
        }
        totalCount = 0
        totalPowerSum = 0.0
    }

    @inline(__always)
    private func binIndex(for lufs: Double) -> Int {
        let clamped = min(maxLUFS, max(minLUFS, lufs))
        let idx = Int(((clamped - minLUFS) / resolution).rounded(.down))
        return min(binCount - 1, max(0, idx))
    }

    @inline(__always)
    private func lufsForBin(_ index: Int) -> Double {
        minLUFS + (Double(index) + 0.5) * resolution
    }
}

/// Real-time ITU-R BS.1770-4 / EBU R128 loudness & True Peak processor.
/// Zero heap allocations during `processInterleaved` / `processPlanar` calls so it is
/// safe to execute directly inside a CoreAudio IOProc callback.
public final class LUFSProcessor {
    public let sampleRate: Double
    public let channelCount: Int

    private var filters: [KWeightingFilter]
    private var truePeakDetectors: [TruePeakDetector]
    private let channelWeights: [Double]

    // 100 ms hop sub-block state
    private let hopSamples: Int
    private var hopAccum: [Double]
    private var hopSampleCounter: Int = 0

    // Ring buffer of the last 30 sub-blocks (30 x 100 ms = 3.0 s)
    // Last 4 sub-blocks = 400 ms (Momentary), all 30 = 3.0 s (Short-Term)
    private let maxSubBlocks = 30
    private var subBlockMeans: [[Double]]
    private var subBlockWriteIndex: Int = 0
    private var subBlockCount: Int = 0

    // Constant-space histograms for Integrated (I) and Loudness Range (LRA)
    private var integratedHistogram = GatedLoudnessHistogram()
    private var lraHistogram = GatedLoudnessHistogram()

    // Cached current measurements
    private var momentaryLUFS: Double = -.infinity
    private var shortTermLUFS: Double = -.infinity
    private var integratedLUFS: Double = -.infinity
    private var loudnessRangeLU: Double = 0.0

    private var maxMomentaryLUFS: Double = -.infinity
    private var maxShortTermLUFS: Double = -.infinity
    private var maxTruePeakLinear: Double = 0.0

    // Instantaneous per-block peaks with smooth decay for UI meters
    private var currentTruePeakLinear: Double = 0.0
    private var leftPeakLinear: Double = 0.0
    private var rightPeakLinear: Double = 0.0
    private let peakDecayPerSecond: Double = 0.12 // ~18 dB/s release

    public init(sampleRate: Double, channelCount: Int) {
        let clampedRate = max(8000.0, sampleRate)
        let clampedChannels = max(1, min(8, channelCount))

        self.sampleRate = clampedRate
        self.channelCount = clampedChannels
        self.filters = (0..<clampedChannels).map { _ in KWeightingFilter(sampleRate: clampedRate) }
        self.truePeakDetectors = (0..<clampedChannels).map { _ in TruePeakDetector() }

        // ITU-R BS.1770-4 channel weighting (L, R, C = 1.0; LFE = 0.0; Ls, Rs = 1.41)
        if clampedChannels == 6 {
            self.channelWeights = [1.0, 1.0, 1.0, 0.0, 1.4125375446, 1.4125375446]
        } else {
            self.channelWeights = [Double](repeating: 1.0, count: clampedChannels)
        }

        self.hopSamples = max(1, Int((clampedRate * 0.1).rounded()))
        self.hopAccum = [Double](repeating: 0.0, count: clampedChannels)
        self.subBlockMeans = [[Double]](
            repeating: [Double](repeating: 0.0, count: clampedChannels),
            count: 30
        )
    }

    /// Processes interleaved Float32 samples (e.g., L, R, L, R, ...) without heap allocations.
    public func processInterleaved(_ samples: UnsafePointer<Float>, frameCount: Int, strideChannels: Int) {
        guard frameCount > 0, strideChannels > 0 else { return }
        let ch = min(strideChannels, channelCount)
        let decay = pow(peakDecayPerSecond, Double(frameCount) / sampleRate)

        var blockMaxTP = 0.0
        var blockLeftPeak = 0.0
        var blockRightPeak = 0.0

        // Fast stereo path: hoist structs into local registers to avoid per-sample array exclusivity checks
        if ch == 2 && strideChannels == 2 {
            var f0 = filters[0]
            var f1 = filters[1]
            var tp0 = truePeakDetectors[0]
            var tp1 = truePeakDetectors[1]
            var acc0 = hopAccum[0]
            var acc1 = hopAccum[1]
            var counter = hopSampleCounter
            let limit = hopSamples

            for frame in 0..<frameCount {
                let base = frame &* 2
                let r0 = Double(samples[base])
                let r1 = Double(samples[base &+ 1])

                let a0 = abs(r0)
                let a1 = abs(r1)
                if a0 > blockLeftPeak { blockLeftPeak = a0 }
                if a1 > blockRightPeak { blockRightPeak = a1 }

                let p0 = tp0.process(r0)
                let p1 = tp1.process(r1)
                if p0 > blockMaxTP { blockMaxTP = p0 }
                if p1 > blockMaxTP { blockMaxTP = p1 }

                let w0 = f0.process(r0)
                let w1 = f1.process(r1)
                acc0 += w0 * w0
                acc1 += w1 * w1

                counter &+= 1
                if counter >= limit {
                    hopAccum[0] = acc0
                    hopAccum[1] = acc1
                    hopSampleCounter = counter
                    commitHopBlock(activeChannels: 2)
                    acc0 = 0.0
                    acc1 = 0.0
                    counter = 0
                }
            }

            filters[0] = f0
            filters[1] = f1
            truePeakDetectors[0] = tp0
            truePeakDetectors[1] = tp1
            hopAccum[0] = acc0
            hopAccum[1] = acc1
            hopSampleCounter = counter

            updatePeaks(
                blockTruePeak: blockMaxTP,
                blockLeft: blockLeftPeak,
                blockRight: blockRightPeak,
                decay: decay
            )
            return
        }

        for frame in 0..<frameCount {
            let base = frame * strideChannels
            for c in 0..<ch {
                let raw = Double(samples[base + c])
                let absRaw = abs(raw)
                if c == 0 && absRaw > blockLeftPeak { blockLeftPeak = absRaw }
                if c == 1 && absRaw > blockRightPeak { blockRightPeak = absRaw }
                if ch == 1 && absRaw > blockRightPeak { blockRightPeak = absRaw }

                let tp = truePeakDetectors[c].process(raw)
                if tp > blockMaxTP { blockMaxTP = tp }

                let weighted = filters[c].process(raw)
                hopAccum[c] += weighted * weighted
            }

            hopSampleCounter += 1
            if hopSampleCounter >= hopSamples {
                commitHopBlock(activeChannels: ch)
            }
        }

        updatePeaks(
            blockTruePeak: blockMaxTP,
            blockLeft: blockLeftPeak,
            blockRight: blockRightPeak,
            decay: decay
        )
    }

    /// Processes non-interleaved (planar) Float32 buffers without heap allocations.
    public func processPlanar(_ channelPointers: UnsafePointer<UnsafeMutablePointer<Float>>, channelCount inputChannels: Int, frameCount: Int) {
        guard frameCount > 0, inputChannels > 0 else { return }
        let ch = min(inputChannels, channelCount)
        let decay = pow(peakDecayPerSecond, Double(frameCount) / sampleRate)

        var blockMaxTP = 0.0
        var blockLeftPeak = 0.0
        var blockRightPeak = 0.0

        for frame in 0..<frameCount {
            for c in 0..<ch {
                let raw = Double(channelPointers[c][frame])
                let absRaw = abs(raw)
                if c == 0 && absRaw > blockLeftPeak { blockLeftPeak = absRaw }
                if c == 1 && absRaw > blockRightPeak { blockRightPeak = absRaw }
                if ch == 1 && absRaw > blockRightPeak { blockRightPeak = absRaw }

                let tp = truePeakDetectors[c].process(raw)
                if tp > blockMaxTP { blockMaxTP = tp }

                let weighted = filters[c].process(raw)
                hopAccum[c] += weighted * weighted
            }

            hopSampleCounter += 1
            if hopSampleCounter >= hopSamples {
                commitHopBlock(activeChannels: ch)
            }
        }

        updatePeaks(
            blockTruePeak: blockMaxTP,
            blockLeft: blockLeftPeak,
            blockRight: blockRightPeak,
            decay: decay
        )
    }

    /// Convenience method for Swift arrays (useful for unit tests and offline processing).
    public func process(channels: [[Float]]) -> LoudnessSnapshot {
        guard let first = channels.first, !first.isEmpty else { return snapshot() }
        let frames = first.count
        let ch = min(channels.count, channelCount)
        let decay = pow(peakDecayPerSecond, Double(frames) / sampleRate)

        var blockMaxTP = 0.0
        var blockLeftPeak = 0.0
        var blockRightPeak = 0.0

        for frame in 0..<frames {
            for c in 0..<ch {
                let raw = Double(channels[c][frame])
                let absRaw = abs(raw)
                if c == 0 && absRaw > blockLeftPeak { blockLeftPeak = absRaw }
                if c == 1 && absRaw > blockRightPeak { blockRightPeak = absRaw }
                if ch == 1 && absRaw > blockRightPeak { blockRightPeak = absRaw }

                let tp = truePeakDetectors[c].process(raw)
                if tp > blockMaxTP { blockMaxTP = tp }

                let weighted = filters[c].process(raw)
                hopAccum[c] += weighted * weighted
            }

            hopSampleCounter += 1
            if hopSampleCounter >= hopSamples {
                commitHopBlock(activeChannels: ch)
            }
        }

        updatePeaks(
            blockTruePeak: blockMaxTP,
            blockLeft: blockLeftPeak,
            blockRight: blockRightPeak,
            decay: decay
        )
        return snapshot()
    }

    public func snapshot() -> LoudnessSnapshot {
        LoudnessSnapshot(
            momentaryLUFS: momentaryLUFS,
            shortTermLUFS: shortTermLUFS,
            integratedLUFS: integratedLUFS,
            loudnessRangeLU: loudnessRangeLU,
            truePeakDBTP: Self.linearToDB(currentTruePeakLinear),
            maxTruePeakDBTP: Self.linearToDB(maxTruePeakLinear),
            maxMomentaryLUFS: maxMomentaryLUFS,
            maxShortTermLUFS: maxShortTermLUFS,
            leftPeakDBFS: Self.linearToDB(leftPeakLinear),
            rightPeakDBFS: Self.linearToDB(rightPeakLinear)
        )
    }

    public func reset() {
        for c in 0..<channelCount {
            filters[c].reset()
            truePeakDetectors[c].reset()
            hopAccum[c] = 0.0
        }
        hopSampleCounter = 0

        for b in 0..<maxSubBlocks {
            for c in 0..<channelCount {
                subBlockMeans[b][c] = 0.0
            }
        }
        subBlockWriteIndex = 0
        subBlockCount = 0

        integratedHistogram.reset()
        lraHistogram.reset()

        momentaryLUFS = -.infinity
        shortTermLUFS = -.infinity
        integratedLUFS = -.infinity
        loudnessRangeLU = 0.0
        maxMomentaryLUFS = -.infinity
        maxShortTermLUFS = -.infinity
        maxTruePeakLinear = 0.0
        currentTruePeakLinear = 0.0
        leftPeakLinear = 0.0
        rightPeakLinear = 0.0
    }

    // MARK: - Internal DSP

    private func commitHopBlock(activeChannels ch: Int) {
        let invHop = 1.0 / Double(hopSamples)
        for c in 0..<ch {
            subBlockMeans[subBlockWriteIndex][c] = hopAccum[c] * invHop
            hopAccum[c] = 0.0
        }
        for c in ch..<channelCount {
            subBlockMeans[subBlockWriteIndex][c] = 0.0
            hopAccum[c] = 0.0
        }
        hopSampleCounter = 0

        subBlockWriteIndex = (subBlockWriteIndex + 1) % maxSubBlocks
        if subBlockCount < maxSubBlocks {
            subBlockCount += 1
        }

        // Momentary (400 ms = 4 x 100 ms sub-blocks)
        if subBlockCount >= 4 {
            let power400 = weightedMeanPower(lastSubBlocks: 4, activeChannels: ch)
            let mLUFS = Self.powerToLUFS(power400)
            momentaryLUFS = mLUFS
            if mLUFS.isFinite && mLUFS > maxMomentaryLUFS {
                maxMomentaryLUFS = mLUFS
            }
            if mLUFS > -70.0 {
                integratedHistogram.addBlock(linearPower: power400, loudnessLUFS: mLUFS)
                integratedLUFS = integratedHistogram.integratedLUFS(relativeGateOffsetLU: -10.0)
            }
        } else {
            let powerPartial = weightedMeanPower(lastSubBlocks: subBlockCount, activeChannels: ch)
            momentaryLUFS = Self.powerToLUFS(powerPartial)
        }

        // Short-Term (3.0 s = 30 x 100 ms sub-blocks)
        if subBlockCount >= maxSubBlocks {
            let power3s = weightedMeanPower(lastSubBlocks: maxSubBlocks, activeChannels: ch)
            let sLUFS = Self.powerToLUFS(power3s)
            shortTermLUFS = sLUFS
            if sLUFS.isFinite && sLUFS > maxShortTermLUFS {
                maxShortTermLUFS = sLUFS
            }
            if sLUFS > -70.0 {
                lraHistogram.addBlock(linearPower: power3s, loudnessLUFS: sLUFS)
                loudnessRangeLU = lraHistogram.loudnessRangeLU()
            }
        } else {
            let powerPartial = weightedMeanPower(lastSubBlocks: subBlockCount, activeChannels: ch)
            shortTermLUFS = Self.powerToLUFS(powerPartial)
        }
    }

    @inline(__always)
    private func weightedMeanPower(lastSubBlocks count: Int, activeChannels ch: Int) -> Double {
        guard count > 0 else { return 0.0 }
        var totalWeightedPower = 0.0
        let invCount = 1.0 / Double(count)

        for c in 0..<ch {
            let weight = channelWeights[c]
            if weight == 0.0 { continue }
            var channelSum = 0.0
            for offset in 1...count {
                var idx = subBlockWriteIndex - offset
                if idx < 0 { idx += maxSubBlocks }
                channelSum += subBlockMeans[idx][c]
            }
            totalWeightedPower += weight * (channelSum * invCount)
        }
        return totalWeightedPower
    }

    @inline(__always)
    private func updatePeaks(blockTruePeak: Double, blockLeft: Double, blockRight: Double, decay: Double) {
        currentTruePeakLinear = max(blockTruePeak, currentTruePeakLinear * decay)
        if blockTruePeak > maxTruePeakLinear {
            maxTruePeakLinear = blockTruePeak
        }
        leftPeakLinear = max(blockLeft, leftPeakLinear * decay)
        rightPeakLinear = max(blockRight, rightPeakLinear * decay)
    }

    @inline(__always)
    private static func powerToLUFS(_ linearPower: Double) -> Double {
        guard linearPower > 1e-12 else { return -.infinity }
        return -0.691 + 10.0 * log10(linearPower)
    }

    @inline(__always)
    private static func linearToDB(_ amplitude: Double) -> Double {
        guard amplitude > 1e-6 else { return -.infinity }
        return 20.0 * log10(amplitude)
    }
}
