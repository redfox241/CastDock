import Foundation
import Testing
@testable import CastDockCore
@testable import CastDockUI

/// Fake discovery whose devices only appear after the asynchronous CoreMediaIO
/// preparation step, like real iPhones over USB.
private final class FakePreparedUSBDiscovery: USBDeviceDiscovering, @unchecked Sendable {
    private let lock = NSLock()
    private let initialDevices: [DeviceIdentity]
    private let preparedDevices: [DeviceIdentity]
    private let prepareDelayNanoseconds: UInt64
    private var prepared = false
    private var prepareCallCount = 0
    private var authorized: Bool

    init(
        initial: [DeviceIdentity],
        afterPrepare: [DeviceIdentity],
        prepareResult: Bool = true,
        prepareDelayNanoseconds: UInt64 = 40_000_000
    ) {
        initialDevices = initial
        preparedDevices = afterPrepare
        authorized = prepareResult
        self.prepareDelayNanoseconds = prepareDelayNanoseconds
    }

    func prepare() async -> Bool {
        lock.withLock { prepareCallCount += 1 }
        try? await Task.sleep(nanoseconds: prepareDelayNanoseconds)
        lock.withLock { prepared = true }
        return lock.withLock { authorized }
    }

    func currentDevices() -> [DeviceIdentity] {
        lock.withLock { prepared ? preparedDevices : initialDevices }
    }

    var isCameraAuthorized: Bool {
        lock.withLock { authorized }
    }

    var prepareCalls: Int {
        lock.withLock { prepareCallCount }
    }

    func setAuthorized(_ value: Bool) {
        lock.withLock { authorized = value }
    }
}

/// Mutable discovery for driving coordinator tests after setup (for example to
/// publish a device only once the retry delay has been configured).
private final class MutableUSBDiscovery: USBDeviceDiscovering, @unchecked Sendable {
    private let lock = NSLock()
    private var devicesStorage: [DeviceIdentity]

    init(devices: [DeviceIdentity] = []) {
        devicesStorage = devices
    }

    func prepare() async -> Bool { true }

    func currentDevices() -> [DeviceIdentity] {
        lock.withLock { devicesStorage }
    }

    var isCameraAuthorized: Bool { true }

    func setDevices(_ devices: [DeviceIdentity]) {
        lock.withLock { devicesStorage = devices }
    }
}

/// Fails the first N start() calls on the same controller instance, then
/// succeeds — matching a transient iPhone locked / not-yet-ready state.
private final class FlakyUSBCaptureController: USBCaptureSessionControlling, @unchecked Sendable {
    let identity: DeviceIdentity
    private let failuresBeforeSuccess: Int
    private let lock = NSLock()
    private var _events = USBCaptureEvents()
    private var _isCapturing = false
    private var attemptCount = 0

    init(identity: DeviceIdentity, failuresBeforeSuccess: Int) {
        self.identity = identity
        self.failuresBeforeSuccess = failuresBeforeSuccess
    }

    var events: USBCaptureEvents {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _events
        }
        set {
            lock.lock()
            _events = newValue
            lock.unlock()
        }
    }

    var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isCapturing
    }

    var attempts: Int {
        lock.lock()
        defer { lock.unlock() }
        return attemptCount
    }

    func start() throws {
        lock.lock()
        attemptCount += 1
        let attempt = attemptCount
        lock.unlock()
        if attempt <= failuresBeforeSuccess {
            throw USBCaptureError.noVideoFrames
        }
        lock.lock()
        _isCapturing = true
        lock.unlock()
        events.onCaptureStateChanged?(true)
    }

    func stop() {
        lock.lock()
        let wasCapturing = _isCapturing
        _isCapturing = false
        lock.unlock()
        if wasCapturing {
            events.onCaptureStateChanged?(false)
        }
    }
}

private final class FlakyUSBCaptureFactory: USBCaptureSessionCreating, @unchecked Sendable {
    private let failuresBeforeSuccess: Int
    private let lock = NSLock()
    private var controllers: [FlakyUSBCaptureController] = []

    init(failuresBeforeSuccess: Int) {
        self.failuresBeforeSuccess = failuresBeforeSuccess
    }

    func makeController(for identity: DeviceIdentity) -> any USBCaptureSessionControlling {
        let controller = FlakyUSBCaptureController(
            identity: identity,
            failuresBeforeSuccess: failuresBeforeSuccess
        )
        lock.withLock { controllers.append(controller) }
        return controller
    }

    var totalAttempts: Int {
        lock.withLock { controllers.reduce(0) { $0 + $1.attempts } }
    }

    var controllerCount: Int {
        lock.withLock { controllers.count }
    }
}

