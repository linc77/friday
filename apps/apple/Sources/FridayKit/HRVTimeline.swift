import Foundation

/// Prepared on the HealthKit actor once per batch, never on the animation or gesture path.
struct HRVDay: Sendable {
    struct Knot: Sendable {
        let date: Date
        let reference: HRVAnalysis.Reference
    }
    let analysis: HRVAnalysis
    let references: [Date: HRVAnalysis.Reference]
    let band: [Knot]

    init(analysis: HRVAnalysis, now: Date) {
        self.analysis = analysis
        // Add reference-only positions between sparse samples. These are never measurements.
        var dates = Set(analysis.lastDay.map(\.date))
        for i in 0...96 { dates.insert(now.addingTimeInterval(-Double(i) * 900)) }
        let knots = dates.sorted().map { Knot(date: $0, reference: analysis.reference(at: $0)) }
        references = Dictionary(uniqueKeysWithValues: knots.map { ($0.date, $0.reference) })
        band = knots
    }
}

/// All positions use absolute time, including on a 23/25-hour clock-change day.
struct HRVTimeline: Sendable {
    enum Zone: Equatable, Sendable {
        case relaxed, steady, tense, recovery, insufficient, gap

        static func classify(_ value: Double, in range: ClosedRange<Double>) -> Self {
            if value > range.upperBound { return .relaxed }
            if value < range.lowerBound { return .tense }
            return .steady
        }

        var estimated: Bool { self == .relaxed || self == .steady || self == .tense }
    }

    struct Point: Sendable {
        let reading: HRVReading
        let reference: HRVAnalysis.Reference
        let zone: Zone
        let record: HealthInsight.CheckIn?
        var date: Date { reading.date }
        var value: Double { reading.milliseconds }
        var range: ClosedRange<Double>? { reference.range }
        var deviation: Double? {
            guard let range else { return nil }
            return value / ((range.lowerBound + range.upperBound) / 2) - 1
        }
    }

    struct Span: Sendable {
        let start: Date
        var end: Date
        let zone: Zone
        var duration: TimeInterval { end.timeIntervalSince(start) }
        var middle: Date { start.addingTimeInterval(duration / 2) }
    }

    struct Event: Sendable {
        let span: Span
        let target: Date
    }

    /// A scrub only changes HRVFocus. Share the same drawing until data or the window changes.
    let snapshotID = UUID()
    let start: Date
    let now: Date
    let hours: Int
    let points: [Point]
    let band: [HRVDay.Knot]
    let recovery: [Range<Date>]
    let spans: [Span]
    let events: [Event]
    let shares: [Zone: Int]
    let gapMinutes: Int
    var duration: TimeInterval { now.timeIntervalSince(start) }

    init(day: HRVDay, now: Date, hours: Int, records: [HealthInsight.CheckIn], workouts: [Date]) {
        self.now = now
        self.hours = hours
        let start = now.addingTimeInterval(-Double(hours) * 3600)
        self.start = start
        let analysis = day.analysis
        let records = records.filter { $0.at >= start.addingTimeInterval(-1800) && $0.at <= now && $0.metric == analysis.latest.metric.rawValue }
        let ends = workouts + records.filter { $0.feeling == .exercise }.map(\.at)
        let recovery = Self.recoveryRanges(ends: ends, start: start, now: now)
        self.recovery = recovery
        let readings = analysis.lastDay.filter { $0.date >= start && $0.date <= now }
        var pins: [Date: HealthInsight.CheckIn] = [:]
        for item in records where item.source == analysis.latest.sourceID {
            if let date = item.sampleAt { pins[date] = item }
            else if let date = readings.last(where: { $0.date <= item.at })?.date,
                    item.at.timeIntervalSince(date) <= HRVAnalysis.recentWindow { pins[date] = item }
        }
        let points = readings.compactMap { reading -> Point? in
            guard let reference = day.references[reading.date] else { return nil }
            let zone: Zone
            if recovery.contains(where: { $0.contains(reading.date) }) { zone = .recovery }
            else if let range = reference.range, analysis.recentMedian(at: reading.date) != nil {
                // The plotted ordinate and the headline are the same measured value. Coach uses
                // the more conservative 15-minute aggregate for calibration and notifications.
                zone = .classify(reading.milliseconds, in: range)
            } else { zone = .insufficient }
            return Point(reading: reading, reference: reference, zone: zone, record: pins[reading.date])
        }
        self.points = points
        // The clock keeps advancing even while the watch is not sending measurements.
        var visible = day.band.filter { $0.date >= start && $0.date <= now }
        if visible.first?.date != start { visible.insert(.init(date: start, reference: analysis.reference(at: start)), at: 0) }
        if visible.last?.date != now { visible.append(.init(date: now, reference: analysis.reference(at: now))) }
        band = visible
        let spans = Self.partition(points: points, start: start, now: now, recovery: recovery)
        self.spans = spans
        shares = Self.percentages(spans)
        gapMinutes = Int((spans.filter { $0.zone == .gap }.reduce(0) { $0 + $1.duration } / 60).rounded())
        events = Self.highlights(spans, points: points, minimum: hours == 1 ? 450 : 750)
    }

    private static func recoveryRanges(ends: [Date], start: Date, now: Date) -> [Range<Date>] {
        var result: [Range<Date>] = []
        for date in ends.sorted() where date <= now {
            let until = date.addingTimeInterval(1800)
            guard until > start else { continue }
            if let previous = result.last, date <= previous.upperBound {
                result[result.count - 1] = previous.lowerBound..<until
            } else { result.append(max(date, start)..<until) }
        }
        return result
    }

