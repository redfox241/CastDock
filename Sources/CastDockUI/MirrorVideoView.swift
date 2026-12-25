import AppKit
import CastDockCore
import MetalKit

/// One input event produced by a mirror window and forwarded to the shared
/// BLE HID peripheral.
public enum MirrorWindowInput: Equatable, Sendable {
    case pointer(HIDPointerReport)
    case keyboard(HIDKeyboardStroke)
}

/// `MTKView` subclass that turns mouse, trackpad and keyboard events inside
/// the mirrored video picture into BLE HID reports.
///
/// Clicks are dispatched as a separate absolute move report, a settle delay,
/// then a button report: iOS ignores X/Y inside a button report and drops
/// presses that arrive immediately after a move. Drags send absolute moves
/// with the left button held.
@MainActor
public final class MirrorVideoView: MTKView {
    /// Pixel dimensions of the most recently presented video frame.
    public var contentSize: CGSize = .zero {
        didSet {
            if oldValue != contentSize {
                resetInputState()
            }
        }
    }
    public var onPointerReport: ((HIDPointerReport) -> Bool)?
    public var onKeyboardStroke: ((HIDKeyboardStroke) -> Bool)?
    /// Called with the view-space pointer location after the initial
    /// positioning report was accepted (drives the touch ripple overlay).
    public var onPointerDownAtViewPoint: ((CGPoint) -> Void)?

    /// Delay between the positioning move report and the button press report.
    public var pointerSettleDelay: TimeInterval = 0.06
    /// Minimum hold time when the mouse is released before the press fired.
    public var clickHoldDuration: TimeInterval = 0.04

    private struct ActiveTouch {
        let id: Int
        let startPoint: NormalizedInputPoint
        var point: NormalizedInputPoint
        var sentPoint: NormalizedInputPoint
        var pressSent = false
        var pendingRelease = false
        var pressTask: Task<Void, Never>?
        var releaseTask: Task<Void, Never>?
    }

