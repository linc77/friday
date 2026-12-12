import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private struct MarkdownTaskToggleKey: EnvironmentKey { static let defaultValue: ((Int, Bool) -> Void)? = nil }
extension EnvironmentValues { var markdownTaskToggle: ((Int, Bool) -> Void)? { get { self[MarkdownTaskToggleKey.self] } set { self[MarkdownTaskToggleKey.self] = newValue } } }

private struct MarkdownParagraphSpacingKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private struct MarkdownListItemSpacingKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
private extension EnvironmentValues {
    var markdownParagraphSpacing: CGFloat? {
        get { self[MarkdownParagraphSpacingKey.self] }
        set { self[MarkdownParagraphSpacingKey.self] = newValue }
    }
    var markdownListItemSpacing: CGFloat? {
        get { self[MarkdownListItemSpacingKey.self] }
        set { self[MarkdownListItemSpacingKey.self] = newValue }
    }
}

struct AgentMarkdown: View {
    @ReadingPreferences private var reading: ReadingStyle
    let text: String
    var compact = false
    var canOpenLocalFiles = false
    var workspacePath: String? = nil
    var isStreaming = false
    var galleryImages: [MarkdownImage]? = nil
    var bodyFont: Font? = nil
    var bodyLineSpacing: CGFloat? = nil
    var bodyParagraphSpacing: CGFloat? = nil
    var bodyListItemSpacing: CGFloat? = nil
    var fitContentWidth = false
    @State private var parsed: [MarkdownBlock]? = nil
    @State private var parsedSource: String? = nil
    @State private var scope = UUID()
    @State private var fragmentRequest: MarkdownFragmentRequest? = nil
    @Environment(\.markdownScrollTo) private var scrollTo
    @Environment(\.markdownMediaContext) private var mediaContext
    @Environment(\.markdownTaskToggle) private var taskToggle
    @State private var visibleImages: [MarkdownImage] = []
    @State private var imagePreview: MarkdownImagePreview?
    @State private var videoPreview: MarkdownVideoPreview?
    private var navigation: MarkdownNavigation { MarkdownNavigation(scope: scope, anchors: MarkdownNavigation.anchors(in: parsed ?? [])) }

    var body: some View {
        Group {
            if let parsed { MarkdownBlockGroup(blocks: parsed, compact: compact, canOpenLocalFiles: canOpenLocalFiles, workspacePath: workspacePath, isStreaming: isStreaming || parsedSource != text, fitContentWidth: fitContentWidth) }
            else { Text(verbatim: text).fixedSize(horizontal: false, vertical: true) }
        }
        .font(bodyFont ?? (compact ? reading.compactFont : reading.bodyFont))
        .foregroundStyle(FridayTheme.foreground)
        .tint(FridayTheme.link)
        .lineSpacing(bodyLineSpacing ?? reading.lineSpacing)
        .frame(maxWidth: fitContentWidth ? nil : .infinity, alignment: .leading).textSelection(.enabled)
        .environment(\.markdownNavigation, navigation)
        .environment(\.markdownParagraphSpacing, bodyParagraphSpacing)
        .environment(\.markdownListItemSpacing, bodyListItemSpacing)
        .environment(\.markdownTaskToggle, parsedSource == text ? taskToggle : nil)
        .environment(\.markdownFragmentRequest, fragmentRequest)
        .environment(\.markdownExpandImage, { image in
            if let link = image.link, MarkdownMediaKind.video(link), case .remote(let url) = MarkdownMediaSource.classify(link, workspacePath: workspacePath) {
                videoPreview = MarkdownVideoPreview(image: MarkdownImage(source: url.absoluteString, alt: url.lastPathComponent, title: nil, link: nil))
            } else { imagePreview = MarkdownImageGallery.selection(image, visible: galleryImages ?? visibleImages) }
        })
        .onPreferenceChange(MarkdownVisibleImages.self) { visibleImages = $0 }
        .sheet(item: $imagePreview) { preview in MarkdownImageGalleryView(preview: preview, workspacePath: workspacePath, canOpenLocalFiles: canOpenLocalFiles) }
        .sheet(item: $videoPreview) { preview in MarkdownVideoPreviewView(preview: preview, workspacePath: workspacePath) }
        .onChange(of: mediaContext?.id) { _, _ in imagePreview = nil; videoPreview = nil; visibleImages = [] }
        .task(id: fragmentRequest) {
            guard let request = fragmentRequest, let target = navigation.target("#" + request.target) else { return }
            // Let every containing disclosure mount before resolving its scroll anchor.
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled { scrollTo?(target) }
        }
        .task(id: text) {
            // A retained module restarts its view tasks when reattached. Reuse
            // the completed parse when the message itself has not changed.
            guard parsed == nil || parsedSource != text else { return }
            let source = text
            let parsing = Task.detached(priority: .userInitiated) { MarkdownBlocks.parse(source) }
            let blocks = await withTaskCancellationHandler(operation: { await parsing.value }, onCancel: { parsing.cancel() })
            guard !Task.isCancelled else { return }; parsed = blocks; parsedSource = source
        }
        .environment(\.openURL, OpenURLAction { url in
            if let target = navigation.target(url.absoluteString) {
                fragmentRequest = MarkdownFragmentRequest(target: target.fragment); return .handled
            }
            if MarkdownMediaKind.video(url.absoluteString), MarkdownMediaSource.classify(url.absoluteString, workspacePath: workspacePath) != .blocked {
                #if os(macOS)
                if !NSEvent.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty { return .systemAction(url) }
                #endif
                videoPreview = MarkdownVideoPreview(image: MarkdownImage(source: url.absoluteString, alt: url.lastPathComponent, title: nil, link: nil)); return .handled
            }
            if MarkdownImageGallery.isImageLink(url.absoluteString), case .remote = MarkdownMediaSource.classify(url.absoluteString, workspacePath: workspacePath) {
                #if os(macOS)
                if !NSEvent.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty { return .systemAction(url) }
                #endif
                imagePreview = MarkdownImageGallery.selection(MarkdownImage(source: url.absoluteString, alt: url.lastPathComponent, title: nil, link: nil), visible: galleryImages ?? visibleImages); return .handled
            }
            guard let target = MarkdownLinkPolicy.target(url.absoluteString, workspacePath: workspacePath, canOpenLocalFiles: canOpenLocalFiles) else { return .handled }
            #if os(macOS)
            if target.isFileURL { NSWorkspace.shared.open(target); return .handled }
            if !NSEvent.modifierFlags.intersection([.command,.control,.shift,.option]).isEmpty {return .systemAction(target)}
            #endif
            return .systemAction(target)
        })
    }
}

