import SwiftUI

struct CameraView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = false

    var body: some View {
        GeometryReader { g in
            if expanded { video.padding(12) } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        video.frame(height: max(220, min((g.size.width - 48) * 9 / 16, g.size.height - 400)))
                        controls
                        results(wide: g.size.width > 620)
                        quickAccess
                    }
                    .padding(24)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 12) {
                    Text("カメラ").font(.title.bold())
                    if model.settings.data.videoSource == .glasses {
                        Pill(text: model.glasses.state.label, icon: "eyeglasses", color: model.glasses.state == .connected ? .green : .orange)
                    } else {
                        Pill(text: model.videoReady ? "接続済み" : "未接続", icon: "web.camera", color: model.videoReady ? .green : .orange)
                    }
                }
                Text(model.sourceName + (model.videoReady ? " ・ ライブ" : "")).foregroundStyle(.secondary)
            }
            Spacer()
            if let rssi = model.glasses.signal { Label("\(rssi) dBm", systemImage: "wifi").foregroundStyle(.secondary) }
            if let battery = model.glasses.battery { Label("\(battery)%", systemImage: "battery.50percent").foregroundStyle(.secondary) }
            Menu {
                Section("映像の入力") {
                    ForEach(model.mac.cameras) { c in
                        Button { model.selectVideo(.mac, camera: c.id) } label: {
                            if model.settings.data.videoSource == .mac, model.mac.activeCamera?.id == c.id { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                        }
                    }
                    Button { model.selectVideo(.glasses) } label: {
                        if model.settings.data.videoSource == .glasses { Label("スマートグラス", systemImage: "checkmark") } else { Text("スマートグラス") }
                    }
                }
                Button("映像を再接続") { Task { await model.startVideo() } }
            } label: { Image(systemName: "ellipsis") }
            .menuIndicator(.hidden).fixedSize().disabled(model.isRecording)
            .help("カメラを切り替える").accessibilityLabel("カメラの切り替え")
        }
    }

    private var video: some View {
        ZStack {
            Color.black
            VideoSurface(layer: model.hub.displayLayer)
            if model.videoReady { DetectionOverlay(detections: model.detections, frame: model.frameSize) } else { placeholder }
        }
        .clipShape(.rect(cornerRadius: 12))
        .overlay(alignment: .topLeading) {
            HStack {
                if model.recording != nil {
                    badge { Circle().fill(.red).frame(width: 9); Text(model.recording == .video ? "録画中" : "録音中"); ElapsedTime(start: model.recordingStart) }
                } else if model.videoReady {
                    badge { Circle().fill(.green).frame(width: 9); Text("ライブ") }
                }
                if model.isTranslating { badge { Image(systemName: "translate"); Text("会話翻訳中") } }
            }
            .padding(12)
        }
        .overlay(alignment: .topTrailing) {
            Button { expanded.toggle() } label: {
                Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .foregroundStyle(.white).padding(8).background(.black.opacity(0.55), in: .rect(cornerRadius: 8))
            }
            .buttonStyle(.plain).padding(12).accessibilityLabel(expanded ? "映像を縮小" : "映像を拡大")
        }
    }

    private func badge<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6, content: content).font(.callout).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6).background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "video.slash").font(.largeTitle)
            if model.settings.data.videoSource == .glasses {
                Text("グラスの映像: " + model.glasses.state.label).font(.headline)
                if case .failed(let reason) = model.glasses.state { Text(reason) }
                Button(model.glasses.state == .notConfigured ? "接続先を設定" : "再試行") {
                    if model.glasses.state == .notConfigured { model.section = .settings } else { model.glasses.connect(model.settings.data) }
                }
            } else if model.mac.cameraAccess == .denied || model.mac.cameraAccess == .restricted {
                Text("カメラの使用が許可されていません").font(.headline)
                Text("システム設定 > プライバシーとセキュリティ > カメラ でオンにしてください。")
                Button("システム設定を開く") { model.recover(AppError(title: "", advice: "", recovery: .cameraPrivacy)) }
            } else if model.mac.cameras.isEmpty {
                Text("カメラが見つかりません").font(.headline)
                Text("カメラを接続してから再試行してください。")
                Button("再試行") { Task { await model.startVideo() } }
            } else {
                Text("カメラを準備しています").font(.headline)
                Button("再試行") { Task { await model.startVideo() } }
            }
        }
        .foregroundStyle(.white).multilineTextAlignment(.center).padding()
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ActionButton(title: "写真", icon: "camera") { model.takePhoto() }.disabled(!model.videoReady)
                ActionButton(title: model.recording == .video ? "録画を停止" : "録画", icon: model.recording == .video ? "stop.fill" : "record.circle", active: true, tint: .red) { model.perform(.video) }
                    .disabled(model.recordingBusy || model.recording == .audio || (!model.videoReady && model.recording == nil))
                ActionButton(title: model.recording == .audio ? "録音を停止" : "録音", icon: model.recording == .audio ? "stop.fill" : "mic", active: model.recording == .audio, tint: .red) { model.perform(.audio) }
                    .disabled(model.recordingBusy || model.recording == .video)
                ActionButton(title: model.isTranslating ? "翻訳を停止" : "会話翻訳", icon: "translate", active: model.isTranslating) { model.perform(.translate) }
            }
            HStack(spacing: 10) {
                ActionButton(title: "文字翻訳", icon: "text.viewfinder") { model.translateText() }.disabled(!model.videoReady || model.busyText != nil)
                ActionButton(title: "物体認識", icon: "viewfinder", active: model.settings.data.detectionEnabled) { model.toggleDetection() }
                ActionButton(title: "AIに質問", icon: "sparkles") { model.sheet = .ask }
                ActionButton(title: "GPT-Live", icon: "waveform.circle") { model.sheet = .live }
            }
            if model.microphoneInUse { LevelMeter(level: model.level) }
            if let busy = model.busyText { HStack { ProgressView().controlSize(.small); Text(busy).foregroundStyle(.secondary); Spacer() } }
        }
    }

    @ViewBuilder private func results(wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 14)) : AnyLayout(VStackLayout(spacing: 14))
        layout {
            ResultCard(title: "文字起こし", icon: "doc.text", text: model.transcript, language: model.settings.data.sourceLanguage,
                       placeholder: "会話翻訳・録音・文字翻訳の原文がここに表示されます", live: model.isTranslating || model.isLiveTranscribing)
            ResultCard(title: "翻訳", icon: "translate", text: model.translation, language: model.settings.data.targetLanguage,
                       placeholder: "翻訳結果がここに表示されます", live: model.isTranslating)
        }
        LanguageBar()
    }

    private var quickAccess: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("クイックアクセス").font(.headline)
            HStack(spacing: 10) {
                ForEach([AppSection.library, .history, .diagnostics, .settings]) { s in
                    ActionButton(title: s.label, icon: s.icon) { model.section = s }
                }
            }
        }
    }
}

