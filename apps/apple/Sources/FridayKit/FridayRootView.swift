import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum FridaySection: String, CaseIterable, Identifiable {
    case chat = "对话", inbox = "笔记"
    #if os(iOS)
    case health = "健康"
    #endif
    case settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .chat: FridaySymbols.chat
        case .inbox: "scribble"
        #if os(iOS)
        case .health: "heart.text.square"
        #endif
        case .settings: "gear"
        }
    }
}

@MainActor
final class FridayNavigation: ObservableObject {
    @Published var section: FridaySection = .chat {
        didSet {
            if section != .chat { lastSidebarSection = section }
        }
    }
    private var lastSidebarSection: FridaySection = .inbox

    var showsSidebar: Bool { section != .chat }

    func toggleSidebar() {
        section = showsSidebar ? .chat : lastSidebarSection
    }
}

@MainActor
public struct FridayRootView: View {
    @State private var store: FridayStore
    @StateObject private var navigation = FridayNavigation()
    @State private var mobileTab = 0
    @FridayPreference(FridayPreferenceKeys.appearance) private var appearance: FridayAppearance = .system
    @FridayPreference(FridayPreferenceKeys.language) private var language: FridayLanguage = .chinese
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @State private var mobileKeyboardVisible = false
    @State private var settingsSidebarVisible = true
    @State private var mobileSettingsSection: MobileSettingsSection = .connection
    @State private var wasInBackground = false
    @State private var voiceRecorder = MobileVoiceRecorder()
    #endif
    #if os(macOS)
    @State private var settingsSection: FridaySettingsSection?
    #endif

    public init() { _store = State(initialValue: FridayStore()) }

    #if os(macOS)
    init(store: FridayStore, navigation: FridayNavigation) {
        _store = State(initialValue: store)
        _navigation = StateObject(wrappedValue: navigation)
    }
    #endif

