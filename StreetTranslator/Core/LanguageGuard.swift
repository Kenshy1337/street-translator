import Foundation

/// Изредка Gemini вдруг переводит не на тот язык, чаще всего на английский. Замечаем это по буквам.
struct LanguageGuard {
    private static let nonLatin: Set<String> = ["ru", "uk", "be", "bg", "sr", "mk", "ka", "hy", "el", "he", "ar", "fa", "ur",
                                                "hi", "bn", "ta", "te", "th", "ja", "ko", "zh", "kk", "mn"]
    private let isUseful: Bool
    private var recent = ""

    init(target: String) { isUseful = Self.nonLatin.contains(String(target.prefix(2))) }

    /// true — последние слова написаны латиницей, хотя язык перевода другой. Отдельные имена не в счёт.
    mutating func isWrong(after text: String) -> Bool {
        guard isUseful else { return false }
        recent = String((recent + text).suffix(50))
        let letters = recent.filter(\.isLetter)
        let latin = letters.filter { $0.isASCII }.count
        guard letters.count >= 30, Double(latin) > 0.9 * Double(letters.count),
              recent.split(separator: " ").count >= 5 else { return false }
        recent = ""
        return true
    }
}
