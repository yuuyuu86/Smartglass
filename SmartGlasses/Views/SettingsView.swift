import Speech
import SwiftUI
import Translation

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("入出力", systemImage: "video") { DeviceSettings() }
            Tab("スマートグラス", systemImage: "eyeglasses") { GlassesSettings() }
            Tab("文字起こし", systemImage: "waveform") { TranscriptionSettings() }
            Tab("翻訳・読み上げ", systemImage: "translate") { TranslationSettings() }
            Tab("物体認識", systemImage: "viewfinder") { DetectionSettings() }
            Tab("AI", systemImage: "sparkles") { AISettings() }
            Tab("ショートカット", systemImage: "command") { ShortcutSettings() }
        }
        .formStyle(.grouped)
        .padding(.top, 12)
        .navigationTitle("設定")
    }
}

private struct DeviceSettings: View {
    @Environment(AppModel.self) private var model
    @State private var outputs: [DeviceInfo] = []
    @State private var choosing = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("カメラ") {
                Picker("映像の入力", selection: Binding(get: { settings.data.videoSource }, set: { model.selectVideo($0) })) {
                    ForEach(VideoSourceKind.allCases) { Text($0.label).tag($0) }
                }
                if settings.data.videoSource == .glasses {
                    LabeledContent("グラスの状態") {
                        Text(model.glasses.state.label)
                        Button("再接続") { model.glasses.connect(settings.data) }
                    }
                    Text("接続先とトークンは「スマートグラス」タブで設定します。グラスの映像は、下の「Macのカメラ」には表示されません。").font(.callout).foregroundStyle(.secondary)
                }
                Picker("Macのカメラ", selection: Binding(get: { settings.data.cameraID }, set: { model.selectVideo(.mac, camera: $0) })) {
                    Text("標準のカメラ").tag("")
                    ForEach(model.mac.cameras) { Text($0.name).tag($0.id) }
                    if !settings.data.cameraID.isEmpty, !model.mac.cameras.contains(where: { $0.id == settings.data.cameraID }) { Text("未接続のカメラ").tag(settings.data.cameraID) }
                }
            }
            .disabled(model.isRecording)
            Section("マイク") {
                Picker("マイク", selection: $settings.data.microphoneID) {
                    Text("標準のマイク").tag("")
                    ForEach(model.mac.microphones) { Text($0.name).tag($0.id) }
                    if !settings.data.microphoneID.isEmpty, !model.mac.microphones.contains(where: { $0.id == settings.data.microphoneID }) { Text("未接続のマイク").tag(settings.data.microphoneID) }
                }
                .disabled(settings.data.useGlassesMicrophone)
                Toggle("グラスのマイクを使う", isOn: $settings.data.useGlassesMicrophone)
                if model.microphoneInUse { Text("マイクの使用中は変更できません。").font(.callout).foregroundStyle(.secondary) }
            }
            .disabled(model.microphoneInUse)
            Section("音声出力") {
                Picker("出力先", selection: $settings.data.outputDeviceUID) {
                    Text("macOSの標準" + (AudioOutputDevices.defaultOutputName().map { "(\($0))" } ?? "")).tag("")
                    ForEach(outputs) { Text($0.name).tag($0.id) }
                    if !settings.data.outputDeviceUID.isEmpty, !outputs.contains(where: { $0.id == settings.data.outputDeviceUID }) { Text("未接続の出力先").tag(settings.data.outputDeviceUID) }
                }
                if AudioOutputDevices.isVirtual(uid: settings.data.outputDeviceUID) {
                    Label("この出力先は仮想デバイスです。読み上げやテスト音が、イヤホンやスピーカーから聞こえないことがあります。", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                }
                Button("テスト音を鳴らす") { do { try model.speech.playTone(deviceUID: settings.data.outputDeviceUID) } catch { model.show(error, "音を再生できません") } }
            }
            Section("保存先") {
                LabeledContent("フォルダー") { Text(settings.data.saveFolder).textSelection(.enabled) }
                HStack {
                    Button("変更…") { choosing = true }.disabled(model.isRecording)
                    Button("Finderで開く") { try? model.store.checkWritable(); NSWorkspace.shared.open(model.store.root) }
                }
                Text("変更前に保存したファイルは移動しません。").font(.callout).foregroundStyle(.secondary)
            }
        }
        .onAppear { outputs = AudioOutputDevices.list(); model.mac.refresh() }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            do { try FileStore(root: url).checkWritable(); settings.data.saveFolder = url.path } catch { model.show(error, "この保存先は使用できません") }
        }
    }
}

