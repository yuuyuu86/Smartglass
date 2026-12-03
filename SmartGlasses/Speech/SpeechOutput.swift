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

    init() { output.onIdle = { [weak self] in self?.settle() } }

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
        synthesizer.write(queue.removeFirst()) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            nonisolated(unsafe) let sendable = pcm
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if sendable.frameLength > 0 { self.output.enqueue(sendable) } else {
                    self.synthesizing = false
                    self.next()
                    self.settle()
                }
            }
        }
    }

    private func settle() { if !synthesizing, queue.isEmpty, output.pending == 0 { isSpeaking = false } }

    func stop() {
        generation += 1
        queue = []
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