private struct MarkdownBlockGroup: View {
    let blocks: [MarkdownBlock]; let compact: Bool; let canOpenLocalFiles: Bool; let workspacePath: String?; let isStreaming: Bool
    var fitContentWidth = false
    @Environment(\.markdownParagraphSpacing) private var paragraphSpacing
    var body: some View {
        VStack(alignment: .leading, spacing: paragraphSpacing ?? (compact ? 10 : 16)) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, compact: compact, canOpenLocalFiles: canOpenLocalFiles, workspacePath: workspacePath, isStreaming: isStreaming, fitContentWidth: fitContentWidth)
            }
        }.frame(maxWidth: fitContentWidth ? nil : .infinity, alignment: .leading)
    }
}

private struct MarkdownBlockView: View {
    @ReadingPreferences private var reading: ReadingStyle
    let block: MarkdownBlock; let compact: Bool; let canOpenLocalFiles: Bool; let workspacePath: String?; let isStreaming: Bool
    var fitContentWidth = false
    @Environment(\.markdownTaskToggle) private var taskToggle
    @Environment(\.markdownListItemSpacing) private var listItemSpacing
    private func inline(_ value: MarkdownInline, headingLevel: Int? = nil) -> MarkdownInlineView {
        MarkdownInlineView(value: value, compact: compact, canOpenLocalFiles: canOpenLocalFiles, workspacePath: workspacePath, headingLevel: headingLevel, fitContentWidth: fitContentWidth)
    }
    private func nested(_ blocks: [MarkdownBlock]) -> AnyView {
        AnyView(MarkdownBlockGroup(blocks: blocks, compact: compact, canOpenLocalFiles: canOpenLocalFiles, workspacePath: workspacePath, isStreaming: isStreaming, fitContentWidth: fitContentWidth))
    }
    var body: some View {
        switch block {
        case .paragraph(let value): inline(value)
        case .heading(let level, let value):
            inline(value, headingLevel: level).font(Font(ReadingStyle.semibold(reading.nativeFont(scale: ReadingStyle.headingScale(level)))))
                .padding(.top, compact ? 4 : 10).accessibilityAddTraits(.isHeader)
        case .code(let fence):
            if fence.language.lowercased() == "mermaid" { MermaidCodeBlock(fence: fence, isStreaming: isStreaming) }
            else if FridayVisualCardParser.isVisualFence(language: fence.language) {
                FridayVisualCardBlock(fence: fence, isStreaming: isStreaming, compact: compact)
            }
            else { AgentCodeBlock(language: fence.language, text: fence.text, title: fence.title) }
        case .list(let list):
            let width = list.start.map { CGFloat(String($0 + UInt(max(0, list.items.count - 1))).count + 1) * 8 + 3 } ?? 17
            VStack(alignment: .leading, spacing: listItemSpacing ?? 8) {
                ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .top, spacing: 10) {
                        Group {
                            if let checked = item.checked {
                                if let taskToggle, let offset = item.markerOffset {
                                    Button { taskToggle(offset, !checked) } label: { FridaySymbolImage(systemName: checked ? "checkmark.square" : "square").font(.callout) }.buttonStyle(FridaySymbolButtonStyle())
                                        .accessibilityLabel(Text(friday: checked ? "标为未完成" : "标为已完成"))
                                } else {
                                    FridaySymbolImage(systemName: checked ? "checkmark.square" : "square").font(.callout)
                                        .accessibilityLabel(Text(friday: checked ? "已完成" : "未完成"))
                                }
                            } else { Text(list.start.map { "\($0 + UInt(index))." } ?? "•").monospacedDigit() }
                        }.foregroundStyle(FridayTheme.secondaryText).frame(minWidth: width, alignment: .trailing).padding(.top, 2)
                        nested(item.blocks)
                    }
                }
            }
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 12) {
                Rectangle().fill(.primary.opacity(0.16)).frame(width: 3)
                nested(blocks).foregroundStyle(FridayTheme.secondaryText)
            }.fixedSize(horizontal: false, vertical: true)
        case .alert(let kind, let blocks):
            HStack(alignment: .top, spacing: 12) {
                Rectangle().fill(alertColor(kind)).frame(width: 3)
                VStack(alignment: .leading, spacing: 8) {
                    FridaySymbolLabel(friday: alertTitle(kind), systemImage: alertSymbol(kind)).fontWeight(.semibold).foregroundStyle(alertColor(kind))
                    nested(blocks)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.fixedSize(horizontal: false, vertical: true)
        case .rule: Divider().padding(.vertical, 4)
        case .table(let table):
            MarkdownTableView(table: table, compact: compact, canOpenLocalFiles: canOpenLocalFiles, workspacePath: workspacePath)
        case .html(let value): Text(verbatim: value).font(.system(.callout, design: .monospaced))
        case .details(let value): MarkdownDetailsView(value: value, content: nested(value.blocks)) {
            if value.summary.fragments.isEmpty { Text(friday: "详细内容") } else { inline(value.summary) }
        }
        case .anchor(let id, let children): nested(children).modifier(MarkdownAnchors(ids: [id]))
        case .indent(let children): nested(children).padding(.leading, 20)
        }
    }
    private func alertTitle(_ kind: MarkdownAlert) -> String {
        switch kind { case .note: "说明"; case .tip: "提示"; case .important: "重要"; case .warning: "警告"; case .caution: "注意" }
    }
    private func alertSymbol(_ kind: MarkdownAlert) -> String {
        switch kind { case .note: "info.circle"; case .tip: "lightbulb"; case .important: "exclamationmark.bubble"; case .warning: "exclamationmark.triangle"; case .caution: "exclamationmark.octagon" }
    }
    private func alertColor(_ kind: MarkdownAlert) -> Color {
        switch kind { case .note: .blue; case .tip: .green; case .important: .purple; case .warning: .orange; case .caution: .red }
    }
}

