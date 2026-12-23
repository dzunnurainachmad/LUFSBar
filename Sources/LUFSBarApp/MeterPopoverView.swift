import LUFSBarCore
import SwiftUI

struct MeterPopoverView: View {
    @ObservedObject var viewModel: MeterViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var cardSurface: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
    }

    private var cardSurfaceActive: Color {
        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
    }

    private var cardStroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }

    var body: some View {
        VStack(spacing: 11) {
            headerSection
            statusBanner
            sourcePickerSection
            loudnessMetersSection
            diagnosticsRow
            stereoPeakSection
            historyChartSection
            targetPresetSection
            menuBarPreferencesSection
            footerSection
        }
        .padding(14)
        .frame(width: 356)
        .background(Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                    .shadow(color: statusDotColor.opacity(0.55), radius: 3)

                VStack(alignment: .leading, spacing: 1) {
                    Text("LUFS Bar")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text(statusSubtitle)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                viewModel.toggleMonitoring()
            } label: {
                Label(
                    viewModel.isMonitoring ? "Pause" : "Start",
                    systemImage: viewModel.isMonitoring ? "pause.fill" : "play.fill"
                )
                .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(viewModel.isMonitoring ? Color.secondary.opacity(0.45) : Color.green)
            .controlSize(.small)

            Button {
                viewModel.resetMeasurements()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Reset Integrated, LRA, dan Peak Hold")
        }
    }

    private var statusDotColor: Color {
        switch viewModel.status {
        case .running: return .green
        case .idle: return .gray
        case .permissionDenied: return .orange
        case .error: return .red
        }
    }

    private var statusSubtitle: String {
        switch viewModel.status {
        case .running(let rate, let ch):
            let khz = String(format: "%.1f kHz", rate / 1000.0)
            return "LIVE · \(khz) · \(ch)ch"
        case .idle:
            return "PAUSED"
        case .permissionDenied:
            return "IZIN DIPERLUKAN"
        case .error:
            return "ERROR AUDIO"
        }
    }

    // MARK: - Status / Permission Banner

    @ViewBuilder
    private var statusBanner: some View {
        switch viewModel.status {
        case .permissionDenied(let msg):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button("Buka System Settings") {
                        viewModel.openPermissionSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.mini)

                    Button("Coba Lagi") {
                        viewModel.startMonitoring()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.16))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.35), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))

        case .error(let msg):
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Retry") {
                    viewModel.startMonitoring()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(9)
            .background(Color.red.opacity(0.16))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.35), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))

        default:
            EmptyView()
        }
    }

    // MARK: - Audio Source Picker

    private var sourcePickerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: viewModel.selectedSource.isSystemAudio ? "speaker.wave.2.fill" : "mic.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16)

            Picker("Source", selection: Binding(
                get: { viewModel.selectedSource },
                set: { viewModel.selectSource($0) }
            )) {
                ForEach(viewModel.availableSources) { src in
                    Text(src.displayName).tag(src)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(cardSurface)
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(cardStroke, lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    // MARK: - Main Loudness Meters (M / S / I)

    private var loudnessMetersSection: some View {
        VStack(spacing: 7) {
            LoudnessRowView(
                title: "Momentary",
                badge: "M",
                subtitle: "400 ms",
                value: viewModel.snapshot.momentaryLUFS,
                maxValue: viewModel.snapshot.maxMomentaryLUFS,
                targetLUFS: viewModel.selectedTarget.targetLUFS,
                isPinnedToMenuBar: viewModel.menuBarMetric == .momentary,
                cardSurface: cardSurface,
                cardSurfaceActive: cardSurfaceActive,
                cardStroke: cardStroke
            ) {
                viewModel.menuBarMetric = .momentary
            }

            LoudnessRowView(
                title: "Short-Term",
                badge: "S",
                subtitle: "3.0 s",
                value: viewModel.snapshot.shortTermLUFS,
                maxValue: viewModel.snapshot.maxShortTermLUFS,
                targetLUFS: viewModel.selectedTarget.targetLUFS,
                isPinnedToMenuBar: viewModel.menuBarMetric == .shortTerm,
                cardSurface: cardSurface,
                cardSurfaceActive: cardSurfaceActive,
                cardStroke: cardStroke
            ) {
                viewModel.menuBarMetric = .shortTerm
            }

            LoudnessRowView(
                title: "Integrated",
                badge: "I",
                subtitle: "Gated",
                value: viewModel.snapshot.integratedLUFS,
                maxValue: nil,
                targetLUFS: viewModel.selectedTarget.targetLUFS,
                isPinnedToMenuBar: viewModel.menuBarMetric == .integrated,
                cardSurface: cardSurface,
                cardSurfaceActive: cardSurfaceActive,
                cardStroke: cardStroke
            ) {
                viewModel.menuBarMetric = .integrated
            }
        }
    }

    // MARK: - Secondary Diagnostics (True Peak, LRA, Delta)

    private var diagnosticsRow: some View {
        HStack(spacing: 7) {
            diagnosticCard(
                title: "TRUE PEAK",
                value: MeterViewModel.formatLUFS(viewModel.snapshot.maxTruePeakDBTP),
                unit: "dBTP",
                accent: viewModel.isTruePeakClipping ? .red : .primary,
                isPinned: viewModel.menuBarMetric == .truePeak
            ) {
                viewModel.menuBarMetric = .truePeak
            }

            diagnosticCard(
                title: "LRA",
                value: String(format: "%.1f", viewModel.snapshot.loudnessRangeLU),
                unit: "LU",
                accent: colorScheme == .dark ? .cyan : .blue,
                isPinned: false
            ) {}

            let delta = viewModel.deltaFromTargetLU
            let deltaStr: String = {
                guard let d = delta else { return "—" }
                return d >= 0 ? String(format: "+%.1f", d) : String(format: "−%.1f", abs(d))
            }()
            let deltaColor: Color = {
                guard let d = delta else { return .secondary }
                if abs(d) <= 1.0 { return .green }
                if d > 1.0 { return .orange }
                return .blue
            }()

            diagnosticCard(
                title: "VS \(viewModel.selectedTarget.shortName) LUFS",
                value: deltaStr,
                unit: "LU",
                accent: deltaColor,
                isPinned: false
            ) {}
        }
    }

    private func diagnosticCard(
        title: String,
        value: String,
        unit: String,
        accent: Color,
        isPinned: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title)
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.green)
                    }
                }
                HStack(alignment: .bottom, spacing: 3) {
                    Text(value)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(unit)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isPinned ? cardSurfaceActive : cardSurface)
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .stroke(isPinned ? Color.green.opacity(0.55) : cardStroke, lineWidth: isPinned ? 1 : 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Stereo L/R Peak Bars

    private var stereoPeakSection: some View {
        VStack(spacing: 4) {
            stereoChannelBar(label: "L", dbFS: viewModel.snapshot.leftPeakDBFS)
            stereoChannelBar(label: "R", dbFS: viewModel.snapshot.rightPeakDBFS)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(cardSurface)
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(cardStroke, lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    private func stereoChannelBar(label: String, dbFS: Double) -> some View {
        let fraction = dbFS.isFinite ? max(0.0, min(1.0, (dbFS + 60.0) / 60.0)) : 0.0
        return HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 10)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.blue, .green, .yellow, .red],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 5)

            Text(dbFS.isFinite ? String(format: "%5.1f", dbFS) : "  −∞")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(dbFS > -1.0 ? .red : .secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    // MARK: - 30s Scrolling Loudness History Graph

    private var historyChartSection: some View {
        let shortTermColor: Color = colorScheme == .dark ? .cyan : .blue
        let momentaryColor: Color = colorScheme == .dark ? .white.opacity(0.38) : .black.opacity(0.28)
        let gridColor: Color = Color.primary.opacity(0.10)

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("HISTORY (30s)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 8) {
                    legendDot(color: shortTermColor, label: "S")
                    legendDot(color: momentaryColor, label: "M")
                    legendDot(color: .green, label: "Target")
                }
            }

            Canvas { context, size in
                let minDB = -48.0
                let maxDB = 0.0
                func yFor(_ lufs: Double) -> CGFloat {
                    let clamped = max(minDB, min(maxDB, lufs))
                    let norm = (clamped - minDB) / (maxDB - minDB)
                    return size.height * (1.0 - norm)
                }

                for db in [-36.0, -24.0, -12.0] {
                    let y = yFor(db)
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(path, with: .color(gridColor), lineWidth: 0.5)
                }

                let targetY = yFor(viewModel.selectedTarget.targetLUFS)
                var targetPath = Path()
                targetPath.move(to: CGPoint(x: 0, y: targetY))
                targetPath.addLine(to: CGPoint(x: size.width, y: targetY))
                context.stroke(
                    targetPath,
                    with: .color(.green.opacity(0.75)),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )

                let points = viewModel.history
                guard points.count >= 2 else { return }
                let stepX = size.width / CGFloat(max(1, 149))
                let startOffset = CGFloat(max(0, 150 - points.count)) * stepX

                var mPath = Path()
                var mStarted = false
                for (i, pt) in points.enumerated() {
                    if pt.momentary.isFinite && pt.momentary > minDB {
                        let p = CGPoint(x: startOffset + CGFloat(i) * stepX, y: yFor(pt.momentary))
                        if !mStarted { mPath.move(to: p); mStarted = true } else { mPath.addLine(to: p) }
                    } else {
                        mStarted = false
                    }
                }
                context.stroke(mPath, with: .color(momentaryColor), lineWidth: 1.0)

                var sPath = Path()
                var sStarted = false
                for (i, pt) in points.enumerated() {
                    if pt.shortTerm.isFinite && pt.shortTerm > minDB {
                        let p = CGPoint(x: startOffset + CGFloat(i) * stepX, y: yFor(pt.shortTerm))
                        if !sStarted { sPath.move(to: p); sStarted = true } else { sPath.addLine(to: p) }
                    } else {
                        sStarted = false
                    }
                }
                context.stroke(sPath, with: .color(shortTermColor), lineWidth: 1.8)
            }
            .frame(height: 60)
            .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(9)
        .background(cardSurface)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(cardStroke, lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(label).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary)
        }
    }

    // MARK: - Target Preset Selector

    private var targetPresetSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("TARGET LOUDNESS")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)

            HStack(spacing: 5) {
                ForEach(LoudnessTarget.allCases) { target in
                    let isSelected = viewModel.selectedTarget == target
                    Button {
                        viewModel.selectedTarget = target
                    } label: {
                        VStack(spacing: 1) {
                            Text(target.shortName)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                            Text(target.name)
                                .font(.system(size: 8.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(isSelected ? Color.green.opacity(0.22) : cardSurface)
                        .foregroundStyle(isSelected ? (colorScheme == .dark ? Color.green : Color(nsColor: .systemGreen)) : .primary.opacity(0.85))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(isSelected ? Color.green.opacity(0.6) : cardStroke, lineWidth: isSelected ? 1 : 0.75)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Menu Bar Display Toggles

    private var menuBarPreferencesSection: some View {
        HStack(spacing: 12) {
            Toggle(isOn: $viewModel.showMiniBarInMenuBar) {
                Text("Bar di Top Bar")
                    .font(.system(size: 10.5))
            }
            .toggleStyle(.checkbox)

            Toggle(isOn: $viewModel.showUnitInMenuBar) {
                Text("Label LUFS")
                    .font(.system(size: 10.5))
            }
            .toggleStyle(.checkbox)

            Spacer()
        }
        .foregroundStyle(.secondary)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            Button {
                viewModel.copyReport()
            } label: {
                Label(
                    viewModel.copiedNotice ? "Tersalin!" : "Copy Report",
                    systemImage: viewModel.copiedNotice ? "checkmark" : "doc.on.doc"
                )
                .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Text("Klik meter untuk pin")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)

            Spacer()

            Button("Quit") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Loudness Row Component

private struct LoudnessRowView: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let badge: String
    let subtitle: String
    let value: Double
    let maxValue: Double?
    let targetLUFS: Double
    let isPinnedToMenuBar: Bool
    let cardSurface: Color
    let cardSurfaceActive: Color
    let cardStroke: Color
    let onSelect: () -> Void

    private var fraction: Double {
        guard value.isFinite else { return 0 }
        return max(0, min(1, (value + 60.0) / 60.0))
    }

    private var targetFraction: Double {
        max(0, min(1, (targetLUFS + 60.0) / 60.0))
    }

    private var valueColor: Color {
        guard value.isFinite else { return .secondary }
        if value > max(-6.0, targetLUFS + 4.0) { return .red }
        if value > targetLUFS + 1.0 { return .orange }
        if value >= targetLUFS - 5.0 { return .green }
        return colorScheme == .dark ? .cyan : .blue
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 5) {
                HStack(alignment: .center) {
                    HStack(spacing: 5) {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(isPinnedToMenuBar ? Color.green.opacity(0.24) : Color.primary.opacity(0.10))
                            .foregroundStyle(isPinnedToMenuBar ? .green : .primary.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 5))

                        Text(title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)

                        Text(subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if let maxV = maxValue, maxV.isFinite {
                        Text("max \(MeterViewModel.formatLUFS(maxV))")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 4)
                    }

                    HStack(alignment: .bottom, spacing: 2) {
                        Text(MeterViewModel.formatLUFS(value))
                            .font(.system(size: 17, weight: .bold, design: .monospaced))
                            .foregroundStyle(valueColor)
                        Text("LUFS")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 2)
                    }
                }

                // Horizontal meter bar with target line
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.12))

                        Capsule()
                            .fill(valueColor)
                            .frame(width: geo.size.width * fraction)

                        // Target tick mark
                        Rectangle()
                            .fill(Color.primary.opacity(0.85))
                            .frame(width: 1.5, height: 10)
                            .offset(x: geo.size.width * targetFraction - 0.75)
                    }
                }
                .frame(height: 7)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isPinnedToMenuBar ? cardSurfaceActive : cardSurface)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isPinnedToMenuBar ? Color.green.opacity(0.55) : cardStroke, lineWidth: isPinnedToMenuBar ? 1 : 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}
