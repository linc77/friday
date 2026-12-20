import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum FridayTheme {
    static var accent: Color {
        if isMidnight { return color(0x3b6fcf) }
        #if os(macOS)
        return Color(nsColor: .labelColor)
        #else
        return Color(uiColor: .label)
        #endif
    }

    static var onAccent: Color {
        if isMidnight { return .white }
        #if os(macOS)
        return Color(nsColor: .textBackgroundColor)
        #else
        return Color(uiColor: .systemBackground)
        #endif
    }
    static let contentWidth: CGFloat = 780
    static let cornerRadius: CGFloat = 20
    static let motionResponse = 0.28
    static let motionDamping = 0.86
    static let motion = Animation.spring(response: motionResponse, dampingFraction: motionDamping)
    static var paneSpacing: CGFloat {
        #if os(macOS)
        windowEdgeInset
        #else
        0
        #endif
    }
    #if os(macOS)
    static let trafficLightSize: CGFloat = 13.2
    static let trafficLightSpacing: CGFloat = 4
    static let trafficLightGroupWidth = 3 * trafficLightSize + 2 * trafficLightSpacing
    static let windowEdgeInset: CGFloat = 14
    static let desktopToolbarHeight: CGFloat = 64
    #endif

    static var canvas: Color {
        if isMidnight { return color(0x1c1e27) }
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(white: 0.11, alpha: 1)
                : NSColor(white: 0.965, alpha: 1)
        })
        #else
        return Color(uiColor: .systemGroupedBackground)
        #endif
    }

    static var surface: Color {
        if isMidnight { return color(0x161820) }
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(white: 0.15, alpha: 1)
                : NSColor.white
        })
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    static var conversationCanvas: Color {
        if isMidnight { return color(0x1c1e27) }
        #if os(iOS)
        return Color(uiColor: .systemBackground)
        #else
        return Color(nsColor: .textBackgroundColor)
        #endif
    }

    static var conversationAssistantBackground: Color {
        if isMidnight { return color(0x252731) }
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(white: 0.15, alpha: 1)
                : NSColor(red: 243.0 / 255.0, green: 243.0 / 255.0, blue: 245.0 / 255.0, alpha: 1)
        })
        #else
        return Color(uiColor: .secondarySystemBackground)
        #endif
    }

    static var conversationUserBackground: Color {
        #if os(macOS)
        Color(red: 53.0 / 255.0, green: 99.0 / 255.0, blue: 244.0 / 255.0)
        #else
        conversationInput
        #endif
    }

    static var conversationUserForeground: Color {
        #if os(macOS)
        .white
        #else
        .primary
        #endif
    }

    static var conversationFont: Font {
        #if os(macOS)
        // Paseo desktop defaults: system sans, 15 px, weight 400.
        .system(size: 15, weight: .regular, design: .default)
        #else
        .body
        #endif
    }

    #if os(macOS)
    static let conversationLineSpacing: CGFloat = 4
    static let conversationParagraphSpacing: CGFloat? = 8
    static let conversationListItemSpacing: CGFloat? = 4
    static let conversationBubbleRadius: CGFloat = 24
    static let conversationUserLineSpacing: CGFloat = 4
    static let conversationUserBubbleRadius: CGFloat = 24
    static let conversationUserVerticalPadding: CGFloat = 10
    static let conversationAssistantHorizontalPadding: CGFloat = 18
    static let conversationAssistantVerticalPadding: CGFloat = 14
    #else
    static let conversationLineSpacing: CGFloat = 6
    static let conversationParagraphSpacing: CGFloat? = nil
    static let conversationListItemSpacing: CGFloat? = nil
    static let conversationBubbleRadius: CGFloat = cornerRadius
    static let conversationUserLineSpacing: CGFloat = 5
    static let conversationUserBubbleRadius: CGFloat = 16
    static let conversationUserVerticalPadding: CGFloat = 18
    static let conversationAssistantHorizontalPadding: CGFloat = 16
    static let conversationAssistantVerticalPadding: CGFloat = 14
    #endif

    static var conversationInput: Color {
        if isMidnight { return color(0x252731) }
        #if os(iOS)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.secondarySystemBackground.resolvedColor(with: traits)
                : UIColor(white: 243.0 / 255.0, alpha: 1)
        })
        #else
        return accent.opacity(0.06)
        #endif
    }
}

struct PageHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(fridayString: title).font(.largeTitle.weight(.semibold)).tracking(-0.6)
            Text(fridayString: subtitle).font(.callout).foregroundStyle(.secondary).lineSpacing(4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FridayCard: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat
    var highlighted: Bool

    func body(content: Content) -> some View {
        content
            .background(FridayTheme.surface, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(highlighted ? FridayTheme.accent.opacity(0.5) : (contrast == .increased ? FridayTheme.foreground.opacity(0.3) : FridayTheme.separator), lineWidth: 1)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.1 : 0.035), radius: 12, x: 0, y: 4)
    }
}

/// Glass belongs to the floating controls; reading surfaces stay opaque.
private struct FridayFloatingSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if FridayTheme.isMidnight || reduceTransparency || contrast == .increased {
            content.fridayCard()
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, iOS 26.0, *) {
                content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: FridayTheme.cornerRadius))
            } else {
                materialSurface(content)
            }
            #else
            materialSurface(content)
            #endif
        }
    }

    private func materialSurface(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: FridayTheme.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: FridayTheme.cornerRadius).strokeBorder(.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.06), radius: 14, x: 0, y: 5)
    }
}

extension View {
    #if os(macOS)
    func fridayPaneSurface(_ background: Color = FridayTheme.canvas) -> some View {
        modifier(FridayReadingSurface(background: background))
    }
    #endif