private struct GlassesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var token = ""
    @State private var loaded = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Text("XIAO ESP32S3 Senseとの通信は暫定仕様です。映像と音声は実機で受信を確認済みです。遅延・画質・音質は検証中です。").foregroundStyle(.secondary)
                TextField("接続先", text: $settings.data.glassesHost, prompt: Text("smartglasses.local または IPアドレス"))
                TextField("映像のポート", value: $settings.data.glassesVideoPort, format: .number.grouping(.never))
                TextField("音声のポート", value: $settings.data.glassesAudioPort, format: .number.grouping(.never))
                TextField("状態同期のポート", value: $settings.data.glassesControlPort, format: .number.grouping(.never))
                SecureField("接続トークン(任意)", text: $token).onChange(of: token) { if loaded { GlassesLink.token = token.trimmingCharacters(in: .whitespacesAndNewlines) } }
                Toggle("切断時に自動で再接続", isOn: $settings.data.glassesAutoReconnect)
                LabeledContent("状態", value: model.glasses.state.label)
                HStack {
                    Button("接続") { model.selectVideo(.glasses) }.disabled(settings.data.glassesHost.isEmpty || model.isRecording)
                    if settings.data.videoSource == .glasses { Button("切断してMacのカメラに戻す") { model.selectVideo(.mac) }.disabled(model.isRecording) }
                }
            } header: { Text("接続") } footer: { Text("通信は暗号化されません。信頼できるWi-Fiで使用してください。") }
            Section {
                Toggle("録画・録音中にグラスのランプを点灯", isOn: $settings.data.glassesLampSync)
                Text("接続が切れ、グラスからの配信もない場合、ランプは5秒後に消えます。").font(.callout).foregroundStyle(.secondary)
            } header: { Text("録画・録音ランプ(実機未検証)") }
            Section {
                ForEach([("single", "1回押す"), ("double", "2回押す"), ("long", "長押し")], id: \.0) { key, label in
                    Picker(label, selection: Binding(get: { settings.data.glassesButtons[key] }, set: { settings.data.glassesButtons[key] = $0 })) {
                        Text("なし").tag(AppAction?.none)
                        ForEach(AppAction.allCases) { Text($0.label).tag(Optional($0)) }
                    }
                }
            } header: { Text("ボタン操作(実機未検証)") }
        }
        .task {
            token = GlassesLink.token
            await Task.yield()
            loaded = true
        }
        .onChange(of: settings.data.glassesHost) { model.glasses.refreshConfiguration(settings.data) }
    }
}

struct DownloadRow: View {
    @Environment(AppModel.self) private var model
    let item: DownloadableModel
    let installed: Bool
    let delete: () -> Void
    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(item.name)
                Text("\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) ・ \(item.note)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let p = model.downloads.progress[item.id] {
                ProgressView(value: p).frame(width: 110)
                Text("\(Int(p * 100))%").monospacedDigit().frame(width: 40)
                Button("中止") { model.downloads.cancel(item.id) }
            } else if installed {
                Label("導入済み", systemImage: "checkmark").foregroundStyle(.green)
                Button("削除", role: .destructive, action: delete)
            } else {
                Button("ダウンロード") { Task { do { try await model.downloads.download(item) } catch { model.show(error, "ダウンロードできません") } } }
            }
        }
    }
}