private struct MarkdownInlineView: View {
    @ReadingPreferences private var reading: ReadingStyle
    let value: MarkdownInline; let compact: Bool; let canOpenLocalFiles: Bool; let workspacePath: String?
    var headingLevel: Int? = nil
    var maximumLines: Int? = nil
    var fitContentWidth = false
    @Environment(\.markdownNavigation) private var navigation
    private enum Part { case text([MarkdownRun]), image(MarkdownImage) }
    private var parts: [Part] {
        var parts: [Part] = [], runs: [MarkdownRun] = []
        for fragment in value.fragments {
            switch fragment {
            case .text(let run): runs.append(run)
            case .image(let image):
                if !runs.isEmpty { parts.append(.text(runs)); runs = [] }; parts.append(.image(image))
            }
        }
        if !runs.isEmpty { parts.append(.text(runs)) }; return parts
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let runs):
                    Text(attributed(runs))
                        .lineLimit(maximumLines)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: fitContentWidth ? nil : .infinity, alignment: .leading)
                case .image(let image):
                    if MarkdownMediaKind.video(image.source) { MarkdownVideoView(image: image, workspacePath: workspacePath) }
                    else { MarkdownImageView(image: image, canOpenLocalFiles: canOpenLocalFiles, workspacePath: workspacePath) }
                }
            }
        }.modifier(MarkdownAnchors(ids: value.anchors))
    }
    private func attributed(_ runs: [MarkdownRun]) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var value = AttributedString(run.text); var intent: InlinePresentationIntent = []
            if run.style.contains(.emphasis) { intent.insert(.emphasized) }
            if run.style.contains(.strike) { intent.insert(.strikethrough) }
            if run.style.contains(.code) { intent.insert(.code); value.font = reading.codeFont; value.backgroundColor = .primary.opacity(0.06) }
            if run.style.contains(.keyboard) { value.font = reading.codeFont; value.backgroundColor = .primary.opacity(0.09) }
            if run.style.contains(.underline) { value.underlineStyle = .single }
            if run.style.contains(.subscriptText) { value.font = .caption; value.baselineOffset = -3 }
            if run.style.contains(.superscriptText) { value.font = .caption; value.baselineOffset = 5 }
            if run.style.contains(.strong) {
                let base: Font
                if let font = value.font { base = font }
                else if let level = headingLevel {
                    base = Font(reading.nativeFont(scale: ReadingStyle.headingScale(level)))
                } else { base = compact ? reading.compactFont : reading.bodyFont }
                value.font = base.weight(.semibold)
            }
            value.inlinePresentationIntent = intent
            if let link = run.link {
                value.link = navigation?.target(link) != nil ? URL(string: link)
                    : MarkdownMediaKind.video(link) ? MarkdownMediaKind.link(link, workspace: workspacePath)
                    : MarkdownLinkPolicy.target(link, workspacePath: workspacePath, canOpenLocalFiles: canOpenLocalFiles)
            }
            result.append(value)
        }
        return result
    }
}

