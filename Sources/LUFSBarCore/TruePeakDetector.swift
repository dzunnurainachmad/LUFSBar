import Foundation

/// 4x oversampling polyphase FIR True Peak detector following ITU-R BS.1770-4 Annex 2.
/// Uses an inline fixed 12-tap delay line (zero heap indirection, zero array bounds checks)
/// with 4-phase Kaiser-windowed sinc interpolation normalized to exact unity DC gain.
public struct TruePeakDetector: Sendable {
    private static let phaseTable: (
        (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double),
        (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double),
        (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double),
        (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)
    ) = {
        let oversampling = 4
        let tapsPerPhase = 12
        let totalTaps = oversampling * tapsPerPhase
        let half = Double(totalTaps - 1) / 2.0
        let beta = 6.5

        func besselI0(_ x: Double) -> Double {
            var sum = 1.0
            var term = 1.0
            let halfX = x * 0.5
            for k in 1...25 {
                term *= (halfX / Double(k)) * (halfX / Double(k))
                sum += term
                if term < 1e-15 * sum { break }
            }
            return sum
        }

        let denom = besselI0(beta)
        var prototype = [Double](repeating: 0.0, count: totalTaps)

        for n in 0..<totalTaps {
            let t = (Double(n) - half) / Double(oversampling)
            let sincVal: Double
            if abs(t) < 1e-12 {
                sincVal = 1.0
            } else {
                let piT = Double.pi * t
                sincVal = sin(piT) / piT
            }
            let ratio = (2.0 * Double(n) / Double(totalTaps - 1)) - 1.0
            let window = besselI0(beta * sqrt(max(0.0, 1.0 - ratio * ratio))) / denom
            prototype[n] = sincVal * window
        }

        var phases = [[Double]](repeating: [Double](repeating: 0.0, count: tapsPerPhase), count: oversampling)
        for p in 0..<oversampling {
            var sum = 0.0
            for k in 0..<tapsPerPhase {
                let val = prototype[k * oversampling + p]
                phases[p][k] = val
                sum += val
            }
            if abs(sum) > 1e-12 {
                for k in 0..<tapsPerPhase {
                    phases[p][k] /= sum
                }
            }
        }

        func toTuple(_ a: [Double]) -> (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double) {
            (a[0], a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9], a[10], a[11])
        }

        return (toTuple(phases[0]), toTuple(phases[1]), toTuple(phases[2]), toTuple(phases[3]))
    }()

    // Inline shift-register delay line (x0 = newest sample, x11 = oldest sample)
    private var x0: Double = 0, x1: Double = 0, x2: Double = 0, x3: Double = 0
    private var x4: Double = 0, x5: Double = 0, x6: Double = 0, x7: Double = 0
    private var x8: Double = 0, x9: Double = 0, x10: Double = 0, x11: Double = 0

    // Cached phase tuples per instance (avoids global static init checks inside hot loop)
    private let p0: (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)
    private let p1: (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)
    private let p2: (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)
    private let p3: (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)

    public init() {
        let tbl = Self.phaseTable
        self.p0 = tbl.0
        self.p1 = tbl.1
        self.p2 = tbl.2
        self.p3 = tbl.3
    }

    @inline(__always)
    public mutating func process(_ sample: Double) -> Double {
        x11 = x10; x10 = x9; x9 = x8; x8 = x7
        x7 = x6; x6 = x5; x5 = x4; x4 = x3
        x3 = x2; x2 = x1; x1 = x0; x0 = sample

        // Fast skip when entire delay line is silent
        if x0 == 0 && x1 == 0 && x2 == 0 && x3 == 0 && x4 == 0 && x5 == 0 &&
           x6 == 0 && x7 == 0 && x8 == 0 && x9 == 0 && x10 == 0 && x11 == 0 {
            return 0.0
        }

        var maxAbs = abs(sample)

        let s0 = abs(
            x0 * p0.0 + x1 * p0.1 + x2 * p0.2 + x3 * p0.3 +
            x4 * p0.4 + x5 * p0.5 + x6 * p0.6 + x7 * p0.7 +
            x8 * p0.8 + x9 * p0.9 + x10 * p0.10 + x11 * p0.11
        )
        let s1 = abs(
            x0 * p1.0 + x1 * p1.1 + x2 * p1.2 + x3 * p1.3 +
            x4 * p1.4 + x5 * p1.5 + x6 * p1.6 + x7 * p1.7 +
            x8 * p1.8 + x9 * p1.9 + x10 * p1.10 + x11 * p1.11
        )
        let s2 = abs(
            x0 * p2.0 + x1 * p2.1 + x2 * p2.2 + x3 * p2.3 +
            x4 * p2.4 + x5 * p2.5 + x6 * p2.6 + x7 * p2.7 +
            x8 * p2.8 + x9 * p2.9 + x10 * p2.10 + x11 * p2.11
        )
        let s3 = abs(
            x0 * p3.0 + x1 * p3.1 + x2 * p3.2 + x3 * p3.3 +
            x4 * p3.4 + x5 * p3.5 + x6 * p3.6 + x7 * p3.7 +
            x8 * p3.8 + x9 * p3.9 + x10 * p3.10 + x11 * p3.11
        )

        if s0 > maxAbs { maxAbs = s0 }
        if s1 > maxAbs { maxAbs = s1 }
        if s2 > maxAbs { maxAbs = s2 }
        if s3 > maxAbs { maxAbs = s3 }
        return maxAbs
    }

    public mutating func reset() {
        x0 = 0; x1 = 0; x2 = 0; x3 = 0
        x4 = 0; x5 = 0; x6 = 0; x7 = 0
        x8 = 0; x9 = 0; x10 = 0; x11 = 0
    }
}
