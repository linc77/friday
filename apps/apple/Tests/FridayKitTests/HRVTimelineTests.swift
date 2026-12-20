import Foundation

@main
struct HRVTimelineTests {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 1))!
        func time(_ minutes: Int) -> Date { now.addingTimeInterval(-Double(minutes) * 60) }
        func sample(_ minutes: Int, _ ms: Double, source: String = "watch") -> HRVReading {
            HRVReading(id: UUID(), date: time(minutes), milliseconds: ms, metric: .rmssd, sourceID: source, sourceName: source)
        }
        var history: [HRVReading] = []
        for day in 1...8 {
            history.append(sample(day * 1440, Double(36 + 2 * day)))
            history.append(sample(day * 1440 + 360, Double(66 + 2 * day)))
        }
        let values = [sample(361, 50), sample(360, 50), sample(355, 50), sample(350, 50), sample(60, 80), sample(55, 80),
                      sample(50, 81), sample(45, 90), sample(40, 45), sample(35, 26), sample(30, 20), sample(25, 23),
                      sample(20, 32), sample(15, 45), sample(10, 45), sample(5, 46), sample(0, 45)]
        func day(_ values: [HRVReading]) -> HRVDay {
            HRVDay(analysis: HRVAnalysis(values, now: now, calendar: calendar)!, now: now)
        }
        let data = day(history + values + [sample(20, 500, source: "other")])
        let analysis = data.analysis
        let chart = HRVTimeline(day: data, now: now, hours: 6, records: [], workouts: [])
        let hour = HRVTimeline(day: data, now: now, hours: 1, records: [], workouts: [])
        precondition(chart.points.first?.date == time(360) && chart.points.first?.zone == .tense)
        precondition(chart.points.first?.range == 71.5...78.5 && chart.points.last?.range == 41.5...48.5)
        precondition(chart.points.last?.zone == .steady && chart.points.last?.value == 45)
        precondition(chart.fraction(time(180)) == 0.5 && chart.date(at: 0.5) == time(180))
        precondition(chart.nearest(to: time(180)) == nil && chart.nearest(to: time(46))?.date == time(45))
        precondition(chart.points.filter { $0.date >= hour.start }.map(\.zone) == hour.points.map(\.zone))
        precondition(chart.events.count <= 3 && chart.gapMinutes == 290)
        precondition(hour.shares.values.reduce(0, +) == 100 && hour.shares.keys.count == 3)
        precondition(hour.events.first { $0.span.zone == .tense }?.target == time(30))
        precondition(hour.events.first { $0.span.zone == .relaxed }?.target == time(45))
        precondition(hour.points.first?.zone == .insufficient) // No future measurements in this estimate.
        let gap = HRVFocus(timeline: chart, selected: time(180), records: [], analysis: analysis)
        precondition(gap.zone == .gap && gap.reading == nil && gap.record == nil)
        let isolated = day(history + [sample(30, 34)])
        let sparse = HRVTimeline(day: isolated, now: now, hours: 1, records: [], workouts: [])
        precondition(sparse.spans.count == 2 && sparse.shares.isEmpty && sparse.events.allSatisfy { $0.target != time(30) })
        precondition(sparse.nearest(to: time(30))?.value == 34)
        precondition(sparse.nearest(to: time(29), tolerance: 60)?.value == 34 && sparse.nearest(to: time(28)) == nil)
        let stale = HRVFocus(timeline: sparse, selected: nil, records: [], analysis: isolated.analysis)
        precondition(stale.zone == .gap && stale.stale && stale.reading?.date == time(30))
        let late = HRVTimeline(day: data, now: now.addingTimeInterval(700), hours: 1, records: [], workouts: [])
        precondition(HRVFocus(timeline: late, selected: nil, records: [], analysis: analysis).zone == .insufficient)
        let upcoming = HRVTimeline(day: data, now: now, hours: 24, records: [], workouts: [time(-10)])
        precondition(upcoming.recovery.isEmpty)
        let note = HealthInsight.checkIn(feeling: .exercise, context: nil, analysis: analysis, now: now, previous: [], historical: time(40))
        let recovery = HRVTimeline(day: data, now: now, hours: 1, records: [note], workouts: [time(75), time(30), time(30)])
        precondition(recovery.recovery == [time(60)..<time(45), time(40)..<time(0)])
        precondition(recovery.points.last?.zone == .steady && recovery.points.first?.zone == .recovery)
        precondition(recovery.shares[.tense] == 0 && recovery.events.contains { $0.span.zone == .recovery })
        precondition(recovery.spans.reduce(0) { $0 + $1.duration } == 3600)
        precondition(!HealthInsight.recentlyExercised([note], now: time(10)))
        let backfill = HealthInsight.checkIn(feeling: .stressed, context: .meeting, analysis: analysis, now: now, previous: [], historical: time(20))
        precondition(backfill.backfilledAt == now && backfill.at == time(20) && backfill.band == nil && backfill.prediction == nil)
        let pinned = HRVTimeline(day: data, now: now, hours: 1, records: [backfill], workouts: [])
        precondition(pinned.nearest(to: time(20))?.record == backfill)
        let saved = try JSONEncoder().encode(backfill)
        let restored = try JSONDecoder().decode(HealthInsight.CheckIn.self, from: saved)
        precondition(restored == backfill)
        let summary = HealthInsight(kind: .now, analysis: analysis, now: now, records: [backfill], days: [], recentBPM: nil, activity: nil)
        precondition(summary.feeling == nil && summary.context == nil && summary.comparison.matched == 0)
        let live = HealthInsight.checkIn(feeling: .normal, context: .walk, analysis: analysis, now: now, previous: [], recovering: true)
        precondition(live.band == nil && live.prediction == nil && live.context?.summary == nil)
        let shortHistory = day([sample(10, 22), sample(5, 32)])
        let waiting = HRVTimeline(day: shortHistory, now: now, hours: 1, records: [], workouts: [])
        precondition(waiting.points.allSatisfy { $0.zone == .insufficient } && waiting.shares.isEmpty)
        print("HRV timeline checks passed")
    }
}
