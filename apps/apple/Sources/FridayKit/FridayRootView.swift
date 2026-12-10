import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum FridaySection: String, CaseIterable, Identifiable {
    case chat = "对话", inbox = "笔记", projects = "Workspace", memory = "记忆", settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .chat: FridaySymbols.chat
        case .inbox: "scribble"
        case .projects: "folder"
        case .memory: "sparkles"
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
    @State private var selectedConversation: String?
    @State private var startingConversation = false
    @State private var mobileTab = 0
    @FridayPreference(FridayPreferenceKeys.appearance) private var appearance: FridayAppearance = .system
    @FridayPreference(FridayPreferenceKeys.language) private var language: FridayLanguage = .chinese
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @State private var mobileKeyboardVisible = false
    @State private var chatSidebarVisible = true
    @State private var showingChatSidebarSheet = false
    @State private var settingsSidebarVisible = true
    @State private var mobileSettingsSection: MobileSettingsSection = .connection
    @State private var wasInBackground = false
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
            .focusedSceneValue(\.newFridayConversation, { newConversation() })
            .toolbarBackground(.hidden, for: .windowToolbar)
            .frame(minWidth: 920, minHeight: 620)
            #else
            FridayMobileRootContent(
                store: store,
                mobileTab: $mobileTab,
                selectedConversation: $selectedConversation,
                startingConversation: $startingConversation,
                chatSidebarVisible: $chatSidebarVisible,
                showingChatSidebarSheet: $showingChatSidebarSheet,
                settingsSidebarVisible: $settingsSidebarVisible,
                mobileSettingsSection: $mobileSettingsSection,
                conversation: { conversationView },
                inbox: { inbox },
                connectionStatus: { connectionStatus },
                newConversation: newConversation,
                openConversation: openConversation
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
            if let id = note.object as? String {
                UserDefaults.standard.removeObject(forKey: "friday.openConversation")
                openConversation(id)
            }
        }
        .onAppear {
            if let id = UserDefaults.standard.string(forKey: "friday.openConversation") {
                UserDefaults.standard.removeObject(forKey: "friday.openConversation")
                openConversation(id)
            }
        }
        #if os(iOS)
        .modifier(FridayMobileSoftTopEdge())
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
        FridaySidebar(navigation: navigation, activeCount: store.conversations.filter(\.active).count)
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
                mobileTab = 2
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
            HStack(spacing: FridayTheme.paneSpacing) {
                ConversationSidebar(
                    store: store,
                    selectedID: $selectedConversation,
                    startingNew: $startingConversation,
                    onNew: newConversation
                )
                .fridayPaneSurface()

                conversationView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .fridayPaneSurface()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #else
            conversationView
            #endif
        case .inbox: inbox
        case .projects: ProjectsView(store: store)
        case .memory: MemoriesView(store: store)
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
            Task { if let id = await store.delegate(idea) { openConversation(id) } }
        }
    }

    private var activeConversationID: String? {
        if let selectedConversation, store.conversations.contains(where: { $0.id == selectedConversation }) {
            return selectedConversation
        }
        return store.conversations.max(by: { $0.updatedAt < $1.updatedAt })?.id
    }

    @ViewBuilder private var conversationView: some View {
        if !startingConversation, let id = activeConversationID {
            ConversationDetailView(store: store, id: id, onDeleted: {
                if selectedConversation == id { selectedConversation = nil }
            })
            .id(id)
        } else {
            NewConversationView(store: store, onCreated: openConversation)
        }
    }

    private func newConversation() {
        startingConversation = true
        selectedConversation = nil
        #if os(macOS)
        navigation.section = .chat
        #else
        mobileTab = 0
        #endif
    }

    private func openConversation(_ id: String) {
        startingConversation = false
        selectedConversation = id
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
                        FridaySidebarSymbolImage(systemName: item.icon, motion: item == .settings ? .rotate : .drawOn)
                            .font(.system(size: 13.5, weight: .regular))
                            .frame(width: 18)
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
    @Binding var selectedConversation: String?
    @Binding var startingConversation: Bool
    @Binding var chatSidebarVisible: Bool
    @Binding var showingChatSidebarSheet: Bool
    @Binding var settingsSidebarVisible: Bool
    @Binding var mobileSettingsSection: MobileSettingsSection
    @ViewBuilder let conversation: () -> Conversation
    @ViewBuilder let inbox: () -> Inbox
    @ViewBuilder let connectionStatus: () -> ConnectionStatus
    let newConversation: () -> Void
    let openConversation: (String) -> Void

    @Environment(\.fridayMobileLayout) private var layout

    private var activeConversationID: String? {
        selectedConversation ?? store.conversations.max(by: { $0.updatedAt < $1.updatedAt })?.id
    }

    var body: some View {
        TabView(selection: $mobileTab) {
            chatTab
                .tabItem { Label(friday: "对话", systemImage: "ellipsis.message") }
                .tag(0)

            inbox()
                .tabItem { Label(friday: "笔记", systemImage: "scribble") }
                .tag(1)

            settingsTab
                .tabItem { Label(friday: "设置", systemImage: "gear") }
                .tag(2)
        }
        .onChange(of: layout.isWideSplitLayout) { _, isWide in
            if isWide { showingChatSidebarSheet = false }
        }
    }

    @ViewBuilder
    private var chatTab: some View {
        if layout.isWideSplitLayout {
            FridayMobileSplitShell(sidebarVisible: chatSidebarVisible) {
                MobileConversationSidebar(
                    store: store,
                    selectedID: activeConversationID,
                    startingNew: startingConversation,
                    isSheet: false,
                    select: openConversation,
                    createNew: newConversation,
                    dismiss: nil
                )
            } detail: {
                chatNavigationStack
            }
        } else {
            chatNavigationStack
                .sheet(isPresented: $showingChatSidebarSheet) {
                    NavigationStack {
                        MobileConversationSidebar(
                            store: store,
                            selectedID: activeConversationID,
                            startingNew: startingConversation,
                            isSheet: true,
                            select: openConversation,
                            createNew: newConversation,
                            dismiss: { showingChatSidebarSheet = false }
                        )
                        .navigationTitle(Text(friday: "对话"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(friday: "完成") { showingChatSidebarSheet = false }
                            }
                        }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
        }
    }

    private var chatNavigationStack: some View {
        NavigationStack {
            conversation()
                .fridayMobileHomeNavigation()
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        FridayMobileSidebarToggleButton(isOpen: layout.isWideSplitLayout ? chatSidebarVisible : showingChatSidebarSheet) {
                            if layout.isWideSplitLayout { chatSidebarVisible.toggle() }
                            else { showingChatSidebarSheet = true }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(friday: "新对话", systemImage: "square.and.pencil", action: newConversation)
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
