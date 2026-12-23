import AppKit
import Combine
import Foundation
import LUFSBarCore

struct LoudnessHistoryPoint: Identifiable {
    let id: UInt64
    let momentary: Double
    let shortTerm: Double
}

@MainActor
final class MeterViewModel: ObservableObject {
    // Published properties ONLY mutated while the popover is visible (or on user interaction)
    // to prevent hidden SwiftUI layout passes from burning CPU in the background.
    @Published private(set) var snapshot: LoudnessSnapshot = .silent
    @Published private(set) var status: CaptureStatus = .idle
    @Published private(set) var availableSources: [AudioSource] = []
    @Published var selectedSource: AudioSource = .systemAudio
    @Published private(set) var isMonitoring: Bool = false
    @Published private(set) var history: [LoudnessHistoryPoint] = []
    @Published private(set) var copiedNotice: Bool = false

    /// Always up-to-date snapshot for the lightweight menu bar renderer without triggering SwiftUI.
    private(set) var liveSnapshot: LoudnessSnapshot = .silent
    private var liveHistory: [LoudnessHistoryPoint] = []
    private(set) var isPopoverOpen: Bool = false

    @Published var selectedTarget: LoudnessTarget {
        didSet {
            UserDefaults.standard.set(selectedTarget.rawValue, forKey: Keys.target)
            notifyMenuBar()
        }
    }

    @Published var menuBarMetric: MenuBarMetric {
        didSet {
            UserDefaults.standard.set(menuBarMetric.rawValue, forKey: Keys.metric)
            notifyMenuBar()
        }
    }

