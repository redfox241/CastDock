import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import CastDockCore
@testable import CastDockUI

struct VideoWindowLayoutTests {
    @Test func orientationFollowsPixelDimensions() {
        #expect(VideoWindowLayout.orientation(of: CGSize(width: 1170, height: 2532)) == .portrait)
        #expect(VideoWindowLayout.orientation(of: CGSize(width: 1920, height: 1080)) == .landscape)
        #expect(VideoWindowLayout.orientation(of: CGSize(width: 1080, height: 1080)) == .landscape)
        #expect(VideoWindowLayout.orientation(of: .zero) == nil)
        #expect(VideoWindowLayout.orientation(of: CGSize(width: -10, height: 10)) == nil)
    }

    @Test func fitsLandscapeAndPortraitWindowsWithinVisibleFrame() throws {
        let visible = CGSize(width: 1440, height: 820)
        let headerHeight: CGFloat = 52

        let landscape = try #require(VideoWindowLayout.fittedContentSize(
            videoSize: CGSize(width: 1920, height: 1080),
            headerHeight: headerHeight,
            visibleFrameSize: visible
        ))
        #expect(landscape == CGSize(width: 960, height: 592))
        #expect(abs(landscape.width / (landscape.height - headerHeight) - 16.0 / 9.0) < 0.01)

        let portrait = try #require(VideoWindowLayout.fittedContentSize(
            videoSize: CGSize(width: 1170, height: 2532),
            headerHeight: headerHeight,
            visibleFrameSize: visible
        ))
        #expect(portrait.height > portrait.width)
        #expect(portrait.height <= visible.height - 80)
        let portraitAspect = portrait.width / (portrait.height - headerHeight)
        #expect(abs(portraitAspect - 1170.0 / 2532.0) < 0.01)

        #expect(VideoWindowLayout.fittedContentSize(
            videoSize: .zero,
            headerHeight: headerHeight,
            visibleFrameSize: visible
        ) == nil)
    }

    @Test func scalesDownOnSmallScreens() throws {
        let visible = CGSize(width: 900, height: 560)
        let headerHeight: CGFloat = 52
        let landscape = try #require(VideoWindowLayout.fittedContentSize(
            videoSize: CGSize(width: 1920, height: 1080),
            headerHeight: headerHeight,
            visibleFrameSize: visible,
            margin: 40
        ))
        // Available video height = 560 - 80 - 52 = 428.
        #expect(abs((landscape.height - headerHeight) - 428) < 1)
        #expect(landscape.width < 900)
        #expect(landscape.width / (landscape.height - headerHeight) > 1.7)

        let portrait = try #require(VideoWindowLayout.fittedContentSize(
            videoSize: CGSize(width: 1170, height: 2532),
            headerHeight: headerHeight,
            visibleFrameSize: visible,
            margin: 40
        ))
        #expect(portrait.height <= 560 - 80)
        #expect(portrait.width < portrait.height)
    }

    @Test func aspectFitContentSizePreservesVideoAspectInsideAvailableArea() throws {
        let landscape = try #require(VideoWindowLayout.aspectFitContentSize(
            aspectRatio: 16.0 / 9.0,
            headerHeight: 40,
            availableSize: CGSize(width: 1420, height: 880)
        ))
        #expect(landscape.width == 1420)
        #expect(abs((landscape.height - 40) - 1420.0 / (16.0 / 9.0)) < 1)
        #expect(landscape.height <= 880)

        let portrait = try #require(VideoWindowLayout.aspectFitContentSize(
            aspectRatio: 9.0 / 19.5,
            headerHeight: 40,
            availableSize: CGSize(width: 1420, height: 880)
        ))
        #expect(abs(portrait.height - 880) <= 1)
        #expect(portrait.width < portrait.height)
        #expect(abs(portrait.width / (portrait.height - 40) - 9.0 / 19.5) < 0.01)

        #expect(VideoWindowLayout.aspectFitContentSize(
            aspectRatio: 0,
            headerHeight: 40,
            availableSize: CGSize(width: 100, height: 100)
        ) == nil)
        #expect(VideoWindowLayout.aspectFitContentSize(
            aspectRatio: 1.5,
            headerHeight: 100,
            availableSize: CGSize(width: 100, height: 100)
        ) == nil)
    }

    @Test func constrainedOriginKeepsWindowInsideVisibleFrame() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 400, height: 700)
        #expect(VideoWindowLayout.constrainedOrigin(
            proposedOrigin: CGPoint(x: 2000, y: 500),
            frameSize: size,
            within: visible
        ) == CGPoint(x: 1028, y: 188))
        #expect(VideoWindowLayout.constrainedOrigin(
            proposedOrigin: CGPoint(x: -100, y: -50),
            frameSize: size,
            within: visible
        ) == CGPoint(x: 12, y: 12))
        #expect(VideoWindowLayout.constrainedOrigin(
            proposedOrigin: CGPoint(x: 200, y: 100),
            frameSize: size,
            within: visible
        ) == CGPoint(x: 200, y: 100))
    }
}

