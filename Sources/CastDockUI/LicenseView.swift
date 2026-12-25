import AppKit
import CastDockCore
import SwiftUI

@MainActor
public struct LicenseView: View {
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        ZStack {
            CastDockSheetBackground()

            VStack(alignment: .leading, spacing: 16) {
                header

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        componentsSection
                        resourcesSection
                    }
                }
                .scrollIndicators(.never)

                HStack(spacing: 8) {
                    footerButton("打开源码目录", systemName: "folder") {
                        if let url = OpenSourceInfo.openSourceDirectory() {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .disabled(OpenSourceInfo.openSourceDirectory() == nil)

                    footerButton("GStreamer 许可", systemName: "doc.text") {
                        if let url = OpenSourceInfo.licenseDirectory() {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .disabled(OpenSourceInfo.licenseDirectory() == nil)

                    Spacer()

                    Text("GPLv3 · 分发时附带完整对应源码")
                        .font(.system(size: 10.5))
                        .foregroundStyle(CastDockPalette.textMuted)
                }
            }
            .padding(22)
        }
        .frame(width: 600, height: 540)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(CastDockPalette.accent.opacity(0.13))
                    .frame(width: 38, height: 38)
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(CastDockPalette.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("开源许可与源码")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(CastDockPalette.textPrimary)
                Text("CastDock · \(OpenSourceInfo.appLicense)")
                    .font(.system(size: 11))
                    .foregroundStyle(CastDockPalette.textSecondary)
            }
            Spacer()
            CastDockIconButton(systemName: "xmark", help: "关闭") { dismiss() }
        }
    }

    private var componentsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("组件")
            VStack(spacing: 0) {
                ForEach(Array(OpenSourceInfo.components.enumerated()), id: \.element.id) { index, component in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 7) {
                                Text(component.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(CastDockPalette.textPrimary)
                                Text(component.license)
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(CastDockPalette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(CastDockPalette.accent.opacity(0.11)))
                            }
                            Text(component.note)
                                .font(.system(size: 11))
                                .foregroundStyle(CastDockPalette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 9)
                    if index < OpenSourceInfo.components.count - 1 {
                        Rectangle().fill(CastDockPalette.hairline).frame(height: 0.6)
                    }
                }
            }
            .padding(.horizontal, 13)
            .background(CastDockCardBackground(radius: 13))
        }
    }

    private var resourcesSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionTitle("随 App 分发")
            VStack(spacing: 0) {
                resourceRow("许可证", OpenSourceInfo.projectLicenseURL())
                divider
                resourceRow("第三方声明", OpenSourceInfo.thirdPartyNoticesURL())
                divider
                resourceRow("GStreamer 许可", OpenSourceInfo.licenseDirectory())
                divider
                resourceRow("项目与 UxPlay 源码", OpenSourceInfo.sourceArchiveURL())
                divider
                resourceRow("GStreamer 源码说明", OpenSourceInfo.gstreamerSourcesURL())
            }
            .padding(.horizontal, 13)
            .background(CastDockCardBackground(radius: 13))
        }
    }

    private var divider: some View {
        Rectangle().fill(CastDockPalette.hairline).frame(height: 0.6)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(CastDockPalette.textMuted)
            .padding(.leading, 2)
    }

    private func resourceRow(_ title: String, _ url: URL?) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CastDockPalette.textSecondary)
                .frame(width: 132, alignment: .leading)
            Text(url?.lastPathComponent ?? "未找到")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(url == nil ? CastDockPalette.warning : CastDockPalette.textPrimary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    private func footerButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(CastDockPalette.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.055))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