private struct TranscriptionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var status: AssetInventory.Status?
    @State private var progress: Double?

    var body: some View {
        @Bindable var settings = model.settings
        let language = AppLanguage.find(settings.data.sourceLanguage)
        Form {
            Section("方式") {
                Picker("文字起こし", selection: $settings.data.transcriptionEngine) { ForEach(TranscriptionEngineKind.allCases) { Text($0.label).tag($0) } }
                LanguagePicker(label: "話す言語(翻訳元)", selection: $settings.data.sourceLanguage)
                Toggle("録音しながら文字起こし", isOn: $settings.data.liveTranscribeWhileRecording)
                Text("どちらの方式も、音声はこのMacの中で処理します。").font(.callout).foregroundStyle(.secondary)
            }
            Section("macOSの音声認識: \(language.name)") {
                HStack {
                    switch status {
                    case nil: Text("確認中…")
                    case .installed: Label("導入済み", systemImage: "checkmark").foregroundStyle(.green)
                    case .unsupported: Text("この言語には対応していません。Whisperを使用してください。")
                    default:
                        Text("音声認識データが必要です。")
                        Spacer()
                        if let progress { ProgressView(value: progress).frame(width: 120) } else { Button("導入") { install(language) } }
                    }
                }
            }
            Section("Whisperのモデル") {
                Picker("使用するモデル", selection: $settings.data.whisperModel) {
                    ForEach(DownloadableModel.whisper) { m in Text(m.name + (model.downloads.installed.contains(m.id) ? "" : "(未導入)")).tag(m.id) }
                }
                ForEach(DownloadableModel.whisper) { m in
                    DownloadRow(item: m, installed: model.downloads.installed.contains(m.id)) {
                        Task { await model.transcriber.whisper.unload(); do { try model.downloads.delete(m.id) } catch { model.show(error, "削除できません") } }
                    }
                }
                Text("配布元: Hugging Face(ggerganov/whisper.cpp)。速度と精度はMacとモデルによって変わります。").font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: settings.data.sourceLanguage) { status = nil; status = await model.transcriber.appleStatus(language) }
    }

    private func install(_ language: AppLanguage) {
        progress = 0
        Task {
            do { try await model.transcriber.installApple(language) { p in Task { @MainActor in if progress != nil { progress = p } } } }
            catch { model.show(error, "音声認識データを導入できません") }
            progress = nil
            status = await model.transcriber.appleStatus(language)
        }
    }
}

private struct TranslationSettings: View {
    @Environment(AppModel.self) private var model
    @State private var status: LanguageAvailability.Status?
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        @Bindable var settings = model.settings
        let pair = settings.data.sourceLanguage + ">" + settings.data.targetLanguage
        let target = settings.data.targetLanguage
        Form {
            Section("翻訳") {
                Picker("方式", selection: $settings.data.translationMethod) { ForEach(TranslationMethod.allCases) { Text($0.label).tag($0) } }
                if settings.data.translationMethod == .ai { Text("送信先: " + settings.data.aiProvider.destination).foregroundStyle(.secondary) }
                LanguagePicker(label: "翻訳元", selection: $settings.data.sourceLanguage)
                LanguagePicker(label: "翻訳先", selection: $settings.data.targetLanguage)
                LabeledContent("macOSの翻訳データ") {
                    switch status {
                    case .installed: Label("導入済み", systemImage: "checkmark").foregroundStyle(.green)
                    case .supported: Button("導入…") {
                        let new = TranslationSession.Configuration(source: .init(identifier: settings.data.sourceLanguage), target: .init(identifier: target))
                        if configuration == new { configuration?.invalidate() } else { configuration = new }
                    }
                    case .unsupported: Text("この組み合わせには対応していません")
                    default: Text("確認中…")
                    }
                }
            }
            Section("読み上げ") {
                Toggle("翻訳結果とAIの回答を自動で読み上げる", isOn: $settings.data.speechEnabled)
                let voices = SpeechOutput.voices(for: target)
                Picker("\(AppLanguage.name(target))の音声", selection: Binding(get: { settings.data.voiceIDs[target] ?? "" }, set: { settings.data.voiceIDs[target] = $0.isEmpty ? nil : $0 })) {
                    Text("標準").tag("")
                    ForEach(voices, id: \.identifier) { Text($0.name).tag($0.identifier) }
                }
                Slider(value: $settings.data.speechRate, in: 0.3...0.65) { Text("速度") } minimumValueLabel: { Text("遅い") } maximumValueLabel: { Text("速い") }
                HStack {
                    Button("試聴") { model.speak(target == "ja" ? "読み上げの速度と音声を確認します。" : "1, 2, 3", language: target) }
                    Button("停止") { model.speech.stop() }.disabled(!model.speech.isSpeaking)
                }
            }
        }
        .task(id: pair) { await check() }
        .translationTask(configuration) { session in
            do { try await session.prepareTranslation() } catch { model.show(error, "翻訳データを導入できません") }
            await check()
        }
    }

    private func check() async {
        status = nil
        status = await AppleTranslator.status(model.settings.data.sourceLanguage, model.settings.data.targetLanguage)
    }
}

