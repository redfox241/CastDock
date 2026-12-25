import CoreGraphics
import Foundation

/// Normalized pointer position inside the mirrored phone screen:
/// x grows left→right, y grows top→bottom, both clamped to 0...1.
public struct NormalizedInputPoint: Equatable, Sendable {
    public static let center = NormalizedInputPoint(x: 0.5, y: 0.5)

    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
    }

    public var hidX: UInt16 {
        UInt16((x * Double(HIDPointerReport.axisMax)).rounded())
    }

    public var hidY: UInt16 {
        UInt16((y * Double(HIDPointerReport.axisMax)).rounded())
    }
}

/// Maps window/video coordinates to the aspect-fit video content drawn by
/// `MetalVideoMath.aspectFitVertices`, so pointer reports land on the same
/// pixels the user sees.
public enum PointerInputGeometry {
    /// Aspect-fit content rectangle inside `bounds`, using the unflipped view
    /// coordinate system (origin bottom-left). Matches the renderer's
    /// aspect-fit quad geometry.
    public static func contentRect(contentSize: CGSize, in bounds: CGRect) -> CGRect? {
        guard contentSize.width > 0, contentSize.height > 0,
              bounds.width > 0, bounds.height > 0
        else { return nil }
        let scale = min(bounds.width / contentSize.width, bounds.height / contentSize.height)
        let size = CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    /// Returns nil when `viewPoint` is in the black letterbox bars or when no
    /// video size is known yet.
    public static func normalizedPoint(
        viewPoint: CGPoint,
        in bounds: CGRect,
        contentSize: CGSize
    ) -> NormalizedInputPoint? {
        guard let rect = contentRect(contentSize: contentSize, in: bounds),
              viewPoint.x >= rect.minX, viewPoint.x <= rect.maxX,
              viewPoint.y >= rect.minY, viewPoint.y <= rect.maxY
        else { return nil }
        return normalize(viewPoint: viewPoint, in: rect)
    }

    /// Same mapping as `normalizedPoint`, but clamps points outside the video
    /// to the nearest edge (used while dragging and for scroll positions).
    public static func clampedNormalizedPoint(
        viewPoint: CGPoint,
        in bounds: CGRect,
        contentSize: CGSize
    ) -> NormalizedInputPoint? {
        guard let rect = contentRect(contentSize: contentSize, in: bounds) else { return nil }
        return normalize(viewPoint: viewPoint, in: rect)
    }

    private static func normalize(viewPoint: CGPoint, in rect: CGRect) -> NormalizedInputPoint {
        let x = Double((viewPoint.x - rect.minX) / rect.width)
        // View coordinates are bottom-left origin; HID coordinates are top-left origin.
        let y = Double((rect.maxY - viewPoint.y) / rect.height)
        return NormalizedInputPoint(x: x, y: y)
    }
}

/// Stateful encoder for pointer HID reports. Tracks the pressed buttons and
/// last position so every move/click/scroll report is self-contained, and
/// accumulates fractional scroll deltas into discrete wheel steps.
public struct HIDPointerInputEncoder: Equatable, Sendable {
    public private(set) var buttons: HIDPointerButtons = []
    public private(set) var location: NormalizedInputPoint = .center
    private var wheelRemainder: Double = 0

    public init() {}

    public mutating func move(to point: NormalizedInputPoint) -> HIDPointerReport {
        location = point
        return currentReport(wheel: 0)
    }

    public mutating func press(_ button: HIDPointerButtons, at point: NormalizedInputPoint) -> HIDPointerReport {
        buttons.insert(button)
        location = point
        return currentReport(wheel: 0)
    }

    public mutating func release(_ button: HIDPointerButtons, at point: NormalizedInputPoint) -> HIDPointerReport {
        buttons.remove(button)
        location = point
        return currentReport(wheel: 0)
    }

    /// Converts a vertical scroll delta into wheel steps. Trackpad deltas are
    /// pixels (24 px per step); line-based mouse wheels count one step per unit.
    /// Returns nil until a full step has accumulated.
    public mutating func scroll(
        deltaY: Double,
        precise: Bool,
        at point: NormalizedInputPoint
    ) -> HIDPointerReport? {
        location = point
        guard deltaY.isFinite else { return nil }
        let unitsPerStep = precise ? 24.0 : 1.0
        wheelRemainder += deltaY / unitsPerStep
        let whole = Int(wheelRemainder.rounded(.towardZero))
        guard whole != 0 else { return nil }
        let clamped = Int8(clamping: whole)
        wheelRemainder -= Double(clamped)
        return currentReport(wheel: clamped)
    }

    public mutating func reset() {
        buttons = []
        location = .center
        wheelRemainder = 0
    }

    private func currentReport(wheel: Int8) -> HIDPointerReport {
        HIDPointerReport(buttons: buttons, x: location.hidX, y: location.hidY, wheel: wheel)
    }
}

/// US ANSI keyboard mapping from macOS virtual key codes / characters to USB
/// HID Keyboard/Keypad usage IDs.
public enum HIDKeyboardUsage {
    // Special keys
    public static let returnKey: UInt8 = 0x28
    public static let escapeKey: UInt8 = 0x29
    public static let deleteOrBackspace: UInt8 = 0x2A
    public static let tabKey: UInt8 = 0x2B
    public static let spaceKey: UInt8 = 0x2C
    public static let capsLock: UInt8 = 0x39
    public static let homeKey: UInt8 = 0x4A
    public static let pageUpKey: UInt8 = 0x4B
    public static let forwardDelete: UInt8 = 0x4C
    public static let endKey: UInt8 = 0x4D
    public static let pageDownKey: UInt8 = 0x4E
    public static let rightArrow: UInt8 = 0x4F
    public static let leftArrow: UInt8 = 0x50
    public static let downArrow: UInt8 = 0x51
    public static let upArrow: UInt8 = 0x52

