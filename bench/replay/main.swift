import Foundation

// Прогоняет настоящие Duet и SpeakerTracker по записям bench/record.py: ни Mac, ни Gemini не нужны.
// replay <records> <scenes> <results> <woman-config> <man-config>
let arguments = CommandLine.arguments
let records = URL(fileURLWithPath: arguments[1]), scenes = URL(fileURLWithPath: arguments[2]), results = URL(fileURLWithPath: arguments[3])
let configs = [arguments[4], arguments[5]]

struct Event { let time: Double; let kind: String; let text: String; let speaker: Speaker; let samples: [Float] }

func events(_ scene: String, _ speaker: Speaker) throws -> [Event] {
    let base = records.appendingPathComponent("\(scene).\(configs[speaker.rawValue])")
    let list = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathExtension("json"))) as! [[Any]]
    let sound = PCM.decodeInt16(try Data(contentsOf: base.appendingPathExtension("s16")))
    var offset = 0
    return list.compactMap { item in
        let time = (item[0] as! NSNumber).doubleValue, kind = item[1] as! String
        if kind == "audio" {
            let count = (item[2] as! NSNumber).intValue
            defer { offset += count }
            return Event(time: time, kind: kind, text: "", speaker: speaker, samples: Array(sound[min(offset, sound.count)..<min(offset + count, sound.count)]))
        }
        guard kind == "original" || kind == "translation" else { return nil }
        return Event(time: time, kind: kind, text: item[2] as! String, speaker: speaker, samples: [])
    }
}

func wav(_ samples: [Float]) -> Data {
    var data = Data("RIFF".utf8)
    func number<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let bytes = UInt32(samples.count * 2)
    number(36 + bytes); data.append(Data("WAVEfmt ".utf8)); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
    number(UInt32(24_000)); number(UInt32(48_000)); number(UInt16(2)); number(UInt16(16)); data.append(Data("data".utf8)); number(bytes)
    return data + PCM.encodeInt16(samples)
}

for file in try FileManager.default.contentsOfDirectory(atPath: scenes.path).sorted() where file.hasSuffix(".s16") {
    let scene = String(file.dropLast(4))
    guard let woman = try? events(scene, .woman), let man = try? events(scene, .man) else { continue }
    let input = PCM.decodeInt16(try Data(contentsOf: scenes.appendingPathComponent(file)))
    var tracker = SpeakerTracker(), duet = Duet()
    var heard: [Float] = [], moments: [[String: Any]] = [], log = ""

    func take(_ output: Duet.Output, _ time: Double) {
        if !output.text.isEmpty { moments.append(["time": time, "kind": "translation", "text": output.text]); log += String(format: "%.2f ПЕРЕВОД %@\n", time, output.text) }
        guard !output.samples.isEmpty else { return }
        // Запас 0,3 с, как в VoiceOutput.
        let start = Int((time + 0.3) * 24_000)
        if heard.count < start { heard += [Float](repeating: 0, count: start - heard.count) }
        heard += output.samples
    }

    _ = duet.started(.woman, at: 0)
    _ = duet.started(.man, at: 0)
    var queue = (woman + man).enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)[...]
    for index in 0..<max(input.count / 1600, Int((queue.last?.time ?? 0) * 10) + 1) {
        let now = Double(index + 1) * 0.1
        if (index + 1) * 1600 <= input.count, let turn = tracker.process(Array(input[index * 1600..<(index + 1) * 1600]), at: Double(index) * 0.1) {
            log += String(format: "%.2f ГОВОРИТ %@ с %.2f\n", now, turn.speaker.label, turn.start)
            take(duet.turn(turn), now)
        }
        while let event = queue.first, event.time <= now {
            queue.removeFirst()
            let before = duet.onAir
            switch event.kind {
            case "original":
                duet.original(event.text, event.speaker)
                if event.speaker == .woman { moments.append(["time": event.time, "kind": "original", "text": event.text]) }
            case "translation": take(duet.translation(event.text, event.speaker), event.time)
            default: take(duet.audio(event.samples, event.speaker, at: event.time), event.time)
            }
            if duet.onAir != before { log += String(format: "%.2f ЗВУЧИТ %@\n", event.time, duet.onAir.label) }
        }
    }
    let folder = results.appendingPathComponent("\(scene).duet")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("log"), withIntermediateDirectories: true)
    try wav(heard).write(to: folder.appendingPathComponent("heard.wav"))
    try JSONSerialization.data(withJSONObject: moments).write(to: folder.appendingPathComponent("text.json"))
    try Data(log.utf8).write(to: folder.appendingPathComponent("log/events.txt"))
    print("REPLAY \(scene)")
}
