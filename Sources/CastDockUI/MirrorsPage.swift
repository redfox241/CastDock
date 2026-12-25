import AppKit
import CastDockCore
import SwiftUI

@MainActor
struct MirrorsPage: View {
    @ObservedObject var manager: AirPlaySlotManager
    @ObservedObject var coordinator: AirPlaySessionCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                banners
                slotsSection
                usbSection
                quickStartCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("镜像")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("AirPlay 与 USB 投屏，每台手机一个独立窗口。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(CastDockPalette.textSecondary)
            }
            .padding(.vertical, 2)
            .overlay(WindowDragArea())
            .help("拖动移动窗口，双击最大化或恢复")
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                Button {
                    manager.startAll()
                } label: {
                    Label("全部启动", systemImage: "play.fill")
                }
                .buttonStyle(CastDockButtonStyle(kind: .primary))

                Button {
                    manager.stopAll()
                } label: {
                    Label("全部停止", systemImage: "stop.fill")
                }
                .buttonStyle(CastDockButtonStyle(kind: .danger))
                .disabled(manager.slots.allSatisfy { $0.phase == .idle || $0.phase == .stopped })
            }
        }
    }

    // MARK: - Banners

    @ViewBuilder
    private var banners: some View {
        if !coordinator.samePhoneWarnings.isEmpty {
            VStack(spacing: 8) {
                ForEach(coordinator.samePhoneWarnings) { warning in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(CastDockPalette.warning)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("同一部手机同时使用 USB 与 AirPlay")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(CastDockPalette.textPrimary)
                            Text(warning.message)
                                .font(.system(size: 11))
                                .foregroundStyle(CastDockPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(CastDockPalette.warning.opacity(0.09))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(CastDockPalette.warning.opacity(0.26), lineWidth: 0.7)
                    )
                }
            }
        }

        if let error = manager.lastError {
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text(error)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .foregroundStyle(CastDockPalette.danger)
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(CastDockPalette.danger.opacity(0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(CastDockPalette.danger.opacity(0.24), lineWidth: 0.7)
            )
        }
    }

    // MARK: - AirPlay receivers

    private var slotsSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                Text("AirPlay 接收端")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("\(manager.slots.count) / \(AirPlaySlotConfiguration.maxSlots)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(CastDockPalette.textMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.055)))

                Spacer()

                Button {
                    let existingIDs = Set(manager.slots.map(\.id))
                    manager.addSlot()
                    if let added = manager.slots.first(where: { !existingIDs.contains($0.id) }) {
                        manager.startSlot(id: added.id)
                    }
                } label: {
                    Label("添加接收端", systemImage: "plus")
                }
                .buttonStyle(CastDockButtonStyle(kind: .secondary))
                .disabled(!manager.canAddSlot)

                CastDockIconButton(systemName: "minus", help: "移除最后一个接收端", isEnabled: manager.canRemoveSlot) {
                    let lastID = manager.slots.max(by: { $0.id < $1.id })?.id
                    manager.removeLastSlot()
                    if let lastID {
                        coordinator.removeSession(for: lastID)
                    }
                }
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 282), spacing: 14)],
                spacing: 14
            ) {
                ForEach(manager.slots) { slot in
                    ReceiverCard(slot: slot, manager: manager, coordinator: coordinator)
                }
            }
        }
    }

    // MARK: - USB

    private var usbSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text("USB 镜像")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("\(coordinator.usbDevices.count)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(CastDockPalette.textMuted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.055)))
                CastDockPill(text: "独立场景", icon: "cable.connector", tint: CastDockPalette.info)
                Spacer()
                Button {
                    coordinator.rescanUSBMirroring()
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .buttonStyle(CastDockButtonStyle(kind: .secondary))
                .help("重新扫描 USB 设备并重试未开始镜像的设备")
            }

            if !coordinator.usbCameraAuthorized {
                usbPermissionState
            } else if coordinator.usbDevices.isEmpty {
                usbEmptyState
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 282), spacing: 14)],
                    spacing: 14
                ) {
                    ForEach(coordinator.usbDevices) { device in
                        USBCard(device: device, coordinator: coordinator)
                    }
                }
            }

            Text("USB 投屏与 AirPlay 互相独立：用数据线连接 iPhone 后会自动打开独立镜像窗口，不需要启动 AirPlay 接收端；AirPlay 启停也不会影响 USB 镜像。")
                .font(.system(size: 10.5))
                .foregroundStyle(CastDockPalette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var usbPermissionState: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "camera.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(CastDockPalette.warning)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(CastDockPalette.warning.opacity(0.12))
                )
            VStack(alignment: .leading, spacing: 4) {
                Text("需要相机权限才能识别 USB iPhone")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("CoreMediaIO 的 USB 屏幕采集通过 macOS“相机”权限授权。请到 系统设置 → 隐私与安全性 → 相机 中打开 CastDock；授权后会自动识别设备并开始 USB 镜像，无需重启应用。")
                    .font(.system(size: 11))
                    .foregroundStyle(CastDockPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("打开系统设置", systemImage: "gearshape")
            }
            .buttonStyle(CastDockButtonStyle(kind: .secondary))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CastDockCardBackground(radius: 14))
    }

    private var usbEmptyState: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "cable.connector")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(CastDockPalette.info)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(CastDockPalette.info.opacity(0.12))
                )
            VStack(alignment: .leading, spacing: 4) {
                Text("未检测到 USB iPhone")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("用数据线连接 iPhone 并解锁；如果手机上出现“要信任此电脑吗？”，请点“信任”。连接成功后会自动开始 USB 镜像，解锁或信任后通常几秒内出现。")
                    .font(.system(size: 11))
                    .foregroundStyle(CastDockPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CastDockCardBackground(radius: 14))
    }

    // MARK: - Quick start

    private var quickStartCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CastDockPalette.accent)
                Text("快速开始")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Spacer()
                CastDockPill(text: "无需安装 App", icon: "checkmark.shield", tint: CastDockPalette.accent)
            }

            HStack(alignment: .top, spacing: 16) {
                guideStep(
                    icon: "airplayvideo",
                    tint: CastDockPalette.accent,
                    title: "AirPlay 投屏",
                    text: "控制中心 → 屏幕镜像 → 选择 CastDock 接收端"
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)

                guideStep(
                    icon: "cable.connector",
                    tint: CastDockPalette.info,
                    title: "USB 镜像",
                    text: "数据线连接并解锁，首次连接按提示点“信任”；自动打开独立窗口"
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)

                guideStep(
                    icon: "cursorarrow.motionlines",
                    tint: CastDockPalette.warning,
                    title: "蓝牙控制",
                    text: "辅助触控 → 设备 → 选择本机名称配对"
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(16)
        .background(CastDockCardBackground(radius: 16))
    }

    private func guideStep(icon: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.12))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text(text)
                    .font(.system(size: 10.5))
                    .foregroundStyle(CastDockPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Status helpers

    static func isActive(_ phase: SlotPhase) -> Bool {
        phase == .starting || phase == .advertising || phase == .streaming
    }

    static func slotGlyph(_ phase: SlotPhase) -> String {
        switch phase {
        case .idle: "airplayvideo"
        case .starting: "arrow.triangle.2.circlepath"
        case .advertising: "dot.radiowaves.left.and.right"
        case .streaming: "iphone.gen3.radiowaves.left.and.right"
        case .stopped: "stop.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    static func slotTone(_ phase: SlotPhase) -> Color {
        switch phase {
        case .idle: CastDockPalette.textMuted
        case .starting: CastDockPalette.warning
        case .advertising: CastDockPalette.info
        case .streaming: CastDockPalette.accent
        case .stopped: CastDockPalette.textMuted
        case .failed: CastDockPalette.danger
        }
    }

    static func shortStatus(_ phase: SlotPhase) -> String {
        switch phase {
        case .idle: "未启动"
        case .starting: "正在启动"
        case .advertising: "等待连接"
        case .streaming: "正在投屏"
        case .stopped: "已停止"
        case .failed: "启动失败"
        }
    }
}

// MARK: - Receiver card

@MainActor
private struct ReceiverCard: View {
    let slot: AirPlaySlot
    @ObservedObject var manager: AirPlaySlotManager
    @ObservedObject var coordinator: AirPlaySessionCoordinator

    private var active: Bool { MirrorsPage.isActive(slot.phase) }
    private var tone: Color { MirrorsPage.slotTone(slot.phase) }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            preview
            info
            Rectangle()
                .fill(CastDockPalette.hairline)
                .frame(height: 0.6)
            controls
        }
        .padding(12)
        .background(CastDockCardBackground(radius: 16, emphasized: active))
        .help(tooltip)
    }

    private var preview: some View {
        PhoneScreenPreview(
            tone: tone,
            symbol: MirrorsPage.slotGlyph(slot.phase),
            sourceLabel: "AIRPLAY",
            liveText: liveText,
            liveColor: liveColor,
            statusText: statusLabel,
            statusIcon: statusIcon,
            resolutionText: "\(slot.config.maxWidth)×\(slot.config.maxHeight)"
        )
    }

    private var liveText: String {
        switch slot.phase {
        case .streaming: "LIVE"
        case .starting, .advertising: "WAITING"
        case .failed: "ERROR"
        case .idle, .stopped: "IDLE"
        }
    }

    private var liveColor: Color {
        switch slot.phase {
        case .streaming: CastDockPalette.accent
        case .starting, .advertising: CastDockPalette.warning
        case .failed: CastDockPalette.danger
        case .idle, .stopped: CastDockPalette.textMuted
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                Text(slot.config.serviceName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                    .lineLimit(1)
                if let client = slot.clientName, !client.isEmpty {
                    Text(client)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(CastDockPalette.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(CastDockPalette.accent.opacity(0.11)))
                }
                Spacer(minLength: 0)
            }
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(slot.phase == .failed ? CastDockPalette.danger.opacity(0.9) : CastDockPalette.textSecondary)
                .lineLimit(1)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Image(systemName: coordinator.volume(for: slot.id) == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(CastDockPalette.textSecondary)
                .frame(width: 14)
            Slider(
                value: Binding(
                    get: { Double(coordinator.volume(for: slot.id)) },
                    set: { coordinator.setVolume(Float($0), for: slot.id) }
                ),
                in: 0 ... 1
            )
            .controlSize(.small)
            .tint(CastDockPalette.accent)
            Text("\(Int((coordinator.volume(for: slot.id) * 100).rounded()))%")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(CastDockPalette.textSecondary)
                .frame(width: 30, alignment: .trailing)
            CastDockSlotButton(
                isStop: active,
                isEnabled: true,
                help: active ? "停止 \(slot.config.serviceName)" : "启动 \(slot.config.serviceName)"
            ) {
                if active {
                    manager.stopSlot(id: slot.id)
                } else {
                    manager.startSlot(id: slot.id)
                }
            }
        }
    }

    private var statusLabel: String {
        switch slot.phase {
        case .idle: "未启动"
        case .starting: "启动中"
        case .advertising: "等待连接"
        case .streaming: "投屏中"
        case .stopped: "已停止"
        case .failed: "启动失败"
        }
    }

    private var statusIcon: String {
        switch slot.phase {
        case .idle: "pause.fill"
        case .starting: "arrow.triangle.2.circlepath"
        case .advertising: "dot.radiowaves.left.and.right"
        case .streaming: "dot.radiowaves.left.and.right"
        case .stopped: "stop.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var subtitle: String {
        switch slot.phase {
        case .failed:
            if slot.detail.contains("未找到") {
                return "未找到 UxPlay helper"
            }
            return slot.detail.isEmpty ? "启动失败" : slot.detail
        case .streaming:
            return "UxPlay · 端口 \(slot.config.portBase)"
        case .advertising:
            return "UxPlay · 等待 iPhone 选择此接收端"
        default:
            return "UxPlay · 端口 \(slot.config.portBase)–\(slot.config.portBase + 2)"
        }
    }

    private var tooltip: String {
        var lines = [
            "端口 \(slot.config.portBase)–\(slot.config.portBase + 2)",
            "MAC \(slot.config.deviceMAC)",
            "最大 \(slot.config.maxWidth)×\(slot.config.maxHeight)@\(slot.config.maxFPS)",
            slot.detail,
        ]
        if let deviceID = slot.clientDeviceID, !deviceID.isEmpty {
            lines.append("设备 ID \(deviceID)")
        }
        if let frames = coordinator.decodedFrames[slot.id], frames > 0 {
            lines.append("已解码 \(frames) 帧")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - USB card

@MainActor
private struct USBCard: View {
    let device: USBMirrorDevice
    @ObservedObject var coordinator: AirPlaySessionCoordinator

    private var tone: Color {
        device.isCapturing ? CastDockPalette.info : (device.error == nil ? CastDockPalette.warning : CastDockPalette.danger)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            PhoneScreenPreview(
                tone: tone,
                symbol: "cable.connector",
                sourceLabel: "USB",
                liveText: liveText,
                liveColor: liveColor,
                statusText: device.isCapturing ? "镜像中" : "等待就绪",
                statusIcon: device.isCapturing ? "dot.radiowaves.left.and.right" : "clock",
                resolutionText: nil
            )

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.identity.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(CastDockPalette.textPrimary)
                        .lineLimit(1)
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(device.error == nil ? CastDockPalette.textSecondary : CastDockPalette.danger.opacity(0.9))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                CastDockSlotButton(isStop: true, isEnabled: true, help: "停止 \(device.identity.name)") {
                    coordinator.stopUSBMirror(id: device.id)
                }
            }
        }
        .padding(12)
        .background(CastDockCardBackground(radius: 16, emphasized: device.isCapturing))
    }

    private var liveText: String {
        if device.isCapturing { return "LIVE" }
        return device.error == nil ? "WAITING" : "ERROR"
    }

    private var liveColor: Color {
        if device.isCapturing { return CastDockPalette.accent }
        return device.error == nil ? tone : CastDockPalette.danger
    }

    private var statusText: String {
        if let error = device.error { return error }
        return device.isCapturing ? "AVFoundation · 正在镜像" : "等待设备就绪"
    }
}

// MARK: - Phone screen preview

/// Mini phone-screen mock used by receiver and USB cards, referencing the
/// reference mirror dashboard's device-preview card: gradient stage, centered
/// phone frame with connection glyph/label, status pill, resolution pill and a
/// bottom-left LIVE / WAITING indicator.
private struct PhoneScreenPreview: View {
    let tone: Color
    let symbol: String
    let sourceLabel: String
    let liveText: String
    let liveColor: Color
    let statusText: String
    let statusIcon: String
    let resolutionText: String?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                tone.opacity(0.32),
                                Color(red: 0.045, green: 0.085, blue: 0.095).opacity(0.96),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                Circle()
                    .stroke(tone.opacity(0.14), lineWidth: 1)
                    .frame(width: 104, height: 104)
                    .position(x: geo.size.width * 0.80, y: geo.size.height * 0.42)
                Circle()
                    .stroke(tone.opacity(0.07), lineWidth: 1)
                    .frame(width: 150, height: 150)
                    .position(x: geo.size.width * 0.80, y: geo.size.height * 0.42)

                miniPhone
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
        .frame(height: 118)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(alignment: .topLeading) {
            CastDockPill(text: statusText, icon: statusIcon, tint: tone)
                .padding(8)
        }
        .overlay(alignment: .topTrailing) {
            if let resolutionText {
                CastDockPill(text: resolutionText, tint: Color.white.opacity(0.7), filled: false)
                    .padding(8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 4) {
                Circle()
                    .fill(liveColor)
                    .frame(width: 5, height: 5)
                Text(liveText)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(Color.white.opacity(0.72))
            }
            .padding(.leading, 10)
            .padding(.bottom, 9)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.white.opacity(0.05), lineWidth: 0.5)
        )
    }

    private var miniPhone: some View {
        VStack(spacing: 4) {
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 16, height: 3.5)
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.90))
            Text(sourceLabel)
                .font(.system(size: 6.5, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(Color.white.opacity(0.62))
        }
        .frame(width: 44, height: 82)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.black.opacity(0.34))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.white.opacity(0.26), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.25), radius: 6, x: 0, y: 3)
    }
}
