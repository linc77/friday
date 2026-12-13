import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#else
import UIKit
#endif

struct ConversationDetailView: View {
    @ReadingPreferences private var reading: ReadingStyle
    @Bindable var store: FridayStore
    #if os(iOS)
    let voiceRecorder: MobileVoiceRecorder
    #endif

    @FridayPreference("friday.chatDraft") private var message = ""
    @State private var images: [IdeaImage] = []
    #if os(macOS)
    @State private var requestId = UUID().uuidString
    @State private var sending = false
    @State private var sendError: String?
    #else
    private var sending: Bool { store.mobileDelivery.isSending }
    #endif
    @State private var startingNewTopic = false
    @State private var switchingWorkspace = false
    @State private var showActivePiDrawer = false
    @State private var followingEnd = true
    @State private var scrollRequest = 0
    @FocusState private var composerFocused: Bool
    @Environment(\.locale) private var locale
    #if os(iOS)
    @Environment(\.fridayMobileLayout) private var mobileLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var composerCollapsed = false
    @State private var composerFocusTrigger = 0
    #endif

    private var task: WorkItem? { store.mainConversation }
    private var delegatedTasks: [WorkItem] { store.mainDelegatedPiTasks }
    private var activePiTasks: [WorkItem] {
        delegatedTasks.filter { $0.active || !$0.pendingApprovals.isEmpty }
    }
    private var linkedProject: Project? {
        guard let pid = task?.projectId else { return nil }
        return store.projects.first { $0.id == pid }
    }
    private var canSend: Bool {
        guard store.connected, !sending else { return false }
        return !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }
    private var canStartNewTopic: Bool {
        guard store.connected, !startingNewTopic, let task, !task.active else { return false }
        return !displayMessages(task).isEmpty
    }

    var body: some View {
        conversationBody
            .task(id: task?.updatedAt) {
                if let task, task.unread == true {
                    await store.updateTask(task.id, changes: ["read": true])
                }
            }
            .onChange(of: activePiTasks.isEmpty) { _, isEmpty in
                if isEmpty { showActivePiDrawer = false }
            }
    }

