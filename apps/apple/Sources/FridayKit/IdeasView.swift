import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
import PhotosUI
import UniformTypeIdentifiers
#endif

struct InboxView: View {
    @Bindable var store: FridayStore
    let delegate: (Idea) -> Void
    @State private var selected: Idea?
    @State private var creating = false
    @State private var search = ""
    @State private var deleting: Idea?
    @State private var pullDistance: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @FridayPreference("friday.ideaDraft") private var legacyDraft = ""
    @FridayPreference("friday.noteDraft.new") private var newDraft = Data()
    #if os(macOS)
    @StateObject private var composer = NoteComposerWindow()
    #else
    @Namespace private var noteTransition
    @State private var mobileNotePresented = false
    @State private var mobileNoteSourceID = "new-note"
    @State private var sidebarVisible = true
    @Environment(\.fridayMobileLayout) private var mobileLayout
    #endif
    private var hasDraft: Bool { !newDraft.isEmpty || !legacyDraft.isEmpty }
    private var pullReady: Bool { pullDistance >= NotePullGesture.threshold }
    private var pullReveal: Double { min(104, pullDistance * 0.6) }
    private var motion: Animation? { reduceMotion || scenePhase != .active ? nil : FridayTheme.motion }
    private var filtered: [Idea] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.notes.filter { query.isEmpty || $0.displayTitle.localizedStandardContains(query) || $0.text.localizedStandardContains(query) }
    }

    var body: some View {
        Group {
            #if os(iOS)
            if mobileLayout.isWideSplitLayout {
                let activeNote: Idea? = creating ? nil : (selected.flatMap { id in store.notes.first { $0.id == id.id } } ?? filtered.first)
                FridayMobileSplitShell(sidebarVisible: sidebarVisible) {
                    MobileIdeasView(
                        store: store,
                        ideas: filtered,
                        search: $search,
                        hasDraft: hasDraft,
                        selectedID: activeNote?.id,
                        embeddedInSidebar: true,
                        transitionNamespace: noteTransition,
                        open: { idea in
                            creating = false
                            selected = idea
                            mobileNoteSourceID = idea.id
                        },
                        create: {
                            selected = nil
                            creating = true
                            mobileNoteSourceID = "new-note"
                        },
                        delete: { deleting = $0 }
                    )
                } detail: {
                    NavigationStack {
                        Group {
                            if creating || activeNote != nil {
                                IdeaDetailView(
                                    store: store,
                                    initial: creating ? nil : activeNote,
                                    hasDraft: hasDraft,
                                    newNoteAction: {
                                        selected = nil
                                        creating = true
                                    },
                                    delegate: { idea in
                                        creating = false
                                        delegate(idea)
                                    },
                                    close: {
                                        creating = false
                                        selected = nil
                                    }
                                )
                                .id(creating ? "new" : (activeNote?.id ?? "empty"))
                            } else {
                                EmptyPanel(
                                    icon: "scribble",
                                    title: "为下一个念头留个位置",
                                    subtitle: "记下今天，保存图片和链接，慢慢积累自己的资料。"
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { FridayChatBackgroundView(fallback: FridayTheme.canvas).ignoresSafeArea() }
                        .navigationTitle("")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                FridayMobileSidebarToggleButton(isOpen: sidebarVisible) {
                                    sidebarVisible.toggle()
                                }
                            }
                            if !mobileLayout.hasVerticalBar || (!creating && activeNote == nil) {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button(friday: hasDraft ? "继续草稿" : "新建笔记", systemImage: "square.and.pencil") {
                                        selected = nil
                                        creating = true
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                NavigationStack {
                    MobileIdeasView(store: store, ideas: filtered, search: $search, hasDraft: hasDraft,
                                    transitionNamespace: noteTransition, open: { idea in
                                        creating = false
                                        selected = idea
                                        mobileNoteSourceID = idea.id
                                        mobileNotePresented = true
                                    }, create: newNote, delete: { deleting = $0 })
                        .fridayMobilePageTitle("笔记")
                        .navigationDestination(isPresented: $mobileNotePresented) {
                            IdeaDetailView(store: store, initial: selected, delegate: { idea in
                                mobileNotePresented = false
                                creating = false
                                delegate(idea)
                            }, close: {
                                mobileNotePresented = false
                                creating = false
                            })
                            .id(selected?.id ?? "new")
                            .background { FridayChatBackgroundView(fallback: FridayTheme.canvas).ignoresSafeArea() }
                            .navigationTitle("")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar(.hidden, for: .tabBar)
                            .modifier(MobileIdeaZoomDestination(id: mobileNoteSourceID, namespace: noteTransition))
                        }
                }
            }
            #else
            if creating || selected != nil {
                IdeaDetailView(store: store, initial: selected, delegate: delegate, close: {
                    selected = nil
                    creating = false
                })
                .id(selected?.id ?? "new")
                .fridayPaneSurface(FridayTheme.surface)
                .padding([.horizontal, .bottom], FridayTheme.windowEdgeInset)
            } else {
                gallery
            }
            #endif
        }
        #if os(macOS)
        .onDisappear { composer.close() }
        #else
        .background { FridayChatBackgroundView(fallback: FridayTheme.canvas).ignoresSafeArea() }
        #endif
        .confirmationDialog(Text(friday: "删除这篇笔记？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(friday: "删除", role: .destructive) { if let idea = deleting { Task { _ = await store.deleteNote(idea); deleting = nil } } }
            Button(friday: "取消", role: .cancel) { deleting = nil }
        }
    }

    #if os(macOS)
    private var gallery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    HStack(spacing: 10) {
                        FridaySymbolImage(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                        TextField(friday: "搜索笔记", text: $search).textFieldStyle(.plain)
                        if !search.isEmpty {
                            Button { search = "" } label: { FridaySymbolImage(systemName: "xmark.circle.fill") }
                                .buttonStyle(FridaySymbolButtonStyle()).accessibilityLabel(Text(friday: "清除搜索"))
                        }
                    }
                    .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 40)
                    .fridayFloatingSurface()
                    Button(action: newNote) {
                        FridaySymbolLabel(friday: hasDraft ? "继续草稿" : "新建笔记", systemImage: "square.and.pencil")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 16))
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                    .fridayFloatingSurface()
                    .help(Text(fridayString: hasDraft ? "继续草稿" : "新建笔记"))
                    .contextMenu {
                        Button(friday: "在独立窗口中撰写笔记") { composer.show(store: store, delegate: delegate) }
                    }
                }
                LazyVStack(spacing: 12) {
                    ForEach(filtered) { idea in
                        Button { selected = idea } label: { IdeaCardView(store: store, idea: idea) }
                            .buttonStyle(FridaySymbolButtonStyle())
                            .accessibilityLabel(idea.displayTitle)
                            .accessibilityHint(Text(friday: "打开笔记，阅读或编辑内容"))
                            .contextMenu {
                                Button(friday: "打开笔记") { selected = idea }
                                Button(friday: "删除笔记", role: .destructive) { deleting = idea }
                            }
                    }
                }
                if filtered.isEmpty {
                    EmptyPanel(icon: search.isEmpty ? "scribble" : "magnifyingglass", title: search.isEmpty ? "为下一个念头留个位置" : "没有找到笔记", subtitle: search.isEmpty ? "记下今天，保存图片和链接，慢慢积累自己的资料。" : "试试标题或正文中的其他词。")
                        .frame(maxWidth: 420)
                        .fridayPaneSurface(FridayTheme.surface)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 36)
                }
            }
            .padding(.horizontal, FridayTheme.windowEdgeInset).padding(.bottom, 20)
            .frame(maxWidth: .infinity)
            .background(NotePullScrollGesture { distance in
                if distance == 0 { withAnimation(motion) { pullDistance = 0 } }
                else { pullDistance = distance }
            } create: {
                pullDistance = 0
                newNote()
            })
        }
        .offset(y: reduceMotion ? 0 : pullReveal)
        .overlay(alignment: .top) { pullHint }
        .clipped()
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pullDistance = 0 }
        }
        .onDisappear { pullDistance = 0 }
    }
    #endif

    private func newNote() {
        #if os(macOS)
        // Never edit the same new-note draft in two windows at once.
        if let window = composer.window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        selected = nil
        creating = true
        #else
        selected = nil
        creating = true
        mobileNoteSourceID = "new-note"
        if !mobileLayout.isWideSplitLayout {
            mobileNotePresented = true
        }
        #endif
    }

    #if os(macOS)
    private var pullHint: some View {
        VStack(spacing: 6) {
            FridaySymbolLabel(friday: pullReady
                              ? (hasDraft ? "松开继续草稿" : "松开新建笔记")
                              : (hasDraft ? "下拉继续草稿" : "下拉新建笔记"), systemImage: "square.and.pencil")
                .font(.callout.weight(.medium))
            if !reduceMotion {
                Capsule().fill(.primary.opacity(0.08)).frame(width: 96, height: 2)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.primary.opacity(pullReady ? 0.7 : 0.3))
                            .frame(width: 96 * min(1, pullDistance / NotePullGesture.threshold), height: 2)
                    }
            }
        }
        .foregroundStyle(pullReady ? .primary : .secondary)
        .frame(maxWidth: .infinity).frame(height: reduceMotion ? 44 : 64)
        .background(FridayTheme.canvas)
        .opacity(reduceMotion ? (pullDistance > 0 ? 1 : 0) : min(1, pullDistance / 64))
        .frame(height: reduceMotion ? (pullDistance > 0 ? 44 : 0) : pullReveal, alignment: .bottom)
        .clipped().allowsHitTesting(false).accessibilityHidden(pullDistance == 0)
    }
    #endif
}

