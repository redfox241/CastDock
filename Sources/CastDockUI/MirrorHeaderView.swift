import AppKit
import CastDockCore

/// Label that lets header drag/double-click events fall through to its parent.
private final class PassthroughTextField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Container that never receives mouse events, so clicks hit the header
/// behind it and start a window drag / double-click zoom.
private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Fixed 40pt header toolbar of a mirror window, laid out like a compact
/// status/navigation strip:
///
///     [traffic lights] [● title capsule]  …  [audio capsule] [5 remote] [zoom]
///
/// Clicking/double-clicking anywhere that is not a control drags the window or
/// toggles aspect-preserving maximize. Below 560pt the audio capsule hides so
/// the title and all remote-control buttons stay reachable.
@MainActor
public final class MirrorHeaderView: NSView {
    public static let preferredHeight: CGFloat = 40
    /// Below this width the volume capsule is hidden (portrait windows).
    public static let compactWidthThreshold: CGFloat = 560

    public let titleLabel: NSTextField = PassthroughTextField(labelWithString: "")
    public let subtitleLabel: NSTextField = PassthroughTextField(labelWithString: "")
    public let volumeSlider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    public let volumeValueLabel: NSTextField = PassthroughTextField(labelWithString: "50%")

    public private(set) var actionButtons: [NSButton] = []
    public let volumeDownButton = NSButton()
    public let volumeUpButton = NSButton()
    public let muteButton = NSButton()
    public let maximizeButton = NSButton()

    public var onVolumeChanged: ((Float) -> Void)?
    public var onRemoteAction: ((RemoteControlAction) -> Void)?
    public var onToggleMaximize: (() -> Void)?

    private let hairline = NSView()
    private let titleCapsule = PassthroughView()
    private let statusDot = NSView()
    private let audioPill = NSView()
    private let subtitlePill = PassthroughView()

    private var warningText: String?
    private var transientStatus: String?
    private var transientResetWorkItem: DispatchWorkItem?
    private var isActive = false
    private var lastNonZeroVolume: Float = 0.5

    private enum Palette {
        static let bar = NSColor(calibratedRed: 0.058, green: 0.088, blue: 0.100, alpha: 1)
        static let controlFill = NSColor.white.withAlphaComponent(0.06)
        static let controlStroke = NSColor.white.withAlphaComponent(0.12)
        static let capsuleFill = NSColor.white.withAlphaComponent(0.07)
        static let capsuleStroke = NSColor.white.withAlphaComponent(0.12)
        static let hairline = NSColor.white.withAlphaComponent(0.10)
        static let title = NSColor(calibratedRed: 0.905, green: 0.945, blue: 0.935, alpha: 1)
        static let secondary = NSColor(calibratedRed: 0.60, green: 0.70, blue: 0.71, alpha: 1)
        static let accent = NSColor(calibratedRed: 0.325, green: 0.885, blue: 0.725, alpha: 1)
        static let warning = NSColor(calibratedRed: 0.965, green: 0.705, blue: 0.365, alpha: 1)
        static let danger = NSColor(calibratedRed: 0.945, green: 0.455, blue: 0.405, alpha: 1)
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = Palette.bar.cgColor

        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = Palette.hairline.cgColor
        addSubview(hairline)

        configureTitleCapsule()
        configureAudioPill()
        configureVolumeControls()
        configureActionButtons()
        configureSubtitlePill()
        layoutSubviewsManually()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        if let mirrorWindow = window as? MirrorWindow {
            mirrorWindow.handleHeaderMouseDown(event)
        } else {
            super.mouseDown(with: event)
        }
    }

    public override func layout() {
        super.layout()
        layoutSubviewsManually()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutSubviewsManually()
    }

    // MARK: - Public API

    public func setTitle(_ title: String) {
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        layoutSubviewsManually()
    }

    /// Accent status dot when a live frame is streaming; dim otherwise.
    public func setActive(_ active: Bool) {
        isActive = active
        refreshStatusDot()
    }

    public func setVolume(_ value: Float) {
        let clamped = min(1, max(0, value))
        volumeSlider.doubleValue = Double(clamped)
        let percent = Int((clamped * 100).rounded())
        volumeValueLabel.stringValue = "\(percent)%"
        volumeSlider.toolTip = "音量 \(percent)%"
        if clamped > 0.001 {
            lastNonZeroVolume = clamped
        }
        updateMuteButton()
    }

    public func setMaximized(_ maximized: Bool) {
        let symbol = maximized
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right"
        let fallback = maximized
            ? "arrow.down.right.and.arrow.up.left"
            : "arrow.up.left.and.arrow.down.right.square"
        let description = maximized ? "还原" : "最大化"
        maximizeButton.image = Self.symbolImage(symbol, fallback: fallback, description: description)
        maximizeButton.contentTintColor = maximized ? Palette.accent : Palette.title
        maximizeButton.toolTip = description
        maximizeButton.setAccessibilityLabel(description)
    }

