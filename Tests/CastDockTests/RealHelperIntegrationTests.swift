import Foundation
import Testing
@testable import CastDockCore

@MainActor
@Suite(.serialized)
struct RealHelperIntegrationTests {
    private static func projectRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test func startsBundledUxPlayHelperBridgeAndStopsCleanly() async throws {
        let root = Self.projectRoot()
        let helper = root.appendingPathComponent("build/uxplay/uxplay")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            // M0/CI without a locally built UxPlay helper: nothing to launch.
            return
        }
        let gstreamerRuntime = root.appendingPathComponent("build/gstreamer/runtime")
        let hadRoot = ProcessInfo.processInfo.environment[AirPlaySlotManager.gstreamerRootEnvironmentKey] != nil
        if !hadRoot {
            setenv(AirPlaySlotManager.gstreamerRootEnvironmentKey, gstreamerRuntime.path, 1)
        }
        defer {
            if !hadRoot {
                unsetenv(AirPlaySlotManager.gstreamerRootEnvironmentKey)
            }
        }

        let socketDirectory = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("castdock-real-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let socketPath = socketDirectory.appendingPathComponent("airplay-slot-0.sock").path
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: helper,
            socketDirectory: socketDirectory
        )
        manager.startSlot(id: 0)
        defer {
            manager.stopAll()
            try? FileManager.default.removeItem(at: socketDirectory)
        }

        var advertising = false
        for _ in 0 ..< 300 {
            if manager.slot(id: 0)?.phase == .advertising,
               manager.recentHelperOutput(slotID: 0).contains("Initialized server socket(s)")
            {
                advertising = true
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        let state = manager.slot(id: 0)
        let output = manager.recentHelperOutput(slotID: 0)
        #expect(advertising, "helper did not advertise: \(String(describing: state))\n\(output)")
        #expect(output.contains("CastDock bridge listening"))
        #expect(output.contains("using network ports UDP 8200 8201 8202"))
        #expect(output.contains("using user-set MAC address 02:4D:44:55:58:01"))
        #expect(FileManager.default.fileExists(atPath: socketPath))

        manager.stopSlot(id: 0)

        var cleanedUp = false
        for _ in 0 ..< 120 {
            if manager.slot(id: 0)?.phase == .stopped,
               manager.slot(id: 0)?.detail == "UxPlay 已停止",
               manager.recentHelperOutput(slotID: 0).contains("Stopping RAOP Server"),
               !FileManager.default.fileExists(atPath: socketPath)
            {
                cleanedUp = true
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(cleanedUp, "helper did not stop cleanly: \(String(describing: manager.slot(id: 0)))")
        #expect(manager.slot(id: 0)?.detail == "UxPlay 已停止")
    }

    @Test func startsTwoIsolatedUxPlayHelpersWithDistinctPortsAndSockets() async throws {
        let root = Self.projectRoot()
        let helper = root.appendingPathComponent("build/uxplay/uxplay")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        let gstreamerRuntime = root.appendingPathComponent("build/gstreamer/runtime")
        let hadRoot = ProcessInfo.processInfo.environment[AirPlaySlotManager.gstreamerRootEnvironmentKey] != nil
        if !hadRoot {
            setenv(AirPlaySlotManager.gstreamerRootEnvironmentKey, gstreamerRuntime.path, 1)
        }
        defer {
            if !hadRoot {
                unsetenv(AirPlaySlotManager.gstreamerRootEnvironmentKey)
            }
        }

        let socketDirectory = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("castdock-multi-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let manager = AirPlaySlotManager(
            initialSlotCount: 2,
            helperURL: helper,
            socketDirectory: socketDirectory
        )
        manager.startAll()
        defer {
            manager.stopAll()
            try? FileManager.default.removeItem(at: socketDirectory)
        }

        var ready = false
        for _ in 0 ..< 300 {
            let first = manager.slot(id: 0)
            let second = manager.slot(id: 1)
            if first?.phase == .advertising,
               second?.phase == .advertising,
               manager.recentHelperOutput(slotID: 0).contains("Initialized server socket(s)"),
               manager.recentHelperOutput(slotID: 1).contains("Initialized server socket(s)")
            {
                ready = true
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        let firstOutput = manager.recentHelperOutput(slotID: 0)
        let secondOutput = manager.recentHelperOutput(slotID: 1)
        #expect(ready, "two helpers did not start: \(String(describing: manager.slots))\n\(firstOutput)\n\(secondOutput)")
        #expect(firstOutput.contains("using network ports UDP 8200 8201 8202"))
        #expect(firstOutput.contains("using user-set MAC address 02:4D:44:55:58:01"))
        #expect(secondOutput.contains("using network ports UDP 8230 8231 8232"))
        #expect(secondOutput.contains("using user-set MAC address 02:4D:44:55:58:02"))
        #expect(FileManager.default.fileExists(atPath: socketDirectory.appendingPathComponent("airplay-slot-0.sock").path))
        #expect(FileManager.default.fileExists(atPath: socketDirectory.appendingPathComponent("airplay-slot-1.sock").path))

        manager.stopAll()
        var cleanedUp = false
        for _ in 0 ..< 120 {
            let outputs = manager.recentHelperOutput(slotID: 0) + manager.recentHelperOutput(slotID: 1)
            let stopped = manager.slots.allSatisfy { $0.phase == .stopped && $0.detail == "UxPlay 已停止" }
            if stopped && outputs.contains("Stopping RAOP Server") {
                cleanedUp = true
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(cleanedUp)
    }
}
