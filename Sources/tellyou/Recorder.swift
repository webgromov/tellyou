import AVFoundation

/// Records the microphone while the hotkey is held and returns a 16 kHz mono WAV.
final class Recorder {
    static let sampleRate = 16000

    private let engine = AVAudioEngine()
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate), channels: 1, interleaved: true
    )!
    private var converter: AVAudioConverter?
    private var pcm = Data()
    private let lock = NSLock()

    /// Microphone loudness, roughly 0...1, reported from the audio thread.
    var onLevel: (CGFloat) -> Void = { _ in }

    func start() throws {
        lock.withLock { pcm = Data() }

        let input = engine.inputNode
        // In headphones the Mac's own microphone is used: theirs garbles speech (see WakeListener).
        let inHeadphones = !WakeListener.playsThroughSpeakers()
        if inHeadphones, let microphone = WakeListener.builtInMicrophone() { try? input.auAudioUnit.setDeviceID(microphone) }
        let inputFormat = inHeadphones ? input.inputFormat(forBus: 0) : input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)

        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    /// Stops recording. Returns the WAV and its duration in seconds.
    func stop() -> (wav: Data, seconds: Double) {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let recorded = lock.withLock { pcm }
        return (Self.wav(from: recorded), Double(recorded.count) / Double(Self.sampleRate * 2))
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter, let chunk = Self.convert(buffer, with: converter, to: targetFormat) else { return }
        onLevel(Self.level(of: chunk))
        lock.withLock { pcm.append(chunk) }
    }

    /// A buffer from the microphone as 16-bit samples in the given format.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> Data? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var didProvideInput = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if didProvideInput {
                status.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            status.pointee = .haveData
            return buffer
        }

        guard error == nil, let samples = output.audioBufferList.pointee.mBuffers.mData else { return nil }
        return Data(bytes: samples, count: Int(output.frameLength) * 2)
    }

    /// Loudness of 16-bit samples, roughly 0...1.
    static func level(of chunk: Data) -> CGFloat {
        chunk.withUnsafeBytes { bytes in
            let values = bytes.bindMemory(to: Int16.self)
            let meanSquare = values.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(values.count, 1))
            return CGFloat(meanSquare.squareRoot() / 32768)
        }
    }

    static func wav(from pcm: Data, sampleRate: Int = Recorder.sampleRate) -> Data {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }

        var wav = Data()
        wav.append(Data("RIFF".utf8))
        wav.append(bytes(UInt32(36 + pcm.count)))
        wav.append(Data("WAVEfmt ".utf8))
        wav.append(bytes(UInt32(16)))
        wav.append(bytes(UInt16(1)))                    // PCM
        wav.append(bytes(UInt16(1)))                    // mono
        wav.append(bytes(UInt32(sampleRate)))
        wav.append(bytes(UInt32(sampleRate * 2)))       // byte rate
        wav.append(bytes(UInt16(2)))                    // block align
        wav.append(bytes(UInt16(16)))                   // bits per sample
        wav.append(Data("data".utf8))
        wav.append(bytes(UInt32(pcm.count)))
        wav.append(pcm)
        return wav
    }
}
