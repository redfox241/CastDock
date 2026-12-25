import AppKit
import QuartzCore

/// Connection source of one mirror window. Drives the bottom-left source badge
/// and the waiting overlay copy shown until the first video frame arrives.
public enum MirrorConnectionKind: Equatable, Sendable {
    case airPlay(serviceName: String)
    case usb(deviceName: String)

    public var badgeText: String {
        switch self {
        case .airPlay: "AIRPLAY MIRROR"
        case .usb: "USB CAPTURE"
        }
    }

    public var badgeSymbol: String {
        switch self {
        case .airPlay: "airplayvideo"
        case .usb: "cable.connector"
        }
    }

    public var waitingTitle: String {
        switch self {
        case let .airPlay(serviceName):
            let trimmed = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "正在等待 iPhone 画面…" : "正在等待 \(trimmed) 投屏…"
        case let .usb(deviceName):
            let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "正在等待 iPhone 画面…" : "正在等待 \(trimmed) 画面…"
        }
    }

    public var waitingHint: String {
        switch self {
        case let .airPlay(serviceName):
            let trimmed = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = trimmed.isEmpty ? "CastDock" : trimmed
            return "在 iPhone 控制中心打开“屏幕镜像”，选择“\(target)”"
        case .usb:
            return "解锁 iPhone，并在“要信任此电脑吗？”中点按“信任”"
        }
    }
}

/// Bottom-left source badge (`AIRPLAY MIRROR` / `USB CAPTURE`), styled as a
/// small dark glass capsule with a monospaced technical label.
@MainActor
final class MirrorSourceBadgeView: NSView {
    private let iconView = NSImageView()
    private let textLabel = NSTextField(labelWithString: "")
    private(set) var text = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        layer?.borderWidth = 0.5

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = NSColor.white.withAlphaComponent(0.72)
        iconView.frame = .zero
        textLabel.lineBreakMode = .byClipping
        textLabel.usesSingleLineMode = true
        textLabel.maximumNumberOfLines = 1
        textLabel.cell?.wraps = false
        textLabel.cell?.isScrollable = false
        textLabel.frame = .zero
        addSubview(iconView)
        addSubview(textLabel)
    }

    private var labelSize: NSSize {
        let size = textLabel.attributedStringValue.size()
        return NSSize(width: ceil(size.width) + 6, height: ceil(size.height))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(symbol: String, text: String) {
        self.text = text
        let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)?
            .withSymbolConfiguration(configuration)
        textLabel.attributedStringValue = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .semibold),
                .kern: 0.6,
                .foregroundColor: NSColor.white.withAlphaComponent(0.72),
            ]
        )
        setAccessibilityLabel(text)
        needsLayout = true
        superview?.needsLayout = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: labelSize.width + 11 + 5 + 16, height: 22)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let iconSize: CGFloat = 11
        let size = labelSize
        iconView.frame = NSRect(
            x: 8,
            y: ((bounds.height - iconSize) / 2).rounded(),
            width: iconSize,
            height: iconSize
        )
        textLabel.frame = NSRect(
            x: 8 + iconSize + 5,
            y: ((bounds.height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }
}

/// Centered waiting state shown before the first frame of a session:
/// spinner + "Waiting for …" title + a platform-specific hint.
@MainActor
final class MirrorWaitingView: NSView {
    private let spinner = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.84).cgColor

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.appearance = NSAppearance(named: .darkAqua)
        addSubview(spinner)

        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = NSColor.white.withAlphaComponent(0.90)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.frame = .zero
        addSubview(titleLabel)

        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = NSColor.white.withAlphaComponent(0.55)
        hintLabel.alignment = .center
        hintLabel.maximumNumberOfLines = 0
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.cell?.wraps = true
        hintLabel.cell?.isScrollable = false
        hintLabel.frame = .zero
        addSubview(hintLabel)

        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(title: String, hint: String) {
        titleLabel.stringValue = title
        hintLabel.stringValue = hint
        needsLayout = true
        superview?.needsLayout = true
    }

    var titleText: String { titleLabel.stringValue }
    var hintText: String { hintLabel.stringValue }

    func startSpinner() {
        spinner.startAnimation(nil)
    }

    func stopSpinner() {
        spinner.stopAnimation(nil)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        let spinnerSize: CGFloat = 18
        let titleHeight: CGFloat = 18
        let hintWidth = max(80, min(360, width - 56))
        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: hintLabel.font ?? NSFont.systemFont(ofSize: 11),
        ]
        let hintBounds = (hintLabel.stringValue as NSString).boundingRect(
            with: CGSize(width: hintWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: hintAttributes
        )
        let hintHeight = max(14, ceil(hintBounds.height))
        let spinnerGap: CGFloat = 12
        let textGap: CGFloat = 8
        let totalHeight = spinnerSize + spinnerGap + titleHeight + textGap + hintHeight
        let top = max(0, ((height - totalHeight) / 2).rounded(.down))

        spinner.frame = NSRect(
            x: ((width - spinnerSize) / 2).rounded(),
            y: height - top - spinnerSize,
            width: spinnerSize,
            height: spinnerSize
        )
        titleLabel.frame = NSRect(
            x: 16,
            y: height - top - spinnerSize - spinnerGap - titleHeight,
            width: max(0, width - 32),
            height: titleHeight
        )
        hintLabel.frame = NSRect(
            x: ((width - hintWidth) / 2).rounded(),
            y: height - top - spinnerSize - spinnerGap - titleHeight - textGap - hintHeight,
            width: hintWidth,
            height: hintHeight
        )
    }
}