    public func setWarning(_ text: String?) {
        warningText = text
        refreshSubtitle()
    }

    public func showTransientStatus(_ text: String, duration: TimeInterval = 2.5) {
        transientResetWorkItem?.cancel()
        transientStatus = text
        refreshSubtitle()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.transientStatus = nil
            self.transientResetWorkItem = nil
            self.refreshSubtitle()
        }
        transientResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    // MARK: - Construction

    private func configureTitleCapsule() {
        titleCapsule.wantsLayer = true
        titleCapsule.layer?.backgroundColor = Palette.capsuleFill.cgColor
        titleCapsule.layer?.borderColor = Palette.capsuleStroke.cgColor
        titleCapsule.layer?.borderWidth = 0.5

        statusDot.wantsLayer = true
        statusDot.frame = .zero
        titleCapsule.addSubview(statusDot)

        titleLabel.font = Self.roundedFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = Palette.title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.frame = .zero
        titleCapsule.addSubview(titleLabel)

        addSubview(titleCapsule)
        refreshStatusDot()
    }

    private func configureAudioPill() {
        audioPill.wantsLayer = true
        audioPill.layer?.backgroundColor = Palette.controlFill.cgColor
        audioPill.layer?.borderColor = Palette.controlStroke.cgColor
        audioPill.layer?.borderWidth = 0.5
        addSubview(audioPill)
    }

    private func configureVolumeControls() {
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeSliderChanged(_:))
        volumeSlider.isContinuous = true
        volumeSlider.controlSize = .mini
        volumeSlider.toolTip = "音量"
        volumeSlider.translatesAutoresizingMaskIntoConstraints = true
        addSubview(volumeSlider)

        volumeValueLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
        volumeValueLabel.textColor = Palette.secondary
        volumeValueLabel.alignment = .right
        volumeValueLabel.frame = .zero
        addSubview(volumeValueLabel)

        configureIconButton(muteButton, symbol: "speaker.wave.2.fill", fallback: "speaker.2.fill", description: "静音", background: false, size: 20)
        muteButton.target = self
        muteButton.action = #selector(mutePressed(_:))
        addSubview(muteButton)

        configureIconButton(volumeDownButton, symbol: "minus", fallback: "minus.circle", description: "音量减", background: false, size: 20)
        volumeDownButton.target = self
        volumeDownButton.action = #selector(volumeDownPressed(_:))
        addSubview(volumeDownButton)