struct ResultCard: View {
    @Environment(AppModel.self) private var model
    let title: String
    let icon: String
    let text: String
    let language: String
    let placeholder: String
    let live: Bool

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(title, systemImage: icon).font(.headline)
                    Spacer()
                    if live { Pill(text: "ライブ", color: .green) } else { Text(AppLanguage.name(language)).font(.caption).foregroundStyle(.secondary) }
                }
                ScrollView {
                    Text(text.isEmpty ? placeholder : text).foregroundStyle(text.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(live ? .bottom : .top)
                .frame(height: 90)
                HStack(spacing: 14) {
                    Spacer()
                    Button { model.copy(text) } label: { Image(systemName: "doc.on.doc") }.help("コピー").accessibilityLabel("\(title)をコピー")
                    SpeakButton(text: text, language: language)
                }
                .buttonStyle(.borderless).disabled(text.isEmpty)
            }
        }
    }
}

struct SpeakButton: View {
    @Environment(AppModel.self) private var model
    let text: String
    let language: String?
    var body: some View {
        Button { if model.speech.isSpeaking { model.speech.stop() } else { model.speak(text, language: language) } } label: {
            Image(systemName: model.speech.isSpeaking ? "stop.circle" : "speaker.wave.2")
        }
        .help(model.speech.isSpeaking ? "読み上げを停止" : "読み上げ")
        .accessibilityLabel(model.speech.isSpeaking ? "読み上げを停止" : "読み上げ")
    }
}

