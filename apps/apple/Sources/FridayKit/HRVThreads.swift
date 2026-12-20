#if os(iOS)
import SwiftUI

/// The five fine strokes are decorative. Only this small surface needs an animation clock.
struct HRVThreads: View {
    let zone: HRVTimeline.Zone
    let focus: Double
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var origin = Date.now
    @State private var offset = 0.0
    @State private var velocity = 0.0

    private var spread: Double { zone == .relaxed ? 1 : zone == .tense ? -1 : 0 }
    private var speed: Double {
        visible && zone.estimated && !reduceMotion && phase == .active ? 0.76 - 0.13 * spread : 0
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: velocity == 0)) { tick in
            let t = offset + max(0, tick.date.timeIntervalSince(origin)) * velocity
            Canvas { context, size in
                guard zone != .gap, zone != .insufficient, size.width > 1, size.height > 1 else { return }
                let w = Double(size.width), h = Double(size.height)
                let scale = min(h / 80, w / 218, 1.1)
                let inhale = (1 + sin(t - 0.3)) * 0.5
                let rest = zone == .recovery
                let halfGap = (rest ? 8 : 12.2 + 4.9 * spread) * scale * (0.9 + 0.19 * inhale)
                let amplitude = (rest ? 5.5 : 12.5 + 1.45 * spread) * scale * (0.92 + 0.19 * inhale)
                let bend = 0.457 + 0.056 * sin(0.77 * t - 0.15) + 0.023 * focus
                let slope = -0.49 + 0.64 * sin(0.66 * t) + 0.18 * focus
                let cycles = 1.235 - 0.145 * spread + 0.045 * sin(0.59 * t) - 0.14 * max(0, 1 - w / 280)
                let steps = max(78, Int(ceil(w / 2.8)))
                let color = zone.color
                let ink = GraphicsContext.Shading.linearGradient(Gradient(stops: [
                    .init(color: color.opacity(0), location: 0.01), .init(color: color, location: 0.2),
                    .init(color: color, location: 0.8), .init(color: color.opacity(0), location: 0.99)
                ]), startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
                for index in -2...2 {
                    let lane = Double(index) * 0.5, outer = abs(lane)
                    var path = Path()
                    for step in 0...steps {
                        let u = Double(step) / Double(steps)
                        let phi = 2 * Double.pi * u * cycles + slope
                        let envelope = 0.53 + 0.47 * sin(.pi * u)
                        let angle = phi + 0.15 * sin(phi + 0.46 * t) + 0.09 * lane
                        let wave = sin(angle) + 0.16 * cos(1.64 * phi - 0.86 * t + 0.6 * lane) + 0.1 * sin(0.56 * phi + 0.37 * t)
                        let fan = tanh((u - bend + 0.048 * lane) * 6.75) * (0.83 + 0.17 * cos(2 * phi - 0.45 * t + 0.3 * lane))
                        let delta = halfGap * (lane * fan + 0.085 * sin(lane * 3.1 + t + 1.6 * phi))
                        let dy = envelope * (wave * amplitude + delta) + scale * 2.4 * sin(u * .pi * 2 - 0.3 * t)
                        let y = h * 0.5 + dy * 0.99 / pow(1 + pow(dy / (h * 0.472), 6), 1.0 / 6)
                        let point = CGPoint(x: u * w, y: y)
                        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    context.opacity = (rest ? 0.65 : 1) * (index == 0 ? 0.73 : 0.58 - 0.29 * outer)
                    context.stroke(path, with: ink, lineWidth: 0.9 * (index == 0 ? 1.2 : 1 - 0.12 * outer))
                }
            }
        }
        .onChange(of: speed, initial: true) { _, speed in
            let now = Date.now
            offset += max(0, now.timeIntervalSince(origin)) * velocity
            origin = now
            velocity = speed
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}
#endif