/// Transparent input/feedback overlay covering the video viewport: waiting
/// overlay, expanding touch ripples and the bottom-left source badge. It never
/// intercepts mouse events so clicks fall through to `MirrorVideoView`.
@MainActor
final class MirrorOverlayView: NSView {
    let waitingView = MirrorWaitingView(frame: .zero)
    let badgeView = MirrorSourceBadgeView(frame: .zero)
    private(set) var isWaiting = true
    private var defaultWaitingTitle = ""
    private var defaultWaitingHint = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        // Transparent feedback layer: it sits above the Metal video view, so
        // it must never paint an opaque background of its own.
        layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(waitingView)
        addSubview(badgeView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var badgeText: String { badgeView.text }

    var activeRippleCount: Int {
        (layer?.sublayers ?? []).filter { $0.name == "ripple" }.count
    }

    func configure(connection: MirrorConnectionKind) {
        defaultWaitingTitle = connection.waitingTitle
        defaultWaitingHint = connection.waitingHint
        waitingView.configure(title: connection.waitingTitle, hint: connection.waitingHint)
        badgeView.configure(symbol: connection.badgeSymbol, text: connection.badgeText)
        needsLayout = true
    }

    /// Replaces the waiting hint (for example with a USB capture failure
    /// message); passing nil restores the connection's default hint.
    func setWaitingHint(_ hint: String?) {
        waitingView.configure(
            title: defaultWaitingTitle,
            hint: hint?.isEmpty == false ? hint! : defaultWaitingHint
        )
        needsLayout = true
    }

    func setWaiting(_ waiting: Bool) {
        isWaiting = waiting
        waitingView.isHidden = !waiting
        if waiting {
            waitingView.startSpinner()
        } else {
            waitingView.stopSpinner()
        }
    }

    override func layout() {
        super.layout()
        waitingView.frame = bounds
        let badgeSize = badgeView.intrinsicContentSize
        badgeView.frame = NSRect(x: 14, y: 14, width: badgeSize.width, height: badgeSize.height)
        badgeView.needsLayout = true
        badgeView.layoutSubtreeIfNeeded()
    }

    /// Expanding white ring feedback at the accepted pointer-down location.
    func addRipple(at point: CGPoint) {
        guard point.x.isFinite, point.y.isFinite, bounds.width > 0, bounds.height > 0 else { return }
        let finalRadius: CGFloat = 38
        let startRadius: CGFloat = 8
        let startScale = startRadius / finalRadius

        let shape = CAShapeLayer()
        shape.name = "ripple"
        shape.bounds = CGRect(x: 0, y: 0, width: finalRadius * 2, height: finalRadius * 2)
        shape.position = point
        shape.path = CGPath(
            ellipseIn: shape.bounds.insetBy(dx: 1, dy: 1),
            transform: nil
        )
        shape.fillColor = NSColor.clear.cgColor
        shape.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
        shape.lineWidth = 2
        shape.opacity = 0.85
        shape.setAffineTransform(CGAffineTransform(scaleX: startScale, y: startScale))

        if let badgeLayer = badgeView.layer {
            layer?.insertSublayer(shape, below: badgeLayer)
        } else {
            layer?.addSublayer(shape)
        }

        let scaleAnimation = CABasicAnimation(keyPath: "transform.scale")
        scaleAnimation.fromValue = startScale
        scaleAnimation.toValue = 1.0

        let fadeAnimation = CABasicAnimation(keyPath: "opacity")
        fadeAnimation.fromValue = 0.85
        fadeAnimation.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scaleAnimation, fadeAnimation]
        group.duration = 0.45
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak shape] in
            shape?.removeFromSuperlayer()
        }
        shape.add(group, forKey: "ripple")
        CATransaction.commit()
    }
}
