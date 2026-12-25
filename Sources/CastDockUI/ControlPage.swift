import AppKit
import CastDockCore
import SwiftUI

@MainActor
struct ControlPage: View {
    @ObservedObject var coordinator: AirPlaySessionCoordinator
    var onShowGuide: () -> Void

    @State private var copiedName = false

    static func bluetoothTone(_ state: BLEHIDState) -> Color {
        switch state {
        case .ready: CastDockPalette.accent
        case .advertising: CastDockPalette.info
        case .error, .poweredOff, .unauthorized, .unsupported: CastDockPalette.warning
        case .idle: CastDockPalette.textMuted
        }
    }

    static func bluetoothShortState(_ state: BLEHIDState) -> String {
        switch state {
        case .idle: "未启动"
        case .poweredOff: "蓝牙关闭"
        case .unauthorized: "无权限"
        case .unsupported: "不支持"
        case .advertising: "等待连接"
        case .ready: "已连接"
        case .error: "异常"
        }
    }

    static func bluetoothHint(_ state: BLEHIDState) -> String {
        switch state {
        case .idle: "蓝牙服务尚未启动。"
        case .advertising: "在 iPhone 的 辅助触控 → 设备 中选择广播名称连接。"
        case .ready: "可以直接在投影窗口内操作已配对的 iPhone。"
        case .poweredOff: "请先打开 Mac 蓝牙。"
        case .unauthorized: "请在系统设置中允许 CastDock 使用蓝牙。"
        case .unsupported: "当前 Mac 不支持蓝牙外设模式。"
        case let .error(message): message
        }
    }

