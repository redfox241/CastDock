import AppKit
import CastDockCore
import SwiftUI

enum AppPage: String, CaseIterable, Identifiable {
    case mirrors
    case control
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mirrors: "镜像"
        case .control: "控制"
        case .settings: "设置"
        }
    }

    var icon: String {
        switch self {
        case .mirrors: "rectangle.on.rectangle"
        case .control: "cursorarrow.motionlines"
        case .settings: "gearshape"
        }
    }
}

@MainActor
public struct MainView: View {
    @StateObject private var manager = AirPlaySlotManager()
    @StateObject private var coordinator = AirPlaySessionCoordinator(bleHID: BLEHIDPeripheral())
    @State private var page: AppPage = .mirrors
    @State private var showingLicenses = false
    @State private var showingPairingGuide = false

    public init() {
        if let raw = ProcessInfo.processInfo.environment["CASTDOCK_START_PAGE"],
           let initial = AppPage(rawValue: raw)
        {
            _page = State(initialValue: initial)
        }
    }

    init(initialPage: AppPage) {
        _page = State(initialValue: initialPage)
    }

    public var body: some View {
        ZStack {
            background

            VStack(spacing: 0) {
                titleBar
                Rectangle()
                    .fill(CastDockPalette.hairline)
                    .frame(height: 0.75)

                HStack(spacing: 0) {
                    SidebarView(manager: manager, coordinator: coordinator, page: $page)
                        .frame(width: 232)
                    Rectangle()
                        .fill(CastDockPalette.hairline)
                        .frame(width: 0.75)

                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 900, minHeight: 580)
        .background(WindowConfigurator())
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingLicenses) {
            LicenseView()
        }
        .sheet(isPresented: $showingPairingGuide) {
            PairingGuideView(state: coordinator.bluetoothState)
        }
        .onAppear {
            coordinator.attach(to: manager)
            coordinator.startBluetooth()
            // AirPlay is on by default: start every configured receiver as
            // soon as the main window appears.
            manager.startAll()
            let slotManager = manager
            let sessionCoordinator = coordinator
            TerminationCleanup.install {
                sessionCoordinator.shutdown()
                slotManager.terminateAllProcessesForExit()
            }
        }
        .onDisappear {
            coordinator.shutdown()
            manager.terminateAllProcessesForExit(waitUpTo: 1.0)
        }
    }

    // MARK: - Window title bar

    private var titleBarText: String {
        switch page {
        case .mirrors: "CastDock"
        case .control: "CastDock — 控制"
        case .settings: "CastDock — 设置"
        }
    }

    /// Dedicated, always-visible title strip at the very top of the window:
    /// double-click to maximize/restore, drag to move. Traffic-light space is
    /// reserved on the left so the system buttons stay usable.
    private var titleBar: some View {
        ZStack {
            // Cover the whole title strip except the traffic-light zone so any
            // part of the title area drags the window and double-clicks to zoom.
            WindowDragArea()
                .padding(.leading, 72)

            Text(titleBarText)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(CastDockPalette.textSecondary)
                .lineLimit(1)
                .allowsHitTesting(false)
        }
        .frame(height: 34)
        .frame(maxWidth: .infinity)
        .background(CastDockPalette.backgroundTop.opacity(0.55))
        .help("拖动移动窗口，双击最大化或恢复")
    }

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: [CastDockPalette.backgroundTop, CastDockPalette.backgroundBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [CastDockPalette.accent.opacity(0.085), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 640
            )
            RadialGradient(
                colors: [CastDockPalette.info.opacity(0.065), .clear],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 560
            )
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var detail: some View {
        switch page {
        case .mirrors:
            MirrorsPage(manager: manager, coordinator: coordinator)
        case .control:
            ControlPage(coordinator: coordinator) {
                showingPairingGuide = true
            }
        case .settings:
            SettingsPage(coordinator: coordinator) {
                showingLicenses = true
            }
        }
    }
}

/// Stops helper processes on SIGTERM/SIGINT/SIGHUP (for example when the
/// system or a verification script terminates the app without a quit event).
@MainActor
enum TerminationCleanup {
    private static var sources: [DispatchSourceSignal] = []

    static func install(_ cleanup: @escaping @MainActor () -> Void) {
        guard sources.isEmpty else { return }
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    cleanup()
                }
                exit(0)
            }
            source.resume()
            sources.append(source)
        }
    }
}

