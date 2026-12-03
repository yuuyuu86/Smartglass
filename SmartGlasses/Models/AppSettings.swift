import Foundation
import Observation

enum VideoSourceKind: String, Codable, CaseIterable, Identifiable {
    case mac, glasses
    var id: String { rawValue }
    var label: String { self == .mac ? "Macのカメラ" : "スマートグラス" }
}

enum AIProviderKind: String, Codable, CaseIterable, Identifiable {
    case none, chatgpt, openAI, local
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "未選択"
        case .chatgpt: "ChatGPT"
        case .openAI: "OpenAI API"
        case .local: "ローカルAI"
        }
    }
    /// 画像や文章の送信先。送信前に必ず画面へ出す。
    var destination: String {
        switch self {
        case .none: "送信しません"
        case .chatgpt: "OpenAI(ChatGPTプラン)"
        case .openAI: "OpenAI API(従量課金)"
        case .local: "このMacのローカルAI(Ollama)"
        }
    }
}

enum TranscriptionEngineKind: String, Codable, CaseIterable, Identifiable {
    case apple, whisper
    var id: String { rawValue }
    var label: String { self == .apple ? "macOSの音声認識" : "Whisper(whisper.cpp)" }
}

enum TranslationMethod: String, Codable, CaseIterable, Identifiable {
    case apple, ai
    var id: String { rawValue }
    var label: String { self == .apple ? "macOSの翻訳(Mac内で処理)" : "選択中のAI接続先" }
}

enum DetectorKind: String, Codable, CaseIterable, Identifiable {
    case vision, yolo
    var id: String { rawValue }
    var label: String { self == .vision ? "macOS標準(人・犬・猫)" : "YOLO26n(80種類)" }
}

enum NotifyScope: String, Codable, CaseIterable, Identifiable {
    case all, people, vehicles
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "すべて"
        case .people: "人のみ"
        case .vehicles: "車両のみ"
        }
    }
    func includes(_ label: String) -> Bool {
        switch self {
        case .all: true
        case .people: label == "person"
        case .vehicles: ["bicycle", "car", "motorcycle", "bus", "truck", "train"].contains(label)
        }
    }
}

/// アプリの操作。ショートカットとグラスのボタンの両方から呼び出す。
enum AppAction: String, Codable, CaseIterable, Identifiable {
    case photo, video, audio, translate, ask
    var id: String { rawValue }
    var label: String {
        switch self {
        case .photo: "写真撮影"
        case .video: "録画の開始・停止"
        case .audio: "録音の開始・停止"
        case .translate: "会話翻訳の開始・停止"
        case .ask: "AIへの質問を開始"
        }
    }
}

struct Shortcut: Codable, Equatable {
    var key: String
    var command = true
    var control = true
    var option = false
    var shift = false
    var display: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key.uppercased()
    }

    /// macOSや標準メニューが使う組み合わせ。
    static let reserved: Set<String> = [
        "⌘Q", "⌘W", "⌘H", "⌘M", "⌘C", "⌘V", "⌘X", "⌘A", "⌘Z", "⇧⌘Z", "⌘N", "⌘,", "⌥⌘H", "⌥⌘D",
        "⌃⌘F", "⌃⌘Q", "⌃⌘D", "⌃⌘S", "⇧⌘3", "⇧⌘4", "⇧⌘5", "⇧⌘Q", "⌘S", "⌘P", "⌘F", "⌥⌘S",
    ]

    /// 使えない理由。問題がなければ nil。
    static func problem(_ candidate: Shortcut, for action: AppAction, in all: [AppAction: Shortcut]) -> String? {
        guard candidate.key.count == 1, let c = candidate.key.first, c.isASCII, c.isLetter || c.isNumber else {
            return "英字または数字を1文字入力してください。"
        }
        guard candidate.command || candidate.control else { return "⌘か⌃を含めてください。" }
        if reserved.contains(candidate.display) { return "\(candidate.display) はmacOSの標準操作で使われています。" }
        if let other = all.first(where: { $0.key != action && $0.value.display == candidate.display }) {
            return "\(candidate.display) は「\(other.key.label)」で使われています。"
        }
        return nil
    }
}

