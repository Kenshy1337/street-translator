import SwiftUI

enum Mood: Equatable { case asleep, listening, hearing }

/// Капелька в наушниках. По ней сразу видно, что делает переводчик:
/// спит, слушает или услышала речь.
struct Mascot: View {
    var mood: Mood
    var loudness: Double // 0…1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let time = reduceMotion ? 1 : context.date.timeIntervalSinceReferenceDate
            GeometryReader { proxy in
                figure(size: proxy.size, time: time)
            }
        }
        .aspectRatio(0.86, contentMode: .fit)
        .animation(.spring(duration: 0.45, bounce: 0.45), value: mood)
        .accessibilityHidden(true)
    }

    private func figure(size: CGSize, time: Double) -> some View {
        let w = size.width, h = size.height
        let breath = sin(time * (mood == .asleep ? 1.3 : 2.2))
        let squash = mood == .hearing ? loudness * 0.06 : 0.012
        return ZStack {
            HeadphoneBand()
                .stroke(Palette.ink, style: .init(lineWidth: w * 0.065, lineCap: .round))

            DropShape()
                .fill(LinearGradient(colors: mood == .asleep ? Palette.dropAsleep : Palette.drop, startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .topLeading) {
                    // Блик, как на настоящей капле.
                    Ellipse()
                        .fill(.white.opacity(0.55))
                        .frame(width: w * 0.1, height: h * 0.17)
                        .rotationEffect(.degrees(28))
                        .offset(x: w * 0.24, y: h * 0.33)
                }

            face(w: w, h: h, time: time)

            ForEach([-1.0, 1.0], id: \.self) { side in
                RoundedRectangle(cornerRadius: w * 0.07, style: .continuous)
                    .fill(Palette.coral.gradient)
                    .frame(width: w * 0.16, height: h * 0.27)
                    .position(x: w * (0.5 + side * 0.44), y: h * 0.63)
            }
        }
        .scaleEffect(x: 1 - breath * squash, y: 1 + breath * squash + (mood == .hearing ? loudness * 0.05 : 0), anchor: .bottom)
        .rotationEffect(.degrees(mood == .asleep ? 7 : sin(time * 0.9) * 2.5), anchor: .bottom)
    }

    private func face(w: CGFloat, h: CGFloat, time: Double) -> some View {
        let blinking = mood != .asleep && time.truncatingRemainder(dividingBy: 3.7) < 0.13
        let glance = mood == .listening ? sin(time * 0.7) * 0.022 : 0
        return ZStack {
            ForEach([-1.0, 1.0], id: \.self) { side in
                Group {
                    if mood == .asleep {
                        Arc(bend: 0.9)
                            .stroke(Palette.ink, style: .init(lineWidth: w * 0.03, lineCap: .round))
                            .frame(width: w * 0.13, height: h * 0.035)
                    } else {
                        Ellipse()
                            .fill(.white)
                            .overlay {
                                Circle()
                                    .fill(Palette.ink)
                                    .overlay(alignment: .topTrailing) {
                                        Circle().fill(.white).frame(width: w * 0.03).offset(x: -w * 0.018, y: w * 0.018)
                                    }
                                    .frame(width: w * 0.115)
                                    .offset(x: w * glance)
                            }
                            .frame(width: w * 0.18, height: h * (mood == .hearing ? 0.19 : 0.165))
                            .scaleEffect(y: blinking ? 0.08 : 1)
                    }
                }
                .position(x: w * (0.5 + side * 0.145), y: h * 0.58)

                Ellipse()
                    .fill(Palette.coral.opacity(mood == .asleep ? 0.25 : 0.5))
                    .frame(width: w * 0.1, height: h * 0.045)
                    .position(x: w * (0.5 + side * 0.25), y: h * 0.715)
            }

            if mood == .hearing {
                // Рот открывается в такт громкости.
                Ellipse()
                    .fill(Palette.ink)
                    .frame(width: w * 0.13, height: h * (0.045 + loudness * 0.085))
                    .position(x: w * 0.5, y: h * 0.765)
            } else {
                Arc(bend: 1)
                    .stroke(Palette.ink, style: .init(lineWidth: w * 0.03, lineCap: .round))
                    .frame(width: w * (mood == .asleep ? 0.07 : 0.14), height: h * 0.035)
                    .position(x: w * 0.5, y: h * 0.75)
            }
        }
    }
}

private struct DropShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        func point(_ x: Double, _ y: Double) -> CGPoint { .init(x: rect.minX + w * x, y: rect.minY + h * y) }
        var path = Path()
        path.move(to: point(0.45, 0.06))
        path.addQuadCurve(to: point(0.57, 0.075), control: point(0.515, 0.015))
        path.addCurve(to: point(0.93, 0.64), control1: point(0.66, 0.24), control2: point(0.93, 0.38))
        path.addCurve(to: point(0.5, 1), control1: point(0.93, 0.86), control2: point(0.75, 1))
        path.addCurve(to: point(0.07, 0.64), control1: point(0.25, 1), control2: point(0.07, 0.86))
        path.addCurve(to: point(0.45, 0.06), control1: point(0.07, 0.38), control2: point(0.36, 0.26))
        path.closeSubpath()
        return path
    }
}

private struct HeadphoneBand: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        path.move(to: .init(x: w * 0.06, y: h * 0.6))
        path.addCurve(to: .init(x: w * 0.94, y: h * 0.6),
                      control1: .init(x: w * 0.02, y: h * 0.02), control2: .init(x: w * 0.98, y: h * 0.02))
        return path
    }
}

private struct Arc: Shape {
    var bend: Double
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: .init(x: rect.maxX, y: rect.minY), control: .init(x: rect.midX, y: rect.minY + rect.height * 2 * bend))
        return path
    }
}
