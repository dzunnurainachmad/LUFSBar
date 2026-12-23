import Foundation
import XCTest
@testable import LUFSBarCore

final class LUFSProcessorTests: XCTestCase {
    private func makeSine(frequency: Double, amplitude: Double, sampleRate: Double, durationSeconds: Double, phase: Double = 0.0) -> [Float] {
        let count = Int((sampleRate * durationSeconds).rounded())
        var samples = [Float](repeating: 0, count: count)
        let omega = 2.0 * Double.pi * frequency / sampleRate
        for i in 0..<count {
            samples[i] = Float(amplitude * sin(omega * Double(i) + phase))
        }
        return samples
    }

    func testSilenceReturnsNegativeInfinity() {
        let processor = LUFSProcessor(sampleRate: 48_000, channelCount: 2)
        let silence = [Float](repeating: 0, count: 48_000 * 4)
        let snap = processor.process(channels: [silence, silence])

        XCTAssertEqual(snap.momentaryLUFS, -.infinity)
        XCTAssertEqual(snap.shortTermLUFS, -.infinity)
        XCTAssertEqual(snap.integratedLUFS, -.infinity)
        XCTAssertEqual(snap.truePeakDBTP, -.infinity)
        XCTAssertEqual(snap.loudnessRangeLU, 0.0)
    }

    func testStereo1kHzSineCalibration() {
        // ITU-R BS.1770-4 reference:
        // Stereo 997 Hz / 1 kHz sine with peak -20 dBFS (amplitude = 0.1) has RMS -23.01 dBFS/ch.
        // Sum of 2 channels = -20.00 dBFS; K-weighting at 1 kHz adds ~+0.691 dB which cancels -0.691.
        // Expected loudness: ~ -20.0 LUFS (within +/- 0.15 LU).
        let fs = 48_000.0
        let amp = pow(10.0, -20.0 / 20.0) // 0.1
        let ch = makeSine(frequency: 997.0, amplitude: amp, sampleRate: fs, durationSeconds: 4.0)

        let processor = LUFSProcessor(sampleRate: fs, channelCount: 2)
        let snap = processor.process(channels: [ch, ch])

        XCTAssertEqual(snap.momentaryLUFS, -20.0, accuracy: 0.15)
        XCTAssertEqual(snap.shortTermLUFS, -20.0, accuracy: 0.15)
        XCTAssertEqual(snap.integratedLUFS, -20.0, accuracy: 0.15)
        XCTAssertEqual(snap.maxTruePeakDBTP, -20.0, accuracy: 0.15)
    }

    func testMono1kHzFullScaleSineCalibration() {
        // Mono 1 kHz sine at 0 dBFS peak (amplitude = 1.0) -> expected ~ -3.01 LUFS
        let fs = 44_100.0
        let ch = makeSine(frequency: 1000.0, amplitude: 1.0, sampleRate: fs, durationSeconds: 3.5)

        let processor = LUFSProcessor(sampleRate: fs, channelCount: 1)
        let snap = processor.process(channels: [ch])

        XCTAssertEqual(snap.momentaryLUFS, -3.01, accuracy: 0.15)
        XCTAssertEqual(snap.shortTermLUFS, -3.01, accuracy: 0.15)
        XCTAssertEqual(snap.integratedLUFS, -3.01, accuracy: 0.15)
    }

    func testTruePeakDetectsInterSamplePeak() {
        // Fs/4 sine wave sampled at 45° phase offset:
        // Discrete sample peaks are sin(45°) = 0.7071 (-3.01 dBFS),
        // while the true continuous analog peak is 1.0000 (0.00 dBTP)!
        let fs = 48_000.0
        let sine = makeSine(frequency: fs / 4.0, amplitude: 1.0, sampleRate: fs, durationSeconds: 0.1, phase: .pi / 4.0)

        let sampleMax = Double(sine.map { abs($0) }.max() ?? 0)
        XCTAssertEqual(20.0 * log10(sampleMax), -3.01, accuracy: 0.05)

        var detector = TruePeakDetector()
        var maxTP = 0.0
        for s in sine {
            maxTP = max(maxTP, detector.process(Double(s)))
        }
        let tpDB = 20.0 * log10(maxTP)
        XCTAssertEqual(tpDB, 0.0, accuracy: 0.15)
    }

