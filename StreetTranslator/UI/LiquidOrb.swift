import SwiftUI

/// Капля жидкого стекла. Молчит — гладкая. Слушает — от неё лениво отходят капли.
/// Слышит голос — они разлетаются тем дальше, чем он громче, и сливаются обратно.
struct LiquidOrb: View {
    var mood: Mood
    var loudness: Double // 0…1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let core: CGFloat = 156
    private let droplets: [(size: CGFloat, speed: Double, phase: Double)] = [
        (58, 0.42, 0), (44, -0.33, 1.3), (50, 0.27, 2.6), (36, -0.5, 3.7), (42, 0.37, 4.9),
    ]

    var body: some View {
        TimelineView(.animation(paused: mood == .off || reduceMotion)) { context in
            let time = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            GlassEffectContainer(spacing: 26) {
                ZStack {
                    ForEach(droplets.indices, id: \.self) { index in
                        droplet(index, time: time)
                    }
                    Circle()
                        .fill(.clear)
                        .frame(width: core, height: core)
                        .glassEffect(.regular.tint(Palette.emerald.opacity(mood == .off ? 0.12 : 0.55)).interactive(), in: .circle)
                        .overlay { symbol }
                        .scaleEffect(1 + (mood == .hearing ? loudness * 0.07 : 0))
                }
            }
        }
        .frame(width: 290, height: 250)
        .animation(.spring(duration: 0.55, bounce: 0.35), value: mood)
        .animation(.spring(duration: 0.3, bounce: 0.3), value: loudness)
    }

    private func droplet(_ index: Int, time: Double) -> some View {
        let item = droplets[index]
        let angle = item.phase + time * item.speed
        let wave = sin(time * 1.3 + item.phase * 2)
        let distance: Double = switch mood {
        case .off: 0
        case .listening: 70 + wave * 9
        case .hearing: 78 + loudness * 34 + wave * 10
        }
        return Circle()
            .fill(.clear)
            .frame(width: item.size, height: item.size)
            .glassEffect(.regular.tint(Palette.emerald.opacity(0.4)), in: .circle)
            .offset(x: cos(angle) * distance, y: sin(angle) * distance * 0.9)
    }

    private var symbol: some View {
        Image(systemName: "waveform")
            .font(.system(size: 52, weight: .semibold))
            .foregroundStyle(mood == .off ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.pearl))
            .symbolEffect(.variableColor.iterative, isActive: mood == .hearing && !reduceMotion)
    }
}