private struct DetectionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("物体認識") {
                Toggle("物体認識を使う", isOn: Binding(get: { settings.data.detectionEnabled }, set: { if $0 != settings.data.detectionEnabled { model.toggleDetection() } }))
                Picker("認識方式", selection: $settings.data.detector) { ForEach(DetectorKind.allCases) { Text($0.label).tag($0) } }
                Slider(value: $settings.data.detectionConfidence, in: 0.2...0.9) { Text("確信度 \(Int(settings.data.detectionConfidence * 100))%以上") }
            }
            Section("音声通知") {
                Toggle("検出したものを音声で知らせる", isOn: $settings.data.detectionSpeech)
                Picker("知らせる対象", selection: $settings.data.detectionScope) { ForEach(NotifyScope.allCases) { Text($0.label).tag($0) } }
                Picker("同じ対象の通知間隔", selection: $settings.data.detectionInterval) {
                    Text("5秒").tag(5.0); Text("15秒").tag(15.0); Text("30秒").tag(30.0); Text("1分").tag(60.0); Text("5分").tag(300.0)
                }
            }
            Section("YOLO26n") {
                if model.downloads.hasYOLO {
                    HStack { Label("導入済み", systemImage: "checkmark").foregroundStyle(.green); Spacer()
                        Button("削除", role: .destructive) {
                            if settings.data.detector == .yolo { settings.data.detector = .vision }
                            do { try model.downloads.delete("yolo26n.mlmodelc") } catch { model.show(error, "削除できません") }
                        }
                    }
                } else if model.downloads.progress[DownloadableModel.yolo.id] != nil {
                    DownloadRow(item: .yolo, installed: false) {}
                } else {
                    Button("YOLO26nを導入…(2.3MB)") { confirming = true }
                }
                Text("YOLO26nはUltralyticsがAGPL-3.0で公開するモデルです。アプリには同梱していません。モデルを含めて配布・提供する場合は、AGPL-3.0の条件を守るか、商用ライセンスが必要です。").font(.callout).foregroundStyle(.secondary)
                Link("ライセンスを確認", destination: URL(string: "https://www.ultralytics.com/license")!)
            }
            Text("検出漏れや誤りがあります。安全の判断には使用しないでください。").foregroundStyle(.secondary)
        }
        .confirmationDialog("YOLO26nをダウンロードしますか?", isPresented: $confirming) {
            Button("AGPL-3.0を確認してダウンロード") { Task { do { try await model.downloads.download(.yolo) } catch { model.show(error, "YOLO26nを導入できません") } } }
        } message: { Text("配布元: github.com/ultralytics/yolo-ios-app") }
    }
}