    // Split the time between adjacent measurements at its midpoint. Never carry a state across
    // an unsampled gap or beyond the last reading. Recovery is clipped to actual workout times.
    private static func partition(points: [Point], start: Date, now: Date, recovery: [Range<Date>]) -> [Span] {
        var result: [Span] = []
        func add(_ begin: Date, _ end: Date, _ zone: Zone) {
            guard end > begin else { return }
            if zone != .gap && result.last?.zone == zone { result[result.count - 1].end = end }
            else { result.append(Span(start: begin, end: end, zone: zone)) }
        }
        func append(_ begin: Date, _ end: Date, _ zone: Zone) {
            var cursor = begin
            let outside: Zone = zone == .recovery ? .insufficient : zone
            for interval in recovery where interval.lowerBound < end && interval.upperBound > begin {
                add(cursor, interval.lowerBound, outside)
                cursor = min(end, interval.upperBound)
                add(max(begin, interval.lowerBound), cursor, .recovery)
            }
            add(cursor, end, outside)
        }
        let first = points.first?.date ?? now
        append(start, first, first.timeIntervalSince(start) > HRVAnalysis.recentWindow ? .gap : .insufficient)
        for (left, right) in zip(points, points.dropFirst()) {
            let dt = right.date.timeIntervalSince(left.date)
            if dt > HRVAnalysis.recentWindow { append(left.date, right.date, .gap) }
            else {
                let middle = left.date.addingTimeInterval(dt / 2)
                append(left.date, middle, left.zone)
                append(middle, right.date, right.zone)
            }
        }
        if let last = points.last {
            append(last.date, now, now.timeIntervalSince(last.date) > HRVAnalysis.recentWindow ? .gap : .insufficient)
        }
        return result
    }

    private static func percentages(_ spans: [Span]) -> [Zone: Int] {
        var times: [Zone: TimeInterval] = [:]
        for span in spans where span.zone.estimated { times[span.zone, default: 0] += span.duration }
        let total = times.values.reduce(0, +)
        guard total > 0 else { return [:] }
        var result: [Zone: Int] = [:], elapsed = 0.0, previous = 0
        for zone in [Zone.relaxed, .steady, .tense] {
            elapsed += times[zone, default: 0]
            let cumulative = Int((100 * elapsed / total).rounded())
            result[zone] = cumulative - previous
            previous = cumulative
        }
        return result
    }

    private static func highlights(_ spans: [Span], points: [Point], minimum: TimeInterval) -> [Event] {
        let priority: [Zone: Int] = [.gap: 3, .recovery: 3, .tense: 2, .relaxed: 1]
        let candidates = spans.filter { priority[$0.zone] != nil && $0.duration >= minimum }.sorted {
            let a = priority[$0.zone]!, b = priority[$1.zone]!
            return a == b ? $0.duration > $1.duration : a > b
        }
        return candidates.prefix(3).sorted { $0.start < $1.start }.map { span in
            let matches = points.filter { $0.zone == span.zone && (span.start...span.end).contains($0.date) }
            let extreme = matches.min { a, b in
                if span.zone == .recovery { return abs(a.date.timeIntervalSince(span.middle)) < abs(b.date.timeIntervalSince(span.middle)) }
                return span.zone == .relaxed ? a.value > b.value : a.value < b.value
            }
            return Event(span: span, target: extreme?.date ?? span.middle)
        }
    }

    func fraction(_ date: Date) -> Double { date.timeIntervalSince(start) / duration }
    func date(at fraction: Double) -> Date { start.addingTimeInterval(min(1, max(0, fraction)) * duration) }

    // Allow a small finger target around isolated dots. Deep inside gaps there is no selection
    // to borrow from the other side, even if only one sample exists in the whole window.
    func nearest(to date: Date, tolerance: TimeInterval = 0) -> Point? {
        let nearest = points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        guard let nearest, let last = points.last else { return nil }
        if abs(nearest.date.timeIntervalSince(date)) <= tolerance { return nearest }
        guard let first = points.first, date >= first.date else { return nil }
        guard let span = spans.first(where: { $0.start <= date && date < $0.end }), span.zone != .gap,
              date <= last.date, (span.zone == .recovery) == (nearest.zone == .recovery),
              abs(nearest.date.timeIntervalSince(date)) <= HRVAnalysis.recentWindow / 2 else { return nil }
        return nearest
    }
}

struct HRVFocus {
    let point: HRVTimeline.Point?
    let reading: HRVReading?
    let date: Date
    let zone: HRVTimeline.Zone
    let record: HealthInsight.CheckIn?
    let historical: Bool
    let recovering: Bool
    let stale: Bool

    init(timeline: HRVTimeline, selected: Date?, records: [HealthInsight.CheckIn], analysis: HRVAnalysis) {
        historical = selected != nil
        let current: HRVTimeline.Point?
        if let selected { current = timeline.points.first { $0.date == selected } }
        else { current = timeline.points.last }
        let at = selected ?? timeline.now
        recovering = timeline.recovery.contains { $0.contains(at) }
        stale = selected == nil && at.timeIntervalSince(analysis.latest.date) > HRVAnalysis.recentWindow
        point = current
        reading = current?.reading ?? (selected == nil ? analysis.latest : nil)
        date = reading?.date ?? at
        if recovering { zone = .recovery }
        else if stale { zone = .gap }
        else if !historical && (current?.zone == .recovery || analysis.recentMedian(at: at) == nil) { zone = .insufficient }
        else { zone = current?.zone ?? .gap }
        if let current, !historical, !stale {
            record = records.last { item in
                item.backfilledAt == nil && item.source == current.reading.sourceID &&
                    (0..<HealthInsight.correctionWindow).contains(at.timeIntervalSince(item.at))
            }
        } else { record = current?.record }
    }
}
