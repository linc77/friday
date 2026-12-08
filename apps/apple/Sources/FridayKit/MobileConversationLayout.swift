import SwiftUI

#if os(iOS)
extension View {
    func fridayMobilePageTitle(_ title: String) -> some View {
        navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .fridayMobileAdaptiveNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(fridayString: title)
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 18).frame(height: 44)
                        .modifier(FridayMobileTitleSurface())
                        .accessibilityAddTraits(.isHeader)
                }
            }
    }
}

private struct FridayMobileTitleSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

/// Standalone floating composer surface separated from native TabView chrome.
/// On iPhone Duo folded / unfolded landscape the native tab bar moves into the vertical edge rail,
/// while in unfolded portrait and regular iPhone it sits below this dock via system safe area insets.
struct FridayMobileComposerDock<Composer: View>: View {
    var notice: String? = nil
    var capsule = true
    @Environment(\.fridayMobileHome) private var home
    @Environment(\.fridayMobileKeyboardVisible) private var keyboardVisible
    @Environment(\.fridayMobileLayout) private var layout
    @ViewBuilder let composer: () -> Composer

    private var bottomPadding: CGFloat {
        if keyboardVisible { return 6 }
        return layout.hasVerticalBar ? 10 : 8
    }

    var body: some View {
        VStack(spacing: 6) {
            if let notice {
                Text(fridayString: notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }
            composer()
                .padding(capsule ? 4 : 6)
                .modifier(FridayMobileDockSurface(cornerRadius: capsule ? nil : 26))
        }
        .frame(maxWidth: home ? layout.composerMaxWidth : .infinity)
        .padding(.horizontal, FridayMobileDockMetrics.horizontalInset)
        .padding(.top, 6)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity)
    }
}

struct FridayMobileComposer: View {
    @Binding var message: String
    let placeholder: String
    let sending: Bool
    let disabled: Bool
    let send: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(friday: placeholder, text: $message, axis: .vertical)
                .font(.body)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityLabel(Text(friday: "告诉 Friday 你想做什么"))
                .padding(.vertical, 12)
                .padding(.leading, 16)
            Button(action: send) {
                ZStack {
                    Circle().fill(FridayTheme.accent.opacity(disabled ? 0.12 : 1))
                    if sending {
                        ProgressView().tint(FridayTheme.onAccent).controlSize(.small)
                    } else {
                        FridaySymbolImage(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(disabled ? Color.secondary : FridayTheme.onAccent)
                    }
                }
                .frame(width: 32, height: 32)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(FridaySymbolButtonStyle())
            .accessibilityLabel(Text(friday: sending ? "发送中" : "发送"))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(disabled)
        }
        .modifier(FridayMobileInputSurface(focused: focused))
        .onDisappear { focused = false }
    }
}

/// Shared sizing and focus ring for standalone floating chat, search, and task inputs.
struct FridayMobileInputSurface: ViewModifier {
    var focused = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: FridayMobileDockMetrics.inputHeight / 2, style: .continuous)
        content
            .frame(minHeight: FridayMobileDockMetrics.inputHeight)
            .overlay {
                if focused || contrast == .increased {
                    shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.35 : 0.22), lineWidth: contrast == .increased ? 1 : 0.5)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Apply above the entire navigation/presentation hierarchy so Lists, Forms,
/// ScrollViews and pushed pages use the same native gradual top transition.
struct FridayMobileSoftTopEdge: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

/// A light material veil that softens content under a horizontal top status bar without erasing it.
/// Skipped when the system relocates status and chrome into a vertical rail (iPhone Duo folded/landscape).
struct FridayMobileTopFade: ViewModifier {
    let inset: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.fridayMobileLayout) private var layout
    private static let ramp: [Gradient.Stop] = (0...10).map { index in
        let t = Double(index) / 10
        return .init(color: .black.opacity(1 - t * t * (3 - 2 * t)), location: t)
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if layout.usesTopSafeAreaFade, inset > 1 {
                VStack(spacing: 0) {
                    ZStack {
                        if !reduceTransparency { Rectangle().fill(.ultraThinMaterial) }
                        FridayTheme.conversationCanvas.opacity(reduceTransparency ? 0.85 : 0.35)
                    }
                    .mask(LinearGradient(stops: Self.ramp, startPoint: .top, endPoint: .bottom))
                    .frame(height: inset + 8)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

/// Hide the native top blur on the scroll view itself so a parent soft style cannot win.
struct FridayHiddenTopScrollEdge: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}
#endif
