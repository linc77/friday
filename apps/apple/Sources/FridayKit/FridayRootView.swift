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
    @Published var section: FridaySection = .chat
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
    @State private var settingsSection: FridaySettingsSection = .general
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
            HStack(spacing: 0) {
                sidebar
                VStack(spacing: 0) {
                    if let error = store.error { errorBanner(error) }
                    content
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(FridayReadingSurface(isContainer: navigation.section == .chat || navigation.section == .settings))
                .padding([.top, .trailing, .bottom], FridayTheme.windowEdgeInset)
            }
            .overlay(alignment: .top) {
                FridayWindowDragRegion()
                    .frame(height: FridayTheme.windowDragHeight)
                    .padding(.leading, FridayTheme.sidebarWidth)
                    .accessibilityHidden(true)
            }
            .ignoresSafeArea(.container, edges: .top)
            .background { FridayWindowBackground().ignoresSafeArea() }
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
    private var sidebar: some View {
        FridaySidebar(navigation: navigation, activeCount: store.activeMainCount)
            .equatable()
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
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    @ViewBuilder private var content: some View {
        #if os(macOS)
        FridayModuleContainer(selection: navigation.section, scope: store.connectionIdentity) {
            moduleContent(navigation.section)
        }
        #else
        moduleContent(navigation.section)
        #endif
    }

    @ViewBuilder private func moduleContent(_ section: FridaySection) -> some View {
        switch section {
        case .chat:
            #if os(macOS)
            conversationView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .fridayPaneSurface()
            #else
            conversationView
            #endif
        case .inbox: inbox
        #if os(iOS)
        case .health: MobileHealthView(isSelected: mobileTab == 2)
        #endif
        case .settings:
            #if os(macOS)
            FridaySettingsView(store: store, selection: $settingsSection)
            #else
            ConnectionView(store: store)
            #endif
        }
    }

    private var inbox: some View {
        InboxView(store: store) { idea in
            Task { if await store.delegate(idea) != nil { openMainSession() } }
        }
    }

    @ViewBuilder private var conversationView: some View {
        #if os(iOS)
        ConversationDetailView(store: store, voiceRecorder: voiceRecorder)
        #else
        ConversationDetailView(store: store)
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
private struct FridaySidebar: View, Equatable {
    @ObservedObject var navigation: FridayNavigation
    let activeCount: Int

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.navigation === rhs.navigation && lhs.activeCount == rhs.activeCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                FridayMark(size: 24)
                Text("Friday")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 42)
            .padding(.bottom, 12)

            ForEach(FridaySection.allCases) { item in
                let selected = navigation.section == item
                Button {
                    navigation.section = item
                } label: {
                    HStack(spacing: 9) {
                        if item == .chat {
                            FridaySymbolImage(systemName: item.icon)
                                .font(.system(size: 13.5, weight: .regular))
                                .frame(width: 18)
                        } else {
                            FridaySidebarSymbolImage(systemName: item.icon, motion: item == .settings ? .rotate : .drawOn)
                                .font(.system(size: 13.5, weight: .regular))
                                .frame(width: 18)
                        }
                        Text(fridayString: item.rawValue)
                            .font(.system(size: 13, weight: selected ? .medium : .regular))
                        Spacer(minLength: 0)
                        if item == .chat && activeCount > 0 {
                            Text("\(activeCount)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(FridayTheme.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(FridayTheme.accent.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(FridaySidebarButtonStyle(selected: selected))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
        .frame(width: FridayTheme.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct FridaySidebarButtonStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        FridaySidebarButtonBody(configuration: configuration, selected: selected)
    }
}

private struct FridaySidebarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        configuration.label
            .foregroundStyle(selected ? FridayTheme.foreground : FridayTheme.secondaryText)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(.primary.opacity(selected ? 0.08 : (configuration.isPressed ? 0.09 : (hovering ? 0.045 : 0))))
            )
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
