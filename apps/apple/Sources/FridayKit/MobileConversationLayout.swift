import SwiftUI

struct FridayMobileScrollMetrics: Equatable, Sendable {
    let offset: CGFloat
    let range: CGFloat
    let height: CGFloat
}

/// Pure scroll-direction state machine for collapsing the floating mobile composer
/// when dragging upward (reading downward) and expanding it when dragging downward.
struct FridayMobileScrollCollapseTracker: Equatable, Sendable {
    static let collapseThreshold: CGFloat = 24
    static let expandThreshold: CGFloat = 16
    static let minimumScrollableRange: CGFloat = 24

    private(set) var isCollapsed = false
    private var travel: CGFloat = 0

    mutating func sync(isCollapsed: Bool) {
        if self.isCollapsed != isCollapsed {
            self.isCollapsed = isCollapsed
            travel = 0
        }
    }

    mutating func expand() {
        isCollapsed = false
        travel = 0
    }

    mutating func resetTravel() {
        travel = 0
    }

    mutating func handleScroll(
        old: FridayMobileScrollMetrics,
        new: FridayMobileScrollMetrics,
        interacting: Bool,
        canCollapse: Bool
    ) {
        guard canCollapse else {
            expand()
            return
        }
        // Ignore programmatic scrolling, streaming updates, layout/viewport changes,
        // elastic overscroll, and short content that doesn't meaningfully scroll.
        guard interacting,
              new.range >= Self.minimumScrollableRange,
              abs(new.range - old.range) < 1,
              abs(new.height - old.height) < 1 else {
            travel = 0
            return
        }
        if new.offset <= 1 {
            expand()
            return
        }
        let delta = new.offset - old.offset
        guard abs(delta) > 0.1 else { return }
        if delta * travel < 0 { travel = 0 }
        travel += delta
        if travel >= Self.collapseThreshold {
            isCollapsed = true
            travel = 0
        } else if travel <= -Self.expandThreshold {
            isCollapsed = false
            travel = 0
        }
    }
}

#if os(iOS)
@available(iOS 18.0, *)
private extension FridayMobileScrollMetrics {
    init(_ geometry: ScrollGeometry) {
        range = max(0, geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom - geometry.containerSize.height)
        offset = min(max(0, geometry.contentOffset.y + geometry.contentInsets.top), range)
        height = geometry.containerSize.height
    }
}

extension View {
    func fridayMobileScrollCollapse(collapsed: Binding<Bool>, enabled: Bool = true) -> some View {
        modifier(FridayMobileScrollCollapse(collapsed: collapsed, enabled: enabled))
    }
}

private struct FridayMobileScrollCollapse: ViewModifier {
    @Binding var collapsed: Bool
    let enabled: Bool
    @Environment(\.fridayMobileKeyboardVisible) private var keyboardVisible
    @Environment(\.scenePhase) private var scenePhase
    @State private var interacting = false
    @State private var tracker = FridayMobileScrollCollapseTracker()

