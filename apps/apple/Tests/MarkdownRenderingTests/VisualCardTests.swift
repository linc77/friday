import XCTest
@testable import FridayKit

final class VisualCardTests: XCTestCase {
    func testParsesTiersMetricsBarsAndFlowFromMarkdownFences() throws {
        let markdown = #"""
        ```friday-ui
        {
          "type": "tiers",
          "title": "Gemini 4 系列的三个主要能力档位",
          "items": [
            { "badge": "Carbon", "tone": "neutral", "title": "深度智能", "subtitle": "高难度推理" },
            { "badge": "Neon", "tone": "green", "title": "智能与效率的平衡", "subtitle": "企业 Agent、编程" },
            { "badge": "Hydrogen", "tone": "blue", "title": "快速执行", "subtitle": "低延迟" }
          ]
        }
        ```

        ```friday-ui
        {
          "type": "metrics",
          "items": [
            { "label": "输入价格 / 百万 Token", "value": "$3" },
            { "label": "上下文窗口", "value": "1M", "detail": "输入输出共享", "tone": "blue" }
          ]
        }
        ```

        ```friday-ui
        {
          "type": "bars",
          "title": "同一个 Neon 模型在 SWE-sweep 上的表现",
          "items": [
            { "label": "Mini-SWE", "value": 12.8, "displayValue": "12.8%", "tone": "neutral" },
            { "label": "Antigravity", "value": 39.0, "displayValue": "39.0%", "tone": "blue", "highlight": true }
          ],
          "callout": { "value": "3.05 倍", "detail": "不同 Harness 下的评测成绩之比" },
          "footnote": "来源：Google 官方博客"
        }
        ```

        ```friday-ui
        {
          "type": "flow",
          "layers": [
            { "nodes": [{ "title": "用户任务" }] },
            { "nodes": [{ "title": "Neon / Orchestrator", "subtitle": "规划 · 调度", "tone": "green", "highlight": true }] },
            { "nodes": [{ "title": "轻量模型" }, { "title": "Neon", "tone": "blue" }, { "title": "旗舰模型" }] }
          ],
          "footnote": "建议的模型分工架构"
        }
        ```
        """#

        let blocks = MarkdownBlocks.parse(markdown)
        let fences = blocks.compactMap { block -> MarkdownFence? in
            if case .code(let fence) = block { return fence }
            return nil
        }
        XCTAssertEqual(fences.count, 4)

        let cards = fences.compactMap { FridayVisualCardParser.parse(language: $0.language, source: $0.text) }
        XCTAssertEqual(cards.count, 4)

        guard case .tiers(let tiers) = cards[0] else { return XCTFail("Expected tiers card") }
        XCTAssertEqual(tiers.title, "Gemini 4 系列的三个主要能力档位")
        XCTAssertEqual(tiers.items.map(\.badge), ["Carbon", "Neon", "Hydrogen"])
        XCTAssertEqual(tiers.items.map(\.tone), [.neutral, .green, .blue])

        guard case .metrics(let metrics) = cards[1] else { return XCTFail("Expected metrics card") }
        XCTAssertEqual(metrics.items.count, 2)
        XCTAssertEqual(metrics.items[0].value, "$3")
        XCTAssertEqual(metrics.items[1].detail, "输入输出共享")

        guard case .bars(let bars) = cards[2] else { return XCTFail("Expected bars card") }
        XCTAssertEqual(bars.style, .bar)
        XCTAssertEqual(bars.maxValue, 39.0, accuracy: 0.001)
        XCTAssertEqual(bars.items.map(\.displayValue), ["12.8%", "39.0%"])
        XCTAssertEqual(bars.callout?.value, "3.05 倍")
        XCTAssertEqual(bars.footnote, "来源：Google 官方博客")

        guard case .flow(let flow) = cards[3] else { return XCTFail("Expected flow card") }
        XCTAssertEqual(flow.layers.count, 3)
        XCTAssertEqual(flow.layers[2].nodes.count, 3)
        XCTAssertEqual(flow.layers[1].nodes[0].tone, .green)
    }

    func testSupportsLanguageAliasesTrailingCommasAndFlexibleValues() throws {
        let trailingCommaRating = #"""
        {
          "title": "综合评价",
          "items": [
            { "label": "综合智能", "value": 9.3, },
            { "label": "上下文", "value": "9.8", },
          ],
          "footnote": "包含逗号和括号的字符串 ,} 必须完整保留",
        }
        """#

        XCTAssertTrue(FridayVisualCardParser.isVisualFence(language: "friday-rating"))
        let ratingCard = try XCTUnwrap(FridayVisualCardParser.parse(language: "friday-rating", source: trailingCommaRating))
        guard case .bars(let rating) = ratingCard else { return XCTFail("Expected rating bars card") }
        XCTAssertEqual(rating.style, .rating)
        XCTAssertEqual(rating.maxValue, 10, accuracy: 0.001)
        XCTAssertEqual(rating.items.map(\.value), [9.3, 9.8])
        XCTAssertEqual(rating.footnote, "包含逗号和括号的字符串 ,} 必须完整保留")

        let stringNumbersBar = #"""
        {
          "items": [
            { "label": "Neon", "value": "110 t/s", "tone": "sky" },
            { "label": "Carbon", "value": "57 t/s", "tone": "gray" }
          ]
        }
        """#
        let barCard = try XCTUnwrap(FridayVisualCardParser.parse(language: "friday-bars", source: stringNumbersBar))
        guard case .bars(let speed) = barCard else { return XCTFail("Expected speed bars card") }
        XCTAssertEqual(speed.items.map(\.value), [110, 57])
        XCTAssertEqual(speed.items.map(\.displayValue), ["110 t/s", "57 t/s"])
        XCTAssertEqual(speed.items.map(\.tone), [.blue, .neutral])

        let shorthandFlow = #"""
        {
          "type": "flow",
          "layers": [
            [{ "title": "输入" }],
            [{ "title": "处理 A" }, { "title": "处理 B" }]
          ]
        }
        """#
        let flowCard = try XCTUnwrap(FridayVisualCardParser.parse(language: "friday-ui", source: shorthandFlow))
        guard case .flow(let flow) = flowCard else { return XCTFail("Expected flow card") }
        XCTAssertEqual(flow.layers.map(\.nodes.count), [1, 2])
    }

    func testRejectsMalformedOrInvalidVisualCardsForFallback() {
        XCTAssertFalse(FridayVisualCardParser.isVisualFence(language: "json"))
        XCTAssertNil(FridayVisualCardParser.parse(language: "friday-ui", source: "{ incomplete json"))
        XCTAssertNil(FridayVisualCardParser.parse(language: "friday-ui", source: #"{"type":"tiers","items":[]}"#))
        XCTAssertNil(FridayVisualCardParser.parse(language: "friday-ui", source: #"{"type":"bars","items":[{"label":"Neg","value":-5}]}"#))
        XCTAssertNil(FridayVisualCardParser.parse(language: "friday-ui", source: #"{"type":"flow","layers":[{"nodes":[{"title":"Only one layer"}]}]}"#))
        XCTAssertNil(FridayVisualCardParser.parse(language: "friday-ui", source: #"{"type":"unknown","items":[{"title":"A"}]}"#))
    }
}
