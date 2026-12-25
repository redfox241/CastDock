import AppKit
import Testing
@testable import CastDockCore
@testable import CastDockUI

@MainActor
struct MirrorChromeTests {
    @Test func headerAtMinimumWidthKeepsAllRemoteButtonsReachable() {
        let controller = MirrorVideoWindowController(title: "CastDock 1 — iPhone")
        defer { controller.close() }
        let header = controller.headerView
        header.frame = NSRect(x: 0, y: 0, width: 320, height: MirrorHeaderView.preferredHeight)
        header.layoutSubtreeIfNeeded()

        #expect(header.volumeSlider.isHidden)
        #expect(header.volumeValueLabel.isHidden)
        #expect(header.volumeUpButton.isHidden)
        #expect(header.volumeDownButton.isHidden)
        #expect(header.muteButton.isHidden)

        let controls = header.actionButtons + [header.maximizeButton]
        #expect(header.actionButtons.count == RemoteControlAction.allCases.count)
        for button in controls {
            #expect(!button.isHidden)
            #expect(button.frame.width == 24)
            #expect(button.frame.minX >= 0)
            #expect(button.frame.maxX <= header.bounds.width + 0.5)
            #expect(button.frame.minY >= 0)
            #expect(button.frame.maxY <= header.bounds.height + 0.5)
        }
        let frames = controls.map(\.frame).sorted { $0.minX < $1.minX }
        for (left, right) in zip(frames, frames.dropFirst()) {
            #expect(left.maxX <= right.minX)
        }
        // Title capsule sits between the traffic-light reserve and the first button.
        let titleRect = header.titleLabel.convert(header.titleLabel.bounds, to: header)
        #expect(titleRect.minX >= 58)
        #expect(titleRect.maxX <= frames[0].minX + 0.5)
    }

    @Test func wideHeaderShowsAudioCapsuleAndKeepsControlsInsideBounds() {
        let controller = MirrorVideoWindowController(title: "CastDock 1 — iPhone", initialVolume: 0.5)
        defer { controller.close() }
        let header = controller.headerView
        header.frame = NSRect(x: 0, y: 0, width: 960, height: MirrorHeaderView.preferredHeight)
        header.layoutSubtreeIfNeeded()

        #expect(!header.volumeSlider.isHidden)
        #expect(!header.volumeValueLabel.isHidden)
        #expect(!header.volumeUpButton.isHidden)
        #expect(!header.volumeDownButton.isHidden)
        #expect(!header.muteButton.isHidden)
        #expect(header.volumeValueLabel.stringValue == "50%")
        for view in [
            header.volumeSlider, header.volumeValueLabel, header.volumeUpButton,
            header.volumeDownButton, header.muteButton,
        ] + header.actionButtons + [header.maximizeButton] {
            #expect(view.frame.width > 0)
            #expect(view.frame.minX >= 0)
            #expect(view.frame.maxX <= header.bounds.width + 0.5)
        }
        #expect(header.volumeSlider.frame.maxX <= header.volumeUpButton.frame.minX)
        #expect(header.volumeValueLabel.frame.maxX <= header.actionButtons[0].frame.minX)
    }

    @Test func muteButtonZeroesAndRestoresVolume() {
        let controller = MirrorVideoWindowController(title: "Slot 1", initialVolume: 0.6)
        defer { controller.close() }
        let header = controller.headerView
        header.frame = NSRect(x: 0, y: 0, width: 960, height: MirrorHeaderView.preferredHeight)
        header.muteButton.performClick(nil)
        #expect(header.volumeValueLabel.stringValue == "0%")
        #expect(header.muteButton.toolTip == "取消静音")
        header.muteButton.performClick(nil)
        #expect(header.volumeValueLabel.stringValue == "60%")
        #expect(header.muteButton.toolTip == "静音")
    }