struct AskView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var photo: CGImage?
    @State private var includePhoto = true

    var body: some View {
        let provider = model.settings.data.aiProvider
        VStack(alignment: .leading, spacing: 14) {
            Text("AIに質問").font(.title2.bold())
            if let photo {
                Image(decorative: photo, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 190).clipShape(.rect(cornerRadius: 8))
                    .opacity(includePhoto ? 1 : 0.3)
                HStack {
                    Toggle("この写真も送る", isOn: $includePhoto)
                    Spacer()
                    Button("撮り直す") { capture() }
                }
            } else {
                Text("写真なしで質問します。").foregroundStyle(.secondary)
                if model.videoReady { Button("写真を撮る") { capture() } }
            }
            TextField("質問を入力", text: $question, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder).onSubmit(send)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("送信先: " + provider.destination)
                    if provider == .chatgpt {
                        HStack { Text("ChatGPTプランを使用中"); Link("利用状況を管理", destination: ChatGPTAuth.usageURL) }
                    }
                    if provider != .none { Text("モデル: " + (model.currentModel.isEmpty ? "未選択" : model.currentModel)) }
                }
                .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if model.isAsking { ProgressView().controlSize(.small); Button("中止") { model.cancelAsk() } }
                else { Button("送信", action: send).buttonStyle(.borderedProminent).disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            if !model.answer.isEmpty {
                Card {
                    VStack(alignment: .leading) {
                        ScrollView { Text(model.answer).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(minHeight: 60, maxHeight: 180)
                        HStack(spacing: 14) {
                            Spacer()
                            Button { model.copy(model.answer) } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("回答をコピー")
                            SpeakButton(text: model.answer, language: nil)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            HStack { Spacer(); Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20).frame(width: 520)
        .onAppear { if photo == nil, model.videoReady { capture() } }
        .onDisappear { model.cancelAsk() }
    }

    private func capture() { photo = model.hub.latest.flatMap(ImageTools.cgImage) }
    private func send() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.ask(text, image: includePhoto ? photo : nil)
    }
}

struct LiveView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("GPT-Live 音声会話").font(.title2.bold()); VerifiedTag(key: "live"); Spacer() }
            Text("OpenAI APIの従量課金で動作します。ChatGPTプランの利用枠は使いません。マイクの音声はOpenAIへ送信されます。イヤホンを使うと、回答の声をマイクが拾うのを防げます。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("マイク: \(model.microphoneName) ・ モデル: \(model.settings.data.liveModel)").font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.live.lines) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.isUser ? "あなた" : "GPT-Live").font(.caption).foregroundStyle(.secondary)
                            Text(line.text).textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 240)
            if model.live.phase == .active { LevelMeter(level: model.level) }
            HStack {
                switch model.live.phase {
                case .idle: Button("会話を開始") { confirm = true }.buttonStyle(.borderedProminent)
                case .connecting: ProgressView().controlSize(.small); Text("接続中…"); Button("中止") { model.live.stop() }
                case .active: Button("会話を終了", role: .destructive) { model.live.stop() }
                case .closing: ProgressView().controlSize(.small); Text("終了しています…")
                }
                if model.live.seconds > 0 { Text("利用時間 \(Int(model.live.seconds))秒").foregroundStyle(.secondary) }
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 520)
        .confirmationDialog("API料金が発生します", isPresented: $confirm) {
            Button("料金を了承して開始") { Task { await model.startLive() } }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("gpt-live-1.1 の会話は1分あたり0.05ドルです(2026年12月時点の公表価格)。裏側で使うモデルの料金が別にかかります。最新の料金はOpenAIのサイトで確認してください。")
        }
        .onDisappear { model.live.stop() }
    }
}
