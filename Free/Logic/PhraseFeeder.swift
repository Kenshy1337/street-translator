import Foundation

/// Решает, какой кусок распознанного текста пора переводить.
///
/// Распознавание на телефоне сначала выдаёт черновик и ещё несколько секунд его правит.
/// Ждать чистовик долго, а переводить каждое слово бессмысленно. Поэтому берём законченные
/// предложения, которые перестали меняться; длинные режем по запятой.
/// Сказанное вслух уже не вернуть, так что каждое слово отдаём ровно один раз.
public struct PhraseFeeder {
    /// Сколько секунд слово не должно меняться, чтобы ему поверить.
    public var stableFor: TimeInterval = 0.5
    /// Текст не меняется столько секунд — человек замолчал, отдаём остаток.
    public var silence: TimeInterval = 1.2
    public var clauseWords = 8
    public var maxWords = 20

    private struct Word {
        var text: String
        var since: TimeInterval
    }

    private var final: [Word] = []
    private var draft: [Word] = []
    /// Сколько слов от начала `final + draft` уже отдано.
    private var given = 0
    private var tail: [String] = []
    private var lastChange: TimeInterval = -.infinity

    public init() {}

    /// Слов ждёт перевода.
    public var pending: Int { max(0, final.count + draft.count - given) }

    public mutating func update(_ text: String, isFinal: Bool, at now: TimeInterval) -> [String] {
        let new = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if new != draft.map(\.text) { lastChange = now }
        let words = new.enumerated().map { index, word in
            Word(text: word, since: index < draft.count && draft[index].text == word ? draft[index].since : now)
        }
        if isFinal {
            final += words
            draft = []
        } else {
            draft = words
        }
        realign()
        return take(at: now)
    }

    /// Вызывать несколько раз в секунду: слова «созревают» и без новых событий.
    public mutating func take(at now: TimeInterval) -> [String] {
        var phrases: [String] = []
        while let end = cut(at: now) {
            let words = (final + draft)[given..<end].map(\.text)
            given = end
            tail = Array((tail + words.map(Self.key)).suffix(4))
            let phrase = words.joined(separator: " ")
            if phrase.contains(where: { $0.isLetter || $0.isNumber }) { phrases.append(phrase) }
        }
        // За шесть часов лекции текст не должен копиться.
        let old = min(given, final.count) - 6
        if old > 0 {
            final.removeFirst(old)
            given -= old
        }
        return phrases
    }

    /// Возвращает номер слова, перед которым заканчивается готовая фраза.
    private func cut(at now: TimeInterval) -> Int? {
        let words = final + draft
        guard given < words.count else { return nil }
        if now - lastChange >= silence { return words.count }

        var comma: Int?
        for index in given..<words.count {
            guard index < final.count || now - words[index].since >= stableFor else { return nil }
            let count = index - given + 1
            let text = words[index].text
            // Точка в самом конце черновика часто исчезает со следующим словом.
            if Self.endsSentence(text), index < final.count || index + 1 < words.count { return index + 1 }
            guard index + 2 < words.count else { return nil }
            if let last = text.last, ",;:—–".contains(last) {
                if count >= clauseWords { return index + 1 }
                if count >= 4 { comma = index + 1 }
            }
            if count >= maxWords { return comma ?? index + 1 }
        }
        return nil
    }

    /// Чистовик иногда отличается от черновика на слово-другое («gonna» → «going to»).
    /// Находим место, где остановились, по последним отданным словам, чтобы ничего не повторить и не потерять.
    private mutating func realign() {
        guard !tail.isEmpty else { return }
        let words = (final + draft).map { Self.key($0.text) }
        func score(_ position: Int) -> Int {
            guard position <= words.count else { return 0 }
            return zip(words[..<position].suffix(tail.count).reversed(), tail.reversed()).filter(==).count
        }
        var best = given, bestScore = score(given)
        for shift in 1...5 {
            for position in [given - shift, given + shift] where position >= 0 {
                let value = score(position)
                if value > bestScore, value >= min(2, tail.count) { best = position; bestScore = value }
            }
        }
        given = best
    }

    private static func key(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "st", "vs", "etc", "eg", "ie", "no", "fig", "bzw", "ca", "nr", "sr", "sra"]

    static func endsSentence(_ word: String) -> Bool {
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'»”’)"))
        guard let last = bare.last, ".!?…".contains(last) else { return false }
        guard last == "." else { return true }
        let body = key(bare)
        // «U.S.», «J.», «e.g.», «Dr.» — не конец предложения.
        return !(body.count == 1 && body.first?.isLetter == true) && !bare.dropLast().contains(".") && !abbreviations.contains(body)
            || (bare.dropLast().contains(".") && body.allSatisfy(\.isNumber) && !body.isEmpty)
    }
}
