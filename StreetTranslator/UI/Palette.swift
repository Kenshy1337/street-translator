import SwiftUI

enum Mood: Equatable { case off, listening, hearing }

/// Одна гамма: тёмный изумруд и жемчуг.
enum Palette {
    static let emerald = Color(red: 0.05, green: 0.36, blue: 0.27)
    static let pearl = Color(red: 0.86, green: 0.95, blue: 0.9)
}

/// Спокойный фон со светом за каплей: стеклу нужно что-то преломлять.
struct Backdrop: View {
    var mood: Mood
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        MeshGradient(
            width: 3, height: 4,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.38], [0.5, 0.42], [1, 0.36],
                [0, 0.7], [mood == .hearing ? 0.58 : 0.45, mood == .off ? 0.78 : 0.7], [1, 0.72],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: colors
        )
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.4), value: mood)
    }

    private var colors: [Color] {
        let base: Color, soft: Color, mid: Color, glow: Color
        if scheme == .dark {
            base = Color(red: 0.025, green: 0.04, blue: 0.035)
            soft = Color(red: 0.03, green: 0.085, blue: 0.068)
            mid = Color(red: 0.035, green: 0.2, blue: 0.155)
            glow = Color(red: 0.16, green: 0.5, blue: 0.39)
        } else {
            base = Color(red: 0.965, green: 0.97, blue: 0.96)
            soft = Color(red: 0.9, green: 0.935, blue: 0.915)
            mid = Color(red: 0.74, green: 0.86, blue: 0.8)
            glow = Color(red: 0.42, green: 0.69, blue: 0.58)
        }
        switch mood {
        case .off: return [base, base, base, base, base, base, base, mid, soft, base, soft, base]
        case .listening: return [base, base, base, base, soft, base, soft, glow, mid, base, mid, soft]
        case .hearing: return [base, base, base, soft, mid, soft, mid, glow, mid, soft, mid, mid]
        }
    }
}