    @ViewBuilder
    private var conversationBody: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            header
            Divider().opacity(0.45)
            if !activePiTasks.isEmpty {
                activePiBanner
                Divider().opacity(0.35)
            }
            transcriptArea()
            macComposer
        }
        .background { FridayChatBackgroundView().ignoresSafeArea() }
        #else
        GeometryReader { geometry in
            let topInset = mobileLayout.usesTopSafeAreaFade ? geometry.safeAreaInsets.top : 0
            transcriptArea(topInset: topInset)
                .ignoresSafeArea(.container, edges: mobileLayout.usesTopSafeAreaFade ? .top : [])
                .modifier(FridayHiddenTopScrollEdge())
                .modifier(FridayMobileTopFade(inset: topInset))
        }
        .background { FridayChatBackgroundView().ignoresSafeArea() }
        .fridayMobileBottomBar {
            FridayMobileComposerDock(
                notice: store.error,
                hideSurface: voiceRecorder.isRecording,
                collapsed: $composerCollapsed,
                compactPlaceholder: "Friday",
                onExpandTap: {
                    if task?.active != true { composerFocusTrigger += 1 }
                }
            ) {
                FridayMobileComposer(
                    message: $message,
                    placeholder: "点击输入或按住说话…",
                    sending: sending,
                    disabled: !canSend,
                    isBusy: task?.active == true,
                    focusTrigger: composerFocusTrigger,
                    voiceRecorder: voiceRecorder,
                    onVoiceSend: { spoken in sendMobile(text: spoken, clearDraft: false) },
                    onStop: { if let task { Task { await store.cancelTask(task.id) } } },
                    send: { sendMobile(text: message, clearDraft: true) }
                )
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: voiceRecorder.isRecording)
        .task(id: locale.identifier) {
            voiceRecorder.warmUp(locale: locale)
        }
        .alert(
            Text(friday: "无法使用语音输入"),
            isPresented: Binding(
                get: { voiceRecorder.permissionAlertMessage != nil },
                set: { if !$0 { voiceRecorder.permissionAlertMessage = nil } }
            )
        ) {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text(friday: "前往设置")
            }
            Button(role: .cancel) {
                voiceRecorder.permissionAlertMessage = nil
            } label: {
                Text(friday: "好")
            }
        } message: {
            Text(fridayString: voiceRecorder.permissionAlertMessage ?? "")
        }
        #endif
    }

    #if os(macOS)
    private var header: some View {
        HStack(spacing: 10) {
            Text("Friday")
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)

            if !store.projects.isEmpty {
                Menu {
                    Button {
                        switchWorkspace(nil)
                    } label: {
                        if linkedProject == nil {
                            FridaySymbolLabel(friday: "个人 Workspace", systemImage: "checkmark")
                        } else {
                            Text(friday: "个人 Workspace")
                        }
                    }
                    Divider()
                    ForEach(store.projects) { project in
                        Button {
                            switchWorkspace(project.id)
                        } label: {
                            if linkedProject?.id == project.id {
                                FridaySymbolLabel(project.name, systemImage: "checkmark")
                            } else {
                                Text(verbatim: project.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        FridaySymbolImage(systemName: "folder")
                            .font(.system(size: 11))
                        Group {
                            if let project = linkedProject {
                                Text(verbatim: project.name)
                            } else {
                                Text(friday: "个人 Workspace")
                            }
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    }
                    .foregroundStyle(FridayTheme.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.primary.opacity(0.05), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .fridayInteractiveCursor()
                .disabled(!store.connected || switchingWorkspace)
                .help(Text(friday: "切换当前 Workspace"))
            }

            Spacer(minLength: 8)

            Button {
                startingNewTopic = true
                Task {
                    _ = await store.startNewTopic()
                    startingNewTopic = false
                }
            } label: {
                FridaySymbolLabel(friday: "新话题", systemImage: "plus.bubble")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(FridayButtonStyle(compact: true))
            .disabled(!canStartNewTopic)
            .help(Text(friday: "开启新话题（保留上方聊天记录，重置模型上下文）"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var activePiBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { showActivePiDrawer.toggle() } label: {
                    HStack(spacing: 7) {
                        FridaySymbolImage(systemName: showActivePiDrawer ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10))
                        FridaySymbolImage(systemName: "terminal")
                            .font(.system(size: 12))
                            .foregroundStyle(FridayTheme.accent)
                        Text(friday: "Pi 后台执行中（\(activePiTasks.count)）")
                            .font(.caption.weight(.medium))
                    }
                }
                .buttonStyle(FridaySymbolButtonStyle())
                Spacer()
                ProgressView().controlSize(.mini)
            }
            if showActivePiDrawer {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(activePiTasks) { child in
                        PiDelegationCard(store: store, task: child)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.025))
    }
    #endif

    private func transcriptArea(topInset: CGFloat = 0) -> some View {
        let confirmed = task.map(displayMessages) ?? []
        #if os(iOS)
        let messages = confirmed + store.mobileDelivery.entries.map(\.message)
        #else
        let messages = confirmed
        #endif
        let statusMode = conversationStatus(messages: confirmed)
        let conversationError = sending ? nil : task?.conversationError
        let rows = ChatMessageTimestamp.annotate(messages, fallbackFirstAt: task?.createdAt, locale: locale)
        let scrollSignature = "\(messages.count):\(messages.last?.text.count ?? 0):\(delegatedTasks.count):\(delegatedTasks.last?.events.count ?? 0):\(task?.pendingApprovals.count ?? 0):\(statusMode != nil):\(conversationError ?? ""):\(task?.status == "needs_project")"
        return ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty && delegatedTasks.isEmpty {
                            PageHeading(title: "想到什么，直接说。", subtitle: "一个想法，一件想推进的事。")
                                .padding(.top, 36)
                        } else {
                            ForEach(rows) { row in
                                VStack(alignment: .leading, spacing: 14) {
                                    if let timestamp = row.timestampLabel {
                                        Text(verbatim: timestamp)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(FridayTheme.secondaryText.opacity(0.9))
                                            .frame(maxWidth: .infinity)
                                            .padding(.top, 4)
                                            .padding(.bottom, 2)
                                    }
                                    MessageBubbleView(store: store, message: row.message, workspacePath: task?.cwd ?? "")
                                    #if os(iOS)
                                    if let entry = store.mobileDelivery.entries.first(where: { $0.message.id == row.id }) {
                                        deliveryStatus(entry)
                                    }
                                    #endif
                                }
                            }

                            if !delegatedTasks.isEmpty {
                                ForEach(delegatedTasks.suffix(6)) { child in
                                    PiDelegationCard(store: store, task: child)
                                }
                            }
                        }

                        if let task, task.status == "needs_project" {
                            WorkspaceChoice(store: store, task: task)
                        }

                        if let task {
                            ForEach(task.pendingApprovals) { approval in
                                ApprovalCardView(store: store, taskId: task.id, approval: approval)
                            }

                            if let conversationError {
                                HStack(alignment: .top, spacing: 8) {
                                    FridaySymbolImage(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    Text(fridayString: conversationError)
                                        .font(.callout)
                                        .foregroundStyle(.orange)
                                        .textSelection(.enabled)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }

                        if let statusMode {
                            AssistantStatusBubbleView(mode: statusMode)
                        }
                        Color.clear.frame(height: 1).id("conversation-bottom")
                    }
                    #if os(iOS)
                    .padding(.horizontal, 10)
                    #else
                    .padding(.horizontal, 24)
                    #endif
                    .padding(.top, topInset + 20)
                    .padding(.bottom, 24)
                    .frame(maxWidth: reading.contentWidth)
                    .frame(maxWidth: .infinity)
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.interactively)
                .fridayMobileScrollCollapse(
                    collapsed: $composerCollapsed,
                    enabled: canCollapseComposer(task)
                )
                #endif
                .onChange(of: scrollSignature) { _, _ in
                    if followingEnd {
                        #if os(iOS)
                        // Avoid competing animated offsets as lazy rows resolve their heights.
                        proxy.scrollTo("conversation-bottom", anchor: .bottom)
                        #else
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("conversation-bottom", anchor: .bottom)
                        }
                        #endif
                    }
                }
                .onChange(of: scrollRequest) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("conversation-bottom", anchor: .bottom)
                    }
                }
                .onAppear {
                    proxy.scrollTo("conversation-bottom", anchor: .bottom)
                }

                if !followingEnd {
                    Button {
                        followingEnd = true
                        scrollRequest += 1
                    } label: {
                        FridaySymbolLabel(friday: "回到底部", systemImage: "arrow.down")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                    .padding(.bottom, 12)
                }
            }
        }
    }

    #if os(macOS)
    private var macComposer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sendError {
                Text(fridayString: sendError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 10) {
                if !images.isEmpty {
                    TaskImageRail(store: store, images: images, remove: { imageId in
                        images.removeAll { $0.id == imageId }
                    }, disabled: sending)
                }
                ZStack(alignment: .topLeading) {
                    if message.isEmpty {
                        Text(fridayString: task == nil ? "告诉 Friday 你想做什么…（Enter 发送，Shift+Enter 换行）" : "继续告诉 Friday…（Enter 发送，Shift+Enter 换行）")
                            .font(reading.bodyFont)
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .padding(.top, 6)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $message)
                        .font(reading.bodyFont)
                        .frame(minHeight: 54, maxHeight: 160)
                        .fixedSize(horizontal: false, vertical: true)
                        .scrollContentBackground(.hidden)
                        .focused($composerFocused)
                        .onChatSubmit { send() }
                }
                HStack(spacing: 10) {
                    Button { pickImages() } label: {
                        FridaySymbolImage(systemName: "photo")
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(FridaySymbolButtonStyle())
                    .disabled(sending)
                    .help(Text(friday: "添加图片"))

                    Spacer(minLength: 0)

                    if let task, task.active {
                        Button {
                            Task { await store.cancelTask(task.id) }
                        } label: {
                            FridaySymbolLabel(friday: "停止", systemImage: "stop.fill")
                        }
                        .buttonStyle(FridayButtonStyle(compact: true))
                    }

                    if sending { ProgressView().controlSize(.small) }
                    Button {
                        send()
                    } label: {
                        FridaySymbolLabel(friday: "发送", systemImage: "arrow.up")
                    }
                    .buttonStyle(FridayButtonStyle(prominent: true, compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                }
            }
            .padding(14)
            .fridayCard(highlighted: composerFocused)
        }
        .frame(maxWidth: reading.contentWidth)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .onAppear { composerFocused = true }
        .onChange(of: message) { _, _ in
            if !sending { requestId = UUID().uuidString; sendError = nil }
        }
    }

    private func switchWorkspace(_ projectId: String?) {
        switchingWorkspace = true
        Task {
            _ = await store.setMainWorkspace(projectId)
            switchingWorkspace = false
        }
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task {
            for url in urls {
                do {
                    let input = try await Task.detached(priority: .userInitiated) { try TaskAttachmentImport.read(url) }.value
                    guard input.isImage else { continue }
                    let image = try IdeaImageCache.importImage(input.data, name: input.name)
                    if !images.contains(where: { $0.id == image.id }) { images.append(image) }
                } catch {
                    sendError = error.localizedDescription
                }
            }
        }
    }

    private func send() {
        guard canSend else { return }
        let text = message
        let attached = images
        let reqId = requestId
        sending = true
        sendError = nil
        followingEnd = true
        Task {
            do {
                _ = try await store.sendMainMessage(text: text, requestId: reqId, images: attached)
                if message == text { message = "" }
                images = []
                requestId = UUID().uuidString
                scrollRequest += 1
            } catch {
                sendError = error.localizedDescription
            }
            sending = false
        }
    }

    #else
    private func sendMobile(text: String, clearDraft: Bool) {
        guard store.connected, task?.active != true,
              let outgoing = store.mobileDelivery.begin(text: text) else { return }
        if clearDraft { message = "" }
        followingEnd = true
        composerCollapsed = false
        store.sendMobileMessage(outgoing)
    }

    @ViewBuilder
    private func deliveryStatus(_ entry: MobileChatDelivery.Entry) -> some View {
        if entry.status == .waitingForSync {
            Text(friday: "等待同步")
                .font(.caption)
                .foregroundStyle(FridayTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else if case .failed(let reason) = entry.status {
            VStack(alignment: .trailing, spacing: 4) {
                Text(fridayString: reason).foregroundStyle(.orange)
                HStack(spacing: 16) {
                    Button(friday: "关闭") { store.mobileDelivery.dismissFailure(id: entry.message.id) }
                    Button(friday: "重试发送") {
                        guard let outgoing = store.mobileDelivery.retry(id: entry.message.id) else { return }
                        store.sendMobileMessage(outgoing)
                    }
                    .disabled(!store.connected || sending || task?.active == true)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func canCollapseComposer(_ task: WorkItem?) -> Bool {
        task?.active != true
            && !sending
            && !voiceRecorder.isRecording
            && store.error == nil
            && message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    #endif

    private func displayMessages(_ task: WorkItem) -> [ChatMessage] {
        let rawMessages: [ChatMessage]
        if let messages = task.messages, !messages.isEmpty {
            rawMessages = messages
        } else {
            var fallback: [ChatMessage] = []
            if !task.prompt.isEmpty {
                fallback.append(ChatMessage(id: "prompt-\(task.id)", role: "user", text: task.prompt, at: task.createdAt))
            }
            if !task.result.isEmpty {
                fallback.append(ChatMessage(id: "result-\(task.id)", role: "assistant", text: task.result, at: task.updatedAt))
            }
            rawMessages = fallback
        }
        return rawMessages.filter { message in
            if message.role == "divider" { return true }
            if message.role == "user" {
                return !message.text.isEmpty || !(message.images?.isEmpty ?? true)
            }
            return !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func conversationStatus(messages: [ChatMessage]) -> AssistantStatusMode? {
        #if os(iOS)
        if let label = store.mobileDelivery.progressLabel { return .status(label) }
        #endif
        guard let task, task.active, task.pendingApprovals.isEmpty else { return nil }
        if task.assistantActivity?.phase == "compacting" { return .status("正在压缩上下文") }
        if let last = messages.last, last.role == "assistant" {
            // While the assistant bubble itself is actively streaming text, avoid a duplicate status bubble.
            if last.streaming == true, !last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
            // After an interim reply bubble, show the typing dots while work continues.
            return .typingDots
        }
        return .status(activityLabel(task))
    }

    private func activityLabel(_ task: WorkItem) -> String {
        if task.status == "waiting" { return "等你确认" }
        guard let activity = task.assistantActivity else { return "努力工作中" }
        switch activity.phase {
        case "tools", "preparingTool": return "信息收集中"
        case "thinking", "preparing": return "努力工作中"
        case "responding": return "努力工作中"
        case "retrying": return "稍等一下"
        default: return "努力工作中"
        }
    }
}

private enum AssistantStatusMode: Equatable {
    case status(String)
    case typingDots
}

private struct AssistantStatusBubbleView: View {
    let mode: AssistantStatusMode
    @FridayPreference(FridayPreferenceKeys.chatBackground) private var chatBackground: FridayChatBackground = .morningMist
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private var isDark: Bool {
        switch FridayPalette.shared.appearance {
        case .light: false
        case .dark, .midnight: true
        case .system: colorScheme == .dark
        }
    }

    private var bubbleFill: Color {
        if chatBackground.hasWallpaper {
            if isDark {
                return FridayTheme.isMidnight
                    ? FridayTheme.color(0x252731).opacity(0.92)
                    : Color(white: 0.16).opacity(0.92)
            }
            return Color.white.opacity(0.92)
        }
        return FridayTheme.conversationAssistantBackground
    }

    private var bubbleBorder: Color {
        if isDark {
            return Color.white.opacity(chatBackground.hasWallpaper ? 0.09 : 0.06)
        }
        return chatBackground.hasWallpaper
            ? Color.white.opacity(0.75)
            : Color.black.opacity(0.05)
    }

    private var bubbleShadow: Color {
        chatBackground.hasWallpaper && !isDark ? Color.black.opacity(0.045) : .clear
    }

    var body: some View {
        Group {
            switch mode {
            case .status(let label):
                HStack(spacing: 6) {
                    FridaySymbolImage(systemName: "sparkles")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(FridayTheme.secondaryText.opacity(pulse ? 0.95 : 0.45))
                    Text(fridayString: label)
                        .font(.subheadline)
                        .foregroundStyle(FridayTheme.secondaryText)
                }
                .padding(.leading, 18)
                .padding(.trailing, 14)
                .padding(.vertical, 9)
            case .typingDots:
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(FridayTheme.secondaryText.opacity(dotOpacity(for: index)))
                            .frame(width: 6, height: 6)
                            .scaleEffect(dotScale(for: index))
                            .animation(
                                reduceMotion
                                    ? nil
                                    : .easeInOut(duration: 0.6)
                                        .repeatForever(autoreverses: true)
                                        .delay(Double(index) * 0.16),
                                value: pulse
                            )
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, 14)
                .padding(.vertical, 12)
            }
        }
        .background(bubbleFill, in: ChatBubbleShape(isUser: false))
        .overlay {
            ChatBubbleShape(isUser: false)
                .stroke(bubbleBorder, lineWidth: 0.5)
        }
        .shadow(color: bubbleShadow, radius: 6, y: 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }

    private func dotOpacity(for index: Int) -> Double {
        if reduceMotion { return 0.55 }
        return pulse ? 0.85 : 0.3
    }

    private func dotScale(for index: Int) -> CGFloat {
        if reduceMotion { return 1 }
        return pulse ? 1.05 : 0.78
    }
}

private struct TimestampedMessage: Identifiable {
    let message: ChatMessage
    let timestampLabel: String?
    var id: String { message.id }
}

private enum ChatMessageTimestamp {
    static let groupGapSeconds: TimeInterval = 5 * 60

    static func annotate(_ messages: [ChatMessage], fallbackFirstAt: String?, locale: Locale) -> [TimestampedMessage] {
        let now = Date()
        let calendar = Calendar.current
        var lastShownDate: Date?
        return messages.enumerated().map { index, message in
            if message.role == "divider" {
                lastShownDate = nil
                return TimestampedMessage(message: message, timestampLabel: nil)
            }
            let date = resolvedDate(for: message)
                ?? (index == 0 ? fallbackFirstAt.flatMap(parseISO) : nil)
            var label: String?
            if let date {
                let shouldShow: Bool
                if let previous = lastShownDate {
                    let crossedDay = !calendar.isDate(previous, inSameDayAs: date)
                    let exceededGap = abs(date.timeIntervalSince(previous)) >= groupGapSeconds
                    shouldShow = crossedDay || exceededGap
                } else {
                    shouldShow = true
                }
                if shouldShow {
                    label = format(date, now: now, calendar: calendar, locale: locale)
                    lastShownDate = date
                }
            }
            return TimestampedMessage(message: message, timestampLabel: label)
        }
    }

    static func resolvedDate(for message: ChatMessage) -> Date? {
        if let at = message.at, let date = parseISO(at) {
            return date
        }
        // Fallback for assistant messages from older server snapshots whose ID encodes timestampMs:
        // "friday-response:<taskId>:<timestampMs>:<index>"
        let parts = message.id.split(separator: ":")
        if parts.count >= 4, parts[0] == "friday-response",
           let ms = Double(parts[parts.count - 2]), ms > 1_000_000_000_000 {
            return Date(timeIntervalSince1970: ms / 1000)
        }
        return nil
    }

    private static func parseISO(_ value: String) -> Date? {
        let keyFractional = "friday.iso8601.fractional"
        let keyStandard = "friday.iso8601.standard"
        let threadDict = Thread.current.threadDictionary
        let fractional: ISO8601DateFormatter
        if let cached = threadDict[keyFractional] as? ISO8601DateFormatter {
            fractional = cached
        } else {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            threadDict[keyFractional] = formatter
            fractional = formatter
        }
        if let date = fractional.date(from: value) { return date }
        let standard: ISO8601DateFormatter
        if let cached = threadDict[keyStandard] as? ISO8601DateFormatter {
            standard = cached
        } else {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            threadDict[keyStandard] = formatter
            standard = formatter
        }
        return standard.date(from: value)
    }

    private static func format(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let isChinese = locale.identifier.lowercased().hasPrefix("zh")
        let pattern: String
        if isChinese {
            pattern = sameYear ? "M月d日 EEE HH:mm" : "yyyy年M月d日 EEE HH:mm"
        } else {
            pattern = sameYear ? "MMM d, EEE HH:mm" : "yyyy MMM d, EEE HH:mm"
        }
        let cacheKey = "friday.chatTimestamp.\(locale.identifier).\(pattern)"
        let threadDict = Thread.current.threadDictionary
        let formatter: DateFormatter
        if let cached = threadDict[cacheKey] as? DateFormatter {
            formatter = cached
        } else {
            let f = DateFormatter()
            f.locale = locale
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = pattern
            threadDict[cacheKey] = f
            formatter = f
        }
        return formatter.string(from: date)
    }
}

private struct MessageBubbleView: View {
    @ReadingPreferences private var reading: ReadingStyle
    @FridayPreference(FridayPreferenceKeys.chatBackground) private var chatBackground: FridayChatBackground = .morningMist
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var store: FridayStore
    let message: ChatMessage
    let workspacePath: String

    private var isDark: Bool {
        switch FridayPalette.shared.appearance {
        case .light: false
        case .dark, .midnight: true
        case .system: colorScheme == .dark
        }
    }

    private var assistantBubbleFill: Color {
        if chatBackground.hasWallpaper {
            if isDark {
                return FridayTheme.isMidnight
                    ? FridayTheme.color(0x252731).opacity(0.92)
                    : Color(white: 0.16).opacity(0.92)
            }
            return Color.white.opacity(0.92)
        }
        return FridayTheme.conversationAssistantBackground
    }

    private var assistantBubbleBorder: Color {
        if isDark {
            return Color.white.opacity(chatBackground.hasWallpaper ? 0.09 : 0.06)
        }
        return chatBackground.hasWallpaper
            ? Color.white.opacity(0.75)
            : Color.black.opacity(0.05)
    }

    private var assistantBubbleShadow: Color {
        chatBackground.hasWallpaper && !isDark ? Color.black.opacity(0.045) : .clear
    }

    private var userBubbleFill: Color {
        if chatBackground.hasWallpaper {
            return isDark
                ? Color(red: 0.20, green: 0.29, blue: 0.45).opacity(0.92)
                : Color(red: 0.85, green: 0.92, blue: 1.0).opacity(0.92)
        }
        return FridayTheme.accent.opacity(0.11)
    }

    private var userBubbleBorder: Color {
        if isDark {
            return Color.white.opacity(chatBackground.hasWallpaper ? 0.10 : 0.05)
        }
        return chatBackground.hasWallpaper ? Color.white.opacity(0.65) : .clear
    }

    private var userBubbleShadow: Color {
        chatBackground.hasWallpaper && !isDark ? Color.black.opacity(0.035) : .clear
    }

    private var userLeadingMargin: CGFloat {
        #if os(iOS)
        36
        #else
        64
        #endif
    }

    private var assistantTrailingMargin: CGFloat {
        #if os(iOS)
        6
        #else
        28
        #endif
    }

    var body: some View {
        if message.role == "divider" {
            HStack(spacing: 12) {
                Rectangle()
                    .fill(.primary.opacity(0.08))
                    .frame(height: 1)
                Text(fridayString: message.text)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(FridayTheme.secondaryText)
                    .fixedSize()
                Rectangle()
                    .fill(.primary.opacity(0.08))
                    .frame(height: 1)
            }
            .padding(.vertical, 6)
        } else if message.role == "user" {
            VStack(alignment: .trailing, spacing: 8) {
                if let imgs = message.images, !imgs.isEmpty {
                    TaskImageRail(store: store, images: imgs, wraps: true)
                }
                if !message.text.isEmpty {
                    Text(verbatim: message.text)
                        .font(reading.bodyFont)
                        .foregroundStyle(FridayTheme.foreground)
                        .textSelection(.enabled)
                        .padding(.leading, 14)
                        .padding(.trailing, 18)
                        .padding(.vertical, 10)
                        .background(userBubbleFill, in: ChatBubbleShape(isUser: true))
                        .overlay {
                            ChatBubbleShape(isUser: true)
                                .stroke(userBubbleBorder, lineWidth: 0.5)
                        }
                        .shadow(color: userBubbleShadow, radius: 5, y: 2)
                }
            }
            .padding(.leading, userLeadingMargin)
            #if os(iOS)
            .padding(.trailing, -2)
            #endif
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else if !message.text.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                AgentMarkdown(
                    text: message.text,
                    canOpenLocalFiles: true,
                    workspacePath: workspacePath,
                    isStreaming: message.streaming == true,
                    fitContentWidth: true
                )
                if let sources = message.sources, !sources.isEmpty {
                    ChatSourcesBadge(sources: sources, ringColor: assistantBubbleFill)
                }
            }
            .padding(.leading, 21)
            .padding(.trailing, 15)
            .padding(.vertical, 11)
            .background(assistantBubbleFill, in: ChatBubbleShape(isUser: false))
            .overlay {
                ChatBubbleShape(isUser: false)
                    .stroke(assistantBubbleBorder, lineWidth: 0.5)
            }
            .shadow(color: assistantBubbleShadow, radius: 6, y: 2)
            .padding(.trailing, assistantTrailingMargin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ChatSourcesBadge: View {
    let sources: [ChatSource]
    let ringColor: Color
    @Environment(\.openURL) private var openURL
    @State private var showSources = false

    private var iconSources: [ChatSource] {
        var seenHosts = Set<String>()
        var unique: [ChatSource] = []
        for source in sources {
            let key = source.host.lowercased()
            if seenHosts.insert(key).inserted {
                unique.append(source)
                if unique.count >= 5 { break }
            }
        }
        return unique
    }

    var body: some View {
        Button {
            if sources.count == 1, let url = URL(string: sources[0].url) {
                openURL(url)
            } else {
                showSources.toggle()
            }
        } label: {
            HStack(spacing: -5) {
                ForEach(iconSources) { source in
                    SourceFaviconView(source: source, size: 17)
                        .overlay(Circle().stroke(ringColor, lineWidth: 1.5))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.primary.opacity(0.05), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fridayInteractiveCursor()
        .accessibilityLabel(sources.count == 1 ? sources[0].host : "\(sources.count) 个来源")
        .popover(isPresented: $showSources, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(sources) { source in
                    Button {
                        showSources = false
                        if let url = URL(string: source.url) {
                            openURL(url)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            SourceFaviconView(source: source, size: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: source.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(FridayTheme.foreground)
                                    .lineLimit(1)
                                Text(verbatim: source.host)
                                    .font(.system(size: 11))
                                    .foregroundStyle(FridayTheme.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            FridaySymbolImage(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fridayInteractiveCursor()
                }
            }
            .padding(6)
            .frame(minWidth: 230, maxWidth: 320)
            .presentationCompactAdaptation(.popover)
        }
    }
}

private struct SourceFaviconView: View {
    let source: ChatSource
    let size: CGFloat

    private var iconURL: URL? {
        if let raw = source.favicon, let url = MarkdownLinkPolicy.remoteImage(raw) {
            return url
        }
        return MarkdownLinkPolicy.remoteImage("https://\(source.host)/favicon.ico")
    }

    private var initial: String {
        let trimmed = source.host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? ""
    }

    var body: some View {
        Group {
            if let iconURL {
                AsyncImage(url: iconURL, transaction: Transaction(animation: nil)) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .background(Color.primary.opacity(0.06), in: Circle())
        .clipShape(Circle())
    }

    private var fallback: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.09))
            if !initial.isEmpty {
                Text(verbatim: initial)
                    .font(.system(size: size * 0.56, weight: .semibold, design: .rounded))
                    .foregroundStyle(FridayTheme.secondaryText)
            } else {
                FridaySymbolImage(systemName: "globe")
                    .font(.system(size: size * 0.55))
                    .foregroundStyle(FridayTheme.secondaryText)
            }
        }
    }
}

private struct PiDelegationCard: View {
    @Bindable var store: FridayStore
    let task: WorkItem
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 7) {
                        FridaySymbolImage(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10))
                        FridaySymbolImage(systemName: "terminal")
                            .font(.system(size: 12))
                        Text(friday: "Pi 执行")
                            .font(.caption.weight(.semibold))
                        Text(verbatim: statusText)
                            .font(.caption2)
                            .foregroundStyle(task.status == "failed" ? .orange : FridayTheme.secondaryText)
                    }
                }
                .buttonStyle(FridaySymbolButtonStyle())

                Spacer()

                if task.active {
                    ProgressView().controlSize(.mini)
                    Button(friday: "停止") {
                        Task { await store.cancelTask(task.id) }
                    }
                    .buttonStyle(FridayButtonStyle(compact: true))
                }
            }

            if expanded {
                Text(verbatim: task.cwd)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if !task.events.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(task.events.suffix(12)) { event in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(event.status == "failed" ? Color.orange : (event.status == "completed" ? FridayTheme.accent : Color.secondary))
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 5)
                                Text(verbatim: event.text)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(FridayTheme.secondaryText)
                                    .lineLimit(3)
                            }
                        }
                    }
                }

                if !task.result.isEmpty {
                    AgentMarkdown(text: task.result, compact: true, workspacePath: task.cwd, isStreaming: task.active)
                }

                if let error = task.error, !error.isEmpty {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                ForEach(task.pendingApprovals) { approval in
                    ApprovalCardView(store: store, taskId: task.id, approval: approval)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
    }

    private var statusText: String {
        switch task.status {
        case "queued": "排队中"
        case "running": "执行中"
        case "waiting": "等待确认"
        case "completed": "已完成"
        case "failed": "失败"
        case "cancelled": "已取消"
        case "interrupted": "已中断"
        default: task.status
        }
    }
}

private struct ApprovalCardView: View {
    @Bindable var store: FridayStore
    let taskId: String
    let approval: Approval
    @State private var answers: [String: String] = [:]
    @State private var busy = false

    private var isQuestion: Bool { !approval.questions.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                FridaySymbolImage(systemName: isQuestion ? "questionmark.circle" : "checkmark.shield")
                    .foregroundStyle(FridayTheme.accent)
                Text(verbatim: approval.title)
                    .font(.headline)
            }

            if !approval.detail.isEmpty {
                ScrollView {
                    Text(verbatim: approval.detail)
                        .font(.callout.monospaced())
                        .foregroundStyle(FridayTheme.secondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(10)
                .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
            }

            if isQuestion {
                ForEach(approval.questions) { q in
                    VStack(alignment: .leading, spacing: 6) {
                        if !q.question.isEmpty && q.question != approval.detail {
                            Text(verbatim: q.question).font(.callout)
                        }
                        if !q.options.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(q.options, id: \.label) { opt in
                                    let selected = answers[q.id] == opt.label
                                    Button(opt.label) { answers[q.id] = opt.label }
                                        .buttonStyle(FridayButtonStyle(prominent: selected, compact: true))
                                }
                            }
                        }
                        TextField(friday: "输入你的回复…", text: Binding(
                            get: { answers[q.id] ?? "" },
                            set: { answers[q.id] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }

            HStack(spacing: 10) {
                Spacer()
                Button(friday: "拒绝") {
                    submit(decision: "decline")
                }
                .buttonStyle(FridayButtonStyle(compact: true))
                .disabled(busy || !store.connected)

                Button {
                    submit(decision: "accept")
                } label: {
                    Text(fridayString: isQuestion ? "提交回答" : "批准")
                }
                .buttonStyle(FridayButtonStyle(prominent: true, compact: true))
                .disabled(busy || !store.connected || (isQuestion && approval.questions.allSatisfy { (answers[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }))
            }
        }
        .padding(16)
        .fridayCard(highlighted: true)
    }

    private func submit(decision: String) {
        busy = true
        let payload = answers.mapValues { [$0] }
        Task {
            _ = await store.answerApproval(taskId: taskId, approvalId: approval.id, decision: decision, answers: payload)
            busy = false
        }
    }
}
