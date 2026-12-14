import AppKit
import SwiftUI

/// Hotkey held -> record. Released -> transcribe + screenshot -> Claude -> speak and point.
@MainActor
final class Pipeline {
    private let recorder = Recorder()
    private let overlay = Overlay()
    private let wake = WakeListener()
    /// The user's apps through Composio; nil without a key.
    private(set) var apps: Composio?
    /// The request being heard came after the name, not with the hotkey held.
    private var isHearingName = false
    private let stt: InworldSTT
    private let speaker: InworldSpeaker
    private let claude: ClaudeClient

    private var history: [Exchange] = []
    private var currentTask: Task<Void, Never>?
    /// What the user asked for, while Claude is walking them through it step by step.
    private var goal: String?
    private var wantsNext = false
    /// The user took the controls back during this task: it tells and shows, but does not act.
    private var tookOver = false
    private var followUps = 0
    private var isAnswering = false
    private var clickedWhileAnswering: Mark?
    private var cardCount = 0
    private var bubbleCount = 0
    private let showsCaptions: Bool

    // Watching what the user does after an answer, to react to it.
    private var actions: [(what: String, at: CGPoint, from: CGPoint?)] = []
    private var observeTask: Task<Void, Never>?
    private var lastSeen: [UInt8]?
    private var watchingUntil = Date.distantPast
    private var lastObserved = Date.distantPast
    private var observations = 0
    private var shownBubbles: [String] = []
    private var lastSpoken = ""
    private var colorIndex = 0
    private var located: [Int: [CGFloat]] = [:]
    private var waiting: [Int: (mark: AnswerMark, due: Date, screenshot: Screenshot)] = [:]
    private var markIndex = 0
    /// When each mark that is clicked comes up with the voice, for the reply being spoken; the
    /// hand waits for them, so a click lands as its mark appears and never runs ahead of the voice.
    private var clickDue: [Date] = []
    private var clickReply = 0
    private var spokenReply = 0
    private var speakingReply = 0
    private var speech: Task<Void, Error>?