    private var canCollapse: Bool { enabled && !keyboardVisible && scenePhase == .active }

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: FridayMobileScrollMetrics.self) { geometry in
                    FridayMobileScrollMetrics(geometry)
                } action: { old, new in
                    tracker.sync(isCollapsed: collapsed)
                    tracker.handleScroll(old: old, new: new, interacting: interacting, canCollapse: canCollapse)
                    if collapsed != tracker.isCollapsed {
                        collapsed = tracker.isCollapsed
                    }
                }
                .onScrollPhaseChange { _, phase in
                    interacting = phase == .interacting
                    if !interacting {
                        tracker.resetTravel()
                    }
                }
                .onChange(of: canCollapse) { _, allowed in
                    if !allowed {
                        tracker.expand()
                        if collapsed { collapsed = false }
                    }
                }
                .onChange(of: collapsed) { _, newValue in
                    tracker.sync(isCollapsed: newValue)
                }
        } else {
            content
        }
    }
}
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
    var hideSurface = false
    var collapsed: Binding<Bool>? = nil
    var compactPlaceholder: String = "Friday"
    var onExpandTap: (() -> Void)? = nil
    @Environment(\.fridayMobileHome) private var home
    @Environment(\.fridayMobileKeyboardVisible) private var keyboardVisible
    @Environment(\.fridayMobileLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var dockWidth: CGFloat = 0
    @ViewBuilder let composer: () -> Composer

    private var bottomPadding: CGFloat {
        if keyboardVisible { return 6 }
        return layout.hasVerticalBar ? 16 : 8
    }

    private var isCollapsed: Bool {
        !keyboardVisible && !hideSurface && notice == nil && collapsed?.wrappedValue == true
    }

    private var compactBottomOffset: CGFloat {
        isCollapsed && layout.hasVerticalBar ? 2 : 0
    }

    private var collapseAnimation: Animation? {
        reduceMotion || scenePhase != .active
            ? nil
            : .spring(duration: isCollapsed ? 0.28 : 0.34, bounce: 0.08)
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
            if collapsed != nil {
                collapsibleComposerSurface
            } else {
                composer()
                    .padding(capsule ? 0 : 6)
                    .background {
                        if !hideSurface {
                            Color.clear
                                .modifier(FridayMobileDockSurface(cornerRadius: capsule ? nil : 26))
                        }
                    }
            }
        }
        .frame(maxWidth: home ? layout.composerMaxWidth : .infinity)
        .padding(.horizontal, FridayMobileDockMetrics.horizontalInset)
        .padding(.top, 6)
        .padding(.bottom, bottomPadding)
        .frame(maxWidth: .infinity)
    }

    private var collapsibleComposerSurface: some View {
        let resolvedCollapsed = isCollapsed
        let compactW = FridayMobileDockMetrics.compactWidth(availableWidth: dockWidth)
        let compactOffset = compactBottomOffset
        return composer()
            .padding(capsule ? 0 : 6)
            .opacity(resolvedCollapsed ? 0 : 1)
            .scaleEffect(resolvedCollapsed ? 0.92 : 1, anchor: .bottom)
            .allowsHitTesting(!resolvedCollapsed)
            .accessibilityHidden(resolvedCollapsed)
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .frame(
                            width: resolvedCollapsed
                                ? FridayMobileDockMetrics.compactWidth(availableWidth: geometry.size.width)
                                : geometry.size.width,
                            height: resolvedCollapsed
                                ? FridayMobileDockMetrics.compactHeight
                                : geometry.size.height
                        )
                        .modifier(FridayMobileDockSurface(cornerRadius: resolvedCollapsed || capsule ? nil : 26))
                        .opacity(hideSurface ? 0 : 1)
                        .offset(y: compactOffset)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                Button {
                    collapsed?.wrappedValue = false
                    onExpandTap?()
                } label: {
                    Text(fridayString: compactPlaceholder)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.78))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 12)
                        .frame(width: compactW, height: FridayMobileDockMetrics.compactHeight)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .offset(y: compactOffset)
                .opacity(resolvedCollapsed ? 1 : 0)
                .scaleEffect(resolvedCollapsed ? 1 : 0.88, anchor: .bottom)
                .allowsHitTesting(resolvedCollapsed)
                .accessibilityHidden(!resolvedCollapsed)
                .accessibilityLabel(Text(fridayString: compactPlaceholder))
                .accessibilityHint(Text(friday: "展开输入框"))
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                if abs(newWidth - dockWidth) > 0.5 {
                    dockWidth = newWidth
                }
            }
            .animation(collapseAnimation, value: resolvedCollapsed)
    }
}

struct FridayMobileComposer: View {
    @Binding var message: String
    let placeholder: String
    let sending: Bool
    let disabled: Bool
    var isBusy: Bool = false
    var focusTrigger: Int = 0
    var voiceRecorder: MobileVoiceRecorder? = nil
    var onVoiceSend: ((String) -> Void)? = nil
    var onStop: (() -> Void)? = nil
    let send: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var isPressingVoice = false
    @State private var pressPending = false
    @State private var pressToken = UUID()
    @State private var holdingVoice = false

    private var hasText: Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var voiceAvailable: Bool {
        voiceRecorder != nil && onVoiceSend != nil && !isBusy && !sending
    }

    private var showVoiceHoldOverlay: Bool {
        voiceAvailable && !focused && (!hasText || holdingVoice)
    }