    private var encoder = HIDPointerInputEncoder()
    private var activeTouch: ActiveTouch?
    private var nextTouchID = 0

    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        guard let window else { return }
        window.makeFirstResponder(self)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didBecomeKeyNotification,
                object: nil
            )
        }
    }

    /// Keep the video view as first responder when the mirror window becomes
    /// key so keyboard input continues to reach the mirrored iPhone.
    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === self.window,
              window.firstResponder !== self
        else { return }
        window.makeFirstResponder(self)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard activeTouch == nil,
              let point = normalizedPoint(for: event, clamping: false)
        else { return }

        // 1. Position the AssistiveTouch pointer without any button pressed.
        let moveReport = encoder.move(to: point)
        guard onPointerReport?(moveReport) ?? false else {
            encoder.reset()
            return
        }
        onPointerDownAtViewPoint?(convert(event.locationInWindow, from: nil))

        // 2. Press at the same position after the pointer has settled.
        let id = nextTouchID
        nextTouchID += 1
        let settleNanoseconds = UInt64(max(0, pointerSettleDelay) * 1_000_000_000)
        var touch = ActiveTouch(id: id, startPoint: point, point: point, sentPoint: point)
        touch.pressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: settleNanoseconds)
            guard let self, !Task.isCancelled,
                  var current = self.activeTouch, current.id == id
            else { return }
            current.pressTask = nil
            let pressReport = self.encoder.press(.left, at: current.startPoint)
            guard self.onPointerReport?(pressReport) ?? false else {
                self.encoder.reset()
                self.activeTouch = nil
                return
            }
            current.pressSent = true
            self.activeTouch = current

            // The mouse may already have moved while the press was pending.
            if current.point != current.sentPoint {
                let catchUpReport = self.encoder.move(to: current.point)
                if self.onPointerReport?(catchUpReport) ?? false {
                    current.sentPoint = current.point
                }
                self.activeTouch = current
            }
            if current.pendingRelease {
                self.scheduleRelease(for: id)
            }
        }
        activeTouch = touch
    }

    public override func mouseDragged(with event: NSEvent) {
        guard var touch = activeTouch,
              let point = normalizedPoint(for: event, clamping: true)
        else { return }
        touch.point = point
        if touch.pressSent {
            let report = encoder.move(to: point)
            if onPointerReport?(report) ?? false {
                touch.sentPoint = point
            }
        }
        activeTouch = touch
    }

    public override func mouseUp(with event: NSEvent) {
        guard var touch = activeTouch,
              let point = normalizedPoint(for: event, clamping: true)
        else { return }
        touch.point = point
        if touch.pressSent {
            activeTouch = touch
            finishTouch()
        } else {
            // Released before the settle delay elapsed: let the press task
            // dispatch press + short hold + release so the tap still lands.
            touch.pendingRelease = true
            activeTouch = touch
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        handleScroll(
            deltaY: Double(event.scrollingDeltaY),
            precise: event.hasPreciseScrollingDeltas,
            at: viewPoint
        )
    }

    /// Testable entry point for scroll handling in view coordinates.
    func handleScroll(deltaY: Double, precise: Bool, at viewPoint: CGPoint) {
        guard let point = PointerInputGeometry.clampedNormalizedPoint(
            viewPoint: viewPoint,
            in: bounds,
            contentSize: contentSize
        ) else { return }
        guard let report = encoder.scroll(deltaY: deltaY, precise: precise, at: point) else { return }
        _ = onPointerReport?(report)
    }

    public override func keyDown(with event: NSEvent) {
        guard let stroke = MacKeyboardInput.stroke(for: event) else {
            // Command shortcuts and unmapped keys stay with AppKit.
            super.keyDown(with: event)
            return
        }
        _ = onKeyboardStroke?(stroke)
    }

    public override func flagsChanged(with event: NSEvent) {
        // Modifier state is sampled from each keyDown event; nothing to send.
        super.flagsChanged(with: event)
    }

    /// Clears pressed-button state and cancels pending press/release work.
    public func resetInputState() {
        activeTouch?.pressTask?.cancel()
        activeTouch?.releaseTask?.cancel()
        activeTouch = nil
        encoder.reset()
    }

    private func scheduleRelease(for id: Int) {
        guard var touch = activeTouch, touch.id == id, touch.pressSent else { return }
        touch.releaseTask?.cancel()
        let holdNanoseconds = UInt64(max(0, clickHoldDuration) * 1_000_000_000)
        touch.releaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: holdNanoseconds)
            guard let self, !Task.isCancelled,
                  let current = self.activeTouch, current.id == id, current.pressSent
            else { return }
            self.finishTouch()
        }
        activeTouch = touch
    }

    private func finishTouch() {
        guard var touch = activeTouch else { return }
        touch.pressTask?.cancel()
        touch.releaseTask?.cancel()
        if touch.pressSent {
            if touch.point != touch.sentPoint {
                let moveReport = encoder.move(to: touch.point)
                _ = onPointerReport?(moveReport)
                touch.sentPoint = touch.point
            }
            let releaseReport = encoder.release(.left, at: touch.point)
            _ = onPointerReport?(releaseReport)
        }
        activeTouch = nil
    }

    private func normalizedPoint(for event: NSEvent, clamping: Bool) -> NormalizedInputPoint? {
        let viewPoint = convert(event.locationInWindow, from: nil)
        if clamping {
            return PointerInputGeometry.clampedNormalizedPoint(
                viewPoint: viewPoint,
                in: bounds,
                contentSize: contentSize
            )
        }
        return PointerInputGeometry.normalizedPoint(
            viewPoint: viewPoint,
            in: bounds,
            contentSize: contentSize
        )
    }
}

/// Translates AppKit key events into HID keyboard strokes (US ANSI layout).
enum MacKeyboardInput {
    static func stroke(for event: NSEvent) -> HIDKeyboardStroke? {
        // Leave Command shortcuts (⌘W, ⌘Q, …) to macOS/AppKit.
        guard !event.modifierFlags.contains(.command) else { return nil }
        let modifiers = hidModifiers(from: event.modifierFlags)
        guard let usage = HIDKeyboardUsage.usage(
            forMacKeyCode: UInt16(event.keyCode),
            characters: event.charactersIgnoringModifiers
        ) else { return nil }
        return HIDKeyboardReport.stroke(modifiers: modifiers, keys: [usage], holdDuration: 0.025)
    }

    static func hidModifiers(from flags: NSEvent.ModifierFlags) -> HIDModifiers {
        var modifiers: HIDModifiers = []
        if flags.contains(.shift) { modifiers.insert(.leftShift) }
        if flags.contains(.control) { modifiers.insert(.leftControl) }
        if flags.contains(.option) { modifiers.insert(.leftAlt) }
        return modifiers
    }
}