    /// Maps a single character produced on a US layout (including shifted
    /// symbols such as `!` or `?`) to its HID usage.
    public static func usage(forCharacter character: Character) -> UInt8? {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return nil
        }
        let lowered = String(character).lowercased()
        if let ascii = lowered.unicodeScalars.first, lowered.unicodeScalars.count == 1,
           ascii.isASCII, let mapped = characterTable[ascii.value]
        {
            return mapped
        }
        return characterTable[scalar.value]
    }

    public static func usage(forCharacters text: String) -> UInt8? {
        guard text.count == 1, let character = text.first else { return nil }
        return usage(forCharacter: character)
    }

    /// Character-first mapping with a physical macOS virtual key code fallback
    /// (used for control keys, arrows and Option-modified letters).
    public static func usage(forMacKeyCode keyCode: UInt16, characters: String?) -> UInt8? {
        if let characters, let mapped = usage(forCharacters: characters) {
            return mapped
        }
        return physicalUsage(forMacKeyCode: keyCode)
    }

    /// US ANSI macOS virtual key code → HID usage.
    public static func physicalUsage(forMacKeyCode keyCode: UInt16) -> UInt8? {
        physicalKeyMap[keyCode]
    }

    private static let physicalKeyMap: [UInt16: UInt8] = [
        0: 0x04, 1: 0x16, 2: 0x07, 3: 0x09, 4: 0x0B, 5: 0x0A, 6: 0x1D, 7: 0x1B,
        8: 0x06, 9: 0x19, 11: 0x05, 12: 0x14, 13: 0x1A, 14: 0x08, 15: 0x15, 16: 0x1C,
        17: 0x17, 18: 0x1E, 19: 0x1F, 20: 0x20, 21: 0x21, 22: 0x23, 23: 0x22, 24: 0x2E,
        25: 0x26, 26: 0x24, 27: 0x2D, 28: 0x25, 29: 0x27, 30: 0x30, 31: 0x12, 32: 0x18,
        33: 0x2F, 34: 0x0C, 35: 0x13, 36: 0x28, 37: 0x0F, 38: 0x0D, 39: 0x34, 40: 0x0E,
        41: 0x33, 42: 0x31, 43: 0x36, 44: 0x38, 45: 0x11, 46: 0x10, 47: 0x37, 48: 0x2B,
        49: 0x2C, 50: 0x35, 51: 0x2A, 52: 0x58, 53: 0x29, 54: 0xE7, 55: 0xE3, 56: 0xE1,
        57: 0x39, 58: 0xE2, 59: 0xE0, 60: 0xE5, 61: 0xE6, 62: 0xE4,
        65: 0x63, 67: 0x55, 69: 0x57, 71: 0x53, 75: 0x54, 76: 0x58, 78: 0x56,
        82: 0x62, 83: 0x59, 84: 0x5A, 85: 0x5B, 86: 0x5C, 87: 0x5D, 88: 0x5E, 89: 0x5F,
        91: 0x60, 92: 0x61,
        96: 0x3E, 97: 0x3F, 98: 0x40, 99: 0x3C, 100: 0x41, 101: 0x42, 103: 0x44, 109: 0x43,
        111: 0x45, 115: 0x4A, 116: 0x4B, 117: 0x4C, 118: 0x3D, 119: 0x4D, 120: 0x3B,
        121: 0x4E, 122: 0x3A, 123: 0x50, 124: 0x4F, 125: 0x51, 126: 0x52,
    ]

    private static let characterTable: [UInt32: UInt8] = [
        // Letters
        0x61: 0x04, 0x62: 0x05, 0x63: 0x06, 0x64: 0x07, 0x65: 0x08, 0x66: 0x09,
        0x67: 0x0A, 0x68: 0x0B, 0x69: 0x0C, 0x6A: 0x0D, 0x6B: 0x0E, 0x6C: 0x0F,
        0x6D: 0x10, 0x6E: 0x11, 0x6F: 0x12, 0x70: 0x13, 0x71: 0x14, 0x72: 0x15,
        0x73: 0x16, 0x74: 0x17, 0x75: 0x18, 0x76: 0x19, 0x77: 0x1A, 0x78: 0x1B,
        0x79: 0x1C, 0x7A: 0x1D,
        // Digits 1...9, 0
        0x31: 0x1E, 0x32: 0x1F, 0x33: 0x20, 0x34: 0x21, 0x35: 0x22,
        0x36: 0x23, 0x37: 0x24, 0x38: 0x25, 0x39: 0x26, 0x30: 0x27,
        // Symbols and their shifted forms
        0x2D: 0x2D, 0x5F: 0x2D, // - _
        0x3D: 0x2E, 0x2B: 0x2E, // = +
        0x5B: 0x2F, 0x7B: 0x2F, // [ {
        0x5D: 0x30, 0x7D: 0x30, // ] }
        0x5C: 0x31, 0x7C: 0x31, // \ |
        0x3B: 0x33, 0x3A: 0x33, // ; :
        0x27: 0x34, 0x22: 0x34, // ' "
        0x60: 0x35, 0x7E: 0x35, // ` ~
        0x2C: 0x36, 0x3C: 0x36, // , <
        0x2E: 0x37, 0x3E: 0x37, // . >
        0x2F: 0x38, 0x3F: 0x38, // / ?
        0x20: 0x2C, // space
        0x21: 0x1E, 0x40: 0x1F, 0x23: 0x20, 0x24: 0x21, 0x25: 0x22,
        0x5E: 0x23, 0x26: 0x24, 0x2A: 0x25, 0x28: 0x26, 0x29: 0x27,
    ]
}