private struct AISettings: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var hasKey = AppModel.apiKey != nil
    @State private var models: [AIProviderKind: [AIModel]] = [:]
    @State private var loading: AIProviderKind?
    @State private var welcome = false

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Picker("AI接続先", selection: $settings.data.aiProvider) { ForEach(AIProviderKind.allCases) { Text($0.label).tag($0) } }
                LabeledContent("送信先", value: settings.data.aiProvider.destination)
            } footer: { Text("エラーや利用上限のときも、別の接続先や課金方法へ自動で切り替えることはありません。") }

            Section {
                if model.chatGPT.isConnected {
                    LabeledContent("アカウント", value: model.chatGPT.account?.email ?? "接続済み")
                    LabeledContent("ChatGPTプランの利用", value: model.chatGPT.account?.canUsePlan == true ? "許可済み" : "許可されていません")
                    if model.chatGPT.account?.canUsePlan == true { modelPicker(.chatgpt, $settings.data.chatGPTModel) }
                    else { Button("プランの利用を許可…") { signIn() }.disabled(model.chatGPT.isSigningIn) }
                    HStack {
                        Link("利用状況を管理", destination: ChatGPTAuth.usageURL)
                        Spacer()
                        Button("接続を解除", role: .destructive) { signOut() }
                    }
                } else {
                    Text("対象のAIリクエストに、ChatGPTプランの利用枠またはクレジットを使います。パスワードはブラウザー上のOpenAIの画面で入力し、このアプリには渡りません。").foregroundStyle(.secondary)
                    HStack {
                        Button("ChatGPTで続ける") { signIn() }.buttonStyle(.borderedProminent).disabled(model.chatGPT.isSigningIn)
                        if model.chatGPT.account != nil { Button("別のアカウントで接続") { signIn(new: true) }.disabled(model.chatGPT.isSigningIn) }
                        if model.chatGPT.isSigningIn { ProgressView().controlSize(.small); Text("ブラウザーで続けてください"); Button("中止") { model.chatGPT.cancelSignIn() } }
                    }
                }
            } header: { HStack { Text("ChatGPT"); VerifiedTag(key: "chatgpt") } } footer: {
                Text("文章と画像に対応します(画像は、選んだモデルが受け付ける場合)。音声の送信には対応していません。")
            }

            Section {
                if hasKey {
                    HStack { Label("APIキーを登録済み", systemImage: "key"); Spacer(); Button("削除", role: .destructive) { Keychain.delete("openai-api-key"); hasKey = false } }
                    modelPicker(.openAI, $settings.data.openAIModel)
                } else {
                    SecureField("APIキー", text: $key)
                    Button("キーチェーンに保存") {
                        do { try Keychain.write(Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8), account: "openai-api-key"); key = ""; hasKey = true } catch { model.show(error) }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                TextField("接続先", text: $settings.data.openAIBaseURL)
            } header: { HStack { Text("OpenAI API"); VerifiedTag(key: "openAI") } } footer: {
                Text("APIの料金は、ChatGPTの月額プランとは別に発生します。APIキーは上の接続先へ送られます。")
            }

            Section {
                TextField("接続先", text: $settings.data.localBaseURL)
                modelPicker(.local, $settings.data.localModel)
                Text("モデルがない場合は、ターミナルで ollama pull qwen3-vl:4b のように導入してください。画像への質問には画像対応モデルが必要です。").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Link("Ollamaを入手", destination: URL(string: "https://ollama.com/download")!)
            } header: { HStack { Text("ローカルAI(Ollama)"); VerifiedTag(key: "local") } }

            Section {
                TextField("モデル", text: $settings.data.liveModel)
                TextField("裏側で使うモデル", text: $settings.data.liveBackendModel)
                Picker("声", selection: $settings.data.liveVoice) { Text("Marin(標準)").tag("marin"); Text("Harema(日本語)").tag("harema"); Text("Shida(日本語)").tag("shida") }
                Text(hasKey ? "OpenAI APIのキーを使います。" : "OpenAI APIキーが未設定のため、まだ使用できません。").foregroundStyle(.secondary)
                Button("GPT-Liveを開く") { model.sheet = .live }.disabled(!hasKey)
            } header: { HStack { Text("GPT-Live(API専用)"); VerifiedTag(key: "live") } } footer: {
                Text("会話時間に応じたAPI料金が発生します。ChatGPTサインインの利用枠では使えません。")
            }
        }
        .alert("ChatGPTプランを使用します", isPresented: $welcome) { Button("OK") {} } message: {
            Text("AI接続先に「ChatGPT」を選ぶと、対象のAIリクエストでChatGPTプランの利用枠を使います。利用状況はChatGPTの設定で管理できます。")
        }
    }

    @ViewBuilder private func modelPicker(_ provider: AIProviderKind, _ selection: Binding<String>) -> some View {
        let list = models[provider] ?? []
        HStack {
            Picker("モデル", selection: selection) {
                Text("未選択").tag("")
                ForEach(list) { Text($0.name).tag($0.id) }
                if !selection.wrappedValue.isEmpty, !list.contains(where: { $0.id == selection.wrappedValue }) { Text(selection.wrappedValue).tag(selection.wrappedValue) }
            }
            if loading == provider { ProgressView().controlSize(.small) }
            else { Button("一覧を取得") { load(provider) }.accessibilityLabel("\(provider.label)のモデル一覧を取得") }
        }
    }

    private func load(_ provider: AIProviderKind) {
        loading = provider
        Task {
            defer { loading = nil }
            do {
                let found = try await model.models(provider)
                models[provider] = found
                if found.isEmpty { model.show(AppError(title: "利用できるモデルがありません", advice: provider == .local ? "ターミナルで ollama pull を実行してモデルを導入してください。" : "アカウントの利用条件を確認してください。")) }
            } catch { model.show(error, "モデル一覧を取得できません") }
        }
    }

    private func signIn(new: Bool = false) {
        Task {
            do {
                try await model.chatGPT.signIn(newAccount: new)
                NSApp.activate()
                if model.chatGPT.account?.canUsePlan == true {
                    if !UserDefaults.standard.bool(forKey: "chatgpt.welcomed") { UserDefaults.standard.set(true, forKey: "chatgpt.welcomed"); welcome = true }
                    load(.chatgpt)
                }
            } catch { NSApp.activate(); model.show(error, "ChatGPTに接続できません") }
        }
    }

    private func signOut() {
        Task {
            do {
                let revoked = try await model.chatGPT.signOut()
                if revoked { model.notify("ChatGPTの接続を解除しました") }
                else { model.show(AppError(title: "このMacの接続情報は削除しました", advice: "OpenAI側での解除は確認できませんでした。ChatGPTの設定からアプリの接続を解除してください。", recovery: .chatGPTUsage)) }
            } catch { model.show(error, "接続を解除できません") }
        }
    }
}

