import SwiftUI
import UniformTypeIdentifiers

struct TranscribeView: View {
    @Environment(AppModel.self) private var model
    @State private var choosing = false

    var body: some View {
        @Bindable var model = model
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 14) {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        ActionButton(title: model.recording == .audio ? "録音を停止" : "録音を開始", icon: model.recording == .audio ? "stop.fill" : "mic.fill",
                                     style: model.recording == .audio ? .prominent : .tinted, tint: .red) { model.perform(.audio) }
                            .frame(width: 170).disabled(model.recordingBusy || model.recording == .video)
                        if model.recording == .audio {
                            ElapsedTime(start: model.recordingStart).font(.title3.monospacedDigit())
                            LevelMeter(level: model.level).frame(maxWidth: 260)
                        } else {
                            Text(model.recording == .video ? "録画中は録音できません" : "マイク: " + model.microphoneName).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    HStack {
                        Toggle("録音しながら文字起こし", isOn: $settings.data.liveTranscribeWhileRecording).disabled(model.recording == .audio)
                        Spacer()
                        Button("直前の録音を文字起こし") { if let url = model.lastAudio { model.transcribeFile(url) } }.disabled(model.lastAudio == nil || model.fileTask != nil)
                        Button("ファイルを選択…") { choosing = true }.disabled(model.fileTask != nil)
                    }
                }
            }
            HStack {
                Picker("文字起こし", selection: $settings.data.transcriptionEngine) { ForEach(TranscriptionEngineKind.allCases) { Text($0.label).tag($0) } }.fixedSize()
                Picker("翻訳", selection: $settings.data.translationMethod) { ForEach(TranslationMethod.allCases) { Text($0.label).tag($0) } }.fixedSize()
            }
            if let busy = model.busyText {
                HStack {
                    if let p = model.transcribeProgress, p > 0 { ProgressView(value: p).frame(width: 140) } else { ProgressView().controlSize(.small) }
                    Text(busy).foregroundStyle(.secondary).lineLimit(1)
                    if model.fileTask != nil { Button("中止") { model.cancelTranscription() } }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { editor; translated }.frame(minWidth: 600)
                VStack(spacing: 14) { editor; translated }
            }
        }
        .padding(20)
        .navigationTitle("録音・文字起こし")
        .navigationSubtitle("マイク: " + model.microphoneName)
        .toolbar { ToolbarItem(placement: .primaryAction) { LanguageMenu() } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audio, .movie]) { result in
            switch result {
            case .success(let url): model.transcribeFile(url)
            case .failure(let error): model.show(error, "ファイルを開けません")
            }
        }
    }

    private var editor: some View {
        @Bindable var model = model
        return Card {
            VStack(alignment: .leading) {
                HStack { Label("文字起こし", systemImage: "doc.text").font(.headline); Spacer(); if model.isLiveTranscribing { Pill(text: "ライブ", color: .green) } }
                TextEditor(text: $model.transcript).font(.body).scrollContentBackground(.hidden).frame(minHeight: 110).accessibilityLabel("文字起こしの編集")
                    .overlay(alignment: .topLeading) {
                        if model.transcript.isEmpty {
                            Text("録音するか、ファイルを選ぶと、ここに文字起こしが表示されます。直接入力・編集もできます。")
                                .foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                        }
                    }
                if let source = model.transcriptSource { Text("元の音声: " + source.lastPathComponent).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 12) {
                    Button("翻訳") { model.translateTranscript() }.disabled(model.busyText != nil)
                    Button("保存") { model.saveTranscript() }
                    Spacer()
                    Button { model.copy(model.transcript) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).accessibilityLabel("文字起こしをコピー")
                }
                .disabled(model.transcript.isEmpty)
            }
        }
    }

    private var translated: some View {
        Card {
            VStack(alignment: .leading) {
                HStack { Label("翻訳", systemImage: "translate").font(.headline); Spacer(); Text(model.translationProvider).font(.caption).foregroundStyle(.secondary) }
                ScrollView { Text(model.translation).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(minHeight: 110, maxHeight: .infinity)
                HStack(spacing: 14) {
                    Spacer()
                    Button { model.copy(model.translation) } label: { Image(systemName: "doc.on.doc") }.accessibilityLabel("翻訳をコピー")
                    SpeakButton(text: model.translation, language: model.settings.data.targetLanguage)
                }
                .buttonStyle(.borderless).disabled(model.translation.isEmpty)
            }
        }
    }
}
