import SwiftUI

/// The Ada orb from the web's voice mode (Web/src/styles/orb.css): a lit sphere with the "A", drifting
/// rings, and sound bars that follow the microphone while Ada listens and her voice while she speaks.
/// Each state has its own color, crossfaded: idle green, listening mint, thinking blue, speaking gold,
/// error red. With Reduce Motion on, nothing moves; the states stay distinct by color, glow and the arc.
struct AdaOrb: View {
    enum State: String, CaseIterable { case idle, listening, thinking, speaking, error }

    var state: State
    var size: CGFloat = 210
    /// The live sound level, 0 to 1, read every frame. Zero means "no meter": the bars sway on their own.
    var level: () -> Double = { 0 }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.State private var meter = LevelSmoother()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let level = reduceMotion ? 0 : meter.next(level())
            OrbFrame(state: state, palette: Palette(state), size: size, time: time, level: level, metered: meter.metered, still: reduceMotion)
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.6), value: state)
        .modifier(ShakeOnError(active: state == .error && !reduceMotion))
        .onChange(of: state) { _, _ in meter.reset() }
    }

    struct Palette: Equatable {
        var orb: Color
        var ink: Color
        var base: Color

        init(_ state: State) {
            switch state {
            case .idle: (orb, ink, base) = (Color(hex: 0x3FBF8B), Color(hex: 0x8FCFB0), Color(hex: 0x10251A))
            case .listening: (orb, ink, base) = (Color(hex: 0x5CF2B0), Color(hex: 0xC2FFE0), Color(hex: 0x0C2A1D))
            case .thinking: (orb, ink, base) = (Color(hex: 0x62C3EE), Color(hex: 0xB0E3FB), Color(hex: 0x0D1C25))
            case .speaking: (orb, ink, base) = (AdaTheme.gold, AdaTheme.gold2, Color(hex: 0x211D13))
            case .error: (orb, ink, base) = (Color(hex: 0xEFA79F), Color(hex: 0xEFA79F), Color(hex: 0x241615))
            }
        }
    }
}

/// Smooths the level so the orb swells with a syllable and settles slowly after it, instead of flickering.
@MainActor
final class LevelSmoother {
    private var smoothed = 0.0
    /// Once a real level has been seen, keep following it through quiet moments.
    private(set) var metered = false

    func next(_ raw: Double) -> Double {
        let level = min(1, max(0, raw))
        smoothed += (level - smoothed) * (level > smoothed ? 0.45 : 0.12)
        if level > 0 { metered = true }
        return smoothed
    }

    func reset() {
        smoothed = 0
        metered = false
    }
}

private struct OrbFrame: View {
    let state: AdaOrb.State
    let palette: AdaOrb.Palette
    let size: CGFloat
    let time: TimeInterval
    let level: Double
    let metered: Bool
    let still: Bool

    private var active: Bool { state == .listening || state == .thinking || state == .speaking }
    private var paused: Bool { state == .error || still }

    /// Degrees turned after `time` for one turn every `period` seconds.
    private func spin(_ period: Double, reverse: Bool = false) -> Angle {
        guard !paused else { return .zero }
        let turn = (time / period).truncatingRemainder(dividingBy: 1) * 360
        return .degrees(reverse ? -turn : turn)
    }

    private var breathe: CGFloat {
        guard state == .idle, !still else { return 1 }
        return 1 + 0.02 * CGFloat((1 - cos(time * 2 * .pi / 6)) / 2)
    }

    private var talkPulse: CGFloat {
        guard state == .speaking, !metered, !still else { return 1 }
        // A steady talking pulse when there is no level to follow.
        let phase = (time / 1.1).truncatingRemainder(dividingBy: 1)
        let points: [(Double, Double)] = [(0, 1), (0.25, 1.09), (0.45, 1.02), (0.7, 1.12), (1, 1)]
        for index in 1..<points.count where phase <= points[index].0 {
            let (t0, v0) = points[index - 1]
            let (t1, v1) = points[index]
            let k = (phase - t0) / (t1 - t0)
            return CGFloat(v0 + (v1 - v0) * (0.5 - cos(k * .pi) / 2))
        }
        return 1
    }

    private var glowOpacity: Double {
        if state == .error { return 0.4 }
        if still { return state == .idle ? 0.45 : 0.8 }
        switch state {
        case .idle: return 0.3 + 0.3 * (1 - cos(time * 2 * .pi / 6)) / 2
        case .thinking: return 0.55 + 0.45 * (1 - cos(time * 2 * .pi / 2)) / 2
        case .speaking where !metered: return 0.55 + 0.45 * (1 - cos(time * 2 * .pi / 1.1)) / 2
        case .listening: return 0.85 + level * 0.15
        default: return 0.6 + level * 0.4
        }
    }

    var body: some View {
        ZStack {
            glow
            ripples
            outerRings
            sphere
            arc
            letter
            bars
        }
        .scaleEffect(breathe * (1 + CGFloat(level) * 0.045))
        .accessibilityHidden(true)
    }