    private var tone: Color { Self.bluetoothTone(coordinator.bluetoothState) }
    private var isReady: Bool { coordinator.bluetoothState == .ready }
    private var advertisedName: String { BLEHIDPeripheral.defaultAdvertisedName() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                statusCard

                HStack(alignment: .top, spacing: 14) {
                    capabilitiesCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    pairingCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }

                broadcastCard
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .scrollIndicators(.never)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("控制")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("用 Mac 的鼠标、触控板和键盘操作 iPhone。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(CastDockPalette.textSecondary)
            }
            .padding(.vertical, 2)
            .overlay(WindowDragArea())
            .help("拖动移动窗口，双击最大化或恢复")
            Spacer(minLength: 12)
        }
    }

    private var statusCard: some View {
        ViewThatFits(in: .horizontal) {
            statusCardWide
            statusCardStacked
        }
    }

    private var statusCardWide: some View {
        HStack(alignment: .center, spacing: 14) {
            statusIconTile
            statusTextBlock
            Spacer(minLength: 8)
            rebroadcastButton
        }
        .statusCardChrome(tone: tone, ready: isReady)
    }

    private var statusCardStacked: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                statusIconTile
                statusTextBlock
            }
            rebroadcastButton
        }
        .statusCardChrome(tone: tone, ready: isReady)
    }

    private var statusIconTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(tone.opacity(0.13))
                .frame(width: 48, height: 48)
            Circle()
                .stroke(tone.opacity(0.22), lineWidth: 1)
                .frame(width: 32, height: 32)
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tone)
        }
    }

    private var statusTextBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("蓝牙 HID 控制")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                CastDockPill(
                    text: Self.bluetoothShortState(coordinator.bluetoothState),
                    tint: tone
                )
            }
            Text(Self.bluetoothHint(coordinator.bluetoothState))
                .font(.system(size: 11.5))
                .foregroundStyle(CastDockPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rebroadcastButton: some View {
        Button {
            coordinator.restartBluetooth()
        } label: {
            Label("重新广播", systemImage: "arrow.clockwise")
        }
        .buttonStyle(CastDockButtonStyle(kind: isReady ? .secondary : .primary))
        .disabled(coordinator.bleHID == nil)
    }

    private var capabilitiesCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardHeader(icon: "cursorarrow.motionlines", tint: CastDockPalette.accent, title: "输入能力", pill: isReady ? "已启用" : "等待连接", pillTint: isReady ? CastDockPalette.accent : CastDockPalette.textMuted)

            VStack(alignment: .leading, spacing: 0) {
                capabilityRow(icon: "cursorarrow.click.2", title: "指针与拖动", text: "在投影窗口内点击或按住拖动")
                rowDivider
                capabilityRow(icon: "scroll", title: "滚轮", text: "触控板双指或鼠标滚轮滚动")
                rowDivider
                capabilityRow(icon: "keyboard", title: "键盘输入", text: "直接键入文字，⌘ 快捷键保留给 Mac")
                rowDivider
                capabilityRow(icon: "button.programmable", title: "远程按键", text: "窗口头部的主屏幕、切换器、锁定等")
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CastDockCardBackground(radius: 16))
    }

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardHeader(icon: "iphone.gen3", tint: CastDockPalette.info, title: "配对步骤", pill: "辅助触控", pillTint: CastDockPalette.info)

            VStack(alignment: .leading, spacing: 10) {
                step(1, "在 iPhone 打开 设置 → 辅助功能 → 触控 → 辅助触控。")
                step(2, "进入 辅助触控 → 设备 → 蓝牙设备，选择「\(advertisedName)」并配对。")
                step(3, "状态变为已连接后，直接在投影窗口内操作。")
            }

            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "arrow.counterclockwise.circle")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(CastDockPalette.warning)
                    .frame(width: 13)
                Text("曾配对旧版：先在蓝牙设备列表忽略旧设备，再重新广播并配对。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CastDockPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)

            Spacer(minLength: 6)

            HStack {
                Button {
                    onShowGuide()
                } label: {
                    Label("打开配对帮助", systemImage: "questionmark.circle")
                }
                .buttonStyle(CastDockButtonStyle(kind: .secondary))
                Spacer(minLength: 0)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CastDockCardBackground(radius: 16))
    }

    private var broadcastCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardHeader(icon: "antenna.radiowaves.left.and.right", tint: CastDockPalette.info, title: "广播信息", pill: "HOGP", pillTint: CastDockPalette.textSecondary)

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("广播名称")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(CastDockPalette.textSecondary)
                        .frame(width: 68, alignment: .leading)
                    Text(advertisedName)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(CastDockPalette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(advertisedName, forType: .string)
                        copiedName = true
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_400_000_000)
                            copiedName = false
                        }
                    } label: {
                        Label(copiedName ? "已复制" : "复制", systemImage: copiedName ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(CastDockButtonStyle(kind: .ghost))
                }
                .padding(.vertical, 9)

                rowDivider

                HStack(spacing: 10) {
                    Text("服务 UUID")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(CastDockPalette.textSecondary)
                        .frame(width: 68, alignment: .leading)
                    Text("HID 0x1812")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(CastDockPalette.textPrimary.opacity(0.9))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 9)

                rowDivider

                HStack(alignment: .center, spacing: 10) {
                    Text("报告布局")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(CastDockPalette.textSecondary)
                        .frame(width: 68, alignment: .leading)
                    HStack(spacing: 6) {
                        CastDockPill(text: "1 指针", tint: CastDockPalette.accent)
                        CastDockPill(text: "2 键盘", tint: CastDockPalette.info)
                        CastDockPill(text: "3 LED", tint: CastDockPalette.textSecondary)
                        CastDockPill(text: "4 媒体", tint: CastDockPalette.warning)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CastDockCardBackground(radius: 16))
    }

    private func cardHeader(icon: String, tint: Color, title: String, pill: String, pillTint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(CastDockPalette.textPrimary)
            Spacer(minLength: 0)
            CastDockPill(text: pill, tint: pillTint)
        }
    }

    private func capabilityRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isReady ? CastDockPalette.accent : CastDockPalette.textSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((isReady ? CastDockPalette.accent : CastDockPalette.textSecondary).opacity(0.10))
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text(text)
                    .font(.system(size: 10.5))
                    .foregroundStyle(CastDockPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: isReady ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isReady ? CastDockPalette.accent : CastDockPalette.textMuted.opacity(0.7))
        }
        .padding(.vertical, 7)
    }

    private func step(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text("\(index)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(CastDockPalette.info)
                .frame(width: 18, height: 18)
                .background(Circle().fill(CastDockPalette.info.opacity(0.12)))
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(CastDockPalette.textPrimary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(CastDockPalette.hairline)
            .frame(height: 0.6)
    }
}

/// On-demand pairing walkthrough opened from the control page or sidebar.
@MainActor
struct PairingGuideView: View {
    @Environment(\.dismiss) private var dismiss
    let state: BLEHIDState

    private var advertisedName: String {
        BLEHIDPeripheral.defaultAdvertisedName()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(CastDockPalette.info.opacity(0.14))
                        .frame(width: 38, height: 38)
                    Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(CastDockPalette.info)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("连接 iPhone")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(CastDockPalette.textPrimary)
                    Text("当前状态：\(state.displayName)")
                        .font(.system(size: 11))
                        .foregroundStyle(CastDockPalette.textSecondary)
                }
                Spacer()
                CastDockIconButton(systemName: "xmark", help: "关闭") { dismiss() }
            }

            VStack(alignment: .leading, spacing: 11) {
                step(1, "在 iPhone 打开 设置 → 辅助功能 → 触控 → 辅助触控。")
                step(2, "进入 辅助触控 → 设备 → 蓝牙设备，选择「\(advertisedName)」并配对。")
                step(3, "显示已连接后，在投影窗口内点击、拖动、滚动或输入文字。")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CastDockCardBackground(radius: 13))

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.counterclockwise.circle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(CastDockPalette.warning)
                    .frame(width: 14)
                Text("曾配对过旧版 CastDock 或其他蓝牙键鼠工具：先在蓝牙设备列表中忽略旧设备，回到主窗口点“重新广播”，再重新配对一次。")
                    .font(.system(size: 11))
                    .foregroundStyle(CastDockPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("完成")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.82))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(CastDockPalette.accent))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 430)
        .background(CastDockSheetBackground())
    }

    private func step(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(index)")
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(CastDockPalette.accent)
                .frame(width: 18, height: 18)
                .background(Circle().fill(CastDockPalette.accent.opacity(0.13)))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(CastDockPalette.textPrimary.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension View {
    func statusCardChrome(tone: Color, ready: Bool) -> some View {
        self
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CastDockCardBackground(radius: 16, emphasized: ready))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(tone.opacity(ready ? 0.85 : 0.45))
                    .frame(width: 2.5)
                    .padding(.vertical, 18)
                    .padding(.leading, 0.5)
            }
    }
}
