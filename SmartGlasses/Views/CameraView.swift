import SwiftUI

struct CameraView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = false

    var body: some View {
        GeometryReader { g in
            if expanded {
                video.padding(12)
            } else {
                VStack(spacing: 12) {
                    video.frame(height: videoHeight(g.size))
                    primaryControls
                    toolRow
                    statusLine
                    results(wide: g.size.width > 480)
                }
                .padding(20)
            }
        }
        .navigationTitle("カメラ")
        .navigationSubtitle(model.sourceName + (model.videoReady ? " ・ ライブ" : ""))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ConnectionBadge()
                sourceMenu
            }
        }
    }

    /// 操作と結果が常に見えるよう、残りの高さから映像の大きさを決める。
    private func videoHeight(_ size: CGSize) -> CGFloat {
        let reserved: CGFloat = 40 + 48 + 32 + 12 * 4 + 190 + (model.microphoneInUse || model.busyText != nil ? 24 : 0)
        return max(180, min((size.width - 40) * 0.66, size.height - reserved))
    }

    private var sourceMenu: some View {
        Menu {
            Section("映像の入力") {
                ForEach(model.mac.cameras) { c in
                    Toggle(c.name, isOn: Binding(get: { model.settings.data.videoSource == .mac && model.mac.activeCamera?.id == c.id },
                                                 set: { _ in model.selectVideo(.mac, camera: c.id) }))
                }
                Toggle("スマートグラス", isOn: Binding(get: { model.settings.data.videoSource == .glasses }, set: { _ in model.selectVideo(.glasses) }))
            }
            Button("映像を再接続") { Task { await model.startVideo() } }
        } label: {
            Label("映像の入力", systemImage: model.settings.data.videoSource == .glasses ? "eyeglasses" : "web.camera")
        }
        .disabled(model.isRecording)
        .help(model.isRecording ? "記録中は切り替えられません" : "映像の入力を切り替える")
    }

    private var video: some View {
        ZStack {
            Color.black
            VideoSurface(layer: model.hub.displayLayer)
            if model.videoReady { DetectionOverlay(detections: model.detections, frame: model.frameSize) } else { placeholder }
        }
        .clipShape(.rect(cornerRadius: 12))
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                if model.recording != nil {
                    badge { Circle().fill(.red).frame(width: 8); Text(model.recording == .video ? "録画中" : "録音中"); ElapsedTime(start: model.recordingStart) }
                } else if model.videoReady {
                    badge { Circle().fill(.green).frame(width: 8); Text("ライブ") }
                }
                if model.isTranslating { badge { Image(systemName: "translate"); Text("会話翻訳中") } }
                if model.settings.data.detectionEnabled, model.videoReady {
                    badge { Image(systemName: "viewfinder"); Text(model.detections.isEmpty ? "認識中" : "\(model.detections.count)件") }
                }
            }
            .padding(12)
        }
        .overlay(alignment: .topTrailing) {
            Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .foregroundStyle(.white).padding(8).background(.black.opacity(0.55), in: .rect(cornerRadius: 8))
            }
            .buttonStyle(.plain).padding(12)
            .help(expanded ? "映像を縮小" : "映像を拡大").accessibilityLabel(expanded ? "映像を縮小" : "映像を拡大")
        }
    }

    private func badge<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6, content: content).font(.callout.weight(.medium)).foregroundStyle(.white).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.6), in: .capsule)
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "video.slash").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
            if model.settings.data.videoSource == .glasses {
                Text("グラスの映像: " + model.glasses.state.label).font(.headline)
                if case .failed(let reason) = model.glasses.state { Text(reason).foregroundStyle(.white.opacity(0.8)) }
                Button(model.glasses.state == .notConfigured ? "接続先を設定" : "再試行") {
                    if model.glasses.state == .notConfigured { model.section = .settings } else { model.glasses.connect(model.settings.data) }
                }
            } else if model.mac.cameraAccess == .denied || model.mac.cameraAccess == .restricted {
                Text("カメラの使用が許可されていません").font(.headline)
                Text("システム設定 > プライバシーとセキュリティ > カメラ でオンにしてください。").foregroundStyle(.white.opacity(0.8))
                Button("システム設定を開く") { model.recover(AppError(title: "", advice: "", recovery: .cameraPrivacy)) }
            } else if model.mac.cameras.isEmpty {
                Text("カメラが見つかりません").font(.headline)
                Text("カメラを接続してから再試行してください。").foregroundStyle(.white.opacity(0.8))
                Button("再試行") { Task { await model.startVideo() } }
            } else {
                ProgressView().controlSize(.small).tint(.white)
                Text("カメラを準備しています").font(.headline)
            }
        }
        .foregroundStyle(.white).multilineTextAlignment(.center).padding()
    }

    /// よく使う4つの操作。A案に合わせ、録画を最も目立たせる。
    private var primaryControls: some View {
        HStack(spacing: 10) {
            ActionButton(title: "写真", icon: "camera") { model.takePhoto() }
                .disabled(!model.videoReady)
                .help(shortcutHelp(.photo, "写真を撮る"))
            Group {
                if model.recording == .video {
                    ActionButton(title: "録画を停止", icon: "stop.fill", style: .prominent, tint: .red) { model.perform(.video) }
                } else {
                    ActionButton(title: "録画", icon: "record.circle", style: .tinted, tint: .red) { model.perform(.video) }
                }
            }
            .disabled(model.recordingBusy || model.recording == .audio || (!model.videoReady && model.recording == nil))
            .help(shortcutHelp(.video, model.recording == .video ? "録画を停止" : "録画を開始"))
            .frame(maxWidth: .infinity)
            CircleButton(icon: model.recording == .audio ? "stop.fill" : "mic.fill", active: model.recording == .audio, tint: .red) { model.perform(.audio) }
                .disabled(model.recordingBusy || model.recording == .video)
                .help(shortcutHelp(.audio, model.recording == .audio ? "録音を停止" : "録音を開始"))
                .accessibilityLabel(model.recording == .audio ? "録音を停止" : "録音")
            ActionButton(title: model.isTranslating ? "翻訳を停止" : "会話翻訳", icon: "translate", style: model.isTranslating ? .prominent : .plain) { model.perform(.translate) }
                .help(shortcutHelp(.translate, model.isTranslating ? "会話翻訳を停止" : "会話翻訳を開始"))
        }
    }

    private var toolRow: some View {
        HStack(spacing: 8) {
            ToolButton(title: "文字翻訳", icon: "text.viewfinder") { model.translateText() }
                .disabled(!model.videoReady || model.busyText != nil)
                .help("写っている文字を読み取って翻訳する")
            ToolButton(title: "物体認識", icon: "viewfinder", active: model.settings.data.detectionEnabled) { model.toggleDetection() }
                .help(model.settings.data.detectionEnabled ? "物体認識を止める" : "人や車などを映像の上に表示する")
            ToolButton(title: "AIに質問", icon: "sparkles") { model.sheet = .ask }
                .help(shortcutHelp(.ask, "写真についてAIに質問する"))
            ToolButton(title: "GPT-Live", icon: "waveform.circle") { model.sheet = .live }
                .help("AIと音声で会話する(API料金がかかります)")
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var statusLine: some View {
        if model.microphoneInUse || model.busyText != nil {
            HStack(spacing: 10) {
                if model.microphoneInUse {
                    Label(model.microphoneName, systemImage: "mic").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    LevelMeter(level: model.level).frame(maxWidth: 220)
                }
                if let busy = model.busyText {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 24)
        }
    }

    @ViewBuilder private func results(wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
            ResultCard(kind: .source, text: model.transcript, live: model.isTranslating || model.isLiveTranscribing)
            ResultCard(kind: .translation, text: model.translation, live: model.isTranslating)
        }
        .frame(maxHeight: .infinity)
    }

    private func shortcutHelp(_ action: AppAction, _ text: String) -> String {
        "\(text)(\(model.settings.shortcut(for: action).display))"
    }
}

/// タイトルバーに出す接続状態。
struct ConnectionBadge: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 10) {
            if model.settings.data.videoSource == .glasses {
                let ok = model.glasses.state == .connected
                Label(model.glasses.state.label, systemImage: "eyeglasses").foregroundStyle(ok ? .green : .orange)
                if let rssi = model.glasses.signal {
                    Label("\(rssi) dBm", systemImage: rssi > -70 ? "wifi" : "wifi.exclamationmark")
                        .foregroundStyle(rssi > -75 ? Color.secondary : Color.orange)
                        .help(rssi > -75 ? "Wi-Fiの電波" : "Wi-Fiの電波が弱めです。アンテナと距離を確認してください")
                }
                if let battery = model.glasses.battery { Label("\(battery)%", systemImage: "battery.50percent").foregroundStyle(.secondary) }
            } else {
                Label(model.videoReady ? "接続済み" : "未接続", systemImage: "web.camera").foregroundStyle(model.videoReady ? .green : .orange)
            }
        }
        .labelStyle(.titleAndIcon)
        .font(.callout)
        .monospacedDigit()
        .padding(.horizontal, 6)
    }
}

