import Foundation

struct HRVReading: Identifiable, Sendable {
    enum Metric: String, Sendable { case sdnn = "SDNN", rmssd = "RMSSD" }

    let id: UUID
    let date: Date
    let milliseconds: Double
    let metric: Metric
    let sourceID: String
    let sourceName: String
}

/// A relative HRV signal based on the user's own history.
struct HRVAnalysis: Sendable {
    enum Stress: Equatable {
        case stale, buildingBaseline, waitingForReadings, lower, typical, higher
    }

    struct Reference: Sendable {
        let days: Int
        let range: ClosedRange<Double>?
    }

    static let historyDays = 28
    static let minimumDays = 7
    static let recentWindow: TimeInterval = 15 * 60
    static let timeTolerance: TimeInterval = 90 * 60

    let latest: HRVReading
    let lastDay: [HRVReading]
    let lastWeek: [HRVReading]
    private let history: [HRVReading]
    private let calendar: Calendar
    private let reference: Reference
    var referenceDays: Int { reference.days }
    var usualRange: ClosedRange<Double>? { reference.range }

    init?(_ readings: [HRVReading], now: Date, calendar: Calendar = .current) {
        // Filter before selecting the latest sample so a newer SDNN never changes the series.
        let valid = readings.filter { $0.metric == .rmssd && $0.date <= now && $0.milliseconds.isFinite && $0.milliseconds > 0 }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.id.uuidString < $1.id.uuidString
            }
        guard let newest = valid.first else { return nil }
        latest = newest
        self.calendar = calendar
        var seen = Set<Date>()
        let series = valid.filter {
            $0.sourceID == newest.sourceID && seen.insert($0.date).inserted
        }
        let weekStart = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
        lastWeek = Array(series.prefix { $0.date >= weekStart })
        lastDay = series.prefix { $0.date >= now.addingTimeInterval(-86400) }.reversed()
        history = series.reversed()
        reference = Self.reference(at: newest.date, history: history, calendar: calendar)
    }

    func reference(at time: Date) -> Reference {
        time == latest.date ? reference : Self.reference(at: time, history: history, calendar: calendar)
    }

    // Search only the matching 3-hour windows. Each historical point has its own 28 preceding
    // local days, including across midnight and DST. A dense day still contributes just once.
    private static func reference(at time: Date, history: [HRVReading], calendar: Calendar) -> Reference {
        let medians = (1...historyDays).compactMap { offset -> Double? in
            guard let center = calendar.date(byAdding: .day, value: -offset, to: time) else { return nil }
            let start = center.addingTimeInterval(-timeTolerance)
            let end = center.addingTimeInterval(timeTolerance)
            let values = measurements(history, from: start, through: end).map(\.milliseconds).sorted()
            return values.isEmpty ? nil : quantile(values, 0.5)
        }.sorted()
        return Reference(days: medians.count, range: medians.count >= minimumDays
                         ? quantile(medians, 0.25)...quantile(medians, 0.75) : nil)
    }

    private static func measurements(_ history: [HRVReading], from start: Date, through end: Date) -> ArraySlice<HRVReading> {
        var lower = 0, upper = history.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if history[middle].date < start { lower = middle + 1 } else { upper = middle }
        }
        return history[lower...].prefix { $0.date <= end }
    }

    func recentMedian(at now: Date) -> Double? {
        let recent = Self.measurements(history, from: now.addingTimeInterval(-Self.recentWindow), through: now)
        guard let first = recent.first, let last = recent.last, last.date.timeIntervalSince(first.date) >= 60 else { return nil }
        return Self.quantile(recent.map(\.milliseconds).sorted(), 0.5)
    }

    static func medianIntervalMinutes(_ chronological: [HRVReading]) -> Double? {
        guard chronological.count >= 3 else { return nil }
        let intervals = zip(chronological, chronological.dropFirst()).map { first, second in
            second.date.timeIntervalSince(first.date) / 60
        }.sorted()
        return quantile(intervals, 0.5)
    }

    func stress(at now: Date) -> Stress {
        guard (0...Self.recentWindow).contains(now.timeIntervalSince(latest.date)) else { return .stale }
        guard let usualRange else { return .buildingBaseline }
        guard let median = recentMedian(at: now) else { return .waitingForReadings }
        if median < usualRange.lowerBound { return .higher }
        if median > usualRange.upperBound { return .lower }
        return .typical
    }

    private static func quantile(_ sorted: [Double], _ p: Double) -> Double {
        let index = Double(sorted.count - 1) * p
        let lower = Int(index)
        let upper = Int(index.rounded(.up))
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (index - Double(lower))
    }
}
