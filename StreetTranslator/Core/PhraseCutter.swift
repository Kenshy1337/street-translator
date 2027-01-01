import Foundation

/// Режет поток текста на куски, которые можно сразу произнести:
/// до знака препинания, а если его долго нет — по словам.
struct PhraseCutter {
    var maxWords = 7
    private var buffer = ""

    mutating func add(_ text: String) -> [String] {
        buffer += text
        var phrases: [String] = []
        while let end = cutIndex() {
            append(String(buffer[..<end]), to: &phrases)
            buffer = String(buffer[end...])
        }
        return phrases
    }

    /// Новых слов больше нет: отдаём остаток.
    mutating func flush() -> String? {
        var phrases: [String] = []
        append(buffer, to: &phrases)
        buffer = ""
        return phrases.first
    }

    private func append(_ text: String, to phrases: inout [String]) {
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if phrase.contains(where: { $0.isLetter || $0.isNumber }) { phrases.append(phrase) }
    }

    private func cutIndex() -> String.Index? {
        var words = 0
        var inWord = false
        var index = buffer.startIndex
        while index < buffer.endIndex {
            let character = buffer[index]
            let next = buffer.index(after: index)
            if character.isWhitespace {
                if inWord { words += 1; inWord = false }
                if words >= maxWords { return next }
            } else {
                inWord = true
                // Знак считается концом, только когда за ним пробел: «3.5» и «12,50» не режем.
                if next < buffer.endIndex, buffer[next].isWhitespace {
                    if ".!?…;:".contains(character) { return next }
                    if ",—–".contains(character), words >= 2 { return next }
                }
            }
            index = next
        }
        // «Привет!» в самом конце: после восклицания и вопроса ждать нечего.
        if let last = buffer.last, "!?…".contains(last) { return buffer.endIndex }
        return nil
    }
}
