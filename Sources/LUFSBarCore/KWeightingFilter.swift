import Foundation

/// ITU-R BS.1770-4 two-stage K-weighting biquad filter computed analytically for any sample rate.
/// Stage 1: Acoustic head-effect high-shelf pre-filter (+4 dB above ~1.68 kHz).
/// Stage 2: RLB (Revised Low-frequency B-curve) 2nd-order high-pass filter (~38 Hz).
public struct KWeightingFilter: Sendable {
    // Stage 1 state & coefficients
    private var s1z1: Double = 0
    private var s1z2: Double = 0
    private let s1b0, s1b1, s1b2, s1a1, s1a2: Double

    // Stage 2 state & coefficients
    private var s2z1: Double = 0
    private var s2z2: Double = 0
    private let s2b0, s2b1, s2b2, s2a1, s2a2: Double

    public init(sampleRate: Double) {
        let fs = max(8000.0, sampleRate)

        // Stage 1: High-shelf pre-filter (exact bilinear transform coefficients from BS.1770-4)
        let f0Stage1 = 1681.974450955533
        let gStage1 = 3.999843853973347
        let qStage1 = 0.7071752369554196
        let k1 = tan(.pi * f0Stage1 / fs)
        let vh = pow(10.0, gStage1 / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let a0Stage1 = 1.0 + k1 / qStage1 + k1 * k1

        s1b0 = (vh + vb * k1 / qStage1 + k1 * k1) / a0Stage1
        s1b1 = 2.0 * (k1 * k1 - vh) / a0Stage1
        s1b2 = (vh - vb * k1 / qStage1 + k1 * k1) / a0Stage1
        s1a1 = 2.0 * (k1 * k1 - 1.0) / a0Stage1
        s1a2 = (1.0 - k1 / qStage1 + k1 * k1) / a0Stage1

        // Stage 2: RLB high-pass filter
        let f0Stage2 = 38.13547087602444
        let qStage2 = 0.5003270373238773
        let k2 = tan(.pi * f0Stage2 / fs)
        let a0Stage2 = 1.0 + k2 / qStage2 + k2 * k2

        s2b0 = 1.0 / a0Stage2
        s2b1 = -2.0 / a0Stage2
        s2b2 = 1.0 / a0Stage2
        s2a1 = 2.0 * (k2 * k2 - 1.0) / a0Stage2
        s2a2 = (1.0 - k2 / qStage2 + k2 * k2) / a0Stage2
    }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        let y1 = s1b0 * x + s1z1
        s1z1 = s1b1 * x - s1a1 * y1 + s1z2
        s1z2 = s1b2 * x - s1a2 * y1

        let y2 = s2b0 * y1 + s2z1
        s2z1 = s2b1 * y1 - s2a1 * y2 + s2z2
        s2z2 = s2b2 * y1 - s2a2 * y2
        return y2
    }

    public mutating func reset() {
        s1z1 = 0
        s1z2 = 0
        s2z1 = 0
        s2z2 = 0
    }
}