@MainActor
struct WindowZoomTests {
    @Test func firstToggleMaximizesAndSecondToggleRestoresSmallFrame() {
        let state = WindowZoomState()
        let small = NSRect(x: 160, y: 140, width: 1040, height: 680)
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)

        let maximized = state.toggledFrame(currentFrame: small, visibleFrame: visible)
        #expect(maximized == visible)
        #expect(state.isMaximized)
        #expect(state.restoreFrame == small)

        let restored = state.toggledFrame(currentFrame: maximized, visibleFrame: visible)
        #expect(restored == small)
        #expect(!state.isMaximized)
        #expect(state.restoreFrame == nil)
    }

    @Test func toggleFromAlreadyFullScreenRestoresDefaultSmallWindow() {
        let state = WindowZoomState()
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)

        let small = state.toggledFrame(currentFrame: visible, visibleFrame: visible)
        #expect(abs(small.width - 1040) <= 1)
        #expect(abs(small.height - 680) <= 1)
        #expect(visible.contains(small))
        #expect(!state.isMaximized)

        let maximized = state.toggledFrame(currentFrame: small, visibleFrame: visible)
        #expect(maximized == visible)
        #expect(state.restoreFrame == small)
    }

    @Test func manualResizeWhileMaximizedBecomesNewRestoreSize() {
        let state = WindowZoomState()
        let small = NSRect(x: 160, y: 140, width: 1040, height: 680)
        let medium = NSRect(x: 240, y: 200, width: 1180, height: 720)
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)

        #expect(state.toggledFrame(currentFrame: small, visibleFrame: visible) == visible)
        // Maximized state + user resized to medium → maximize again, remember medium.
        #expect(state.toggledFrame(currentFrame: medium, visibleFrame: visible) == visible)
        #expect(state.restoreFrame == medium)
        #expect(state.toggledFrame(currentFrame: visible, visibleFrame: visible) == medium)
    }

    @Test func defaultSmallFrameClampsToTinyVisibleScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1000, height: 620)
        let frame = WindowZoomState.defaultSmallFrame(visibleFrame: visible)
        #expect(frame.width == 960)
        #expect(frame.height == 580)
        #expect(visible.contains(frame))
    }
}

