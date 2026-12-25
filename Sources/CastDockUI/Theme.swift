import AppKit
import SwiftUI

/// Shared visual language for CastDock's windows and sheets: a deep
/// blue-green console surface, soft mint signal accent and warm amber status.
enum CastDockPalette {
    static let backgroundTop = Color(red: 0.040, green: 0.066, blue: 0.078)
    static let backgroundBottom = Color(red: 0.052, green: 0.090, blue: 0.102)
    static let surface = Color(red: 0.070, green: 0.108, blue: 0.122)
    static let surfaceRaised = Color(red: 0.094, green: 0.140, blue: 0.155)
    static let hairline = Color.white.opacity(0.075)
    static let hairlineStrong = Color.white.opacity(0.13)
    static let textPrimary = Color(red: 0.905, green: 0.945, blue: 0.935)
    static let textSecondary = Color(red: 0.575, green: 0.675, blue: 0.685)
    static let textMuted = Color(red: 0.405, green: 0.495, blue: 0.505)
    static let accent = Color(red: 0.325, green: 0.885, blue: 0.725)
    static let info = Color(red: 0.430, green: 0.680, blue: 0.980)
    static let warning = Color(red: 0.965, green: 0.705, blue: 0.365)
    static let danger = Color(red: 0.945, green: 0.455, blue: 0.405)
}

struct CastDockCardBackground: View {
    var radius: CGFloat = 16
    var emphasized = false

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(emphasized ? 0.075 : 0.052),
                        Color.white.opacity(emphasized ? 0.040 : 0.026),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(emphasized ? 0.12 : 0.07), lineWidth: 0.75)
            )
    }
}

/// Small square icon button used in headers and rows.
struct CastDockIconButton: View {
    let systemName: String
    let help: String
    var tint: Color = CastDockPalette.textSecondary
    var isEnabled = true
    var size: CGFloat = 28
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(hovering && isEnabled ? 0.10 : 0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.white.opacity(0.07), lineWidth: 0.6)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }

    private var iconColor: Color {
        guard isEnabled else { return CastDockPalette.textMuted.opacity(0.45) }
        return hovering ? CastDockPalette.textPrimary : tint
    }
}

/// Small capsule used for counts, statuses and metadata.
struct CastDockPill: View {
    let text: String
    var icon: String?
    var tint: Color = CastDockPalette.textSecondary
    var filled = true

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 8.5, weight: .bold))
            }
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(tint.opacity(filled ? 0.13 : 0.0))
        )
        .overlay(
            Capsule().stroke(tint.opacity(filled ? 0.22 : 0.16), lineWidth: 0.6)
        )
    }
}

/// Shared button treatment: mint primary, quiet glass secondary, coral danger.
struct CastDockButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case danger
        case ghost
    }

    var kind: Kind = .secondary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .ghost ? 8 : 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(background.opacity(configuration.isPressed ? 0.82 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(border, lineWidth: 0.65)
            )
            .opacity(configuration.isPressed ? 0.86 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var foreground: Color {
        switch kind {
        case .primary: Color.black.opacity(0.82)
        case .secondary: CastDockPalette.textPrimary
        case .danger: CastDockPalette.danger
        case .ghost: CastDockPalette.textSecondary
        }
    }

    private var background: Color {
        switch kind {
        case .primary: CastDockPalette.accent
        case .secondary: Color.white.opacity(0.06)
        case .danger: CastDockPalette.danger.opacity(0.12)
        case .ghost: Color.clear
        }
    }

    private var border: Color {
        switch kind {
        case .primary: Color.white.opacity(0.14)
        case .secondary: Color.white.opacity(0.09)
        case .danger: CastDockPalette.danger.opacity(0.28)
        case .ghost: Color.clear
        }
    }
}

/// The CastDock brand tile used in the sidebar and settings page.
struct BrandMark: View {
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [CastDockPalette.accent, CastDockPalette.info],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                        .stroke(Color.white.opacity(0.25), lineWidth: 0.7)
                )
                .shadow(color: CastDockPalette.accent.opacity(0.28), radius: size * 0.28, x: 0, y: size * 0.12)
            Image(systemName: "airplayvideo")
                .font(.system(size: size * 0.45, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.78))
        }
    }
}