#if os(macOS)
private struct IdeaCardView: View {
    @Bindable var store: FridayStore
    let idea: Idea
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(idea.displayTitle).font(.headline).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let image = idea.images?.first { IdeaImageView(store: store, image: image, thumbnail: true).allowsHitTesting(false) }
            if !idea.preview.isEmpty {
                Text(idea.preview).font(.callout).foregroundStyle(.secondary).lineSpacing(3).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 6) {
                if store.outbox.contains(where: { $0.id == idea.id }) {
                    FridaySymbolLabel(friday: "待同步", systemImage: "clock")
                } else { Text(noteDate(idea.createdAt, time: false)) }
                Spacer(minLength: 4)
                if let count = idea.images?.count, count > 0 {
                    FridaySymbolImage(systemName: "photo").accessibilityHidden(true)
                    Text("\(count)")
                }
                if idea.taskId != nil { FridaySymbolImage(systemName: FridaySymbols.chat).accessibilityLabel(Text(friday: "已交给 Friday")) }
            }.font(.caption).foregroundStyle(.tertiary)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(RoundedRectangle(cornerRadius: FridayTheme.cornerRadius))
        .fridayPaneSurface(FridayTheme.surface)
    }
}
#endif

private struct IdeaDraft: Codable, Equatable {
    var id: String
    var title: String
    var text: String
    var images: [IdeaImage]
    var createdAt: String
    var expectedUpdatedAt: String?
    var taskId: String?
    init(_ idea: Idea?) {
        id = idea?.id ?? UUID().uuidString; title = idea?.title ?? ""; text = idea?.text ?? ""
        images = idea?.images ?? []; createdAt = idea?.createdAt ?? ISO8601DateFormatter().string(from: Date())
        text = IdeaBodyDocument.includingLegacyImages(text, images: images)
        expectedUpdatedAt = idea.map { $0.updatedAt ?? $0.createdAt }; taskId = idea?.taskId
    }
}