private struct MarkdownTableView: View {
    @ReadingPreferences private var reading: ReadingStyle
    let table: MarkdownTable; let compact: Bool; let canOpenLocalFiles: Bool; let workspacePath: String?
    @State private var containerWidth: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(table.headers.indices, id: \.self) { index in
                        cell(table.headers[index], column: index, isHeader: true)
                            .fontWeight(table.headerIsStyled ? .semibold : .regular)
                            .foregroundStyle(table.headerIsStyled ? FridayTheme.foreground : FridayTheme.secondaryText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cellAlignment(for: index))
                            .background(FridayVisualStyle.tableHeaderBackground)
                    }
                }

                Rectangle()
                    .fill(FridayVisualStyle.dividerColor)
                    .frame(height: 1)
                    .gridCellColumns(max(1, table.headers.count))

                ForEach(table.rows.indices, id: \.self) { row in
                    if row > 0 {
                        Rectangle()
                            .fill(FridayVisualStyle.dividerColor.opacity(0.85))
                            .frame(height: 1)
                            .gridCellColumns(max(1, table.headers.count))
                    }
                    GridRow {
                        ForEach(table.headers.indices, id: \.self) { column in
                            cell(column < table.rows[row].count ? table.rows[row][column] : .text(""), column: column, isHeader: false)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cellAlignment(for: column))
                        }
                    }
                }
            }
            .frame(minWidth: containerWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(reading.compactFont.monospacedDigit())
        .lineSpacing(3)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: MarkdownTableWidthKey.self, value: proxy.size.width)
            }
        )
        .onPreferenceChange(MarkdownTableWidthKey.self) { value in
            if value > 0, value.isFinite, abs(containerWidth - value) > 0.5 {
                containerWidth = value
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FridayVisualStyle.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: FridayVisualStyle.innerRadius + 1, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FridayVisualStyle.innerRadius + 1, style: .continuous)
                .strokeBorder(FridayVisualStyle.cardBorder, lineWidth: 1)
        }
    }

    private func cellAlignment(for column: Int) -> Alignment {
        let alignment = column < table.alignments.count ? table.alignments[column] : .left
        switch alignment {
        case .right: return .topTrailing
        case .center: return .top
        case .left: return .topLeading
        }
    }

    private func gridColumnAlignment(for column: Int) -> HorizontalAlignment {
        let alignment = column < table.alignments.count ? table.alignments[column] : .left
        switch alignment {
        case .right: return .trailing
        case .center: return .center
        case .left: return .leading
        }
    }

    private func cell(_ value: MarkdownInline, column: Int, isHeader: Bool) -> some View {
        let isFirst = column == 0
        let isLast = column == table.headers.count - 1
        return MarkdownInlineView(value: value, compact: true, canOpenLocalFiles: canOpenLocalFiles, workspacePath: workspacePath, maximumLines: nil, fitContentWidth: true)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: isFirst ? 64 : 56, maxWidth: 280, alignment: cellAlignment(for: column))
            .padding(.leading, isFirst ? 14 : 10)
            .padding(.trailing, isLast ? 14 : 10)
            .padding(.vertical, isHeader ? 10 : 11)
            .gridColumnAlignment(gridColumnAlignment(for: column))
    }
}

