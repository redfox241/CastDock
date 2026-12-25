import CoreGraphics
import Foundation

public enum VideoDisplayOrientation: Equatable, Sendable {
    case portrait
    case landscape
}

/// Sizing helpers for adapting a mirror window to the decoded video's
/// orientation while keeping the window on screen. The window's content area
/// is `video height + header height`; the video view fills the remaining area
/// and aspect-fits the picture inside it.
public enum VideoWindowLayout {
    /// Orientation of the decoded video: taller than wide is portrait,
    /// otherwise landscape (square video is treated as landscape).
    public static func orientation(of videoSize: CGSize) -> VideoDisplayOrientation? {
        guard videoSize.width.isFinite, videoSize.height.isFinite,
              videoSize.width > 0, videoSize.height > 0
        else { return nil }
        return videoSize.height > videoSize.width ? .portrait : .landscape
    }

    /// Target window content size for a video of `videoSize`.
    ///
    /// Landscape videos prefer a 960 pt wide video area; portrait videos
    /// prefer a 720 pt tall video area. Both are scaled down when the
    /// available screen area (minus `margin` and the header) is smaller.
    public static func fittedContentSize(
        videoSize: CGSize,
        headerHeight: CGFloat,
        visibleFrameSize: CGSize,
        margin: CGFloat = 40,
        maximumLandscapeWidth: CGFloat = 960,
        maximumPortraitHeight: CGFloat = 720,
        minimumVideoWidth: CGFloat = 220
    ) -> CGSize? {
        guard let orientation = orientation(of: videoSize),
              headerHeight >= 0,
              visibleFrameSize.width > 0, visibleFrameSize.height > 0
        else { return nil }

        let maxVideoWidth = max(minimumVideoWidth, visibleFrameSize.width - margin * 2)
        let maxVideoHeight = max(120, visibleFrameSize.height - margin * 2 - headerHeight)
        let aspect = videoSize.width / videoSize.height

        var videoWidth: CGFloat
        var videoHeight: CGFloat
        switch orientation {
        case .landscape:
            videoWidth = min(maximumLandscapeWidth, maxVideoWidth)
            videoHeight = videoWidth / aspect
            if videoHeight > maxVideoHeight {
                videoHeight = maxVideoHeight
                videoWidth = videoHeight * aspect
            }
        case .portrait:
            videoHeight = min(maximumPortraitHeight, maxVideoHeight)
            videoWidth = videoHeight * aspect
            if videoWidth > maxVideoWidth {
                videoWidth = maxVideoWidth
                videoHeight = videoWidth / aspect
            }
        }
        return CGSize(width: videoWidth.rounded(), height: (videoHeight + headerHeight).rounded())
    }

    /// Largest window content size (`headerHeight + video`) fitting inside
    /// `availableSize` while preserving `aspectRatio` for the video area. Used
    /// by double-click / maximize-button zoom so the picture fills the screen
    /// at its natural aspect ratio instead of gaining letterbox bars.
    public static func aspectFitContentSize(
        aspectRatio: CGFloat,
        headerHeight: CGFloat,
        availableSize: CGSize
    ) -> CGSize? {
        guard aspectRatio.isFinite, aspectRatio > 0,
              headerHeight >= 0,
              availableSize.width > 0, availableSize.height > headerHeight + 1
        else { return nil }
        let maxVideoHeight = availableSize.height - headerHeight
        let videoWidth = min(availableSize.width, maxVideoHeight * aspectRatio)
        let videoHeight = videoWidth / aspectRatio
        return CGSize(width: videoWidth.rounded(), height: (videoHeight + headerHeight).rounded())
    }

    /// Keeps a resized window inside the visible screen area while preserving
    /// its proposed position as much as possible.
    public static func constrainedOrigin(
        proposedOrigin: CGPoint,
        frameSize: CGSize,
        within visibleFrame: CGRect,
        margin: CGFloat = 12
    ) -> CGPoint {
        let usable = visibleFrame.insetBy(dx: margin, dy: margin)
        let x: CGFloat
        if usable.width <= frameSize.width {
            x = usable.midX - frameSize.width / 2
        } else {
            x = min(max(proposedOrigin.x, usable.minX), usable.maxX - frameSize.width)
        }
        let y: CGFloat
        if usable.height <= frameSize.height {
            y = usable.midY - frameSize.height / 2
        } else {
            y = min(max(proposedOrigin.y, usable.minY), usable.maxY - frameSize.height)
        }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }
}
