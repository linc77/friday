#if os(iOS)
import SwiftUI

struct HealthCoachView: View {
    let analysis: HRVAnalysis?
    let workouts: [Date]
    @State private var coach = HealthCoach.shared
    @State private var settings = false
    @State private var host: HealthCoach.Host?
    @State private var checking = false
    @State private var confirmClear = false
    @State private var confirmHost = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let analysis {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    comparison(analysis, now: .now)
                }
                Divider()
            }
            HStack {
                Label(friday: "Friday 解读", systemImage: "sparkles").font(.headline).foregroundStyle(Color.hrvInk)
                Spacer()
                Button(friday: "解读设置") { settings.toggle() }.font(.subheadline).foregroundStyle(FridayTheme.link)
            }
            Toggle(isOn: Binding(get: { coach.showWorkouts }, set: { value in Task { await coach.setShowWorkouts(value) } })) {
                Text(friday: "标出运动后的恢复时间")
            }
            Text(friday: "读取 Apple 健康中的训练结束时间，在图上标出之后的 30 分钟。此开关只用于本机，不开启模型分享。")
                .font(.footnote).foregroundStyle(.secondary)
            if settings { options }
            if let analysis, coach.mode != .off {
                Button {
                    coach.analyze(analysis)
                } label: {
                    Text(fridayString: coach.busy ? "正在解读…" : "解读现在的状态")
                        .frame(maxWidth: .infinity, minHeight: 24)
                }
                .buttonStyle(FridayButtonStyle(prominent: true)).disabled(coach.busy)
            } else if coach.mode == .off && !settings {
                Text(friday: "自评保存在这台手机上。选择解读方式后，Friday 可以结合你的感受和测量趋势给出建议。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error = coach.error { Text(fridayString: error).font(.footnote).foregroundStyle(.orange) }
            if let report = coach.reports.first {
                reportView(report)
                if coach.reports.count > 1 {
                    DisclosureGroup {
                        ForEach(coach.reports.dropFirst()) { item in
                            Divider().padding(.vertical, 8)
                            reportView(item)
                        }
                    } label: { Text(friday: "之前的解读").font(.subheadline) }
                }
            }
        }
        .hrvPanel()
        .privacySensitive()
        .onAppear { coach.start() }
        .alert(Text(friday: "允许发送健康解读摘要？"), isPresented: $confirmHost, presenting: host) { host in
            Button(friday: "允许使用此模型") { coach.setMode(.host(host)) }
            Button(friday: "取消", role: .cancel) {}
        } message: { host in
            Text(friday: "每次解读时，Friday 主机会向 \(host.name) 发送最新 HRV、个人范围、近 30 分钟内最近的自评和情境、自评统计、近 7 天趋势。若开启额外指标，还会发送最近心率和睡眠、运动等摘要。可随时关闭。")
        }
        .alert(Text(friday: "清除自评和解读？"), isPresented: $confirmClear) {
            Button(friday: "清除", role: .destructive) { coach.clear() }
            Button(friday: "取消", role: .cancel) {}
        } message: { Text(friday: "这将删除本机的自评和解读，并关闭解读与提醒。Apple 健康中的记录会保留。") }
    }

    private func comparison(_ analysis: HRVAnalysis, now: Date) -> some View {
        let history = HealthInsight.compare(coach.records, analysis: analysis, now: now)
        let band = HealthInsight.band(analysis, at: now)
        return VStack(alignment: .leading, spacing: 12) {
            if HealthInsight.recentlyExercised(coach.records, now: now) || workouts.contains(where: { (0..<1800).contains(now.timeIntervalSince($0)) }) {
                Text(friday: "这次记录会排除在压力校准之外。")
            } else if history.matched > 0 {
                Text(friday: "近 28 天有 \(history.matched) 次类似的身体信号，其中 \(history.feltStress) 次你感到有压力。")
                if let high = history.prediction(for: band) {
                    Text(fridayString: high ? "按以往自评，这时你较常感到压力。" : "按以往自评，这时你较常感觉正常或放松。")
                        .foregroundStyle(Color.hrvInk)
                } else if history.matched < 5 {
                    Text(friday: "再记录 \(5 - history.matched) 次类似状态，就可以比较你的感受和平时的身体信号。")
                        .foregroundStyle(.secondary)
                }
            } else if band == nil {
                Text(friday: "当前测量不足，自评仅作记录，不用于校准压力。")
                    .foregroundStyle(.secondary)
            }
            if history.evaluated > 0 {
                Text(friday: "后续 \(history.evaluated) 次自评中，个人判断与自评一致 \(history.personalHits) 次，原始规则一致 \(history.baselineHits) 次。")
            }
        }
        .font(.footnote)
    }

    @ViewBuilder private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch coach.mode {
            case .off: Text(friday: "模型解读已关闭")
            case .local: Text(friday: "当前使用 Apple Intelligence 本机模型")
            case .host(let host): Text(verbatim: host.name)
            }
            if HealthCoach.localAvailable {
                Button(friday: "仅使用本机模型") { coach.setMode(.local) }.buttonStyle(FridayButtonStyle())
            } else {
                Text(friday: "此设备的 Apple Intelligence 暂不可用。").foregroundStyle(.secondary)
            }
            Button(friday: checking ? "正在检查主机…" : "使用 Friday 主机模型") {
                checking = true; coach.error = nil
                Task {
                    defer { checking = false }
                    do { host = try await coach.hostSettings(); confirmHost = true }
                    catch { coach.error = error.localizedDescription }
                }
            }.buttonStyle(FridayButtonStyle()).disabled(checking)
            if coach.mode != .off {
                Button(friday: "关闭模型解读") { coach.setMode(.off) }.foregroundStyle(FridayTheme.link)
                Divider()
                Toggle(isOn: Binding(get: { coach.includeContext }, set: { value in Task { await coach.setContext(value) } })) {
                    Text(friday: "结合心率、睡眠和运动")
                }
                Toggle(isOn: Binding(get: { coach.automatic }, set: coach.setAutomatic)) { Text(friday: "主动解读") }
                Text(friday: "早上 8 点至中午、晚上 8 点至午夜各解读一次，周日晚合并周回顾。白天 HRV 持续偏低 20 分钟也可触发，4 小时内最多一次。实际时间取决于系统唤醒，本机模型需在前台运行。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle(isOn: Binding(get: { coach.reminders }, set: { value in Task { await coach.setReminders(value) } })) {
                Text(friday: "白天随机自评提醒与解读通知")
            }.disabled(coach.scheduling)
            Text(friday: "自评保留 28 天，15 分钟内改选会覆盖上次记录。积累 5 次同类自评后，按你较常记录的感受做判断，并用之后的自评核对。仅保留最近 14 条解读。")
                .font(.footnote).foregroundStyle(.secondary)
            Button(friday: "清除本机自评和解读", role: .destructive) { confirmClear = true }
        }.font(.subheadline)
    }

    private func reportView(_ report: HealthCoach.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(fridayString: report.kind.title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(report.date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: report.text).font(.body).lineSpacing(3).textSelection(.enabled)
            Text(verbatim: report.model).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension HealthInsight.Feeling {
    var title: String {
        switch self {
        case .relaxed: "轻松"
        case .normal: "平稳"
        case .someStress: "有点紧绷"
        case .stressed: "很紧绷"
        case .exercise: "刚运动完"
        }
    }
}
extension HealthInsight.Context {
    var title: String {
        switch self {
        case .work: "工作中"
        case .caffeine: "咖啡"
        case .tired: "有些疲惫"
        case .resting: "休息中"
        case .meeting: "开会"
        case .focus: "专注工作"
        case .shortSleep: "缺觉"
        case .walk: "散步"
        }
    }
}
private extension HealthInsight.Kind {
    var title: String {
        switch self {
        case .now: "即时解读"
        case .sustained: "持续变化"
        case .morning: "晨间恢复"
        case .evening: "今日回顾"
        case .weekly: "本周回顾"
        }
    }
}
#endif
