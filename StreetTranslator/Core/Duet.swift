import Foundation

/// Два переводчика слышат весь разговор: один говорит женским голосом и в женском роде, другой — мужским.
/// Фразы у них одинаковые, поэтому в каждый момент слышен только нужный, и ничего не теряется.
///
/// Gemini выдаёт звук ровно, секунда за секунду, даже когда молчит. Поэтому всё здесь меряется
/// обычным временем: когда человек заговорил и какому моменту отвечает каждый кусочек перевода.
/// Правила подобраны на записях: bench/README.md.
struct Duet {
    struct Output: Equatable {
        var samples: [Float] = []
        var text = ""
    }

    private struct Word {
        let text: String
        let at: TimeInterval
        let startsSentence: Bool
    }

    private struct Session {
        var isReady = false
        var isLost = false
        /// Какому моменту отвечает конец пришедшего звука.
        var position: TimeInterval = 0
        /// Насколько `position` отставала от часов на последних кусочках.
        var leads: [TimeInterval] = []
        var audio: [Float] = []
        var audioStart: TimeInterval = 0
        var words: [Word] = []
        var shown = 0
        var endsSentence = true
        var originalEnds: [TimeInterval] = []
        /// Фраза, с которой началась текущая реплика.
        var turnWord: TimeInterval = 0
    }

    private enum Boundary { case found(cut: TimeInterval, word: Int), waiting(safe: TimeInterval) }

    private static let rate = GeminiProtocol.outputRate
    private static let frame = 240 // 10 мс
    private static let quietDb: Float = -42
    /// Без задержек сети кусочек приходит через столько после своего момента.
    private static let delivery = 0.97
    /// Шесть секунд кусочками по четверти.
    private static let patience = 24
    /// Перевод новой реплики начинается через 0,2–4 с после неё самой.
    private static let earliest = 0.2, latest = 4.0
    /// Раньше этого фраза может ещё относиться к прошлому человеку: сверяемся со счётом фраз.
    /// Дольше ждать нельзя: Gemini иногда склеивает две фразы в одну, и счёт не сойдётся.
    private static let doubtful = 0.8
    private static let stops = Set(".!?…。！？।")

    private var sessions = [Session(), Session()]
    private(set) var onAir = Speaker.woman
    private var playhead: TimeInterval = 0
    private var hasSpoken = false
    private var turnStart: TimeInterval = 0
    private var changes: [SpeakerTracker.Turn] = []
    /// Первый уже договорил, второй ещё не готов начать. `isExact` — конец первого найден по фразе, а не наугад.
    private var handover: (cut: TimeInterval, isExact: Bool)?
    private var lastShown: Speaker?

    /// Сеанс подключился.
    mutating func started(_ speaker: Speaker, at now: TimeInterval) -> Output {
        let position = now - Self.delivery
        let output = onAir == speaker ? emit(upTo: self[speaker].position, words: self[speaker].words.count) : Output()
        self[speaker] = Session(isReady: true, position: position, audioStart: position, turnWord: position)
        if onAir == speaker {
            playhead = position
            handover = nil
        } else if self[onAir].isLost {
            take(speaker, from: position, word: nil)
        }
        return output
    }

    /// Сеанса больше нет: дальше говорит другой.
    mutating func lost(_ speaker: Speaker) -> Output {
        self[speaker].isReady = false
        self[speaker].isLost = true
        guard onAir == speaker, self[speaker.other].isReady else { return Output() }
        let output = emit(upTo: self[speaker].position, words: self[speaker].words.count)
        take(speaker.other, from: max(playhead, self[speaker.other].audioStart), word: nil)
        return output
    }

    mutating func turn(_ turn: SpeakerTracker.Turn) -> Output {
        if !hasSpoken, !self[turn.speaker].isLost {
            onAir = turn.speaker
            playhead = self[onAir].audioStart
            turnStart = turn.start
            return advance()
        }
        // Мигнуло на полсекунды и вернулось: никто не сменился.
        if let last = changes.last, turn.start - last.start < 0.5, handover == nil {
            changes.removeLast()
        } else if turn.speaker != changes.last?.speaker ?? onAir {
            changes.append(turn)
        }
        return advance()
    }

    mutating func original(_ text: String, _ speaker: Speaker) {
        let position = self[speaker].position, characters = Array(text)
        for (i, character) in characters.enumerated() where Self.stops.contains(character) {
            let next = i + 1 < characters.count ? characters[i + 1] : " "
            if next == " " || next == "\"" { self[speaker].originalEnds.append(position + Double(i) / Double(characters.count)) }
        }
    }

