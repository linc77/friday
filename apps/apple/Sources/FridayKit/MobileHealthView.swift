#if os(iOS)
import SwiftUI

struct MobileHealthView: View {
    let isSelected: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var state = HRVHealthStore.State.loading
    @State private var requesting = false
    @State private var revision = 0
    @State private var hours = 6
    @State private var selected: Date?
    @State private var details = false
    @State private var coach = HealthCoach.shared
    @State private var workouts: [Date] = []
    @State private var workoutReadFailed = false

    private var active: Bool { isSelected && scenePhase == .active && !requesting }
    private var analysis: HRVAnalysis? {
        if case .ready(let day) = state { return day.analysis }
        return nil
    }

    var body: some View {
        Group {
            if case .ready(let day) = state {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    let records = coach.records
                    let timeline = HRVTimeline(day: day, now: .now, hours: hours, records: records,
                                               workouts: coach.showWorkouts ? workouts : [])
                    HRVCanvas(analysis: day.analysis, timeline: timeline, records: records,
                              active: active && !details, hours: $hours, details: $details, selected: $selected)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        status
                        if case .loading = state { EmptyView() }
                        else { Button(friday: "解读设置") { details = true }.padding(.horizontal, 20) }
                    }.padding(16).frame(maxWidth: 600, alignment: .leading)
                }
                .refreshable { revision += 1 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.healthPaper.ignoresSafeArea())
        .privacySensitive()
        .sheet(isPresented: $details) { settings }
        .onAppear { coach.start() }
        .task(id: active ? revision : nil) {
            guard active else { state = .loading; return }
            await HRVHealthStore.shared.observe { result in
                if !Task.isCancelled { state = result }
            }
        }
        .task(id: active && coach.showWorkouts ? revision : nil) {
            workouts = []; workoutReadFailed = false
            guard active, coach.showWorkouts else { return }
            do {
                try await HRVHealthStore.shared.observeWorkouts { result in
                    if !Task.isCancelled { workouts = result }
                }
            } catch { if !Task.isCancelled { workoutReadFailed = true } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .fridayOpenHealth)) { _ in selected = nil }
        .onChange(of: isSelected) { _, visible in if !visible { selected = nil } }
        .onDisappear { state = .loading; workouts = [] }
    }

    @ViewBuilder private var status: some View {
        switch state {
        case .needsAccess:
            message("心率变异性与压力", "允许 Friday 读取 Apple 健康中的 RMSSD，查看最新测量、日内趋势和个人压力估算。") {
                Button(friday: "连接 Apple 健康", action: requestAccess)
                    .buttonStyle(FridayButtonStyle(prominent: true)).disabled(requesting)
            }
        case .empty:
            message("暂未读到 RMSSD", "请确认手表已同步 RMSSD，并在「健康」→ 头像 → App 和服务 → Friday 中检查读取权限。") { retry }
        case .rmssdUnavailable:
            message("此设备暂不支持 RMSSD", "读取 Apple 健康中的 RMSSD 需要 iOS 27 或更高版本。") { EmptyView() }
        case .unsupported:
            message("无法使用 Apple 健康", "这台设备不支持读取健康数据。") { EmptyView() }
        case .failed:
            message("暂时无法读取 RMSSD", "请解锁 iPhone，确认健康数据可用后重试。") { retry }
        case .loading:
            Text(friday: "正在读取心率变异性…").foregroundStyle(.secondary).padding(.vertical)
        case .ready: EmptyView()
        }
    }

