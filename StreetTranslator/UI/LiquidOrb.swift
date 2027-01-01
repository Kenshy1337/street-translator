import SwiftUI

enum Mood: Equatable { case off, listening, hearing }

extension Color {
    static let emerald = Color(red: 0.06, green: 0.42, blue: 0.32)
}

/// Одна капля жидкого стекла. Когда рядом говорят, от неё отходят капли поменьше
/// и сливаются обратно. Всё остальное время она спокойна.
struct LiquidOrb: View {
    var mood: Mood
    var loudness: Double // 0…1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let size: CGFloat = 148
    private let droplets: [(size: CGFloat, speed: Double, phase: Double)] = [(46, 0.5, 0.4), (34, -0.4, 2.5), (40, 0.35, 4.4)]

    var body: some View {
        TimelineView(.animation(paused: mood != .hearing || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            GlassEffectContainer(spacing: 22) {
                ZStack {
                    ForEach(droplets.indices, id: \.self) { index in
                        let item = droplets[index]
                        let angle = item.phase + time * item.speed
                        let distance = mood == .hearing && !reduceMotion ? 64 + loudness * 42 : 0
                        glass(item.size).offset(x: cos(angle) * distance, y: sin(angle) * distance)
                    }
                    glass(size)
                }
            }
        }
        .overlay {
            Image(systemName: mood == .off ? "ear" : "stop.fill")
                .font(.system(size: mood == .off ? 46 : 36, weight: .medium))
                .foregroundStyle(mood == .off ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 240, height: 230)
        .animation(.spring(duration: 0.5, bounce: 0.3), value: mood)
        .animation(.spring(duration: 0.3, bounce: 0.25), value: loudness)
    }

    private func glass(_ diameter: CGFloat) -> some View {
        Circle()
            .fill(.clear)
            .frame(width: diameter, height: diameter)
            .glassEffect(.regular.tint(mood == .off ? nil : .emerald.opacity(0.75)).interactive(), in: .circle)
    }
}