@MainActor
struct VideoWindowOrientationUITests {
    @Test func firstFrameFitsPortraitWindowAndLandscapeSwitchesOrientation() throws {
        let controller = MirrorVideoWindowController(title: "Slot 1")
        defer { controller.close() }
        controller.window.setFrame(NSRect(x: 120, y: 120, width: 960, height: 600), display: false)

        let portrait = try #require(SyntheticVideoFactory.makeBGRA(width: 90, height: 160))
        controller.present(pixelBuffer: portrait)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.videoView.layoutSubtreeIfNeeded()

        let portraitFrame = controller.window.frame
        #expect(portraitFrame.height > portraitFrame.width, "expected portrait frame, got \(portraitFrame)")
        let portraitVideo = controller.videoView.bounds
        #expect(portraitVideo.height > portraitVideo.width)
        #expect(abs(portraitVideo.width / portraitVideo.height - 90.0 / 160.0) < 0.04)
        #expect(controller.headerView.volumeSlider.isHidden)
        #expect(controller.headerView.actionButtons.allSatisfy { !$0.isHidden })
        for button in controller.headerView.actionButtons + [controller.headerView.maximizeButton] {
            #expect(button.frame.minX >= 0)
            #expect(button.frame.maxX <= controller.headerView.bounds.width + 0.5)
        }

        let landscape = try #require(SyntheticVideoFactory.makeBGRA(width: 160, height: 90))
        controller.present(pixelBuffer: landscape)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        controller.videoView.layoutSubtreeIfNeeded()

        let landscapeFrame = controller.window.frame
        #expect(landscapeFrame.width > landscapeFrame.height, "expected landscape frame, got \(landscapeFrame)")
        let landscapeVideo = controller.videoView.bounds
        #expect(abs(landscapeVideo.width / landscapeVideo.height - 160.0 / 90.0) < 0.04)
        #expect(!controller.headerView.volumeSlider.isHidden)

        if let screen = controller.window.screen ?? NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            #expect(landscapeFrame.minX >= visible.minX - 1)
            #expect(landscapeFrame.maxX <= visible.maxX + 1)
            #expect(landscapeFrame.minY >= visible.minY - 1)
            #expect(landscapeFrame.maxY <= visible.maxY + 1)
        }
    }

    @Test func manualResizeAndSameOrientationFramesKeepWindowFrame() throws {
        let controller = MirrorVideoWindowController(title: "Slot 1")
        defer { controller.close() }
        controller.window.setFrame(NSRect(x: 100, y: 100, width: 960, height: 600), display: false)

        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 90, height: 160)))
        #expect(controller.window.frame.height > controller.window.frame.width)

        let customFrame = NSRect(x: 150, y: 150, width: 430, height: 780)
        controller.window.setFrame(customFrame, display: false)
        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 90, height: 160)))
        #expect(controller.window.frame == customFrame)

        // Same orientation, different resolution: keep the user's frame.
        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 100, height: 180)))
        #expect(controller.window.frame == customFrame)

        // Orientation flip refits to the new orientation.
        controller.present(pixelBuffer: try #require(SyntheticVideoFactory.makeBGRA(width: 180, height: 100)))
        #expect(controller.window.frame.width > controller.window.frame.height)
    }

    @Test func compactHeaderHidesVolumeControlsAndKeepsRemoteButtonsReachable() {
        let controller = MirrorVideoWindowController(title: "Slot 1")
        defer { controller.close() }
        let header = controller.headerView
        header.frame = NSRect(x: 0, y: 0, width: 380, height: MirrorHeaderView.preferredHeight)
        header.layoutSubtreeIfNeeded()

        #expect(header.volumeSlider.isHidden)
        #expect(header.volumeValueLabel.isHidden)
        #expect(header.volumeUpButton.isHidden)
        #expect(header.volumeDownButton.isHidden)
        #expect(header.actionButtons.count == 5)
        for button in header.actionButtons + [header.maximizeButton] {
            #expect(!button.isHidden)
            #expect(button.frame.minX >= 0)
            #expect(button.frame.maxX <= header.bounds.width)
        }
        let frames = (header.actionButtons + [header.maximizeButton]).map(\.frame).sorted { $0.minX < $1.minX }
        for (left, right) in zip(frames, frames.dropFirst()) {
            #expect(left.maxX <= right.minX)
        }

        header.frame = NSRect(x: 0, y: 0, width: 960, height: MirrorHeaderView.preferredHeight)
        header.layoutSubtreeIfNeeded()
        #expect(!header.volumeSlider.isHidden)
        #expect(!header.volumeValueLabel.isHidden)
        #expect(!header.volumeUpButton.isHidden)
        #expect(!header.volumeDownButton.isHidden)
    }
}
