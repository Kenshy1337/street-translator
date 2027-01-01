import SwiftUI
import UIKit

/// Единственный настраиваемый цвет. Всё остальное в приложении системное.
enum Accent: String, CaseIterable, Identifiable {
    case electric, indigo, violet, pink, red, orange, yellow, lime, emerald, graphite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .electric: "Электрик"
        case .indigo: "Индиго"
        case .violet: "Фиолетовый"
        case .pink: "Розовый"
        case .red: "Алый"
        case .orange: "Оранжевый"
        case .yellow: "Жёлтый"
        case .lime: "Лайм"
        case .emerald: "Изумруд"
        case .graphite: "Графит"
        }
    }

    var color: Color {
        switch self {
        case .electric: Color(hex: 0x4BA5FA)
        case .indigo: Color(hex: 0x5B6CFF)
        case .violet: Color(hex: 0xA06BFF)
        case .pink: Color(hex: 0xFF6FB5)
        case .red: Color(hex: 0xFF4D4F)
        case .orange: Color(hex: 0xFF8A3D)
        case .yellow: Color(hex: 0xFFCC33)
        case .lime: Color(hex: 0xA8E04B)
        case .emerald: Color(hex: 0x1FA97C)
        case .graphite: Color(hex: 0x8A8F98)
        }
    }

    /// Цвет значка поверх: на светлых оттенках белый не читается.
    var onColor: Color {
        switch self {
        case .yellow, .lime: .black
        default: .white
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static let page = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : UIColor(white: 0.955, alpha: 1) })
    static let card = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.13, alpha: 1) : .white })
}