    func testRelativeGatingIgnoresVeryQuietPassages() {
        // 2 seconds at -14 LUFS followed by 2 seconds at -40 LUFS (26 LU quieter -> excluded by -10 LU relative gate)
        let fs = 48_000.0
        let loudAmp = pow(10.0, -14.0 / 20.0)
        let quietAmp = pow(10.0, -40.0 / 20.0)

        let loud = makeSine(frequency: 1000.0, amplitude: loudAmp, sampleRate: fs, durationSeconds: 2.0)
        let quiet = makeSine(frequency: 1000.0, amplitude: quietAmp, sampleRate: fs, durationSeconds: 2.0)
        let combined = loud + quiet

        let processor = LUFSProcessor(sampleRate: fs, channelCount: 2)
        let snap = processor.process(channels: [combined, combined])

        // Integrated loudness should stay close to -14 LUFS because the -40 LUFS section is gated out
        XCTAssertEqual(snap.integratedLUFS, -14.0, accuracy: 0.5)
    }

    func testLoudnessRangeTracksDynamicVariation() {
        // Alternate 4 seconds at -12 LUFS and 4 seconds at -24 LUFS -> LRA should be substantial (~10-12 LU)
        let fs = 48_000.0
        let loudAmp = pow(10.0, -12.0 / 20.0)
        let softAmp = pow(10.0, -24.0 / 20.0)

        let loud = makeSine(frequency: 1000.0, amplitude: loudAmp, sampleRate: fs, durationSeconds: 4.0)
        let soft = makeSine(frequency: 1000.0, amplitude: softAmp, sampleRate: fs, durationSeconds: 4.0)
        let combined = loud + soft + loud + soft

        let processor = LUFSProcessor(sampleRate: fs, channelCount: 2)
        let snap = processor.process(channels: [combined, combined])

        XCTAssertGreaterThan(snap.loudnessRangeLU, 6.0)
        XCTAssertLessThan(snap.loudnessRangeLU, 14.0)
    }

    func testInterleavedMatchesPlanarProcessing() {
        let fs = 48_000.0
        let left = makeSine(frequency: 1000.0, amplitude: 0.25, sampleRate: fs, durationSeconds: 2.0)
        let right = makeSine(frequency: 500.0, amplitude: 0.15, sampleRate: fs, durationSeconds: 2.0)

        let procPlanar = LUFSProcessor(sampleRate: fs, channelCount: 2)
        let snapPlanar = procPlanar.process(channels: [left, right])

        var interleaved = [Float](repeating: 0, count: left.count * 2)
        for i in 0..<left.count {
            interleaved[i * 2] = left[i]
            interleaved[i * 2 + 1] = right[i]
        }

        let procInterleaved = LUFSProcessor(sampleRate: fs, channelCount: 2)
        interleaved.withUnsafeBufferPointer { buf in
            procInterleaved.processInterleaved(buf.baseAddress!, frameCount: left.count, strideChannels: 2)
        }
        let snapInterleaved = procInterleaved.snapshot()

        XCTAssertEqual(snapPlanar.momentaryLUFS, snapInterleaved.momentaryLUFS, accuracy: 0.001)
        XCTAssertEqual(snapPlanar.integratedLUFS, snapInterleaved.integratedLUFS, accuracy: 0.001)
        XCTAssertEqual(snapPlanar.maxTruePeakDBTP, snapInterleaved.maxTruePeakDBTP, accuracy: 0.001)
    }

    func testResetClearsState() {
        let fs = 48_000.0
        let tone = makeSine(frequency: 1000.0, amplitude: 0.5, sampleRate: fs, durationSeconds: 1.5)
        let processor = LUFSProcessor(sampleRate: fs, channelCount: 2)
        let before = processor.process(channels: [tone, tone])
        XCTAssertTrue(before.integratedLUFS.isFinite)

        processor.reset()
        let after = processor.snapshot()
        XCTAssertEqual(after, .silent)
    }
}
