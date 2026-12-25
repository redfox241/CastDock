import Foundation

/// Identity of an AirPlay client or a USB-connected iOS device.
public struct DeviceIdentity: Equatable, Sendable {
    public var name: String
    public var identifier: String?

    public init(name: String, identifier: String? = nil) {
        self.name = name
        self.identifier = identifier
    }
}

/// Matches identical physical phones across AirPlay and USB sessions. Real
/// iPhones expose different identifiers on the two transports (AirPlay often a
/// MAC-like device ID, USB a UDID), so normalized display name is the primary
/// signal with normalized identifier as a fallback.
public enum DeviceIdentityMatcher {
    public static func normalizeIdentifier(_ value: String?) -> String? {
        guard let value else { return nil }
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("0x") { text.removeFirst(2) }
        text = text.replacingOccurrences(of: ":", with: "")
        text = text.replacingOccurrences(of: "-", with: "")
        let filtered = text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        let result = String(String.UnicodeScalarView(filtered))
        return result.isEmpty ? nil : result
    }

    public static func normalizeName(_ value: String) -> String {
        var text = value
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
        text = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func matches(airPlay: DeviceIdentity, usb: DeviceIdentity) -> Bool {
        if let airID = normalizeIdentifier(airPlay.identifier),
           let usbID = normalizeIdentifier(usb.identifier),
           airID == usbID
        {
            return true
        }
        let airName = normalizeName(airPlay.name)
        let usbName = normalizeName(usb.name)
        return !airName.isEmpty && airName == usbName
    }
}

public struct AirPlayClientIdentity: Equatable, Sendable {
    public let slotID: Int
    public let name: String
    public let deviceID: String?

    public init(slotID: Int, name: String, deviceID: String? = nil) {
        self.slotID = slotID
        self.name = name
        self.deviceID = deviceID
    }
}

public struct SamePhoneWarning: Identifiable, Equatable, Sendable {
    public var id: String { "\(slotID)-\(usbDeviceName)" }
    public let slotID: Int
    public let airPlayName: String
    public let usbDeviceName: String

    public init(slotID: Int, airPlayName: String, usbDeviceName: String) {
        self.slotID = slotID
        self.airPlayName = airPlayName
        self.usbDeviceName = usbDeviceName
    }

    public var message: String {
        "检测到同一部手机同时连接 USB 与 AirPlay：\(airPlayName)"
    }
}

public enum SamePhoneWarningDetector {
    /// Returns one warning per (active AirPlay slot, matching USB device) pair.
    public static func warnings(
        airPlaySessions: [AirPlayClientIdentity],
        usbDevices: [DeviceIdentity]
    ) -> [SamePhoneWarning] {
        var result: [SamePhoneWarning] = []
        for session in airPlaySessions {
            let airPlayIdentity = DeviceIdentity(name: session.name, identifier: session.deviceID)
            for usb in usbDevices where DeviceIdentityMatcher.matches(airPlay: airPlayIdentity, usb: usb) {
                result.append(SamePhoneWarning(
                    slotID: session.slotID,
                    airPlayName: session.name,
                    usbDeviceName: usb.name
                ))
            }
        }
        return result
    }
}
