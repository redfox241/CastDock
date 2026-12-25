import AppKit
import CastDockCore

/// AppKit window used by every mirror session. Owns maximize/restore state,
/// handles header double-click zoom / drag so the UI layer stays declarative,
/// and maximizes to the largest aspect-preserving rectangle on the screen.
@MainActor
public final class MirrorWindow: NSWindow {
    public private(set) var isMaximized = false
    public var onMaximizedChanged: ((Bool) -> Void)?
    /// Test seam; production maximizes to the largest aspect-preserving frame.
    public var maximizeFrameProvider: (() -> NSRect?)?
    /// Current video pixel aspect ratio (width / height) when a frame exists.
    public var videoAspectProvider: (() -> CGFloat?)?

    private var restoreFrame: NSRect?
    private var lastHeaderClick: (time: TimeInterval, point: NSPoint)?

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    /// Called by the header view for clicks on the title area.
    public func handleHeaderMouseDown(_ event: NSEvent) {
        let point = event.locationInWindow
        if event.clickCount == 2 || Self.shouldTreatAsDoubleClick(
            clickCount: event.clickCount,
            eventTime: event.timestamp,
            eventPoint: point,
            lastClick: lastHeaderClick
        ) {
            lastHeaderClick = nil
            toggleMaximized()
            return
        }
        lastHeaderClick = (event.timestamp, point)
        performDrag(with: event)
    }

    /// A second nearby press within the system double-click interval still
    /// counts as a double-click when AppKit reports clickCount == 1 after the
    /// first press ran a `performDrag` tracking loop.
    static func shouldTreatAsDoubleClick(
        clickCount: Int,
        eventTime: TimeInterval,
        eventPoint: NSPoint,
        lastClick: (time: TimeInterval, point: NSPoint)?
    ) -> Bool {
        if clickCount >= 2 { return true }
        guard let lastClick else { return false }
        let elapsed = eventTime - lastClick.time
        guard elapsed >= 0, elapsed <= NSEvent.doubleClickInterval else { return false }
        let distance = hypot(eventPoint.x - lastClick.point.x, eventPoint.y - lastClick.point.y)
        return distance <= 8
    }

    public func toggleMaximized() {
        if isMaximized {
            let restored = restoreFrame
            isMaximized = false
            restoreFrame = nil
            if let restored {
                setFrame(restored, display: true)
            }
            onMaximizedChanged?(false)
        } else {
            guard let target = maximizeFrame else { return }
            restoreFrame = frame
            isMaximized = true
            setFrame(target, display: true)
            onMaximizedChanged?(true)
        }
    }

    /// Reconciles state after the user drags or resizes the window manually.
    public func refreshMaximizedState() {
        guard let target = maximizeFrame else { return }
        let matches = abs(frame.origin.x - target.origin.x) < 1
            && abs(frame.origin.y - target.origin.y) < 1
            && abs(frame.size.width - target.size.width) < 1
            && abs(frame.size.height - target.size.height) < 1
        if matches != isMaximized {
            isMaximized = matches
            if !matches {
                restoreFrame = nil
            }
            onMaximizedChanged?(isMaximized)
        }
    }

    private var maximizeFrame: NSRect? {
        if let maximizeFrameProvider {
            return maximizeFrameProvider()
        }
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen = targetScreen else { return nil }
        guard let aspect = videoAspectProvider?(), aspect.isFinite, aspect > 0.01 else {
            return screen.visibleFrame
        }
        return Self.aspectFitMaximizedFrame(for: self, aspect: aspect, visibleFrame: screen.visibleFrame)
    }

    /// Largest rectangle inside `visibleFrame` (inset by `margin`) whose video
    /// area preserves `aspect` below the fixed header. Mirrors the reference
    /// mirror-window zoom design: maximizing keeps the picture at its natural
    /// aspect ratio instead of adding letterbox bars.
    static func aspectFitMaximizedFrame(
        for window: NSWindow,
        aspect: CGFloat,
        visibleFrame: NSRect,
        margin: CGFloat = 10
    ) -> NSRect {
        let available = visibleFrame.insetBy(dx: margin, dy: margin)
        let currentContent = window.contentRect(forFrameRect: window.frame)
        let titlebarExtra = max(0, window.frame.height - currentContent.height)
        guard let contentSize = VideoWindowLayout.aspectFitContentSize(
            aspectRatio: aspect,
            headerHeight: MirrorHeaderView.preferredHeight,
            availableSize: CGSize(
                width: available.width,
                height: max(1, available.height - titlebarExtra)
            )
        ) else {
            return visibleFrame
        }
        let frameSize = window.frameRect(
            forContentRect: NSRect(origin: .zero, size: contentSize)
        ).size
        let origin = NSPoint(
            x: (available.midX - frameSize.width / 2).rounded(),
            y: (available.midY - frameSize.height / 2).rounded()
        )
        return NSRect(origin: origin, size: frameSize)
    }
}
