import AppKit
import MetalKit
import Testing
@testable import CastDockCore
@testable import CastDockUI

@MainActor
struct M2UITests {
    @Test func coordinatorDefaultsVolumeToHalfPerSlot() {
        let manager = AirPlaySlotManager(
            initialSlotCount: 2,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-ui-tests")
        )
        let coordinator = AirPlaySessionCoordinator()
        coordinator.attach(to: manager)
        #expect(coordinator.volume(for: 0) == 0.5)
        #expect(coordinator.volume(for: 1) == 0.5)
        coordinator.setVolume(0.25, for: 0)
        #expect(coordinator.volume(for: 0) == 0.25)
        #expect(coordinator.volume(for: 1) == 0.5)
        coordinator.setVolume(2.0, for: 1)
        #expect(coordinator.volume(for: 1) == 1.0)
        coordinator.shutdown()
    }

    @Test func windowControllerCreatesIndependentMetalWindows() {
        let first = MirrorVideoWindowController(title: "Slot 1")
        let second = MirrorVideoWindowController(title: "Slot 2")
        #expect(first.window !== second.window)
        #expect(first.window.contentView?.subviews.contains(where: { $0 is MTKView }) == true)
        #expect(first.renderer != nil)
        first.updateTitle("Slot 1 — iPhone")
        #expect(first.window.title == "Slot 1 — iPhone")
        first.close()
        second.close()
    }

    @Test func coordinatorRoutesSimulatedBridgeFramesToDecoderAndResetsOnDisconnect() async throws {
        let stream = try SyntheticVideoFactory.makeH264(frameCount: 4, width: 128, height: 96)
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-ui-tests")
        )
        let coordinator = AirPlaySessionCoordinator()
        coordinator.attach(to: manager)
        coordinator.setVolume(0.4, for: 0)
        #expect(coordinator.volume(for: 0) == 0.4)

        // Drive the exact callback BridgeClient invokes from its read queue.
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        manager.onBridgeMessage?(0, .clientIdentity(name: "iPhone-Test", deviceID: "0xabc"))
        manager.onBridgeMessage?(0, .videoConfig(
            width: stream.format.width,
            height: stream.format.height,
            codec: stream.format.codec,
            extradata: stream.format.extradata
        ))
        for frame in stream.frames {
            manager.onBridgeMessage?(0, .videoFrame(
                presentationTime: frame.pts,
                isKeyframe: frame.isKeyframe,
                payload: frame.annexB
            ))
        }

        for _ in 0 ..< 300 where coordinator.decodedFrames[0] != stream.frames.count {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.decodedFrames[0] == stream.frames.count)

        manager.onBridgeMessage?(0, .state(phase: .advertising, detail: "Client disconnected"))
        for _ in 0 ..< 100 where coordinator.decodedFrames[0] != 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.decodedFrames[0] == 0)
        coordinator.shutdown()
    }
}
