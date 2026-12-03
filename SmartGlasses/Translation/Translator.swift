import Foundation
import Translation

enum AppleTranslator {
    private static func language(_ id: String) -> Locale.Language { Locale.Language(identifier: id) }

    static func status(_ source: String, _ target: String) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: language(source), to: language(target))
    }

    static func translate(_ text: String, from source: String, to target: String) async throws -> String {
        if source == target { return text }
        let pair = "\(AppLanguage.name(source)) → \(AppLanguage.name(target))"
        switch await status(source, target) {
        case .installed: break
        case .supported:
            throw AppError(title: "\(pair) の翻訳データが未導入です", advice: "設定 > 翻訳 で翻訳データを導入してください。", recovery: .openSettings)
        default:
            throw AppError(title: "\(pair) はmacOSの翻訳に対応していません", advice: "言語を変えるか、設定 > 翻訳 でAIによる翻訳を選んでください。", recovery: .openSettings)
        }
        let session = TranslationSession(installedSource: language(source), target: language(target))
        // 段落ごとに訳し、改行を保つ。
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line); continue }
            lines.append(try await session.translate(line).targetText)
        }
        return lines.joined(separator: "\n")
    }
}
