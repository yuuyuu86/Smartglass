import SwiftUI

@main
struct SmartGlassesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Smart Glasses", id: "main") {
            Group {
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { Text("テスト実行中") } else {
                    ContentView().environment(model).task { delegate.model = model; await model.launch() }
                }
            }
            .frame(minWidth: 760, minHeight: 600)
        }
        .defaultSize(width: 1080, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("設定…") { model.section = .settings }.keyboardShortcut(",")
            }
            CommandMenu("操作") {
                ForEach(AppAction.allCases) { action in
                    let s = model.settings.shortcut(for: action)
                    Button(action.label) { model.perform(action) }
                        .keyboardShortcut(KeyEquivalent(s.key.lowercased().first ?? "p"), modifiers: s.modifiers)
                }
                Divider()
                Button("読み上げを停止") { model.speech.stop() }.disabled(!model.speech.isSpeaking)
            }
        }
    }
}

extension Shortcut {
    var modifiers: EventModifiers {
        var m: EventModifiers = []
        if command { m.insert(.command) }
        if control { m.insert(.control) }
        if option { m.insert(.option) }
        if shift { m.insert(.shift) }
        return m
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// 録画・録音中に終了しても、ファイルを閉じてから終わる。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isRecording || model.live.phase == .active else { return .terminateNow }
        Task {
            await model.stopRecording()
            model.live.stop()
            for _ in 0..<50 where model.live.phase != .idle { try? await Task.sleep(for: .milliseconds(100)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
