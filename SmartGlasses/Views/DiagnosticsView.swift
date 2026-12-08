import SwiftUI

struct DiagnosticsView: View {
    enum Check: String, CaseIterable, Identifiable {
        case camera, microphone, output, glasses, stream, storage, ai
        var id: String { rawValue }
        var label: String {
            switch self {
            case .camera: "カメラ映像"
            case .microphone: "マイク"
            case .output: "イヤホン・スピーカー"
            case .glasses: "スマートグラス"
            case .stream: "Wi-Fi映像"
            case .storage: "保存先"
            case .ai: "AIサービス"
            }
        }
        var icon: String {
            switch self {
            case .camera: "video"
            case .microphone: "mic"
            case .output: "speaker.wave.2"
            case .glasses: "eyeglasses"
            case .stream: "wifi"
            case .storage: "externaldrive"
            case .ai: "sparkles"
            }
        }
    }
    enum Outcome { case running, passed(String), failed(String), ask(String), unknown(String) }

    @Environment(AppModel.self) private var model
    @State private var results: [Check: Outcome] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Check.allCases) { check in
                    Card {
                        HStack(alignment: .center, spacing: 14) {
                            let (icon, color) = statusIcon(check)
                            Image(systemName: icon).font(.title3).foregroundStyle(color).frame(width: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(check.label).font(.headline)
                                detail(check)
                            }
                            Spacer()
                            Button("テスト") { Task { await run(check) } }.disabled(isRunning(check)).accessibilityLabel("\(check.label)をテスト")
                        }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("接続テスト")
        .navigationSubtitle("項目ごとに実際の動作を確認します")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("すべてテスト", systemImage: "play.fill") { Task { await runAll() } }
                    .labelStyle(.titleAndIcon)
                    .disabled(Check.allCases.contains(where: isRunning))
                    .help("音声出力以外の項目を順に確認します")
            }
        }
    }

    /// 音声出力は人の確認が要るため除く。
    private func runAll() async {
        for check in Check.allCases where check != .output { await run(check) }
    }

    private func statusIcon(_ check: Check) -> (String, Color) {
        switch results[check] {
        case nil: (check.icon, .secondary)
        case .running: (check.icon, .accentColor)
        case .passed: ("checkmark.circle.fill", .green)
        case .failed: ("xmark.circle.fill", .red)
        case .unknown, .ask: ("questionmark.circle.fill", .orange)
        }
    }

    private func isRunning(_ c: Check) -> Bool { if case .running = results[c] { true } else { false } }

    @ViewBuilder private func detail(_ check: Check) -> some View {
        switch results[check] {
        case nil: Text("未実行").foregroundStyle(.secondary)
        case .running:
            HStack { ProgressView().controlSize(.small); Text(check == .microphone ? "3秒間、マイクに向かって話してください" : "確認しています…") }
            if check == .microphone { LevelMeter(level: model.level).frame(width: 200) }
        case .passed(let t): Label(t, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let t): Label(t, systemImage: "xmark.circle.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        case .unknown(let t): Label(t, systemImage: "questionmark.circle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        case .ask(let t):
            HStack {
                Text(t)
                Button("聞こえた") { results[check] = .passed("音が出ることを確認しました") }
                Button("聞こえない") { results[check] = .failed("設定の音声出力先、Macの音量、イヤホンの接続を確認してください。") }
            }
        }
    }

    private func run(_ check: Check) async {
        results[check] = .running
        do { results[check] = try await perform(check) } catch {
            let e = AppError.wrap(error, title: "確認できません")
            results[check] = .failed("\(e.title)。\(e.advice)")
        }
    }

    private func glassesAddress(_ s: SettingsData) async throws -> String {
        guard !s.glassesHost.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        guard let address = await GlassesLink.resolve(s.glassesHost) else { throw GlassesLink.notFound(s.glassesHost) }
        return address
    }

    private func perform(_ check: Check) async throws -> Outcome {
        let s = model.settings.data
        switch check {
        case .camera:
            if s.videoSource == .mac, model.mac.activeCamera == nil { try await model.mac.startCamera(id: s.cameraID) }
            for _ in 0..<30 {
                if let at = model.hub.lastFrameAt, Date().timeIntervalSince(at) < 1, let p = model.hub.latest {
                    return .passed("\(model.sourceName)から映像を取得しています(\(CVPixelBufferGetWidth(p))×\(CVPixelBufferGetHeight(p)))")
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            return .failed("映像が届いていません。カメラの使用許可、レンズのカバー、ほかのアプリの使用状況を確認してください。")
        case .microphone:
            try await model.acquireMicrophone("test")
            defer { model.releaseMicrophone("test") }
            var peak: Float = 0
            for _ in 0..<30 { try await Task.sleep(for: .milliseconds(100)); peak = max(peak, model.level) }
            return peak > 0.3 ? .passed("\(model.microphoneName)で音を取得しました(最大 \(Int(peak * 100))%)")
                : .failed("音が小さいか、届いていません。マイクの選択と、システム設定 > サウンド の入力音量を確認してください。")
        case .output:
            try model.speech.playTone(deviceUID: s.outputDeviceUID)
            return .ask("テスト音は聞こえましたか?")
        case .glasses:
            guard let r = GlassesLink.request(host: try await glassesAddress(s), port: s.glassesControlPort, path: "/sync?rec=\(s.glassesLampSync && model.isRecording ? 1 : 0)", token: GlassesLink.token) else { return .unknown("接続先が未設定です。設定 > スマートグラス で入力してください。") }
            let (data, response) = try await URLSession.shared.data(for: r)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { return .failed("接続トークンが一致しません。設定 > スマートグラス を確認してください。") }
            guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failed("応答の形式が異なります(HTTP \(status))。ファームウェアと接続先を確認してください。") }
            return .passed("応答がありました" + ((json["rssi"] as? Int).map { "(Wi-Fi \($0) dBm)" } ?? ""))
        case .stream:
            if model.glasses.state == .connected { return .passed("グラスの映像を受信中です") }
            guard let r = GlassesLink.request(host: try await glassesAddress(s), port: s.glassesVideoPort, path: "/stream", token: GlassesLink.token) else { return .unknown("接続先が未設定です。設定 > スマートグラス で入力してください。") }
            let reader = MJPEGReader()
            for try await jpeg in reader.frames(r) {
                if let p = JPEGFrame.decode(jpeg) { return .passed("映像を取得しました(\(CVPixelBufferGetWidth(p))×\(CVPixelBufferGetHeight(p)))") }
            }
            return .failed("映像を取得できません。グラスの電源とカメラの接続を確認してください。")
        case .storage:
            try model.store.checkWritable()
            let free = model.store.freeSpace().map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "不明"
            return .passed("書き込みできます(空き \(free))")
        case .ai:
            guard s.aiProvider != .none else { return .unknown("AI接続先が未選択です。設定 > AI で選んでください。") }
            let models = try await model.models(s.aiProvider)
            if models.isEmpty { return .failed("利用できるモデルがありません。設定 > AI の案内を確認してください。") }
            return .passed("\(s.aiProvider.label)に接続し、\(models.count)個のモデルを確認しました")
        }
    }
}