    mutating func translation(_ text: String, _ speaker: Speaker) -> Output {
        let position = self[speaker].position, characters = Array(text)
        var word = "", start = 0
        func at(_ index: Int) -> TimeInterval { position + Double(index) / Double(max(1, characters.count)) }
        for (i, character) in characters.enumerated() {
            if word.isEmpty { start = i }
            // Слово хранится с пробелами перед ним: так текст собирается обратно без потерь.
            if character == " ", word.contains(where: { $0 != " " }) {
                add(word, at(start), speaker)
                word = ""
                start = i
            }
            word.append(character)
        }
        if !word.isEmpty { add(word, at(start), speaker) }
        return advance()
    }

    private mutating func add(_ text: String, _ at: TimeInterval, _ speaker: Speaker) {
        let bare = text.filter { !" \"»”".contains($0) }
        guard !bare.isEmpty else { return }
        self[speaker].words.append(Word(text: text, at: at, startsSentence: self[speaker].endsSentence))
        self[speaker].endsSentence = bare.last.map(Self.stops.contains) ?? false
    }

    mutating func audio(_ samples: [Float], _ speaker: Speaker, at now: TimeInterval) -> Output {
        if self[speaker].leads.isEmpty { shift(speaker, by: now - Self.delivery - self[speaker].position) }
        self[speaker].audio += samples
        self[speaker].position += Double(samples.count) / Self.rate
        keepTime(speaker, now)
        let output = advance()
        // Прошлое нужно, только чтобы второй мог начать свою фразу с начала.
        let keep = onAir == speaker && handover == nil ? playhead : min(playhead, self[speaker].position) - 6
        let drop = min(self[speaker].audio.count, Int((keep - 0.5 - self[speaker].audioStart) * Self.rate))
        if drop > Int(Self.rate) {
            self[speaker].audio.removeFirst(drop)
            self[speaker].audioStart += Double(drop) / Self.rate
        }
        return output
    }

    // MARK: -

    /// Сверяет часы сеанса. Раньше срока звук прийти не может. А опаздывает он часто: сервер замирает
    /// на секунду-две и досылает всё разом, часы от этого не сдвигаются. Поэтому вперёд переводим, только если отставание держится.
    private mutating func keepTime(_ speaker: Speaker, _ now: TimeInterval) {
        self[speaker].leads = Array((self[speaker].leads + [self[speaker].position - now]).suffix(Self.patience))
        let error = -Self.delivery - self[speaker].leads.max()!
        guard error < -0.02 || (error > 0.05 && self[speaker].leads.count == Self.patience) else { return }
        self[speaker].leads = self[speaker].leads.map { $0 + error }
        shift(speaker, by: error)
    }

    private mutating func shift(_ speaker: Speaker, by delta: TimeInterval) {
        self[speaker].position += delta
        self[speaker].audioStart += delta
        self[speaker].turnWord += delta
        self[speaker].originalEnds = self[speaker].originalEnds.map { $0 + delta }
        self[speaker].words = self[speaker].words.map { Word(text: $0.text, at: $0.at + delta, startsSentence: $0.startsSentence) }
        guard onAir == speaker else { return }
        playhead += delta
        if let handover { self.handover = (handover.cut + delta, handover.isExact) }
    }

    private subscript(speaker: Speaker) -> Session {
        get { sessions[speaker.rawValue] }
        set { sessions[speaker.rawValue] = newValue }
    }

    private mutating func advance() -> Output {
        var output = Output()
        func append(_ more: Output) { output.samples += more.samples; output.text += more.text }

        while let change = changes.first {
            let next = change.speaker
            guard next != onAir, self[next].isReady else {
                if next == onAir { turnStart = change.start }
                changes.removeFirst()
                handover = nil
                continue
            }
            if handover == nil {
                switch boundary(onAir, change, limit: change.start + Self.latest) {
                case .waiting(let safe):
                    append(emit(upTo: safe, words: chosenWord(onAir, change) ?? self[onAir].words.count))
                    return output
                case .found(let cut, let word):
                    append(emit(upTo: cut, words: word))
                    let isExact = chosenWord(onAir, change) != nil
                    if isExact { self[onAir].turnWord = self[onAir].words[word].at }
                    handover = (cut, isExact)
                }
            }
            guard let (cut, isExact) = handover else { return output }
            // Второй обычно уже наготове. Если нет — недолго ждём, тишина лучше повтора.
            let begin = isExact
                ? boundary(next, change, limit: min(change.start + Self.latest, cut + 1.6))
                : gap(next, from: cut - 0.4, word: nil)
            switch begin {
            case .found(let start, let word):
                let isChosen = isExact && chosenWord(next, change) != nil
                take(next, from: isChosen ? start : max(start, cut - 0.3), word: isChosen ? word : nil)
                turnStart = change.start
                changes.removeFirst()
            case .waiting:
                guard self[onAir].position > cut + 3, self[next].position < cut else { return output }
                // Второй отстал или молчит: продолжает первый.
                changes.removeFirst()
                handover = nil
            }
        }
        append(emit(upTo: self[onAir].position, words: self[onAir].words.count))
        return output
    }

