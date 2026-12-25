import CoreMedia
import CoreVideo
import Foundation
@testable import CastDockCore

final class FakeUSBCaptureFactory: USBCaptureSessionCreating, @unchecked Sendable {
    let startError: Error?
    private let lock = NSLock()
    private var _controllers: [FakeUSBCaptureController] = []

    init(startError: Error? = nil) {
        self.startError = startError
    }

    func makeController(for identity: DeviceIdentity) -> any USBCaptureSessionControlling {
        let controller = FakeUSBCaptureController(identity: identity, startError: startError)
        lock.lock()
        _controllers.append(controller)
        lock.unlock()
        return controller
    }

    var controllers: [FakeUSBCaptureController] {
        lock.lock()
        defer { lock.unlock() }
        return _controllers
    }
}

final class FakeUSBCaptureController: USBCaptureSessionControlling, @unchecked Sendable {
    let identity: DeviceIdentity
    let startError: Error?
    private let lock = NSLock()
    private var _events = USBCaptureEvents()
    private var _isCapturing = false

    init(identity: DeviceIdentity, startError: Error? = nil) {
        self.identity = identity
        self.startError = startError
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

    func start() throws {
        if let startError { throw startError }
        lock.lock()
        _isCapturing = true
        lock.unlock()
        events.onCaptureStateChanged?(true)
    }

    func stop() {
        let wasCapturing = isCapturing
        lock.lock()
        _isCapturing = false
        lock.unlock()
        if wasCapturing {
            events.onCaptureStateChanged?(false)
        }
    }

    func emitVideo(_ pixelBuffer: CVPixelBuffer, pts: CMTime = .zero) {
        events.onVideoFrame?(pixelBuffer, pts)
    }

    func emitAudio(_ sample: USBPCMSample) {
        events.onAudioPCM?(sample)
    }

    func emitError(_ message: String) {
        events.onError?(message)
    }
}

@MainActor
final class FakeBLEHID: BLEHIDControlling {
    var state: BLEHIDState = .idle
    var onStateChanged: ((BLEHIDState) -> Void)?
    var startCount = 0
    var stopCount = 0
    var sent: [RemoteControlAction] = []
    var pointerReports: [HIDPointerReport] = []
    var keyboardStrokes: [HIDKeyboardStroke] = []
    var consumerReports: [HIDConsumerReport] = []
    var sendResult = true

    func start() {
        startCount += 1
        state = .advertising
        onStateChanged?(state)
    }

    func stop() {
        stopCount += 1
        state = .idle
        onStateChanged?(state)
    }

    func send(_ action: RemoteControlAction) -> Bool {
        guard sendResult else { return false }
        sent.append(action)
        return true
    }

    func sendPointer(_ report: HIDPointerReport) -> Bool {
        guard sendResult else { return false }
        pointerReports.append(report)
        return true
    }

    func sendConsumer(_ report: HIDConsumerReport) -> Bool {
        guard sendResult else { return false }
        consumerReports.append(report)
        return true
    }

    func sendKeyboardStroke(_ stroke: HIDKeyboardStroke) -> Bool {
        guard sendResult else { return false }
        keyboardStrokes.append(stroke)
        return true
    }
}

struct M4USBDiscovery: USBDeviceDiscovering {
    let devices: [DeviceIdentity]
    func currentDevices() -> [DeviceIdentity] { devices }
}
