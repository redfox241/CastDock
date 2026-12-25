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
    func currentDevices() -> [DeviceIdentity]
}

/// Enumerates USB-connected iOS devices exposed as AVFoundation muxed devices.
public struct AVFoundationUSBDiscovery: USBDeviceDiscovering {
    public init() {}

    public func currentDevices() -> [DeviceIdentity] {
        let deviceTypes: [AVCaptureDevice.DeviceType] = [.external]
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .muxed,
            position: .unspecified
        )
        return session.devices.map {
            DeviceIdentity(name: $0.localizedName, identifier: $0.uniqueID)
        }
    }
}

/// Tracks USB-connected devices used for same-phone USB + AirPlay warnings.
/// Discovery is injectable so warning behavior can be tested without hardware.
@MainActor
public final class USBDeviceMonitor: ObservableObject {
    @Published public private(set) var devices: [DeviceIdentity] = []
    private let discovery: any USBDeviceDiscovering
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    public init(discovery: any USBDeviceDiscovering = AVFoundationUSBDiscovery()) {
        self.discovery = discovery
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
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func refresh() {
        devices = discovery.currentDevices().sorted { $0.name < $1.name }
    }
}
