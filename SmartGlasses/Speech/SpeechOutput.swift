import AVFoundation
import Observation

/// macOSの音声合成を、選択した出力先で再生する。
@MainActor @Observable
final class SpeechOutput {
    private(set) var isSpeaking = false { didSet { if oldValue != isSpeaking { onSpeaking?(isSpeaking) } } }
    @ObservationIgnored var onSpeaking: ((Bool) -> Void)?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let output = AudioOutput()
    @ObservationIgnored private var queue: [AVSpeechUtterance] = []
    @ObservationIgnored private var synthesizing = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var current: AVSpeechUtterance?
    @ObservationIgnored private let finishRelay = FinishRelay()

    init() {
        output.onIdle = { [weak self] in self?.settle() }
        synthesizer.delegate = finishRelay
        // macOS 27.3では、合成の終わりに空のバッファが届かない。完了の知らせで判定する。
        finishRelay.onFinish = { [weak self] utterance in
            Task { @MainActor in
                // 最後のバッファが再生の予約に入るのを少し待つ。
                try? await Task.sleep(for: .milliseconds(150))
                self?.finished(utterance)
            }
        }
    }

    static func voices(for language: String) -> [AVSpeechSynthesisVoice] {
        let locale = AppLanguage.find(language).localeID
        let all = AVSpeechSynthesisVoice.speechVoices()
        let exact = all.filter { $0.language == locale }
        return (exact.isEmpty ? all.filter { $0.language.hasPrefix(String(locale.prefix(2))) } : exact)
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    func speak(_ text: String, language: String?, settings: SettingsData) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        try output.prepare(deviceUID: settings.outputDeviceUID)
        let language = language ?? AppLanguage.detect(text) ?? "ja"
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = Float(settings.speechRate)
        utterance.voice = settings.voiceIDs[language].flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? AVSpeechSynthesisVoice(language: AppLanguage.find(language).localeID)
        guard utterance.voice != nil else {
            throw AppError(title: "\(AppLanguage.name(language))の読み上げ音声がありません", advice: "システム設定 > アクセシビリティ > 読み上げコンテンツ で音声を追加してください。")
        }
        queue.append(utterance)
        isSpeaking = true
        next()
    }

    private func next() {
        guard !synthesizing, !queue.isEmpty else { return }
        synthesizing = true
        let current = generation
        let utterance = queue.removeFirst()
        self.current = utterance
        synthesizer.write(utterance) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            nonisolated(unsafe) let sendable = pcm
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if sendable.frameLength > 0 { self.output.enqueue(sendable) } else { self.finished(utterance) }
            }
        }
    }

    /// 1つの文の合成が終わった。空のバッファと完了の知らせの両方から呼ばれるため、1回だけ処理する。
    private func finished(_ utterance: AVSpeechUtterance) {
        guard synthesizing, current === utterance else { return }
        current = nil
        synthesizing = false
        next()
        settle()
        watch()
    }

    /// 再生完了の知らせが届かなくても、鳴り終わるはずの時刻を過ぎたら読み上げ終了とみなす。
    /// これがないと、会話翻訳が聞き取りを止めたままになる。
    private func watch() {
        guard isSpeaking, !synthesizing, queue.isEmpty else { return }
        watchdog?.cancel()
        let current = generation
        let wait = max(0, output.scheduledEnd.timeIntervalSinceNow) + 1.5
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled, self.generation == current, self.isSpeaking, !self.synthesizing, self.queue.isEmpty else { return }
            self.output.forceIdle()
            self.isSpeaking = false
        }
    }

    private func settle() { if !synthesizing, queue.isEmpty, output.pending == 0 { isSpeaking = false } }

    func stop() {
        watchdog?.cancel()
        generation += 1
        queue = []
        current = nil
        synthesizing = false
        synthesizer.stopSpeaking(at: .immediate)
        output.stop()
        isSpeaking = false
    }

    func playTone(deviceUID: String) throws {
        try output.prepare(deviceUID: deviceUID)
        output.playTone()
    }
}

private final class FinishRelay: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onFinish: ((AVSpeechUtterance) -> Void)?
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        nonisolated(unsafe) let u = utterance
        onFinish?(u)
    }
}
