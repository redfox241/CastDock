import Foundation

public enum HIDReportID: UInt8, Sendable {
    /// Absolute pointer (AssistiveTouch) report: buttons + X/Y + wheel.
    case pointer = 1
    /// Boot-style keyboard input report.
    case keyboard = 2
    /// Keyboard LED output report.
    case keyboardLEDs = 3
    /// Consumer control input report (16-bit usage code).
    case consumer = 4
}

public enum HIDReportReference {
    /// HID Report Type values used by the Report Reference descriptor (0x2908).
    public static let inputType: UInt8 = 0x01
    public static let outputType: UInt8 = 0x02

    public static let pointerInput = Data([HIDReportID.pointer.rawValue, inputType])
    public static let keyboardInput = Data([HIDReportID.keyboard.rawValue, inputType])
    public static let keyboardLEDsOutput = Data([HIDReportID.keyboardLEDs.rawValue, outputType])
    public static let consumerInput = Data([HIDReportID.consumer.rawValue, inputType])
}

public struct HIDPointerButtons: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let left = HIDPointerButtons(rawValue: 0x01)
    public static let right = HIDPointerButtons(rawValue: 0x02)
    public static let middle = HIDPointerButtons(rawValue: 0x04)
}

/// Absolute pointer report (Report ID 1), 6 bytes on the wire:
/// buttons (1) + X little-endian (2) + Y little-endian (2) + wheel (1).
///
/// X/Y use the HID absolute range 0...32767 with the origin at the top-left
/// of the mirrored phone screen. The Report ID itself is carried by the
/// Report Reference descriptor, not inside the characteristic value.
///
/// iOS ignores pointer X/Y inside a report that changes button state, so a
/// button press must follow a separate move report for the same position.
public struct HIDPointerReport: Equatable, Sendable {
    public static let reportID = HIDReportID.pointer.rawValue
    public static let reportLength = 6
    public static let axisMax: UInt16 = 32767

    public let buttons: HIDPointerButtons
    public let x: UInt16
    public let y: UInt16
    public let wheel: Int8

    public init(buttons: HIDPointerButtons = [], x: UInt16, y: UInt16, wheel: Int8 = 0) {
        self.buttons = buttons
        self.x = min(x, Self.axisMax)
        self.y = min(y, Self.axisMax)
        self.wheel = wheel
    }

    public var reportData: Data {
        var bytes = [UInt8](repeating: 0, count: Self.reportLength)
        bytes[0] = buttons.rawValue
        bytes[1] = UInt8(truncatingIfNeeded: x)
        bytes[2] = UInt8(truncatingIfNeeded: x >> 8)
        bytes[3] = UInt8(truncatingIfNeeded: y)
        bytes[4] = UInt8(truncatingIfNeeded: y >> 8)
        bytes[5] = UInt8(bitPattern: wheel)
        return Data(bytes)
    }

    /// HID Report Map collection for an absolute pointer with three buttons,
    /// 16-bit absolute X/Y and an 8-bit relative wheel.
    public static let descriptor: [UInt8] = [
        0x05, 0x01, // Usage Page (Generic Desktop)
        0x09, 0x02, // Usage (Mouse)
        0xA1, 0x01, // Collection (Application)
        0x85, reportID, // Report ID (1)
        0x09, 0x01, // Usage (Pointer)
        0xA1, 0x00, // Collection (Physical)
        0x05, 0x09, // Usage Page (Button)
        0x19, 0x01, // Usage Minimum (Button 1)
        0x29, 0x03, // Usage Maximum (Button 3)
        0x15, 0x00, // Logical Minimum (0)
        0x25, 0x01, // Logical Maximum (1)
        0x95, 0x03, // Report Count (3)
        0x75, 0x01, // Report Size (1)
        0x81, 0x02, // Input (Data, Variable, Absolute)
        0x95, 0x01, // Report Count (1)
        0x75, 0x05, // Report Size (5)
        0x81, 0x03, // Input (Constant, Variable, Absolute)
        0x05, 0x01, // Usage Page (Generic Desktop)
        0x09, 0x30, // Usage (X)
        0x09, 0x31, // Usage (Y)
        0x15, 0x00, // Logical Minimum (0)
        0x26, 0xFF, 0x7F, // Logical Maximum (32767)
        0x75, 0x10, // Report Size (16)
        0x95, 0x02, // Report Count (2)
        0x81, 0x02, // Input (Data, Variable, Absolute)
        0x09, 0x38, // Usage (Wheel)
        0x15, 0x81, // Logical Minimum (-127)
        0x25, 0x7F, // Logical Maximum (127)
        0x75, 0x08, // Report Size (8)
        0x95, 0x01, // Report Count (1)
        0x81, 0x06, // Input (Data, Variable, Relative)
        0xC0, // End Collection (Physical)
        0xC0, // End Collection (Application)
    ]
}