    /// Soft halo around the orb, clear in the middle.
    private var glow: some View {
        Circle()
            .fill(RadialGradient(
                stops: [
                    .init(color: .clear, location: 0.54),
                    .init(color: palette.orb.opacity(0.22), location: 0.61),
                    .init(color: palette.orb.opacity(0.07), location: 0.78),
                    .init(color: .clear, location: 1),
                ],
                center: .center, startRadius: 0, endRadius: size * 0.86
            ))
            .frame(width: size * 1.72, height: size * 1.72)
            .opacity(glowOpacity)
            .scaleEffect(0.94 + CGFloat(level) * 0.22)
    }

    /// Rings that ripple outward while Ada listens or speaks, two half a beat apart.
    @ViewBuilder private var ripples: some View {
        if (state == .listening || state == .speaking), !still {
            let period = state == .listening ? 2.4 : 1.8
            ForEach(0..<2, id: \.self) { index in
                let phase = ((time / period) + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                let eased = 1 - pow(1 - phase, 2.2)
                Circle()
                    .strokeBorder(palette.orb.opacity(0.55), lineWidth: 1)
                    .frame(width: size, height: size)
                    .scaleEffect(1 + 0.6 * eased)
                    .opacity(0.5 * (1 - phase))
            }
        }
    }

    /// Two slightly uneven rings drifting around the outside.
    private var outerRings: some View {
        ZStack {
            WobblyCircle(seed: 0)
                .stroke(palette.orb.opacity(state == .listening ? 0.4 : 0.2), lineWidth: 1)
                .frame(width: size * 1.16, height: size * 1.16)
                .rotationEffect(spin(state == .thinking ? 3 : 13))
                .scaleEffect(1 + CGFloat(level) * 0.16)
            WobblyCircle(seed: 1)
                .stroke(palette.orb.opacity(0.08), lineWidth: 1)
                .frame(width: size * 1.32, height: size * 1.32)
                .rotationEffect(spin(state == .thinking ? 5 : 19, reverse: true))
                .scaleEffect(1 + CGFloat(level) * 0.1)
        }
    }

    /// The sphere: lit from the upper left, a slow sheen turning inside, three drifting inner rings.
    private var sphere: some View {
        ZStack {
            Circle().fill(palette.base)
            Circle().fill(RadialGradient(colors: [palette.ink.opacity(0.2), .clear], center: UnitPoint(x: 0.38, y: 0.28), startRadius: 0, endRadius: size * 0.42))
            Circle().fill(RadialGradient(colors: [palette.orb.opacity(0.11), .clear], center: UnitPoint(x: 0.6, y: 0.8), startRadius: 0, endRadius: size * 0.65))
            Circle()
                .fill(AngularGradient(stops: [
                    .init(color: .clear, location: 0.18),
                    .init(color: palette.ink.opacity(0.13), location: 0.3),
                    .init(color: .clear, location: 0.44),
                    .init(color: .clear, location: 0.66),
                    .init(color: palette.orb.opacity(0.1), location: 0.8),
                    .init(color: .clear, location: 0.92),
                ], center: .center))
                .rotationEffect(spin(state == .thinking ? 4 : state == .speaking ? 9 : 18))
            ForEach(0..<3, id: \.self) { index in
                let inset = [0.086, 0.167, 0.262][index]
                let period = state == .thinking ? [2.6, 2.0, 3.2][index] : [8.0, 6.0, 9.0][index]
                WobblyCircle(seed: index + 2)
                    .stroke(palette.orb.opacity(state == .thinking ? 0.28 : 0.15), lineWidth: 1)
                    .padding(size * inset)
                    .rotationEffect(spin(period, reverse: index != 1))
            }
            Circle().fill(RadialGradient(colors: [.clear, palette.orb.opacity(0.1)], center: .center, startRadius: size * 0.3, endRadius: size * 0.5))
        }
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(palette.orb.opacity(borderOpacity), lineWidth: 1.2))
        .frame(width: size, height: size)
    }

    private var borderOpacity: Double {
        switch state {
        case .idle: 0.3
        case .listening: 0.8
        case .thinking: 0.52
        case .speaking: 0.45 + level * 0.45
        case .error: 0.42
        }
    }

    /// A bright arc that sweeps around the orb while Ada works.
    @ViewBuilder private var arc: some View {
        if state == .thinking {
            Circle()
                .stroke(AngularGradient(stops: [
                    .init(color: .clear, location: 0.6),
                    .init(color: palette.orb.opacity(0.15), location: 0.72),
                    .init(color: palette.ink.opacity(0.95), location: 0.96),
                    .init(color: .clear, location: 1),
                ], center: .center), lineWidth: 2)
                .frame(width: size * 1.086, height: size * 1.086)
                .rotationEffect(still ? .degrees(-30) : spin(1.3))
                .transition(.opacity)
        }
    }

