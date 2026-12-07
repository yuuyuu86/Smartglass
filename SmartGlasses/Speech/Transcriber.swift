import AVFoundation
import Speech

/// 16kHzモノラルの音声を、選択された方式で文字にする。方式を自動で切り替えることはない。
final class Transcriber: Sendable {
    let whisper = WhisperEngine()

    func transcribe(_ samples: [Float], engine: TranscriptionEngineKind, language: AppLanguage, whisperModel: URL,
                    progress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
        guard !samples.isEmpty else { return "" }
        switch engine {
        case .whisper: return try await whisper.transcribe(samples, model: whisperModel, language: language.whisper, progress: progress)
        case .apple: return try await apple(samples, language: language)
        }
    }

    // MARK: macOSの音声認識

    private func module(_ language: AppLanguage) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language.localeID)) else {
            throw AppError(title: "\(language.name)の音声認識に対応していません", advice: "設定 > 文字起こし で Whisper を選んでください。", recovery: .openSettings)
        }
        return SpeechTranscriber(locale: locale, preset: .transcription)
    }

    func appleStatus(_ language: AppLanguage) async -> AssetInventory.Status {
        guard let module = try? await module(language) else { return .unsupported }
        return await AssetInventory.status(forModules: [module])
    }

    func installApple(_ language: AppLanguage, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [try await module(language)]) else { return }
        let observation = request.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
        defer { observation.invalidate() }
        try await request.downloadAndInstall()
    }

    private func apple(_ samples: [Float], language: AppLanguage) async throws -> String {
        let module = try await module(language)
        guard await AssetInventory.status(forModules: [module]) == .installed else {
            throw AppError(title: "\(language.name)の音声認識データが未導入です", advice: "設定 > 文字起こし で音声認識データを導入してください。", recovery: .openSettings)
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let buffer = Self.buffer(samples, format: format) else {
            throw AppError(title: "音声認識を開始できません", advice: "macOSの音声認識が利用できる形式がありません。Whisperを選んでください。", recovery: .openSettings)
        }
        let collect = Task {
            var text = ""
            for try await result in module.results where result.isFinal { text += String(result.text.characters) }
            return text
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        continuation.yield(AnalyzerInput(buffer: buffer))
        continuation.finish()
        do {
            if let last = try await analyzer.analyzeSequence(stream) { try await analyzer.finalizeAndFinish(through: last) }
            else { await analyzer.cancelAndFinishNow() }
        } catch {
            await analyzer.cancelAndFinishNow()
            collect.cancel()
            throw error
        }
        return try await collect.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func buffer(_ samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let source = AVAudioPCMBuffer(pcmFormat: Resampler.format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        source.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        if format == Resampler.format { return source }
        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / 16000) + 1024
        guard let converter = AVAudioConverter(from: Resampler.format, to: format), let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var used = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if used { status.pointee = .endOfStream; return nil }
            used = true
            status.pointee = .haveData
            return source
        }
        return error == nil ? out : nil
    }

    /// 音声・動画ファイルの音声を16kHzモノラルで読み込む。
    static func load(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw AppError(title: "音声が含まれていません", advice: "音声の入ったファイルを選んでください。")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AppError(title: "音声を読み込めません", advice: "別の形式のファイルを試してください。") }
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: bytes / 4)
            chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            samples += chunk
        }
        if reader.status == .failed { throw reader.error ?? AppError(title: "音声を読み込めません", advice: "ファイルが壊れている可能性があります。") }
        return samples
    }
}

/// 連続した音声を、無音を区切りに発話単位へ分ける。
struct SpeechSegmenter {
    var threshold: Float = 0.008
    var silenceToClose = 0.7
    var maximum = 14.0
    private var buffer: [Float] = []
    private var silence = 0
    private var voiced = 0

    /// 発話が一区切りついたとき、その音声を返す。
    mutating func push(_ samples: [Float]) -> [Float]? {
        let loud = AudioLevel.rms(samples) > threshold
        if voiced == 0, !loud {
            // 発話前は、出だしが切れないよう直前の0.8秒だけ残す。
            // グラスのマイクでは、小さな声の出だしが検出より先に始まることがある。
            buffer = Array((buffer + samples).suffix(12800))
            return nil
        }
        buffer += samples
        if loud { voiced += samples.count; silence = 0 } else { silence += samples.count }
        if Double(silence) / 16000 >= silenceToClose || Double(buffer.count) / 16000 >= maximum { return flush() }
        return nil
    }

    mutating func flush() -> [Float]? {
        defer { buffer = []; silence = 0; voiced = 0 }
        return Double(voiced) / 16000 >= 0.25 ? buffer : nil
    }
}

/// 音声スレッドから受け取り、発話単位の音声を順番に流す。
final class LiveSegments: @unchecked Sendable {
    private let lock = NSLock()
    private var segmenter = SpeechSegmenter()
    private var muted = false
    private let continuation: AsyncStream<[Float]>.Continuation
    let stream: AsyncStream<[Float]>

    init() { (stream, continuation) = AsyncStream<[Float]>.makeStream() }

    func push(_ samples: [Float]) {
        lock.lock(); defer { lock.unlock() }
        guard !muted else { return }
        if let segment = segmenter.push(samples) { continuation.yield(segment) }
    }

    /// 読み上げ中は、その声を拾わないように止める。
    func setMuted(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        if value, !muted, let segment = segmenter.flush() { continuation.yield(segment) }
        muted = value
    }

    func finish() {
        lock.lock(); defer { lock.unlock() }
        if let segment = segmenter.flush() { continuation.yield(segment) }
        continuation.finish()
    }
}
