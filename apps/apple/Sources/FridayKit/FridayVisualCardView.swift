import SwiftUI

struct FridayVisualCardBlock: View {
    let fence: MarkdownFence
    let isStreaming: Bool
    var compact = false

    private var card: FridayVisualCard? {
        FridayVisualCardParser.parse(language: fence.language, source: fence.text)
    }

    var body: some View {
        if let card {
            FridayVisualCardView(card: card, compact: compact)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if isStreaming {
            FridayVisualCardPlaceholder(compact: compact)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            AgentCodeBlock(language: fence.language, text: fence.text, title: fence.title)
        }
    }
}

struct FridayVisualCardView: View {
    let card: FridayVisualCard
    var compact = false

    var body: some View {
        Group {
            switch card {
            case .tiers(let model):
                FridayTiersCardView(card: model, compact: compact)
            case .metrics(let model):
                FridayMetricsCardView(card: model, compact: compact)
            case .bars(let model):
                FridayBarsCardView(card: model, compact: compact)
            case .flow(let model):
                FridayFlowCardView(card: model, compact: compact)
            }
        }
        .lineSpacing(2)
    }
}

enum FridayVisualStyle {
    static let cardRadius: CGFloat = 14
    static let innerRadius: CGFloat = 11

    static var cardBackground: Color {
        FridayTheme.adaptive(light: 0xFAFBFD, dark: 0x1D1F25, midnight: 0x1F222E)
    }

    static var cardBorder: Color {
        FridayTheme.adaptive(light: 0xE5E8EE, dark: 0x2E313B, midnight: 0x2E3144)
    }

    static var cellBackground: Color {
        FridayTheme.adaptive(light: 0xF3F5F8, dark: 0x252831, midnight: 0x272A39)
    }

    static var trackBackground: Color {
        FridayTheme.adaptive(light: 0xECEFF4, dark: 0x2B2F3A, midnight: 0x2B2F42)
    }

    static var connectorStroke: Color {
        FridayTheme.adaptive(light: 0xC4CAD6, dark: 0x4B5263, midnight: 0x4E5570)
    }

    static var dividerColor: Color {
        FridayTheme.adaptive(light: 0xEAEDF2, dark: 0x2C303A, midnight: 0x2D3144)
    }

    static var tableHeaderBackground: Color {
        FridayTheme.adaptive(light: 0xF3F5F8, dark: 0x242730, midnight: 0x252838)
    }

    static func badgeBackground(_ tone: FridayVisualTone) -> Color {
        switch tone {
        case .blue: FridayTheme.adaptive(light: 0xE9F2FF, dark: 0x1D2D49, midnight: 0x1E2F50)
        case .green: FridayTheme.adaptive(light: 0xE7F6EC, dark: 0x183326, midnight: 0x18342A)
        case .amber: FridayTheme.adaptive(light: 0xFEF4E2, dark: 0x382A16, midnight: 0x382B19)
        case .purple: FridayTheme.adaptive(light: 0xF2ECFF, dark: 0x2C2144, midnight: 0x2D2248)
        case .red: FridayTheme.adaptive(light: 0xFEECEC, dark: 0x3C1E22, midnight: 0x3E1F26)
        case .neutral: FridayTheme.adaptive(light: 0xEFF1F5, dark: 0x2A2E38, midnight: 0x2B2F40)
        }
    }

    static func badgeBorder(_ tone: FridayVisualTone) -> Color {
        switch tone {
        case .blue: FridayTheme.adaptive(light: 0xC8DFFF, dark: 0x2B4673, midnight: 0x2D4B7D)
        case .green: FridayTheme.adaptive(light: 0xBFE7CD, dark: 0x244E39, midnight: 0x245140)
        case .amber: FridayTheme.adaptive(light: 0xF7DFB3, dark: 0x57401F, midnight: 0x584224)
        case .purple: FridayTheme.adaptive(light: 0xDDD0FF, dark: 0x46346B, midnight: 0x493672)
        case .red: FridayTheme.adaptive(light: 0xFBCACA, dark: 0x5C2C32, midnight: 0x602E38)
        case .neutral: FridayTheme.adaptive(light: 0xE1E5EC, dark: 0x393E4B, midnight: 0x3A3F54)
        }
    }

    static func badgeForeground(_ tone: FridayVisualTone) -> Color {
        switch tone {
        case .blue: FridayTheme.adaptive(light: 0x1D4ED8, dark: 0x8CB8FF, midnight: 0x94BFFF)
        case .green: FridayTheme.adaptive(light: 0x157347, dark: 0x6CE0A3, midnight: 0x73E5AC)
        case .amber: FridayTheme.adaptive(light: 0xB45309, dark: 0xF9CA6B, midnight: 0xFAD078)
        case .purple: FridayTheme.adaptive(light: 0x6D28D9, dark: 0xC5A8FF, midnight: 0xCCB2FF)
        case .red: FridayTheme.adaptive(light: 0xB91C1C, dark: 0xFCA5A5, midnight: 0xFDAEAE)
        case .neutral: FridayTheme.adaptive(light: 0x374151, dark: 0xD4D8E1, midnight: 0xD4D8E8)
        }
    }