    private mutating func take(_ speaker: Speaker, from start: TimeInterval, word: Int?) {
        let index = word ?? self[speaker].words.firstIndex { $0.at >= start - 0.7 } ?? self[speaker].words.count
        self[speaker].shown = index
        // Вступили посреди фразы: реплика всё равно началась с её начала, иначе собьётся счёт для следующей.
        let words = self[speaker].words
        let first = index < words.count && words[index].startsSentence ? index : words[..<index].lastIndex(where: \.startsSentence)
        self[speaker].turnWord = first.map { words[$0].at } ?? start
        onAir = speaker
        playhead = start
        handover = nil
    }

    /// Звук и текст того, кто сейчас звучит.
    private mutating func emit(upTo end: TimeInterval, words: Int) -> Output {
        var output = Output()
        let session = self[onAir]
        let from = max(0, Int(((playhead - session.audioStart) * Self.rate).rounded()))
        let to = min(session.audio.count, Int(((end - session.audioStart) * Self.rate).rounded()))
        if to > from {
            output.samples = Array(session.audio[from..<to])
            playhead = session.audioStart + Double(to) / Self.rate
        }
        if words > session.shown {
            output.text = session.words[session.shown..<words].map(\.text).joined()
            self[onAir].shown = words
            hasSpoken = true
            // Реплика другого человека начинается с новой строки.
            if let lastShown, lastShown != onAir { output.text = "\n" + output.text.drop { $0 == " " } }
            lastShown = onAir
        }
        return output
    }

    /// С какого слова сеанс переводит новую реплику.
    private func chosenWord(_ speaker: Speaker, _ change: SpeakerTracker.Turn) -> Int? {
        let session = self[speaker]
        // Сколько фраз успел сказать прошлый человек: столько должно быть и в переводе.
        let need = session.originalEnds.reduce(0) { $0 + ($1 > turnStart + 0.6 && $1 <= change.start + 0.45 ? 1 : 0) }
        var done = 0
        for (index, word) in session.words.enumerated() where word.startsSentence && word.at >= session.turnWord - 0.01 {
            let lag = word.at - change.start
            if lag > Self.latest { return nil }
            if lag >= Self.earliest, done >= need || lag > Self.doubtful, !isRepeat(speaker, index) { return index }
            done += 1
        }
        return nil
    }

    /// Второй чуть отстал и начинает с фразы, которую первый только что сказал.
    private func isRepeat(_ speaker: Speaker, _ index: Int) -> Bool {
        guard speaker != onAir, handover != nil else { return false }
        let said = self[onAir].words[..<self[onAir].shown]
        guard let start = said.lastIndex(where: \.startsSentence) else { return false }
        // Сравниваем начала слов: окончания различаются родом.
        func stems(_ words: ArraySlice<Word>) -> [String] {
            words.map { String($0.text.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(4)) }.filter { !$0.isEmpty }
        }
        let words = self[speaker].words[index...]
        let end = words.dropFirst().firstIndex(where: \.startsSentence) ?? words.endIndex
        let mine = stems(words[..<end]), theirs = Set(stems(said[start...]))
        // Одно слово не в счёт: «спасибо» в ответ на «спасибо» — не повтор.
        guard mine.count >= 2 else { return false }
        return Double(mine.filter(theirs.contains).count) / Double(mine.count) >= 0.6
    }

    private func boundary(_ speaker: Speaker, _ change: SpeakerTracker.Turn, limit: TimeInterval) -> Boundary {
        if let word = chosenWord(speaker, change) { return gap(speaker, from: self[speaker].words[word].at, word: word) }
        // Слова приходят раньше своего звука, поэтому всё, что уже пришло, — ещё прошлая реплика.
        guard self[speaker].position >= limit else { return .waiting(safe: self[speaker].position) }
        return gap(speaker, from: limit, word: nil)
    }

    /// Первая пауза после слова: по ней и режем.
    private func gap(_ speaker: Speaker, from: TimeInterval, word: Int?) -> Boundary {
        let session = self[speaker]
        let word = word ?? session.words.firstIndex { $0.at >= from } ?? session.words.count
        let begin = from + 0.1, hold = from + 1.1, end = from + 1.9
        var index = max(0, Int((begin - session.audioStart) * Self.rate))
        var quiet = 0
        func time(_ index: Int) -> TimeInterval { session.audioStart + Double(index) / Self.rate }
        while index + Self.frame <= session.audio.count, time(index) < end {
            quiet = PCM.levelDb(Array(session.audio[index..<index + Self.frame])) < Self.quietDb ? quiet + 1 : 0
            index += Self.frame
            if quiet >= 10 { return .found(cut: time(index) - 0.05, word: word) }
        }
        if time(index) >= end { return .found(cut: from + 0.9, word: word) }
        return .waiting(safe: min(time(index) - Double(quiet) * 0.01, hold))
    }
}
