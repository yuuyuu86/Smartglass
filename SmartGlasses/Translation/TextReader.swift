import CoreGraphics
import Foundation
import Vision

enum TextReader {
    static func read(_ image: CGImage, language: String) async throws -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let wanted = AppLanguage.find(language)
        let key = wanted.id.hasPrefix("zh") ? wanted.id : String(wanted.localeID.prefix(2))
        let supported = request.supportedRecognitionLanguages
        guard let match = supported.first(where: { $0.maximalIdentifier.hasPrefix(Locale.Language(identifier: key).languageCode?.identifier ?? key) &&
            (!wanted.id.hasPrefix("zh") || $0.maximalIdentifier.contains(wanted.id.suffix(4))) }) else {
            throw AppError(title: "\(wanted.name)の文字認識に対応していません", advice: "このmacOSで対応している言語を翻訳元に選んでください。", recovery: .openSettings)
        }
        request.recognitionLanguages = [match]
        let result: [RecognizedTextObservation]
        do { result = try await request.perform(on: image) } catch {
            // 初回はmacOSがモデルを準備中で失敗することがあるため、1回だけやり直す。
            try await Task.sleep(for: .seconds(1))
            result = try await request.perform(on: image)
        }
        return result.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