/// Filled circular play/stop control for a receiver row.
struct CastDockSlotButton: View {
    let isStop: Bool
    let isEnabled: Bool
    let help: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isStop ? "stop.fill" : "play.fill")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(isEnabled ? (hovering ? Color.black.opacity(0.85) : Color.black.opacity(0.72)) : CastDockPalette.textMuted)
                .frame(width: 30, height: 30)
                .background(
                    Circle().fill(
                        isEnabled
                            ? (isStop ? CastDockPalette.textPrimary.opacity(hovering ? 1.0 : 0.88) : CastDockPalette.accent.opacity(hovering ? 1.0 : 0.88))
                            : Color.white.opacity(0.06)
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Invisible title region: single-click drags the window, double-click toggles
/// between maximized and restored size. Used over custom title areas while the
/// system title bar is hidden.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView {
        DragView()
    }

    func updateNSView(_ nsView: DragView, context: Context) {}

    final class DragView: NSView {
        override var acceptsFirstResponder: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                WindowZoomController.toggleZoom(for: window)
            } else {
                window.performDrag(with: event)
            }
        }
    }
}

/// Stateful maximize / restore calculation for the custom title area: the
/// first double-click fills the current screen's visible frame, the next one
/// restores the saved pre-maximize window frame.
final class WindowZoomState {
    private(set) var isMaximized = false
    private(set) var restoreFrame: NSRect?

    func toggledFrame(currentFrame: NSRect, visibleFrame: NSRect) -> NSRect {
        let filling = Self.isFillingScreen(currentFrame, visibleFrame: visibleFrame)
        let savedFrame = restoreFrame.flatMap {
            Self.isFillingScreen($0, visibleFrame: visibleFrame) ? nil : $0
        }

        if isMaximized {
            if filling {
                isMaximized = false
                restoreFrame = nil
                return savedFrame ?? Self.defaultSmallFrame(visibleFrame: visibleFrame)
            }
            // User resized the window while maximized: use the new size as the
            // frame to restore next time, and maximize again from it.
            restoreFrame = currentFrame
            return visibleFrame
        }

        if filling {
            // Already screen-sized without a saved small frame: shrink first.
            restoreFrame = nil
            return Self.defaultSmallFrame(visibleFrame: visibleFrame)
        }

        restoreFrame = currentFrame
        isMaximized = true
        return visibleFrame
    }

    /// Default compact window frame used when the pre-maximize frame was itself
    /// screen-sized (for example a restored maximized state).
    static func defaultSmallFrame(visibleFrame: NSRect) -> NSRect {
        let width = min(1040, max(900, visibleFrame.width - 40))
        let height = min(680, max(580, visibleFrame.height - 80))
        return NSRect(
            x: (visibleFrame.midX - width / 2).rounded(),
            y: (visibleFrame.midY - height / 2).rounded(),
            width: width,
            height: height
        )
    }

    static func isFillingScreen(_ frame: NSRect, visibleFrame: NSRect) -> Bool {
        abs(frame.width - visibleFrame.width) < 4
            && abs(frame.height - visibleFrame.height) < 4
            && abs(frame.midX - visibleFrame.midX) < 4
            && abs(frame.midY - visibleFrame.midY) < 4
    }
}

@MainActor
enum WindowZoomController {
    private static var states: [ObjectIdentifier: WindowZoomState] = [:]

    static func toggleZoom(for window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let key = ObjectIdentifier(window)
        let state = states[key] ?? WindowZoomState()
        states[key] = state
        let target = state.toggledFrame(currentFrame: window.frame, visibleFrame: screen.visibleFrame)
        window.setFrame(target, display: true)
    }
}

/// Configures the hosting NSWindow for the borderless custom header: hidden
/// title text, transparent titlebar, full-size content and background drag.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ConfiguratorView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ConfiguratorView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = true
            window.backgroundColor = NSColor(
                calibratedRed: 0.040,
                green: 0.066,
                blue: 0.078,
                alpha: 1
            )
        }
    }
}

struct CastDockSheetBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [CastDockPalette.backgroundTop, CastDockPalette.backgroundBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [CastDockPalette.accent.opacity(0.09), .clear],
                center: .topLeading,
                startRadius: 8,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }
}
