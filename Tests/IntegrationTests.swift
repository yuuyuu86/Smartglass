import AppKit
import AVFoundation
import XCTest
@testable import SmartGlasses

/// 実モデルと実サービスを使う確認。必要な環境変数がなければ省略する(README参照)。
final class IntegrationTests: XCTestCase {
    private func env(_ key: String) throws -> String {
        guard let v = ProcessInfo.processInfo.environment[key], !v.isEmpty else { throw XCTSkip("\(key) が未設定") }
        return v
    }

    func testWhisperJapaneseAndEnglish() async throws {
        let model = URL(fileURLWithPath: try env("SG_WHISPER_MODEL"))
        for (key, language) in [("SG_AUDIO_JA", "ja"), ("SG_AUDIO_EN", "en")] {
            let samples = try await Transcriber.load(URL(fileURLWithPath: env(key)))
            let start = Date()
            let text = try await Transcriber().transcribe(samples, engine: .whisper, language: .find(language), whisperModel: model)
            print("RESULT whisper \(language): \(text) / \(String(format: "%.2f", Date().timeIntervalSince(start)))秒 / 音声\(samples.count / 16000)秒")
            XCTAssertTrue(text.contains(language == "ja" ? "コーヒー" : "coffee"), text)
        }
    }

    func testAppleSpeech() async throws {
        for (key, language) in [("SG_AUDIO_JA", "ja"), ("SG_AUDIO_EN", "en")] {
            let t = Transcriber()
            let status = await t.appleStatus(.find(language))
            print("RESULT apple speech \(language): \(status)")
            guard status == .installed else { continue }
            let samples = try await Transcriber.load(URL(fileURLWithPath: env(key)))
            let text = try await t.transcribe(samples, engine: .apple, language: .find(language), whisperModel: URL(fileURLWithPath: "/"))
            print("RESULT apple speech \(language): \(text)")
            XCTAssertFalse(text.isEmpty)
        }
    }

    func testAppleTranslation() async throws {
        _ = try env("SG_AUDIO_EN")
        for (s, t, text) in [("en", "ja", "The coffee here is really good."), ("ja", "en", "ここのコーヒーは本当においしいです。")] {
            let status = await AppleTranslator.status(s, t)
            print("RESULT translation \(s)>\(t): \(status)")
            guard status == .installed else { continue }
            let out = try await AppleTranslator.translate(text, from: s, to: t)
            print("RESULT translation: \(out)")
            XCTAssertNotEqual(out, text)
        }
    }

    func testTextRecognition() async throws {
        for (text, language) in [("出口はこちらです", "ja"), ("Coffee is ready", "en"), ("今天天气很好", "zh-Hans")] {
            let image = NSImage(size: NSSize(width: 900, height: 200), flipped: false) { r in
                NSColor.white.setFill(); r.fill()
                (text as NSString).draw(at: NSPoint(x: 40, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black])
                return true
            }
            let result = try await TextReader.read(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!, language: language)
            print("RESULT ocr \(language): \(result)")
            XCTAssertEqual(result.replacingOccurrences(of: " ", with: ""), text.replacingOccurrences(of: " ", with: ""))
        }
    }

    func testDetectors() async throws {
        let image = NSImage(contentsOfFile: try env("SG_IMAGE"))!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let pixel = JPEGFrame.pixelBuffer(image)!
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mlmodelc")
        defer { try? FileManager.default.removeItem(at: target) }
        try await Detector.installPackage(zip: URL(fileURLWithPath: env("SG_YOLO_ZIP")), to: target)
        let d = Detector()
        for kind in [DetectorKind.vision, .yolo, .yolo] {
            let start = Date()
            let found = try await d.detect(pixel, kind: kind, yolo: target, minimum: 0.4)
            print("RESULT \(kind): \(Int(Date().timeIntervalSince(start) * 1000))ms", found.map { "\($0.name) \($0.confidence) \($0.box)" })
            XCTAssertTrue(found.contains { $0.label == "person" })
        }
    }

