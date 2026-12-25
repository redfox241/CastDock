@preconcurrency import AVFoundation
import Combine
import Foundation

public enum RemoteControlAction: String, CaseIterable, Sendable {
    case home
    case appSwitcher
    case lock
    case controlCenter
    case notificationCenter

    public var displayName: String {
        switch self {
        case .home: "主屏幕"
        case .appSwitcher: "应用切换器"
        case .lock: "锁定"
        case .controlCenter: "控制中心"
        case .notificationCenter: "通知中心"
        }
    }
}

public protocol USBDeviceDiscovering: Sendable {
    /// Performs host preparation before devices can be enumerated: enables the
    /// CoreMediaIO screen-capture gate, requests camera access if needed, and
    /// warms up discovery. Returns whether camera access is authorized.
    func prepare() async -> Bool
    func currentDevices() -> [DeviceIdentity]
    var isCameraAuthorized: Bool { get }
}

public extension USBDeviceDiscovering {
    func prepare() async -> Bool { true }
    var isCameraAuthorized: Bool { true }
}

/// Enumerates USB-connected iOS devices exposed as AVFoundation muxed devices.
/// macOS only lists the iPhone screen source after camera access is granted and
/// `kCMIOHardwarePropertyAllowScreenCaptureDevices` has been set on the main
/// thread (via `CoreMediaIOScreenCapture.enable()`).
public struct AVFoundationUSBDiscovery: USBDeviceDiscovering {
    public init() {}

    public var isCameraAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    public func prepare() async -> Bool {
        // MirDock/QuickTime call order: main-thread CoreMediaIO opt-in first,
        // then camera permission, then a main-thread warm-up query.
        await MainActor.run {
            _ = CoreMediaIOScreenCapture.enable()
        }
        let granted = await requestCameraAccess()
        await MainActor.run {
            _ = self.currentDevices()
        }
        if !granted {
            NSLog("[CastDock] USB mirroring needs Camera access (System Settings → Privacy & Security → Camera)")
        }
        return granted
    }

    public func currentDevices() -> [DeviceIdentity] {
        // CoreMediaIO publishes screen devices on the main run loop, so the
        // opt-in property must be (re)asserted there before every discovery.
        _ = CoreMediaIOScreenCapture.enable()
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        )
        return session.devices
            .filter(USBScreenDeviceFilter.isPhoneScreenDevice)
            .map {
                DeviceIdentity(name: $0.localizedName, identifier: $0.uniqueID)
            }
    }

    private func requestCameraAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

/// Filters out non-iOS external muxed devices; an iPhone/iPad screen source is
/// an external muxed device made by Apple (or with no manufacturer reported).
public enum USBScreenDeviceFilter {
    public static func isPhoneScreenDevice(_ device: AVCaptureDevice) -> Bool {
        guard device.deviceType == .external else { return false }
        guard device.hasMediaType(.muxed) else { return false }
        let manufacturer = device.manufacturer.lowercased()
        return manufacturer.contains("apple") || manufacturer.isEmpty
    }
}

/// Tracks USB-connected devices used for same-phone USB + AirPlay warnings.
/// Discovery is injectable so warning behavior can be tested without hardware.
@MainActor
public final class USBDeviceMonitor: ObservableObject {
    @Published public private(set) var devices: [DeviceIdentity] = []
    /// Whether macOS camera access (required by the CoreMediaIO screen-capture
    /// path) has been granted. Mirrors MirDock's camera permission gate.
    @Published public private(set) var cameraAuthorized: Bool = true

    private let discovery: any USBDeviceDiscovering
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var pollTimer: Timer?

    public init(discovery: any USBDeviceDiscovering = AVFoundationUSBDiscovery()) {
        self.discovery = discovery
        cameraAuthorized = discovery.isCameraAuthorized
        refresh()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        })
        observers.append(center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        })

        // Apple exposes the screen-capture device only while the iPhone is
        // unlocked and this Mac is trusted. Those transitions do not always
        // emit wasConnectedNotification, so keep a gentle 2s poll running.
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        // CoreMediaIO opt-in is asynchronous and devices can take several
        // seconds to appear afterwards. Sweep briefly so a phone that is
        // already connected is picked up without waiting for a reconnect.
        Task { @MainActor [weak self] in
            let granted = await discovery.prepare()
            guard let self, !Task.isCancelled else { return }
            self.cameraAuthorized = granted && discovery.isCameraAuthorized
            self.refresh()
            await self.sweepForPreparedDevices()
        }
    }

    deinit {
        pollTimer?.invalidate()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func refresh() {
        let authorized = discovery.isCameraAuthorized
        if cameraAuthorized != authorized {
            cameraAuthorized = authorized
        }
        // Like MirDock, don't enumerate or publish USB capture devices until
        // camera access is granted; once granted, the 2s poll picks them up.
        guard authorized else {
            if !devices.isEmpty {
                devices = []
            }
            return
        }
        let updated = discovery.currentDevices().sorted { $0.name < $1.name }
        if updated != devices {
            devices = updated
            NSLog(
                "[CastDock] USB mirror devices: %@",
                updated.map { "\($0.name) [\($0.identifier ?? "-")]" }.joined(separator: ", ")
            )
        }
    }

    /// iOS screen-capture devices usually show up within a few seconds of the
    /// CoreMediaIO opt-in. Stop early as soon as one is discovered; later
    /// plug/unplug events are handled by the AVFoundation notifications.
    private func sweepForPreparedDevices() async {
        guard devices.isEmpty, cameraAuthorized else { return }
        for _ in 0 ..< 24 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            refresh()
            if !devices.isEmpty { return }
        }
    }
}
