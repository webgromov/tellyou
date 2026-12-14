import AVFoundation
import Speech

/// Which service hears the question and which one speaks the answer. Each is chosen in the
/// settings on its own: Inworld, any server with OpenAI's audio API, or the Mac itself.
struct Ear: Equatable {
    /// "inworld", "openai" (OpenAI's audio API, at any address) or "apple" (on this Mac).
    var provider = "apple"
    var base = ""
    var key = ""
    var model = ""
    /// A locale such as ru-RU; empty for the system's own.
    var language = ""

    static var current: Ear {
        let saved = Config.all["stt"] as? [String: Any] ?? [:]
        return Ear(
            provider: saved["provider"] as? String ?? (Config.string("inworldApiKey").isEmpty ? "apple" : "inworld"),
            base: saved["base"] as? String ?? "", key: saved["key"] as? String ?? "",
            model: saved["model"] as? String ?? "", language: saved["language"] as? String ?? "")
    }

    static func save(_ ear: Ear) throws {
        try Config.update { $0["stt"] = ["provider": ear.provider, "base": ear.base, "key": ear.key, "model": ear.model, "language": ear.language] }
        log("ear: \(ear.provider) \(ear.model)")
    }
}

struct Voice: Equatable {
    /// "inworld", "openai" (OpenAI's audio API, at any address) or "apple" (a voice of macOS).
    var provider = "apple"
    var base = ""
    var key = ""
    var model = ""
    /// The voices the user picked themselves, by language and then by kind; the rest are defaults.
    var voices: [String: [String: String]] = [:]
    /// 1 is the voice's own pace.
    var speed = 1.0

    static let kinds = ["male", "female"]

    /// The voice picked in the settings: male or female.
    static var gender: String {
        UserDefaults.standard.string(forKey: "voiceKind") == "female" ? "female" : "male"
    }

    /// Swearing is allowed: a switch in the settings, off until the user turns it on.
    /// (The older "style" setting had it as a style of its own.)
    static var isUnfiltered: Bool {
        UserDefaults.standard.object(forKey: "unfiltered") as? Bool
            ?? (UserDefaults.standard.string(forKey: "style") == "gopnik")
    }

    /// Which voice speaks now. Uncensored speech keeps the chosen voice unless the user gave
    /// it a voice of its own.
    static var kind: String { isUnfiltered ? "unfiltered" : gender }

    static var current: Voice {
        let saved = Config.all["tts"] as? [String: Any] ?? [:]
        let provider = saved["provider"] as? String ?? (Config.string("inworldApiKey").isEmpty ? "apple" : "inworld")
        var voices = saved["voices"] as? [String: [String: String]] ?? [:]
        // Voices set before there were languages were Russian ones.
        if saved["voices"] == nil, provider == "inworld" {
            var old: [String: String] = [:]
            if !Config.string("voiceId").isEmpty { old["male"] = Config.string("voiceId") }
            if !Config.string("gopnikVoiceId").isEmpty { old["unfiltered"] = Config.string("gopnikVoiceId") }
            if !old.isEmpty { voices["ru"] = old }
        }
        return Voice(
            provider: provider, base: saved["base"] as? String ?? "", key: saved["key"] as? String ?? "",
            model: saved["model"] as? String ?? "", voices: voices, speed: saved["speed"] as? Double ?? 1)
    }

    static func save(_ voice: Voice) throws {
        try Config.update {
            $0["tts"] = ["provider": voice.provider, "base": voice.base, "key": voice.key, "model": voice.model,
                         "voices": voice.voices, "speed": voice.speed]
        }
        log("voice: \(voice.provider)")
    }

    /// The voice of a kind in the current language: the user's own pick, or the default.
    func id(for kind: String) -> String {
        let own = voices[Lang.code]?[kind] ?? ""
        return own.isEmpty ? defaultId(for: kind) : own
    }