    private var settings: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if workoutReadFailed { Text(friday: "训练记录暂时不可用，请解锁后重试。").font(.footnote) }
                    HealthCoachView(analysis: analysis, workouts: workouts)
                    explanation
                    Button(friday: "重新读取") { details = false; revision += 1 }.padding(.horizontal, 6)
                }.padding(16).frame(maxWidth: 620, alignment: .leading)
            }
            .background(FridayTheme.canvas.ignoresSafeArea())
            .navigationTitle(Text(friday: "健康"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(friday: "完成") { details = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var retry: some View {
        Button(friday: "重试") { state = .loading; revision += 1 }
            .buttonStyle(FridayButtonStyle(prominent: true))
    }

    private func requestAccess() {
        requesting = true
        Task {
            defer { requesting = false }
            do { try await HRVHealthStore.shared.requestAccess() }
            catch { state = .failed }
        }
    }

    private func message(_ title: String, _ detail: String, @ViewBuilder action: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            FridaySymbolImage(systemName: FridaySection.health.icon)
                .font(.largeTitle).foregroundStyle(Color.hrvInk).accessibilityHidden(true)
            Text(fridayString: title).font(.title2.bold())
            Text(fridayString: detail).font(.body).lineSpacing(4)
            action()
        }
        .hrvPanel()
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(friday: "压力估算仅供参考。运动、睡眠和呼吸都会影响 HRV，无法单凭它判断心理压力。")
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    Text(friday: "只使用同一来源的 RMSSD 自动测量记录。")
                    Text(friday: "RMSSD 反映相邻心跳间隔的变化，单位为毫秒。")
                    Text(friday: "取过去 28 天相同时刻前后 90 分钟内每天的中位数，至少有 7 天记录后，用中间 50% 作为你的平时范围。")
                    Text(friday: "大数字和曲线显示每次实际读数。高于、落在或低于蓝色范围，分别标为轻松、平稳或紧绷。变化百分比以范围中点为准。")
                    Text(friday: "彩条按时间排列。三档占比只统计可判断的时段，空档、恢复和测量不足的时间不计入。")
                    Text(friday: "补记只标在选中的时间，不用于核对预测。")
                    Text(friday: "近 15 分钟内至少有两次相隔 1 分钟以上的测量时，HRV 中位数低于平时范围提示压力可能偏高，高于范围提示可能偏低。")
                    Text(friday: "测量频率由手表决定。打开本页时，Apple 健康中的新记录会自动显示。")
                }.padding(.top, 6)
            } label: {
                Text(friday: "如何估算压力").font(.subheadline.weight(.medium)).foregroundStyle(FridayTheme.foreground)
            }
            Label(friday: "默认在本机计算。只有授权主机解读后，才会把压力摘要发给 Friday 主机和指定模型。", systemImage: "lock")
        }
        .font(.footnote).foregroundStyle(.secondary).lineSpacing(3).padding(.horizontal, 6)
    }
}

/// Keep cursor state below the prepared timeline. Moving a finger never queries HealthKit,
/// regenerates the reference history, writes a check-in or calls a model.
private struct HRVCanvas: View {
    let analysis: HRVAnalysis
    let timeline: HRVTimeline
    let records: [HealthInsight.CheckIn]
    let active: Bool
    @Binding var hours: Int
    @Binding var details: Bool
    @Binding var selected: Date?
    @Environment(\.fridayMobileLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let pad = min(27, max(15, size.width * 0.041))
            let wide = size.width >= 625 && typeSize <= .xLarge
            let compact = size.height < 590 || (layout.hasVerticalBar && !wide)
            let focus = HRVFocus(timeline: timeline, selected: selected, records: records, analysis: analysis)
            ViewThatFits(in: .vertical) {
                page(focus, wide: wide, compact: compact, pad: pad, width: size.width)
                ScrollView {
                    page(focus, wide: wide, compact: false, pad: pad, width: size.width)
                        .frame(minHeight: size.height)
                }
            }
        }
        .onChange(of: timeline.start, initial: true) { _, start in
            if let selected, selected < start || selected > timeline.now { self.selected = nil }
        }
        .onChange(of: analysis.latest.sourceID) { _, _ in selected = nil }
    }

    private func page(_ focus: HRVFocus, wide: Bool, compact: Bool, pad: CGFloat, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: compact ? 4 : 9) {
                HRVHeader(focus: focus, hours: $hours, selected: $selected, compact: compact,
                          expanded: width >= 510 && !typeSize.isAccessibilitySize, active: active)
                HRVPlot(timeline: timeline, point: focus.point, selected: $selected)
                    .frame(minHeight: 112, idealHeight: compact ? 135 : 180, maxHeight: .infinity)
                    .layoutPriority(-1)
                HRVOverview(timeline: timeline, selected: $selected, width: width - 2 * pad)
            }
            .padding(.horizontal, pad).padding(.top, compact ? 4 : 11).padding(.bottom, compact ? 4 : 10)
            Divider()
            HRVFeedback(focus: focus, timeline: timeline, analysis: analysis, wide: wide, details: $details)
                .padding(.horizontal, pad).padding(.vertical, compact ? 6 : 14)
                .background(FridayTheme.foreground.opacity(0.024))
        }
        .foregroundStyle(FridayTheme.foreground)
    }
}