    func fridayCard(radius: CGFloat = FridayTheme.cornerRadius, highlighted: Bool = false) -> some View {
        modifier(FridayCard(radius: radius, highlighted: highlighted))
    }

    func fridayFloatingSurface() -> some View {
        modifier(FridayFloatingSurface())
    }
}

#if os(macOS)
/// Configure the window without compositing an additional desktop blur behind the wallpaper.
struct FridayWindowConfiguration: NSViewRepresentable {
    func makeNSView(context: Context) -> FridayWindowConfigurationView { FridayWindowConfigurationView() }
    func updateNSView(_ view: FridayWindowConfigurationView, context: Context) {}
}

final class FridayWindowConfigurationView: NSView {
    private var buttonLayoutScheduled = false

    // This window-sized background view only configures AppKit. Leave clicks to the content.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: nil, object: window)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // Keep the scene's native frame for edge resizing and key-window focus.
        // Extend the wallpaper under the title bar without replacing that frame.
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.hasShadow = false
        for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(scheduleWindowButtonLayout), name: name, object: window)
        }
        scheduleWindowButtonLayout()
    }

    override func layout() {
        super.layout()
        scheduleWindowButtonLayout()
    }

    @objc private func scheduleWindowButtonLayout() {
        guard !buttonLayoutScheduled else { return }
        buttonLayoutScheduled = true
        // AppKit positions the title-bar buttons during its own layout pass first.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.buttonLayoutScheduled = false
            self.layoutWindowButtons()
        }
    }

    private func layoutWindowButtons() {
        guard let window else { return }
        if window.hasShadow { window.hasShadow = false }
        guard !window.styleMask.contains(.fullScreen) else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        guard buttons.count == 3, let container = buttons.first?.superview,
              buttons.allSatisfy({ $0.superview === container }) else { return }

        // Keep AppKit's controls and actions aligned with the space reserved by the toolbar.
        let size = FridayTheme.trafficLightSize
        var x = container.convert(NSPoint(x: FridayTheme.windowEdgeInset, y: 0), from: nil).x
        for button in buttons {
            if button.controlSize != .regular { button.controlSize = .regular }
            let frame = NSRect(x: x, y: button.frame.midY - size / 2, width: size, height: size)
            if button.frame != frame { button.frame = frame }
            let drawingBounds = NSRect(x: 0, y: 0, width: 14, height: 14)
            if button.bounds != drawingBounds { button.bounds = drawingBounds }
            x += size + FridayTheme.trafficLightSpacing
        }
    }
}

/// Keep long-form text legible while the window wallpaper shows through the gutters.
private struct FridayReadingSurface: ViewModifier {
    let background: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: FridayTheme.cornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .background {
                shape.fill(background.opacity(reduceTransparency || contrast == .increased ? 1 : 0.93))
                    .shadow(color: .black.opacity(0.08), radius: 9, y: 3)
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(.primary.opacity(0.25), lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
}

struct FridayToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FridayToolbarButtonBody(configuration: configuration)
    }
}

private struct FridayToolbarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false

    var body: some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(.primary)
            .frame(width: 30, height: 28)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.065 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { hovering = $0 }
            .fridayInteractiveCursor()
    }
}
#endif

struct FridayButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        FridayButtonBody(configuration: configuration, prominent: prominent, compact: compact)
    }
}

private struct FridayButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let compact: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.system(compact ? .caption : .callout, weight: .medium))
            .padding(.horizontal, compact ? 11 : 15)
            .padding(.vertical, compact ? 7 : 10)
            #if os(macOS)
            .foregroundStyle(configuration.role == .destructive ? .red : FridayTheme.foreground)
            .background {
                RoundedRectangle(cornerRadius: compact ? 10 : 12)
                    .fill(FridayTheme.sidebarBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: compact ? 10 : 12)
                            .fill(FridayTheme.foreground.opacity(configuration.isPressed ? 0.14 : hovering && isEnabled ? 0.09 : prominent ? 0.05 : 0))
                    }
            }
            #else
            .foregroundStyle(prominent ? FridayTheme.onAccent : configuration.role == .destructive ? .red : FridayTheme.foreground)
            .background {
                RoundedRectangle(cornerRadius: compact ? 10 : 12)
                    .fill(prominent ? FridayTheme.accent : Color.primary.opacity(hovering ? 0.085 : 0.045))
            }
            .brightness(prominent && hovering && isEnabled ? 0.035 : 0)
            #endif
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
            .onHover { hovering = $0 }
            .fridayInteractiveCursor()
    }
}

struct EmptyPanel: View {
    let icon: String
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 14) {
            FridaySymbolImage(systemName: icon)
                .font(.system(size: 27, weight: .light))
                .foregroundStyle(FridayTheme.accent)
                .frame(width: 64, height: 64)
                .background(FridayTheme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text(fridayString: title).font(.title3.weight(.semibold))
            Text(fridayString: subtitle).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: 310)
        }
        .padding(36).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct StatusBadge: View {
    let task: WorkItem
    var color: Color {
        switch task.status {
        case "completed": FridayTheme.accent
        case "waiting", "interrupted", "needs_project": .orange
        case "failed": .red
        case "running": .blue
        default: .secondary
        }
    }
    var body: some View {
        HStack(spacing: 5) {
            FridayTaskStatusIcon(status: task.status).frame(width: 12, height: 12)
            Text(fridayString: task.statusText)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(color.opacity(0.09), in: Capsule()).foregroundStyle(color)
        .accessibilityElement(children: .combine)
    }
}
