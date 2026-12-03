import Foundation

/// Ollamaが動くローカル環境への接続。
struct LocalAIClient {
    var baseURL: String
    var session: URLSession = .shared

    private func request(_ path: String, body: [String: Any]? = nil) throws -> URLRequest {
        guard let url = URL(string: baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) + path), url.host != nil else {
            throw AppError(title: "ローカルAIの接続先が正しくありません", advice: "設定 > AI で http://127.0.0.1:11434 のように入力してください。", recovery: .openSettings)
        }
        var r = URLRequest(url: url, timeoutInterval: body == nil ? 5 : 300)
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return r
    }

    func models() async throws -> [AIModel] {
        do {
            let (data, _) = try await session.data(for: request("/api/tags"))
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            return (json?["models"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String).map { AIModel(id: $0, name: $0) } }
        } catch let error as URLError where error.code != .cancelled {
            throw AppError(title: "ローカルAIに接続できません", advice: "Ollamaを起動してください。未導入の場合は ollama.com から導入できます。", recovery: .openSettings)
        }
    }

    func supportsImages(_ model: String) async throws -> Bool {
        let (data, response) = try await session.data(for: request("/api/show", body: ["model": model]))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AppError(title: "ローカルモデル「\(model)」が見つかりません", advice: "ターミナルで ollama pull \(model) を実行するか、設定で別のモデルを選んでください。", recovery: .openSettings)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["capabilities"] as? [String])?.contains("vision") ?? false
    }

    func ask(model: String, question: String, instructions: String?, imageJPEG: Data?, onDelta: @escaping @MainActor (String) -> Void) async throws -> String {
        if imageJPEG != nil, try await !supportsImages(model) {
            throw AppError(title: "「\(model)」は画像に対応していません", advice: "画像を外して質問するか、設定 > AI で画像対応モデル(例: qwen3-vl)を選んでください。", recovery: .openSettings)
        }
        var user: [String: Any] = ["role": "user", "content": question]
        if let imageJPEG { user["images"] = [imageJPEG.base64EncodedString()] }
        var messages: [[String: Any]] = [user]
        if let instructions { messages.insert(["role": "system", "content": instructions], at: 0) }
        do {
            return try await stream(["model": model, "messages": messages, "stream": true, "think": false], onDelta: onDelta)
        } catch let error as AppError where error.advice.contains("thinking") {
            // 思考モードの指定自体を受け付けないモデル向け。接続先は変えない。
            return try await stream(["model": model, "messages": messages, "stream": true], onDelta: onDelta)
        }
    }

    private func stream(_ body: [String: Any], onDelta: @escaping @MainActor (String) -> Void) async throws -> String {
        let (bytes, response) = try await session.bytes(for: request("/api/chat", body: body))
        let ok = (response as? HTTPURLResponse)?.statusCode == 200
        var text = ""
        for try await line in bytes.lines {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let error = json["error"] as? String { throw AppError(title: "ローカルAIでエラーが発生しました", advice: error, recovery: .openSettings) }
            if let delta = (json["message"] as? [String: Any])?["content"] as? String, !delta.isEmpty { text += delta; await onDelta(delta) }
            if json["done"] as? Bool == true { return text }
        }
        throw AppError(title: ok ? "ローカルAIの回答が途中で切れました" : "ローカルAIでエラーが発生しました", advice: "Ollamaの状態とメモリーの空きを確認してください。")
    }
}
