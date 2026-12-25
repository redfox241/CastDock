import AppKit
import CastDockCore
import SwiftUI

@MainActor
struct SettingsPage: View {
    var onShowLicenses: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                aboutCard

                HStack(alignment: .top, spacing: 14) {
                    componentsCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    distributionCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("设置")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(CastDockPalette.textPrimary)
            Text("版本、运行组件与开源许可。")
                .font(.system(size: 12.5))
                .foregroundStyle(CastDockPalette.textSecondary)
        }
        .padding(.vertical, 2)
        .overlay(WindowDragArea())
        .help("拖动移动窗口，双击最大化或恢复")
    }

    private var aboutCard: some View {
        HStack(alignment: .center, spacing: 14) {
            BrandMark(size: 46)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("CastDock")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(CastDockPalette.textPrimary)
                    CastDockPill(text: "版本 \(AppInfo.version)", tint: CastDockPalette.info)
                }
                Text("基于 UxPlay 的 macOS 多机投屏与蓝牙控制工具。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(CastDockPalette.textSecondary)
            }
            Spacer(minLength: 8)
            Button {
                onShowLicenses()
            } label: {
                Label("许可与源码", systemImage: "doc.text")
            }
            .buttonStyle(CastDockButtonStyle(kind: .primary))
        }
        .padding(16)
        .background(CastDockCardBackground(radius: 16, emphasized: true))
    }

    private var componentsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(icon: "shippingbox", tint: CastDockPalette.info, title: "运行组件")

            VStack(spacing: 0) {
                componentRow(
                    icon: "airplayvideo",
                    tint: CastDockPalette.accent,
                    title: "UxPlay 1.74",
                    text: "AirPlay 协议与媒体管线 helper",
                    pill: "GPLv3",
                    pillTint: CastDockPalette.accent
                )
                rowDivider
                componentRow(
                    icon: "waveform",
                    tint: CastDockPalette.info,
                    title: "GStreamer 1.28.10",
                    text: "自包含最小运行时",
                    pill: "内置",
                    pillTint: CastDockPalette.info
                )
                rowDivider
                componentRow(
                    icon: "cpu",
                    tint: CastDockPalette.warning,
                    title: "Apple 原生框架",
                    text: "VideoToolbox · Metal · AVAudioEngine",
                    pill: "系统",
                    pillTint: CastDockPalette.warning
                )
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CastDockCardBackground(radius: 16))
    }

    private var distributionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(icon: "shippingbox.and.arrow.backward", tint: CastDockPalette.accent, title: "分发与许可")

            VStack(spacing: 0) {
                resourceRow("许可证", "GPLv3", tint: CastDockPalette.accent)
                rowDivider
                resourceRow("源码归档", "CastDock + UxPlay", tint: CastDockPalette.info)
                rowDivider
                resourceRow("第三方许可", "GStreamer 等", tint: CastDockPalette.textSecondary)
            }

            HStack(spacing: 8) {
                Button {
                    if let url = OpenSourceInfo.openSourceDirectory() {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("源码目录", systemImage: "folder")
                }
                .buttonStyle(CastDockButtonStyle(kind: .secondary))
                .disabled(OpenSourceInfo.openSourceDirectory() == nil)

                Button {
                    if let url = OpenSourceInfo.licenseDirectory() {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("GStreamer 许可", systemImage: "doc.text")
                }
                .buttonStyle(CastDockButtonStyle(kind: .secondary))
                .disabled(OpenSourceInfo.licenseDirectory() == nil)
            }
            .padding(.top, 2)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CastDockCardBackground(radius: 16))
    }

    private func cardHeader(icon: String, tint: Color, title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(CastDockPalette.textPrimary)
            Spacer(minLength: 0)
        }
    }

    private func componentRow(
        icon: String,
        tint: Color,
        title: String,
        text: String,
        pill: String,
        pillTint: Color
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(tint.opacity(0.11))
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text(text)
                    .font(.system(size: 10.5))
                    .foregroundStyle(CastDockPalette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            CastDockPill(text: pill, tint: pillTint)
        }
        .padding(.vertical, 8)
    }

    private func resourceRow(_ title: String, _ value: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CastDockPalette.textSecondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.vertical, 9)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(CastDockPalette.hairline)
            .frame(height: 0.6)
    }
}