    /// Stock voices: Inworld's by language (male, female), OpenAI's by name, and
    /// for macOS a voice of the language with the right gender.
    func defaultId(for kind: String) -> String {
        let kind = kind == "unfiltered" ? Self.gender : kind
        let index = Self.kinds.firstIndex(of: kind) ?? 0
        switch provider {
        case "inworld": return (Self.inworldVoices[Lang.code] ?? Self.inworldVoices["en"]!)[index]
        case "openai": return ["onyx", "nova"][index]
        default:
            let wanted: AVSpeechSynthesisVoiceGender = kind == "female" ? .female : .male
            let own = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(Lang.code) }
            let best = own.sorted { $0.quality.rawValue > $1.quality.rawValue }
            return (best.first { $0.gender == wanted } ?? best.first)?.identifier ?? ""
        }
    }

    static let inworldVoices: [String: [String]] = [
        "en": ["Alex", "Kristen"], "es": ["Diego", "Marta"],
        "de": ["Bastian", "Annika"], "fr": ["Mathieu", "Hélène"],
        "pt": ["Murilo", "Vanessa"], "it": ["Lorenzo", "Orietta"],
        "nl": ["Lennart", "Katrien"], "pl": ["Szymon", "Magda"],
        "tr": ["Arda", "Nehir"], "uk": ["Yaroslav", "Solomiia"],
        "ru": ["Timofey", "Yulia"], "ja": ["Satoshi", "Asuka"],
        "ko": ["Hyunwoo", "Yoona"], "zh": ["Yichen", "Xinyi"],
        "hi": ["Aarav", "Shreya"],
    ]
}

private func failure(_ code: Int, _ text: String) -> NSError {
    NSError(domain: "tellyou", code: code, userInfo: [NSLocalizedDescriptionKey: text])
}

// MARK: - Hearing

extension Ear {
    /// The words in a recording, by the service chosen.
    func transcribe(wav: Data) async throws -> String {
        log("recognising \(wav.count / 1024) KB of speech")
        switch provider {
        case "inworld": return try await inworld(wav)
        case "openai": return try await openAI(wav)
        default: return try await onMac(wav)
        }
    }

