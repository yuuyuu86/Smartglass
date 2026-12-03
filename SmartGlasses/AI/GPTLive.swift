import AVFoundation
import Foundation
import Observation

/// GPT-Live(wss://api.openai.com/v1/live/sessions)との音声会話。APIキー専用で、ChatGPTプランは使わない。
/// 仕様: https://developers.openai.com/api/docs/guides/voice-websockets?api=live
@MainActor @Observable
final class GPTLive {
    enum Phase { case idle, connecting, active, closing }
    struct Line: Identifiable { let id = UUID(); let isUser: Bool; var text: String }

    private(set) var phase = Phase.idle
    private(set) var lines: [Line] = []
    private(set) var seconds = 0.0
    @ObservationIgnored var onError: ((AppError) -> Void)?
    @ObservationIgnored var onEnd: (([Line]) -> Void)?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private let output = AudioOutput()
    @ObservationIgnored private var sender: LiveAudioSender?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var outputDevice = ""

    static func startEvent(_ s: SettingsData) -> [String: Any] {
        ["type": "session.start", "event_id": "event_start", "session": [
            "model": s.liveModel,
            "instructions": "利用者はスマートグラスを着けて話しています。日本語で短く自然に答えてください。利用者が別の言語で話したら、その言語で答えてください。",
            "audio": ["format": ["type": "audio/pcm", "rate": 16000], "output": ["voice": s.liveVoice]],
            "delegation": ["type": "responses", "responses": ["model": s.liveBackendModel]],
        ]]
    }

    func start(apiKey: String, settings: SettingsData) throws {
        guard phase == .idle else { return }
        try output.prepare(deviceUID: settings.outputDeviceUID)
        outputDevice = settings.outputDeviceUID
        lines = []
        seconds = 0
        phase = .connecting
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.maximumMessageSize = 16 << 20
        self.socket = socket
        socket.resume()
        send(Self.startEvent(settings), on: socket)
        watchdog(30, AppError(title: "GPT-Liveに接続できません", advice: "応答がありませんでした。インターネット接続とAPIの利用条件を確認してください。"))
        Task { await receive(socket) }
    }

    /// 16kHzモノラルの音声を送る。音声スレッドから呼べる受け口を返す。
    var audioSink: LiveAudioSender? { sender }

    private func send(_ event: [String: Any], on socket: URLSessionWebSocketTask) {
        guard let data = try? JSONSerialization.data(withJSONObject: event), let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }

    private func watchdog(_ limit: Double, _ error: AppError) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            if !Task.isCancelled { self?.finish(error) }
        }
    }

    private func receive(_ socket: URLSessionWebSocketTask) async {
        do {
            while self.socket === socket {
                let message = try await socket.receive()
                let data: Data = switch message { case .string(let s): Data(s.utf8); case .data(let d): d; @unknown default: Data() }
                if let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { handle(event, socket) }
            }
        } catch {
            guard self.socket === socket else { return }
            let status = (socket.response as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 400 { finish(ResponsesClient.error(code: nil, message: nil, status: status, chatGPT: false)) }
            else { finish(AppError(title: "GPT-Liveの接続が切れました", advice: "会話は終了しました。最終的な利用時間は確認できていません。OpenAIの利用状況で確認してください。")) }
        }
    }

    private func handle(_ event: [String: Any], _ socket: URLSessionWebSocketTask) {
        switch event["type"] as? String {
        case "session.started":
            timeout?.cancel()
            guard phase == .connecting else { return }
            sender = LiveAudioSender(socket)
            phase = .active
        case "session.output_audio.delta":
            if phase == .active, let base64 = event["delta"] as? String, let pcm = Data(base64Encoded: base64), let buffer = Self.buffer(pcm) {
                // イヤホンの抜き差しなどで再生が止まっていれば、選択中の出力先で再開する。
                try? output.prepare(deviceUID: outputDevice)
                output.enqueue(buffer)
            }
        case "session.input_transcript.delta": append(event["delta"] as? String, user: true)
        case "session.output_transcript.delta": append(event["delta"] as? String, user: false)
        case "session.usage.updated": updateUsage(event)
        case "session.closed":
            updateUsage(event)
            let reason = event["reason"] as? String
            finish(reason == "close_requested" ? nil : AppError(title: "GPT-Liveの会話が終了しました", advice: reason == "expired" ? "会話の時間上限に達しました。" : "終了理由: \(reason ?? "不明")"))
        case "error":
            let e = event["error"] as? [String: Any]
            let error = ResponsesClient.error(code: e?["code"] as? String, message: e?["message"] as? String, status: 400, chatGPT: false)
            if phase == .connecting { finish(error) } else { onError?(error) }
        default: break
        }
    }

    private func updateUsage(_ event: [String: Any]) {
        if let value = (event["usage"] as? [String: Any])?["seconds"] as? Double { seconds = value }
    }

    private func append(_ delta: String?, user: Bool) {
        guard let delta else { return }
        if let last = lines.indices.last, lines[last].isUser == user { lines[last].text += delta } else { lines.append(Line(isUser: user, text: delta)) }
    }

    static func buffer(_ pcm: Data) -> AVAudioPCMBuffer? {
        let count = pcm.count / 2
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { raw in
            for i in 0..<count { buffer.floatChannelData![0][i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768 }
        }
        return buffer
    }

    func stop() {
        guard let socket, phase == .active || phase == .connecting else { return }
        if phase == .connecting { finish(nil); return }
        phase = .closing
        sender = nil
        output.stop()
        send(["type": "session.close"], on: socket)
        watchdog(15, AppError(title: "GPT-Liveの終了を確認できません", advice: "接続は切断しました。最終的な利用時間はOpenAIの利用状況で確認してください。"))
    }

    private func finish(_ error: AppError?) {
        guard phase != .idle else { return }
        timeout?.cancel()
        sender = nil
        output.stop()
        let old = socket
        socket = nil
        old?.cancel(with: .normalClosure, reason: nil)
        phase = .idle
        onEnd?(lines)
        if let error { onError?(error) }
    }
}

final class LiveAudioSender: @unchecked Sendable {
    private let socket: URLSessionWebSocketTask
    init(_ socket: URLSessionWebSocketTask) { self.socket = socket }

    static func pcm(_ samples: [Float]) -> Data {
        samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }.withUnsafeBytes { Data($0) }
    }

    func push(_ samples: [Float]) {
        socket.send(.string(#"{"type":"session.input_audio.append","audio":""# + Self.pcm(samples).base64EncodedString() + #""}"#)) { _ in }
    }
}