    private var letter: some View {
        let thinking = state == .thinking && !still
        let k: Double = thinking ? (1 - cos(time * 2 * Double.pi / 1.6)) / 2 : 0
        let thinkScale: CGFloat = 1 - 0.06 * CGFloat(k)
        let levelScale: CGFloat = 1 + CGFloat(level) * 0.18
        let scale: CGFloat = levelScale * talkPulse * thinkScale
        let lift: CGFloat = active ? -size * 0.06 : 0
        return Text("A")
            .font(.custom(AdaFont.Weight.medium.fontName, fixedSize: size * 0.24))
            .foregroundStyle(palette.ink)
            .shadow(color: palette.orb.opacity(0.28), radius: 15)
            .scaleEffect(scale)
            .opacity(1 - 0.35 * k)
            .offset(y: lift)
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: active)
    }

    /// Sound bars under the letter. They follow the level, sway without one, and become a wave of dots while Ada thinks.
    private var bars: some View {
        let gains: [Double] = [0.6, 0.74, 0.82, 0.74, 0.6]
        let delays: [Double] = [0, -0.35, -0.7, -0.2, -0.55]
        let barHeight = size * 0.12
        return HStack(spacing: size * 0.022) {
            ForEach(0..<5, id: \.self) { index in
                Capsule()
                    .fill(palette.ink)
                    .shadow(color: palette.orb.opacity(0.6), radius: 4)
                    .frame(width: max(3, size * 0.024), height: barHeight)
                    .scaleEffect(x: 1, y: barScale(index, gain: gains[index], delay: delays[index]), anchor: .center)
                    .offset(y: dotLift(index))
                    .opacity(state == .thinking ? dotOpacity(index) : 1)
            }
        }
        .frame(height: barHeight)
        .offset(y: size * 0.22)
        .opacity(active ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: active)
    }

    private func barScale(_ index: Int, gain: Double, delay: Double) -> CGFloat {
        if still { return 0.5 }
        switch state {
        case .thinking: return 0.22
        case .listening, .speaking:
            if metered { return CGFloat(0.18 + level * gain) }
            let period = state == .listening ? 1.6 : 1.1
            let phase = ((time + delay) / period).truncatingRemainder(dividingBy: 1)
            let p = phase < 0 ? phase + 1 : phase
            let keys: [(Double, Double)] = [(0, 0.22), (0.3, 0.85), (0.55, 0.4), (0.8, 0.7), (1, 0.22)]
            for k in 1..<keys.count where p <= keys[k].0 {
                let span = (p - keys[k - 1].0) / (keys[k].0 - keys[k - 1].0)
                return CGFloat(keys[k - 1].1 + (keys[k].1 - keys[k - 1].1) * (0.5 - cos(span * .pi) / 2))
            }
            return 0.22
        default: return 0.2
        }
    }

    private func dotPhase(_ index: Int) -> Double {
        let p = ((time - Double(index) * 0.12) / 1.2).truncatingRemainder(dividingBy: 1)
        return p < 0 ? p + 1 : p
    }

    /// The thinking wave: each dot rises and brightens in turn.
    private func dotLift(_ index: Int) -> CGFloat {
        guard state == .thinking, !still else { return 0 }
        let p = dotPhase(index)
        let rise = p < 0.6 ? sin(p / 0.6 * .pi) : 0
        return -size * 0.03 * CGFloat(rise)
    }

    private func dotOpacity(_ index: Int) -> Double {
        guard !still else { return 0.7 }
        let p = dotPhase(index)
        return 0.35 + 0.65 * (p < 0.6 ? sin(p / 0.6 * .pi) : 0)
    }
}

/// A slightly uneven circle, so the rings look hand drawn and visibly drift as they turn.
private struct WobblyCircle: Shape {
    var seed: Int

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let phase = Double(seed) * 1.7
        var path = Path()
        let steps = 96
        for step in 0...steps {
            let angle = Double(step) / Double(steps) * 2 * .pi
            let wobble = 1 + 0.025 * sin(2 * angle + phase) + 0.015 * cos(3 * angle + phase * 0.6)
            let point = CGPoint(x: center.x + CGFloat(cos(angle) * wobble) * radius, y: center.y + CGFloat(sin(angle) * wobble) * radius)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// A short shake when something goes wrong, then still.
private struct ShakeOnError: ViewModifier {
    var active: Bool
    @State private var shakes: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .modifier(Shake(amount: 7, shakes: shakes))
            .onChange(of: active) { _, isActive in
                guard isActive else { return }
                withAnimation(.easeInOut(duration: 0.45)) { shakes += 1 }
            }
    }

    private struct Shake: GeometryEffect {
        var amount: CGFloat
        var shakes: CGFloat
        var animatableData: CGFloat {
            get { shakes }
            set { shakes = newValue }
        }

        func effectValue(size: CGSize) -> ProjectionTransform {
            let progress = shakes - shakes.rounded(.down)
            let damping = 1 - progress
            return ProjectionTransform(CGAffineTransform(translationX: amount * damping * sin(progress * .pi * 4), y: 0))
        }
    }
}

#Preview("Orb states") {
    ScrollView {
        VStack(spacing: 60) {
            ForEach(AdaOrb.State.allCases, id: \.self) { state in
                VStack(spacing: 24) {
                    Text(state.rawValue.uppercased()).font(AdaFont.kicker).foregroundStyle(AdaTheme.dim)
                    AdaOrb(state: state, size: 160)
                }
            }
        }
        .padding(60)
    }
    .background(AdaTheme.background)
}
