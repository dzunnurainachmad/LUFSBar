import Foundation

/// Standard loudness targets for streaming, broadcast, and mastering workflows.
public enum LoudnessTarget: String, CaseIterable, Identifiable, Sendable {
    case spotifyYouTube = "spotify_yt"
    case appleMusic = "apple_music"
    case ebuR128 = "ebu_r128"
    case clubLoud = "club_loud"

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .spotifyYouTube: return "Spotify / YT"
        case .appleMusic: return "Apple Music"
        case .ebuR128: return "EBU R128"
        case .clubLoud: return "Club / TikTok"
        }
    }

    public var shortName: String {
        switch self {
        case .spotifyYouTube: return "−14"
        case .appleMusic: return "−16"
        case .ebuR128: return "−23"
        case .clubLoud: return "−9"
        }
    }

    public var targetLUFS: Double {
        switch self {
        case .spotifyYouTube: return -14.0
        case .appleMusic: return -16.0
        case .ebuR128: return -23.0
        case .clubLoud: return -9.0
        }
    }

    public var maxTruePeakDBTP: Double {
        switch self {
        case .spotifyYouTube: return -1.0
        case .appleMusic: return -1.0
        case .ebuR128: return -1.0
        case .clubLoud: return -0.5
        }
    }
}

/// Which metric is highlighted in the macOS top menu bar.
public enum MenuBarMetric: String, CaseIterable, Identifiable, Sendable {
    case momentary = "M"
    case shortTerm = "S"
    case integrated = "I"
    case truePeak = "TP"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .momentary: return "Momentary (M)"
        case .shortTerm: return "Short-Term (S)"
        case .integrated: return "Integrated (I)"
        case .truePeak: return "True Peak (TP)"
        }
    }

    public var shortBadge: String { rawValue }

    public var unit: String {
        switch self {
        case .truePeak: return "dBTP"
        default: return "LUFS"
        }
    }
}

/// Snapshot of real-time loudness measurements produced by `LUFSProcessor`.
public struct LoudnessSnapshot: Sendable, Equatable {
    public var momentaryLUFS: Double
    public var shortTermLUFS: Double
    public var integratedLUFS: Double
    public var loudnessRangeLU: Double
    public var truePeakDBTP: Double
    public var maxTruePeakDBTP: Double
    public var maxMomentaryLUFS: Double
    public var maxShortTermLUFS: Double
    public var leftPeakDBFS: Double
    public var rightPeakDBFS: Double

    public static let silent = LoudnessSnapshot(
        momentaryLUFS: -.infinity,
        shortTermLUFS: -.infinity,
        integratedLUFS: -.infinity,
        loudnessRangeLU: 0.0,
        truePeakDBTP: -.infinity,
        maxTruePeakDBTP: -.infinity,
        maxMomentaryLUFS: -.infinity,
        maxShortTermLUFS: -.infinity,
        leftPeakDBFS: -.infinity,
        rightPeakDBFS: -.infinity
    )

    public init(
        momentaryLUFS: Double,
        shortTermLUFS: Double,
        integratedLUFS: Double,
        loudnessRangeLU: Double,
        truePeakDBTP: Double,
        maxTruePeakDBTP: Double,
        maxMomentaryLUFS: Double,
        maxShortTermLUFS: Double,
        leftPeakDBFS: Double,
        rightPeakDBFS: Double
    ) {
        self.momentaryLUFS = momentaryLUFS
        self.shortTermLUFS = shortTermLUFS
        self.integratedLUFS = integratedLUFS
        self.loudnessRangeLU = loudnessRangeLU
        self.truePeakDBTP = truePeakDBTP
        self.maxTruePeakDBTP = maxTruePeakDBTP
        self.maxMomentaryLUFS = maxMomentaryLUFS
        self.maxShortTermLUFS = maxShortTermLUFS
        self.leftPeakDBFS = leftPeakDBFS
        self.rightPeakDBFS = rightPeakDBFS
    }

    public func value(for metric: MenuBarMetric) -> Double {
        switch metric {
        case .momentary: return momentaryLUFS
        case .shortTerm: return shortTermLUFS
        case .integrated: return integratedLUFS
        case .truePeak: return truePeakDBTP
        }
    }
}