private struct HRVHeader: View {
    let focus: HRVFocus
    @Binding var hours: Int
    @Binding var selected: Date?
    let compact: Bool
    let expanded: Bool
    let active: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var digits: CGFloat = 54

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { status.fixedSize(); Spacer(minLength: 0); picker.fixedSize() }
                VStack(alignment: .leading, spacing: 0) { status; picker }
            }
            HStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: focus.reading.map { hrvNumber($0.milliseconds) } ?? "—")
                        .font(.system(size: digits * (compact ? 0.86 : 1), weight: .semibold, design: .rounded))
                        .tracking(-1.5).monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                    if focus.reading != nil { Text(verbatim: "ms").font(.body.weight(.medium)).foregroundStyle(.secondary) }
                }.accessibilityElement(children: .combine).layoutPriority(1)
                HRVThreads(zone: focus.zone, focus: min(1, max(-1, (focus.point?.deviation ?? 0) * 3)), visible: active)
                    .frame(maxWidth: .infinity).frame(height: compact ? 56 : 75)
                if expanded {
                    delta.padding(.horizontal, 12).padding(.vertical, 6)
                        .background(focus.zone.color.opacity(0.1), in: Capsule())
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { timestamp.fixedSize(); Spacer(minLength: 0); usual.fixedSize() }
                VStack(alignment: .leading, spacing: 2) { timestamp; usual }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit().padding(.vertical, 4)
        }
    }

    private var status: some View {
        HStack(spacing: 7) {
            Circle().fill(focus.zone.color).frame(width: 10, height: 10)
            Text(fridayString: focus.stale && !focus.recovering ? "上次测量" : focus.zone.title).font(.headline)
            if selected != nil {
                Button { selected = nil } label: {
                    HStack(spacing: 3) {
                        Text(friday: "此刻")
                        FridaySymbolImage(systemName: "arrow.clockwise")
                    }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(Text(friday: "回到此刻"))
            }
        }
    }

    private var picker: some View {
        HStack(spacing: 0) {
            ForEach([1, 6, 24], id: \.self) { value in
                let picked = value == hours
                Button { hours = value } label: {
                    Text(verbatim: "\(value)h").font(.system(.footnote, design: .rounded, weight: .semibold))
                        .foregroundStyle(picked ? Color.healthPaper : FridayTheme.foreground.opacity(0.7))
                        .frame(minWidth: expanded ? 51 : 44, minHeight: 25)
                        .background(picked ? FridayTheme.foreground : .clear, in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(Text(friday: "\(value) 小时"))
                    .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .padding(.horizontal, 3)
        .background { Capsule().fill(Color.primary.opacity(0.055)).padding(.vertical, 6) }
        .accessibilityElement(children: .contain).accessibilityLabel(Text(friday: "时间范围"))
    }

    private var timestamp: some View {
        HStack(spacing: 6) {
            if Calendar.current.isDateInYesterday(focus.date) { Text(friday: "昨天") }
            else if !Calendar.current.isDateInToday(focus.date) { Text(focus.date, format: .dateTime.month().day()) }
            Text(verbatim: focus.date.healthTime)
            if !expanded { Text(verbatim: "·"); delta }
        }
    }

    @ViewBuilder private var usual: some View {
        if let range = focus.point?.range {
            Text(friday: "平时 \(hrvNumber(range.lowerBound))–\(hrvNumber(range.upperBound)) ms")
        }
    }

    private var delta: some View {
        Group {
            switch focus.zone {
            case .relaxed, .tense:
                let change = abs(focus.point?.deviation ?? 0) * 100
                let percent = change < 0.5 ? "<1%" : change.formatted(.number.precision(.fractionLength(0))) + "%"
                if focus.zone == .relaxed { Text(friday: "高于平时 \(percent)") }
                else { Text(friday: "低于平时 \(percent)") }
            case .steady: Text(friday: "平时水平")
            case .recovery: Text(friday: "运动后 30 分钟")
            case .insufficient, .gap: Text(friday: "暂停判断")
            }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(focus.zone.ink)
    }
}

extension Color {
    static var healthPaper: Color { FridayTheme.adaptive(light: 0xFFFFFF, dark: 0x17191E, midnight: 0x131726) }
    static var hrvInk: Color { FridayTheme.adaptive(light: 0x00645C, dark: 0x72E4CF) }
}

extension HRVTimeline.Zone {
    var ink: Color {
        switch self {
        case .relaxed: FridayTheme.adaptive(light: 0x087448, dark: 0x64E4B2)
        case .steady: FridayTheme.adaptive(light: 0x1666AE, dark: 0x84C4FF)
        case .tense: FridayTheme.adaptive(light: 0xBA3046, dark: 0xFF8899)
        default: FridayTheme.foreground.opacity(0.72)
        }
    }
}

extension View {
    func hrvPanel() -> some View {
        padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(FridayTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

func hrvNumber(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(1)))
}
#endif