struct ResultCard: View {
    enum Kind { case source, translation }
    @Environment(AppModel.self) private var model
    let kind: Kind
    let text: String
    let live: Bool

    private var language: String { kind == .source ? model.settings.data.sourceLanguage : model.settings.data.targetLanguage }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label(kind == .source ? "原文" : "翻訳", systemImage: kind == .source ? "doc.text" : "translate").font(.headline)
                    if kind == .translation { LanguageMenu() } else { Text(AppLanguage.name(language)).font(.callout).foregroundStyle(.secondary) }
                    if live { Pill(text: "ライブ", color: .green) }
                    Spacer(minLength: 4)
                    Group {
                        Button { model.copy(text) } label: { Image(systemName: "doc.on.doc") }
                            .help("コピー").accessibilityLabel(kind == .source ? "原文をコピー" : "翻訳をコピー")
                        SpeakButton(text: text, language: language)
                    }
                    .buttonStyle(.borderless).disabled(text.isEmpty)
                }
                if text.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: kind == .source ? "waveform" : "character.bubble").font(.title2)
                        Text(kind == .source ? "会話翻訳・録音・文字翻訳で\n読み取った文章が表示されます" : "翻訳した文章が表示されます")
                            .multilineTextAlignment(.center)
                    }
                    .font(.callout).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(lines.indices, id: \.self) { i in
                                // 最新の1文を強調し、前の文は薄くする。
                                Text(lines[i])
                                    .font(i == lines.count - 1 ? .title3 : .body)
                                    .foregroundStyle(i == lines.count - 1 ? .primary : .secondary)
                            }
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.top, for: .initialOffset)
                    .defaultScrollAnchor(.bottom, for: .sizeChanges)
                }
                if kind == .translation, model.settings.data.sourceLanguage == model.settings.data.targetLanguage {
                    Label("翻訳元と翻訳先が同じです", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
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