private struct ShortcutSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Form {
            Section {
                ForEach(AppAction.allCases) { ShortcutRow(action: $0) }
            } footer: { Text("アプリが前面にあるときに使えます。macOSの標準操作や、ほかの項目と重なる組み合わせは設定できません。") }
            Button("初期設定に戻す") { model.settings.data.shortcuts = SettingsData().shortcuts }
        }
    }
}

private struct ShortcutRow: View {
    @Environment(AppModel.self) private var model
    let action: AppAction
    @State private var problem: String?

    var body: some View {
        let current = model.settings.shortcut(for: action)
        VStack(alignment: .leading) {
            HStack {
                Text(action.label)
                Spacer()
                modifier("⌃", current, \.control); modifier("⌥", current, \.option); modifier("⇧", current, \.shift); modifier("⌘", current, \.command)
                TextField("キー", text: Binding(get: { current.key.uppercased() }, set: { text in
                    guard let last = text.last else { return }
                    var new = current
                    new.key = String(last).lowercased()
                    apply(new)
                }))
                .labelsHidden().frame(width: 44).multilineTextAlignment(.center).accessibilityLabel("\(action.label)のキー")
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
        }
    }

    private func modifier(_ symbol: String, _ current: Shortcut, _ path: WritableKeyPath<Shortcut, Bool>) -> some View {
        Toggle(symbol, isOn: Binding(get: { current[keyPath: path] }, set: { var new = current; new[keyPath: path] = $0; apply(new) })).toggleStyle(.button)
    }

    private func apply(_ new: Shortcut) {
        let all = Dictionary(uniqueKeysWithValues: AppAction.allCases.map { ($0, model.settings.shortcut(for: $0)) })
        problem = Shortcut.problem(new, for: action, in: all)
        if problem == nil { model.settings.data.shortcuts[action.rawValue] = new }
    }
}
