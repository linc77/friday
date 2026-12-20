#if os(iOS)
import SwiftUI

struct HRVOverview: View {
    let timeline: HRVTimeline
    @Binding var selected: Date?
    let width: CGFloat
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Canvas { context, size in
                for span in timeline.spans {
                    let left = timeline.fraction(span.start) * size.width
                    let width = span.duration / timeline.duration * size.width
                    let rect = CGRect(x: left, y: 0, width: max(0, width - 0.6), height: size.height)
                    let opacity = switch span.zone {
                    case .gap: 0.09
                    case .insufficient: 0.29
                    case .steady: 0.7
                    default: 0.96
                    }
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(span.zone.color.opacity(opacity)))
                }
            }.frame(height: 6).clipShape(Capsule()).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { legend.fixedSize(); Spacer(minLength: 0); extra.fixedSize() }
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) { legend; extra }
                } else { legend }
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(minHeight: 30)
            if timeline.events.isEmpty {
                Text(friday: "这段时间没有持续变化").font(.caption).foregroundStyle(.secondary).frame(minHeight: 40)
            } else {
                let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 6))
                row {
                    ForEach(timeline.events, id: \.span.start) { event in
                        eventButton(event)
                    }
                }
            }
        }
    }

    private var legend: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(spacing: width < 350 ? 10 : 17))
        return layout {
            ForEach([HRVTimeline.Zone.relaxed, .steady, .tense], id: \.self) { zone in
                HStack(spacing: 4) {
                    Circle().fill(zone.color).frame(width: 7, height: 7)
                    Text(fridayString: zone.title)
                    if let pct = timeline.shares[zone] { Text(verbatim: "\(pct)%") }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private var extra: some View {
        if timeline.gapMinutes > 0 { Text(friday: "空档 \(timeline.gapMinutes) 分钟") }
        else if !timeline.recovery.isEmpty { Text(friday: "运动恢复") }
        else if let interval = HRVAnalysis.medianIntervalMinutes(timeline.points.map(\.reading)) {
            Text(friday: "约 \(hrvNumber(interval)) 分钟一次")
        }
    }

    private func eventButton(_ event: HRVTimeline.Event) -> some View {
        let span = event.span
        let zone = span.zone
        let isActive = selected.map { $0 == event.target || ($0 > span.start && $0 < span.end) } ?? false
        let title = zone == .gap ? "空档" : zone == .recovery ? "运动恢复" : zone.title
        let minutes = Int((span.duration / 60).rounded())
        let compact = width < 470 || typeSize > .large
        return Button { selected = event.target } label: {
            HStack(spacing: compact ? 4 : 6) {
                Circle().fill(zone.color).frame(width: 7, height: 7)
                Text(verbatim: span.start.healthTime).monospacedDigit()
                Text(fridayString: title)
                if !compact { Text(verbatim: "\(minutes)m").foregroundStyle(.secondary) }
            }
            .font(.caption.weight(isActive ? .semibold : .medium))
            .lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(isActive ? zone.ink : FridayTheme.foreground)
            .padding(.horizontal, compact ? 6 : 12)
            .frame(maxWidth: compact && timeline.events.count > 1 ? .infinity : nil, minHeight: 32)
            .background(isActive ? zone.color.opacity(0.13) : FridayTheme.foreground.opacity(0.045), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityValue(Text(friday: "约 \(minutes) 分钟"))
    }
}

struct HRVFeedback: View {
    let focus: HRVFocus
    let timeline: HRVTimeline
    let analysis: HRVAnalysis
    let wide: Bool
    @Binding var details: Bool
    @State private var coach = HealthCoach.shared
    @State private var addingContext = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private let tags: [HealthInsight.Context] = [.meeting, .focus, .caffeine, .shortSleep, .walk]
    private var enabled: Bool { focus.point != nil && !focus.stale }
    private var contextVisible: Bool { addingContext && enabled && focus.record != nil }

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        layout {
            Button { details = true } label: {
                HStack(alignment: .center, spacing: 10) {
                    FridayMark(size: 32)
                    observation.font(.footnote).lineSpacing(4).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    FridaySymbolImage(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint(Text(friday: "查看解读、设置和估算说明"))
            if wide { Divider().frame(height: 68) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    prompt.foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    if enabled, let record = focus.record, record.feeling != .exercise {
                        Button { addingContext.toggle() } label: {
                            Text(fridayString: contextVisible ? "完成" : "情境").fontWeight(.medium)
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(focus.zone.ink)
                    }
                }.font(.caption).frame(minHeight: 44).padding(.vertical, -6)
                if typeSize > .xxLarge {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 5)], spacing: 3) { actions }
                } else {
                    HStack(spacing: 4) { actions }
                }
            }.frame(minWidth: wide ? 305 : nil, maxWidth: .infinity)
        }
        .onChange(of: focus.point?.date) { _, _ in addingContext = false }
        .onChange(of: focus.historical) { _, _ in addingContext = false }
    }

    @ViewBuilder private var actions: some View {
        if contextVisible, let item = focus.record {
            ForEach(tags, id: \.self) { tag in
                pill(tag.title, active: item.context == tag, zone: focus.zone) {
                    coach.annotate(item, with: tag)
                    addingContext = false
                }
            }
        } else {
            ForEach(HealthInsight.Feeling.allCases, id: \.self) { feeling in
                let chosen = enabled && focus.record?.feeling == feeling
                pill(feeling.title, active: chosen, zone: feeling.zone) {
                    let saved = coach.record(feeling, replacing: focus.record, analysis: analysis,
                                             historical: focus.historical ? focus.date : nil, recovering: focus.recovering)
                    addingContext = saved && !chosen && feeling != .exercise
                }
            }
        }
    }

    private func pill(_ title: String, active: Bool, zone: HRVTimeline.Zone, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(fridayString: title).font(.caption.weight(active ? .semibold : .medium))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.8)
                .foregroundStyle(active ? zone.ink : FridayTheme.foreground)
                .padding(.horizontal, 4).frame(minWidth: 44, maxWidth: .infinity, minHeight: 33)
                .background(active ? zone.color.opacity(0.14) : Color.healthPaper, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle()).opacity(enabled ? 1 : 0.4)
        }.buttonStyle(.plain).disabled(!enabled).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var prompt: Text {
        guard enabled else { return Text(friday: "等有新记录再来校准") }
        if let record = focus.record {
            if contextVisible { return Text(friday: "已记下「\(Text(fridayString: record.feeling.title))」· 情境可选") }
            if let tag = record.context { return Text(friday: "\(focus.date.healthTime) · \(Text(fridayString: tag.title))") }
        }
        return focus.historical ? Text(friday: "补充 \(focus.date.healthTime) 的感受") : Text(friday: "现在感觉怎么样？")
    }

    private var observation: Text {
        if let error = coach.error, error == "本机记录保存失败，请重试。" || error == "请解锁后重试。" {
            return Text(fridayString: error)
        }
        if focus.zone == .recovery { return Text(friday: "刚运动完，先留半小时给身体恢复。这段时间暂停判断。") }
        if focus.stale { return Text(friday: "最近 15 分钟没有新测量，暂不估算压力。") }
        guard let point = focus.point else { return Text(friday: "这段时间没有收到记录，先留白。") }
        if let record = focus.record {
            return Text(friday: "\(record.at.healthTime) 你记下的感受是「\(Text(fridayString: record.feeling.title))」。")
        }
        switch focus.zone {
        case .insufficient:
            if point.range == nil { return Text(friday: "这个时段已有 \(point.reference.days) 天记录，满 7 天就能看出你的平时范围。") }
            return Text(friday: "再等一次测量。近 15 分钟的记录还不够判断。")
        case .relaxed: return Text(friday: "\(point.date.healthTime) 的读数高于平时。还记得那会儿在做什么吗？")
        case .tense: return Text(friday: "\(point.date.healthTime) 的读数低于平时。你当时感觉怎么样？")
        case .steady:
            if !focus.historical, let change = timeline.events.last(where: { $0.span.end <= point.date }), change.span.zone == .tense {
                return Text(friday: "\(change.span.start.healthTime) 那段读数偏低，最近一次已经回到平时范围。")
            }
            return Text(friday: "\(point.date.healthTime) 的读数落在你这个时段的平时范围内。")
        case .gap, .recovery: return Text(friday: "暂停判断")
        }
    }
}

private extension HealthInsight.Feeling {
    var zone: HRVTimeline.Zone {
        switch self {
        case .relaxed: .relaxed
        case .normal: .steady
        case .someStress, .stressed: .tense
        case .exercise: .recovery
        }
    }
}
#endif
