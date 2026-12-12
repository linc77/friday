import Foundation

enum FridayVisualTone: String, Equatable, Sendable {
    case neutral, blue, green, amber, purple, red

    init(parsing raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "blue", "cyan", "sky", "indigo", "accent", "primary": self = .blue
        case "green", "emerald", "teal", "mint", "success": self = .green
        case "amber", "orange", "yellow", "gold", "warning": self = .amber
        case "purple", "violet", "pink", "magenta": self = .purple
        case "red", "rose", "crimson", "danger", "error": self = .red
        default: self = .neutral
        }
    }
}

enum FridayVisualCard: Equatable, Sendable {
    case tiers(TiersCard)
    case metrics(MetricsCard)
    case bars(BarsCard)
    case flow(FlowCard)

    struct TiersCard: Equatable, Sendable {
        let title: String?
        let footnote: String?
        let items: [TierItem]
    }

    struct TierItem: Equatable, Sendable {
        let badge: String
        let title: String
        let subtitle: String?
        let tone: FridayVisualTone
    }

    struct MetricsCard: Equatable, Sendable {
        let title: String?
        let footnote: String?
        let items: [MetricItem]
    }

    struct MetricItem: Equatable, Sendable {
        let label: String
        let value: String
        let detail: String?
        let tone: FridayVisualTone
    }

    enum BarStyle: String, Equatable, Sendable {
        case bar
        case rating
    }

    struct BarCallout: Equatable, Sendable {
        let value: String
        let detail: String?
    }

    struct BarItem: Equatable, Sendable {
        let label: String
        let value: Double
        let displayValue: String
        let tone: FridayVisualTone?
        let highlight: Bool
    }

    struct BarsCard: Equatable, Sendable {
        let title: String?
        let footnote: String?
        let style: BarStyle
        let maxValue: Double
        let items: [BarItem]
        let callout: BarCallout?
    }

    struct FlowNode: Equatable, Sendable {
        let title: String
        let subtitle: String?
        let tone: FridayVisualTone
        let highlight: Bool
    }

    struct FlowLayer: Equatable, Sendable {
        let nodes: [FlowNode]
    }

    struct FlowCard: Equatable, Sendable {
        let title: String?
        let footnote: String?
        let layers: [FlowLayer]
    }
}

enum FridayVisualCardParser {
    private static let languageAliases: [String: String?] = [
        "friday-ui": nil,
        "friday-viz": nil,
        "friday-card": nil,
        "friday-tiers": "tiers",
        "friday-metrics": "metrics",
        "friday-bars": "bars",
        "friday-rating": "rating",
        "friday-flow": "flow",
    ]

    static func isVisualFence(language: String) -> Bool {
        languageAliases.keys.contains(normalizedLanguage(language))
    }

    static func parse(language: String, source: String) -> FridayVisualCard? {
        let normalized = normalizedLanguage(language)
        guard let aliasType = languageAliases[normalized] else { return nil }
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 64_000 else { return nil }
        let sanitized = stripTrailingCommas(trimmed)
        guard let data = sanitized.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawCard.self, from: data) else {
            return nil
        }
        let kind = (clean(raw.type) ?? aliasType ?? "").lowercased()
        let title = clean(raw.title)
        let footnote = clean(raw.footnote)