    private func inworld(_ wav: Data) async throws -> String {
        let body: [String: Any] = [
            "transcribeConfig": [
                "modelId": model.isEmpty ? "inworld/inworld-stt-1" : model,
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
        request.setValue("Basic \(Config.string("inworldApiKey"))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw failure(5, "Inworld STT: \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let transcription = json?["transcription"] as? [String: Any]
        return (transcription?["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// POST /audio/transcriptions: OpenAI, Groq and local Whisper servers all take it.
    private func openAI(_ wav: Data) async throws -> String {
        guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/audio/transcriptions") else {
            throw failure(23, t("The recognition address is not set"))
        }
        let boundary = "tellyou-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("language", String((language.isEmpty ? Lang.code : language).prefix(2)))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw failure(24, t("Recognition: %@", String(decoding: data.prefix(300), as: UTF8.self)))
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The Mac's own recogniser, on the device where the language allows it: no key, no network.
    private func onMac(_ wav: Data) async throws -> String {
        let locale = Locale(identifier: language.isEmpty ? Lang.locale : language)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw failure(25, t("macOS does not recognise speech in %@", locale.identifier))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tellyou-\(UUID().uuidString).wav")
        try wav.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        return await withCheckedContinuation { continuation in
            var isDone = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !isDone, error != nil || result?.isFinal == true else { return }
                isDone = true
                // Silence comes back as an error: that is an empty question, not a failure.
                continuation.resume(returning: result?.bestTranscription.formattedString ?? "")
            }
        }
    }
}

// MARK: - Speaking

extension Voice {
    static let sampleRate = 48000.0

    /// The speech for a text as 16-bit PCM at 48 kHz, by the service chosen.
    func speech(for text: String, kind: String = Voice.kind) async throws -> Data {
        let voice = id(for: kind)
        switch provider {
        case "inworld": return try await inworld(text, voice)
        case "openai": return try await openAI(text, voice)
        default: return try await onMac(text, voice)
        }
    }

    private func inworld(_ text: String, _ voice: String) async throws -> Data {
        let body: [String: Any] = [
            "text": text,
            "voiceId": voice,
            "modelId": model.isEmpty ? "inworld-tts-2" : model,
            "audioConfig": speed == 1
                ? ["audioEncoding": "PCM", "sampleRateHertz": Int(Self.sampleRate)]
                : ["audioEncoding": "PCM", "sampleRateHertz": Int(Self.sampleRate), "speakingRate": speed],
        ]
        var request = URLRequest(url: URL(string: "https://api.inworld.ai/tts/v1/voice:stream")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("Basic \(Config.string("inworldApiKey"))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, _) = try await URLSession.shared.bytes(for: request)
        // The response is NDJSON: one {"result":{"audioContent":"<base64 PCM s16le>"}} per line.
        var pcm = Data()
        for try await line in bytes.lines {
            let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            guard let result = json?["result"] as? [String: Any], let base64 = result["audioContent"] as? String,
                  let chunk = Data(base64Encoded: base64) else {
                throw failure(6, "Inworld TTS: \(line.prefix(300))")
            }
            pcm.append(chunk)
        }
        return pcm
    }

    /// POST /audio/speech, asked for a WAV: its header says what rate the voice came at.
    private func openAI(_ text: String, _ voice: String) async throws -> Data {
        guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + "/audio/speech") else {
            throw failure(26, t("The voice address is not set"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "voice": voice, "input": text, "response_format": "wav", "speed": speed,
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw failure(27, t("Voice: %@", String(decoding: data.prefix(300), as: UTF8.self)))
        }
        guard let pcm = Self.pcm(fromWav: data) else { throw failure(28, t("Voice: the response is not a WAV")) }
        return pcm
    }

    /// A voice of macOS: no key, no network. The synthesiser hands the sound over in pieces.
    private func onMac(_ text: String, _ voice: String) async throws -> Data {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voice) ?? AVSpeechSynthesisVoice(language: Lang.locale)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(min(max(speed, 0.5), 2))
        let synthesizer = AVSpeechSynthesizer()
        let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.sampleRate, channels: 1, interleaved: true)!
        var pcm = Data()
        var converter: AVAudioConverter?
        var isDone = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            synthesizer.write(utterance) { buffer in
                guard !isDone, let piece = buffer as? AVAudioPCMBuffer else { return }
                // An empty piece is the end of the speech.
                guard piece.frameLength > 0 else {
                    isDone = true
                    continuation.resume()
                    return
                }
                if converter == nil { converter = AVAudioConverter(from: piece.format, to: target) }
                let capacity = AVAudioFrameCount(Double(piece.frameLength) * Self.sampleRate / piece.format.sampleRate) + 64
                guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
                var isGiven = false
                converter.convert(to: out, error: nil) { _, status in
                    if isGiven { status.pointee = .noDataNow; return nil }
                    isGiven = true
                    status.pointee = .haveData
                    return piece
                }
                if let samples = out.int16ChannelData { pcm.append(Data(bytes: samples[0], count: Int(out.frameLength) * 2)) }
            }
        }
        _ = synthesizer
        return pcm
    }

    /// The first channel of a 16-bit WAV, brought to 48 kHz.
    static func pcm(fromWav wav: Data) -> Data? {
        let bytes = [UInt8](wav)
        func find(_ tag: String, from: Int) -> Int? {
            let pattern = Array(tag.utf8)
            guard bytes.count >= from + 8 else { return nil }
            return (from..<(bytes.count - 8)).first { Array(bytes[$0..<($0 + 4)]) == pattern }
        }
        guard let fmt = find("fmt ", from: 8), let data = find("data", from: fmt), bytes.count > fmt + 24 else { return nil }
        let channels = max(Int(bytes[fmt + 10]) | Int(bytes[fmt + 11]) << 8, 1)
        let rate = Double(Int(bytes[fmt + 12]) | Int(bytes[fmt + 13]) << 8 | Int(bytes[fmt + 14]) << 16 | Int(bytes[fmt + 15]) << 24)
        guard rate > 0 else { return nil }
        let start = data + 8
        let frames = (bytes.count - start) / (2 * channels)
        var source = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            let at = start + index * 2 * channels
            source[index] = Float(Int16(bitPattern: UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8))
        }
        guard frames > 1 else { return Data() }
        let count = Int(Double(frames) * sampleRate / rate)
        var out = Data(capacity: count * 2)
        for index in 0..<count {
            let place = Double(index) * rate / sampleRate
            let left = min(Int(place), frames - 2)
            let value = source[left] + (source[left + 1] - source[left]) * Float(place - Double(left))
            withUnsafeBytes(of: Int16(max(-32768, min(32767, value))).littleEndian) { out.append(contentsOf: $0) }
        }
        return out
    }

    /// The voices of macOS for the chosen language, the better ones first.
    static var macVoices: [(id: String, name: String)] {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let own = all.filter { $0.language.hasPrefix(Lang.code) }
        return (own.isEmpty ? all : own)
            .sorted { ($1.quality.rawValue, $0.language, $0.name) < ($0.quality.rawValue, $1.language, $1.name) }
            .map { ($0.identifier, "\($0.name) · \($0.language)") }
    }
}
