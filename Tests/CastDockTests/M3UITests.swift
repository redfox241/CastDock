import AppKit
import MetalKit
import Testing
@testable import CastDockCore
@testable import CastDockUI

private struct FakeUSBDiscovery: USBDeviceDiscovering {
    let devices: [DeviceIdentity]
    func currentDevices() -> [DeviceIdentity] { devices }
}

@MainActor
struct M3UITests {
    @Test func mirrorWindowMaximizesRestoresViaButtonAndHeaderDoubleClick() {
        let controller = MirrorVideoWindowController(title: "Slot 1")
        let window = controller.window
        let initial = NSRect(x: 100, y: 100, width: 640, height: 400)
        let maximized = NSRect(x: 0, y: 0, width: 1200, height: 800)
        window.setFrame(initial, display: false)
        window.maximizeFrameProvider = { maximized }
        window.refreshMaximizedState()
        #expect(!window.isMaximized)

        controller.headerView.maximizeButton.performClick(nil)
        #expect(window.isMaximized)
        #expect(window.frame == maximized)
        #expect(controller.headerView.maximizeButton.toolTip == "还原")
        #expect(controller.headerView.maximizeButton.image != nil)

        let doubleClick = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 200, y: 30),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 2,
            pressure: 1
        )!
        controller.headerView.mouseDown(with: doubleClick)
        #expect(!window.isMaximized)
        #expect(window.frame == initial)
        #expect(controller.headerView.maximizeButton.toolTip == "最大化")
        controller.close()
    }

    @Test func headerToolbarDispatchesRemoteActionsAndVolume() {
        var remoteActions: [RemoteControlAction] = []
        var volumes: [Float] = []
        let controller = MirrorVideoWindowController(
            title: "Slot 1 — iPhone",
            initialVolume: 0.5,
            onVolumeChanged: { volumes.append($0) },
            onRemoteAction: { action in
                remoteActions.append(action)
                return false
            }
        )
        let header = controller.headerView
        #expect(header.titleLabel.stringValue == "Slot 1 — iPhone")
        #expect(header.volumeSlider.doubleValue == 0.5)
        #expect(header.volumeValueLabel.stringValue == "50%")
        #expect(header.actionButtons.count == RemoteControlAction.allCases.count)

        header.actionButtons[0].performClick(nil)
        header.actionButtons[2].performClick(nil)
        #expect(remoteActions == [.home, .lock])
        #expect(header.subtitleLabel.stringValue.contains("蓝牙 HID 尚未接入"))

        header.volumeUpButton.performClick(nil)
        #expect(volumes.last != nil)
        #expect(abs((volumes.last ?? 0) - 0.55) < 0.001)
        header.volumeDownButton.performClick(nil)
        #expect(abs((volumes.last ?? 0) - 0.5) < 0.001)

        header.volumeSlider.doubleValue = 0.8
        _ = header.volumeSlider.sendAction(header.volumeSlider.action, to: header.volumeSlider.target)
        #expect(abs((volumes.last ?? 0) - 0.8) < 0.001)
        #expect(header.volumeValueLabel.stringValue == "80%")

        controller.updateVolume(0.25)
        #expect(header.volumeValueLabel.stringValue == "25%")
        controller.updateWarning("检测到同一部手机同时连接 USB 与 AirPlay：iPhone")
        #expect(header.subtitleLabel.stringValue.contains("同一部手机"))
        controller.updateWarning(nil)
        #expect(!header.subtitleLabel.stringValue.contains("同一部手机"))
        controller.close()
    }

    @Test func coordinatorWarnsOnlyForMatchingActiveUSBAndAirPlayPhone() async throws {
        let discovery = FakeUSBDiscovery(devices: [
            DeviceIdentity(name: "Alex\u{2019}s iPhone", identifier: "00008101-001A2B"),
            DeviceIdentity(name: "Carol's iPad", identifier: "00008030-9999"),
        ])
        let monitor = USBDeviceMonitor(discovery: discovery)
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-ui-tests")
        )
        let captureFactory = FakeUSBCaptureFactory()
        let coordinator = AirPlaySessionCoordinator(
            usbMonitor: monitor,
            usbCaptureFactory: captureFactory
        )
        coordinator.attach(to: manager)
        for _ in 0 ..< 100 where !coordinator.usbDevices.contains(where: { $0.isCapturing }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.usbDevices.contains(where: { $0.isCapturing }))
        var handled: [(Int, RemoteControlAction)] = []
        coordinator.remoteControlHandler = { slotID, action in
            handled.append((slotID, action))
            return true
        }
        #expect(coordinator.performRemoteAction(.controlCenter, for: 3))
        #expect(handled.count == 1 && handled[0].0 == 3 && handled[0].1 == .controlCenter)

        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        manager.onBridgeMessage?(0, .clientIdentity(name: "Alex's iPhone", deviceID: "0xa4d1d2800b68"))
        for _ in 0 ..< 100 where coordinator.samePhoneWarnings.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.samePhoneWarnings.count == 1)
        #expect(coordinator.samePhoneWarnings.first?.slotID == 0)
        #expect(coordinator.samePhoneWarnings.first?.message.contains("Alex's iPhone") == true)

        manager.onBridgeMessage?(0, .state(phase: .advertising, detail: "Client disconnected"))
        for _ in 0 ..< 100 where !coordinator.samePhoneWarnings.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.samePhoneWarnings.isEmpty)
        coordinator.shutdown()
    }

    @Test func coordinatorDoesNotWarnForDifferentUSBPhone() async throws {
        let discovery = FakeUSBDiscovery(devices: [
            DeviceIdentity(name: "Bob's iPhone", identifier: "00008101-FFFFFF"),
        ])
        let monitor = USBDeviceMonitor(discovery: discovery)
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-ui-tests")
        )
        let coordinator = AirPlaySessionCoordinator(
            usbMonitor: monitor,
            usbCaptureFactory: FakeUSBCaptureFactory()
        )
        coordinator.attach(to: manager)
        for _ in 0 ..< 100 where !coordinator.usbDevices.contains(where: { $0.isCapturing }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        manager.onBridgeMessage?(0, .state(phase: .streaming, detail: "Mirroring"))
        manager.onBridgeMessage?(0, .clientIdentity(name: "Alex's iPhone", deviceID: "0xa4d1d2800b68"))
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(coordinator.samePhoneWarnings.isEmpty)
        coordinator.shutdown()
    }
}
