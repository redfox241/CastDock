import AppKit
import Combine
import CoreMedia
import CoreVideo
import CastDockCore

@MainActor
private final class USBManagedSession {
    let key: String
    let identity: DeviceIdentity
    let controller: any USBCaptureSessionControlling
    let audioPlayer: AudioPCMPlayer
    let window: MirrorVideoWindowController
    var frameCount = 0
    var audioBufferCount = 0
    var error: String?
    var lastAudioFormat: AudioStreamFormat?

    init(
        key: String,
        identity: DeviceIdentity,
        controller: any USBCaptureSessionControlling,
        audioPlayer: AudioPCMPlayer,
        window: MirrorVideoWindowController
    ) {
        self.key = key
        self.identity = identity
        self.controller = controller
        self.audioPlayer = audioPlayer
        self.window = window
    }
}

private struct SendableUSBFrame: @unchecked Sendable {
    let value: CVPixelBuffer
}

/// Connects `AirPlaySlotManager` and USB capture to per-slot native media
/// sessions, independent video windows, warning detection, BLE HID control and
/// remote actions.
@MainActor
public final class AirPlaySessionCoordinator: ObservableObject {
    @Published public private(set) var volumes: [Int: Float] = [:]
    @Published public private(set) var decodedFrames: [Int: Int] = [:]
    @Published public private(set) var samePhoneWarnings: [SamePhoneWarning] = []
    @Published public private(set) var usbDevices: [USBMirrorDevice] = []
    @Published public private(set) var bluetoothState: BLEHIDState = .idle

    public let usbMonitor: USBDeviceMonitor
    public let usbCaptureFactory: any USBCaptureSessionCreating
    public let bleHID: (any BLEHIDControlling)?
    /// M4 BLE HID installs the default sender; tests or future transports can
    /// override this closure.
    public var remoteControlHandler: ((Int, RemoteControlAction) -> Bool)?

    private weak var manager: AirPlaySlotManager?
    private var sessions: [Int: AirPlaySlotSession] = [:]
    private var windows: [Int: MirrorVideoWindowController] = [:]
    private var usbSessions: [String: USBManagedSession] = [:]
    private var cancellables = Set<AnyCancellable>()

    public init(
        usbMonitor: USBDeviceMonitor = USBDeviceMonitor(),
        usbCaptureFactory: any USBCaptureSessionCreating = AVFoundationUSBCaptureFactory(),
        bleHID: (any BLEHIDControlling)? = nil
    ) {
        self.usbMonitor = usbMonitor
        self.usbCaptureFactory = usbCaptureFactory
        self.bleHID = bleHID
        self.bluetoothState = bleHID?.state ?? .idle

        if let bleHID {
            bleHID.onStateChanged = { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.bluetoothState = state
                }
            }
            remoteControlHandler = { _, action in
                bleHID.send(action)
            }
        }

