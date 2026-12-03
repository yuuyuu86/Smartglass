import AVFoundation
import Foundation
import ImageIO
import Observation

enum GlassesState: Equatable {
    case notConfigured, disconnected, connecting, reconnecting(Int), connected, failed(String)
    var label: String {
        switch self {
        case .notConfigured: "未設定"
        case .disconnected: "未接続"
        case .connecting: "接続中…"
        case .reconnecting(let n): "再接続中…(\(n)回目)"
        case .connected: "接続済み"
        case .failed: "接続できません"
        }
    }
}

/// XIAO ESP32S3 Sense との接続。通信形式は docs/glasses-protocol.md(暫定)。
/// 「接続済み」は、実際に映像を1枚受け取れてから表示する。
@MainActor @Observable
final class GlassesLink {
    private(set) var state = GlassesState.notConfigured
    private(set) var controlAvailable = false
    private(set) var battery: Int?
    private(set) var signal: Int?
    private(set) var audioActive = false

    @ObservationIgnored var onButton: ((String) -> Void)?
    @ObservationIgnored var onConnected: (() -> Void)?
    @ObservationIgnored var onLost: (() -> Void)?
    @ObservationIgnored var onGiveUp: ((AppError?) -> Void)?
    @ObservationIgnored var onAudioLost: (() -> Void)?
    /// 録画・録音中かどうか。ランプの点灯に使う。
    @ObservationIgnored var isRecording: () -> Bool = { false }
    @ObservationIgnored private let hub: MediaHub
    @ObservationIgnored private var videoTask: Task<Void, Never>?
    @ObservationIgnored private var audioTask: Task<Void, Never>?
    @ObservationIgnored private var audioStart: Task<Void, Error>?
    @ObservationIgnored private var controlTask: Task<Void, Never>?
    @ObservationIgnored private var lastButton: Int?
    @ObservationIgnored private var address: String?
    static let maximumRetries = 6

    init(hub: MediaHub) { self.hub = hub }

    static var token: String {
        get { Keychain.read("glasses-token").flatMap { String(data: $0, encoding: .utf8) } ?? "" }
        set { if newValue.isEmpty { Keychain.delete("glasses-token") } else { try? Keychain.write(Data(newValue.utf8), account: "glasses-token") } }
    }

