import Foundation

@main
struct HRVAnalysisTests {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 5))!
        func reading(_ value: Double, daysAgo: Int = 0, minutesAgo: Int = 0,
                     metric: HRVReading.Metric = .rmssd, source: String = "watch") -> HRVReading {
            let timestamp = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
                .addingTimeInterval(Double(-minutesAgo * 60))
            return HRVReading(id: UUID(), date: timestamp, milliseconds: value, metric: metric,
                              sourceID: source, sourceName: source)
        }
        func analysis(_ values: [HRVReading]) -> HRVAnalysis {
            HRVAnalysis(values.reversed(), now: now, calendar: calendar)!
        }

        let invalid = [reading(.nan), reading(.infinity), reading(0), reading(-1), reading(20, minutesAgo: -1)]
        precondition(HRVAnalysis(invalid, now: now, calendar: calendar) == nil)
        let history = (1...7).map { reading(Double($0 * 10), daysAgo: $0, minutesAgo: 10) }
        let recent = [reading(40), reading(43, minutesAgo: 5), reading(250, minutesAgo: 10)]
        let other = [reading(200, minutesAgo: 1, metric: .sdnn), reading(300, minutesAgo: 3, source: "other"),
                     reading(1, daysAgo: 8, minutesAgo: 91), reading(1, daysAgo: 29)]
        let normal = analysis(history + recent + invalid + other)
        precondition(normal.latest.milliseconds == 40)
        precondition(normal.referenceDays == 7 && normal.usualRange == 25...55)
        precondition(normal.lastDay.map(\.milliseconds) == [250, 43, 40])
        precondition(normal.recentMedian(at: now) == 43 && normal.stress(at: now) == .typical)
        let duplicated = analysis(history + recent + [reading(250, minutesAgo: 10), reading(250, minutesAgo: 10)])
        precondition(duplicated.lastDay.count == 3 && duplicated.recentMedian(at: now) == 43)
        precondition(normal.stress(at: now.addingTimeInterval(11 * 60)) == .waitingForReadings)
        precondition(normal.stress(at: now.addingTimeInterval(15 * 60 + 1)) == .stale)
        precondition(analysis(history + [reading(15), reading(25, minutesAgo: 5)]).stress(at: now) == .higher)
        precondition(analysis(history + [reading(55), reading(60, minutesAgo: 5)]).stress(at: now) == .lower)
        precondition(analysis(history + [reading(40), reading(40)]).stress(at: now) == .waitingForReadings)
        precondition(analysis(history.dropLast() + recent).stress(at: now) == .buildingBaseline)
        let denseDay = (1...40).map { reading(10, daysAgo: 1, minutesAgo: $0) }
        precondition(analysis(history + recent + denseDay).usualRange == normal.usualRange)
        let sdnn = [reading(28, metric: .sdnn), reading(32, minutesAgo: 5, metric: .sdnn)]
        precondition(HRVAnalysis(sdnn, now: now, calendar: calendar) == nil)
        let mixed = analysis(history + sdnn + [reading(42, minutesAgo: 5)])
        precondition(mixed.latest.metric == .rmssd && mixed.latest.milliseconds == 42)
        precondition(mixed.lastDay.count == 1 && mixed.stress(at: now) == .waitingForReadings)
        precondition(mixed.lastWeek.allSatisfy { $0.metric == .rmssd })
        let stale = analysis(history + sdnn + [reading(42, minutesAgo: 20)])
        precondition(stale.latest.milliseconds == 42 && stale.stress(at: now) == .stale)
        print("HRV analysis checks passed")
    }
}
