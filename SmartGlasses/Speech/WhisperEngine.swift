import Foundation
import whisper

/// whisper.cpp をMac内で実行する。
actor WhisperEngine {
    private var context: OpaquePointer?
    private var loaded: URL?

    func transcribe(_ samples: [Float], model: URL, language: String?, progress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
        let box = CallbackBox(progress)
        return try await withTaskCancellationHandler { try run(samples, model: model, language: language, box: box) } onCancel: { box.cancelled = true }
    }

    private func run(_ samples: [Float], model: URL, language: String?, box: CallbackBox) throws -> String {
        try load(model)
        guard let context else { return "" }
        // 1秒未満はモデルが受け付けないため無音で補う。
        var audio = samples
        if audio.count < 17600 { audio += [Float](repeating: 0, count: 17600 - audio.count) }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.no_context = true
        params.suppress_nst = true
        params.n_threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))

        params.progress_callback_user_data = Unmanaged.passUnretained(box).toOpaque()
        params.progress_callback = { _, _, percent, data in
            guard let data else { return }
            Unmanaged<CallbackBox>.fromOpaque(data).takeUnretainedValue().progress?(Double(percent) / 100)
        }
        // 実行中のタスクがキャンセルされたら処理を打ち切る。
        params.abort_callback_user_data = Unmanaged.passUnretained(box).toOpaque()
        params.abort_callback = { data in data.map { Unmanaged<CallbackBox>.fromOpaque($0).takeUnretainedValue().cancelled } ?? false }

        let code = withExtendedLifetime(box) {
            (language ?? "auto").withCString { lang -> Int32 in
                params.language = lang
                return whisper_full(context, params, audio, Int32(audio.count))
            }
        }
        if box.cancelled { throw CancellationError() }
        guard code == 0 else { throw AppError(title: "文字起こしに失敗しました", advice: "Whisperの処理が異常終了しました(コード \(code))。より小さいモデルを試してください。") }
        return (0..<whisper_full_n_segments(context))
            .filter { whisper_full_get_segment_no_speech_prob(context, $0) < 0.6 }
            .compactMap { whisper_full_get_segment_text(context, $0).map { String(cString: $0) } }
            .joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func load(_ model: URL) throws {
        if loaded == model, context != nil { return }
        unload()
        guard FileManager.default.fileExists(atPath: model.path) else {
            throw AppError(title: "Whisperのモデルが導入されていません", advice: "設定 > 文字起こし からモデルをダウンロードしてください。", recovery: .openSettings)
        }
        var params = whisper_context_default_params()
        params.use_gpu = true
        params.flash_attn = true
        guard let created = whisper_init_from_file_with_params(model.path, params) else {
            throw AppError(title: "Whisperのモデルを読み込めません", advice: "ファイルが壊れている可能性があります。設定でモデルを削除し、再度ダウンロードしてください。", recovery: .openSettings)
        }
        context = created
        loaded = model
    }

    func unload() {
        if let context { whisper_free(context) }
        context = nil
        loaded = nil
    }
}

/// whisper.cpp のCコールバックへ渡す状態。
private final class CallbackBox: @unchecked Sendable {
    let progress: (@Sendable (Double) -> Void)?
    private let lock = NSLock()
    private var _cancelled = false
    var cancelled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _cancelled }
        set { lock.lock(); defer { lock.unlock() }; _cancelled = newValue }
    }
    init(_ progress: (@Sendable (Double) -> Void)?) { self.progress = progress }
}