    @Published var showMiniBarInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showMiniBarInMenuBar, forKey: Keys.showMiniBar)
            notifyMenuBar()
        }
    }

    @Published var showUnitInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showUnitInMenuBar, forKey: Keys.showUnit)
            notifyMenuBar()
        }
    }

    var onMenuBarNeedsUpdate: (() -> Void)?

    private let engine = AudioCaptureEngine()
    private var pollTimer: Timer?
    private var historyTickCounter: Int = 0
    private var historyPointID: UInt64 = 0
    private let maxHistoryPoints = 150 // 30 seconds at 5 Hz

    private enum Keys {
        static let target = "lufsbar.target"
        static let metric = "lufsbar.metric"
        static let showMiniBar = "lufsbar.showMiniBar"
        static let showUnit = "lufsbar.showUnit"
    }

    init() {
        let defaults = UserDefaults.standard
        if let rawTarget = defaults.string(forKey: Keys.target),
           let target = LoudnessTarget(rawValue: rawTarget) {
            self.selectedTarget = target
        } else {
            self.selectedTarget = .spotifyYouTube
        }

        if let rawMetric = defaults.string(forKey: Keys.metric),
           let metric = MenuBarMetric(rawValue: rawMetric) {
            self.menuBarMetric = metric
        } else {
            self.menuBarMetric = .shortTerm
        }

        if defaults.object(forKey: Keys.showMiniBar) != nil {
            self.showMiniBarInMenuBar = defaults.bool(forKey: Keys.showMiniBar)
        } else {
            self.showMiniBarInMenuBar = true
        }

        if defaults.object(forKey: Keys.showUnit) != nil {
            self.showUnitInMenuBar = defaults.bool(forKey: Keys.showUnit)
        } else {
            self.showUnitInMenuBar = true
        }

        self.availableSources = engine.availableSources()
        if let first = availableSources.first {
            self.selectedSource = first
        }

        engine.onStatusChange = { [weak self] newStatus in
            Task { @MainActor in
                guard let self else { return }
                self.status = newStatus
                self.isMonitoring = newStatus.isRunning
                self.notifyMenuBar()
            }
        }

        engine.onDevicesChanged = { [weak self] sources in
            Task { @MainActor in
                guard let self else { return }
                self.availableSources = sources
                if !sources.contains(self.selectedSource), let fallback = sources.first {
                    self.selectedSource = fallback
                    if self.isMonitoring {
                        self.startMonitoring()
                    }
                }
            }
        }
    }

    func setPopoverOpen(_ open: Bool) {
        isPopoverOpen = open
        if open {
            // Immediately sync latest data into SwiftUI when opening the popover
            snapshot = liveSnapshot
            history = liveHistory
        }
        if isMonitoring {
            restartPollTimer()
        }
    }

    func startMonitoring() {
        engine.start(source: selectedSource)
        restartPollTimer()
        notifyMenuBar()
    }

    func stopMonitoring() {
        engine.stop()
        pollTimer?.invalidate()
        pollTimer = nil
        status = .idle
        isMonitoring = false
        notifyMenuBar()
    }

    func toggleMonitoring() {
        if isMonitoring {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    func selectSource(_ source: AudioSource) {
        selectedSource = source
        liveHistory.removeAll()
        liveSnapshot = .silent
        history.removeAll()
        snapshot = .silent
        startMonitoring()
    }

    func resetMeasurements() {
        engine.resetMeasurements()
        liveSnapshot = .silent
        liveHistory.removeAll()
        snapshot = .silent
        history.removeAll()
        notifyMenuBar()
    }

    func refreshSources() {
        availableSources = engine.availableSources()
    }

    func openPermissionSettings() {
        let urlString: String
        if selectedSource.isSystemAudio {
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
        } else {
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        }
        if let url = URL(string: urlString) {
            if !NSWorkspace.shared.open(url),
               let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(fallback)
            }
        }
    }

    func copyReport() {
        let s = liveSnapshot
        let report = """
        LUFS Bar Snapshot (\(selectedSource.displayName))
        Target: \(selectedTarget.name) (\(String(format: "%.0f", selectedTarget.targetLUFS)) LUFS)
        Momentary (M):  \(Self.formatLUFS(s.momentaryLUFS)) LUFS (Max: \(Self.formatLUFS(s.maxMomentaryLUFS)))
        Short-Term (S): \(Self.formatLUFS(s.shortTermLUFS)) LUFS (Max: \(Self.formatLUFS(s.maxShortTermLUFS)))
        Integrated (I): \(Self.formatLUFS(s.integratedLUFS)) LUFS
        LRA:            \(String(format: "%.1f LU", s.loudnessRangeLU))
        True Peak:      \(Self.formatLUFS(s.truePeakDBTP)) dBTP (Max: \(Self.formatLUFS(s.maxTruePeakDBTP)) dBTP)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)

        copiedNotice = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copiedNotice = false
        }
    }

    // MARK: - Helpers

    var deltaFromTargetLU: Double? {
        let ref = snapshot.integratedLUFS.isFinite ? snapshot.integratedLUFS : snapshot.shortTermLUFS
        guard ref.isFinite else { return nil }
        return ref - selectedTarget.targetLUFS
    }

    var isTruePeakClipping: Bool {
        liveSnapshot.maxTruePeakDBTP.isFinite && liveSnapshot.maxTruePeakDBTP > selectedTarget.maxTruePeakDBTP
    }

    static func formatLUFS(_ value: Double) -> String {
        guard value.isFinite else { return "−∞" }
        let clamped = max(-70.0, min(12.0, value))
        if clamped < 0 {
            return String(format: "−%.1f", abs(clamped))
        } else {
            return String(format: "+%.1f", clamped)
        }
    }

    // MARK: - Private Polling

    private func restartPollTimer() {
        pollTimer?.invalidate()
        // 10 Hz (100 ms = ITU-R BS.1770 hop) when popover is closed; 15 Hz (~66 ms) when popover is open
        let interval: TimeInterval = isPopoverOpen ? (1.0 / 15.0) : 0.1
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollAudio()
            }
        }
        pollTimer?.tolerance = interval * 0.2
        if let timer = pollTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func pollAudio() {
        let snap = engine.readSnapshot()
        liveSnapshot = snap

        let ticksPerHistorySample = isPopoverOpen ? 3 : 2 // ~5 Hz history
        historyTickCounter += 1
        var historyChanged = false
        if historyTickCounter >= ticksPerHistorySample {
            historyTickCounter = 0
            historyPointID &+= 1
            liveHistory.append(
                LoudnessHistoryPoint(
                    id: historyPointID,
                    momentary: snap.momentaryLUFS,
                    shortTerm: snap.shortTermLUFS
                )
            )
            if liveHistory.count > maxHistoryPoints {
                liveHistory.removeFirst(liveHistory.count - maxHistoryPoints)
            }
            historyChanged = true
        }

        // Only trigger SwiftUI view updates while the popover is actually visible!
        if isPopoverOpen {
            snapshot = snap
            if historyChanged {
                history = liveHistory
            }
        }

        notifyMenuBar()
    }

    private func notifyMenuBar() {
        onMenuBarNeedsUpdate?()
    }
}
