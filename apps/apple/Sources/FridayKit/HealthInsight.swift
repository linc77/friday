import Foundation

/// The only data that may enter an interpretation request. No sample IDs, source names,
/// individual heartbeats, free-form text or raw check-in history.
struct HealthInsight: Codable, Sendable {
    static let correctionWindow: TimeInterval = 15 * 60
    static let retention: TimeInterval = 28 * 86400
    enum Kind: String, Codable, Sendable { case now, sustained, morning, evening, weekly }
    enum Band: String, Codable, Sendable { case lower, typical, higher }
    enum Feeling: String, Codable, CaseIterable, Sendable { case relaxed, normal, someStress, stressed, exercise }
    enum Context: String, Codable, Sendable {
        case work, caffeine, tired, resting, meeting, focus, shortSleep, walk

        // Keep the more specific chart annotations on device. Preserve the existing consent scope.
        var summary: Self? {
            switch self {
            case .work, .caffeine, .tired, .resting: self
            case .meeting, .focus, .shortSleep, .walk: nil
            }
        }
    }
    struct Day: Codable, Sendable {
        let date: String
        var sleepMinutes: Int?
        var exerciseMinutes: Int?
        var restingBPM: Int?
        var medianHRV: Double?
        var samples = 0
        var checkIns = 0
        var feltStress = 0
    }
    struct CheckIn: Codable, Equatable, Sendable {
        let at: Date
        let feeling: Feeling
        var context: Context?
        let band: Band?
        let metric: String
        let source: String
        let prediction: Bool?
        // Older journals have neither field. A retrospective note belongs to the selected
        // sample, never the current prompt or a previously made prediction.
        var sampleAt: Date?
        var backfilledAt: Date?
    }
    struct Comparison: Codable, Sendable {
        var matched = 0
        var feltStress = 0
        var evaluated = 0
        var baselineHits = 0
        var personalHits = 0
        // Don't claim a preference when the prior observations are evenly split.
        func prediction(for band: Band?) -> Bool? {
            guard band != nil, matched >= 5, feltStress * 2 != matched else { return nil }
            return feltStress * 2 > matched
        }
    }
    let kind: Kind
    let metric: String
    let ageMinutes: Int
    let latestMS: Double
    let median15MS: Double?
    let usualLowMS: Double?
    let usualHighMS: Double?
    let referenceDays: Int
    let band: Band?
    let sustained: Bool
    let recentBPM: Int?
    let activity: String?
    let feeling: Feeling?
    let context: Context?
    let comparison: Comparison
    let days: [Day]

    static func band(_ analysis: HRVAnalysis, at now: Date) -> Band? {
        switch analysis.stress(at: now) {
        case .higher: .higher
        case .typical: .typical
        case .lower: .lower
        default: nil
        }
    }

    static func recentlyExercised(_ records: [CheckIn], now: Date) -> Bool {
        records.contains { $0.feeling == .exercise && (0..<1800).contains(now.timeIntervalSince($0.at)) }
    }

    static func compare(_ records: [CheckIn], analysis: HRVAnalysis, now: Date) -> Comparison {
        var result = Comparison()
        let current = band(analysis, at: now)
        for item in records where item.metric == analysis.latest.metric.rawValue && item.source == analysis.latest.sourceID
            && (correctionWindow...retention).contains(now.timeIntervalSince(item.at)) && item.feeling != .exercise {
            guard item.backfilledAt == nil, let previous = item.band else { continue }
            let stressed = item.feeling == .someStress || item.feeling == .stressed
            if previous == current {
                result.matched += 1
                if stressed { result.feltStress += 1 }
            }
            if let predicted = item.prediction {
                result.evaluated += 1
                if (previous == .higher) == stressed { result.baselineHits += 1 }
                if predicted == stressed { result.personalHits += 1 }
            }
        }
        return result
    }

    static func checkIn(feeling: Feeling, context: Context?, analysis: HRVAnalysis, now: Date, previous: [CheckIn],
                        historical: Date? = nil, recovering: Bool = false) -> CheckIn {
        let signal = historical != nil || recovering || feeling == .exercise || recentlyExercised(previous, now: now)
            ? nil : band(analysis, at: now)
        let comparison = compare(previous, analysis: analysis, now: now)
        return CheckIn(at: historical ?? now, feeling: feeling, context: context, band: signal, metric: analysis.latest.metric.rawValue,
                       source: analysis.latest.sourceID, prediction: comparison.prediction(for: signal),
                       sampleAt: historical ?? analysis.latest.date, backfilledAt: historical == nil ? nil : now)
    }

    // Only call this sustained if actual low readings cover 20 minutes, with no large gap.
    static func sustainedDrop(_ analysis: HRVAnalysis, now: Date) -> Bool {
        guard analysis.stress(at: now) == .higher,
              now.timeIntervalSince(analysis.latest.date) <= 10 * 60 else { return false }
        var last = analysis.latest.date
        for sample in analysis.lastDay.reversed() {
            guard last.timeIntervalSince(sample.date) <= 10 * 60,
                  let range = analysis.reference(at: sample.date).range, sample.milliseconds < range.lowerBound else { break }
            if analysis.latest.date.timeIntervalSince(sample.date) >= 20 * 60 { return true }
            last = sample.date
        }
        return false
    }

    init(kind: Kind, analysis: HRVAnalysis, now: Date, records: [CheckIn], days: [Day], recentBPM: Int?, activity: String?) {
        func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        self.kind = kind
        metric = analysis.latest.metric.rawValue
        ageMinutes = max(0, Int(now.timeIntervalSince(analysis.latest.date) / 60))
        latestMS = rounded(analysis.latest.milliseconds)
        median15MS = analysis.recentMedian(at: now).map(rounded)
        usualLowMS = analysis.usualRange.map { rounded($0.lowerBound) }
        usualHighMS = analysis.usualRange.map { rounded($0.upperBound) }
        referenceDays = analysis.referenceDays
        let recent = records.last { $0.backfilledAt == nil && (0..<1800).contains(now.timeIntervalSince($0.at)) }
        feeling = recent?.feeling
        context = recent?.context?.summary
        self.activity = Self.recentlyExercised(records.filter { $0.backfilledAt == nil }, now: now) ? "exercise" : activity
        let quiet = self.activity == nil && !Self.recentlyExercised(records, now: now)
        band = quiet ? Self.band(analysis, at: now) : nil
        sustained = quiet && Self.sustainedDrop(analysis, now: now)
        comparison = quiet ? Self.compare(records, analysis: analysis, now: now) : Comparison()
        self.days = days
        self.recentBPM = recentBPM
    }

    /// The system supplies wake-ups. These keys prevent a foreground refresh and a
    /// HealthKit callback from starting two interpretations of the same period.
    static func automaticKind(at now: Date, calendar: Calendar = .current, attempts: [String: Date], sustained: Bool) -> Kind? {
        let hour = calendar.component(.hour, from: now)
        if let latest = attempts.values.max(), now.timeIntervalSince(latest) < 3600 { return nil }
        func due(_ kind: Kind) -> Bool {
            guard let prior = attempts[kind.rawValue] else { return true }
            return !calendar.isDate(prior, inSameDayAs: now)
        }
        if (8..<12).contains(hour), due(.morning) { return .morning }
        if (20..<24).contains(hour) {
            let review: Kind = calendar.component(.weekday, from: now) == 1 ? .weekly : .evening
            return due(review) ? review : nil
        }
        if (8..<20).contains(hour), sustained,
           now.timeIntervalSince(attempts[Kind.sustained.rawValue] ?? .distantPast) >= 4 * 3600 { return .sustained }
        return nil
    }
}
