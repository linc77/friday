#if os(iOS)
import CryptoKit
import HealthKit
import SwiftUI
import UserNotifications
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor
@Observable
final class HealthCoach {
    static let shared = HealthCoach()
    struct Host: Codable, Equatable {
        let scope: String
        let provider: String
        let model: String
        let destination: String
        let generation: Int
        var name: String { "\(provider) · \(model)" }
    }
    enum Mode: Codable, Equatable { case off, local, host(Host) }
    struct Report: Codable, Identifiable {
        let id: UUID
        let date: Date
        let kind: HealthInsight.Kind
        let model: String
        let text: String
    }
    private struct Journal: Codable {
        var records: [HealthInsight.CheckIn] = []
        var reports: [Report] = []
        var mode = Mode.off
        var context = false
        var showWorkouts: Bool?
        var automatic = false
        var reminders = false
        var attempts: [String: Date] = [:]
    }
    private var journal = Journal()
    private var loaded = false
    private var run: Task<Void, Never>?
    private var revision = UUID()
    private let health = HKHealthStore()
    private var listeners: [HKObserverQuery] = []
    private(set) var scheduling = false
    private(set) var busy = false
    var error: String?
    var mode: Mode { journal.mode }
    var includeContext: Bool { journal.context }
    var showWorkouts: Bool { journal.showWorkouts == true }
    var automatic: Bool { journal.automatic }
    var reminders: Bool { journal.reminders }
    var reports: [Report] { journal.reports }
    var records: [HealthInsight.CheckIn] { journal.records.filter { $0.metric == HRVReading.Metric.rmssd.rawValue } }
    private var language: String { UserDefaults.standard.string(forKey: FridayPreferenceKeys.language) ?? "zh-Hans" }
    private var available: Bool { UIApplication.shared.isProtectedDataAvailable && loaded }
    private let reminderID = "friday.health.check-in"

    private func file() throws -> URL {
        var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true).appendingPathComponent("FridayHealth", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appendingPathComponent("check-ins.json")
    }