private struct MarkdownTableWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct AgentCodeBlock: View {
    @ReadingPreferences private var reading: ReadingStyle
    var language = ""
    let text: String
    var title: String? = nil
    var headerActions: AnyView? = nil
    var copyControl: AnyView? = nil
    var wrapping: Binding<Bool>? = nil
    @State private var copied = false
    @State private var copyID = UUID()
    @State private var wrapped = true
    private var wrap: Binding<Bool> { wrapping ?? $wrapped }
    @Environment(\.colorScheme) private var colorScheme
    @State private var highlighted: CodeHighlight? = nil
    @State private var highlightedKey: HighlightKey? = nil
    private struct HighlightKey: Hashable { let text: String; let language: String; let dark: Bool; let theme: String }
    private var highlightKey: HighlightKey { HighlightKey(text: text, language: language, dark: colorScheme == .dark, theme: reading.codeTheme.rawValue) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(verbatim: title ?? (language.isEmpty ? "text" : language)).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let headerActions { headerActions }
                Button { wrap.wrappedValue.toggle() } label: { FridaySymbolImage(systemName: "arrow.turn.down.left") }
                    .buttonStyle(FridaySymbolButtonStyle()).help(Text(friday: wrap.wrappedValue ? "取消自动换行" : "自动换行"))
                    .accessibilityLabel(Text(friday: wrap.wrappedValue ? "取消自动换行" : "自动换行"))
                    .accessibilityValue(Text(friday: wrap.wrappedValue ? "已启用" : "已关闭"))
                if let copyControl { copyControl }
                else { Button { copyAgentText(text); copied = true; copyID = UUID() } label: { FridaySymbolImage(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(FridaySymbolButtonStyle()).accessibilityLabel(Text(friday: copied ? "已复制" : "复制代码"))
                }
            }.font(.caption).foregroundStyle(FridayTheme.secondaryText).padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if wrap.wrappedValue { code.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
            else { ScrollView(.horizontal) { code.fixedSize(horizontal: true, vertical: true) } }
        }.background(highlightedKey == highlightKey ? highlighted.map { codeColor($0.background) } ?? Color.primary.opacity(0.04) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.06)))
            .task(id: copyID) {
                guard copied else { return }; try? await Task.sleep(for: .milliseconds(1200))
                if !Task.isCancelled { copied = false }
            }.onChange(of: text) { _, _ in copied = false }
            .task(id: highlightKey) {
                let key = highlightKey
                let value = await CodeHighlighter.shared.highlight(text, language: language, dark: key.dark, theme: key.theme)
                guard !Task.isCancelled else { return }; highlighted = value; highlightedKey = key
            }
    }
    private var code: some View {
        Text(highlightedText).font(reading.codeFont).lineSpacing(4).textSelection(.enabled).padding(14)
    }
    private var highlightedText: AttributedString {
        guard highlightedKey == highlightKey, let highlighted else { return AttributedString(text) }
        var result = AttributedString()
        for token in highlighted.tokens {
            var value = AttributedString(token.text)
            var font = reading.codeFont.weight(token.style & 2 != 0 ? .bold : .regular)
            if token.style & 1 != 0 { font = font.italic() }
            value.font = font; value.foregroundColor = codeColor(token.color)
            if token.style & 4 != 0 { value.underlineStyle = Text.LineStyle(pattern: .solid) }
            if token.style & 8 != 0 { value.strikethroughStyle = Text.LineStyle(pattern: .solid) }
            result.append(value)
        }
        return result
    }
    private func codeColor(_ hex: String) -> Color {
        let value = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard value.count == 6 || value.count == 8, let number = UInt64(value, radix: 16) else { return .primary }
        let rgb = value.count == 8 ? number >> 8 : number
        return Color(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255, opacity: value.count == 8 ? Double(number & 255) / 255 : 1)
    }
}

func copyAgentText(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}