public struct HIDKeyboardStroke: Equatable, Sendable {
    public let press: Data
    public let release: Data
    public let holdDuration: TimeInterval

    public init(press: Data, release: Data, holdDuration: TimeInterval = 0.03) {
        self.press = press
        self.release = release
        self.holdDuration = holdDuration
    }
}

public struct HIDModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let leftControl = HIDModifiers(rawValue: 0x01)
    public static let leftShift = HIDModifiers(rawValue: 0x02)
    public static let leftAlt = HIDModifiers(rawValue: 0x04)
    public static let leftGUI = HIDModifiers(rawValue: 0x08)
    public static let rightControl = HIDModifiers(rawValue: 0x10)
    public static let rightShift = HIDModifiers(rawValue: 0x20)
    public static let rightAlt = HIDModifiers(rawValue: 0x40)
    public static let rightGUI = HIDModifiers(rawValue: 0x80)
}

/// Boot-style keyboard Report Map with Report ID 2 input (8-byte payload:
/// modifiers + reserved + 6 keycodes) and Report ID 3 output (5 LED bits).
public enum HIDKeyboardReport {
    public static let reportID = HIDReportID.keyboard.rawValue
    public static let reportLength = 8
    public static let reportReferenceInput: [UInt8] = [reportID, HIDReportReference.inputType]
    public static let ledReportLength = 1

    public enum Key {
        public static let a: UInt8 = 0x04
        public static let c: UInt8 = 0x06
        public static let h: UInt8 = 0x0B
        public static let l: UInt8 = 0x0F
        public static let n: UInt8 = 0x11
        public static let q: UInt8 = 0x14
        public static let tab: UInt8 = 0x2B
    }

    public static let descriptor: [UInt8] = [
        0x05, 0x01, // Usage Page (Generic Desktop)
        0x09, 0x06, // Usage (Keyboard)
        0xA1, 0x01, // Collection (Application)
        0x85, reportID, // Report ID (2)
        0x05, 0x07, // Usage Page (Keyboard/Keypad)
        0x19, 0xE0, // Usage Minimum (Left Control)
        0x29, 0xE7, // Usage Maximum (Right GUI)
        0x15, 0x00, // Logical Minimum (0)
        0x25, 0x01, // Logical Maximum (1)
        0x75, 0x01, // Report Size (1)
        0x95, 0x08, // Report Count (8)
        0x81, 0x02, // Input (Data, Variable, Absolute)
        0x95, 0x01, // Report Count (1)
        0x75, 0x08, // Report Size (8)
        0x81, 0x01, // Input (Constant, reserved)
        0x19, 0x00, // Usage Minimum (0)
        0x29, 0xDD, // Usage Maximum (0xDD)
        0x15, 0x00, // Logical Minimum (0)
        0x25, 0xDD, // Logical Maximum (0xDD)
        0x75, 0x08, // Report Size (8)
        0x95, 0x06, // Report Count (6)
        0x81, 0x00, // Input (Data, Array)
        0x85, HIDReportID.keyboardLEDs.rawValue, // Report ID (3)
        0x05, 0x08, // Usage Page (LEDs)
        0x19, 0x01, // Usage Minimum (Num Lock)
        0x29, 0x05, // Usage Maximum (Kana)
        0x15, 0x00, // Logical Minimum (0)
        0x25, 0x01, // Logical Maximum (1)
        0x75, 0x01, // Report Size (1)
        0x95, 0x05, // Report Count (5)
        0x91, 0x02, // Output (Data, Variable, Absolute)
        0x95, 0x03, // Report Count (3)
        0x91, 0x03, // Output (Constant, Variable, Absolute)
        0xC0, // End Collection
    ]