    func start() {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        if !loaded {
            do {
                let url = try file()
                if FileManager.default.fileExists(atPath: url.path) {
                    journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: url))
                    // Remove the previous version's background subscription without touching other health types.
                    if journal.automatic, case .host = journal.mode {
                        health.disableBackgroundDelivery(for: HKQuantityType(.heartRateVariabilitySDNN)) { _, _ in }
                    }
                }
                loaded = true
            } catch { self.error = "暂时无法读取本机自评记录。"; return }
        }
        if let first = journal.records.first, Date().timeIntervalSince(first.at) > HealthInsight.retention { save { _ in } }
        if case .host(let host) = mode, host.scope != scope(Connection()) || !HealthSync.shared.enabled { setMode(.off) }
        updateListeners()
    }

    @discardableResult private func save(_ change: (inout Journal) -> Void) -> Bool {
        guard available else { error = "请解锁后重试。"; return false }
        var next = journal
        change(&next)
        let now = Date()
        next.records = Array(next.records.filter { now.timeIntervalSince($0.at) <= HealthInsight.retention }.suffix(3000))
        next.reports = Array(next.reports.prefix(14))
        do {
            try JSONEncoder().encode(next).write(to: file(), options: [.atomic, .completeFileProtection])
            journal = next
            return true
        } catch { self.error = "本机记录保存失败，请重试。"; return false }
    }

    @discardableResult
    func record(_ feeling: HealthInsight.Feeling, replacing item: HealthInsight.CheckIn?, analysis: HRVAnalysis,
                historical: Date?, recovering: Bool) -> Bool {
        invalidate()
        let now = Date()
        if let historical {
            guard analysis.lastDay.contains(where: { $0.date == historical }) else { return false }
        } else if now.timeIntervalSince(analysis.latest.date) > HRVAnalysis.recentWindow { return false }
        return save { journal in
            if let item { journal.records.removeAll { $0 == item } }
            guard item?.feeling != feeling else { return } // Tap again to undo.
            let record = HealthInsight.checkIn(feeling: feeling, context: feeling == .exercise ? nil : item?.context,
                                               analysis: analysis, now: now, previous: journal.records.filter { $0.metric == analysis.latest.metric.rawValue },
                                               historical: historical, recovering: recovering)
            journal.records.append(record)
            journal.records.sort { $0.at < $1.at }
        }
    }

    func annotate(_ item: HealthInsight.CheckIn, with context: HealthInsight.Context) {
        invalidate()
        save { journal in
            guard let index = journal.records.firstIndex(of: item) else { return }
            journal.records[index].context = item.context == context ? nil : context
        }
    }

    private func invalidate() {
        revision = UUID(); run?.cancel(); run = nil; busy = false; error = nil
    }

    func clear() {
        invalidate()
        if save({ $0 = Journal() }) { cancelReminders(); updateListeners() }
    }

    func setMode(_ mode: Mode) {
        guard mode != self.mode else { return }
        invalidate()
        save { $0.mode = mode; $0.automatic = false; $0.context = false }
        updateListeners()
    }

    func setContext(_ value: Bool) async {
        invalidate()
        let ticket = revision
        do {
            if value { try await HRVHealthStore.shared.requestContext() }
            guard ticket == revision else { return }
            save { $0.context = value }
        } catch { self.error = "无法请求额外健康权限，请稍后重试。" }
    }

    func setShowWorkouts(_ value: Bool) async {
        invalidate()
        let ticket = revision
        do {
            if value { try await HRVHealthStore.shared.requestWorkouts() }
            guard ticket == revision else { return }
            save { $0.showWorkouts = value }
        } catch { self.error = "无法请求额外健康权限，请稍后重试。" }
    }

    func setAutomatic(_ value: Bool) {
        invalidate()
        save { $0.automatic = value && $0.mode != .off }
        updateListeners()
        if automatic { refreshIfNeeded() }
    }

    private func cancelReminders() {
        let center = UNUserNotificationCenter.current()
        let ids = (0..<7).map { "\(reminderID).\($0)" } + [reminderID]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func setReminders(_ value: Bool) async {
        guard !scheduling else { return }
        scheduling = true
        defer { scheduling = false }
        error = nil
        let ticket = revision
        cancelReminders()
        if !value { save { $0.reminders = false }; return }
        let center = UNUserNotificationCenter.current()
        do {
            let permitted = try await center.requestAuthorization(options: [.alert, .sound])
            guard revision == ticket else { return }
            guard permitted else {
                error = "请在系统设置中允许 Friday 通知。"; return
            }
            let content = UNMutableNotificationContent()
            content.title = "Friday"
            content.body = language == "en" ? "How are you feeling right now?" : "现在感觉怎么样？花几秒记一下吧。"
            content.userInfo = ["healthCheckIn": true]
            // Independent of the HRV signal, so self-reports also cover ordinary moments.
            for weekday in 1...7 {
                let time = DateComponents(hour: Int.random(in: 10...18), minute: Int.random(in: 0...59), weekday: weekday)
                let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
                try await center.add(UNNotificationRequest(identifier: "\(reminderID).\(weekday - 1)", content: content, trigger: trigger))
                guard revision == ticket else { cancelReminders(); return }
            }
            if !save({ $0.reminders = true }) { cancelReminders() }
        } catch { cancelReminders(); self.error = "请在系统设置中允许 Friday 通知。" }
    }

    private func updateListeners() {
        if !automatic || mode == .off {
            guard !listeners.isEmpty else { return }
            listeners.forEach(health.stop); listeners.removeAll()
            for type in HRVHealthStore.types { health.disableBackgroundDelivery(for: type) { _, _ in } }
            return
        }
        guard listeners.isEmpty else { return }
        for type in HRVHealthStore.types {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completion, error in
                Task { @MainActor in
                    defer { completion() }
                    guard error == nil else { return }
                    let coach = HealthCoach.shared
                    coach.refreshIfNeeded()
                    await coach.run?.value
                }
            }
            listeners.append(query); health.execute(query)
            setDelivery(for: type)
        }
    }

    private func setDelivery(for type: HKSampleType) {
        // Local inference is foreground-only. The query still observes changes while the app is open.
        guard case .host = mode else { return }
        health.enableBackgroundDelivery(for: type, frequency: .immediate) { success, _ in
            if !success { Task { @MainActor in HealthCoach.shared.error = "系统未启用后台更新，回到前台时会检查。" } }
        }
    }

    static var localAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    private func scope(_ connection: Connection) -> String {
        SHA256.hash(data: Data("\(connection.server)\n\(connection.token)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func hostSettings() async throws -> Host {
        let connection = Connection()
        guard !connection.token.isEmpty else { throw ConnectionError.message("请先配对 Friday 主机。") }
        struct Settings: Decodable { let provider, model, destination: String; let generation: Int }
        do {
            let result = try await connection.decode(Settings.self, "/api/health/insight")
            guard HealthSync.shared.enabled else { throw ConnectionError.message("请先在「健康与主动分享」中开启本机健康同步并允许模型分析。") }
            return Host(scope: scope(connection), provider: result.provider, model: result.model,
                        destination: result.destination, generation: result.generation)
        } catch let error as ConnectionError where error.statusCode == 404 {
            throw ConnectionError.message("请升级 Friday 主机以使用独立健康解读。")
        }
    }

    func refreshIfNeeded() {
        start()
        guard automatic, available, !busy, mode != .off else { return }
        if mode == .local && UIApplication.shared.applicationState != .active { return }
        guard HealthInsight.automaticKind(at: Date(), attempts: journal.attempts, sustained: true) != nil else { return }
        analyze(nil)
    }

    func analyze(_ manual: HRVAnalysis?) {
        guard available, !busy, mode != .off else { return }
        let ticket = revision
        busy = true; error = nil
        run = Task {
            defer { if ticket == revision { busy = false; run = nil } }
            do {
                let now = Date.now
                let analysis: HRVAnalysis
                let kind: HealthInsight.Kind
                if let manual { analysis = manual; kind = .now }
                else {
                    guard automatic, let current = try await HRVHealthStore.shared.snapshot(now: now),
                          now.timeIntervalSince(current.latest.date) <= 24 * 3600,
                          let due = HealthInsight.automaticKind(at: now, attempts: journal.attempts,
                              sustained: HealthInsight.sustainedDrop(current, now: now) && !HealthInsight.recentlyExercised(records, now: now)) else { return }
                    analysis = current
                    kind = due
                }
                try Task.checkCancellation()
                if HealthInsight.recentlyExercised(records.filter { $0.backfilledAt != nil }, now: now) {
                    if manual != nil { error = "运动恢复中，稍后再解读。" }
                    return
                }
                if showWorkouts, !includeContext, try await HRVHealthStore.shared.recovering(at: now) {
                    // Local-only training access can pause analysis, never disclose a workout.
                    if manual != nil { error = "运动恢复中，稍后再解读。" }
                    return
                }
                let summary = try await HRVHealthStore.shared.insight(kind: kind, analysis: analysis, records: records, now: now, includeContext: includeContext)
                try Task.checkCancellation()
                guard kind != .sustained || summary.sustained else { return }
                let provider: String
                let text: String
                let data = try JSONEncoder().encode(summary)
                switch mode {
                case .off: return
                case .local:
                    guard UIApplication.shared.applicationState == .active else { return }
                    guard Self.localAvailable else { error = "此设备的 Apple Intelligence 暂不可用。"; return }
                    guard mark(summary.kind, at: now) else { return }
                    provider = "Apple Intelligence"
                    text = try await localResponse(data)
                case .host(let host):
                    let connection = Connection()
                    guard host.scope == scope(connection), host == (try await hostSettings()) else {
                        error = "主机、模型或授权已变化，请重新选择解读方式。"; return
                    }
                    try Task.checkCancellation()
                    guard HealthSync.shared.enabled, host.scope == scope(Connection()), mark(summary.kind, at: now) else { return }
                    struct Result: Decodable { let text: String }
                    provider = host.name
                    let result = try await connection.decode(Result.self, "/api/health/insight", method: "POST", body: [
                        "generation": host.generation, "consent": true, "provider": host.provider, "model": host.model,
                        "destination": host.destination, "language": language, "summary": try JSONSerialization.jsonObject(with: data)
                    ], timeout: 45)
                    guard host.scope == scope(Connection()) else { return }
                    text = result.text
                }
                guard !Task.isCancelled, revision == ticket else { return }
                let report = Report(id: UUID(), date: now, kind: summary.kind, model: provider, text: text)
                guard save({ $0.reports.insert(report, at: 0) }) else { return }
                if summary.kind != .now && reminders {
                    let content = UNMutableNotificationContent()
                    content.title = "Friday"
                    content.body = language == "en" ? "Your review is ready." : "有一条新解读，方便时看看吧。"
                    content.userInfo = ["healthCheckIn": true]
                    try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: reminderID, content: content, trigger: nil))
                }
            } catch {
                guard ticket == revision, !Task.isCancelled else { return }
                self.error = (error as? ConnectionError)?.localizedDescription ?? "暂时无法完成解读，请稍后再试。"
            }
        }
    }

    private func mark(_ kind: HealthInsight.Kind, at now: Date) -> Bool {
        // Save before dispatch. An interrupted request must never be resent automatically.
        kind == .now || save { $0.attempts[kind.rawValue] = now }
    }

    private func localResponse(_ data: Data) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            let instructions = """
            You are Friday. Summarize the provided wellness data in 2–3 plain sentences in \(language == "en" ? "English" : "Simplified Chinese").
            Focus on kind: now = latest reading, sustained = prolonged HRV drop, morning = sleep, evening = today, weekly = today and this week's trends.
            Band means estimated physical stress relative to the user's usual HRV. Higher band means lower HRV. Never infer emotions, causes or illness.
            Respect the user's feeling. No diagnosis, medication advice, scores or claims of accuracy.
            Missing readings are unknown. With no band or ageMinutes above 15 do not infer current stress. Offer one gentle suggestion.
            """
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            return try await session.respond(to: String(decoding: data, as: UTF8.self)).content
        }
        #endif
        throw ConnectionError.message("此设备的 Apple Intelligence 暂不可用。")
    }
}
#endif