    public var body: some View {
        Group {
            #if os(macOS)
            GeometryReader { geometry in
                let sidebarWidth = min(geometry.size.width / 2, 760)
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if let error = store.error {
                            errorBanner(error)
                                .padding(.top, FridayTheme.desktopToolbarHeight)
                        }
                        conversationView
                            .id(store.connectionIdentity)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: geometry.size.width - (navigation.showsSidebar ? sidebarWidth : 0))
                    .overlay(alignment: .top) { desktopToolbar }
                    .clipped()

                    desktopSidebar
                        .frame(width: sidebarWidth)
                        .frame(width: navigation.showsSidebar ? sidebarWidth : 0, alignment: .leading)
                        .clipped()
                        .allowsHitTesting(navigation.showsSidebar)
                        .accessibilityHidden(!navigation.showsSidebar)
                }
                .overlay(alignment: .topTrailing) { sidebarToggle }
            }
            .ignoresSafeArea(.container, edges: .top)
            .background {
                FridayChatBackgroundView()
                    .background { FridayWindowConfiguration() }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .toolbarBackground(.hidden, for: .windowToolbar)
            .frame(minWidth: 920, minHeight: 620)
            #else
            FridayMobileRootContent(
                store: store,
                mobileTab: $mobileTab,
                settingsSidebarVisible: $settingsSidebarVisible,
                mobileSettingsSection: $mobileSettingsSection,
                voiceRecorder: voiceRecorder,
                conversation: { conversationView },
                inbox: { inbox },
                connectionStatus: { connectionStatus }
            )
            .modifier(FridayMobileAdaptiveHost())
            .environment(\.fridayMobileTabSelection, $mobileTab)
            .environment(\.fridayMobileKeyboardVisible, mobileKeyboardVisible)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                mobileKeyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                mobileKeyboardVisible = false
            }
            .onChange(of: mobileTab) { _, _ in
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            #endif
        }
        .font(FridayTheme.interfaceFont)
        .foregroundStyle(FridayTheme.foreground)
        .tint(FridayTheme.accent)
        #if os(macOS)
        .buttonStyle(FridayDefaultButtonStyle())
        #endif
        .accentColor(FridayTheme.accent)
        .symbolRenderingMode(.monochrome)
        .environment(\.locale, language.locale)
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: appearance, initial: true) { _, value in FridayPalette.shared.appearance = value }
        .task(id: store.connection.server) {
            await store.importSharedIdeas()
            await store.connect()
        }
        .onChange(of: scenePhase) { _, phase in
            #if os(iOS)
            if phase == .background {
                wasInBackground = true
                store.syncOutboxInBackground()
            }
            if phase == .active {
                let fromBackground = wasInBackground
                wasInBackground = false
                HealthCoach.shared.refreshIfNeeded()
                Task { await HealthSync.shared.sync() }
                Task { await store.handleSceneDidBecomeActive(fromBackground: fromBackground) }
            }
            #else
            if phase == .active {
                Task { await store.handleSceneDidBecomeActive(fromBackground: false) }
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .fridayOpenConversation)) { note in
            if note.object is String {
                UserDefaults.standard.removeObject(forKey: "friday.openConversation")
                openMainSession()
            }
        }
        .onAppear {
            if UserDefaults.standard.string(forKey: "friday.openConversation") != nil {
                UserDefaults.standard.removeObject(forKey: "friday.openConversation")
                openMainSession()
            }
        }
        #if os(iOS)
        .modifier(FridayMobileSoftTopEdge())
        .onReceive(NotificationCenter.default.publisher(for: .fridayOpenHealth)) { _ in
            UserDefaults.standard.removeObject(forKey: "friday.openHealth")
            mobileTab = 2
        }
        .onAppear {
            if UserDefaults.standard.bool(forKey: "friday.openHealth") {
                UserDefaults.standard.removeObject(forKey: "friday.openHealth")
                mobileTab = 2
            }
        }
        #endif
        .onOpenURL { url in
            guard url.scheme == "friday", url.host == "capture",
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let text = components.queryItems?.first(where: { $0.name == "text" })?.value else { return }
            Task { await store.saveIdea(text) }
        }
    }

    #if os(macOS)
    private var desktopToolbar: some View {
        HStack(spacing: 12) {
            Color.clear
                .frame(width: FridayTheme.trafficLightGroupWidth)
                .allowsHitTesting(false)
            FridayConversationToolbar(store: store)
            // Keep the drag target and its arrow cursor clear of the top resize edge.
            FridayWindowDragRegion()
                .frame(minWidth: 24, maxWidth: .infinity)
                .frame(height: 44)
                .accessibilityHidden(true)
            if !navigation.showsSidebar {
                Color.clear.frame(width: 40).allowsHitTesting(false)
            }
        }
        .padding(.horizontal, FridayTheme.windowEdgeInset)
        .frame(height: FridayTheme.desktopToolbarHeight)
    }

    private var sidebarToggle: some View {
        let label = Text(fridayString: navigation.showsSidebar ? "收起侧栏" : "展开侧栏")
        return Button(action: navigation.toggleSidebar) {
            FridaySymbolImage(systemName: "sidebar.right")
                .font(.system(size: 17))
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(FridaySectionButtonStyle(selected: false))
        .fridayFloatingSurface()
        .accessibilityLabel(label)
        .help(label)
        .padding(.trailing, FridayTheme.windowEdgeInset)
        .padding(.top, 12)
    }

    private var desktopSidebar: some View {
        VStack(spacing: 0) {
            if navigation.showsSidebar {
                FridaySectionPicker(selection: $navigation.section)
                    .frame(height: FridayTheme.desktopToolbarHeight)
            }
            // Keep the page cache mounted. The empty selection detaches editors
            // and their keyboard shortcuts while the sidebar is closed.
            FridayModuleContainer(selection: navigation.section, scope: store.connectionIdentity) {
                switch navigation.section {
                case .chat: EmptyView()
                case .inbox: inbox
                case .settings: FridaySettingsView(store: store, selection: $settingsSection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.trailing, 6)
        .background {
            if navigation.showsSidebar {
                FridaySidebarBackground()
                    .padding([.vertical, .trailing], 6)
                    .allowsHitTesting(false)
            }
        }
    }
    #endif

    private var connectionStatus: some View {
        HStack(spacing: 8) {
            FridaySymbolImage(systemName: store.connected ? "checkmark.circle" : "wifi.slash")
                .foregroundStyle(store.connected ? FridayTheme.accent : .orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(fridayString: store.connected ? "主机已连接" : "等待连接主机").font(.caption.weight(.medium))
                if !store.outbox.isEmpty {
                    Text(friday: "\(store.outbox.count) 条笔记待同步").font(.caption2).foregroundStyle(FridayTheme.secondaryText)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            FridaySymbolImage(systemName: "exclamationmark.circle")
            Text(fridayString: message).lineLimit(2)
            Spacer()
            Button(friday: "连接设置") {
                #if os(macOS)
                settingsSection = .devices
                navigation.section = .settings
                #else
                mobileTab = 3
                #endif
            }
            .buttonStyle(FridayButtonStyle(compact: true))
        }
        .font(.caption)
        .padding(12)
        .background(FridayTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: FridayTheme.contentWidth)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var inbox: some View {
        InboxView(store: store) { idea in
            Task {
                guard await store.delegate(idea) != nil else { return }
                #if os(macOS)
                // Keep the source note alongside Friday's response on handoff.
                guard idea.taskId != nil else { return }
                #endif
                openMainSession()
            }
        }
    }

    @ViewBuilder private var conversationView: some View {
        #if os(iOS)
        ConversationDetailView(store: store, voiceRecorder: voiceRecorder)
        #else
        ConversationDetailView(store: store, showsSidebar: navigation.showsSidebar,
                               toolbarInset: store.error == nil ? FridayTheme.desktopToolbarHeight : 0)
        #endif
    }

    private func openMainSession() {
        #if os(macOS)
        navigation.section = .chat
        #else
        mobileTab = 0
        #endif
    }
}

#if os(macOS)
private struct FridaySidebarBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FridayTheme.cornerRadius, style: .continuous)
        if reduceTransparency || contrast == .increased || FridayTheme.isMidnight {
            shape.fill(FridayTheme.canvas)
        } else {
            shape.fill(.thinMaterial)
                .overlay { shape.fill(FridayTheme.adaptive(light: 0xDEEEFF, dark: 0x11233A, midnight: 0x101827).opacity(0.24)) }
        }
    }
}

private struct FridaySectionPicker: View {
    @Binding var selection: FridaySection

    var body: some View {
        HStack(spacing: 2) {
            FridaySectionButton(section: .inbox, selection: $selection)
            FridaySectionButton(section: .settings, selection: $selection)
        }
        .padding(4)
        .fixedSize()
        .fridayFloatingSurface()
    }
}

private struct FridaySectionButton: View {
    let section: FridaySection
    @Binding var selection: FridaySection
    @State private var activation = 0

    private var selected: Bool { selection == section }

    var body: some View {
        Button {
            activation += 1
            if !selected { selection = section }
        } label: {
            HStack(spacing: 6) {
                FridaySidebarSymbolImage(systemName: section.icon, motion: section == .settings ? .rotate : .drawOn)
                    .fridaySidebarSymbolFeedback(value: activation)
                    .font(.system(size: 13))
                    .frame(width: 15)
                    .accessibilityHidden(true)
                Text(fridayString: section.rawValue)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .contentShape(Capsule())
        }
        .buttonStyle(FridaySectionButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FridaySectionButtonStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        FridaySectionButtonBody(configuration: configuration, selected: selected)
    }
}

private struct FridaySectionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    var body: some View {
        let selectedOpacity = contrast == .increased ? 0.22 : 0.10
        let fill = configuration.isPressed ? 0.17 : selected ? selectedOpacity : hovering ? 0.055 : 0
        configuration.label
            .foregroundStyle(FridayTheme.foreground.opacity(selected || hovering || contrast == .increased ? 1 : 0.74))
            .background(FridayTheme.foreground.opacity(fill), in: Capsule())
            .onHover { hovering = $0 }
            .fridayInteractiveCursor()
    }
}
#else
@MainActor
private struct FridayMobileRootContent<Conversation: View, Inbox: View, ConnectionStatus: View>: View {
    @Bindable var store: FridayStore
    @Binding var mobileTab: Int
    @Binding var settingsSidebarVisible: Bool
    @Binding var mobileSettingsSection: MobileSettingsSection
    let voiceRecorder: MobileVoiceRecorder
    @ViewBuilder let conversation: () -> Conversation
    @ViewBuilder let inbox: () -> Inbox
    @ViewBuilder let connectionStatus: () -> ConnectionStatus

    @Environment(\.fridayMobileLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startingNewTopic = false

    private var canStartNewTopic: Bool {
        guard store.connected, !startingNewTopic, !store.mobileDelivery.isSending, let main = store.mainConversation, !main.active else { return false }
        return !(main.messages ?? []).isEmpty
    }

    var body: some View {
        TabView(selection: $mobileTab) {
            chatTab
                .tabItem { Label(friday: "对话", systemImage: "ellipsis.message") }
                .tag(0)

            inbox()
                .tabItem { Label(friday: "笔记", systemImage: "scribble") }
                .tag(1)

            NavigationStack {
                MobileHealthView(isSelected: mobileTab == 2)
                    .fridayMobileHomeNavigation(hasComposer: false)
                    .toolbar(.hidden, for: .navigationBar)
            }
                .tabItem { Label(friday: "健康", systemImage: FridaySection.health.icon) }
                .tag(2)

            settingsTab
                .tabItem { Label(friday: "设置", systemImage: "gear") }
                .tag(3)
        }
        .overlay(alignment: .bottom) {
            if voiceRecorder.isRecording {
                MobileVoiceRecordingOverlay(
                    transcript: voiceRecorder.transcript,
                    levels: voiceRecorder.levels,
                    isCancelling: voiceRecorder.isCancelling,
                    hasVerticalBar: layout.hasVerticalBar
                )
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: voiceRecorder.isRecording)
    }

    private var chatTab: some View {
        NavigationStack {
            conversation()
                .fridayMobileHomeNavigation()
                .navigationTitle("Friday")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(friday: "新话题", systemImage: "plus.bubble") {
                            startingNewTopic = true
                            Task {
                                _ = await store.startNewTopic()
                                startingNewTopic = false
                            }
                        }
                        .disabled(!canStartNewTopic)
                    }
                }
        }
    }

    @ViewBuilder
    private var settingsTab: some View {
        if layout.isWideSplitLayout {
            FridayMobileSplitShell(sidebarVisible: settingsSidebarVisible) {
                MobileSettingsSidebar(store: store, selection: $mobileSettingsSection)
            } detail: {
                NavigationStack {
                    mobileSettingsSection.destination(store: store)
                        .id(mobileSettingsSection)
                        .fridayMobileHomeNavigation(hasComposer: false)
                        .navigationTitle(Text(fridayString: mobileSettingsSection.rawValue))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                FridayMobileSidebarToggleButton(isOpen: settingsSidebarVisible) {
                                    settingsSidebarVisible.toggle()
                                }
                            }
                        }
                }
            }
        } else {
            NavigationStack {
                List {
                    connectionStatus()
                    if let error = store.error {
                        Text(fridayString: error).font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(MobileSettingsSection.allCases) { item in
                        NavigationLink {
                            item.destination(store: store)
                                .toolbar(.hidden, for: .tabBar)
                                .onAppear { mobileSettingsSection = item }
                        } label: {
                            Text(fridayString: item.rawValue)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background { FridayChatBackgroundView(fallback: Color(uiColor: .systemGroupedBackground)).ignoresSafeArea() }
                .fridayMobileHomeNavigation(hasComposer: false)
                .navigationTitle(Text(friday: "我的 Friday"))
            }
        }
    }
}
#endif
