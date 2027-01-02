import Foundation

/// Формат сообщений Gemini Live API.
/// https://ai.google.dev/gemini-api/docs/live-api/live-translate
enum GeminiProtocol {
    static let endpoint = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
    static let inputRate: Double = 16_000
    static let outputRate: Double = 24_000

    enum ServerEvent: Equatable {
        case ready
        case audio(Data)
        case original(String)
        /// Какой язык Gemini услышал.
        case language(String)
        case translation(String)
    }

    static func setup(model: String, targetLanguage: String, voice: String? = nil, instruction: String? = nil) throws -> String {
        var generation: [String: Any] = [
            "responseModalities": ["AUDIO"],
            "translationConfig": [
                "targetLanguageCode": targetLanguage,
                // Речь, которая уже на нужном языке, не повторяем.
                "echoTargetLanguage": false,
            ] as [String: Any],
        ]
        // Один ровный голос вместо подражания говорящему. Версия 3.5 этого не умеет.
        if let voice, model.hasPrefix("gemini-4") {
            generation["speechConfig"] = ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]
        }
        var setup: [String: Any] = [
            "model": "models/\(model)",
            "generationConfig": generation,
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
        ]
        if let instruction { setup["systemInstruction"] = ["parts": [["text": instruction]]] }
        return try json(["setup": setup])
    }

    static func audio(_ pcm: Data) throws -> String {
        try json([
            "realtimeInput": [
                "audio": [
                    "data": pcm.base64EncodedString(),
                    "mimeType": "audio/pcm;rate=16000",
                ],
            ],
        ])
    }

    static func parse(_ data: Data) -> [ServerEvent] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var events: [ServerEvent] = []
        if root["setupComplete"] != nil { events.append(.ready) }

        guard let content = root["serverContent"] as? [String: Any] else { return events }
        let input = content["inputTranscription"] as? [String: Any]
        if let code = input?["languageCode"] as? String, !code.isEmpty { events.append(.language(code)) }
        if let text = input?["text"] as? String, !text.isEmpty {
            events.append(.original(text))
        }
        if let text = (content["outputTranscription"] as? [String: Any])?["text"] as? String, !text.isEmpty {
            events.append(.translation(text))
        }
        let parts = (content["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        for part in parts {
            if let inline = part["inlineData"] as? [String: Any],
               let base64 = inline["data"] as? String,
               let pcm = Data(base64Encoded: base64), !pcm.isEmpty {
                events.append(.audio(pcm))
            }
        }
        return events
    }

    private static func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
}