    static func barFill(_ tone: FridayVisualTone?, highlight: Bool, index: Int, total: Int) -> Color {
        if let tone {
            switch tone {
            case .blue: return FridayTheme.adaptive(light: 0x4E80E4, dark: 0x5D8FF2, midnight: 0x6194F7)
            case .green: return FridayTheme.adaptive(light: 0x2EA56B, dark: 0x3BB87B, midnight: 0x3FBE82)
            case .amber: return FridayTheme.adaptive(light: 0xE09224, dark: 0xEB9F34, midnight: 0xEDA33B)
            case .purple: return FridayTheme.adaptive(light: 0x865CE6, dark: 0x9973F0, midnight: 0x9E7AF5)
            case .red: return FridayTheme.adaptive(light: 0xDC5555, dark: 0xE86868, midnight: 0xEC6E6E)
            case .neutral: return FridayTheme.adaptive(light: 0xAEB7C4, dark: 0x586071, midnight: 0x5A637A)
            }
        }
        if highlight {
            return FridayTheme.adaptive(light: 0x3B6FD8, dark: 0x5A8DF5, midnight: 0x6194F7)
        }
        // Subtle blue ramp for multi-item rankings without explicit tones.
        let step = total > 1 ? Double(index) / Double(total - 1) : 0
        let opacity = 1.0 - step * 0.28
        return FridayTheme.adaptive(light: 0x5586E5, dark: 0x5D8FF2, midnight: 0x6194F7).opacity(opacity)
    }

    static func metricAccent(_ tone: FridayVisualTone) -> Color {
        switch tone {
        case .neutral: FridayTheme.foreground
        default: badgeForeground(tone)
        }
    }