    init(config: Config) {
        stt = InworldSTT(apiKey: config.inworldApiKey)
        speaker = InworldSpeaker(apiKey: config.inworldApiKey, voiceId: config.voiceId)
        if let voice = config.gopnikVoiceId { speaker.gopnikVoiceId = voice }
        var client = ClaudeClient(apiKey: config.anthropicApiKey, refuselessApiKey: nil)
        if let key = config.composioApiKey, !key.isEmpty {
            let composio = Composio(apiKey: key)
            client.composio = composio
            apps = composio
            Task { await composio.prepare() }
        }
        claude = client
        showsCaptions = config.captions ?? true
        JobCenter.shared.apiKey = config.anthropicApiKey
        JobCenter.shared.composio = apps
        JobCenter.shared.onReturn = { [weak self] job in self?.jobReturned(job) }

        overlay.onContextChange = { [weak self] in self?.onSuggestions?([], nil) }

        overlay.onEscape = { [weak self] in self?.stopAll(by: "esc") }
        overlay.onUserAction = { [weak self] action in self?.userActed(action) }
        overlay.onTakeover = { [weak self] in
            // A hand that reaches for the yes or no in the panel is not taking over.
            guard let self, self.isDriving, Approvals.shared.pending == nil else { return }
            // The hand takes the controls, not the floor: it stops clicking and typing, and goes
            // on telling and showing.
            log("the user's hand took the controls")
            self.tookOver = true
            self.isDriving = false
            self.overlay.say("Ок, управление у тебя")
        }

        overlay.onClicked = { [weak self] mark, allDone in
            self?.markClicked(mark, allDone: allDone)
        }
        wake.onWake = { [weak self] in MainActor.assumeIsolated { self?.nameHeard() ?? false } }
        speaker.shared = { [wake] in wake.isRunning && wake.sharesVoice ? wake.voicePlayer : nil }
        wake.onTalk = { [weak self] _ in MainActor.assumeIsolated { self.map { $0.onPhase?($0.overlay.model.phase) } } }
        wake.confirm = { [stt] wav in try? await stt.transcribe(wav: wav) }
        wake.isBusy = { [weak self] in
            MainActor.assumeIsolated { self.map { $0.overlay.model.phase != .idle || $0.isDriving } ?? false }
        }
        wake.onCommand = { [weak self] wav in MainActor.assumeIsolated { self?.nameRequest(wav) } }
        wake.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.overlay.model.audioLevel = level }
        }
        recorder.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.overlay.model.audioLevel = level }
        }
    }

    private var trailTimer: Timer?

    /// Listens for "tellyou, …" all the time, or stops.
    func listenForName(_ isOn: Bool) {
        wantsName = isOn
        lastUsed = Date()
        if isOn { wake.start() } else { wake.stop() }
        napTimer?.invalidate()
        // Not used for 15 minutes: the microphone goes off until the hotkey is pressed.
        napTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.wantsName, self.wake.isRunning else { return }
                if self.overlay.model.phase != .idle || self.isDriving || self.isHearingName || self.wake.isTalkOpen {
                    self.lastUsed = Date()
                } else if Date().timeIntervalSince(self.lastUsed) > 15 * 60 {
                    log("wake: not used for 15 minutes, the microphone is off until the hotkey")
                    self.wake.stop()
                }
            }
        }
    }

    private var wantsName = false
    private var lastUsed = Date()
    private var napTimer: Timer?

    /// The name was said. It interrupts whatever the companion is doing, like the hotkey.
    private func nameHeard() -> Bool {
        guard !isHearingName, overlay.model.phase != .listening else { return false }
        isDriving = false
        observeTask?.cancel()
        overlay.model.caption = nil
        tookOver = false
        currentTask?.cancel()
        speech?.cancel()
        speaker.stop()
        overlay.wake()
        overlay.model.message = nil
        overlay.model.trail = []
        isHearingName = true
        overlay.model.phase = .listening
        return true
    }

    /// The user finished what they were saying after the name.
    private func nameRequest(_ wav: Data?) {
        guard isHearingName else { return }
        isHearingName = false
        overlay.model.audioLevel = 0
        guard let wav else {
            overlay.model.phase = .idle
            wake.keepTalk()
            return
        }
        answer(wav: wav, trail: [], afterName: true)
    }

    /// Recognises what was said and answers it.
    private func answer(wav: Data, trail: [CGPoint], afterName: Bool) {
        overlay.model.phase = .thinking
        currentTask = Task {
            do {
                async let screenshotTask = ScreenCapture.captureCursorScreen()
                async let questionTask = stt.transcribe(wav: wav)
                let (screenshot, heard) = try await (screenshotTask, questionTask)
                let question = afterName ? WakeListener.afterName(heard) : WakeListener.withoutLeadingName(heard)
                log("question: \(question)")
                if !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Chat.shared.asked(question) }

                // "Стоп", "хватит", "отбой": the user is done, nothing to ask Claude.
                if afterName, question.wholeMatch(of: #/\s*(?:стоп|хватит|отбой|замолчи|помолчи|всё|все|спасибо|пока|stop|enough)[\s.!,]*/#.ignoresCase()) != nil {
                    overlay.model.phase = .idle
                    stopAll(by: "voice")
                    return
                }
                guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    overlay.model.phase = .idle
                    if afterName { wake.keepTalk() }
                    return
                }
                // A lone word caught in the open talk, with no name, is a cough or a word to someone
                // else far more often than a request: not worth a question to Claude.
                if afterName, wake.wokeWithoutName, question.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count < 2 {
                    log("not a request, dropped: \(question)")
                    overlay.model.phase = .idle
                    wake.keepTalk()
                    return
                }
                wake.answered = true
                goal = question
                followUps = 0
                try await respond(to: question, screenshot: screenshot, trail: trail)
            } catch is CancellationError {
                // The user pressed the hotkey again.
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    func hotkeyPressed() {
        isHearingName = false
        wake.cancelCommand()
        observeTask?.cancel()
        overlay.model.caption = nil
        isDriving = false
        tookOver = false
        currentTask?.cancel()
        speech?.cancel()
        speaker.stop()
        overlay.wake()
        overlay.model.message = nil
        overlay.model.trailTimes = [Date()]
        overlay.model.trail = [NSEvent.mouseLocation]
        trailTimer?.invalidate()
        trailTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let last = self.overlay.model.trail.last else { return }
                let mouse = NSEvent.mouseLocation
                if hypot(mouse.x - last.x, mouse.y - last.y) > 3 {
                    self.overlay.model.trailTimes.append(Date())
                    self.overlay.model.trail.append(mouse)
                }
            }
        }

        do {
            if wake.isRunning { wake.startRecording() } else { try recorder.start() }
            overlay.model.phase = .listening
        } catch {
            fail(error)
        }
    }

    func hotkeyReleased() {
        let recording = wake.isRunning ? wake.stopRecording() : recorder.stop()
        lastUsed = Date()
        // The hotkey wakes the name listener that went off after the idle time.
        if wantsName, !wake.isRunning {
            log("wake: back on by the hotkey")
            wake.start()
        }
        trailTimer?.invalidate()
        let trail = overlay.model.trail
        overlay.model.audioLevel = 0
        guard recording.seconds > 0.4 else {
            // A short tap of the hotkey wipes everything drawn on screen.
            overlay.clear()
            goal = nil
            overlay.model.phase = .idle
            return
        }

        answer(wav: recording.wav, trail: trail, afterName: false)
    }

    /// Asks a typed question about the current screen, as if it had been spoken.
    func ask(_ question: String) {
        isDriving = false
        tookOver = false
        currentTask?.cancel()
        speech?.cancel()
        speaker.stop()
        overlay.wake()
        overlay.model.phase = .thinking
        currentTask = Task {
            do {
                let screenshot = try await ScreenCapture.captureCursorScreen()
                log("question: \(question)")
                if !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Chat.shared.asked(question) }
                goal = question
                followUps = 0
                try await respond(to: question, screenshot: screenshot)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    /// The user clicked something the companion had marked.
    private func markClicked(_ mark: Mark, allDone: Bool) {
        guard !isDriving else { return }
        log("clicked: \(mark.label ?? "mark"), all done: \(allDone)")
        clickedMark = mark.label ?? "the marked element"
        guard allDone else { return }
        if isAnswering {
            clickedWhileAnswering = mark
            return
        }
        overlay.clear()
        // 12 follow-ups is far more than any real walkthrough; it only stops a runaway loop.
        guard wantsNext, let goal, followUps < 12 else { return }
        followUps += 1

        currentTask?.cancel()
        speech?.cancel()
        speaker.stop()
        overlay.model.phase = .thinking
        currentTask = Task {
            do {
                // Let the app react to the click before looking at it again.
                try await Task.sleep(for: .seconds(1.2))
                let screenshot = try await ScreenCapture.captureCursorScreen()
                let note = "[The user did what you marked: \"\(mark.label ?? "the marked element")\". "
                    + "This is their screen now. Their task: \"\(goal)\". Continue.]"
                try await respond(to: note, screenshot: screenshot)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    /// One sentence of the answer: its marks and the speech being downloaded for it.
    private struct Piece {
        let parsed: ParsedAnswer
        let audio: Task<Data, Error>?
    }

    /// Streams the answer and speaks it sentence by sentence while the companion draws.
    /// `previous` is the speech of the step before, still playing while this one is thought out.
    private func respond(
        to question: String, screenshot: Screenshot, trail: [CGPoint] = [], after previous: Task<Void, Error>? = nil
    ) async throws {
        let started = Date()
        if previous == nil { overlay.clear() }
        clickReply += 1
        let reply = clickReply
        clickDue = []
        onSuggestions?([], nil)
        overlay.targetApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        cardCount = 0
        bubbleCount = 0
        observeTask?.cancel()
        lastSeen = screenshot.fingerprint
        colorIndex = 0
        located = [:]
        waiting = [:]
        markIndex = 0
        isAnswering = true
        clickedWhileAnswering = nil
        defer { isAnswering = false }

        // Speech for every sentence starts downloading the moment the sentence is complete;
        // the sentences are then played in order.
        let (pieces, feed) = AsyncStream<Piece>.makeStream()
        func submit(_ text: String) {
            let parsed = ParsedAnswer(text)
            // A piece of tags alone still carries steps: their turn in the queue must be kept.
            guard !parsed.spokenText.isEmpty || !parsed.marks.isEmpty || !parsed.steps.isEmpty else { return }
            let spoken = parsed.spokenText
            feed.yield(Piece(parsed: parsed, audio: spoken.isEmpty ? nil : Task { try await self.speaker.fetch(spoken) }))
        }

        let playback = Task {
            if let previous {
                // The phrase of the last step is heard out first, then its drawings go.
                await withTaskCancellationHandler { _ = try? await previous.value } onCancel: { previous.cancel() }
                try Task.checkCancellation()
                overlay.clear()
            }
            var isFirst = true
            for await piece in pieces {
                let asked = Date()
                let pcm = try await piece.audio?.value
                try Task.checkCancellation()
                // The voice had nothing to say while a phrase was still downloading.
                let silence = Date().timeIntervalSince(asked)
                if !isFirst, silence > 0.25 { log(String(format: "pause before a phrase: %.1f s", silence)) }
                if isFirst {
                    log(String(format: "first sound after %.1f s", Date().timeIntervalSince(started)))
                    overlay.model.phase = .speaking
                    speakingReply = reply
                    isFirst = false
                }
                let seconds = pcm.map(InworldSpeaker.duration) ?? 0
                show(piece.parsed, during: seconds, screenshot: screenshot, reply: reply)
                if showsCaptions, pcm != nil {
                    let caption = piece.parsed.spokenText.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        .replacing(#/\s([,.:;!?])/#) { String($0.1) }
                    withAnimation(.easeOut(duration: 0.2)) { overlay.model.caption = caption }
                }
                if let pcm { try await speaker.play(pcm) }
            }
            withAnimation(.easeOut(duration: 0.3)) { overlay.model.caption = nil }
            spokenReply = max(spokenReply, reply)
        }
        speech = playback

        var full = ""
        var buffer = ""
        var isFirstPiece = true
        var saidWait = false
        var cardsShown = 0
        let appPid = overlay.targetApp
        let labels = await Task.detached { appPid.flatMap { ScreenLabels.collect(pid: $0, screenshot: screenshot) } }.value
        do {
            for try await delta in claude.stream(
                // After a takeover it must not go on saying "I drag": it did not, and will not.
                question: (tookOver
                    ? question + "\n[The user took the mouse and keys back. Do not use [DRIVE] and do not say you are doing anything: tell and mark what they should do themselves.]"
                    : question) + (JobCenter.shared.report.map { "\n[Background jobs:\n\($0)]" } ?? ""),
                screenshot: screenshot, history: history, trail: trail, activity: activity(on: screenshot),
                labels: labels,
                deep: isDriving,
                onThought: { [overlay] thought in
                    // The tail of it: the latest thing on its mind.
                    // The latest sentence, from its first word, so it never opens mid-word.
                    let flat = thought.split(whereSeparator: \.isNewline).joined(separator: " ")
                    // Only a finished sentence: one that is still being written would change the
                    // bubble with every word.
                    var sentences = flat.split(omittingEmptySubsequences: true) { ".!?".contains($0) }
                    if let last = flat.last, !".!?".contains(last), sentences.count > 1 { sentences.removeLast() }
                    let tail = String((sentences.last ?? "").trimmingCharacters(in: .whitespaces).prefix(110))
                    // Shown as it is, in whatever language it came: seeing it think beats a blank.
                    let shown = tail.isEmpty ? "…" : tail
                    DispatchQueue.main.async {
                        guard overlay.model.thought != shown else { return }
                        overlay.model.action = nil
                        overlay.model.thought = shown
                    }
                },
                onAction: { [overlay] action in
                    DispatchQueue.main.async {
                        overlay.model.thought = nil
                        overlay.model.action = action
                    }
                }
            ) {
                // A lookup starts: say what is already written instead of holding it for the rest.
                if delta == "\u{1}" {
                    if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        submit(buffer)
                        buffer = ""
                        isFirstPiece = false
                        full += " "
                    } else if full.isEmpty, !saidWait {
                        // It went to look without a word: the app says the waiting phrase for it.
                        let isRussian = question.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
                        submit(isRussian ? "Секунду, уточню." : "One moment, let me check.")
                        isFirstPiece = false
                    }
                    saidWait = true
                    continue
                }
                if full.isEmpty { log(String(format: "first words after %.1f s", Date().timeIntervalSince(started))) }
                full += delta
                buffer += delta
                overlay.model.thought = nil
                overlay.model.action = nil
                // The note fills in as the cards are written, without waiting for the voice.
                let soFar = ParsedAnswer(full)
                Chat.shared.reply(soFar.spokenText, of: reply)
                let cards = soFar.marks.filter { $0.kind == "CARD" }
                while cardsShown < cards.count {
                    draw(cards[cardsShown], numbers: [], at: Date(), screenshot: screenshot)
                    cardsShown += 1
                }
                // A sentence ends at .!?… followed by a space and something that is not a mark,
                // so a mark written right after the sentence stays with it.
                while let cut = cutPoint(in: buffer, isFirst: isFirstPiece) {
                    submit(String(buffer[..<cut]))
                    buffer = String(buffer[cut...])
                    isFirstPiece = false
                }
            }
        } catch {
            playback.cancel()
            throw error
        }
        submit(buffer)
        feed.finish()
        log("answer: \(full)")

        let answer = ParsedAnswer(full)
        answer.memories.forEach(Memory.remember)
        Chat.shared.reply(answer.spokenText, of: reply)
        answer.jobs.forEach { JobCenter.shared.hand(name: $0.name, task: $0.task) }
        // With its marks, as it wrote it: replies kept without them teach it to stop marking.
        history.append(Exchange(question: question, answer: full))
        if history.count > 10 { history.removeFirst() }
        wantsNext = answer.wantsNext
        // It is about to act: from here on the user's own hand can take the controls back,
        // also while it is still saying what it will do.
        if answer.wantsDrive, !tookOver { isDriving = true }
        let toLocate = answer.marks.filter { $0.kind != "CARD" }
        if claude.refuselessApiKey != nil && !toLocate.isEmpty { locate(toLocate, screenshot: screenshot) }

        // It touches the computer only in a reply that says so. It acts while it is still
        // saying what it does, and looks at the result while the phrase plays out.
        if answer.wantsDrive, !tookOver {
            isAnswering = false
            lastAnswer = answer
            lastScreenshot = screenshot
            try await drive(answer, speech: playback)
            return
        }
        // Opening a link or an app does not fight the user for the mouse: done even when they
        // have taken the controls back.
        for step in answer.steps.filter(Mac.does) { await runAsked(step) }
        try await playback.value
        // Its own remark comes last, once the marks have had their say in the bubble.
        if let remark = answer.bubbles.last { overlay.say(remark) }
        overlay.model.phase = .idle
        overlay.wake()
        isAnswering = false
        lastAnswer = answer
        lastScreenshot = screenshot
        // It touches the computer only in a reply that says so: after a look at a tooltip, or
        // when the task is done, a mark in the answer is something to show, not to click.
        isDriving = false
        // From here the companion watches what the user does and decides what stays on screen;
        // the timer is only for when nothing happens at all.
        lastSpoken = answer.spokenText
        actions = []
        shownBubbles = answer.bubbles
        observations = 0
        watchingUntil = Date().addingTimeInterval(180)
        overlay.expireMarks(after: answer.wantsNext ? 60 : 45)
        var questions = answer.suggestions
        let targets = answer.marks.filter { $0.kind != "CARD" }.count
        if !overlay.isAllDone && targets == 1 { questions.insert(Self.driveLabel, at: 0) }
        onSuggestions?(questions, nil)

        // The user did the step before the companion finished talking.
        if let mark = clickedWhileAnswering {
            clickedWhileAnswering = nil
            markClicked(mark, allDone: true)
        }
    }

    /// Where the next piece to speak ends: after a sentence, or after a clause when the
    /// sentence runs long, so the voice starts before the whole sentence is written.
    private func cutPoint(in buffer: String, isFirst: Bool) -> String.Index? {
        // A mark written right after a phrase stays with it: never cut before "[" or inside a mark.
        func isOutsideMark(_ index: String.Index) -> Bool {
            let head = buffer[..<index]
            return head.filter { $0 == "[" }.count == head.filter { $0 == "]" }.count
        }
        let sentence = buffer.matches(of: #/[.!?…]+\s+(?=[^\[\s])/#).first {
            buffer[..<$0.range.upperBound].count > (isFirst ? 4 : 20) && isOutsideMark($0.range.upperBound)
        }
        if let sentence { return sentence.range.upperBound }
        let clause = buffer.matches(of: #/[,;:]\s+(?=[^\[\s])/#).first {
            buffer[..<$0.range.upperBound].count > 60 && isOutsideMark($0.range.upperBound)
        }
        return clause?.range.upperBound
    }

    /// Queues the marks of one sentence so each is drawn as its words are spoken.
    private func show(_ parsed: ParsedAnswer, during seconds: Double, screenshot: Screenshot, reply: Int) {
        // A mark is written after the phrase about it, so it is shown when that phrase starts:
        // at the previous mark or the last punctuation before it, whichever is later.
        let text = parsed.spokenText
        let count = max(text.count, 1)
        var previous = 0
        var clickDues: [Date] = [], dragDues: [Date] = []
        defer {
            // When the hand does each step of this piece: a click as its mark comes up, a key
            // or typing when the voice reaches the place where it is written.
            if reply == clickReply {
                for (step, position) in zip(parsed.steps, parsed.stepPositions) {
                    if step == "click", !clickDues.isEmpty {
                        clickDue.append(clickDues.removeFirst())
                    } else if step == "drag", !dragDues.isEmpty {
                        clickDue.append(dragDues.removeFirst())
                    } else {
                        clickDue.append(Date().addingTimeInterval(position * seconds))
                    }
                }
            }
        }
        for (index, mark) in parsed.marks.enumerated() {
            let offset = Int(parsed.positions[index] * Double(count))
            let before = text.prefix(offset)
            var head = before
            while let last = head.last, ",.;:!?… ".contains(last) { head.removeLast() }
            func lastStop(_ stops: String) -> Int {
                head.lastIndex { stops.contains($0) }.map { head.distance(from: head.startIndex, to: $0) + 1 } ?? 0
            }
            // The mark waits for the voice.
            let start: Int
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if let last = trimmed.last, ".!?…".contains(last) || trimmed.isEmpty {
                // Written between two sentences. If the next one opens with the thing's name
                // ("[Lift] Lift отвечает за тени"), the mark is about that one and comes up as it
                // starts; otherwise it sums up the sentence before and is there for all of it.
                let stems = (mark.label ?? "").lowercased().split(whereSeparator: { !$0.isLetter })
                    .filter { $0.count >= 3 }.map { String($0.prefix(4)) }
                func names(_ words: String) -> Bool {
                    words.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                        .contains { word in stems.contains { word.hasPrefix($0) } }
                }
                let next = text.dropFirst(offset).split(separator: " ").prefix(7).joined(separator: " ")
                let sentence = String(head.dropFirst(lastStop(".!?…")))
                let opensNext = !next.isEmpty && (trimmed.isEmpty || (names(next) && !names(sentence)))
                start = opensNext ? offset : max(lastStop(".!?…"), previous)
            } else {
                // Inside a sentence, right after its name: it comes up as that clause begins, and
                // never more than about a second before the name is said.
                let lead = seconds > 0 ? Int(1.2 / seconds * Double(count)) : 0
                start = max(lastStop(".!?…,;:"), previous, offset - lead)
            }
            previous = offset
            let due = Date().addingTimeInterval(Double(start) / Double(count) * seconds)
            if ["POINT", "BOX", "CIRCLE"].contains(mark.kind) { clickDues.append(due) }
            if mark.kind == "DRAG" { dragDues.append(due) }
            if mark.kind != "CARD" { log(String(format: "mark \"%@\" at %.1f s of a %.1f s phrase", mark.label ?? mark.kind, Double(start) / Double(count) * seconds, seconds)) }
            if mark.kind == "CARD" {
                continue
            } else if claude.refuselessApiKey == nil {
                draw(mark, numbers: mark.numbers, at: due, screenshot: screenshot)
            } else {
                // DeepSeek talks, Claude finds the exact place: wait for Claude's coordinates.
                waiting[markIndex] = (mark, due, screenshot)
                place(markIndex)
                markIndex += 1
            }
        }
    }

    /// Draws a waiting mark once both its moment and Claude's coordinates are known.
    private func place(_ index: Int) {
        guard let numbers = located[index], let item = waiting.removeValue(forKey: index) else { return }
        draw(item.mark, numbers: numbers, at: item.due, screenshot: item.screenshot)
    }

    private func draw(_ mark: AnswerMark, numbers n: [CGFloat], at due: Date, screenshot: Screenshot) {
        // Screenshot pixels -> points on the captured screen.
        let frame = screenshot.screen.frame
        let scaleX = frame.width / CGFloat(screenshot.width)
        let scaleY = frame.height / CGFloat(screenshot.height)
        func point(_ numbers: ArraySlice<CGFloat>) -> CGPoint {
            CGPoint(x: numbers[numbers.startIndex] * scaleX, y: numbers[numbers.startIndex + 1] * scaleY)
        }
        func rect(_ n: [CGFloat]) -> CGRect {
            // A few points of air around the element.
            CGRect(
                x: min(n[0], n[2]) * scaleX, y: min(n[1], n[3]) * scaleY,
                width: abs(n[2] - n[0]) * scaleX, height: abs(n[3] - n[1]) * scaleY
            ).insetBy(dx: -2, dy: -2)
        }

        let shape: MarkShape
        switch mark.kind {
        case "POINT": shape = .point(point(n[0...]))
        case "BOX": shape = .box(rect(n))
        case "HIGHLIGHT": shape = .highlight(rect(n))
        case "CIRCLE": shape = .circle(rect(n))
        case "ARROW", "DRAG": shape = .arrow(from: point(n[0...]), to: point(n[2...]))
        case "LINE": shape = .line(from: point(n[0...]), to: point(n[2...]))
        default:
            // The note goes where the screen is emptiest, decided once per answer.
            // It grows with every line, so its place is checked again each time: it moves only
            // when the taller note would cover something that is marked.
            let size = CGSize(width: 284, height: 56 + 37 * CGFloat(cardCount + 1))
            let marked = overlay.model.shapes.compactMap(\.hitArea).filter { $0.width * $0.height < 60_000 }
                .map { $0.insetBy(dx: -10, dy: -10) }
            let current = overlay.model.noteOrigin.map { CGRect(origin: $0, size: size) }
            let fits = current.map { rect in
                rect.maxY <= screenshot.screen.frame.height - 80 && !marked.contains(where: rect.intersects)
            } ?? false
            if cardCount == 0 || !fits {
                withAnimation(.smooth(duration: 0.25)) {
                    overlay.model.noteOrigin = screenshot.quietSpot(for: size, avoiding: marked)
                }
            }
            shape = .card(.zero)
            cardCount += 1
        }
        var result = Mark(shape: shape, label: mark.label, step: nil)
        if mark.kind != "CARD" {
            result.color = colorIndex
            colorIndex += 1
        }
        let token = overlay.model.resetToken
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due.timeIntervalSinceNow)) { [overlay] in
            guard token == overlay.model.resetToken else { return }
            overlay.add(result, on: frame)
        }
    }

    /// Has Claude correct the coordinates DeepSeek guessed, then releases the waiting marks.
    private func locate(_ marks: [AnswerMark], screenshot: Screenshot) {
        let token = overlay.model.resetToken
        Task {
            let started = Date()
            let fixed = (try? await claude.locate(marks, screenshot: screenshot)) ?? [:]
            log(String(format: "claude located %d of %d marks in %.1f s", fixed.count, marks.count, Date().timeIntervalSince(started)))
            guard token == overlay.model.resetToken else { return }
            for (index, mark) in marks.enumerated() {
                // Whatever Claude did not return keeps DeepSeek's guess.
                located[index] = fixed[index] ?? mark.numbers
                place(index)
            }
        }
    }

    var onPhase: ((Phase) -> Void)? {
        get { overlay.model.onPhase }
        set { overlay.model.onPhase = newValue }
    }
    /// Follow-up questions to offer; empty to take them away.
    /// The second argument is where to show them: a top left corner in global coordinates.
    var onSuggestions: (([String], CGPoint?) -> Void)?

    static let driveLabel = "Сделай за меня"
    /// The companion clicks and types the steps itself; esc ends it.
    private(set) var isDriving = false {
        didSet {
            overlay.model.isDriving = isDriving
            onPhase?(overlay.model.phase)
            if isDriving, !oldValue { onDrive?() }
        }
    }
    /// It starts clicking and typing: whatever holds the keyboard should let go.
    var onDrive: (() -> Void)?

    /// A background job came back: its gist is said aloud when the companion is free, and
    /// shown in its bubble either way.
    private func jobReturned(_ job: Job) {
        let gist: String
        switch job.state {
        case .done: gist = job.result.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Готово"
        case .yourTurn: gist = "\(job.name): нужен ты. \(job.step)"
        default: gist = "\(job.name): не получилось. \(job.step)"
        }
        overlay.wake()
        overlay.say(String(gist.prefix(140)))
        onPhase?(overlay.model.phase)
        guard overlay.model.phase == .idle, !isDriving else { return }
        Task {
            guard let pcm = try? await speaker.fetch(gist), overlay.model.phase == .idle else { return }
            overlay.model.phase = .speaking
            try? await speaker.play(pcm)
            if overlay.model.phase == .speaking { overlay.model.phase = .idle }
        }
    }
    private var lastAnswer: ParsedAnswer?
    private var lastScreenshot: Screenshot?

    /// Does the step that is marked now, then keeps going until the task is done.
    func startDriving() {
        guard let lastAnswer else { return }
        tookOver = false
        isDriving = true
        currentTask?.cancel()
        currentTask = Task {
            do {
                try await drive(lastAnswer, speech: Task {})
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    /// The talk without the name is on, for the status by the notch.
    var isTalkOpen: Bool { wake.isTalkOpen }

    /// Esc, the stop button or "стоп": whatever it is doing ends, and it stops listening for
    /// more until it is called by name again.
    func stopAll(by who: String) {
        let wasTalking = wake.isTalkOpen
        launcherOpen = false
        launcherSeen = false
        wake.endTalk()
        if isDriving {
            stopDriving(by: who)
        } else if overlay.model.phase != .idle || isHearingName {
            log("stopped by \(who)")
            isHearingName = false
            wake.cancelCommand()
            observeTask?.cancel()
            currentTask?.cancel()
            speech?.cancel()
            speaker.stop()
            overlay.model.caption = nil
            overlay.model.audioLevel = 0
            overlay.model.phase = .idle
        } else if wasTalking {
            log("the talk closed by \(who)")
        }
        onPhase?(overlay.model.phase)
    }

    func stopDriving(by who: String = "esc") {
        guard isDriving else { return }
        log("driving stopped by \(who)")
        overlay.model.caption = nil
        isDriving = false
        currentTask?.cancel()
        speech?.cancel()
        speaker.stop()
        overlay.model.phase = .idle
        overlay.clear()
    }

    /// Opens an app, a file or a link; one that carries data out or is a program waits for a yes.
    /// Spotlight was opened by a key and not closed yet: it stays so from one round of steps to the next.
    private var launcherOpen = false

    private func runAsked(_ step: String) async {
        if let title = Mac.question(for: step) {
            let what = String(step.split(separator: ":", maxSplits: 1).last ?? "")
            let agreed = await Approvals.shared.ask(what, why: "", title: title, yes: "Открыть")
            log("\(step.prefix(5)) the user \(agreed ? "allowed" : "declined"): \(what)")
            guard agreed else { return }
        }
        Mac.run(step)
    }

    /// The name of the app in front when typing there runs commands: a terminal, a script
    /// editor, a launcher, or "password" for the system's password prompt.
    private func commandPlace() -> String? {
        let app = NSWorkspace.shared.frontmostApplication
        let identifier = app?.bundleIdentifier ?? ""
        if identifier == "com.apple.SecurityAgent" { return "password" }
        let places = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty",
                      "com.mitchellh.ghostty", "com.github.wez.wezterm", "co.zeit.hyper", "com.apple.ScriptEditor2",
                      "com.raycast.macos", "com.runningwithcrayons.Alfred", "com.apple.Spotlight"]
        if places.contains(identifier) { return app?.localizedName ?? "terminal" }
        // Spotlight is looked for on the screen itself. The note that it was opened is dropped
        // only once it has been seen there and is gone again, not on a guess that it closed.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        if windows.contains(where: { $0[kCGWindowOwnerName as String] as? String == "Spotlight" }) {
            launcherSeen = true
            return "Spotlight"
        }
        if launcherOpen, launcherSeen { launcherOpen = false }
        launcherSeen = false
        return launcherOpen ? "Spotlight" : nil
    }
    private var launcherSeen = false

    private func drive(_ answer: ParsedAnswer, speech: Task<Void, Error>) async throws {
        let restoreLayout = answer.steps.contains { $0.hasPrefix("key:") } ? Keyboard.useLatinLayout() : {}
        defer { restoreLayout() }
        // What to click comes from the answer itself, in order, not from what is still drawn.
        var targets: [CGPoint] = []
        if let shot = lastScreenshot {
            let scaleX = shot.screen.frame.width / CGFloat(shot.width)
            let scaleY = shot.screen.frame.height / CGFloat(shot.height)
            targets = answer.marks.filter { ["POINT", "BOX", "CIRCLE"].contains($0.kind) }.map { mark in
                let n = mark.numbers
                return n.count >= 4
                    ? CGPoint(x: (n[0] + n[2]) / 2 * scaleX, y: (n[1] + n[3]) / 2 * scaleY)
                    : CGPoint(x: n[0] * scaleX, y: n[1] * scaleY)
            }
        }
        overlay.model.isActing = true
        // Only for the steps themselves: what follows is looking and talking again.
        defer {
            overlay.model.isActing = false
            if !Synthetic.held.isEmpty { Synthetic.hold([]) }
        }
        let reply = clickReply
        var typedWithYes = false
        for (index, step) in answer.steps.enumerated() {
            // The hand moves with the voice: a click as its mark comes up, a key when the voice
            // says it, so nothing is closed under a mark that is still being talked about.
            // When the voice is done, nothing holds it.
            // A link or an app opens at once: nothing on screen has to be shown first.
            while isDriving, !Mac.does(step), spokenReply < reply, clickDue.count <= index || clickDue[index] > Date() {
                try await Task.sleep(for: .milliseconds(50))
            }
            try await Task.sleep(for: .seconds(0.3))
            guard isDriving else {
                // The user's hand took the mouse: no more clicks, but a link or an app it
                // promised to open is still opened.
                for step in answer.steps[index...].filter(Mac.does) { await runAsked(step) }
                return
            }
            log("driving: \(step)")
            if step.hasPrefix("hold:") {
                // Down until the click or drag that follows is done.
                Synthetic.hold(Keyboard.parse(String(step.dropFirst(5))).flags)
                continue
            }
            defer { if !Synthetic.held.isEmpty { Synthetic.hold([]) } }
            if step == "click", let shot = lastScreenshot, !targets.isEmpty {
                overlay.click(at: targets.removeFirst(), on: shot.screen.frame)
            } else if step == "click" {
                overlay.clickNext()
            } else if step == "drag" {
                overlay.dragNext()
            } else if step.hasPrefix("hover:"), let shot = lastScreenshot {
                let n = step.dropFirst(6).split(separator: ":").first?.split(separator: ",")
                    .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? []
                guard n.count >= 2 else { continue }
                let scale = shot.screen.frame.width / CGFloat(shot.width)
                overlay.hover(at: CGPoint(x: n[0] * scale, y: n[1] * scale), on: shot.screen.frame)
                // Tooltips take about a second to come up.
                try await Task.sleep(for: .seconds(1.4))
            } else if Mac.does(step) {
                await runAsked(step)
                // An app or a page takes a moment to come up.
                try await Task.sleep(for: .seconds(step.hasPrefix("shot:") ? 0.3 : 1.5))
            } else if step.hasPrefix("type:") {
                let text = String(step.dropFirst(5))
                // Text typed where it runs as a command passes the same gates as the terminal tool.
                if let place = commandPlace() {
                    if case .never(let reason) = Shell.risk(of: text) {
                        log("typing refused (\(reason)) in \(place): \(text)")
                        stopDriving(by: "a refused command")
                        return
                    }
                    var agreed = false
                    if place != "password" { agreed = await Approvals.shared.ask(text, why: "Напечатать это в \(place)", title: "Напечатать команду?", yes: "Напечатать") }
                    log("typing in \(place): the user \(agreed ? "allowed" : "declined"): \(text)")
                    guard agreed else { stopDriving(by: "the user's no"); return }
                    typedWithYes = true
                }
                Keyboard.type(text)
            } else {
                let key = String(step.dropFirst(4)).lowercased()
                // Judged by what will really be pressed, not by how the step is spelled.
                let pressed = Keyboard.parse(key)
                let modifiers = pressed.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
                let isReturn = (pressed.key == 36 || pressed.key == 76) && modifiers.isEmpty
                // In a terminal or a launcher any key can run or paste something: only the ones
                // that move and erase go without a yes, and one Return after text the user agreed to.
                let harmless = (modifiers.isEmpty && [53, 123, 124, 125, 126, 51, 48].contains(pressed.key ?? 0))
                    || (modifiers == .maskCommand && [49, 48].contains(pressed.key ?? 0))
                if !harmless, !(isReturn && typedWithYes), let place = commandPlace() {
                    var agreed = false
                    if place != "password" { agreed = await Approvals.shared.ask(key, why: "Нажать это в \(place)", title: "Нажать клавишу?", yes: "Нажать") }
                    log("key \(key) in \(place): the user \(agreed ? "allowed" : "declined")")
                    guard agreed else { stopDriving(by: "the user's no"); return }
                }
                typedWithYes = false
                if pressed.key == 49, modifiers == .maskCommand { launcherOpen = true; launcherSeen = false }
                // Esc may or may not have closed it: only a Return, or the user's next request, ends it.
                if isReturn { launcherOpen = false; launcherSeen = false }
                // A key changes the screen: what was marked before it is no longer there.
                withAnimation(.easeOut(duration: 0.25)) { overlay.model.shapes = [] }
                Keyboard.press(String(step.dropFirst(4)))
            }
        }
        overlay.model.isActing = false
        guard wantsNext, let goal, followUps < 12 else {
            try await speech.value
            if let remark = answer.bubbles.last { overlay.say(remark) }
            overlay.model.phase = .idle
            overlay.wake()
            isDriving = false
            return
        }
        followUps += 1
        // Let the app react before looking at it again.
        try await Task.sleep(for: .seconds(1.2))
        let screenshot = try await ScreenCapture.captureCursorScreen()
        let note = "[You did that step yourself and are still driving. This is the screen now. "
            + "The task: \"\(goal)\". Check the result, then do the next step, or say it is done.]"
        try await respond(to: note, screenshot: screenshot, after: speech)
    }

    private func suggestionSpot(count: Int, screenshot: Screenshot) -> CGPoint? {
        guard count > 0 else { return nil }
        var avoid = overlay.model.shapes.compactMap(\.hitArea).filter { $0.width * $0.height < 60_000 }
        if !overlay.model.notes.isEmpty { avoid.append(overlay.model.noteFrame.insetBy(dx: -12, dy: -12)) }
        let frame = screenshot.screen.frame
        return screenshot.quietSpot(for: CGSize(width: 300, height: 38 + 32 * CGFloat(count)), avoiding: avoid)
            .map { CGPoint(x: frame.minX + $0.x, y: frame.maxY - $0.y) }
    }

    var onPending: ((String?) -> Void)? {
        get { overlay.model.onPending }
        set { overlay.model.onPending = newValue }
    }

    func doPendingStep() {
        overlay.clickPendingTarget()
    }

    func clearDrawings() {
        overlay.clear()
        overlay.clearNotes()
        onSuggestions?([], nil)
        goal = nil
    }

    // MARK: - Watching the user work

    /// What the user did since the last answer, with clicks in the screenshot's pixels.
    private func activity(on screenshot: Screenshot) -> String? {
        guard !actions.isEmpty else { return nil }
        let frame = screenshot.screen.frame
        func pixels(_ point: CGPoint) -> String {
            "\(Int((point.x - frame.minX) / frame.width * CGFloat(screenshot.width))),"
                + "\(Int((frame.maxY - point.y) / frame.height * CGFloat(screenshot.height)))"
        }
        return actions.suffix(8).map { action in
            if let from = action.from { return "dragged from \(pixels(from)) to \(pixels(action.at))" }
            guard action.what == "click" else { return "pressed \(action.what)" }
            return "clicked at \(pixels(action.at))"
        }.joined(separator: "; ")
    }

    /// For looking at the companion's shapes one after another.
    func testForms() {
        let steps: [(Double, () -> Void)] = [
            (2, { self.overlay.model.phase = .listening; self.overlay.model.audioLevel = 0.25 }),
            (4, { self.overlay.model.phase = .thinking; self.overlay.model.thought = "Checking which panel the Clone Tool button opens before I press it" }),
            (6, { self.overlay.model.phase = .speaking; self.overlay.say("B - лезвие. Кликни по клипу там, где нужен разрез, потом A") }),
            (8, { self.overlay.model.phase = .idle; self.overlay.model.isDriving = true }),
            (10, { self.overlay.model.isDriving = false }),
        ]
        for (delay, step) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: step) }
    }

    /// For checking that marks follow the page without touching the trackpad.
    func testScroll() {
        overlay.scrolled(dx: 0, dy: -90)
    }

    /// For checking the observer without touching the mouse: pretends the user clicked.
    func testObserve() {
        lastSeen = nil
        userActed("click")
    }

    /// A click or a shortcut. Once the screen settles the companion looks at what changed.
    /// The mark the user has just clicked, for the observer to react to.
    private var clickedMark: String?

    private func userActed(_ what: String) {
        actions.append((what, NSEvent.mouseLocation, what == "drag" ? overlay.dragStart : nil))
        if actions.count > 12 { actions.removeFirst() }
        guard Date() < watchingUntil, observations < 40, !isDriving, !isAnswering,
              overlay.model.phase == .idle else { return }

        observeTask?.cancel()
        observeTask = Task {
            // Let the app finish reacting, and never look more often than every four seconds.
            let wait = max(1.3, 4 - Date().timeIntervalSince(lastObserved))
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, overlay.model.phase == .idle, !isDriving,
                  let screenshot = try? await ScreenCapture.captureCursorScreen() else { return }
            let seen = screenshot.fingerprint
            let followed = clickedMark
            clickedMark = nil
            // A click on its own mark always gets a reaction, even if little changed on screen.
            if followed == nil, let lastSeen, !Screenshot.changed(lastSeen, seen) { return }
            lastSeen = seen
            lastObserved = Date()
            observations += 1

            let frame = screenshot.screen.frame
            let mouse = NSEvent.mouseLocation
            let mark = overlay.model.shapes.last?.label
            var context = "The mouse pointer is at \(Int((mouse.x - frame.minX) / frame.width * CGFloat(screenshot.width))),"
                + "\(Int((frame.maxY - mouse.y) / frame.height * CGFloat(screenshot.height))).\n"
            context += "The user's task: \(goal ?? "unknown")\n"
            context += "Your last answer: \(lastSpoken)\n"
            context += "Your mark on screen: \(overlay.model.shapes.isEmpty ? "none" : (mark ?? "unlabelled"))\n"
            context += "Your note on screen: \(overlay.model.notes.isEmpty ? "none" : overlay.model.notes.joined(separator: " / "))\n"
            context += "What the user did since, oldest first: \(activity(on: screenshot) ?? "nothing")\n"
            if let followed { context += "The user has just clicked the element you had marked: \(followed)\n" }
            context += "Bubbles you already showed: \(shownBubbles.isEmpty ? "none" : shownBubbles.joined(separator: " / "))"

            let started = Date()
            guard let reply = try? await claude.observe(context: context, screenshot: screenshot),
                  !Task.isCancelled, overlay.model.phase == .idle else { return }
            log("observer after \(what): \(reply) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")

            let reaction = ParsedAnswer(reply)
            if reaction.clearsMarks { overlay.clear() }
            if reaction.clearsNote { overlay.clearNotes() }
            for mark in reaction.marks where mark.kind != "CARD" {
                draw(mark, numbers: mark.numbers, at: Date(), screenshot: screenshot)
            }
            if let bubble = reaction.bubbles.first {
                shownBubbles.append(bubble)
                overlay.say(bubble)
            }
            if reaction.clearsMarks || !reaction.marks.isEmpty || !reaction.bubbles.isEmpty {
                // Still working together: keep watching.
                watchingUntil = Date().addingTimeInterval(180)
                if !reaction.marks.isEmpty { overlay.expireMarks(after: 45) }
            }
        }
    }

    /// Forgets the conversation so far and wipes the screen: the next question starts fresh.
    func newSession() {
        observeTask?.cancel()
        watchingUntil = .distantPast
        actions = []
        currentTask?.cancel()
        speech?.cancel()
        speaker.stop()
        isDriving = false
        history = []
        Chat.shared.clear()
        lastAnswer = nil
        clearDrawings()
        overlay.model.phase = .idle
        log("new session")
    }

    /// Draws fixed marks at known positions, to check rendering without a question.
    func showDemo() {
        let frame = NSScreen.main!.frame
        for (index, mark) in [
            Mark(shape: .box(CGRect(x: 100, y: 200, width: 300, height: 100)), label: "Маленькая рамка", step: 1),
            Mark(shape: .box(CGRect(x: 500, y: 150, width: 600, height: 400)), label: "Большая панель", step: 2),
            Mark(shape: .point(CGPoint(x: 300, y: 500)), label: "Кнопка тут", step: 3),
            Mark(shape: .highlight(CGRect(x: 900, y: 700, width: 300, height: 30)), label: "Важная строка", step: 4),
            Mark(shape: .circle(CGRect(x: 1180, y: 250, width: 200, height: 120)), label: "Смотри сюда", step: 6),
            Mark(shape: .line(from: CGPoint(x: 700, y: 620), to: CGPoint(x: 1000, y: 620)), label: "Точка реза", step: 7),
            Mark(shape: .card(CGPoint(x: 1150, y: 430)), label: "Разрезать клип|Нажми Cmd+B, когда playhead стоит на нужном кадре.", step: nil),
            Mark(shape: .arrow(from: CGPoint(x: 200, y: 700), to: CGPoint(x: 600, y: 780)), label: "Тяни сюда", step: 5),
        ].enumerated() {
            var mark = mark
            mark.color = index
            overlay.add(mark, on: frame)
        }
    }

    private func fail(_ error: Error) {
        log("error: \(error.localizedDescription)")
        overlay.model.phase = .idle
        overlay.wake()
        overlay.model.message = error.localizedDescription
        currentTask = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { overlay.model.message = nil }
        }
    }
}
