#if os(iOS)
import SwiftUI

extension HRVTimeline.Zone {
    var color: Color {
        switch self {
        case .relaxed: FridayTheme.adaptive(light: 0x129E6A, dark: 0x3CD59B)
        case .steady: FridayTheme.adaptive(light: 0x2E8EE6, dark: 0x5EB4FF)
        case .tense: FridayTheme.adaptive(light: 0xE5485D, dark: 0xFF6479)
        case .recovery: FridayTheme.adaptive(light: 0x7D8596, dark: 0xB0B8C9)
        case .insufficient, .gap: FridayTheme.adaptive(light: 0x6B717B, dark: 0x9BA6B5)
        }
    }

    var title: String {
        switch self {
        case .relaxed: "轻松"
        case .steady: "平稳"
        case .tense: "紧绷"
        case .recovery: "恢复中"
        case .insufficient: "等待测量"
        case .gap: "暂无记录"
        }
    }
}

extension Date {
    var healthTime: String {
        formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                            timeZone: .current, calendar: .current))
    }
}

struct HRVPlot: View {
    let timeline: HRVTimeline
    let point: HRVTimeline.Point?
    @Binding var selected: Date?

    var body: some View {
        GeometryReader { proxy in
            let plot = Plot(timeline, size: proxy.size)
            ZStack {
                ChartBackground(plot: plot, midnight: FridayTheme.isMidnight).equatable()
                Canvas { context, _ in
                    plot.drawCursor(in: &context, point: point, selected: selected)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let date = timeline.date(at: (value.location.x - plot.rect.minX) / plot.rect.width)
                let tolerance = min(180, 5 * timeline.duration / plot.rect.width)
                selected = timeline.nearest(to: date, tolerance: tolerance)?.date ?? date
            })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(friday: "沿曲线选择测量时间"))
        .accessibilityValue(accessibleValue)
        .accessibilityAdjustableAction { direction in
            let date = selected ?? timeline.now
            switch direction {
            case .increment: selected = timeline.points.first { $0.date > date }?.date
            case .decrement:
                if let previous = timeline.points.last(where: { $0.date < (point?.date ?? date) }) { selected = previous.date }
            @unknown default: break
            }
        }
    }

    private var accessibleValue: Text {
        guard let point else { return Text(friday: "暂无记录") }
        return Text(friday: "\(point.date.healthTime)，\(hrvNumber(point.value)) 毫秒")
    }
}

private struct ChartBackground: View, Equatable {
    let plot: Plot
    let midnight: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.plot.timeline.snapshotID == rhs.plot.timeline.snapshotID && lhs.plot.size == rhs.plot.size
            && lhs.midnight == rhs.midnight
    }

    var body: some View {
        Canvas { context, _ in
            plot.draw(in: &context, dark: scheme == .dark, highContrast: contrast == .increased)
        }
    }
}

private struct Plot {
    typealias Zone = HRVTimeline.Zone
    let timeline: HRVTimeline
    let rect: CGRect
    let size: CGSize
    let step: Double
    let floorMS: Double
    let ceilingMS: Double

    init(_ timeline: HRVTimeline, size: CGSize) {
        self.timeline = timeline
        self.size = size
        let ranges = timeline.band.compactMap(\.reference.range)
        let readings = timeline.points.map(\.value)
        let low = min(readings.min() ?? 30, ranges.map(\.lowerBound).min() ?? 30)
        let high = max(readings.max() ?? 60, ranges.map(\.upperBound).max() ?? 60)
        let target = max(10, (high - low) / (size.height > 320 ? 5 : 3))
        let magnitude = pow(10.0, floor(log10(target)))
        let step = ([1.0, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].first { $0 * magnitude >= target } ?? 10) * magnitude
        self.step = step
        floorMS = max(0, floor((low - step * 0.2) / step) * step)
        ceilingMS = max(floorMS + 3 * step, ceil((high + step * 0.2) / step) * step)
        rect = CGRect(x: 6, y: 13, width: max(1, size.width - (ceilingMS < 100 ? 34 : 43)), height: max(1, size.height - 39))
    }

    private func x(_ date: Date) -> CGFloat { rect.minX + timeline.fraction(date) * rect.width }
    private func y(_ value: Double) -> CGFloat { rect.maxY - (value - floorMS) / (ceilingMS - floorMS) * rect.height }
    private func position(_ point: HRVTimeline.Point) -> CGPoint { CGPoint(x: x(point.date), y: y(point.value)) }

    private func line(_ a: CGPoint, _ b: CGPoint) -> Path {
        var p = Path(); p.move(to: a); p.addLine(to: b); return p
    }