struct IdeaDetailView: View {
    @Bindable var store: FridayStore
    let initial: Idea?
    let delegate: (Idea) -> Void
    let close: () -> Void
    let isFullScreen: Bool
    let fullScreenTransitioning: Bool
    let toggleFullScreen: (() -> Void)?
    #if os(iOS)
    let hasDraft: Bool
    let newNoteAction: (() -> Void)?
    @Environment(\.fridayMobileLayout) private var mobileLayout
    #endif
    @State private var draft: IdeaDraft
    @State private var baseline: IdeaDraft
    @State private var savedID: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var localError: String?
    @FocusState private var titleFocused: Bool
    #if os(iOS)
    @State private var imageInsertion = IdeaBodyImageInsertion()
    @State private var showPhotoPicker = false
    @State private var showImageImporter = false
    @State private var importingImages = false
    @State private var imageImportTask: Task<Void, Never>?
    @State private var showingNoteInfo = false
    #endif
    private var draftKey: String { "friday.noteDraft." + (initial?.id ?? "new") }
    private var current: Idea? { store.notes.first { $0.id == (savedID ?? initial?.id) } ?? initial }
    private var remoteNote: Idea? { (savedID ?? initial?.id).flatMap { id in store.ideas.first { $0.id == id } } }
    private var hasContent: Bool { !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty }
    private var hasChanges: Bool { draft.title != baseline.title || draft.text != baseline.text || draft.images != baseline.images }
    private var pending: Bool { store.outbox.contains { $0.id == current?.id } }
    private var syncError: String? { current.flatMap { store.noteSyncErrors[$0.id] } }
    private var conflicted: Bool {
        guard let id = current?.id, let version = store.outbox.first(where: { $0.id == id })?.expectedUpdatedAt,
              let remote = store.ideas.first(where: { $0.id == id }) else { return false }
        return version != (remote.updatedAt ?? remote.createdAt)
    }