    private var isRecordingVoice: Bool {
        voiceRecorder?.isRecording == true
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(friday: placeholder, text: $message, axis: .vertical)
                .font(.body)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .focused($focused)
                .accessibilityLabel(Text(friday: "告诉 Friday 你想做什么"))
                .padding(.vertical, 10)
                .padding(.leading, 16)
                .overlay {
                    if showVoiceHoldOverlay {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(voiceHoldGesture(delayNanoseconds: 110_000_000, tapFocusesInput: true))
                            .accessibilityLabel(Text(friday: "点击输入或按住说话"))
                    }
                }

            trailingControl
                .padding(.trailing, 4)
                .padding(.vertical, 4)
        }
        .modifier(FridayMobileInputSurface(focused: focused))
        .opacity(isRecordingVoice ? 0 : 1)
        .onChange(of: focusTrigger) { _, _ in focused = true }
        .onChange(of: isPressingVoice) { _, pressing in
            if !pressing {
                pressPending = false
                pressToken = UUID()
                if holdingVoice {
                    holdingVoice = false
                    finishOrCancelHoldingVoice(cancel: true)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                pressPending = false
                pressToken = UUID()
                holdingVoice = false
                voiceRecorder?.cancel(deactivateAudio: true)
            }
        }
        .onDisappear {
            focused = false
            pressPending = false
            pressToken = UUID()
            holdingVoice = false
            voiceRecorder?.cancel(deactivateAudio: true)
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if isBusy, let onStop {
            Button(action: onStop) {
                ZStack {
                    Circle().fill(FridayTheme.accent.opacity(0.14))
                    FridaySymbolImage(systemName: "stop.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FridayTheme.foreground)
                }
                .frame(width: 32, height: 32)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(FridaySymbolButtonStyle())
            .accessibilityLabel(Text(friday: "停止"))
        } else if voiceAvailable && !hasText {
            ZStack {
                Circle().fill(Color.primary.opacity(0.06))
                FridaySymbolImage(systemName: "waveform")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(FridayTheme.foreground.opacity(0.78))
            }
            .frame(width: 32, height: 32)
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
            .gesture(voiceHoldGesture(delayNanoseconds: 0, tapFocusesInput: false))
            .accessibilityLabel(Text(friday: "按住说话"))
        } else {
            Button(action: send) {
                ZStack {
                    Circle().fill(FridayTheme.accent.opacity(disabled ? 0.12 : 1))
                    if sending {
                        ProgressView().tint(FridayTheme.onAccent).controlSize(.small)
                    } else {
                        FridaySymbolImage(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(disabled ? Color.secondary : FridayTheme.onAccent)
                    }
                }
                .frame(width: 32, height: 32)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(FridaySymbolButtonStyle())
            .accessibilityLabel(Text(friday: sending ? "发送中" : "发送"))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(disabled)
        }
    }

    private func voiceHoldGesture(delayNanoseconds: UInt64, tapFocusesInput: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPressingVoice) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard voiceAvailable, let recorder = voiceRecorder else { return }
                if holdingVoice {
                    recorder.updateCancelling(value.translation.height < -48)
                } else if !pressPending {
                    guard hypot(value.translation.width, value.translation.height) < 24 else { return }
                    recorder.prepareInteraction()
                    if delayNanoseconds == 0 {
                        holdingVoice = true
                        focused = false
                        recorder.beginRecording(locale: locale)
                        return
                    }
                    pressPending = true
                    let token = UUID()
                    pressToken = token
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: delayNanoseconds)
                        guard pressToken == token, pressPending, isPressingVoice, !holdingVoice, voiceAvailable else { return }
                        pressPending = false
                        holdingVoice = true
                        focused = false
                        recorder.beginRecording(locale: locale)
                    }
                } else if hypot(value.translation.width, value.translation.height) > 24 {
                    // Finger moved away before hold threshold — cancel pending long press.
                    pressPending = false
                    pressToken = UUID()
                }
            }
            .onEnded { value in
                let wasHolding = holdingVoice
                pressPending = false
                pressToken = UUID()
                holdingVoice = false
                if wasHolding {
                    finishOrCancelHoldingVoice(cancel: value.translation.height < -48)
                } else if tapFocusesInput, hypot(value.translation.width, value.translation.height) < 14 {
                    focused = true
                }
            }
    }

    private func finishOrCancelHoldingVoice(cancel: Bool) {
        guard let recorder = voiceRecorder else { return }
        if cancel || recorder.isCancelling {
            recorder.cancel()
            return
        }
        Task { @MainActor in
            if let text = await recorder.finish(), !text.isEmpty {
                onVoiceSend?(text)
            }
        }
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
    @FridayPreference(FridayPreferenceKeys.chatBackground) private var chatBackground: FridayChatBackground = .morningMist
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
                        if !chatBackground.hasWallpaper || reduceTransparency {
                            FridayTheme.conversationCanvas.opacity(reduceTransparency ? 0.85 : 0.35)
                        }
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
