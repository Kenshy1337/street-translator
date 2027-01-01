import Foundation

/// Откуда идёт речь.
enum SoundSource {
    case around // люди рядом, через микрофон
    case phone  // видео и подкасты внутри телефона
}

enum SourcePlan {
    /// Наушники нужны только для людей рядом: без них микрофон услышал бы перевод из динамика.
    /// Звук телефона iOS отдаёт напрямую, поэтому его можно переводить и вслух.
    static func sources(headphones: Bool, microphone: Bool, phone: Bool) -> Set<SoundSource> {
        var sources: Set<SoundSource> = []
        if headphones, microphone { sources.insert(.around) }
        if phone { sources.insert(.phone) }
        return sources
    }
}