    @Test func waitingOverlayBadgeAndFirstFrameTransition() throws {
        let controller = MirrorVideoWindowController(
            title: "CastDock 2 — iPhone",
            connection: .airPlay(serviceName: "CastDock 2")
        )
        defer { controller.close() }
        controller.window.contentView?.layoutSubtreeIfNeeded()

        #expect(controller.overlayView.isWaiting)
        #expect(controller.overlayView.badgeText == "AIRPLAY MIRROR")
        #expect(controller.overlayView.waitingView.titleText.contains("CastDock 2"))
        #expect(controller.overlayView.waitingView.hintText.contains("CastDock 2"))
        #expect(controller.overlayView.frame == controller.videoView.frame)
        #expect(controller.overlayView.frame.height == MirrorVideoWindowController.defaultContentSize.height - MirrorHeaderView.preferredHeight)

        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 160, height: 90)))
        #expect(!controller.overlayView.isWaiting)
        #expect(controller.overlayView.badgeText == "AIRPLAY MIRROR")
    }

    @Test func transparentOverlayDoesNotCoverVideoAfterFirstFrame() throws {
        let controller = MirrorVideoWindowController(title: "Slot 1")
        defer { controller.close() }
        controller.window.contentView?.layoutSubtreeIfNeeded()

        // Regression: the feedback overlay sits above the MTKView; an opaque
        // layer background here hid every video frame (audio-only symptom).
        let background = try #require(controller.overlayView.layer?.backgroundColor)
        #expect(background.alpha == 0)
        #expect(!controller.overlayView.isOpaque)
        #expect(!controller.overlayView.waitingView.isHidden)

        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 160, height: 90)))
        #expect(controller.overlayView.waitingView.isHidden)
        let afterFirstFrame = try #require(controller.overlayView.layer?.backgroundColor)
        #expect(afterFirstFrame.alpha == 0)
    }

    @Test func usbConnectionUsesUSBBadgeAndTrustHint() {
        let controller = MirrorVideoWindowController(
            title: "Alice's iPhone — USB",
            connection: .usb(deviceName: "Alice's iPhone")
        )
        defer { controller.close() }
        #expect(controller.overlayView.badgeText == "USB CAPTURE")
        #expect(controller.overlayView.waitingView.titleText.contains("Alice's iPhone"))
        #expect(controller.overlayView.waitingView.hintText.contains("信任"))

        // Capture failures surface in the waiting overlay itself, and a later
        // success/retry restores the default hint.
        controller.updateWaitingHint("未收到 USB 画面：请解锁 iPhone")
        #expect(controller.overlayView.waitingView.hintText == "未收到 USB 画面：请解锁 iPhone")
        controller.updateWaitingHint(nil)
        #expect(controller.overlayView.waitingView.hintText.contains("信任"))
    }

    @Test func acceptedPointerDownAddsRippleAndRejectedDoesNot() throws {
        var accepted = true
        let controller = MirrorVideoWindowController(
            title: "Slot 1",
            onInput: { _ in accepted }
        )
        defer { controller.close() }
        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 128, height: 96)))
        controller.window.setFrame(NSRect(x: 0, y: 0, width: 640, height: 452), display: false)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.videoView.layoutSubtreeIfNeeded()

        let view = controller.videoView
        let rect = try #require(PointerInputGeometry.contentRect(contentSize: view.contentSize, in: view.bounds))
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let event = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: view.convert(point, to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: controller.window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))

        #expect(controller.overlayView.activeRippleCount == 0)
        view.mouseDown(with: event)
        #expect(controller.overlayView.activeRippleCount == 1)

        view.resetInputState()
        accepted = false
        view.mouseDown(with: event)
        #expect(controller.overlayView.activeRippleCount == 1)
    }

    @Test func maximizeFramePreservesVideoAspectWithinVisibleFrame() throws {
        let controller = MirrorVideoWindowController(title: "Slot 1")
        defer { controller.close() }
        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 160, height: 90)))
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)

        let landscape = MirrorWindow.aspectFitMaximizedFrame(
            for: controller.window,
            aspect: 16.0 / 9.0,
            visibleFrame: visible,
            margin: 10
        )
        #expect(landscape.minX >= 9.5)
        #expect(landscape.maxX <= 1430.5)
        #expect(landscape.minY >= 9.5)
        #expect(landscape.maxY <= 890.5)
        #expect(abs(landscape.midX - visible.midX) <= 1)
        #expect(abs(landscape.midY - visible.midY) <= 1)
        let landscapeContent = controller.window.contentRect(forFrameRect: landscape)
        let landscapeVideoHeight = landscapeContent.height - MirrorHeaderView.preferredHeight
        #expect(landscapeVideoHeight > 0)
        #expect(abs(landscapeContent.width / landscapeVideoHeight - 16.0 / 9.0) < 0.02)

        let portrait = MirrorWindow.aspectFitMaximizedFrame(
            for: controller.window,
            aspect: 9.0 / 19.5,
            visibleFrame: visible,
            margin: 10
        )
        #expect(portrait.minX >= 9.5)
        #expect(portrait.maxX <= 1430.5)
        #expect(portrait.minY >= 9.5)
        #expect(portrait.maxY <= 890.5)
        #expect(portrait.height > portrait.width)
        let portraitContent = controller.window.contentRect(forFrameRect: portrait)
        let portraitVideoHeight = portraitContent.height - MirrorHeaderView.preferredHeight
        #expect(portraitVideoHeight > 0)
        #expect(abs(portraitContent.width / portraitVideoHeight - 9.0 / 19.5) < 0.02)
    }

    @Test func headerDoubleClickFallbackRecognizesSecondNearbyPress() {
        let first = (time: TimeInterval(10), point: NSPoint(x: 120, y: 30))
        #expect(MirrorWindow.shouldTreatAsDoubleClick(
            clickCount: 1,
            eventTime: 10.2,
            eventPoint: NSPoint(x: 124, y: 31),
            lastClick: first
        ))
        #expect(!MirrorWindow.shouldTreatAsDoubleClick(
            clickCount: 1,
            eventTime: 10.9,
            eventPoint: NSPoint(x: 120, y: 30),
            lastClick: first
        ))
        #expect(!MirrorWindow.shouldTreatAsDoubleClick(
            clickCount: 1,
            eventTime: 10.2,
            eventPoint: NSPoint(x: 200, y: 30),
            lastClick: first
        ))
        #expect(MirrorWindow.shouldTreatAsDoubleClick(
            clickCount: 2,
            eventTime: 10.2,
            eventPoint: .zero,
            lastClick: nil
        ))
    }

    @Test func mirrorWindowFloatsAboveAllWindowsAndFullScreenSpaces() {
        let controller = MirrorVideoWindowController(title: "Slot 1")
        defer { controller.close() }
        #expect(controller.window.level == .floating)
        #expect(controller.window.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(controller.window.collectionBehavior.contains(.fullScreenAuxiliary))
    }
}