    static func visualUnits(_ text: String) -> CGFloat {
        text.reduce(0) { sum, ch in
            sum + (ch.isASCII ? 1.0 : 1.75)
        }
    }
}

private struct FridayVisualCardContainer<Content: View>: View {
    let title: String?
    let footnote: String?
    let compact: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            if let title {
                Text(verbatim: title)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .foregroundStyle(FridayTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content()
            if let footnote {
                Text(verbatim: footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FridayTheme.secondaryText.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FridayVisualStyle.cardBackground, in: RoundedRectangle(cornerRadius: FridayVisualStyle.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FridayVisualStyle.cardRadius, style: .continuous)
                .strokeBorder(FridayVisualStyle.cardBorder, lineWidth: 1)
        }
    }
}

private struct FridayVisualCardPlaceholder: View {
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(friday: "正在生成可视化卡片…")
                .font(.caption.weight(.medium))
                .foregroundStyle(FridayTheme.secondaryText)
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(FridayVisualStyle.trackBackground)
                    .frame(height: 18)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(FridayVisualStyle.trackBackground)
                    .frame(maxWidth: 220)
                    .frame(height: 18)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(FridayVisualStyle.trackBackground)
                    .frame(maxWidth: 150)
                    .frame(height: 14)
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FridayVisualStyle.cardBackground, in: RoundedRectangle(cornerRadius: FridayVisualStyle.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FridayVisualStyle.cardRadius, style: .continuous)
                .strokeBorder(FridayVisualStyle.cardBorder, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FridayTiersCardView: View {
    let card: FridayVisualCard.TiersCard
    let compact: Bool

    private var badgeWidth: CGFloat {
        let longest = card.items.map { FridayVisualStyle.visualUnits($0.badge) }.max() ?? 4
        let estimated = longest * 7.8 + 24
        return min(max(estimated, 74), 114)
    }

    var body: some View {
        FridayVisualCardContainer(title: card.title, footnote: card.footnote, compact: compact) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(card.items.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Rectangle()
                            .fill(FridayVisualStyle.dividerColor)
                            .frame(height: 1)
                            .padding(.vertical, compact ? 9 : 11)
                    }
                    HStack(alignment: .center, spacing: 12) {
                        Text(verbatim: item.badge)
                            .font(.system(size: compact ? 12.5 : 13, weight: .semibold))
                            .foregroundStyle(FridayVisualStyle.badgeForeground(item.tone))
                            .lineLimit(1)
                            .minimumScaleFactor(0.76)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(width: badgeWidth)
                            .background(FridayVisualStyle.badgeBackground(item.tone), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(FridayVisualStyle.badgeBorder(item.tone), lineWidth: 0.75)
                            }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.title)
                                .font(.system(size: compact ? 14 : 15, weight: .semibold))
                                .foregroundStyle(FridayTheme.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                            if let subtitle = item.subtitle {
                                Text(verbatim: subtitle)
                                    .font(.system(size: compact ? 12 : 13))
                                    .foregroundStyle(FridayTheme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

private struct FridayMetricsCardView: View {
    let card: FridayVisualCard.MetricsCard
    let compact: Bool

    private var rows: [[FridayVisualCard.MetricItem]] {
        let columns = card.items.count == 1 ? 1 : 2
        return stride(from: 0, to: card.items.count, by: columns).map { index in
            Array(card.items[index..<min(index + columns, card.items.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if let title = card.title {
                Text(verbatim: title)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .foregroundStyle(FridayTheme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                            metricCell(item)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let footnote = card.footnote {
                Text(verbatim: footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FridayTheme.secondaryText.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metricCell(_ item: FridayVisualCard.MetricItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: item.label)
                .font(.system(size: compact ? 11.5 : 12))
                .foregroundStyle(FridayTheme.secondaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: item.value)
                .font(.system(size: compact ? 22 : 25, weight: .bold).monospacedDigit())
                .foregroundStyle(FridayVisualStyle.metricAccent(item.tone))
                .lineLimit(1)
                .minimumScaleFactor(0.68)

            if let detail = item.detail {
                Text(verbatim: detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FridayTheme.secondaryText.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(FridayVisualStyle.cardBackground, in: RoundedRectangle(cornerRadius: FridayVisualStyle.innerRadius + 1, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: FridayVisualStyle.innerRadius + 1, style: .continuous)
                .strokeBorder(
                    item.tone == .neutral ? FridayVisualStyle.cardBorder : FridayVisualStyle.badgeBorder(item.tone),
                    lineWidth: 1
                )
        }
    }
}

private struct FridayBarsCardView: View {
    let card: FridayVisualCard.BarsCard
    let compact: Bool

    private var labelWidth: CGFloat {
        let longest = card.items.map { FridayVisualStyle.visualUnits($0.label) }.max() ?? 6
        let estimated = longest * 7.6 + 10
        return min(max(estimated, card.style == .rating ? 72 : 64), 116)
    }

    private var valueWidth: CGFloat {
        let longest = card.items.map { FridayVisualStyle.visualUnits($0.displayValue) }.max() ?? 3
        let estimated = longest * 7.6 + 8
        return min(max(estimated, 34), 76)
    }

    var body: some View {
        FridayVisualCardContainer(title: card.title, footnote: card.footnote, compact: compact) {
            VStack(alignment: .leading, spacing: card.style == .rating ? 11 : 10) {
                ForEach(Array(card.items.enumerated()), id: \.offset) { index, item in
                    let ratio = min(max(item.value / card.maxValue, 0), 1)
                    let fill = FridayVisualStyle.barFill(item.tone, highlight: item.highlight, index: index, total: card.items.count)
                    HStack(alignment: .center, spacing: 10) {
                        Text(verbatim: item.label)
                            .font(.system(size: compact ? 12.5 : 13, weight: item.highlight ? .semibold : .regular))
                            .foregroundStyle(item.highlight ? FridayTheme.foreground : FridayTheme.secondaryText)
                            .lineLimit(2)
                            .minimumScaleFactor(0.84)
                            .frame(width: labelWidth, alignment: .leading)

                        FridayBarTrack(ratio: ratio, fill: fill, style: card.style)

                        Text(verbatim: item.displayValue)
                            .font(.system(size: compact ? 12.5 : 13, weight: (item.highlight || card.style == .rating) ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(FridayTheme.foreground)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: valueWidth, alignment: .trailing)
                    }
                }

                if let callout = card.callout {
                    Rectangle()
                        .fill(FridayVisualStyle.dividerColor)
                        .frame(height: 1)
                        .padding(.top, 4)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: callout.value)
                            .font(.system(size: compact ? 20 : 23, weight: .bold).monospacedDigit())
                            .foregroundStyle(FridayTheme.foreground)
                        if let detail = callout.detail {
                            Text(verbatim: detail)
                                .font(.system(size: 12))
                                .foregroundStyle(FridayTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }
}

private struct FridayBarTrack: View {
    let ratio: Double
    let fill: Color
    let style: FridayVisualCard.BarStyle

    private var barHeight: CGFloat { style == .rating ? 7 : 22 }
    private var radius: CGFloat { style == .rating ? 3.5 : 6 }

    var body: some View {
        GeometryReader { proxy in
            let fullWidth = max(0, proxy.size.width)
            let fillWidth = ratio > 0 ? max(style == .rating ? 6 : 8, fullWidth * ratio) : 0
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(FridayVisualStyle.trackBackground)
                if fillWidth > 0 {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(fill)
                        .frame(width: min(fullWidth, fillWidth))
                }
            }
        }
        .frame(height: barHeight)
    }
}

private struct FridayFlowCardView: View {
    let card: FridayVisualCard.FlowCard
    let compact: Bool
    private let nodeSpacing: CGFloat = 8

    var body: some View {
        FridayVisualCardContainer(title: card.title, footnote: card.footnote, compact: compact) {
            VStack(spacing: 0) {
                ForEach(Array(card.layers.enumerated()), id: \.offset) { index, layer in
                    if index > 0 {
                        FridayFlowConnectorView(
                            fromCount: card.layers[index - 1].nodes.count,
                            toCount: layer.nodes.count,
                            spacing: nodeSpacing
                        )
                        .frame(height: 24)
                    }
                    layerRow(layer)
                }
            }
        }
    }

    @ViewBuilder
    private func layerRow(_ layer: FridayVisualCard.FlowLayer) -> some View {
        if layer.nodes.count == 1, let node = layer.nodes.first {
            let isCompactSingle = node.subtitle == nil && FridayVisualStyle.visualUnits(node.title) <= 14
            HStack(spacing: 0) {
                if isCompactSingle { Spacer(minLength: 0) }
                nodeView(node, fillWidth: !isCompactSingle)
                    .frame(minWidth: isCompactSingle ? 116 : nil)
                if isCompactSingle { Spacer(minLength: 0) }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .top, spacing: nodeSpacing) {
                ForEach(Array(layer.nodes.enumerated()), id: \.offset) { _, node in
                    nodeView(node, fillWidth: true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func nodeView(_ node: FridayVisualCard.FlowNode, fillWidth: Bool) -> some View {
        let effectiveTone: FridayVisualTone = (node.highlight && node.tone == .neutral) ? .green : node.tone
        let hasAccentTone = effectiveTone != .neutral
        return VStack(spacing: 3) {
            Text(verbatim: node.title)
                .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                .foregroundStyle(hasAccentTone ? FridayVisualStyle.badgeForeground(effectiveTone) : FridayTheme.foreground)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = node.subtitle {
                Text(verbatim: subtitle)
                    .font(.system(size: compact ? 11 : 11.5))
                    .foregroundStyle(hasAccentTone ? FridayVisualStyle.badgeForeground(effectiveTone).opacity(0.82) : FridayTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: fillWidth ? .infinity : nil, maxHeight: .infinity)
        .background(
            hasAccentTone ? FridayVisualStyle.badgeBackground(effectiveTone) : FridayVisualStyle.cellBackground,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    hasAccentTone ? FridayVisualStyle.badgeBorder(effectiveTone) : FridayVisualStyle.cardBorder,
                    lineWidth: hasAccentTone ? 1 : 0.9
                )
        }
    }
}

private struct FridayFlowConnectorView: View {
    let fromCount: Int
    let toCount: Int
    let spacing: CGFloat

    var body: some View {
        Canvas { context, size in
            guard size.width > 1, size.height > 1, fromCount > 0, toCount > 0 else { return }
            let topCenters = centers(count: fromCount, width: size.width)
            let bottomCenters = centers(count: toCount, width: size.width)
            let midY = size.height * 0.5
            let endY = size.height - 3.5
            let stroke = StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
            let color = FridayVisualStyle.connectorStroke

            var path = Path()
            if fromCount == toCount {
                for index in 0..<fromCount {
                    let x = topCenters[index]
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: endY))
                }
            } else {
                for x in topCenters {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: midY))
                }
                let allX = topCenters + bottomCenters
                if let minX = allX.min(), let maxX = allX.max(), maxX - minX > 0.5 {
                    path.move(to: CGPoint(x: minX, y: midY))
                    path.addLine(to: CGPoint(x: maxX, y: midY))
                }
                for x in bottomCenters {
                    path.move(to: CGPoint(x: x, y: midY))
                    path.addLine(to: CGPoint(x: x, y: endY))
                }
            }
            context.stroke(path, with: .color(color), style: stroke)

            for x in bottomCenters {
                var arrow = Path()
                arrow.move(to: CGPoint(x: x - 3.6, y: endY - 3.8))
                arrow.addLine(to: CGPoint(x: x, y: size.height - 0.5))
                arrow.addLine(to: CGPoint(x: x + 3.6, y: endY - 3.8))
                context.stroke(arrow, with: .color(color), style: stroke)
            }
        }
        .accessibilityHidden(true)
    }

    private func centers(count: Int, width: CGFloat) -> [CGFloat] {
        guard count > 1 else { return [width * 0.5] }
        let totalSpacing = spacing * CGFloat(count - 1)
        let nodeWidth = max(1, (width - totalSpacing) / CGFloat(count))
        return (0..<count).map { index in
            nodeWidth * (CGFloat(index) + 0.5) + spacing * CGFloat(index)
        }
    }
}
