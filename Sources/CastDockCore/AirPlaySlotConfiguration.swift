import Foundation

/// One independent virtual AirPlay receiver. UxPlay upstream supports multiple
/// simultaneous instances when each has a distinct -n name, -m MAC/device ID and -p port range.
public struct AirPlaySlotConfiguration: Identifiable, Hashable, Sendable {
    public static let maxSlots = 6

    public let id: Int
    public var serviceName: String
    public var portBase: UInt16
    public var deviceMAC: String
    public var maxWidth: Int
    public var maxHeight: Int
    public var maxFPS: Int

    public init(
        id: Int,
        serviceName: String? = nil,
        portBase: UInt16? = nil,
        deviceMAC: String? = nil,
        maxWidth: Int = 1920,
        maxHeight: Int = 1080,
        maxFPS: Int = 60
    ) {
        self.id = id
        self.serviceName = serviceName ?? Self.defaultServiceName(id: id)
        self.portBase = portBase ?? Self.defaultPortBase(id: id)
        self.deviceMAC = deviceMAC ?? Self.defaultDeviceMAC(id: id)
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.maxFPS = maxFPS
    }

    public static func defaultServiceName(id: Int) -> String {
        "CastDock \(id + 1)"
    }

    /// UxPlay `-p n` reserves TCP/UDP ports n, n+1, n+2. Give each slot a 30-port gap.
    public static func defaultPortBase(id: Int) -> UInt16 {
        UInt16(8200 + max(0, min(id, maxSlots - 1)) * 30)
    }

    /// Locally-administered, stable MAC/Device ID per slot (UxPlay `-m` expects xx:xx:xx:xx:xx:xx).
    public static func defaultDeviceMAC(id: Int) -> String {
        String(format: "02:4D:44:55:58:%02X", max(0, min(id, 255)) + 1)
    }

    /// Upstream UxPlay flags plus the bridge socket extension added by CastDock's UxPlay patch.
    public func uxplayArguments(bridgeSocketPath: String) -> [String] {
        [
            "-n", serviceName,
            "-nh",
            "-m", deviceMAC,
            "-p", "\(portBase)",
            "-s", "\(maxWidth)x\(maxHeight)@\(maxFPS)",
            // The native app renders/plays the bridge stream; keep UxPlay's
            // GStreamer pipelines alive (timing/audio taps) without visible
            // helper windows or local audio output.
            "-vs", "fakesink",
            "-as", "fakesink",
            "-bridge-socket", bridgeSocketPath,
        ]
    }

    public static func defaults(count: Int) -> [AirPlaySlotConfiguration] {
        let clamped = max(1, min(count, maxSlots))
        return (0 ..< clamped).map { AirPlaySlotConfiguration(id: $0) }
    }
}
