import AppKit
import LUFSBarCore
import SwiftUI

/// Borderless floating panel matching macOS 26 Control Center / menu bar style.
private final class FloatingMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Controls the macOS top menu bar `NSStatusItem` with a live color-rendered mini LUFS meter
/// and crisp tabular numeric readout, plus a native macOS 26 Liquid Glass floating panel
/// and right-click context menu.
@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let viewModel: MeterViewModel

    private var panel: FloatingMenuPanel?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var isPanelVisible = false

    private struct RenderKey: Equatable {
        let isDark: Bool
        let isRunning: Bool
        let isClipping: Bool
        let showBar: Bool
        let showUnit: Bool
        let metric: MenuBarMetric
        let target: LoudnessTarget
        let text: String
        let barPixels: Int
    }
    private var lastRenderKey: RenderKey?

    init(viewModel: MeterViewModel) {
        self.viewModel = viewModel
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureStatusButton()

        viewModel.onMenuBarNeedsUpdate = { [weak self] in
            self?.renderStatusItem()
        }
        renderStatusItem()
    }

    deinit {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let keyMonitor = localKeyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(handleStatusClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "LUFS Bar — Klik kiri untuk meter lengkap, klik kanan untuk menu cepat"
    }

    @objc private func handleStatusClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel(from: sender)
            return
        }

        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(from: sender)
        } else {
            togglePanel(from: sender)
        }
    }

    // MARK: - Native macOS 26 Liquid Glass Floating Panel

    private func togglePanel(from sender: NSStatusBarButton) {
        if isPanelVisible {
            closePanel()
        } else {
            openPanel(from: sender)
        }
    }

    private func openPanel(from button: NSStatusBarButton) {
        viewModel.refreshSources()
        viewModel.setPopoverOpen(true)

        let hostingView = NSHostingView(rootView: MeterPopoverView(viewModel: viewModel))
        let fittingSize = hostingView.fittingSize
        let cardSize = NSSize(
            width: max(356, ceil(fittingSize.width)),
            height: max(340, ceil(fittingSize.height))
        )
        let cornerRadius: CGFloat = 22
        let shadowPad: CGFloat = 20
        let panelSize = NSSize(
            width: cardSize.width + shadowPad * 2,
            height: cardSize.height + shadowPad * 2
        )

        hostingView.frame = NSRect(origin: .zero, size: cardSize)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.cornerRadius = cornerRadius
        hostingView.layer?.masksToBounds = true

        // Outer transparent wrapper so we draw a pure rounded shadow with zero WindowServer square frame rim
        let rootView = NSView(frame: NSRect(origin: .zero, size: panelSize))
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor

        let cardFrame = NSRect(x: shadowPad, y: shadowPad, width: cardSize.width, height: cardSize.height)

        // Dedicated rounded shadow layer behind the glass card
        let shadowHost = NSView(frame: cardFrame)
        shadowHost.wantsLayer = true
        shadowHost.layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = 0.28
        shadowHost.layer?.shadowRadius = 14
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -5)
        shadowHost.layer?.shadowPath = CGPath(
            roundedRect: NSRect(origin: .zero, size: cardSize),
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        rootView.addSubview(shadowHost)

        let containerView: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: cardFrame)
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.contentView = hostingView
            glass.wantsLayer = true
            glass.layer?.cornerRadius = cornerRadius
            glass.layer?.masksToBounds = true
            containerView = glass
        } else {
            let effect = NSVisualEffectView(frame: cardFrame)
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = true
            effect.addSubview(hostingView)
            containerView = effect
        }
        rootView.addSubview(containerView)

        let newPanel = FloatingMenuPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.level = .statusBar
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        newPanel.isMovableByWindowBackground = false
        newPanel.contentView = rootView

        // Position centered directly below the menu bar status item, offsetting for transparent shadow padding
        let cardOrigin = panelOrigin(for: cardSize, relativeTo: button)
        let targetOrigin = NSPoint(x: cardOrigin.x - shadowPad, y: cardOrigin.y - shadowPad)
        let startOrigin = NSPoint(x: targetOrigin.x, y: targetOrigin.y + 6)
        newPanel.setFrame(NSRect(origin: startOrigin, size: panelSize), display: true)
        newPanel.alphaValue = 0.0

        self.panel = newPanel
        self.isPanelVisible = true
        button.highlight(true)

        NSApp.activate(ignoringOtherApps: true)
        newPanel.makeKeyAndOrderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            newPanel.animator().alphaValue = 1.0
            newPanel.animator().setFrame(NSRect(origin: targetOrigin, size: panelSize), display: true)
        }

        installDismissMonitors()
    }

    private func closePanel() {
        guard isPanelVisible || panel != nil else { return }
        isPanelVisible = false
        statusItem.button?.highlight(false)
        removeDismissMonitors()

        let closingPanel = panel
        panel = nil
        viewModel.setPopoverOpen(false)

        if let p = closingPanel {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.10
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                p.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    p.orderOut(nil)
                    p.contentView = nil
                }
            })
        }
    }

    private func panelOrigin(for size: NSSize, relativeTo button: NSStatusBarButton) -> NSPoint {
        guard let buttonWindow = button.window else {
            return NSPoint(x: 200, y: 400)
        }
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonRectOnScreen = buttonWindow.convertToScreen(buttonRectInWindow)
        let screen = buttonWindow.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let margin: CGFloat = 10
        let gapBelowBar: CGFloat = 8

        var x = buttonRectOnScreen.midX - size.width / 2.0
        x = max(visibleFrame.minX + margin, min(x, visibleFrame.maxX - size.width - margin))

        var y = buttonRectOnScreen.minY - size.height - gapBelowBar
        y = max(visibleFrame.minY + margin, y)

        return NSPoint(x: round(x), y: round(y))
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closePanel()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    self?.closePanel()
                }
                return nil
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let keyMonitor = localKeyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            localKeyMonitor = nil
        }
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu(from button: NSStatusBarButton) {
        closePanel()
        let menu = NSMenu()

        let toggleTitle = viewModel.isMonitoring ? "Pause Monitoring" : "Start Monitoring"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggleMonitoring), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let resetItem = NSMenuItem(title: "Reset Integrated & Peaks", action: #selector(menuReset), keyEquivalent: "r")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        let metricHeader = NSMenuItem(title: "Tampilkan di Menu Bar:", action: nil, keyEquivalent: "")
        metricHeader.isEnabled = false
        menu.addItem(metricHeader)

        for metric in MenuBarMetric.allCases {
            let item = NSMenuItem(title: metric.displayName, action: #selector(menuSelectMetric(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = metric.rawValue
            item.state = (viewModel.menuBarMetric == metric) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let targetHeader = NSMenuItem(title: "Target Loudness:", action: nil, keyEquivalent: "")
        targetHeader.isEnabled = false
        menu.addItem(targetHeader)

        for target in LoudnessTarget.allCases {
            let item = NSMenuItem(title: "\(target.name) (\(target.shortName) LUFS)", action: #selector(menuSelectTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = target.rawValue
            item.state = (viewModel.selectedTarget == target) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let copyItem = NSMenuItem(title: "Copy Loudness Report", action: #selector(menuCopyReport), keyEquivalent: "c")
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit LUFS Bar", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuToggleMonitoring() { viewModel.toggleMonitoring() }
    @objc private func menuReset() { viewModel.resetMeasurements() }
    @objc private func menuCopyReport() { viewModel.copyReport() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    @objc private func menuSelectMetric(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let metric = MenuBarMetric(rawValue: raw) {
            viewModel.menuBarMetric = metric
        }
    }

    @objc private func menuSelectTarget(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let target = LoudnessTarget(rawValue: raw) {
            viewModel.selectedTarget = target
        }
    }

    // MARK: - Live Retina Menu Bar Rendering

    private func renderStatusItem() {
        guard let button = statusItem.button else { return }

        let isDarkMenuBar = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let metric = viewModel.menuBarMetric
        let snap = viewModel.liveSnapshot
        let value = snap.value(for: metric)
        let barLevelLUFS = snap.shortTermLUFS
        let targetLUFS = viewModel.selectedTarget.targetLUFS
        let isRunning = viewModel.isMonitoring
        let isClipping = viewModel.isTruePeakClipping
        let showBar = viewModel.showMiniBarInMenuBar
        let showUnit = viewModel.showUnitInMenuBar

        let valueString: String
        if !isRunning {
            valueString = "PAUSED"
        } else if !value.isFinite {
            valueString = "−∞"
        } else if value < 0 {
            valueString = String(format: "−%.1f", abs(max(-70.0, value)))
        } else {
            valueString = String(format: "+%.1f", min(12.0, value))
        }

        let barPixels = (showBar && isRunning && barLevelLUFS.isFinite)
            ? Int((Self.lufsFraction(barLevelLUFS) * 68.0).rounded())
            : -1

        let renderKey = RenderKey(
            isDark: isDarkMenuBar,
            isRunning: isRunning,
            isClipping: isClipping,
            showBar: showBar,
            showUnit: showUnit,
            metric: metric,
            target: viewModel.selectedTarget,
            text: valueString,
            barPixels: barPixels
        )
        if renderKey == lastRenderKey {
            return
        }
        lastRenderKey = renderKey

        let badgeText = metric.shortBadge
        let unitText = showUnit ? " \(metric.unit)" : ""
        let fullText = isRunning ? "\(valueString)\(unitText)" : "LUFS"

        let primaryTextColor: NSColor = isDarkMenuBar ? .white : .black
        let secondaryTextColor: NSColor = isDarkMenuBar
            ? NSColor.white.withAlphaComponent(0.62)
            : NSColor.black.withAlphaComponent(0.55)
        let trackColor: NSColor = isDarkMenuBar
            ? NSColor.white.withAlphaComponent(0.18)
            : NSColor.black.withAlphaComponent(0.16)

        let valueColor: NSColor
        if !isRunning {
            valueColor = secondaryTextColor
        } else if metric == .truePeak && isClipping {
            valueColor = NSColor.systemRed
        } else if value.isFinite && metric != .truePeak && value > targetLUFS + 2.0 {
            valueColor = NSColor.systemOrange
        } else {
            valueColor = primaryTextColor
        }

        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let unitFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)

        func makeAttributedReadout(_ text: String, numericLength: Int) -> NSMutableAttributedString {
            let attr = NSMutableAttributedString(string: text, attributes: [
                .font: valueFont,
                .foregroundColor: valueColor
            ])
            if isRunning && showUnit && text.count > numericLength {
                let unitRange = NSRange(location: numericLength, length: text.count - numericLength)
                attr.addAttributes([
                    .font: unitFont,
                    .foregroundColor: secondaryTextColor
                ], range: unitRange)
            }
            return attr
        }

        let readoutStr = makeAttributedReadout(fullText, numericLength: valueString.count)
        let actualTextSize = readoutStr.size()

        // Measure tight fixed slot width (e.g. "−20.0" + optional unit) to prevent menu bar jitter
        let refNumeric = "−20.0"
        let refText = isRunning ? "\(refNumeric)\(unitText)" : "LUFS"
        let refTextWidth = makeAttributedReadout(refText, numericLength: refNumeric.count).size().width
        let slotTextWidth = max(actualTextSize.width, refTextWidth)

        let height: CGFloat = 22
        let sidePadding: CGFloat = 3
        let barWidth: CGFloat = showBar ? 34 : 0
        let barGap: CGFloat = showBar ? 6 : 0
        let badgeWidth: CGFloat = isRunning ? 16 : 0
        let badgeGap: CGFloat = isRunning ? 4 : 0

        let totalWidth = ceil(sidePadding * 2 + barWidth + barGap + badgeWidth + badgeGap + slotTextWidth)
        let actualContentWidth = barWidth + barGap + badgeWidth + badgeGap + actualTextSize.width

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { rect in
            // Center the entire group horizontally inside the fixed-width slot
            var cursorX = (rect.width - actualContentWidth) / 2.0

            // 1. Mini live stereo/loudness bar
            if showBar {
                let barHeight: CGFloat = 9
                let barY = (rect.height - barHeight) / 2.0
                let barRect = NSRect(x: cursorX, y: barY, width: barWidth, height: barHeight)

                let trackPath = NSBezierPath(roundedRect: barRect, xRadius: 2.5, yRadius: 2.5)
                trackColor.setFill()
                trackPath.fill()

                if isRunning && barLevelLUFS.isFinite {
                    let frac = Self.lufsFraction(barLevelLUFS)
                    let fillW = max(2.0, barWidth * frac)
                    let fillRect = NSRect(x: cursorX, y: barY, width: fillW, height: barHeight)
                    let fillColor = Self.meterNSColor(for: barLevelLUFS, target: targetLUFS)

                    NSGraphicsContext.saveGraphicsState()
                    trackPath.addClip()
                    fillColor.setFill()
                    NSBezierPath(rect: fillRect).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }

                // Target marker tick
                let tickX = cursorX + barWidth * Self.lufsFraction(targetLUFS)
                let tickColor = isDarkMenuBar
                    ? NSColor.white.withAlphaComponent(0.75)
                    : NSColor.black.withAlphaComponent(0.65)
                tickColor.setFill()
                NSBezierPath(rect: NSRect(x: tickX - 0.5, y: barY - 1, width: 1.0, height: barHeight + 2)).fill()

                // Tiny clip dot on top-right of bar if True Peak > target max
                if isRunning && isClipping {
                    NSColor.systemRed.setFill()
                    NSBezierPath(ovalIn: NSRect(x: cursorX + barWidth - 3.5, y: barY + barHeight - 2.5, width: 4.5, height: 4.5)).fill()
                }

                cursorX += barWidth + barGap
            }

            // 2. Metric pill badge (M / S / I / TP)
            if isRunning {
                let pillRect = NSRect(x: cursorX, y: (rect.height - 13) / 2.0, width: badgeWidth, height: 13)
                let pillBg = isDarkMenuBar
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.10)
                pillBg.setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: 3, yRadius: 3).fill()

                let badgeAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
                    .foregroundColor: secondaryTextColor
                ]
                let badgeSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
                let badgeOrigin = NSPoint(
                    x: pillRect.midX - badgeSize.width / 2.0,
                    y: pillRect.midY - badgeSize.height / 2.0
                )
                (badgeText as NSString).draw(at: badgeOrigin, withAttributes: badgeAttrs)

                cursorX += badgeWidth + badgeGap
            }

            // 3. Monospaced tabular readout
            let textOrigin = NSPoint(x: cursorX, y: (rect.height - actualTextSize.height) / 2.0 + 0.5)
            readoutStr.draw(at: textOrigin)

            return true
        }

        image.isTemplate = false
        button.image = image
    }

    private static func lufsFraction(_ lufs: Double) -> CGFloat {
        guard lufs.isFinite else { return 0 }
        let clamped = max(-60.0, min(0.0, lufs))
        return CGFloat((clamped + 60.0) / 60.0)
    }

    private static func meterNSColor(for lufs: Double, target: Double) -> NSColor {
        if lufs > max(-6.0, target + 4.0) {
            return NSColor(calibratedRed: 0.96, green: 0.27, blue: 0.25, alpha: 1.0)
        } else if lufs > target + 1.0 {
            return NSColor(calibratedRed: 1.00, green: 0.58, blue: 0.14, alpha: 1.0)
        } else if lufs >= target - 5.0 {
            return NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.48, alpha: 1.0)
        } else {
            return NSColor(calibratedRed: 0.26, green: 0.72, blue: 0.96, alpha: 1.0)
        }
    }
}
