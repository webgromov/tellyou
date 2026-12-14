import AVFoundation
import CoreAudio
import Accelerate
import Speech

/// Listens for the companion's name all the time, on the Mac itself. Sound leaves the machine
/// once the name is heard, and three seconds of it when something close to the name is. What is said after the name is the request.
final class WakeListener {
    /// The name was heard. Return false to let it pass, e.g. while the companion is busy.
    var onWake: () -> Bool = { false }
    /// The user stopped talking: everything from the name on as a 16 kHz WAV, or nil when
    /// nothing followed the name.
    var onCommand: (Data?) -> Void = { _ in }
    /// Microphone loudness while a request is being said, roughly 0...1.
    var onLevel: (CGFloat) -> Void = { _ in }

    private let engine = AVAudioEngine()
    /// The companion's voice plays through the same engine as the microphone while this one
    /// listens: only then does echo cancellation know what to take out, and a second engine
    /// starting and stopping beside it left the microphone silent for seconds.
    let voicePlayer = AVAudioPlayerNode()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(Recorder.sampleRate), channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var peak: CGFloat = 0
    private var chunks = 0
    /// The name as the English ear writes it: tellyou, tell you, till you, tell u.
    static let englishName = try! NSRegularExpression(
        pattern: #"(?<![a-z])(?:t[ei]ll?\s*(?:you|u))(?![a-z])"#, options: .caseInsensitive)
    /// The last half a minute of the microphone, for sending the request once the name is heard.
    private var pcm = Data()
    /// Where the request starts in `pcm`; nil while only the name is being waited for.
    private var commandStart: Int?
    private var generation = 0
    private var heard = ""
    private var heardAtWake = 0
    private var lastChange = Date()
    private var startedAt = Date()
    private var wakeAt = Date()
    private var timer: Timer?
    private(set) var isRunning = false

    /// "tellyou" as a Russian recogniser writes it down: tell you, тел ю, теллю, тэлью.
    static let name = try! NSRegularExpression(
        pattern: #"(?<![\p{L}])(?:t[ei]ll?\s*(?:you|u)|tell[yi]?|д[еэ]л[ьи]?ю|т[еэ](?:йлор|[лр]{1,2}[ьиеюяйув]{0,3})(?:\s+(?:ю|и|я|йу))?)(?![\p{L}])[\s,.!?:;-]*"#, options: .caseInsensitive)
    /// The name run into the next word, as in "Телевключи": only "теле" goes, the verb stays.
    static let glued = try! NSRegularExpression(
        pattern: #"^\s*т[еэ]ле(?=вкл|откр|закр|выкл|пост|сдел|найд|пока|скаж|запус|остан|стоп)"#, options: .caseInsensitive)
    /// The name as the first word of a phrase, however it was written down: Талия, Тэйли,
    /// Тайлер, Телеги, Телевиденье, Тэйл are all "tellyou" in the user's voice.
    static let first = try! NSRegularExpression(
        pattern: #"^\s*(?:т[аеэ]й?[лр]\p{L}*|t[ae][iy]?ll?\p{L}*)(?:[\s,]+(?:ю|и|я|ёд|you|u)(?![\p{L}]))?[\s,.!?:;-]*"#, options: .caseInsensitive)

    /// What the ear on the Mac writes when the name is said the Russian way: "телью" comes out
    /// as "see you", "тел ю" as "kill you" or "do you". Too loose to wake on, so the last three
    /// seconds go to the real recogniser, and it wakes only if that one hears the name.
    static let lookalike = try! NSRegularExpression(
        pattern: #"(?<![a-z])(?:[a-z']+\s+(?:you|your|yours|you're|u|yu|ya|yo)|(?:s?t[aeiy]+[lr]|d[ae]l|ch[ei]l|k[ei]l|s[ei]l|c[ei]l|tay|tai)[a-z]*|wu)(?![a-z])"#, options: .caseInsensitive)
    /// Hears a few seconds of sound as text, for telling the name from a lookalike.
    var confirm: ((Data) async -> String?)?
    /// The companion is thinking, talking or acting.
    var isBusy: () -> Bool = { false }
    private var isChecking = false
    private var startCounts = true
    /// When the microphone last carried a voice, and how much of one since the wake: the ear
    /// often writes nothing for a Russian request, so the pause is judged by sound too.
    private var lastLoud = Date.distantPast
    private var voiced = 0.0
    /// A run of clear voice, for the open talk: the ear on the Mac writes nothing or writes late
    /// for a Russian phrase, so there a phrase starts by sound.
    private var runStart = Date.distantPast
    private var runLast = Date.distantPast
    private var runLoud = 0.0
    /// How long the talk was to stay open when a phrase was taken in it.
    private var talkBefore = Date.distantPast

    /// What was taken in the open talk came to nothing: the talk goes on as it was.
    func keepTalk() {
        if wokeWithoutName, talkBefore > Date() { dialogUntil = talkBefore }
    }
    /// The checked sound already held a request after the name.
    private var knownCommand = false
    /// After an answer the talk goes on: until this moment a phrase needs no name.
    private var dialogUntil = Date.distantPast
    private var wasBusy = false
    /// Set when a question was really asked and is being answered.
    var answered = false
    /// Where a hotkey recording starts in `pcm`. While the listener holds the microphone with
    /// echo cancellation a second engine gets only silence, so the hotkey records from here.
    private var captureStart: Int?
    private var deafUntil = Date.distantPast

    func startRecording() {
        cancelCommand()
        lock.withLock { captureStart = pcm.count }
    }

    /// What was said since `startRecording`, as a WAV, and how long it is.
    func stopRecording() -> (wav: Data, seconds: Double) {
        let recorded = lock.withLock { () -> Data in
            defer { captureStart = nil }
            guard let captureStart else { return Data() }
            return Data(pcm.suffix(from: pcm.startIndex + min(captureStart, pcm.count)))
        }
        // What the ear made of the words said under the hotkey is dropped: a "tellyou" in them
        // belongs to that question and must not wake it a second time.
        deafUntil = Date().addingTimeInterval(1.2)
        startCounts = false
        restart()
        return (Recorder.wav(from: Self.louder(recorded)), Double(recorded.count) / Double(Recorder.sampleRate * 2))
    }

    /// The talk without the name opened or closed.
    var onTalk: (Bool) -> Void = { _ in }
    private var wasTalkOpen = false
    var isTalkOpen: Bool { Date() < dialogUntil }

    /// The user is done talking for now: from here on it takes the name again.
    func endTalk() {
        dialogUntil = .distantPast
        answered = false
    }
    static var dialogSeconds: Double { Config.talkSeconds }
    /// How the ear writes "tellyou" in the user's voice most often. First in a phrase, it wakes
    /// at once, without the check that costs a second.
    static let strong = try! NSRegularExpression(
        pattern: #"^\s*(?:tell?[a-z]*|delete|taylor|tailor|tally)(?![a-z])"#, options: .caseInsensitive)
    private var lastCheck = Date.distantPast

    /// What is left of a phrase after the name; the phrase itself when the name is not in it.
    static func afterName(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = glued.firstMatch(in: text, range: range) ?? first.firstMatch(in: text, range: range)
                ?? name.firstMatch(in: text, range: range),
              let found = Range(match.range, in: text) else { return text }
        let after = String(text[found.upperBound...])
        // The name said last ("ты меня слышишь, tellyou?"): the request is what came before it.
        return after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(text[..<found.lowerBound]) : after
    }

    /// A question asked under the hotkey may start with the name out of habit: it goes.
    static func withoutLeadingName(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        // Any first word like the name, when a comma sets it apart ("Тэйл, что это?"), or the
        // name written clearly.
        let loose = first.firstMatch(in: text, range: range).flatMap { match -> NSTextCheckingResult? in
            Range(match.range, in: text).map { text[$0].contains(",") } == true ? match : nil
        }
        guard let match = glued.firstMatch(in: text, range: range) ?? loose ?? name.firstMatch(in: text, range: range),
              let found = Range(match.range, in: text),
              text[..<found.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let rest = String(text[found.upperBound...])
        return rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : rest
    }

    static func hasName(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return [name, glued, first].contains { $0.firstMatch(in: text, range: range) != nil }
    }

    func start() {
        guard !isRunning else { return }
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    log("wake: speech recognition is not allowed (\(status.rawValue))")
                    return
                }
                guard let recognizer = self.recognizer, recognizer.supportsOnDeviceRecognition else {
                    // Without the on-device model every word would go to Apple: not worth it.
                    log("wake: no on-device English recognition on this Mac, not listening")
                    return
                }
                self.begin()
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.withLock {
            request?.endAudio()
            request = nil
            commandStart = nil
        }
        task?.cancel()
        log("wake: off")
    }

    /// Drops the request being said, e.g. when the hotkey takes over.
    func cancelCommand() {
        guard lock.withLock({ commandStart }) != nil else { return }
        lock.withLock { commandStart = nil }
        restart()
    }

    /// The Mac's own microphone. Headphones' microphones work in the narrow call mode: speech
    /// comes out garbled, and music in them turns to call quality for as long as they are held.
    static func builtInMicrophone() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { device in
            var transport: UInt32 = 0, transportSize = UInt32(MemoryLayout<UInt32>.size)
            var kind = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
            AudioObjectGetPropertyData(device, &kind, 0, nil, &transportSize, &transport)
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamsSize: UInt32 = 0
            AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamsSize)
            return transport == kAudioDeviceTransportTypeBuiltIn && streamsSize > 0
        }
    }

    private var changeObserver: NSObjectProtocol?
    /// The last wake was a phrase in the open talk, with no name in it.
    private(set) var wokeWithoutName = false
    private let voiceMixer = AVAudioMixerNode()
    private var begunAt = Date.distantPast
    /// The companion's voice is to be played through `voicePlayer`.
    private(set) var sharesVoice = false

    /// Whether the sound may come out where the microphone hears it. Only a Bluetooth output
    /// counts as headphones: a display, a USB or an unknown output is taken for speakers.
    static func playsThroughSpeakers() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return true }
        var transport: UInt32 = 0, transportSize = UInt32(MemoryLayout<UInt32>.size)
        var kind = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(device, &kind, 0, nil, &transportSize, &transport)
        return transport != kAudioDeviceTransportTypeBluetooth && transport != kAudioDeviceTransportTypeBluetoothLE
    }

    private func begin() {
        let input = engine.inputNode
        // Headphones coming or going change the sound setup under the engine: it starts over.
        if changeObserver == nil {
            changeObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                // Its own start changes the setup too: only a change that comes later counts.
                guard let self, self.isRunning, Date().timeIntervalSince(self.begunAt) > 3 else { return }
                log("wake: the sound setup changed, starting over")
                self.stop()
                self.start()
            }
        }
        begunAt = Date()
        // Echo cancellation: the Mac takes its own sound out of the microphone, so the ear hears
        // the user over the companion's voice and the name can interrupt it. In headphones there
        // is nothing to take out, and it listens with the Mac's own microphone: theirs works in
        // the narrow call mode, where speech comes out garbled and music drops to call quality.
        let onSpeakers = Self.playsThroughSpeakers()
        do {
            try input.setVoiceProcessingEnabled(onSpeakers)
            if onSpeakers {
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            } else if let microphone = Self.builtInMicrophone() {
                try input.auAudioUnit.setDeviceID(microphone)
            }
        } catch { log("wake: microphone setup: \(error.localizedDescription)") }
        log("wake: \(onSpeakers ? "speakers, echo cancellation on" : "headphones, the Mac's own microphone")")
        sharesVoice = onSpeakers
        // The companion's voice goes through this engine only for echo cancellation. Through a
        // mixer of its own: the engine's main mixer does not start with it on.
        if onSpeakers {
            if voicePlayer.engine == nil {
                engine.attach(voicePlayer)
                engine.attach(voiceMixer)
            }
            engine.disconnectNodeOutput(voicePlayer)
            engine.disconnectNodeOutput(voiceMixer)
            engine.connect(voicePlayer, to: voiceMixer, format: AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false))
            engine.connect(voiceMixer, to: engine.outputNode, format: engine.outputNode.inputFormat(forBus: 0))
        } else if voicePlayer.engine != nil {
            engine.detach(voicePlayer)
            engine.detach(voiceMixer)
        }
        // After the microphone is changed the node still remembers the old one's format: the
        // device's own is asked for.
        let inputFormat = onSpeakers ? input.outputFormat(forBus: 0) : input.inputFormat(forBus: 0)
        // One channel of whatever the microphone gives: with echo cancellation it may give several.
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1) else { return }
        log("wake: microphone \(inputFormat.channelCount) ch, \(Int(inputFormat.sampleRate)) Hz")
        converter = AVAudioConverter(from: mono, to: format)
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let isCommand = self.lock.withLock { () -> Bool in
                // The recognisers on the Mac hear nothing in a quiet microphone: they get it louder.
                if let loud = self.channel(of: buffer, as: mono, boosted: true) { self.request?.append(loud) }
                return self.commandStart != nil || self.captureStart != nil
            }
            guard let converter = self.converter, let plain = self.channel(of: buffer, as: mono, boosted: false),
                  let chunk = Recorder.convert(plain, with: converter, to: self.format) else { return }
            let level = Recorder.level(of: chunk)
            if isCommand { self.onLevel(level) }
            if level > 0.006 {
                self.lock.withLock {
                    self.lastLoud = Date()
                    if self.commandStart != nil { self.voiced += Double(chunk.count) / Double(Recorder.sampleRate * 2) }
                }
            }
            if level > 0.03 {
                self.lock.withLock {
                    let now = Date()
                    if now.timeIntervalSince(self.runLast) > 0.8 { self.runStart = now; self.runLoud = 0 }
                    self.runLoud += Double(chunk.count) / Double(Recorder.sampleRate * 2)
                    self.runLast = now
                }
            }
            if ProcessInfo.processInfo.environment["TELLYOU_WAKELOG"] != nil {
                self.peak = max(self.peak, Recorder.level(of: chunk)); self.chunks += 1
                if self.chunks % 40 == 0 { log("wake: mic \(inputFormat.sampleRate) Hz, peak \(self.peak)"); self.peak = 0 }
            }
            self.lock.withLock {
                self.pcm.append(chunk)
                // Half a minute is kept while waiting; a request is never cut.
                let limit = Recorder.sampleRate * 2 * 30
                if self.commandStart == nil, self.captureStart == nil, self.pcm.count > limit { self.pcm.removeFirst(self.pcm.count - limit) }
            }
        }
        engine.prepare()
        do { try engine.start() } catch {
            log("wake: microphone failed: \(error.localizedDescription)")
            return
        }
        isRunning = true
        restart()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        log("wake: listening for the name")
    }

    /// The loudest recent sound, for bringing a quiet microphone up to a level speech is found in.
    private var envelope: Float = 0

    private func channel(of buffer: AVAudioPCMBuffer, as mono: AVAudioFormat, boosted: Bool) -> AVAudioPCMBuffer? {
        guard let source = buffer.floatChannelData,
              let copy = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
              let target = copy.floatChannelData else { return nil }
        copy.frameLength = buffer.frameLength
        let count = vDSP_Length(buffer.frameLength)
        var gain: Float = 1
        if boosted {
            var peak: Float = 0
            vDSP_maxmgv(source[0], 1, &peak, count)
            envelope = max(peak, envelope * 0.98)
            gain = min(30, 0.3 / max(envelope, 0.004))
        }
        vDSP_vsmul(source[0], 1, &gain, target[0], 1, count)
        return copy
    }

    /// Starts recognition afresh, so what was said before no longer counts.
    private func restart() {
        guard isRunning, let recognizer else { return }
        if heard.count > 3 { log("wake heard: \(heard.suffix(70))") }
        generation += 1
        let current = generation
        let fresh = SFSpeechAudioBufferRecognitionRequest()
        fresh.shouldReportPartialResults = true
        fresh.requiresOnDeviceRecognition = true
        fresh.contextualStrings = ["tellyou", "tell you", "Tellyou"]
        task?.cancel()
        lock.withLock {
            request?.endAudio()
            request = fresh
        }
        heard = ""
        lastChange = Date()
        startedAt = Date()
        task = recognizer.recognitionTask(with: fresh) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let named = result?.transcriptions.contains { Self.englishName.firstMatch(in: $0.formattedString, range: NSRange($0.formattedString.startIndex..., in: $0.formattedString)) != nil } ?? false
            if let error, ProcessInfo.processInfo.environment["TELLYOU_WAKELOG"] != nil { log("wake: ear stopped: \(error)") }
            DispatchQueue.main.async {
                guard let self, current == self.generation, self.isRunning else { return }
                if let text { self.hear(text, named: named) }
                // It gives up after a silence, or ends on its own: listening goes on.
                if error != nil || result?.isFinal == true {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        if current == self.generation, self.lock.withLock({ self.commandStart }) == nil {
                            self.startCounts = true
                            self.restart()
                        }
                    }
                }
            }
        }
    }

    /// The name was heard by either ear: from here on it is a request.
    private func woken(by text: String, nameEnd: Int, since heardAt: Date, back seconds: Double = 3, command: Bool = false) {
        guard onWake() else {
            restart()
            return
        }
        log("wake: heard the name in \"\(text.suffix(60))\"")
        wokeWithoutName = nameEnd == 0
        heardAtWake = nameEnd
        knownCommand = command
        talkBefore = dialogUntil
        dialogUntil = .distantPast
        wakeAt = Date()
        lastChange = Date()
        lock.withLock {
            // The name was said a moment ago: the request starts three seconds back.
            let back = Int(Double(Recorder.sampleRate * 2) * (seconds + Date().timeIntervalSince(heardAt)))
            commandStart = max(0, pcm.count - back) / 2 * 2
            voiced = 0
            runLoud = 0
            runLast = .distantPast
        }
    }

    private func hear(_ text: String, named: Bool) {
        guard text != heard else { return }
        // The first word after a silence: the name is said first, so every new phrase is
        // worth a check, whatever the ear made of it.
        let isStart = heard.isEmpty && startCounts
        heard = text
        lastChange = Date()
        if ProcessInfo.processInfo.environment["TELLYOU_WAKELOG"] != nil { log("wake hears: \(text.suffix(80))") }
        guard lock.withLock({ commandStart == nil && captureStart == nil }), Date() > deafUntil else { return }
        // A clear "tellyou" wakes at once, also while the companion talks or acts: echo
        // cancellation keeps its own voice out of the ear.
        if named {
            woken(by: text, nameEnd: text.lowercased().contains("tell you") || text.lowercased().contains("tell u") ? 2 : 1, since: Date())
            return
        }
        let busy = isBusy()
        let whole = NSRange(text.startIndex..., in: text)
        if Self.strong.firstMatch(in: text, range: whole) != nil {
            woken(by: text, nameEnd: 1, since: Date())
            return
        }
        // The talk is still on: a new phrase is a request without the name.
        if isStart, !busy, Date() < dialogUntil {
            log("wake: a phrase without the name, the talk is on")
            woken(by: text, nameEnd: 0, since: Date(), back: 1.5)
            return
        }
        guard !isChecking, Date().timeIntervalSince(lastCheck) > (busy ? 1 : 2), let confirm,
              isStart || Self.lookalike.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return }
        startCounts = false
        isChecking = true
        lastCheck = Date()
        let asked = Date(), nameEnd = 1
        // A moment more, so the name is whole in the sound that is sent.
        DispatchQueue.main.asyncAfter(deadline: .now() + (isStart ? 0.5 : 0.4)) {
            let wav = self.lock.withLock { Recorder.wav(from: Self.louder(self.pcm.suffix(Recorder.sampleRate * 2 * 3))) }
            Task {
                let said = await confirm(wav) ?? ""
                DispatchQueue.main.async {
                    self.isChecking = false
                    let isName = Self.hasName(said)
                    log("wake: \"\(text.suffix(30))\" checked: \"\(said.prefix(60))\"\(isName ? "" : ", not the name")")
                    guard self.isRunning, Date() > self.deafUntil,
                          self.lock.withLock({ self.commandStart == nil && self.captureStart == nil }) else { return }
                    guard isName else {
                        // What was checked no longer counts: the next thing said is heard afresh.
                        self.restart()
                        return
                    }
                    let rest = Self.afterName(said).trimmingCharacters(in: .whitespacesAndNewlines)
                    self.woken(by: said, nameEnd: nameEnd, since: asked, command: rest.count > 3)
                }
            }
        }
    }

    /// A quiet microphone brought up to a level the recogniser hears well.
    static func louder(_ pcm: Data) -> Data {
        pcm.withUnsafeBytes { bytes -> Data in
            let samples = bytes.bindMemory(to: Int16.self)
            let peak = samples.reduce(Int16(1)) { max($0, $1 == .min ? .max : abs($1)) }
            let gain = min(20, 0.7 * 32767 / Float(peak))
            guard gain > 1.2 else { return pcm }
            return samples.map { Int16(max(-32768, min(32767, Float($0) * gain))) }.withUnsafeBufferPointer { Data(buffer: $0) }
        }
    }

    private func tick() {
        // The companion has just finished: for a while it listens without the name.
        let busy = isBusy()
        if wasBusy, !busy, answered, lock.withLock({ commandStart }) == nil {
            // Only a real answer keeps the talk going: noise that came to nothing does not.
            answered = false
            log("wake: the talk stays open for \(Int(Self.dialogSeconds)) s")
            dialogUntil = Date().addingTimeInterval(Self.dialogSeconds)
            startCounts = true
            lock.withLock { runLoud = 0; runLast = .distantPast }
            restart()
        }
        wasBusy = busy
        if isTalkOpen != wasTalkOpen {
            wasTalkOpen = isTalkOpen
            onTalk(wasTalkOpen)
        }
        guard let start = lock.withLock({ commandStart }) else {
            let (began, loudFor, last, held) = lock.withLock { (runStart, runLoud, runLast, captureStart != nil) }
            if isTalkOpen, !busy, !isChecking, !held, Date() > deafUntil, loudFor >= 0.35, Date().timeIntervalSince(last) < 0.5 {
                log("wake: a voice without the name, the talk is on")
                // Never further back than three seconds: only the phrase itself is sent.
                woken(by: "a voice", nameEnd: 0, since: max(began, Date().addingTimeInterval(-3)), back: 0.5, command: true)
                return
            }
            // A long transcript is slow to search and never needed: start over in a pause.
            if Date().timeIntervalSince(startedAt) > 45, Date().timeIntervalSince(lastChange) > 2 { restart() }
            return
        }
        let (loud, spoken) = lock.withLock { (lastLoud, voiced) }
        let said = heard.split(separator: " ").count > heardAtWake || spoken > 0.5 || knownCommand
        let quiet = Date().timeIntervalSince(max(lastChange, loud))
        let waited = Date().timeIntervalSince(wakeAt)
        guard (said && quiet > 1.0 && waited > 0.8) || (!said && waited > 5) || waited > 30 else { return }
        let wav = lock.withLock { () -> Data in
            commandStart = nil
            return Recorder.wav(from: Self.louder(pcm.suffix(from: pcm.startIndex + min(start, pcm.count))))
        }
        onLevel(0)
        restart()
        onCommand(said ? wav : nil)
    }
}
