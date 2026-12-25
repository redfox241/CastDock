import Foundation

public struct OpenSourceComponent: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let license: String
    public let note: String

    public init(name: String, license: String, note: String) {
        self.name = name
        self.license = license
        self.note = note
    }
}

/// Metadata and resource discovery for the in-app license/source page.
public enum OpenSourceInfo {
    public static let appLicense = "GNU General Public License v3.0"
    public static let appLicenseShort = "GPLv3"

    public static let components: [OpenSourceComponent] = [
        OpenSourceComponent(
            name: "CastDock",
            license: "GPLv3",
            note: "本项目原生 Swift/AppKit/Metal/AVFoundation 代码与构建脚本"
        ),
        OpenSourceComponent(
            name: "UxPlay 1.74",
            license: "GPLv3（lib/ 部分 LGPL-2.1+）",
            note: "AirPlay 协议与 GStreamer 管线；含 third_party/patches 中的 Bridge 补丁"
        ),
        OpenSourceComponent(
            name: "GStreamer 1.28.10",
            license: "LGPL / GPL（随附完整许可文本）",
            note: "自包含最小 runtime：26 个库 + 12 个插件；许可见 Licenses/GStreamer"
        ),
        OpenSourceComponent(
            name: "FFmpeg 7.1 / GLib 2.82.4 / PCRE2 / ORC / libffi 等",
            license: "LGPL / BSD / MIT 等",
            note: "GStreamer 依赖闭包；对应版本与许可文本见 Licenses/GStreamer/VERSIONS.txt"
        ),
        OpenSourceComponent(
            name: "Apple 系统框架",
            license: "Apple SDK 条款",
            note: "SwiftUI/AppKit/AVFoundation/Metal/VideoToolbox/CoreBluetooth 等，不包含 Apple 二进制"
        ),
    ]

    public static func resourcesRoot(bundle: Bundle = .main) -> URL? {
        bundle.resourceURL
    }

    public static func licenseDirectory(bundle: Bundle = .main) -> URL? {
        resourcesRoot(bundle: bundle)?.appendingPathComponent("Licenses/GStreamer", isDirectory: true)
    }

    public static func openSourceDirectory(bundle: Bundle = .main) -> URL? {
        resourcesRoot(bundle: bundle)?.appendingPathComponent("OpenSource", isDirectory: true)
    }

    public static func projectLicenseURL(bundle: Bundle = .main) -> URL? {
        resourcesRoot(bundle: bundle)?.appendingPathComponent("LICENSE")
    }

    public static func thirdPartyNoticesURL(bundle: Bundle = .main) -> URL? {
        resourcesRoot(bundle: bundle)?.appendingPathComponent("THIRD_PARTY_NOTICES.md")
    }

    public static func gstreamerSourcesURL(bundle: Bundle = .main) -> URL? {
        openSourceDirectory(bundle: bundle)?.appendingPathComponent("GStreamer-SOURCES.md")
    }

    public static func sourceArchiveURL(bundle: Bundle = .main) -> URL? {
        guard let directory = openSourceDirectory(bundle: bundle),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
              )
        else {
            return nil
        }
        return entries.first { $0.lastPathComponent.hasSuffix("-source.tar.gz") }
    }
}
