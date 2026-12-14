import AVFoundation

struct InworldSTT {
    let apiKey: String

    func transcribe(wav: Data) async throws -> String {
        let body: [String: Any] = [
            "transcribeConfig": [
                "modelId": "inworld/inworld-stt-1",
                "audioEncoding": "LINEAR16",
                "sampleRateHertz": Recorder.sampleRate,
                "numberOfChannels": 1,
            ],
            "audioData": ["content": wav.base64EncodedString()],
        ]

        var request = URLRequest(url: URL(string: "https://api.inworld.ai/stt/v1/transcribe")!)
        request.httpMethod = "POST"
        // A recognition that has not come in 12 s will not come: say so instead of a silent minute.
        request.timeoutInterval = 12
        log("recognising \(wav.count / 1024) KB of speech")
        request.setValue("Basic \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "tellyou", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Inworld STT: \(String(decoding: data, as: UTF8.self))",
            ])
        }

        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let transcription = json?["transcription"] as? [String: Any]
        return (transcription?["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Streams speech from Inworld and plays it as the chunks arrive.
final class InworldSpeaker {
    private let apiKey: String
    private let voiceId: String

    private static let sampleRate = 48000.0
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false
    )!

    var gopnikVoiceId = "Dmitry"
    /// The listener's player while it listens, so the voice and the microphone share an engine.
    var shared: () -> AVAudioPlayerNode? = { nil }

    init(apiKey: String, voiceId: String) {
        self.apiKey = apiKey
        self.voiceId = voiceId
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    /// Key signs the voice skips, as words it can say: "⌘+⇧+[" is read as
    /// "команд шифт левая квадратная скобка". The caption keeps the signs.
    static func aloud(_ text: String) -> String {
        let keys: [Character: String] = [
            "⌘": "команд", "⇧": "шифт", "⌥": "опшн", "⌃": "контрол",
            "⌫": "бэкспейс", "⌦": "делит", "⏎": "энтер", "↩": "энтер", "⇥": "таб", "⎋": "эскейп",
            "␣": "пробел", "←": "стрелка влево", "→": "стрелка вправо", "↑": "стрелка вверх",
            "↓": "стрелка вниз",
        ]
        // A punctuation key counts as a key only after a plus: "⌘+," but not "жми ⌘+Z,".
        let signs: [Character: String] = [
            "[": "левая квадратная скобка", "]": "правая квадратная скобка", ",": "запятая",
            ".": "точка", "/": "слэш", "\\": "обратный слэш", ";": "точка с запятой",
            "'": "апостроф", "\"": "кавычка", "=": "равно", "-": "минус", "`": "обратный апостроф",
        ]
        let chord = try! Regex(#"(?:[⌘⇧⌥⌃]\+?)+(?:[\p{L}\d]+|\S)?"#)
        var result = text.replacing(chord) { match in
            var chord = Array(text[match.range])
            var rest = ""
            if let last = chord.last, keys[last] == nil, !last.isLetter, !last.isNumber, last != "+",
               chord.dropLast().last != "+" || signs[last] == nil {
                rest = String(chord.removeLast())
            }
            var words: [String] = []
            var word = ""
            for (index, character) in chord.enumerated() {
                let name = keys[character] ?? (index == chord.count - 1 ? signs[character] : nil)
                if let name {
                    if !word.isEmpty { words.append(word); word = "" }
                    words.append(name)
                } else if character != "+" {
                    word.append(character)
                }
            }
            if !word.isEmpty { words.append(word) }
            return words.joined(separator: " ") + rest
        }
        for (key, name) in keys where !"←→↑↓".contains(key) {
            result = result.replacingOccurrences(of: String(key), with: " \(name) ")
        }
        return result
    }

    /// Downloads the speech for a text as 16-bit PCM at 48 kHz.
    func fetch(_ text: String) async throws -> Data {
        // Phrases play one after another, so two downloads at a time are enough, and the
        // account's limit on simultaneous requests is never reached.
        await SpeechGate.shared.enter()
        defer { Task { await SpeechGate.shared.leave() } }
        let body: [String: Any] = [
            "text": Self.aloud(text),
            // The "Кубик в Кубе" style has a voice of its own.
            "voiceId": UserDefaults.standard.string(forKey: "style") == "gopnik" ? gopnikVoiceId : voiceId,
            "modelId": "inworld-tts-2",
            "audioConfig": ["audioEncoding": "PCM", "sampleRateHertz": Int(Self.sampleRate)],
        ]

        var request = URLRequest(url: URL(string: "https://api.inworld.ai/tts/v1/voice:stream")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("Basic \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, _) = try await URLSession.shared.bytes(for: request)

        // The response is NDJSON: one {"result":{"audioContent":"<base64 PCM s16le>"}} per line.
        var pcm = Data()
        for try await line in bytes.lines {
            let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            guard let result = json?["result"] as? [String: Any],
                  let base64 = result["audioContent"] as? String,
                  let chunk = Data(base64Encoded: base64) else {
                throw NSError(domain: "tellyou", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: "Inworld TTS: \(line)",
                ])
            }
            pcm.append(chunk)
        }
        return pcm
    }

    /// How long a clip from `fetch` plays, in seconds.
    static func duration(of pcm: Data) -> Double {
        Double(pcm.count / 2) / sampleRate
    }

    /// Plays a clip from `fetch`. Returns when it has finished playing or was stopped.
    func play(_ pcm: Data) async throws {
        guard let buffer = makeBuffer(pcm16: pcm) else { return }
        let player = shared() ?? self.player
        if player === self.player, !engine.isRunning { try engine.start() }
        player.play()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                continuation.resume()
            }
        }
    }

    func stop() {
        shared()?.stop()
        player.stop()
    }

    private func makeBuffer(pcm16: Data) -> AVAudioPCMBuffer? {
        let frames = pcm16.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        let output = buffer.floatChannelData![0]
        // Voices come at different levels (a cloned one about 10 dB quieter than a stock one),
        // so every clip is brought to one loudness: the level of its voiced samples.
        var squares: Float = 0, voiced: Float = 0, peak: Float = 0
        pcm16.withUnsafeBytes { raw in
            for index in 0..<frames {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                let value = Float(sample) / 32768
                output[index] = value
                peak = max(peak, abs(value))
                if abs(value) > 0.01 { squares += value * value; voiced += 1 }
            }
        }
        if voiced > 0 {
            let gain = min(0.13 / (squares / voiced).squareRoot(), 0.95 / peak)
            for index in 0..<frames { output[index] *= gain }
        }
        return buffer
    }
}

/// Lets two speech requests through at a time; the rest wait their turn in order.
actor SpeechGate {
    static let shared = SpeechGate()
    private var free = 2
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}