        configureIconButton(volumeUpButton, symbol: "plus", fallback: "plus.circle", description: "音量加", background: false, size: 20)
        volumeUpButton.target = self
        volumeUpButton.action = #selector(volumeUpPressed(_:))
        addSubview(volumeUpButton)
    }

    private func configureActionButtons() {
        let symbols: [(RemoteControlAction, String, String)] = [
            (.home, "house.fill", "house"),
            (.appSwitcher, "rectangle.stack.fill", "square.stack.3d.up"),
            (.lock, "lock.fill", "lock"),
            (.controlCenter, "switch.2", "slider.horizontal.3"),
            (.notificationCenter, "bell.fill", "bell"),
        ]
        for (index, item) in symbols.enumerated() {
            let button = NSButton()
            configureIconButton(button, symbol: item.1, fallback: item.2, description: item.0.displayName, background: true, size: 24)
            button.tag = index
            button.target = self
            button.action = #selector(actionButtonPressed(_:))
            actionButtons.append(button)
            addSubview(button)
        }

        configureIconButton(
            maximizeButton,
            symbol: "arrow.up.left.and.arrow.down.right",
            fallback: "arrow.up.left.and.arrow.down.right.square",
            description: "最大化",
            background: true,
            size: 24
        )
        maximizeButton.target = self
        maximizeButton.action = #selector(maximizePressed(_:))
        addSubview(maximizeButton)
    }

    private func configureSubtitlePill() {
        subtitlePill.wantsLayer = true
        subtitlePill.layer?.cornerRadius = 11
        subtitlePill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        subtitlePill.layer?.borderWidth = 0.5
        subtitlePill.layer?.borderColor = NSColor.clear.cgColor

        subtitleLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.frame = .zero
        subtitlePill.addSubview(subtitleLabel)

        addSubview(subtitlePill)
        subtitlePill.isHidden = true
        subtitleLabel.isHidden = true
    }

    private func configureIconButton(
        _ button: NSButton,
        symbol: String,
        fallback: String,
        description: String,
        background: Bool,
        size: CGFloat
    ) {
        button.translatesAutoresizingMaskIntoConstraints = true
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.image = Self.symbolImage(symbol, fallback: fallback, description: description, pointSize: size <= 20 ? 9 : 10)
        button.toolTip = description
        button.setAccessibilityLabel(description)
        button.contentTintColor = background ? Palette.title : Palette.secondary
        if background {
            button.wantsLayer = true
            button.layer?.cornerRadius = size / 2
            button.layer?.masksToBounds = true
            button.layer?.backgroundColor = Palette.controlFill.cgColor
            button.layer?.borderWidth = 0.5
            button.layer?.borderColor = Palette.controlStroke.cgColor
        }
    }

    private static func roundedFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded),
              let font = NSFont(descriptor: descriptor, size: size)
        else { return base }
        return font
    }

    private static func symbolImage(
        _ name: String,
        fallback: String? = nil,
        description: String,
        pointSize: CGFloat = 10
    ) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
        {
            return image
        }
        guard let fallback else { return nil }
        return NSImage(systemSymbolName: fallback, accessibilityDescription: description)?
            .withSymbolConfiguration(configuration)
    }

    // MARK: - Layout

    private func layoutSubviewsManually() {
        let height = bounds.height > 0 ? bounds.height : Self.preferredHeight
        let width = bounds.width
        guard width > 0 else { return }
        let compact = width < Self.compactWidthThreshold
        let buttonSize: CGFloat = 24
        let buttonSpacing: CGFloat = 4
        let buttonY = ((height - buttonSize) / 2).rounded()
        var right = width - 8

        hairline.frame = NSRect(x: 0, y: 0, width: width, height: 0.75)

        maximizeButton.frame = NSRect(x: right - buttonSize, y: buttonY, width: buttonSize, height: buttonSize)
        right = maximizeButton.frame.minX - 6

        for button in actionButtons.reversed() {
            button.frame = NSRect(x: right - buttonSize, y: buttonY, width: buttonSize, height: buttonSize)
            right = button.frame.minX - buttonSpacing
        }

        let volumeViews: [NSView] = [volumeSlider, volumeValueLabel, volumeUpButton, volumeDownButton, muteButton]
        if compact {
            // Portrait windows are narrower than the full toolbar; hide the
            // audio capsule so the remote buttons and title stay reachable.
            audioPill.isHidden = true
            audioPill.frame = .zero
            for view in volumeViews {
                view.isHidden = true
                view.frame = .zero
            }
        } else {
            audioPill.isHidden = false
            for view in volumeViews {
                view.isHidden = false
            }
            let pillHeight: CGFloat = 28
            let pillY = ((height - pillHeight) / 2).rounded()
            let small: CGFloat = 20
            let valueWidth: CGFloat = 30
            let sliderWidth: CGFloat = width >= 900 ? 56 : 44
            let padding: CGFloat = 5
            let gap: CGFloat = 1
            let pillWidth = padding + small + gap + small + gap + sliderWidth + gap + small + gap + valueWidth + padding
            let pillX = right - 8 - pillWidth
            audioPill.frame = NSRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)
            audioPill.layer?.cornerRadius = pillHeight / 2

            var x = pillX + padding
            let smallY = pillY + ((pillHeight - small) / 2).rounded()
            muteButton.frame = NSRect(x: x, y: smallY, width: small, height: small)
            x += small + gap
            volumeDownButton.frame = NSRect(x: x, y: smallY, width: small, height: small)
            x += small + gap
            volumeSlider.frame = NSRect(
                x: x,
                y: pillY + ((pillHeight - 16) / 2).rounded(),
                width: sliderWidth,
                height: 16
            )
            x += sliderWidth + gap
            volumeUpButton.frame = NSRect(x: x, y: smallY, width: small, height: small)
            x += small + gap
            volumeValueLabel.frame = NSRect(
                x: x,
                y: pillY + ((pillHeight - 12) / 2).rounded(),
                width: valueWidth,
                height: 12
            )
            right = pillX - 8
        }

        // Title capsule starts after the traffic-light zone.
        let left: CGFloat = 58
        let availableTitleWidth = max(24, right - left)
        let capsuleHeight: CGFloat = 24
        let capsuleY = ((height - capsuleHeight) / 2).rounded()
        let font = titleLabel.font ?? NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let textWidth = ceil((titleLabel.stringValue as NSString).size(withAttributes: [.font: font]).width)
        let desiredWidth = 7 + 6 + 5 + textWidth + 14
        let capsuleWidth = min(availableTitleWidth, max(44, desiredWidth))
        titleCapsule.frame = NSRect(x: left, y: capsuleY, width: capsuleWidth, height: capsuleHeight)
        titleCapsule.layer?.cornerRadius = capsuleHeight / 2
        statusDot.frame = NSRect(x: 7, y: ((capsuleHeight - 6) / 2).rounded(), width: 6, height: 6)
        statusDot.layer?.cornerRadius = 3
        titleLabel.frame = NSRect(
            x: 18,
            y: ((capsuleHeight - 16) / 2).rounded(),
            width: max(0, capsuleWidth - 18 - 6),
            height: 16
        )

        layoutSubtitlePill(width: width)
    }

    /// Floating toast below the header bar (over the top of the video). The
    /// header does not clip subviews, so the pill stays visible outside its
    /// bounds without altering the video viewport height.
    private func layoutSubtitlePill(width: CGFloat) {
        let hasText = !subtitleLabel.stringValue.isEmpty
        guard hasText else {
            subtitlePill.isHidden = true
            subtitleLabel.isHidden = true
            subtitlePill.frame = .zero
            subtitleLabel.frame = .zero
            return
        }
        subtitlePill.isHidden = false
        subtitleLabel.isHidden = false
        let font = subtitleLabel.font ?? NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let textWidth = ceil((subtitleLabel.stringValue as NSString).size(withAttributes: [.font: font]).width)
        let pillWidth = min(max(60, width - 24), textWidth + 34)
        let pillHeight: CGFloat = 22
        let pillX = ((width - pillWidth) / 2).rounded()
        let pillY = -pillHeight - 6
        subtitlePill.frame = NSRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)
        subtitleLabel.frame = NSRect(
            x: 11,
            y: ((pillHeight - 14) / 2).rounded(),
            width: max(0, pillWidth - 22),
            height: 14
        )
    }

    // MARK: - State refresh

    private func refreshSubtitle() {
        let text: String?
        let color: NSColor
        let border: NSColor
        if let warningText, !warningText.isEmpty {
            text = "⚠︎ \(warningText)"
            color = Palette.warning
            border = Palette.warning.withAlphaComponent(0.30)
        } else if let transientStatus {
            text = transientStatus
            color = Palette.title
            border = NSColor.white.withAlphaComponent(0.12)
        } else {
            text = nil
            color = Palette.secondary
            border = .clear
        }
        if let text {
            subtitleLabel.stringValue = text
            subtitleLabel.textColor = color
            subtitlePill.layer?.borderColor = border.cgColor
        } else {
            subtitleLabel.stringValue = ""
            subtitlePill.layer?.borderColor = NSColor.clear.cgColor
        }
        refreshStatusDot()
        layoutSubviewsManually()
    }

    private func refreshStatusDot() {
        let color: NSColor
        if let warningText, !warningText.isEmpty {
            color = Palette.warning
        } else if isActive {
            color = Palette.accent
        } else {
            color = Palette.secondary.withAlphaComponent(0.38)
        }
        statusDot.layer?.backgroundColor = color.cgColor
    }

    private func updateMuteButton() {
        let muted = volumeSlider.doubleValue <= 0.001
        let symbol = muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        let fallback = muted ? "speaker.slash" : "speaker.2.fill"
        let description = muted ? "取消静音" : "静音"
        muteButton.image = Self.symbolImage(symbol, fallback: fallback, description: description, pointSize: 9)
        muteButton.toolTip = description
        muteButton.setAccessibilityLabel(description)
    }

    // MARK: - Actions

    @objc private func volumeSliderChanged(_ sender: NSSlider) {
        let value = Float(min(1, max(0, sender.doubleValue)))
        setVolume(value)
        onVolumeChanged?(value)
    }

    @objc private func volumeDownPressed(_ sender: NSButton) {
        adjustVolume(by: -0.05)
    }

    @objc private func volumeUpPressed(_ sender: NSButton) {
        adjustVolume(by: 0.05)
    }

    @objc private func mutePressed(_ sender: NSButton) {
        let current = Float(volumeSlider.doubleValue)
        let target: Float
        if current <= 0.001 {
            target = lastNonZeroVolume > 0.01 ? lastNonZeroVolume : 0.5
        } else {
            lastNonZeroVolume = current
            target = 0
        }
        setVolume(target)
        onVolumeChanged?(target)
    }

    private func adjustVolume(by delta: Float) {
        let value = min(1, max(0, Float(volumeSlider.doubleValue) + delta))
        setVolume(value)
        onVolumeChanged?(value)
    }

    @objc private func actionButtonPressed(_ sender: NSButton) {
        let actions = RemoteControlAction.allCases
        guard sender.tag >= 0, sender.tag < actions.count else { return }
        onRemoteAction?(actions[sender.tag])
    }

    @objc private func maximizePressed(_ sender: NSButton) {
        onToggleMaximize?()
    }
}
