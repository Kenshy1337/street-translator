import SwiftUI

enum Palette {
    static let ink = Color(red: 0.07, green: 0.17, blue: 0.22)
    static let coral = Color(red: 1, green: 0.45, blue: 0.36)
    static let drop = [Color(red: 0.45, green: 0.93, blue: 0.9), Color(red: 0.08, green: 0.68, blue: 0.78)]
    static let dropAsleep = [Color(red: 0.72, green: 0.84, blue: 0.86), Color(red: 0.46, green: 0.62, blue: 0.68)]
}

/// Мягкий цветной фон: стеклу нужно что-то преломлять.
struct Backdrop: View {
    var mood: Mood
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [mood == .hearing ? 0.56 : 0.44, 0.52], [1, 0.45],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: colors
        )
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.1), value: mood)
    }

    private var colors: [Color] {
        let base: Color, soft: Color, glow: Color, warm: Color
        if scheme == .dark {
            base = Color(red: 0.03, green: 0.08, blue: 0.11)
            soft = Color(red: 0.04, green: 0.17, blue: 0.21)
            glow = Color(red: 0.03, green: 0.36, blue: 0.4)
            warm = Color(red: 0.42, green: 0.2, blue: 0.19)
        } else {
            base = Color(red: 0.95, green: 0.985, blue: 0.98)
            soft = Color(red: 0.82, green: 0.95, blue: 0.94)
            glow = Color(red: 0.55, green: 0.88, blue: 0.88)
            warm = Color(red: 1, green: 0.82, blue: 0.74)
        }
        switch mood {
        case .asleep: return [base, base, base, base, soft, base, soft, soft, base]
        case .listening: return [base, base, soft, soft, glow, soft, glow, glow, soft]
        case .hearing: return [base, base, base, soft, glow, soft, soft, warm, soft]
        }
    }
}
