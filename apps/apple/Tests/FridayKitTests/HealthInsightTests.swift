import Foundation

@main
struct HealthInsightTests {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func sunday(_ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: hour))!
        }
        let now = sunday(14)
        func series(_ minutes: [Int], recovered: Int? = nil) -> HRVAnalysis {
            func reading(_ at: Date, _ ms: Double) -> HRVReading {
                HRVReading(id: UUID(), date: at, milliseconds: ms, metric: .rmssd, sourceID: "private-source", sourceName: "private-watch")
            }
            let reference = (1...8).map { reading(now.addingTimeInterval(Double(-$0 * 86400)), 50) }
            let recent = minutes.map { reading(now.addingTimeInterval(Double(-$0 * 60)), $0 == recovered ? 55 : 25) }
            return HRVAnalysis(reference + recent, now: now, calendar: calendar)!
        }
        let low = series([20, 15, 10, 5, 0])
        precondition(low.lastWeek.count == 11)
        precondition(HRVAnalysis.medianIntervalMinutes(low.lastDay) == 5)
        precondition(HRVAnalysis.medianIntervalMinutes(Array(low.lastDay.suffix(2))) == nil)
        precondition(HealthInsight.sustainedDrop(low, now: now))
        for sample in [series([15, 10, 5, 0]), series([25, 20, 5, 0]), series([20, 15, 10, 5, 0], recovered: 10),
                       series([31, 26, 21, 16, 13, 11])] {
            precondition(!HealthInsight.sustainedDrop(sample, now: now))
        }
        typealias Record = HealthInsight.CheckIn
        func prior(_ minutesAgo: Int, _ feeling: HealthInsight.Feeling = .normal,
                   metric: String = "RMSSD", source: String = "private-source") -> Record {
            Record(at: now.addingTimeInterval(Double(-minutesAgo * 60)), feeling: feeling, context: nil, band: .higher,
                   metric: metric, source: source, prediction: nil)
        }
        let ignored = [prior(1), prior(10), prior(-5), prior(29 * 1440), prior(130, .exercise),
                       prior(170, metric: "SDNN"), prior(210, source: "other")]
        let first = [prior(100), prior(80), prior(60, .someStress), prior(40)]
        func personal(_ previous: [Record], _ feeling: HealthInsight.Feeling = .normal) -> Record {
            HealthInsight.checkIn(feeling: feeling, context: .work, analysis: low, now: now, previous: previous)
        }
        precondition(personal(ignored + first).prediction == nil)
        let five = first + [prior(15, .stressed)]
        let sixth = personal(five)
        precondition(sixth.prediction == false && personal(five, .stressed).prediction == false)
        precondition(personal(five + [prior(160, .stressed)]).prediction == nil)
        let adjusted = HealthInsight.compare(ignored + five + [sixth], analysis: low, now: now)
        precondition(adjusted.matched == 5 && adjusted.feltStress == 2 && adjusted.evaluated == 0)
        let later = HealthInsight.compare(five + [sixth], analysis: low, now: now.addingTimeInterval(900))
        precondition(later.evaluated == 1 && later.baselineHits == 0 && later.personalHits == 1)
        let exercise = personal(five, .exercise)
        precondition(exercise.band == nil && exercise.prediction == nil)
        precondition(personal(five + [prior(20, .exercise)]).prediction == nil)
        func summary(_ records: [Record], activity: String? = nil) -> HealthInsight {
            HealthInsight(kind: .now, analysis: low, now: now, records: records,
                          days: [.init(date: "2026-12-13")], recentBPM: nil, activity: activity)
        }
        for item in [summary([exercise]), summary(five, activity: "sleep"), summary(five, activity: "exercise")] {
            precondition(item.band == nil && !item.sustained && item.comparison.matched == 0)
        }
        let snapshot = summary(five + [sixth])
        precondition(snapshot.metric == "RMSSD")
        precondition(snapshot.comparison.matched == 5 && snapshot.context == .work && snapshot.feeling == .normal)
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for field in ["private-source", "private-watch", low.latest.id.uuidString, "prediction", "recentBPM"] {
            precondition(!json.contains(field))
        }
        func due(_ hour: Int, _ attempts: [String: Date] = [:], low: Bool = true) -> HealthInsight.Kind? {
            HealthInsight.automaticKind(at: sunday(hour), calendar: calendar, attempts: attempts, sustained: low)
        }
        precondition(due(7) == nil && due(8) == .morning && due(11, ["morning": sunday(8)], low: false) == nil)
        precondition(due(13) == .sustained && due(14, low: false) == nil)
        precondition(due(15, ["sustained": sunday(12)]) == nil && due(16, ["sustained": sunday(12)]) == .sustained)
        precondition(due(20) == .weekly && due(22, ["weekly": sunday(20)]) == nil)
        precondition(due(20, ["sustained": sunday(20).addingTimeInterval(-60)]) == nil)
        let monday = calendar.date(byAdding: .day, value: 1, to: sunday(20))!
        precondition(HealthInsight.automaticKind(at: monday, calendar: calendar, attempts: [:], sustained: false) == .evening)
        print("Health insight checks passed")
    }
}
