import Foundation

struct AIModel: Identifiable, Hashable { let id: String; let name: String }

/// OpenAI Responses API。ChatGPTサインインとAPIキーのどちらの認証でも同じ形式を使う。
struct ResponsesClient {
    var baseURL: String
    var token: String
    var isChatGPTPlan: Bool
    var session: URLSession = .shared

    static func body(model: String, question: String, instructions: String?, imageJPEG: Data?) -> [String: Any] {
        var content: [[String: Any]] = [["type": "input_text", "text": question]]
        if let imageJPEG {
            content.append(["type": "input_image", "image_url": "data:image/jpeg;base64," + imageJPEG.base64EncodedString()])
        }
        var body: [String: Any] = ["model": model, "input": [["role": "user", "content": content]], "store": false, "stream": true]
        if let instructions { body["instructions"] = instructions }
        return body
    }

    private func request(_ path: String) throws -> URLRequest {
        guard let url = URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + path), url.scheme == "https" || url.host == "127.0.0.1" || url.host == "localhost" else {
            throw AppError(title: "APIの接続先が正しくありません", advice: "設定 > AI で https:// から始まるアドレスを入力してください。", recovery: .openSettings)
        }
        var r = URLRequest(url: url, timeoutInterval: 120)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return r
    }

    func ask(model: String, question: String, instructions: String?, imageJPEG: Data?, onDelta: @escaping @MainActor (String) -> Void) async throws -> String {
        var r = try request("/responses")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        r.httpBody = try JSONSerialization.data(withJSONObject: Self.body(model: model, question: question, instructions: instructions, imageJPEG: imageJPEG))
        let (bytes, response) = try await session.bytes(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 20000 { break } }
            throw Self.error(status: status, data: data, chatGPT: isChatGPTPlan)
        }
        var text = ""
        for try await line in bytes.lines where line.hasPrefix("data:") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any], let type = json["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta":
                let delta = json["delta"] as? String ?? ""
                text += delta
                await onDelta(delta)
            case "response.completed": return text
            case "response.failed", "response.incomplete", "error":
                let holder = json["response"] as? [String: Any]
                let e = (holder?["error"] ?? json["error"]) as? [String: Any] ?? json
                if type == "response.incomplete" {
                    throw AppError(title: "AIの回答が途中で終わりました", advice: "質問を短くするか、もう一度お試しください。")
                }
                throw Self.error(code: e["code"] as? String, message: e["message"] as? String, status: status, chatGPT: isChatGPTPlan)
            default: break
            }
        }
        throw AppError(title: "AIの回答が途中で切れました", advice: "通信が中断されました。インターネット接続を確認して、もう一度お試しください。")
    }

    func models() async throws -> [AIModel] {
        let (data, response) = try await session.data(for: request("/models"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Self.error(status: status, data: data, chatGPT: isChatGPTPlan) }
        return Self.parseModels(data)
    }

    static func parseModels(_ data: Data) -> [AIModel] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        if let list = json["models"] as? [[String: Any]] { // ChatGPTプラン
            return list.filter { $0["visibility"] as? String == "list" }.compactMap { m in
                (m["slug"] as? String).map { AIModel(id: $0, name: m["display_name"] as? String ?? $0) }
            }
        }
        return (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.sorted().map { AIModel(id: $0, name: $0) }
    }

    static func error(status: Int, data: Data, chatGPT: Bool) -> AppError {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let e = json?["error"] as? [String: Any]
        return error(code: e?["code"] as? String, message: e?["message"] as? String ?? json?["detail"] as? String, status: status, chatGPT: chatGPT)
    }

    static func error(code: String?, message: String?, status: Int, chatGPT: Bool) -> AppError {
        let detail = message.map { "(\($0))" } ?? "(HTTP \(status))"
        switch code {
        case "subscription_sharing_usage_limit_exceeded":
            return AppError(title: "ChatGPTの利用枠に達しました", advice: "ChatGPTの設定で利用状況と上限を確認してください。別の接続先へは自動で切り替えません。", recovery: .chatGPTUsage)
        case "subscription_sharing_user_not_eligible":
            return AppError(title: "このアカウントではChatGPTプランを利用できません", advice: "対象プランまたはワークスペースの条件を確認してください。\(detail)")
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
            return AppError(title: "ChatGPTの利用状況を確認できません", advice: "一時的な問題の可能性があります。時間をおいてお試しください。")
        case "subscription_sharing_unsupported_capability":
            return AppError(title: "選択したモデルはこの入力に対応していません", advice: "設定 > AI で別のモデルを選んでください。\(detail)", recovery: .openSettings)
        case "insufficient_quota":
            return AppError(title: "APIの利用上限に達しました", advice: "OpenAI APIの残高と上限を確認してください。\(detail)")
        case "invalid_api_key":
            return AppError(title: "APIキーが無効です", advice: "設定 > AI でAPIキーを入力し直してください。", recovery: .openSettings)
        default: break
        }
        switch status {
        case 401: return AppError(title: chatGPT ? "ChatGPTに接続できません" : "APIキーが無効です",
                                  advice: chatGPT ? "設定 > AI でもう一度ChatGPTに接続してください。\(detail)" : "設定 > AI でAPIキーを確認してください。", recovery: .openSettings)
        case 429: return AppError(title: "AIサービスの利用上限に達しました", advice: "時間をおいてお試しください。\(detail)")
        case 500...: return AppError(title: "AIサービスが一時的に利用できません", advice: "時間をおいてお試しください。\(detail)")
        default: return AppError(title: "AIへの要求が失敗しました", advice: "モデルと接続設定を確認してください。\(detail)", recovery: .openSettings)
        }
    }
}