        usbMonitor.$devices
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncUSBSessions()
                }
            }
            .store(in: &cancellables)

        syncUSBSessions()

        // Stop UxPlay helper processes if the app terminates via ⌘Q or logout,
        // where SwiftUI's onDisappear may not run.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.manager?.terminateAllProcessesForExit(waitUpTo: 1.0)
                self?.shutdown()
            }
        }
    }

    /// Must be called before slots are started so the manager forwards bridge
    /// messages and phase changes to this coordinator.
    public func attach(to manager: AirPlaySlotManager) {
        self.manager = manager
        manager.onBridgeMessage = { [weak self] slotID, message in
            Task { @MainActor [weak self] in
                self?.receive(slotID: slotID, message: message)
            }
        }
        manager.onSlotPhaseChanged = { [weak self] slotID, phase in
            Task { @MainActor [weak self] in
                self?.handleManagerPhase(slotID: slotID, phase: phase)
            }
        }
    }

    public func startBluetooth() {
        bleHID?.start()
    }

    public func volume(for slotID: Int) -> Float {
        volumes[slotID] ?? AudioPCMPlayer.defaultVolume
    }

    public func setVolume(_ value: Float, for slotID: Int) {
        let clamped = min(1, max(0, value))
        volumes[slotID] = clamped
        session(for: slotID).setVolume(clamped)
        windows[slotID]?.updateVolume(clamped)
    }

    public func performRemoteAction(_ action: RemoteControlAction, for slotID: Int) -> Bool {
        remoteControlHandler?(slotID, action) ?? false
    }

    /// Forwards pointer/keyboard input captured by any mirror window to the
    /// shared BLE HID peripheral. The slot identifier is intentionally unused:
    /// one HID peripheral controls the single paired iPhone.
    public func performInput(_ input: MirrorWindowInput) -> Bool {
        guard let bleHID else { return false }
        switch input {
        case let .pointer(report):
            return bleHID.sendPointer(report)
        case let .keyboard(stroke):
            return bleHID.sendKeyboardStroke(stroke)
        }
    }

    public func restartBluetooth() {
        guard let bleHID else { return }
        bleHID.stop()
        bluetoothState = bleHID.state
        bleHID.start()
        bluetoothState = bleHID.state
    }

    /// Mirrors the manager's owned windows keyed by AirPlay slot.
    func windowController(forSlotID slotID: Int) -> MirrorVideoWindowController? {
        windows[slotID]
    }

    public func stopUSBMirror(id: String) {
        stopUSBSession(key: id)
    }

    public var usbWindowCount: Int { usbSessions.count }

    public func removeSession(for slotID: Int) {
        sessions.removeValue(forKey: slotID)?.shutdown()
        decodedFrames.removeValue(forKey: slotID)
        volumes.removeValue(forKey: slotID)
        closeWindow(slotID: slotID)
        recomputeSamePhoneWarnings()
    }

    public func shutdown() {
        for session in sessions.values {
            session.shutdown()
        }
        sessions.removeAll()
        for controller in windows.values {
            controller.onClosed = nil
            controller.close()
        }
        windows.removeAll()
        for key in Array(usbSessions.keys) {
            stopUSBSession(key: key)
        }
        bleHID?.stop()
        decodedFrames.removeAll()
        samePhoneWarnings = []
        usbDevices = []
    }

    // MARK: - AirPlay

    private func receive(slotID: Int, message: BridgeMessage) {
        session(for: slotID).handle(message)
    }

    private func handleManagerPhase(slotID: Int, phase: SlotPhase) {
        switch phase {
        case .idle, .stopped, .failed:
            sessions[slotID]?.shutdown()
            decodedFrames[slotID] = 0
            closeWindow(slotID: slotID)
            recomputeSamePhoneWarnings()
        case .starting, .advertising, .streaming:
            break
        }
    }

    private func session(for slotID: Int) -> AirPlaySlotSession {
        if let existing = sessions[slotID] {
            return existing
        }
        let session = AirPlaySlotSession(slotID: slotID, volume: volume(for: slotID))
        session.onDecodedFrame = { [weak self] pixelBuffer, _ in
            self?.windows[slotID]?.present(pixelBuffer: pixelBuffer)
        }
        session.onVideoConfig = { [weak self] _ in
            guard let self else { return }
            self.ensureWindow(slotID: slotID)
            self.windows[slotID]?.show()
        }
        session.onClientIdentity = { [weak self] _, _ in
            self?.updateWindowTitle(slotID: slotID)
            self?.recomputeSamePhoneWarnings()
        }
        session.onPhaseChanged = { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .idle, .advertising, .stopped, .failed:
                self.closeWindow(slotID: slotID)
            case .starting, .streaming:
                break
            }
            self.recomputeSamePhoneWarnings()
        }
        session.onFrameCountChanged = { [weak self] count in
            self?.decodedFrames[slotID] = count
        }
        sessions[slotID] = session
        return session
    }

    private func ensureWindow(slotID: Int) {
        if let existing = windows[slotID] {
            existing.updateTitle(windowTitle(slotID: slotID))
            existing.updateVolume(volume(for: slotID))
            return
        }
        let slotName = manager?.slot(id: slotID)?.config.serviceName ?? "AirPlay \(slotID + 1)"
        let controller = MirrorVideoWindowController(
            title: windowTitle(slotID: slotID),
            initialVolume: volume(for: slotID),
            connection: .airPlay(serviceName: slotName),
            onVolumeChanged: { [weak self] value in
                self?.setVolume(value, for: slotID)
            },
            onRemoteAction: { [weak self] action in
                self?.performRemoteAction(action, for: slotID) ?? false
            },
            onInput: { [weak self] input in
                self?.performInput(input) ?? false
            }
        )
        controller.onClosed = { [weak self, weak controller] in
            guard let self, let controller else { return }
            if self.windows[slotID] === controller {
                self.windows.removeValue(forKey: slotID)
            }
        }
        windows[slotID] = controller
        if let warning = samePhoneWarnings.first(where: { $0.slotID == slotID }) {
            controller.updateWarning(warning.message)
        }
        NSApp?.activate(ignoringOtherApps: true)
    }

    private func updateWindowTitle(slotID: Int) {
        windows[slotID]?.updateTitle(windowTitle(slotID: slotID))
    }

    private func windowTitle(slotID: Int) -> String {
        let slotName = manager?.slot(id: slotID)?.config.serviceName ?? "AirPlay \(slotID + 1)"
        if let name = sessions[slotID]?.clientName, !name.isEmpty {
            return "\(slotName) — \(name)"
        }
        return slotName
    }

    private func closeWindow(slotID: Int) {
        guard let controller = windows.removeValue(forKey: slotID) else { return }
        controller.onClosed = nil
        controller.close()
    }

    private func recomputeSamePhoneWarnings() {
        let activeAirPlay: [AirPlayClientIdentity] = sessions.compactMap { slotID, session in
            guard session.phase == .streaming else { return nil }
            let name = session.clientName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let deviceID = session.clientDeviceID?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty || !(deviceID ?? "").isEmpty else { return nil }
            return AirPlayClientIdentity(
                slotID: slotID,
                name: name.isEmpty ? (deviceID ?? "AirPlay") : name,
                deviceID: deviceID
            )
        }
        let activeUSB = usbSessions.values
            .filter { $0.controller.isCapturing }
            .map(\.identity)
        let warnings = SamePhoneWarningDetector.warnings(
            airPlaySessions: activeAirPlay,
            usbDevices: activeUSB
        )
        samePhoneWarnings = warnings
        for (slotID, controller) in windows {
            controller.updateWarning(warnings.first(where: { $0.slotID == slotID })?.message)
        }
        for (_, usbSession) in usbSessions {
            let matching = warnings.first { warning in
                DeviceIdentityMatcher.matches(
                    airPlay: DeviceIdentity(name: warning.airPlayName),
                    usb: usbSession.identity
                )
            }
            usbSession.window.updateWarning(matching?.message)
        }
    }

    // MARK: - USB

    private func syncUSBSessions() {
        var wanted: [String: DeviceIdentity] = [:]
        for device in usbMonitor.devices {
            let key = usbKey(for: device)
            if wanted[key] == nil {
                wanted[key] = device
            }
        }
        for key in Array(usbSessions.keys) where wanted[key] == nil {
            stopUSBSession(key: key)
        }
        for (key, identity) in wanted where usbSessions[key] == nil {
            startUSBSession(key: key, identity: identity)
        }
        refreshUSBDeviceStates()
    }

    private func usbKey(for device: DeviceIdentity) -> String {
        if let identifier = device.identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !identifier.isEmpty
        {
            return identifier
        }
        return "name:\(DeviceIdentityMatcher.normalizeName(device.name))"
    }

    private func startUSBSession(key: String, identity: DeviceIdentity) {
        let audioPlayer = AudioPCMPlayer(volume: AudioPCMPlayer.defaultVolume)
        let window = MirrorVideoWindowController(
            title: "\(identity.name) — USB",
            initialVolume: audioPlayer.volume,
            connection: .usb(deviceName: identity.name),
            onVolumeChanged: { value in
                audioPlayer.setVolume(value)
            },
            onRemoteAction: { [weak self] action in
                self?.performRemoteAction(action, for: -1) ?? false
            },
            onInput: { [weak self] input in
                self?.performInput(input) ?? false
            }
        )
        let controller = usbCaptureFactory.makeController(for: identity)
        let managed = USBManagedSession(
            key: key,
            identity: identity,
            controller: controller,
            audioPlayer: audioPlayer,
            window: window
        )
        usbSessions[key] = managed

        controller.events = USBCaptureEvents(
            onVideoFrame: { [weak self] pixelBuffer, _ in
                let box = SendableUSBFrame(value: pixelBuffer)
                Task { @MainActor [weak self] in
                    guard let self, let session = self.usbSessions[key] else { return }
                    session.window.present(pixelBuffer: box.value)
                    session.frameCount += 1
                    self.refreshUSBDeviceStates()
                }
            },
            onAudioPCM: { [weak self] sample in
                let value = sample
                Task { @MainActor [weak self] in
                    guard let self, let session = self.usbSessions[key] else { return }
                    if session.lastAudioFormat != value.format {
                        session.lastAudioFormat = value.format
                        session.audioPlayer.configure(
                            sampleRate: UInt32(value.format.sampleRate.rounded()),
                            channels: value.format.channels,
                            bitsPerSample: value.format.bitsPerSample
                        )
                    }
                    session.audioPlayer.enqueue(pcm: value.data, presentationTime: value.presentationTime)
                    session.audioBufferCount += 1
                    self.refreshUSBDeviceStates()
                }
            },
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self, let session = self.usbSessions[key] else { return }
                    session.error = message
                    self.refreshUSBDeviceStates()
                }
            },
            onCaptureStateChanged: { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshUSBDeviceStates()
                    self.recomputeSamePhoneWarnings()
                }
            }
        )
        window.onClosed = { [weak self] in
            self?.stopUSBSession(key: key)
        }

        do {
            try controller.start()
            window.show()
        } catch {
            managed.error = error.localizedDescription
        }
        refreshUSBDeviceStates()
        recomputeSamePhoneWarnings()
    }

    private func stopUSBSession(key: String) {
        guard let session = usbSessions.removeValue(forKey: key) else { return }
        session.controller.events = USBCaptureEvents()
        session.controller.stop()
        session.audioPlayer.stop()
        session.window.onClosed = nil
        session.window.close()
        refreshUSBDeviceStates()
        recomputeSamePhoneWarnings()
    }

    private func refreshUSBDeviceStates() {
        usbDevices = usbSessions.map { key, session in
            USBMirrorDevice(
                id: key,
                identity: session.identity,
                isCapturing: session.controller.isCapturing,
                frameCount: session.frameCount,
                audioBufferCount: session.audioBufferCount,
                error: session.error
            )
        }
        .sorted { $0.identity.name < $1.identity.name }
    }
}