struct SettingsData: Codable, Equatable {
    var videoSource = VideoSourceKind.mac
    var cameraID = ""
    var microphoneID = ""
    var useGlassesMicrophone = false
    var outputDeviceUID = ""

    var glassesHost = "smartglasses.local"
    var glassesVideoPort = 81
    var glassesControlPort = 80
    var glassesAudioPort = 82
    var glassesAutoReconnect = true
    var glassesLampSync = true
    var glassesButtons: [String: AppAction] = ["single": .photo, "double": .video, "long": .translate]

    var saveFolder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Smart Glasses").path

    var sourceLanguage = "en"
    var targetLanguage = "ja"
    var transcriptionEngine = TranscriptionEngineKind.apple
    var whisperModel = "ggml-small-q5_1.bin"
    var translationMethod = TranslationMethod.apple
    var liveTranscribeWhileRecording = true

    var speechEnabled = true
    var speechRate = 0.5
    var voiceIDs: [String: String] = [:]

    var detector = DetectorKind.vision
    var detectionEnabled = false
    var detectionSpeech = false
    var detectionInterval = 15.0
    var detectionConfidence = 0.5
    var detectionScope = NotifyScope.all

    var aiProvider = AIProviderKind.none
    var chatGPTModel = ""
    var openAIModel = ""
    var openAIBaseURL = "https://api.openai.com/v1"
    var localBaseURL = "http://127.0.0.1:11434"
    var localModel = ""
    var liveModel = "gpt-live-1.1"
    var liveVoice = "marin"
    var liveBackendModel = "gpt-5.6-luna"

    var shortcuts: [String: Shortcut] = [
        AppAction.photo.rawValue: Shortcut(key: "p"),
        AppAction.video.rawValue: Shortcut(key: "r"),
        AppAction.audio.rawValue: Shortcut(key: "a"),
        AppAction.translate.rawValue: Shortcut(key: "t"),
        AppAction.ask.rawValue: Shortcut(key: "i"),
    ]

    /// 項目が増えても古い保存内容を読めるよう、既定値に上書きして復元する。
    static func decode(_ data: Data) -> SettingsData {
        let defaults = SettingsData()
        guard let base = try? JSONEncoder().encode(defaults),
              var merged = try? JSONSerialization.jsonObject(with: base) as? [String: Any],
              let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return defaults }
        for (key, value) in stored {
            var trial = merged
            trial[key] = value
            if let json = try? JSONSerialization.data(withJSONObject: trial),
               (try? JSONDecoder().decode(SettingsData.self, from: json)) != nil { merged = trial }
        }
        guard let json = try? JSONSerialization.data(withJSONObject: merged) else { return defaults }
        var result = (try? JSONDecoder().decode(SettingsData.self, from: json)) ?? defaults
        // 以前の版で空のまま保存された接続先と、毎回変わる一時的なマイクを直す。
        if result.glassesHost.trimmingCharacters(in: .whitespaces).isEmpty { result.glassesHost = defaults.glassesHost }
        if result.microphoneID.hasPrefix("CADefaultDeviceAggregate") { result.microphoneID = "" }
        return result
    }
}

@MainActor @Observable
final class AppSettings {
    private static let key = "settings.v1"
    @ObservationIgnored private let defaults: UserDefaults

    var data: SettingsData {
        didSet {
            guard data != oldValue, let json = try? JSONEncoder().encode(data) else { return }
            defaults.set(json, forKey: Self.key)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        data = defaults.data(forKey: Self.key).map(SettingsData.decode) ?? SettingsData()
    }

    func shortcut(for action: AppAction) -> Shortcut {
        data.shortcuts[action.rawValue] ?? Shortcut(key: "p")
    }
}
