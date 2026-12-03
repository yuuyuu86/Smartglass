import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.section) {
                ForEach(AppSection.allCases) { s in
                    Label(s.label, systemImage: s.icon).padding(.vertical, 5).tag(s)
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 8) {
                Label("Smart Glasses", systemImage: "eyeglasses").font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 8)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { SidebarStatus() }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            VStack(spacing: 0) {
                if let error = model.error, model.sheet == nil { ErrorBanner(error: error) }
                Group {
                    switch model.section ?? .camera {
                    case .camera: CameraView()
                    case .transcribe: TranscribeView()
                    case .library: LibraryView()
                    case .history: HistoryView()
                    case .diagnostics: DiagnosticsView()
                    case .settings: SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .bottom) { NoticeView() }
        }
        .navigationTitle("")
        .toolbar {
            if let kind = model.recording {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                        Text(kind == .video ? "録画中" : "録音中")
                        ElapsedTime(start: model.recordingStart)
                        Button("停止") { Task { await model.stopRecording() } }
                    }
                    .padding(.horizontal, 10)
                }
            }
        }
        .sheet(item: $model.sheet) { sheet in
            VStack(spacing: 0) {
                if let error = model.error { ErrorBanner(error: error) }
                switch sheet {
                case .ask: AskView()
                case .live: LiveView()
                }
            }
            .environment(model)
        }
    }
}

struct SidebarStatus: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 8) {
            Label("AI接続先", systemImage: "sparkles").font(.callout).foregroundStyle(.secondary)
            Picker("AI接続先", selection: $settings.data.aiProvider) {
                ForEach(AIProviderKind.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            Divider().padding(.vertical, 4)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "eyeglasses").foregroundStyle(model.glasses.state == .connected ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("グラス").font(.callout.weight(.medium))
                    Text(model.glasses.state.label).font(.caption).foregroundStyle(.secondary)
                    if let battery = model.glasses.battery {
                        Label("\(battery)%", systemImage: "battery.50percent").font(.caption)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorBanner: View {
    @Environment(AppModel.self) private var model
    let error: AppError
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(error.title).font(.headline)
                Text(error.advice).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let title = action { Button(title) { model.recover(error) } }
            Button { model.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("閉じる")
        }
        .padding(12)
        .background(.orange.opacity(0.12))
    }
    private var action: String? {
        switch error.recovery {
        case .none: nil
        case .openSettings: "設定を開く"
        case .cameraPrivacy, .microphonePrivacy, .localNetworkPrivacy: "システム設定を開く"
        case .chatGPTUsage: "利用状況を確認"
        case .reconnectGlasses: "再接続"
        }
    }
}

struct NoticeView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 12) {
                if let file = notice.file, file.pathExtension == "jpg", let image = NSImage(contentsOf: file) {
                    Image(nsImage: image).resizable().scaledToFill().frame(width: 56, height: 36).clipShape(.rect(cornerRadius: 5))
                }
                VStack(alignment: .leading) {
                    Text(notice.text)
                    if let file = notice.file { Text(file.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .leading) }
                }
                if let file = notice.file { Button("Finderで表示") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
            }
            .padding(12)
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .shadow(radius: 8, y: 2)
            .padding(16)
        }
    }
}