    public static func report(modifiers: HIDModifiers, keys: [UInt8]) -> Data {
        var bytes = [UInt8](repeating: 0, count: reportLength)
        bytes[0] = modifiers.rawValue
        for (index, key) in keys.filter({ $0 != 0 }).prefix(6).enumerated() {
            bytes[2 + index] = key
        }
        return Data(bytes)
    }

    public static let releaseReport = report(modifiers: [], keys: [])

    /// One key press + release pair for typed input or toolbar shortcuts.
    public static func stroke(
        modifiers: HIDModifiers,
        keys: [UInt8],
        holdDuration: TimeInterval = 0.025
    ) -> HIDKeyboardStroke {
        HIDKeyboardStroke(
            press: report(modifiers: modifiers, keys: keys),
            release: releaseReport,
            holdDuration: holdDuration
        )
    }

    /// Provisional keyboard shortcuts sent over HOGP for the toolbar actions.
    /// The final iPhone shortcut mapping still needs on-device confirmation.
    public static func strokes(for action: RemoteControlAction) -> [HIDKeyboardStroke] {
        let modifiers: HIDModifiers
        let key: UInt8
        switch action {
        case .home:
            modifiers = [.leftGUI]
            key = Key.h
        case .appSwitcher:
            modifiers = [.leftGUI]
            key = Key.tab
        case .lock:
            modifiers = [.leftGUI, .leftControl]
            key = Key.q
        case .controlCenter:
            modifiers = [.leftGUI, .leftShift]
            key = Key.c
        case .notificationCenter:
            modifiers = [.leftGUI, .leftShift]
            key = Key.n
        }
        return [stroke(modifiers: modifiers, keys: [key], holdDuration: 0.03)]
    }
}

/// Consumer control input report (Report ID 4), 2 bytes: a 16-bit Consumer
/// page usage sent little-endian (e.g. 0x00E9 Volume Increment).
public struct HIDConsumerReport: Equatable, Sendable {
    public static let reportID = HIDReportID.consumer.rawValue
    public static let reportLength = 2

    public static let volumeIncrement: UInt16 = 0x00E9
    public static let volumeDecrement: UInt16 = 0x00EA
    public static let mute: UInt16 = 0x00E2
    public static let playPause: UInt16 = 0x00CD

    public let usage: UInt16

    public init(usage: UInt16) {
        self.usage = usage
    }

    public static let releaseReport = HIDConsumerReport(usage: 0)

    public var reportData: Data {
        Data([UInt8(truncatingIfNeeded: usage), UInt8(truncatingIfNeeded: usage >> 8)])
    }

    public static let descriptor: [UInt8] = [
        0x05, 0x0C, // Usage Page (Consumer)
        0x09, 0x01, // Usage (Consumer Control)
        0xA1, 0x01, // Collection (Application)
        0x85, reportID, // Report ID (4)
        0x15, 0x00, // Logical Minimum (0)
        0x26, 0xFF, 0x03, // Logical Maximum (0x03FF)
        0x19, 0x00, // Usage Minimum (0)
        0x2A, 0xFF, 0x03, // Usage Maximum (0x03FF)
        0x75, 0x10, // Report Size (16)
        0x95, 0x01, // Report Count (1)
        0x81, 0x00, // Input (Data, Array)
        0xC0, // End Collection
    ]
}

/// Complete HID Report Map exposed on the HID service:
/// absolute pointer (Report ID 1), keyboard input (Report ID 2) with LED
/// output (Report ID 3) and consumer control (Report ID 4).
public enum HIDReportMap {
    public static let descriptor: [UInt8] =
        HIDPointerReport.descriptor
            + HIDKeyboardReport.descriptor
            + HIDConsumerReport.descriptor
}