    init(store: FridayStore, initial: Idea?, isFullScreen: Bool = false, fullScreenTransitioning: Bool = false,
         toggleFullScreen: (() -> Void)? = nil, hasDraft: Bool = false, newNoteAction: (() -> Void)? = nil,
         delegate: @escaping (Idea) -> Void, close: @escaping () -> Void) {
        self.store = store; self.initial = initial; self.delegate = delegate; self.close = close
        self.isFullScreen = isFullScreen; self.fullScreenTransitioning = fullScreenTransitioning
        self.toggleFullScreen = toggleFullScreen
        #if os(iOS)
        self.hasDraft = hasDraft; self.newNoteAction = newNoteAction
        #endif
        let key = "friday.noteDraft." + (initial?.id ?? "new")
        let recovered = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(IdeaDraft.self, from: $0) }
        var value = recovered ?? IdeaDraft(initial)
        if initial == nil, recovered == nil { value.text = UserDefaults.standard.string(forKey: "friday.ideaDraft") ?? "" }
        value.text = IdeaBodyDocument.includingLegacyImages(value.text, images: value.images)
        var original = IdeaDraft(initial)
        if initial == nil { original = value; original.title = ""; original.text = ""; original.images = [] }
        _draft = State(initialValue: value); _baseline = State(initialValue: original)
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            toolbar.padding(.horizontal, 24).padding(.vertical, 16)
            Divider().opacity(0.5)
            #endif
            #if os(iOS)
            if importingImages {
                Text(friday: "正在导入图片…").font(.caption).foregroundStyle(.secondary).padding(12)
            }
            #endif
            if conflicted {
                HStack {
                    Text(friday: "另一台设备已修改这篇笔记，你的版本已保留。").font(.caption)
                    Spacer()
                    Button(friday: "另存为新笔记") { _ = autosave(asNew: true, immediately: true) }.buttonStyle(FridayButtonStyle(compact: true))
                }.padding(14).background(.orange.opacity(0.08))
            }
            if let localError { Text(localError).font(.caption).foregroundStyle(.orange).padding(12).textSelection(.enabled) }
            if !conflicted, let syncError {
                HStack {
                    Text(fridayString: syncError).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    if pending && store.connected, let id = current?.id {
                        Spacer()
                        Button(friday: "重试同步") { store.scheduleNoteSync(immediately: true, noteID: id) }
                            .buttonStyle(FridayButtonStyle(compact: true))
                    }
                }.padding(12)
            }
            editor
        }
        #if os(iOS)
        // On iPhone Duo vertical-rail layouts, move note actions into the trailing rail to keep
        // the full editor height clear; otherwise dock them above the keyboard / bottom edge.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !mobileLayout.hasVerticalBar {
                mobileToolbar
            }
        }
        .toolbar {
            if mobileLayout.hasVerticalBar {
                if let newNoteAction {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(friday: hasDraft ? "继续草稿" : "新建笔记", systemImage: "square.and.pencil", action: newNoteAction)
                    }
                    if #available(iOS 26.0, *) {
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button { titleFocused = false; showPhotoPicker = true } label: {
                            FridaySymbolLabel(friday: "照片图库", systemImage: "photo")
                        }
                        Button { titleFocused = false; showImageImporter = true } label: {
                            FridaySymbolLabel(friday: "选择文件", systemImage: "folder")
                        }
                    } label: {
                        FridaySymbolImage(systemName: "photo.on.rectangle")
                    } primaryAction: {
                        titleFocused = false
                        showPhotoPicker = true
                    }
                    .accessibilityLabel(Text(friday: "添加图片"))
                    .disabled(importingImages)

                    Button(action: delegateCurrentNote) {
                        FridaySymbolImage(systemName: current?.taskId == nil ? "arrow.up.right" : FridaySymbols.chat)
                    }
                    .accessibilityLabel(Text(fridayString: current?.taskId == nil ? "交给 Friday" : "打开对话"))
                    .disabled(!canDelegateNote)

                    Button { showingNoteInfo = true } label: {
                        FridaySymbolImage(systemName: "info.circle")
                    }
                    .accessibilityLabel(Text(friday: "笔记信息"))
                    .accessibilityValue(Text(fridayString: noteSyncDescription))
                }
            }
        }
        .sheet(isPresented: $showingNoteInfo) { mobileNoteInfo }
        #endif
        .onAppear {
            applyRemoteUpdate(remoteNote)
            _ = autosave()
            if initial == nil { titleFocused = true }
        }
        .onChange(of: remoteNote) { _, remote in applyRemoteUpdate(remote) }
        .onChange(of: pending) { _, isPending in if !isPending { applyRemoteUpdate(remoteNote) } }
        .onDisappear { _ = autosave(immediately: true) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { _ = autosave(immediately: true) }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            _ = autosave(immediately: true)
        }
        #else
        .background {
            MobileNotePhotoPicker(isPresented: $showPhotoPicker) { items in
                importImages(count: items.count) { index in
                    try await MobileNotePhotoPicker.load(items[index])
                }
            }
            .frame(width: 0, height: 0)
        }
        .fileImporter(isPresented: $showImageImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                importImages(count: urls.count) { index in
                    let input = try await Task.detached(priority: .userInitiated) { try TaskAttachmentImport.read(urls[index]) }.value
                    return (input.data, input.name)
                }
            case .failure(let error): localError = error.localizedDescription
            }
        }
        .onDisappear { imageImportTask?.cancel() }
        #endif
    }

    #if os(macOS)
    private var toolbar: some View {
        HStack(spacing: 12) {
            if toggleFullScreen != nil {
                Text(friday: "新建笔记").font(.headline)
            } else {
                Button { _ = autosave(immediately: true); close() } label: { FridaySymbolLabel(friday: "所有笔记", systemImage: "chevron.left") }
                    .buttonStyle(FridayButtonStyle(compact: true))
            }
            Spacer()
            if let current {
                Button(action: delegateCurrentNote) {
                    FridaySymbolLabel(friday: current.taskId == nil ? "交给 Friday" : "打开对话", systemImage: current.taskId == nil ? "arrow.up.right" : FridaySymbols.chat)
                }
                    .buttonStyle(FridayButtonStyle(compact: true)).disabled(pending || (!store.connected && current.taskId == nil) || store.delegatingIdeas.contains(current.id))
            }
            if toggleFullScreen != nil && (hasChanges || pending) {
                Text(friday: "已保存在本机，待同步")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let toggleFullScreen {
                Button(action: toggleFullScreen) {
                    FridaySymbolImage(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 16)).frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(FridaySymbolButtonStyle())
                    .help(Text(fridayString: isFullScreen ? "退出全屏" : "全屏编辑"))
                    .accessibilityLabel(Text(fridayString: isFullScreen ? "退出全屏" : "全屏编辑"))
                    .disabled(fullScreenTransitioning)
                Button { _ = autosave(immediately: true); close() } label: {
                    FridaySymbolImage(systemName: "xmark")
                        .font(.system(size: 16)).frame(width: 32, height: 32).contentShape(Rectangle())
                }.buttonStyle(FridaySymbolButtonStyle())
                    .help(Text(friday: "关闭笔记"))
                    .accessibilityLabel(Text(friday: "关闭笔记"))
            }
        }
    }
    #endif

    private func delegateCurrentNote() {
        Task {
            guard autosave(immediately: true) else { return }
            guard let id = current?.id else { return }
            await store.flushOutbox(noteID: id)
            if let note = current, !store.outbox.contains(where: { $0.id == note.id }) { delegate(note) }
        }
    }

    #if os(iOS)
    private var canDelegateNote: Bool {
        guard let current else { return false }
        return !pending && (store.connected || current.taskId != nil) && !store.delegatingIdeas.contains(current.id)
    }
    private var noteSyncDescription: String {
        if hasChanges || current == nil { return "尚未保存" }
        return pending ? "已保存在本机，待同步" : "已同步"
    }

    private var mobileToolbar: some View {
        HStack(spacing: 0) {
            Button { titleFocused = false; showPhotoPicker = true } label: {
                mobileToolbarIcon("photo.on.rectangle", enabled: !importingImages)
            }
                .buttonStyle(FridaySymbolButtonStyle())
                .accessibilityLabel(Text(friday: "添加图片"))
                .contextMenu {
                    Button { titleFocused = false; showImageImporter = true } label: {
                        FridaySymbolLabel(friday: "选择文件", systemImage: "folder")
                    }
                    .disabled(importingImages)
                }
                .disabled(importingImages)

            Button(action: delegateCurrentNote) {
                mobileToolbarIcon(current?.taskId == nil ? "arrow.up.right" : FridaySymbols.chat, enabled: canDelegateNote)
            }
            .buttonStyle(FridaySymbolButtonStyle())
            .accessibilityLabel(Text(fridayString: current?.taskId == nil ? "交给 Friday" : "打开对话"))
            .disabled(!canDelegateNote)

            Button { showingNoteInfo = true } label: { mobileToolbarIcon("info.circle") }
                .buttonStyle(FridaySymbolButtonStyle())
                .accessibilityLabel(Text(friday: "笔记信息"))
                .accessibilityValue(Text(fridayString: noteSyncDescription))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .modifier(FridayMobileDockSurface())
        .frame(maxWidth: 480)
        .padding(.horizontal, 28).padding(.top, 6).padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }

    private func mobileToolbarIcon(_ symbol: String, enabled: Bool = true) -> some View {
        FridaySymbolImage(systemName: symbol)
            .font(.system(size: 22, weight: .regular))
            .frame(maxWidth: .infinity).frame(height: 44)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.35)
    }

    private var mobileNoteInfo: some View {
        NavigationStack {
            Form {
                LabeledContent {
                    Text(noteDate(draft.createdAt, time: true))
                } label: { Text(friday: "创建时间") }
                if let modified = current?.updatedAt {
                    LabeledContent {
                        Text(noteDate(modified, time: true))
                    } label: { Text(friday: "修改时间") }
                }
                LabeledContent {
                    Text(fridayString: noteSyncDescription)
                        .foregroundStyle(.secondary)
                } label: { Text(friday: "同步状态") }
                if let syncError { Text(fridayString: syncError).foregroundStyle(.orange) }
                if pending && !conflicted && store.connected, let id = current?.id {
                    Button(friday: "重试同步") { store.scheduleNoteSync(immediately: true, noteID: id) }
                }
            }
            .navigationTitle(Text(friday: "笔记信息"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(friday: "完成") { showingNoteInfo = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #endif

    private var editorSpacing: CGFloat {
        #if os(iOS)
        10
        #else
        16
        #endif
    }
    private var titleFont: Font {
        #if os(iOS)
        .title2.weight(.semibold)
        #else
        toggleFullScreen == nil ? .title2.weight(.semibold) : .largeTitle.weight(.semibold)
        #endif
    }
    private var editorInsets: EdgeInsets {
        #if os(iOS)
        EdgeInsets(top: 12, leading: 24, bottom: 8, trailing: 24)
        #else
        let inset: CGFloat = toggleFullScreen == nil ? 20 : 28
        return EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
        #endif
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: editorSpacing) {
            TextField(friday: "标题", text: draftBinding(\.title), axis: .vertical).textFieldStyle(.plain).font(titleFont)
                .accessibilityLabel(Text(friday: "笔记标题"))
                .focused($titleFocused)
            #if os(macOS)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(friday: "创建时间").foregroundStyle(.tertiary)
                    Text(noteDate(draft.createdAt, time: true)).foregroundStyle(.secondary)
                }
                if let modified = current?.updatedAt, modified != draft.createdAt {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(friday: "修改时间").foregroundStyle(.tertiary)
                        Text(noteDate(modified, time: true)).foregroundStyle(.secondary)
                    }
                }
                if pending { FridaySymbolLabel(friday: "待同步", systemImage: "clock").foregroundStyle(.secondary) }
            }.font(.caption)
            #endif
            Divider()
            bodyEditor
                .frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel(Text(friday: "笔记正文"))
                .overlay(alignment: .topLeading) {
                    if draft.text.isEmpty { Text(friday: "记下一个念头，或写写今天发生的事……").foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) }
                }
        }
        .padding(editorInsets).frame(maxWidth: 840).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bodyEditor: IdeaBodyEditor {
        var editor = IdeaBodyEditor(text: draft.text, images: draft.images, imageData: { try await store.imageData($0) }, onChange: { text, images in
            draft.text = text; draft.images = images; localError = nil
            _ = autosave()
        }, onError: { localError = $0 })
        #if os(iOS)
        editor.imageInsertion = imageInsertion
        #endif
        return editor
    }

    #if os(iOS)
    private func importImages(count: Int, load: @escaping (Int) async throws -> (Data, String)) {
        guard !importingImages, count > 0 else { return }
        importingImages = true
        localError = nil
        imageImportTask = Task { @MainActor in
            defer { importingImages = false; imageImportTask = nil }
            var failure: String?
            for index in 0..<count {
                do {
                    try Task.checkCancellation()
                    let (data, name) = try await load(index)
                    try Task.checkCancellation()
                    let image = try IdeaImageCache.importImage(data, name: name)
                    try imageInsertion.insert([image])
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = failure ?? error.localizedDescription
                }
            }
            if let failure { localError = failure }
        }
    }
    #endif

    private func persistDraft() {
        guard hasChanges else { UserDefaults.standard.removeObject(forKey: draftKey); return }
        UserDefaults.standard.set(try? JSONEncoder().encode(draft), forKey: draftKey)
    }
    private func draftBinding(_ keyPath: WritableKeyPath<IdeaDraft, String>) -> Binding<String> {
        Binding(get: { draft[keyPath: keyPath] }, set: { value in
            draft[keyPath: keyPath] = value
            _ = autosave()
        })
    }
    @discardableResult private func autosave(asNew: Bool = false, immediately: Bool = false) -> Bool {
        guard asNew || hasChanges else {
            if immediately, let id = current?.id { store.scheduleNoteSync(immediately: true, noteID: id) }
            return true
        }
        guard hasContent else { persistDraft(); return false }
        let submitted = draft
        let id = asNew ? UUID().uuidString : submitted.id
        let createdAt = asNew ? ISO8601DateFormatter().string(from: Date()) : submitted.createdAt
        var version = submitted.expectedUpdatedAt
        if let remote = store.ideas.first(where: { $0.id == id }) {
            let acknowledged = IdeaDraft(remote)
            // A previous offline save can finish syncing while this editor stays open.
            // Advance only if the host still contains the content we last saved.
            let acknowledgedImages = NoteSyncState.normalizedImages(acknowledged.images)
            let baselineImages = NoteSyncState.normalizedImages(baseline.images)
            if acknowledged.title == baseline.title.trimmingCharacters(in: .whitespacesAndNewlines)
                && acknowledged.text == baseline.text.trimmingCharacters(in: .whitespacesAndNewlines)
                && acknowledgedImages.count == baselineImages.count
                && zip(acknowledgedImages, baselineImages).allSatisfy({ $0.id == $1.id && $0.name == $1.name }) {
                version = remote.updatedAt ?? remote.createdAt
            }
        }
        guard store.enqueueNote(id: id, title: submitted.title, text: submitted.text, images: submitted.images, createdAt: createdAt, expectedUpdatedAt: asNew ? nil : version, taskId: asNew ? nil : submitted.taskId) else {
            localError = store.error
            persistDraft()
            return false
        }
        if asNew { store.outbox.removeAll { $0.id == submitted.id }; store.persistPendingNotes() }
        savedID = id
        draft.id = id; draft.createdAt = createdAt
        draft.expectedUpdatedAt = asNew ? nil : version; draft.taskId = asNew ? nil : submitted.taskId
        baseline = draft
        persistDraft()
        if initial == nil { UserDefaults.standard.removeObject(forKey: "friday.ideaDraft") }
        store.scheduleNoteSync(immediately: immediately, noteID: id)
        return true
    }

    private func applyRemoteUpdate(_ remote: Idea?) {
        guard let remote else { return }
        let normalizedRemote = Idea(
            id: remote.id,
            text: IdeaBodyDocument.includingLegacyImages(remote.text, images: remote.images ?? []),
            createdAt: remote.createdAt,
            taskId: remote.taskId,
            title: remote.title,
            updatedAt: remote.updatedAt,
            images: remote.images
        )
        let localNote = Idea(
            id: draft.id,
            text: draft.text,
            createdAt: draft.createdAt,
            taskId: draft.taskId,
            title: draft.title,
            updatedAt: draft.expectedUpdatedAt,
            images: draft.images
        )
        switch NoteSyncState.remoteUpdateAction(
            remote: normalizedRemote,
            localVersion: draft.expectedUpdatedAt,
            localNote: localNote,
            hasLocalChanges: hasChanges,
            isPending: pending
        ) {
        case .ignore:
            return
        case .advanceMetadata:
            let version = remote.updatedAt ?? remote.createdAt
            draft.expectedUpdatedAt = version
            draft.taskId = remote.taskId
            baseline.expectedUpdatedAt = version
            baseline.taskId = remote.taskId
        case .replaceContent:
            let updated = IdeaDraft(remote)
            draft = updated
            baseline = updated
            UserDefaults.standard.removeObject(forKey: draftKey)
        }
    }
}

private func noteDate(_ value: String, time: Bool) -> String {
    let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return value.isEmpty ? "—" : value }
    let language = FridayLanguage(rawValue: UserDefaults.standard.string(forKey: FridayPreferenceKeys.language) ?? "") ?? .chinese
    return date.formatted(Date.FormatStyle(date: .abbreviated, time: time ? .shortened : .omitted).locale(language.locale))
}