        switch kind {
        case "tiers", "tier", "levels":
            let items = (raw.items ?? []).prefix(12).compactMap { item -> FridayVisualCard.TierItem? in
                guard let badge = clean(item.badge ?? item.tag ?? item.label),
                      let itemTitle = clean(item.title ?? item.name) else { return nil }
                return FridayVisualCard.TierItem(
                    badge: badge,
                    title: itemTitle,
                    subtitle: clean(item.subtitle ?? item.detail ?? item.description),
                    tone: FridayVisualTone(parsing: item.tone ?? item.color)
                )
            }
            guard !items.isEmpty else { return nil }
            return .tiers(.init(title: title, footnote: footnote, items: items))

        case "metrics", "metric", "kpi", "stats":
            let items = (raw.items ?? []).prefix(12).compactMap { item -> FridayVisualCard.MetricItem? in
                guard let label = clean(item.label ?? item.title ?? item.name),
                      let value = clean(item.value?.stringValue) else { return nil }
                return FridayVisualCard.MetricItem(
                    label: label,
                    value: value,
                    detail: clean(item.detail ?? item.subtitle ?? item.description),
                    tone: FridayVisualTone(parsing: item.tone ?? item.color)
                )
            }
            guard !items.isEmpty else { return nil }
            return .metrics(.init(title: title, footnote: footnote, items: items))

        case "bars", "bar", "rating", "ratings", "scores":
            let style: FridayVisualCard.BarStyle = (kind == "rating" || kind == "ratings" || kind == "scores" || clean(raw.style)?.lowercased() == "rating") ? .rating : .bar
            let unit = clean(raw.unit)
            let items = (raw.items ?? []).prefix(16).compactMap { item -> FridayVisualCard.BarItem? in
                guard let label = clean(item.label ?? item.title ?? item.name),
                      let numeric = item.value?.numericValue,
                      numeric.isFinite, numeric >= 0 else { return nil }
                let explicitDisplay = clean(item.displayValue)
                let fallbackDisplay: String
                if let explicitDisplay {
                    fallbackDisplay = explicitDisplay
                } else if let rawString = clean(item.value?.rawString), rawString != formatNumber(numeric) {
                    fallbackDisplay = rawString
                } else if let unit {
                    fallbackDisplay = unit.hasPrefix("%") || unit.hasPrefix("倍") ? "\(formatNumber(numeric))\(unit)" : "\(formatNumber(numeric)) \(unit)"
                } else {
                    fallbackDisplay = formatNumber(numeric)
                }
                let parsedTone = clean(item.tone ?? item.color).map { FridayVisualTone(parsing: $0) }
                return FridayVisualCard.BarItem(
                    label: label,
                    value: numeric,
                    displayValue: fallbackDisplay,
                    tone: parsedTone,
                    highlight: item.highlight ?? false
                )
            }
            guard !items.isEmpty else { return nil }
            let highest = items.map(\.value).max() ?? 1
            let explicitMax = raw.max ?? raw.maxValue
            let resolvedMax: Double
            if let explicitMax, explicitMax.isFinite, explicitMax > 0 {
                resolvedMax = max(explicitMax, highest)
            } else if style == .rating {
                if highest <= 10 { resolvedMax = 10 }
                else if highest <= 100 { resolvedMax = 100 }
                else { resolvedMax = max(highest, 1) }
            } else {
                resolvedMax = max(highest, 0.0001)
            }
            let callout: FridayVisualCard.BarCallout? = raw.callout.flatMap { value in
                guard let headline = clean(value.value?.stringValue ?? value.title) else { return nil }
                return .init(value: headline, detail: clean(value.detail ?? value.subtitle ?? value.description))
            }
            return .bars(.init(title: title, footnote: footnote, style: style, maxValue: resolvedMax, items: items, callout: callout))

        case "flow", "architecture", "diagram":
            let layers = (raw.layers ?? []).prefix(8).compactMap { layer -> FridayVisualCard.FlowLayer? in
                let nodes = layer.nodes.prefix(4).compactMap { node -> FridayVisualCard.FlowNode? in
                    guard let nodeTitle = clean(node.title ?? node.label ?? node.name) else { return nil }
                    return FridayVisualCard.FlowNode(
                        title: nodeTitle,
                        subtitle: clean(node.subtitle ?? node.detail ?? node.description),
                        tone: FridayVisualTone(parsing: node.tone ?? node.color),
                        highlight: node.highlight ?? false
                    )
                }
                return nodes.isEmpty ? nil : FridayVisualCard.FlowLayer(nodes: nodes)
            }
            guard layers.count >= 2 else { return nil }
            return .flow(.init(title: title, footnote: footnote, layers: layers))

        default:
            return nil
        }
    }

    private static func normalizedLanguage(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func formatNumber(_ value: Double) -> String {
        if value.rounded() == value, abs(value) < 1_000_000_000 {
            return String(Int(value))
        }
        let rounded = (value * 100).rounded() / 100
        if rounded.rounded() == rounded {
            return String(Int(rounded))
        }
        return String(format: "%g", rounded)
    }

    /// Removes trailing commas before `]` or `}` outside string literals so minor LLM JSON glitches still parse.
    static func stripTrailingCommas(_ input: String) -> String {
        let chars = Array(input)
        var output: [Character] = []
        output.reserveCapacity(chars.count)
        var inString = false
        var escaped = false
        var index = 0

        while index < chars.count {
            let ch = chars[index]
            if inString {
                output.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                index += 1
                continue
            }

            if ch == "\"" {
                inString = true
                output.append(ch)
                index += 1
                continue
            }

            if ch == "," {
                var lookahead = index + 1
                while lookahead < chars.count && chars[lookahead].isWhitespace {
                    lookahead += 1
                }
                if lookahead < chars.count && (chars[lookahead] == "}" || chars[lookahead] == "]") {
                    index += 1
                    continue
                }
            }

            output.append(ch)
            index += 1
        }
        return String(output)
    }

    private struct FlexibleValue: Decodable {
        let number: Double?
        let rawString: String?

        var stringValue: String? {
            if let rawString { return rawString }
            if let number { return FridayVisualCardParser.formatNumber(number) }
            return nil
        }

        var numericValue: Double? {
            if let number { return number }
            guard let rawString else { return nil }
            let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Double(trimmed) { return direct }
            // Extract leading numeric token from values like "39.0%" or "110 t/s".
            let pattern = #"^[+-]?\d+(?:\.\d+)?"#
            if let range = trimmed.range(of: pattern, options: .regularExpression) {
                return Double(trimmed[range])
            }
            return nil
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let doubleValue = try? container.decode(Double.self) {
                number = doubleValue
                rawString = nil
            } else if let intValue = try? container.decode(Int.self) {
                number = Double(intValue)
                rawString = nil
            } else if let stringValue = try? container.decode(String.self) {
                number = nil
                rawString = stringValue
            } else {
                number = nil
                rawString = nil
            }
        }
    }

    private struct RawItem: Decodable {
        let badge: String?
        let tag: String?
        let label: String?
        let name: String?
        let title: String?
        let subtitle: String?
        let detail: String?
        let description: String?
        let tone: String?
        let color: String?
        let value: FlexibleValue?
        let displayValue: String?
        let highlight: Bool?
    }

    private struct RawCallout: Decodable {
        let value: FlexibleValue?
        let title: String?
        let detail: String?
        let subtitle: String?
        let description: String?
    }

    private struct RawFlowNode: Decodable {
        let title: String?
        let label: String?
        let name: String?
        let subtitle: String?
        let detail: String?
        let description: String?
        let tone: String?
        let color: String?
        let highlight: Bool?
    }

    private struct RawFlowLayer: Decodable {
        let nodes: [RawFlowNode]

        init(from decoder: Decoder) throws {
            if let array = try? decoder.singleValueContainer().decode([RawFlowNode].self) {
                nodes = array
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            nodes = (try? container.decode([RawFlowNode].self, forKey: .nodes)) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case nodes
        }
    }

    private struct RawCard: Decodable {
        let type: String?
        let title: String?
        let footnote: String?
        let style: String?
        let unit: String?
        let max: Double?
        let maxValue: Double?
        let items: [RawItem]?
        let callout: RawCallout?
        let layers: [RawFlowLayer]?
    }
}
