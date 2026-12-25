import AppKit
import Foundation
import Testing
@testable import CastDockCore

struct M5PackagingTests {
    @Test @MainActor func installedBundleShipsSelfContainedRuntimeLicensesAndSource() throws {
        let appPath = "/Applications/CastDock.app"
        let runtimePath = appPath + "/Contents/Resources/gstreamer"
        guard FileManager.default.fileExists(atPath: runtimePath) else {
            // M5 packaging not installed yet (for example during an early M4 regression).
            return
        }
        let bundle = try #require(Bundle(path: appPath))
        let env = AirPlaySlotManager.helperEnvironment(bundle: bundle, environment: [:])
        #expect(env["GST_PLUGIN_PATH"] == runtimePath + "/lib/gstreamer-1.0")
        #expect(env["GST_PLUGIN_SYSTEM_PATH"] == runtimePath + "/lib/gstreamer-1.0")
        #expect(env["GST_PLUGIN_SCANNER"] == runtimePath + "/libexec/gstreamer-1.0/gst-plugin-scanner")
        #expect(FileManager.default.isExecutableFile(atPath: env["GST_PLUGIN_SCANNER"] ?? ""))
        #expect(env["GST_REGISTRY"]?.hasSuffix("gstreamer-registry.bin") == true)
        #expect(FileManager.default.isExecutableFile(atPath: appPath + "/Contents/Helpers/uxplay"))

        let resources = appPath + "/Contents/Resources"
        #expect(FileManager.default.fileExists(atPath: resources + "/LICENSE"))
        #expect(FileManager.default.fileExists(atPath: resources + "/THIRD_PARTY_NOTICES.md"))
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String == "AppIcon")
        #expect(FileManager.default.fileExists(atPath: resources + "/AppIcon.icns"))
        #expect(NSImage(contentsOfFile: resources + "/AppIcon.icns") != nil)
        #expect(FileManager.default.fileExists(atPath: resources + "/Licenses/GStreamer/VERSIONS.txt"))
        #expect(FileManager.default.fileExists(atPath: resources + "/OpenSource/GStreamer-SOURCES.md"))
        #expect(FileManager.default.fileExists(atPath: resources + "/OpenSource/ThirdParty-Sources-Manifest.md"))
        let openSource = try FileManager.default.contentsOfDirectory(atPath: resources + "/OpenSource")
        #expect(openSource.contains { $0.hasSuffix("-source.tar.gz") })

        let licenseDir = try #require(OpenSourceInfo.licenseDirectory(bundle: bundle))
        let archive = try #require(OpenSourceInfo.sourceArchiveURL(bundle: bundle))
        let sourcesDoc = try #require(OpenSourceInfo.gstreamerSourcesURL(bundle: bundle))
        let projectLicense = try #require(OpenSourceInfo.projectLicenseURL(bundle: bundle))
        #expect(FileManager.default.fileExists(atPath: licenseDir.path))
        #expect(FileManager.default.fileExists(atPath: archive.path))
        #expect(FileManager.default.fileExists(atPath: sourcesDoc.path))
        #expect(FileManager.default.fileExists(atPath: projectLicense.path))
        #expect(OpenSourceInfo.components.count >= 4)
        #expect(OpenSourceInfo.appLicense.contains("General Public License"))
    }
}
