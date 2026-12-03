import AVFoundation
import Security
import XCTest
@testable import SmartGlasses

final class UnitTests: XCTestCase {
    func testSettingsKeepValidFieldsFromOldOrBrokenData() {
        let json = #"{"sourceLanguage":"fr","aiProvider":"nazo","unknown":1}"#
        let s = SettingsData.decode(Data(json.utf8))
        XCTAssertEqual(s.sourceLanguage, "fr")
        XCTAssertEqual(s.aiProvider, .none)
        XCTAssertEqual(s.targetLanguage, "ja")
    }

    func testSettingsRepairEmptyHostAndTemporaryMicrophone() {
        let s = SettingsData.decode(Data(#"{"glassesHost":"","microphoneID":"CADefaultDeviceAggregate-1-0"}"#.utf8))
        XCTAssertEqual(s.glassesHost, "smartglasses.local")
        XCTAssertEqual(s.microphoneID, "")
    }

    func testResolveReturnsIPv4() async {
        let local = await GlassesLink.resolve("localhost")
        XCTAssertEqual(local, "127.0.0.1")
        let empty = await GlassesLink.resolve(" ")
        XCTAssertNil(empty)
    }

    func testLocalNetworkDenialIsExplained() {
        let blocked = NSError(domain: NSURLErrorDomain, code: -1009, userInfo: ["_NSURLErrorNWPathKey": "unsatisfied (Local network prohibited)"])
        XCTAssertEqual(AppError.wrap(blocked, title: "x").recovery, .localNetworkPrivacy)
        let offline = NSError(domain: NSURLErrorDomain, code: -1009)
        XCTAssertEqual(AppError.wrap(offline, title: "x").recovery, .none)
    }

    func testShortcutConflicts() {
        let all: [AppAction: Shortcut] = [.photo: Shortcut(key: "p"), .video: Shortcut(key: "r")]
        XCTAssertNil(Shortcut.problem(Shortcut(key: "x"), for: .photo, in: all))
        XCTAssertNotNil(Shortcut.problem(Shortcut(key: "r"), for: .photo, in: all))
        XCTAssertNotNil(Shortcut.problem(Shortcut(key: "q", control: false), for: .photo, in: all))
        XCTAssertNotNil(Shortcut.problem(Shortcut(key: "x", command: false, control: false), for: .photo, in: all))
        XCTAssertNotNil(Shortcut.problem(Shortcut(key: "あ"), for: .photo, in: all))
    }

    func testDefaultShortcutsDoNotConflict() {
        let defaults = SettingsData().shortcuts
        let all = Dictionary(uniqueKeysWithValues: AppAction.allCases.map { ($0, defaults[$0.rawValue]!) })
        for (action, s) in all { XCTAssertNil(Shortcut.problem(s, for: action, in: all), s.display) }
    }

    func testSegmenterSplitsOnSilence() {
        var s = SpeechSegmenter()
        let tone = (0..<1600).map { Float(sin(Double($0) * 0.2)) * 0.2 }, quiet = [Float](repeating: 0, count: 1600)
        var out: [[Float]] = []
        for _ in 0..<10 { if let x = s.push(quiet) { out.append(x) } }
        XCTAssertTrue(out.isEmpty)
        for _ in 0..<10 { if let x = s.push(tone) { out.append(x) } }
        for _ in 0..<10 { if let x = s.push(quiet) { out.append(x) } }
        XCTAssertEqual(out.count, 1)
        XCTAssertGreaterThan(out[0].count, 16000)
        XCTAssertNil(s.flush())
    }

    func testNotificationGateSuppressesRepeats() {
        var g = NotificationGate()
        let t = Date()
        XCTAssertEqual(g.select(["person", "car"], interval: 10, scope: .all, now: t), ["car", "person"])
        XCTAssertEqual(g.select(["person"], interval: 10, scope: .all, now: t + 5), [])
        XCTAssertEqual(g.select(["person"], interval: 10, scope: .all, now: t + 11), ["person"])
        XCTAssertEqual(g.select(["dog", "bus"], interval: 10, scope: .vehicles, now: t), ["bus"])
    }

    func testModelListFormats() {
        let plan = #"{"models":[{"slug":"a","display_name":"A","visibility":"list"},{"slug":"b","visibility":"hide"}]}"#
        XCTAssertEqual(ResponsesClient.parseModels(Data(plan.utf8)), [AIModel(id: "a", name: "A")])
        XCTAssertEqual(ResponsesClient.parseModels(Data(#"{"data":[{"id":"z"},{"id":"y"}]}"#.utf8)).map(\.id), ["y", "z"])
    }

    func testUsageLimitPointsToUsagePage() {
        let body = #"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"x"}}"#
        XCTAssertEqual(ResponsesClient.error(status: 429, data: Data(body.utf8), chatGPT: true).recovery, .chatGPTUsage)
    }

    func testRequestBodyMeetsPlanRules() {
        let body = ResponsesClient.body(model: "m", question: "q", instructions: "i", imageJPEG: Data([1]))
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(Set(body.keys), ["model", "input", "store", "stream", "instructions"])
    }

    func testResponsesStream() async throws {
        let client = stub(200, """
        data: {"type":"response.output_text.delta","delta":"こん"}

        data: {"type":"response.output_text.delta","delta":"にちは"}

        data: {"type":"response.completed","response":{}}

        """)
        let text = try await client.ask(model: "m", question: "q", instructions: nil, imageJPEG: nil) { _ in }
        XCTAssertEqual(text, "こんにちは")
    }

    func testResponsesStreamWithoutCompletionFails() async {
        let client = stub(200, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"途中\"}\n\n")
        do { _ = try await client.ask(model: "m", question: "q", instructions: nil, imageJPEG: nil) { _ in }; XCTFail("完了扱いにしてはいけない") }
        catch { XCTAssertTrue(error is AppError) }
    }

    func testOAuthCallbackParsing() {
        let q = LoopbackListener.parse("GET /auth/callback?code=a%2Bb&scope=openid+email&state=s HTTP/1.1\r\n\r\n")
        XCTAssertEqual(q?["code"], "a+b")
        XCTAssertEqual(q?["scope"], "openid email")
        XCTAssertNil(LoopbackListener.parse("GET /favicon.ico HTTP/1.1\r\n\r\n"))
    }

    func testLoopbackListenerReceivesRedirect() async throws {
        let l = LoopbackListener()
        let port = try await l.start()
        async let result = l.result()
        let (_, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/auth/callback?state=x&code=y")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let q = try await result
        XCTAssertEqual(q, ["state": "x", "code": "y"])
        l.stop()
    }

    func testIDTokenVerification() throws {
        let key = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
        let der = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        // PKCS#1: SEQUENCE(4) INTEGER(4) 00 n(256) INTEGER(2) e(3)
        let n = der.subdata(in: 9..<265), e = der.suffix(3)
        let jwks = try JSONSerialization.data(withJSONObject: ["keys": [["kid": "k", "kty": "RSA", "n": n.base64URL, "e": Data(e).base64URL]]])
        func token(_ claims: [String: Any]) throws -> String {
            let head = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": "k"]).base64URL
            let body = try JSONSerialization.data(withJSONObject: claims).base64URL
            let sig = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(head).\(body)".utf8) as CFData, nil)! as Data
            return "\(head).\(body).\(sig.base64URL)"
        }
        let good: [String: Any] = ["iss": "https://auth.openai.com", "aud": "c", "nonce": "n", "sub": "u", "exp": Date().timeIntervalSince1970 + 60, "email": "a@example.com"]
        XCTAssertEqual(try IDToken.verify(token(good), audience: "c", nonce: "n", jwks: jwks).subject, "u")
        for (k, v) in ["iss": "https://evil.example", "aud": "x", "nonce": "x"] { XCTAssertThrowsError(try IDToken.verify(token(good.merging([k: v]) { $1 }), audience: "c", nonce: "n", jwks: jwks)) }
        XCTAssertThrowsError(try IDToken.verify(token(good.merging(["exp": 1.0]) { $1 }), audience: "c", nonce: "n", jwks: jwks))
        var forged = try token(good).split(separator: ".").map(String.init)
        forged[1] = try JSONSerialization.data(withJSONObject: good.merging(["sub": "other"]) { $1 }).base64URL
        XCTAssertThrowsError(try IDToken.verify(forged.joined(separator: "."), audience: "c", nonce: "n", jwks: jwks))
    }

    @MainActor func testLiveEventAndPCM() throws {
        let e = GPTLive.startEvent(SettingsData())
        XCTAssertTrue(JSONSerialization.isValidJSONObject(e))
        let pcm = LiveAudioSender.pcm([0, 1, -1])
        XCTAssertEqual(pcm.count, 6)
        let b = try XCTUnwrap(GPTLive.buffer(pcm))
        XCTAssertEqual(b.floatChannelData![0][1], 1, accuracy: 0.001)
    }

    @MainActor func testHistoryPersistsAndKeepsBrokenFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("h.json")
        HistoryStore(file: file).add(HistoryEntry(kind: .ai, input: "q", output: "a", provider: "p"))
        XCTAssertEqual(HistoryStore(file: file).entries.first?.output, "a")
        try Data("broken".utf8).write(to: file)
        XCTAssertTrue(HistoryStore(file: file).entries.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("broken") }.count, 1)
    }

    func testRecorderWritesVideoWithAudio() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try MediaRecorder(url: url, videoSize: CGSize(width: 640, height: 480), includeAudio: true)
        var pixel: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel)
        var timeline = PCMTimeline()
        for _ in 0..<40 {
            r.append(pixel: pixel!, time: CMClockGetTime(CMClockGetHostTimeClock()))
            r.append(audio: timeline.sample(Data(repeating: 3, count: 1280))!)
            try await Task.sleep(for: .milliseconds(40))
        }
        _ = try await r.finish()
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        XCTAssertEqual(Set(tracks.map(\.mediaType)), [.video, .audio])
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 1.6, accuracy: 0.5)
    }

    /// まとめて届いたWi-Fi映像(時刻がほぼ同じフレーム)でも保存できること。
    func testRecorderSurvivesBurstFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let r = try MediaRecorder(url: url, videoSize: CGSize(width: 320, height: 240), includeAudio: false)
        var pixel: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel)
        for i in 0..<180 {
            for k in 0..<2 { r.append(pixel: pixel!, time: CMTime(seconds: Double(i) / 15 + Double(k) * 0.0003, preferredTimescale: 1_000_000)) }
            try await Task.sleep(for: .milliseconds(5))
        }
        _ = try await r.finish()
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(duration, 12, accuracy: 0.3)
    }

    func testRecorderWithoutInputReportsError() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let r = try MediaRecorder(url: url, videoSize: nil, includeAudio: true)
        do { _ = try await r.finish(); XCTFail() } catch { XCTAssertTrue(error is AppError) }
    }

    private func stub(_ status: Int, _ body: String) -> ResponsesClient {
        StubProtocol.response = (status, Data(body.utf8))
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return ResponsesClient(baseURL: "https://example.invalid/v1", token: "t", isChatGPTPlan: false, session: URLSession(configuration: c))
    }
}

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var response = (200, Data())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.response.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.response.1)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