    /// 名前をIPv4アドレスに変換する。「.local」をURLSessionに任せると、IPv6の応答待ちで時間切れになることがある。
    nonisolated static func resolve(_ host: String) async -> String? {
        let name = host.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        return await Task.detached {
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_STREAM
            var list: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(name, nil, &hints, &list) == 0, let list else { return nil }
            defer { freeaddrinfo(list) }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(list.pointee.ai_addr, list.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return String(cString: text)
        }.value
    }

    static func notFound(_ host: String) -> AppError {
        AppError(title: "グラスが見つかりません", advice: "「\(host)」が見つかりません。グラスの電源と、Macが同じWi-Fiにいるかを確認してください。見つからないときは、接続先にIPアドレスを入力してください。", recovery: .openSettings)
    }

    static func request(host: String, port: Int, path: String, token: String, timeout: TimeInterval = 5) -> URLRequest? {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, let url = URL(string: "http://\(host):\(port)\(path)"), url.host != nil else { return nil }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    func refreshConfiguration(_ s: SettingsData) {
        if videoTask == nil { state = s.glassesHost.trimmingCharacters(in: .whitespaces).isEmpty ? .notConfigured : .disconnected }
    }

    func connect(_ s: SettingsData) {
        disconnect()
        let token = Self.token
        guard !s.glassesHost.trimmingCharacters(in: .whitespaces).isEmpty else { state = .notConfigured; return }
        state = .connecting
        videoTask = Task { [weak self] in
            var failures = 0
            var lastError: AppError?
            while !Task.isCancelled {
                guard let self else { return }
                var gotFrame = false
                var reason = ""
                do {
                    // アドレスは変わることがあるため、つなぐたびに調べ直す。
                    guard let address = await Self.resolve(s.glassesHost),
                          let video = Self.request(host: address, port: s.glassesVideoPort, path: "/stream", token: token) else { throw Self.notFound(s.glassesHost) }
                    try Task.checkCancellation()
                    self.address = address
                    let reader = MJPEGReader()
                    for try await jpeg in reader.frames(video) {
                        guard let pixel = JPEGFrame.decode(jpeg) else { continue }
                        self.hub.video(pixel, time: CMClockGetTime(CMClockGetHostTimeClock()))
                        if !gotFrame { gotFrame = true; failures = 0; self.state = .connected; self.onConnected?() }
                    }
                    reason = "映像の配信が終了しました。"
                } catch {
                    let wrapped = AppError.wrap(error, title: "グラスに接続できません")
                    reason = wrapped.advice
                    // 許可がない場合は、再試行しても直らない。
                    if wrapped.recovery == .localNetworkPrivacy { failures = Self.maximumRetries; lastError = wrapped }
                }
                if Task.isCancelled { return }
                self.controlAvailable = false
                if gotFrame { self.hub.clearVideo(); self.onLost?() }
                failures += 1
                if !s.glassesAutoReconnect || failures > Self.maximumRetries {
                    self.state = .failed(reason)
                    self.videoTask = nil
                    self.controlTask?.cancel()
                    self.controlTask = nil
                    self.battery = nil
                    self.signal = nil
                    self.onGiveUp?(lastError)
                    return
                }
                self.state = .reconnecting(failures)
                try? await Task.sleep(for: .seconds(min(10, pow(1.6, Double(failures)))))
            }
        }
        controlTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sync(s, token: token)
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// 録画状態を送り、ボタン操作と電池残量を受け取る。途絶えるとグラス側が自動で消灯する。
    private func sync(_ s: SettingsData, token: String) async {
        let lamp = s.glassesLampSync && isRecording() ? 1 : 0
        guard let address, let request = Self.request(host: address, port: s.glassesControlPort, path: "/sync?rec=\(lamp)", token: token, timeout: 2) else { return }
        let json = try? await URLSession.shared.data(for: request)
        guard !Task.isCancelled else { return }
        guard let json, (json.1 as? HTTPURLResponse)?.statusCode == 200,
              let o = try? JSONSerialization.jsonObject(with: json.0) as? [String: Any] else { controlAvailable = false; return }
        controlAvailable = true
        battery = o["battery"] as? Int
        signal = o["rssi"] as? Int
        if let seq = o["button_seq"] as? Int {
            if let last = lastButton, seq > last, let press = o["button"] as? String { onButton?(press) }
            lastButton = seq // 再起動で番号が戻っても、次の操作から受け付ける
        }
    }

    /// 同時に呼ばれても、接続は1本にまとめる。
    func startAudio(_ s: SettingsData) async throws {
        if audioTask != nil { return }
        if let audioStart { return try await audioStart.value }
        let start = Task { try await openAudio(s) }
        audioStart = start
        defer { audioStart = nil }
        try await start.value
    }

    private func openAudio(_ s: SettingsData) async throws {
        guard !s.glassesHost.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw AppError(title: "グラスの接続先が未設定です", advice: "設定 > スマートグラス で接続先を入力してください。", recovery: .openSettings)
        }
        guard let address = await Self.resolve(s.glassesHost) else { throw Self.notFound(s.glassesHost) }
        guard let request = Self.request(host: address, port: s.glassesAudioPort, path: "/audio", token: Self.token) else {
            throw AppError(title: "グラスの接続先が未設定です", advice: "設定 > スマートグラス で接続先を入力してください。", recovery: .openSettings)
        }
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AppError(title: "グラスのマイクを使用できません", advice: "ファームウェアの音声配信と接続トークンを確認してください。", recovery: .openSettings)
        }
        try Task.checkCancellation()
        audioActive = true
        let hub = hub
        audioTask = Task.detached { [weak self] in
            var timeline = PCMTimeline()
            var chunk = Data()
            chunk.reserveCapacity(1280)
            do {
                for try await byte in bytes {
                    chunk.append(byte)
                    if chunk.count == 1280 { // 40ms
                        if let sample = timeline.sample(chunk) { hub.audio(sample) }
                        chunk.removeAll(keepingCapacity: true)
                    }
                }
            } catch {}
            if !Task.isCancelled { await self?.audioEnded() }
        }
    }

    private func audioEnded() { audioTask = nil; audioActive = false; onAudioLost?() }
    func stopAudio() { audioStart?.cancel(); audioTask?.cancel(); audioTask = nil; audioActive = false }

    func disconnect() {
        videoTask?.cancel(); videoTask = nil
        controlTask?.cancel(); controlTask = nil
        stopAudio()
        controlAvailable = false
        battery = nil
        signal = nil
        lastButton = nil
        address = nil
        state = .disconnected
    }
}

/// 届いたPCM(s16le・16kHz・モノラル)に連続した時刻を付ける。
struct PCMTimeline {
    private var next = CMTime.invalid
    private static let format: CMAudioFormatDescription = {
        var asbd = AudioStreamBasicDescription(mSampleRate: 16000, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var out: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &out)
        return out!
    }()

    mutating func sample(_ pcm: Data) -> CMSampleBuffer? {
        let count = pcm.count / 2
        let duration = CMTime(value: CMTimeValue(count), timescale: 16000)
        let arrival = CMClockGetTime(CMClockGetHostTimeClock()) - duration
        // ずれが0.25秒を超えたら、到着時刻に合わせ直す(後戻りはしない)。
        if !next.isValid || (arrival - next).seconds > 0.25 { next = arrival }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: pcm.count, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: pcm.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block else { return nil }
        _ = pcm.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: pcm.count) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: Self.format, sampleCount: count,
                                                             presentationTimeStamp: next, packetDescriptions: nil, sampleBufferOut: &sample)
        next = next + duration
        return sample
    }
}

/// multipart/x-mixed-replace のMJPEGを1枚ずつ取り出す。
final class MJPEGReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var buffer = Data()
    private var expected: Int64 = -1

    func frames(_ request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 5 // 5秒届かなければ切断とみなす
            let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            let task = session.dataTask(with: request)
            continuation.onTermination = { _ in session.invalidateAndCancel() }
            task.resume()
        }
    }

    private func emit() {
        if buffer.count > 4, buffer.starts(with: [0xFF, 0xD8]) { continuation?.yield(buffer) }
        buffer = Data()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let advice = http.statusCode == 401 ? "接続トークンが一致しません。設定 > スマートグラス を確認してください。" : "グラスが映像を配信していません(HTTP \(http.statusCode))。"
            continuation?.finish(throwing: AppError(title: "グラスに接続できません", advice: advice, recovery: .openSettings))
            completionHandler(.cancel)
            return
        }
        emit()
        expected = response.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        buffer.append(data)
        // 次の枠を待たずに、1枚そろった時点で渡す。
        if (expected > 0 && buffer.count >= expected) || buffer.suffix(2).elementsEqual([0xFF, 0xD9]) { emit() }
        if buffer.count > 8 << 20 { buffer = Data() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        emit()
        continuation?.finish(throwing: error)
    }
}

enum JPEGFrame {
    static func decode(_ data: Data) -> CVPixelBuffer? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return pixelBuffer(image)
    }

    static func pixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(out), width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(out), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return out
    }
}