    func testLocalAI() async throws {
        let model = try env("SG_OLLAMA_MODEL")
        let client = LocalAIClient(baseURL: "http://127.0.0.1:11434")
        let text = try await client.ask(model: model, question: "日本の首都は?一語で答えてください。", instructions: "簡潔に答えてください。", imageJPEG: nil) { _ in }
        print("RESULT ollama: \(text)")
        XCTAssertTrue(text.contains("東京"))
        if try await !client.supportsImages(model) {
            do { _ = try await client.ask(model: model, question: "?", instructions: nil, imageJPEG: Data([1])) { _ in }; XCTFail() } catch { XCTAssertTrue("\(error)".contains("画像")) }
        }
    }

    @MainActor func testGlassesStreamReconnects() async throws {
        let port = try env("SG_GLASSES_PORT")
        let hub = MediaHub()
        let link = GlassesLink(hub: hub)
        var s = SettingsData()
        s.glassesHost = "127.0.0.1"
        s.glassesVideoPort = Int(port)!
        link.connect(s)
        XCTAssertNotEqual(link.state, .connected)
        for _ in 0..<50 where link.state != .connected { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(link.state, .connected)
        XCTAssertNotNil(hub.latest)
        link.disconnect()
    }

    @MainActor func testGlassesAudioAndRecording() async throws {
        var s = SettingsData()
        s.glassesHost = "127.0.0.1"
        s.glassesVideoPort = Int(try env("SG_GLASSES_PORT"))!
        s.glassesAudioPort = s.glassesVideoPort + 1
        s.glassesControlPort = s.glassesVideoPort - 1
        let hub = MediaHub(), link = GlassesLink(hub: hub)
        nonisolated(unsafe) var count = 0
        hub.onAudio = { count += $0.count }
        link.connect(s)
        for _ in 0..<50 where link.state != .connected { try await Task.sleep(for: .milliseconds(100)) }
        try await link.startAudio(s)
        let pixel = try XCTUnwrap(hub.latest)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try MediaRecorder(url: url, videoSize: CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel)), includeAudio: true)
        r.onFailure = { print("RESULT recorder failure", $0 as NSError, ($0 as NSError).userInfo) }
        hub.recorder = r
        try await Task.sleep(for: .seconds(16))
        hub.recorder = nil
        _ = try await r.finish()
        let tracks = try await AVURLAsset(url: url).load(.tracks)
        for t in tracks { print("RESULT track", t.mediaType.rawValue, try await t.load(.timeRange).duration.seconds) }
        XCTAssertEqual(tracks.count, 2)
        XCTAssertGreaterThan(count, 16000 * 13)
        link.disconnect()
    }

    /// 実際に短い音声が鳴る。
    @MainActor func testSpeechOutputPlaysToEnd() async throws {
        _ = try env("SG_SPEAK")
        let speech = SpeechOutput()
        for (text, language) in [("確認です", "ja"), ("Test", "en")] {
            let start = Date()
            try speech.speak(text, language: language, settings: SettingsData())
            XCTAssertTrue(speech.isSpeaking)
            for _ in 0..<150 where speech.isSpeaking { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertFalse(speech.isSpeaking)
            print("RESULT speech \(language): \(Date().timeIntervalSince(start))秒")
        }
        try speech.speak("停止できることを確認するための長い文章です。", language: "ja", settings: SettingsData())
        try await Task.sleep(for: .milliseconds(300))
        speech.stop()
        XCTAssertFalse(speech.isSpeaking)
    }

    /// 実機。トークンなしで、アプリの通信制限を通って401が返ることを確かめる。
    func testRealGlassesReachable() async throws {
        let host = try env("SG_REAL_GLASSES")
        for _ in 0..<5 {
            let resolved = await GlassesLink.resolve(host)
            let address = try XCTUnwrap(resolved)
            let start = Date()
            let made = await GlassesLink.request(host: address, port: 80, path: "/sync?rec=0", token: "")
            let request = try XCTUnwrap(made)
            let (_, response) = try await URLSession.shared.data(for: request)
            print("RESULT real", (response as? HTTPURLResponse)?.statusCode ?? 0, Date().timeIntervalSince(start))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
        }
    }
}
