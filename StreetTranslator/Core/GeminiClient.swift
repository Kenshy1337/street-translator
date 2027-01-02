import Foundation

/// Чьим голосом звучит перевод.
enum VoiceChoice: Equatable {
    /// Подражает говорящему.
    case natural
    /// Женщины и мужчины отдельно: голос и род совпадают, но Gemini слышит разговор по частям и ошибается чаще.
    case split
    /// Один голос на всех.
    case single(String)

    init(name: String) {
        self = name.isEmpty ? .natural : name == "split" ? .split : .single(name)
    }
}

extension GeminiClient {
    /// Сеансы для одной линии перевода: один или два, сначала женский.
    static func clients(apiKey: String, model: String, targetLanguage: String, voice: VoiceChoice,
                        instruction: (Speaker) -> String? = { $0.instruction }) -> [GeminiClient] {
        guard voice == .split else {
            var name: String?
            if case .single(let chosen) = voice { name = chosen }
            return [GeminiClient(apiKey: apiKey, model: model, targetLanguage: targetLanguage, voice: name)]
        }
        return Speaker.allCases.map {
            GeminiClient(apiKey: apiKey, model: model, targetLanguage: targetLanguage,
                         instruction: instruction($0))
        }
    }
}

/// WebSocket к Gemini. Подключается сам, когда есть что отправить,
/// и переподключается, если сервер закрыл сессию (у Live API они ограничены по времени).
final class GeminiClient {
    var onEvent: ((GeminiProtocol.ServerEvent) -> Void)?
    var onSent: ((Int) -> Void)?
    var onFatal: ((String) -> Void)?
    var onLog: ((String) -> Void)?

    private let apiKey: String
    private let model: String
    private let targetLanguage: String
    private let voice: String?
    private let instruction: String?
    private let endpoint: URL
    private let queue = DispatchQueue(label: "gemini.client")
    private let session = URLSession(configuration: .default)
    private var task: URLSessionWebSocketTask?
    private var isReady = false
    private var isStopped = false
    private var failures = 0
    private var pending: [Data] = []
    private var spokenLanguage: String?
    private let maxPending = 100 // 10 секунд

    init(apiKey: String, model: String, targetLanguage: String, voice: String? = nil, instruction: String? = nil,
         endpoint: URL = GeminiProtocol.endpoint) {
        self.apiKey = apiKey
        self.model = model
        self.targetLanguage = targetLanguage
        self.voice = voice
        self.instruction = instruction
        self.endpoint = endpoint
    }

    /// Новый сеанс не слышал начала разговора и первую фразу может принять за другой язык. Подсказываем.
    func expect(language code: String) {
        queue.async { self.spokenLanguage = Locale(identifier: "en").localizedString(forLanguageCode: code) }
    }

    func connect() { queue.async { self.openIfNeeded() } }

    func send(_ chunks: [Data]) {
        queue.async {
            guard !self.isStopped else { return }
            self.pending.append(contentsOf: chunks)
            if self.pending.count > self.maxPending {
                self.pending.removeFirst(self.pending.count - self.maxPending)
            }
            self.openIfNeeded()
            self.flush()
        }
    }

    func stop() {
        queue.async {
            self.isStopped = true
            self.pending.removeAll()
            self.task?.cancel(with: .normalClosure, reason: nil)
            self.task = nil
            self.session.invalidateAndCancel()
        }
    }

    private func openIfNeeded() {
        guard task == nil, !isStopped else { return }
        isReady = false
        var request = URLRequest(url: endpoint)
        // Ключ в заголовке, а не в адресе: адреса часто попадают в логи.
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 16 * 1024 * 1024
        task = socket
        socket.resume()
        receive(on: socket)
        let hint = instruction.map { text in spokenLanguage.map { text + " The conversation is mostly in \($0)." } ?? text }
        do {
            let setup = try GeminiProtocol.setup(model: model, targetLanguage: targetLanguage, voice: voice, instruction: hint)
            onLog?("подключаюсь: \(model), голос \(voice ?? "как у говорящего")")
            socket.send(.string(setup)) { [weak self] error in
                if let error { self?.fail(socket, error) }
            }
        } catch {
            fail(socket, error)
        }
    }

    private func flush() {
        guard isReady, let socket = task, !pending.isEmpty else { return }
        let chunks = pending
        pending.removeAll()
        for chunk in chunks {
            guard let message = try? GeminiProtocol.audio(chunk) else { continue }
            socket.send(.string(message)) { [weak self] error in
                if let error { self?.fail(socket, error) }
            }
            onSent?(chunk.count)
        }
    }

    private func receive(on socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard socket === self.task else { return }
                switch result {
                case .success(let message):
                    let data: Data
                    switch message {
                    case .data(let raw): data = raw
                    case .string(let text): data = Data(text.utf8)
                    @unknown default: data = Data()
                    }
                    for event in GeminiProtocol.parse(data) {
                        if event == .ready {
                            self.isReady = true
                            self.failures = 0
                            self.flush()
                        }
                        self.onEvent?(event)
                    }
                    self.receive(on: socket)
                case .failure(let error):
                    self.fail(socket, error)
                }
            }
        }
    }

    private func fail(_ socket: URLSessionWebSocketTask, _ error: Error) {
        queue.async {
            guard socket === self.task, !self.isStopped else { return }
            let wasReady = self.isReady
            let reason = socket.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? error.localizedDescription
            self.onLog?("соединение закрыто (\(socket.closeCode.rawValue)): \(reason)")
            self.task = nil
            self.isReady = false
            socket.cancel()
            // Рабочая сессия просто закончилась — новая откроется со следующей речью.
            if wasReady { return }

            self.failures += 1
            if self.failures >= 3 {
                self.onFatal?(reason)
            } else {
                self.queue.asyncAfter(deadline: .now() + Double(self.failures)) { self.openIfNeeded() }
            }
        }
    }
}
