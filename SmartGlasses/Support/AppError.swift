import Foundation

/// 画面に出すエラー。何が起きたかと、次に取れる操作を必ず持つ。
struct AppError: LocalizedError, Identifiable, Equatable {
    enum Recovery: Equatable { case none, openSettings, cameraPrivacy, microphonePrivacy, chatGPTUsage, reconnectGlasses, localNetworkPrivacy }
    let id = UUID()
    let title: String
    let advice: String
    var recovery: Recovery = .none
    var errorDescription: String? { title }
    var recoverySuggestion: String? { advice }
    static func == (a: AppError, b: AppError) -> Bool { a.title == b.title && a.advice == b.advice }

    /// macOSに止められた通信は「オフライン」として返るため、経路の情報で見分ける。
    static func isLocalNetworkBlocked(_ error: Error) -> Bool {
        let info = (error as NSError).userInfo
        let nested = (info[NSUnderlyingErrorKey] as? NSError)?.userInfo ?? [:]
        return [info, nested].contains { $0["_NSURLErrorNWPathKey"].map { "\($0)".localizedCaseInsensitiveContains("local network prohibited") } ?? false }
    }

    static func wrap(_ error: Error, title: String) -> AppError {
        if let error = error as? AppError { return error }
        if isLocalNetworkBlocked(error) {
            return AppError(title: "ローカルネットワークの使用が許可されていません", advice: "システム設定 > プライバシーとセキュリティ > ローカルネットワーク で Smart Glasses をオンにし、アプリを開き直してください。", recovery: .localNetworkPrivacy)
        }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return AppError(title: title, advice: "インターネットに接続できません。Wi-Fiを確認して、もう一度お試しください。")
            case .cannotConnectToHost, .cannotFindHost, .timedOut:
                return AppError(title: title, advice: "接続先が応答しません。接続先のアドレスと、相手側が起動しているかを確認してください。")
            default: break
            }
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteOutOfSpaceError:
                return AppError(title: title, advice: "保存容量が不足しています。不要なファイルを整理するか、設定で保存先を変更してください。", recovery: .openSettings)
            case NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError, NSFileNoSuchFileError:
                return AppError(title: title, advice: "保存先へ書き込めません。設定で保存先を確認してください。", recovery: .openSettings)
            default: break
            }
        }
        return AppError(title: title, advice: error.localizedDescription)
    }
}
