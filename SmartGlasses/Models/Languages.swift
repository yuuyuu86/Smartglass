import Foundation
import NaturalLanguage

struct AppLanguage: Identifiable, Hashable {
    let id: String
    let name: String
    let localeID: String
    let whisper: String

    static let all: [AppLanguage] = [
        .init(id: "ja", name: "日本語", localeID: "ja-JP", whisper: "ja"),
        .init(id: "en", name: "英語", localeID: "en-US", whisper: "en"),
        .init(id: "zh-Hans", name: "中国語(簡体字)", localeID: "zh-CN", whisper: "zh"),
        .init(id: "zh-Hant", name: "中国語(繁体字)", localeID: "zh-TW", whisper: "zh"),
        .init(id: "ko", name: "韓国語", localeID: "ko-KR", whisper: "ko"),
        .init(id: "fr", name: "フランス語", localeID: "fr-FR", whisper: "fr"),
        .init(id: "de", name: "ドイツ語", localeID: "de-DE", whisper: "de"),
        .init(id: "es", name: "スペイン語", localeID: "es-ES", whisper: "es"),
        .init(id: "it", name: "イタリア語", localeID: "it-IT", whisper: "it"),
        .init(id: "pt", name: "ポルトガル語", localeID: "pt-BR", whisper: "pt"),
    ]

    static func find(_ id: String) -> AppLanguage { all.first { $0.id == id } ?? all[0] }
    static func name(_ id: String) -> String { find(id).name }

    static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = all.map { NLLanguage($0.id) }
        recognizer.processString(text)
        guard let code = recognizer.dominantLanguage?.rawValue else { return nil }
        return all.first { $0.id == code }?.id
    }
}