    func draw(in context: inout GraphicsContext, dark: Bool, highContrast: Bool) {
        let labels = FridayTheme.foreground.opacity(highContrast ? 0.9 : 0.64)
        let font = Font.system(size: 11).monospacedDigit()
        for value in stride(from: floorMS, through: ceilingMS, by: step) {
            let h = y(value)
            context.stroke(line(.init(x: rect.minX, y: h), .init(x: rect.maxX, y: h)),
                           with: .color(labels.opacity(0.22)), style: StrokeStyle(lineWidth: 0.9, dash: [2, 4]))
            let number = Text(verbatim: value.formatted(.number.precision(.fractionLength(0)))).font(font).foregroundColor(labels)
            context.draw(number, at: CGPoint(x: size.width, y: h), anchor: .trailing)
        }
        let ticks = min(timeline.hours == 24 ? 8 : timeline.hours == 1 ? 4 : 6, max(2, Int(rect.width / 67)))
        for i in 0...ticks {
            let date = timeline.date(at: Double(i) / Double(ticks))
            let title = Text(verbatim: date.healthTime).font(font).foregroundColor(labels)
            context.draw(title, at: CGPoint(x: x(date), y: size.height - 9), anchor: i == 0 ? .leading : i == ticks ? .trailing : .center)
        }
        context.draw(Text(verbatim: "ms").font(font).foregroundColor(labels),
                     at: .init(x: size.width, y: size.height - 9), anchor: .trailing)
        drawBand(in: &context, dark: dark)
        for interval in timeline.recovery {
            let left = x(interval.lowerBound), right = x(min(timeline.now, interval.upperBound))
            let area = Path(CGRect(x: left, y: rect.minY, width: right - left, height: rect.height))
            var stripes = context
            stripes.clip(to: area)
            stripes.fill(area, with: .color(Zone.recovery.color.opacity(0.085)))
            var hatch = Path()
            for dx in stride(from: left, to: right + rect.height, by: 7) {
                hatch.move(to: CGPoint(x: dx, y: rect.minY)); hatch.addLine(to: CGPoint(x: dx - rect.height, y: rect.maxY))
            }
            stripes.stroke(hatch, with: .color(Zone.recovery.color.opacity(0.32)), lineWidth: 0.7)
        }
        for span in timeline.spans where span.zone == .gap && x(span.end) - x(span.start) > 82 {
            context.draw(Text(friday: "暂无记录").font(font).foregroundColor(labels), at: .init(x: x(span.middle), y: rect.midY))
        }
        drawTrace(in: &context, dark: dark, lineWidth: highContrast ? 3.2 : 2.6)
        var previous = -CGFloat.infinity
        for point in timeline.points where point.record != nil {
            let p = position(point)
            dot(&context, at: p, color: Color.healthPaper, radius: 5)
            dot(&context, at: p, color: point.zone.color, radius: 3)
            guard let tag = point.record?.context, timeline.hours != 24 || size.width >= 510 else { continue }
            let text = context.resolve(Text(fridayString: tag.title).font(font).foregroundColor(labels))
            let width = text.measure(in: size).width + 8
            let center = min(rect.maxX - width / 2, max(rect.minX + width / 2, p.x))
            guard center - width / 2 > previous + 5 else { continue }
            let top = p.y < rect.midY ? p.y + 10 : p.y - 25
            let box = CGRect(x: center - width / 2, y: top, width: width, height: 16)
            context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(.healthPaper.opacity(0.92)))
            context.draw(text, at: .init(x: center, y: box.midY))
            previous = box.maxX
        }
    }

    private func drawBand(in context: inout GraphicsContext, dark: Bool) {
        var upper: [CGPoint] = [], lower: [CGPoint] = []
        func flush() {
            defer { upper.removeAll(keepingCapacity: true); lower.removeAll(keepingCapacity: true) }
            guard upper.count > 1 else { return }
            var band = Path(); band.addLines(upper + lower.reversed()); band.closeSubpath()
            context.fill(band, with: .color(Zone.steady.color.opacity(dark ? 0.11 : 0.08)))
            for edge in [upper, lower] {
                var p = Path(); p.addLines(edge)
                context.stroke(p, with: .color(Zone.steady.color.opacity(0.3)), style: StrokeStyle(lineWidth: 0.9, dash: [3, 4]))
            }
        }
        for knot in timeline.band {
            guard let range = knot.reference.range else { flush(); continue }
            upper.append(.init(x: x(knot.date), y: y(range.upperBound)))
            lower.append(.init(x: x(knot.date), y: y(range.lowerBound)))
        }
        flush()
    }

    /// Monotone cubic tangents avoid overshoot at peaks. Only the drawing is interpolated.
    /// Neither the selection nor a check-in can ever address an interpolated value.
    private func drawTrace(in context: inout GraphicsContext, dark: Bool, lineWidth: Double) {
        let points = timeline.points
        func slope(_ index: Int) -> Double? {
            guard index >= 0, index + 1 < points.count else { return nil }
            let a = points[index], b = points[index + 1], dt = b.date.timeIntervalSince(a.date)
            return dt <= HRVAnalysis.recentWindow ? (b.value - a.value) / dt : nil
        }
        func tangent(_ index: Int) -> Double {
            guard let left = slope(index - 1) else { return slope(index) ?? 0 }
            guard let right = slope(index) else { return left }
            return left * right > 0 ? 2 * left * right / (left + right) : 0
        }
        var trace: [CGPoint] = [], edge: [CGPoint] = []
        var current = Zone.insufficient
        func flush() {
            guard !trace.isEmpty else { return }
            var path = Path(); path.addLines(trace)
            let color = current.color
            if !edge.isEmpty {
                // Close only against the adjacent side of the reference band. An increasingly
                // deep dip gets more coral area even at the very bottom of the plot.
                var fill = path
                for p in edge.reversed() { fill.addLine(to: p) }
                fill.closeSubpath()
                let base = edge.map(\.y).reduce(0, +) / CGFloat(edge.count)
                let extreme = current == .relaxed ? trace.map(\.y).min()! : trace.map(\.y).max()!
                let colors = Gradient(colors: [color.opacity(0.04), color.opacity(dark ? 0.36 : 0.31)])
                context.fill(fill, with: .linearGradient(colors, startPoint: .init(x: 0, y: base), endPoint: .init(x: 0, y: extreme)))
            }
            let style = StrokeStyle(lineWidth: current == .recovery ? 2 : lineWidth, lineCap: .round,
                                    lineJoin: .round, dash: current == .recovery ? [3, 4] : [])
            context.stroke(path, with: .color(color), style: style)
            trace.removeAll(keepingCapacity: true); edge.removeAll(keepingCapacity: true)
        }
        for i in points.indices {
            let a = points[i]
            guard slope(i) != nil else {
                flush()
                if slope(i - 1) == nil { dot(&context, at: position(a), color: a.zone.color, radius: 2.8) }
                continue
            }
            let b = points[i + 1], dt = b.date.timeIntervalSince(a.date)
            let m = tangent(i) * dt, n = tangent(i + 1) * dt
            func value(_ t: Double) -> Double {
                let u = 1 - t
                return a.value + (b.value - a.value) * t * t * (3 - 2 * t) + t * u * (m * u - n * t)
            }
            let steps = max(5, min(64, Int(ceil((x(b.date) - x(a.date)) / 1.5))))
            var stops = (0...steps).map { Double($0) / Double(steps) }
            for interval in timeline.recovery {
                for limit in [interval.lowerBound, interval.upperBound] where a.date < limit && limit < b.date {
                    stops.append(limit.timeIntervalSince(a.date) / dt)
                }
            }
            if stops.count > steps + 1 { stops.sort() }
            for (from, to) in zip(stops, stops.dropFirst()) where to > from {
                let middle = (from + to) / 2
                let date = a.date.addingTimeInterval(dt * middle)
                var zone = Zone.insufficient
                var boundary: ((Double) -> Double)?
                if timeline.recovery.contains(where: { $0.contains(date) }) { zone = .recovery }
                else if let left = a.range, let right = b.range,
                        (middle < 0.5 ? a : b).zone.estimated {
                    let low = { (t: Double) in left.lowerBound + t * (right.lowerBound - left.lowerBound) }
                    let high = { (t: Double) in left.upperBound + t * (right.upperBound - left.upperBound) }
                    zone = .classify(value(middle), in: low(middle)...high(middle))
                    if zone == .relaxed { boundary = high }
                    if zone == .tense { boundary = low }
                }
                if zone != current { flush(); current = zone }
                func append(_ t: Double) {
                    let px = x(a.date.addingTimeInterval(dt * t))
                    trace.append(CGPoint(x: px, y: y(value(t))))
                    if let boundary { edge.append(CGPoint(x: px, y: y(boundary(t)))) }
                }
                if trace.isEmpty { append(from) }
                append(to)
            }
        }
    }

    private func dot(_ context: inout GraphicsContext, at p: CGPoint, color: Color, radius r: CGFloat) {
        context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(color))
    }

    func drawCursor(in context: inout GraphicsContext, point: HRVTimeline.Point?, selected: Date?) {
        let color = point?.zone.color ?? Zone.gap.color
        if let selected {
            let px = x(selected)
            context.stroke(line(.init(x: px, y: rect.minY - 5), .init(x: px, y: rect.maxY)), with: .color(color.opacity(0.45)),
                           style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        }
        guard let point else { return }
        let p = position(point)
        if let range = point.range, point.zone == .relaxed || point.zone == .tense {
            let anchor = point.zone == .relaxed ? range.upperBound : range.lowerBound
            context.stroke(line(p, .init(x: p.x, y: y(anchor))), with: .color(color.opacity(0.7)), lineWidth: 1.6)
        }
        dot(&context, at: p, color: color.opacity(0.15), radius: 9)
        dot(&context, at: p, color: .healthPaper, radius: 6)
        dot(&context, at: p, color: color, radius: 4.2)
    }
}
#endif