@MainActor
private struct SidebarView: View {
    @ObservedObject var manager: AirPlaySlotManager
    @ObservedObject var coordinator: AirPlaySessionCoordinator
    @Binding var page: AppPage

    private var activeSlots: [AirPlaySlot] {
        manager.slots.filter { Self.isActive($0.phase) }
    }

    private var streamingCount: Int {
        manager.slots.filter { $0.phase == .streaming }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            statusPill
                .padding(.horizontal, 14)
                .padding(.bottom, 16)

            Rectangle()
                .fill(CastDockPalette.hairline)
                .frame(height: 0.75)

            VStack(spacing: 4) {
                ForEach(AppPage.allCases) { item in
                    navButton(item)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)

            ScrollView {
                activeSection
                    .padding(.horizontal, 10)
                    .padding(.top, 20)
                    .padding(.bottom, 10)
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity)

            hidStatusCard
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            LinearGradient(
                colors: [Color.white.opacity(0.032), Color.black.opacity(0.10)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            BrandMark(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("CastDock")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("多机投屏")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(CastDockPalette.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .overlay(WindowDragArea())
        .help("拖动移动窗口，双击最大化或恢复")
    }

    private var statusSummary: (text: String, tone: Color) {
        if streamingCount > 0 {
            return ("\(streamingCount) 路投屏中", CastDockPalette.accent)
        }
        if !activeSlots.isEmpty {
            return ("\(activeSlots.count) 个接收端在线", CastDockPalette.info)
        }
        if coordinator.bluetoothState == .ready {
            return ("蓝牙已连接", CastDockPalette.accent)
        }
        return ("等待启动", CastDockPalette.textSecondary)
    }

    private var statusPill: some View {
        let summary = statusSummary
        return HStack(spacing: 7) {
            Circle()
                .fill(summary.tone)
                .frame(width: 6.5, height: 6.5)
                .shadow(color: summary.tone.opacity(0.7), radius: 3.5)
            Text(summary.text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CastDockPalette.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(summary.tone.opacity(0.085))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(summary.tone.opacity(0.2), lineWidth: 0.6)
        )
    }

    private func navButton(_ item: AppPage) -> some View {
        let selected = page == item
        return Button {
            page = item
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 18)
                Text(item.title)
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? CastDockPalette.accent : CastDockPalette.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? CastDockPalette.accent.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(selected ? CastDockPalette.accent.opacity(0.22) : Color.clear, lineWidth: 0.6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var activeSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("活跃接收端")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textMuted)
                Spacer(minLength: 0)
                Text("\(activeSlots.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(CastDockPalette.textMuted)
            }
            .padding(.horizontal, 6)

            if activeSlots.isEmpty {
                Text("启动 AirPlay 接收端后会显示在这里。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CastDockPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
            } else {
                VStack(spacing: 3) {
                    ForEach(activeSlots) { slot in
                        Button {
                            page = .mirrors
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: MirrorsPage.slotGlyph(slot.phase))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(MirrorsPage.slotTone(slot.phase))
                                    .frame(width: 22, height: 22)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(MirrorsPage.slotTone(slot.phase).opacity(0.12))
                                    )
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(slot.config.serviceName)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(CastDockPalette.textPrimary)
                                        .lineLimit(1)
                                    Text(slot.clientName ?? MirrorsPage.shortStatus(slot.phase))
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(CastDockPalette.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Circle()
                                    .fill(MirrorsPage.slotTone(slot.phase))
                                    .frame(width: 5, height: 5)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.white.opacity(0.032))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var hidStatusCard: some View {
        let tone = ControlPage.bluetoothTone(coordinator.bluetoothState)
        return Button {
            page = .control
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tone)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(tone.opacity(0.12))
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text("蓝牙控制")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(CastDockPalette.textPrimary)
                    Text(coordinator.bluetoothState.displayName)
                        .font(.system(size: 9.5))
                        .foregroundStyle(tone)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(CastDockPalette.textMuted)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(CastDockCardBackground(radius: 11))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("打开蓝牙控制")
    }

    private static func isActive(_ phase: SlotPhase) -> Bool {
        phase == .starting || phase == .advertising || phase == .streaming
    }
}
