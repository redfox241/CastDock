import AppKit
import CoreVideo
import MetalKit
import CastDockCore

/// One independent native video window per AirPlay slot/client session.
/// Uses a `MirrorWindow` (double-click zoom/drag), a fixed header toolbar and
/// an `MTKView` driven by `MetalVideoRenderer`. The view also maps pointer and
/// keyboard input inside the aspect-fit video to BLE HID reports.
@MainActor
public final class MirrorVideoWindowController: NSObject, NSWindowDelegate {
    public let window: MirrorWindow
    public let renderer: MetalVideoRenderer?
    public let headerView: MirrorHeaderView
    public let videoView: MirrorVideoView
    let overlayView: MirrorOverlayView
    public var onClosed: (@MainActor () -> Void)?

    private var lastInputRejectedHintTime: TimeInterval = 0
    private var videoPixelSize: CGSize = .zero
    private var appliedOrientation: VideoDisplayOrientation?
    private var pendingFitAfterRestore = false
    private var hasPresentedFrame = false

    public static let defaultContentSize = NSSize(width: 960, height: 600)

    public init(
        title: String,
        contentSize: NSSize = MirrorVideoWindowController.defaultContentSize,
        initialVolume: Float = AudioPCMPlayer.defaultVolume,
        connection: MirrorConnectionKind = .airPlay(serviceName: "CastDock"),
        onVolumeChanged: ((Float) -> Void)? = nil,
        onRemoteAction: ((RemoteControlAction) -> Bool)? = nil,
        onInput: ((MirrorWindowInput) -> Bool)? = nil
    ) {
        let window = MirrorWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.minSize = NSSize(width: 320, height: MirrorHeaderView.preferredHeight + 200)
        window.backgroundColor = .black
        // Keep every mirror window above normal windows, including while
        // another app is in full screen or the user switches Spaces.
        window.level = .floating
        window.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])

        let rootView = NSView(frame: NSRect(origin: .zero, size: contentSize))
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.black.cgColor

        let header = MirrorHeaderView(frame: NSRect(
            x: 0,
            y: 0,
            width: contentSize.width,
            height: MirrorHeaderView.preferredHeight
        ))
        header.setTitle(title)
        header.setVolume(initialVolume)

        let videoView = MirrorVideoView(frame: .zero, device: nil)
        let overlayView = MirrorOverlayView(frame: .zero)
        overlayView.configure(connection: connection)
        overlayView.setWaiting(true)
        let renderer = MetalVideoRenderer()
        if let renderer {
            renderer.attach(to: videoView)
        }

        rootView.addSubview(videoView)
        rootView.addSubview(overlayView)
        rootView.addSubview(header)
        window.contentView = rootView

        self.window = window
        self.headerView = header
        self.videoView = videoView
        self.renderer = renderer
        self.overlayView = overlayView
        super.init()

        layoutContent(rootSize: contentSize)
        window.delegate = self
        window.videoAspectProvider = { [weak self] in
            guard let self, self.videoPixelSize.width > 0, self.videoPixelSize.height > 0 else {
                return nil
            }
            return self.videoPixelSize.width / self.videoPixelSize.height
        }

        header.onVolumeChanged = { value in
            onVolumeChanged?(value)
        }
        header.onRemoteAction = { [weak self] action in
            let handled = onRemoteAction?(action) ?? false
            self?.showRemoteResult(action: action, handled: handled)
        }
        header.onToggleMaximize = { [weak self] in
            self?.window.toggleMaximized()
        }
        window.onMaximizedChanged = { [weak self] maximized in
            guard let self else { return }
            self.headerView.setMaximized(maximized)
            if !maximized, self.pendingFitAfterRestore, self.videoPixelSize.width > 0 {
                self.pendingFitAfterRestore = false
                self.fitWindowToVideo(self.videoPixelSize)
            }
        }

        videoView.onPointerDownAtViewPoint = { [weak overlayView] point in
            overlayView?.addRipple(at: point)
        }
        videoView.onPointerReport = { [weak self] report in
            let handled = onInput?(.pointer(report)) ?? false
            if !handled { self?.showInputRejectedHint() }
            return handled
        }
        videoView.onKeyboardStroke = { [weak self] stroke in
            let handled = onInput?(.keyboard(stroke)) ?? false
            if !handled { self?.showInputRejectedHint() }
            return handled
        }

        window.center()
    }

    private func layoutContent(rootSize: NSSize) {
        guard let contentView = window.contentView else { return }
        let bounds = contentView.bounds
        let headerHeight = MirrorHeaderView.preferredHeight
        headerView.frame = NSRect(
            x: 0,
            y: bounds.height - headerHeight,
            width: bounds.width,
            height: headerHeight
        )
        headerView.autoresizingMask = [.width, .minYMargin]
        let videoFrame = NSRect(
            x: 0,
            y: 0,
            width: bounds.width,
            height: max(0, bounds.height - headerHeight)
        )
        videoView.frame = videoFrame
        videoView.autoresizingMask = [.width, .height]
        overlayView.frame = videoFrame
        overlayView.autoresizingMask = [.width, .height]
        _ = rootSize
    }

    public func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(videoView)
    }

    public func present(pixelBuffer: CVPixelBuffer) {
        if !hasPresentedFrame {
            hasPresentedFrame = true
            overlayView.setWaiting(false)
            headerView.setActive(true)
        }
        let pixelSize = CGSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        let sizeChanged = pixelSize != videoPixelSize
        videoPixelSize = pixelSize
        if videoView.contentSize != pixelSize {
            videoView.contentSize = pixelSize
        }
        if sizeChanged {
            updateWindowOrientation(for: pixelSize)
        }
        renderer?.enqueue(pixelBuffer)
    }

    /// Fits the window to the video on the first frame and whenever the video
    /// flips between portrait and landscape. Same-orientation size changes and
    /// manual user resizes keep the current window frame.
    private func updateWindowOrientation(for videoSize: CGSize) {
        guard let orientation = VideoWindowLayout.orientation(of: videoSize) else { return }
        let isFirstVideo = appliedOrientation == nil
        guard isFirstVideo || appliedOrientation != orientation else { return }
        appliedOrientation = orientation
        if window.isMaximized {
            pendingFitAfterRestore = true
            return
        }
        pendingFitAfterRestore = false
        fitWindowToVideo(videoSize)
    }

    private func fitWindowToVideo(_ videoSize: CGSize) {
        guard let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visibleFrame = screen.visibleFrame
        guard let contentSize = VideoWindowLayout.fittedContentSize(
            videoSize: videoSize,
            headerHeight: MirrorHeaderView.preferredHeight,
            visibleFrameSize: visibleFrame.size
        ) else { return }
        let newFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
        let currentFrame = window.frame
        let proposedOrigin = CGPoint(
            x: currentFrame.midX - newFrameSize.width / 2,
            y: currentFrame.maxY - newFrameSize.height
        )
        let origin = VideoWindowLayout.constrainedOrigin(
            proposedOrigin: proposedOrigin,
            frameSize: newFrameSize,
            within: visibleFrame
        )
        window.setFrame(NSRect(origin: origin, size: newFrameSize), display: true)
    }

    public func updateTitle(_ title: String) {
        window.title = title
        headerView.setTitle(title)
    }

    public func updateVolume(_ volume: Float) {
        headerView.setVolume(volume)
    }

    public func updateWarning(_ warning: String?) {
        headerView.setWarning(warning)
    }

    /// Shows a connection/capture error in the waiting overlay; nil restores
    /// the default trust/platform hint.
    public func updateWaitingHint(_ hint: String?) {
        overlayView.setWaitingHint(hint)
    }

    public func close() {
        window.close()
    }

    public func windowWillClose(_ notification: Notification) {
        _ = notification
        onClosed?()
    }

    public func windowDidResize(_ notification: Notification) {
        _ = notification
        window.refreshMaximizedState()
    }

    public func windowDidMove(_ notification: Notification) {
        _ = notification
        window.refreshMaximizedState()
    }

    private func showInputRejectedHint() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastInputRejectedHintTime > 2.5 else { return }
        lastInputRejectedHintTime = now
        headerView.showTransientStatus("蓝牙 HID 尚未接入（等待 iPhone 通过蓝牙连接）")
    }

    private func showRemoteResult(action: RemoteControlAction, handled: Bool) {
        if handled {
            headerView.showTransientStatus("已发送：\(action.displayName)")
        } else {
            headerView.showTransientStatus("\(action.displayName)：蓝牙 HID 尚未接入（等待 iPhone 通过蓝牙连接）")
        }
    }
}