struct USBDiscoveryPreparationTests {
    @Test func monitorDiscoversDevicesExposedAfterPreparation() async throws {
        let expected = DeviceIdentity(name: "iPhone USB", identifier: "usb-prepared-001")
        let discovery = FakePreparedUSBDiscovery(initial: [], afterPrepare: [expected])
        let monitor = await MainActor.run { USBDeviceMonitor(discovery: discovery) }
        let initiallyEmpty = await MainActor.run { monitor.devices.isEmpty }
        #expect(initiallyEmpty)

        for _ in 0 ..< 100 {
            let devices = await MainActor.run { monitor.devices }
            if !devices.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let devices = await MainActor.run { monitor.devices }
        #expect(devices == [expected])
        #expect(discovery.prepareCalls == 1)
    }

    @Test func monitorWaitsForCameraAuthorizationBeforeEnumerating() async throws {
        let expected = DeviceIdentity(name: "iPhone USB", identifier: "usb-auth-001")
        let discovery = FakePreparedUSBDiscovery(
            initial: [expected],
            afterPrepare: [expected],
            prepareResult: false,
            prepareDelayNanoseconds: 10_000_000
        )
        let monitor = await MainActor.run { USBDeviceMonitor(discovery: discovery) }
        #expect(await MainActor.run { !monitor.cameraAuthorized })
        #expect(await MainActor.run { monitor.devices.isEmpty })

        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(await MainActor.run { !monitor.cameraAuthorized })
        #expect(await MainActor.run { monitor.devices.isEmpty })

        // Granting Camera access and refreshing (the 2s timer does this in
        // the app) must discover devices without restarting the app.
        discovery.setAuthorized(true)
        await MainActor.run { monitor.refresh() }
        #expect(await MainActor.run { monitor.cameraAuthorized })
        #expect(await MainActor.run { monitor.devices } == [expected])
    }

    @Test func cameraPermissionErrorExplainsHowToFixIt() {
        let message = USBCaptureError.cameraPermissionDenied.localizedDescription
        #expect(message.contains("相机权限"))
        #expect(message.contains("相机"))
        #expect(USBCaptureError.deviceNotFound.localizedDescription.contains("信任"))
        #expect(USBCaptureError.noVideoFrames.localizedDescription.contains("解锁"))
    }
}

@MainActor
struct USBMirroringCoordinatorTests {
    @Test func usbMirroringRunsIndependentlyOfAirPlayAndRescans() async throws {
        let discovery = M4USBDiscovery(devices: [
            DeviceIdentity(name: "USB iPhone", identifier: "usb-001"),
        ])
        let monitor = USBDeviceMonitor(discovery: discovery)
        let factory = FakeUSBCaptureFactory()
        let coordinator = AirPlaySessionCoordinator(usbMonitor: monitor, usbCaptureFactory: factory)

        for _ in 0 ..< 100 where !coordinator.usbDevices.contains(where: \.isCapturing) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.usbDevices.count == 1)
        #expect(coordinator.usbDevices.first?.isCapturing == true)
        #expect(coordinator.usbWindowCount == 1)

        // Attaching AirPlay slots and stopping AirPlay must not tear down or
        // otherwise disturb the independent USB mirroring session.
        let manager = AirPlaySlotManager(
            initialSlotCount: 1,
            helperURL: nil,
            socketDirectory: URL(fileURLWithPath: "/tmp/castdock-usb-independent-tests")
        )
        coordinator.attach(to: manager)
        manager.stopAll()
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(coordinator.usbDevices.count == 1)
        #expect(coordinator.usbDevices.first?.isCapturing == true)
        #expect(coordinator.usbWindowCount == 1)

        // Closing/stopping the USB session can be recovered via rescan even
        // when the device list did not change.
        let id = try #require(coordinator.usbDevices.first?.id)
        coordinator.stopUSBMirror(id: id)
        #expect(coordinator.usbDevices.isEmpty)
        #expect(coordinator.usbWindowCount == 0)

        coordinator.rescanUSBMirroring()
        for _ in 0 ..< 100 where !coordinator.usbDevices.contains(where: \.isCapturing) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.usbDevices.count == 1)
        #expect(coordinator.usbDevices.first?.isCapturing == true)
        #expect(coordinator.usbWindowCount == 1)
        coordinator.shutdown()
    }

    @Test func coordinatorAutomaticallyRetriesFailedUSBSessions() async throws {
        let discovery = MutableUSBDiscovery()
        let monitor = USBDeviceMonitor(discovery: discovery)
        let factory = FlakyUSBCaptureFactory(failuresBeforeSuccess: 1)
        let coordinator = AirPlaySessionCoordinator(usbMonitor: monitor, usbCaptureFactory: factory)
        coordinator.usbAutoRetryDelay = 0.05

        discovery.setDevices([DeviceIdentity(name: "USB iPhone", identifier: "usb-flaky")])
        monitor.refresh()

        for _ in 0 ..< 200 where !(coordinator.usbDevices.first?.isCapturing ?? false) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(factory.totalAttempts == 2)
        // Retry reuses the same controller/window rather than closing it.
        #expect(factory.controllerCount == 1)
        #expect(coordinator.usbDevices.count == 1)
        #expect(coordinator.usbDevices.first?.isCapturing == true)
        #expect(coordinator.usbDevices.first?.error == nil)
        coordinator.shutdown()
    }

    @Test func userStoppingFailedSessionDoesNotAutoRestart() async throws {
        let discovery = MutableUSBDiscovery()
        let monitor = USBDeviceMonitor(discovery: discovery)
        let factory = FlakyUSBCaptureFactory(failuresBeforeSuccess: 5)
        let coordinator = AirPlaySessionCoordinator(usbMonitor: monitor, usbCaptureFactory: factory)
        coordinator.usbAutoRetryDelay = 0.05

        discovery.setDevices([DeviceIdentity(name: "USB iPhone", identifier: "usb-stop")])
        monitor.refresh()
        for _ in 0 ..< 100 where coordinator.usbDevices.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let id = try #require(coordinator.usbDevices.first?.id)
        #expect(coordinator.usbDevices.first?.isCapturing == false)
        coordinator.stopUSBMirror(id: id)
        #expect(coordinator.usbDevices.isEmpty)

        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(coordinator.usbDevices.isEmpty)
        #expect(coordinator.usbWindowCount == 0)
        #expect(factory.totalAttempts == 1)
        coordinator.shutdown()
    }
}
