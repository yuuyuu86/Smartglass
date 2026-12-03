import AppKit
import CryptoKit
import Foundation
import Network
import Observation
import Security

struct ChatGPTAccount: Codable {
    var clientID: String
    var subject: String?
    var email: String?
    var idToken: String?
    var accessToken: String?
    var refreshToken: String?
    var scopes: [String] = []
    var expiresAt = Date.distantPast
    var canUsePlan: Bool { accessToken != nil && scopes.contains("chatgpt.tokens.use.direct") }
}

/// OpenAI公式の「Sign in with ChatGPT」(オープンソース・ローカル実行アプリ向け)。
/// 仕様: https://developers.openai.com/siwc/token-sharing-open-source
/// サインインはブラウザーで行い、パスワードはこのアプリに渡らない。
@MainActor @Observable
final class ChatGPTAuth {
    static let usageURL = URL(string: "https://chatgpt.com/settings/usage")!
    private static let resource = "https://api.openai.com/v1"
    private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let revokeURL = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!

    private(set) var account: ChatGPTAccount?
    private(set) var isSigningIn = false
    @ObservationIgnored private var refreshTask: Task<String, Error>?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var signInTask: Task<Void, Error>?

    var isConnected: Bool { account?.accessToken != nil }

    func load() {
        guard !loaded else { return }
        loaded = true
        account = Keychain.read("chatgpt").flatMap { try? JSONDecoder().decode(ChatGPTAccount.self, from: $0) }
    }

    private func save(_ value: ChatGPTAccount) throws {
        try Keychain.write(JSONEncoder().encode(value), account: "chatgpt")
        account = value
    }

    /// このMacへのインストールを表す識別子。個人情報は含まない。
    private func hostID() throws -> String {
        if let data = Keychain.read("chatgpt-host"), let id = String(data: data, encoding: .utf8) { return id }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        try Keychain.write(Data(id.utf8), account: "chatgpt-host")
        return id
    }

    func cancelSignIn() { signInTask?.cancel() }

    func signIn(newAccount: Bool = false) async throws {
        guard !isSigningIn else { return }
        load()
        isSigningIn = true
        defer { isSigningIn = false; signInTask = nil }
        let task = Task { try await performSignIn(newAccount: newAccount) }
        signInTask = task
        try await task.value
    }

    private func performSignIn(newAccount: Bool) async throws {
        let existing = newAccount ? nil : account
        let state = Self.random(), nonce = Self.random(), verifier = Self.random()
        let listener = LoopbackListener()
        let port = try await listener.start()
        defer { listener.stop() }
        let redirect = "http://127.0.0.1:\(port)/auth/callback"

        var items: [String: String] = [
            "client_id": existing?.clientID ?? "dynamic_agent_client",
            "ext_agent_host_id": try hostID(),
            "response_type": "code", "redirect_uri": redirect,
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "resource": Self.resource, "state": state, "nonce": nonce,
            "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).base64URL,
        ]
        if let existing {
            items["id_token_hint"] = existing.idToken
            items["login_hint"] = existing.email
            // 以前プラン利用を許可しなかった場合だけ、改めて確認画面を出す。
            if existing.idToken != nil, !existing.canUsePlan { items["prompt"] = "consent" }
        } else {
            items["agent_name_hint"] = "Smart Glasses"
        }
        NSWorkspace.shared.open(URL(string: "https://auth.openai.com/api/accounts/authorize?" + Self.form(items))!)

        let query = try await listener.result()
        guard query["state"] == state else { throw AppError(title: "サインインを確認できません", advice: "安全のため中断しました。もう一度お試しください。") }
        if let error = query["error"] {
            throw AppError(title: "ChatGPTに接続しませんでした", advice: error == "access_denied" ? "ブラウザーで許可されませんでした。" : "サインインが完了しませんでした(\(error))。")
        }
        guard let code = query["code"], let clientID = query["client_id"] ?? existing?.clientID,
              existing == nil || clientID == existing?.clientID, clientID != "dynamic_agent_client" else {
            throw AppError(title: "サインインが完了しませんでした", advice: "必要な情報が返りませんでした。もう一度お試しください。")
        }
        // 認可コードが失効しても再登録しなくて済むよう、発行されたIDを先に保存する。
        if existing == nil, account == nil { try save(ChatGPTAccount(clientID: clientID)) }

        let token = try await Self.tokenRequest(["grant_type": "authorization_code", "client_id": clientID, "code": code,
                                                 "code_verifier": verifier, "redirect_uri": redirect, "resource": Self.resource])
        guard let idToken = token["id_token"] as? String else { throw AppError(title: "アカウントを確認できません", advice: "もう一度サインインしてください。") }
        let claims = try await IDToken.verify(idToken, audience: clientID, nonce: nonce)
        if let subject = existing?.subject, subject != claims.subject {
            throw AppError(title: "別のアカウントでサインインされました", advice: "アカウントを変えるときは「別のアカウントで接続」を選んでください。")
        }
        var value = ChatGPTAccount(clientID: clientID)
        value.subject = claims.subject
        value.email = claims.email
        value.idToken = idToken
        Self.apply(token, to: &value)
        try save(value)
    }

    private static func apply(_ token: [String: Any], to value: inout ChatGPTAccount) {
        value.accessToken = token["access_token"] as? String
        value.refreshToken = token["refresh_token"] as? String ?? value.refreshToken
        if let scope = token["scope"] as? String { value.scopes = scope.split(separator: " ").map(String.init) }
        value.expiresAt = Date().addingTimeInterval((token["expires_in"] as? Double) ?? 3600)
    }

    /// 有効なアクセストークンを返す。期限が近ければ更新する(同時更新は1回にまとめる)。
    func accessToken() async throws -> String {
        load()
        guard let current = account, let access = current.accessToken else {
            throw AppError(title: "ChatGPTに接続していません", advice: "設定 > AI で「ChatGPTで続ける」を選んでください。", recovery: .openSettings)
        }
        guard current.canUsePlan else {
            throw AppError(title: "ChatGPTプランの利用が許可されていません", advice: "設定 > AI でプランの利用を許可するか、別の接続先を選んでください。", recovery: .openSettings)
        }
        if current.expiresAt.timeIntervalSinceNow > 120 { return access }
        if let refreshTask { return try await refreshTask.value }
        let task = Task { try await refresh(current) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func refresh(_ current: ChatGPTAccount) async throws -> String {
        guard let refresh = current.refreshToken else { throw expired() }
        do {
            let token = try await Self.tokenRequest(["grant_type": "refresh_token", "client_id": current.clientID, "refresh_token": refresh, "resource": Self.resource])
            guard account?.clientID == current.clientID, account?.refreshToken == refresh else { throw CancellationError() }
            var value = current
            Self.apply(token, to: &value)
            try save(value)
            guard let access = value.accessToken else { throw expired() }
            return access
        } catch let error as OAuthError {
            let unusable = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
            guard unusable.contains(error.code) else { throw AppError(title: "ChatGPTの接続を更新できません", advice: "時間をおいてお試しください(\(error.code))。") }
            var value = current
            value.accessToken = nil
            value.refreshToken = nil
            try save(value)
            throw expired()
        }
    }

    private func expired() -> AppError { AppError(title: "ChatGPTの接続期限が切れました", advice: "設定 > AI でもう一度接続してください。", recovery: .openSettings) }

    /// 戻り値は、OpenAI側でも無効化できたかどうか。
    func signOut() async throws -> Bool {
        guard var value = account else { return true }
        var revoked = value.refreshToken == nil
        if let refresh = value.refreshToken {
            for attempt in 0..<3 where !revoked {
                if attempt > 0 { try? await Task.sleep(for: .seconds(attempt)) }
                var r = URLRequest(url: Self.revokeURL, timeoutInterval: 10)
                r.httpMethod = "POST"
                r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                r.httpBody = Data(Self.form(["token": refresh, "token_type_hint": "refresh_token", "client_id": value.clientID]).utf8)
                if let (_, response) = try? await URLSession.shared.data(for: r) { revoked = (response as? HTTPURLResponse)?.statusCode == 200 }
            }
        }
        value.accessToken = nil
        value.refreshToken = nil
        value.idToken = nil
        value.scopes = []
        try save(value)
        return revoked
    }

    struct OAuthError: Error { let code: String }

    private static func tokenRequest(_ items: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: tokenURL, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(form(items).utf8)
        let (data, response) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let code = json["error"] as? String ?? (json["error"] as? [String: Any])?["code"] as? String ?? "http_\((response as? HTTPURLResponse)?.statusCode ?? 0)"
            if items["grant_type"] == "refresh_token" { throw OAuthError(code: code) }
            throw AppError(title: "ChatGPTに接続できません", advice: "サインイン情報を取得できませんでした(\(code))。もう一度お試しください。")
        }
        return json
    }

    static func form(_ items: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return items.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&")
    }

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        return Data(bytes).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(base64URL: String) {
        var s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
}

enum IDToken {
    struct Claims { let subject: String; let email: String? }
    private static let invalid = AppError(title: "アカウントを確認できません", advice: "サインイン情報の検証に失敗したため、接続を中断しました。もう一度お試しください。")

    static func verify(_ token: String, audience: String, nonce: String) async throws -> Claims {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "https://auth.openai.com/.well-known/jwks.json")!)
        return try verify(token, audience: audience, nonce: nonce, jwks: data)
    }

    static func verify(_ token: String, audience: String, nonce: String, jwks: Data, now: Date = Date()) throws -> Claims {
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 3, let h = Data(base64URL: parts[0]), let p = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]),
              let header = try? JSONSerialization.jsonObject(with: h) as? [String: Any], header["alg"] as? String == "RS256",
              let keys = (try? JSONSerialization.jsonObject(with: jwks) as? [String: Any])?["keys"] as? [[String: Any]],
              let key = keys.first(where: { $0["kid"] as? String == header["kid"] as? String && $0["kty"] as? String == "RSA" }),
              let n = (key["n"] as? String).flatMap(Data.init(base64URL:)), let e = (key["e"] as? String).flatMap(Data.init(base64URL:)),
              let publicKey = SecKeyCreateWithData(der(n, e) as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData, signature as CFData, nil),
              let claims = try? JSONSerialization.jsonObject(with: p) as? [String: Any] else { throw invalid }
        let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
        guard claims["iss"] as? String == "https://auth.openai.com", audiences.contains(audience), claims["nonce"] as? String == nonce,
              let exp = claims["exp"] as? Double, exp > now.timeIntervalSince1970 - 60, let subject = claims["sub"] as? String, !subject.isEmpty else { throw invalid }
        return Claims(subject: subject, email: claims["email"] as? String)
    }

    /// RSA公開鍵を PKCS#1 DER に組み立てる。
    private static func der(_ n: Data, _ e: Data) -> Data {
        func length(_ count: Int) -> Data {
            if count < 128 { return Data([UInt8(count)]) }
            var bytes: [UInt8] = []
            var c = count
            while c > 0 { bytes.insert(UInt8(c & 255), at: 0); c >>= 8 }
            return Data([0x80 | UInt8(bytes.count)] + bytes)
        }
        func integer(_ value: Data) -> Data {
            let body = (value.first ?? 0) >= 0x80 ? Data([0]) + value : value
            return Data([0x02]) + length(body.count) + body
        }
        let body = integer(n) + integer(e)
        return Data([0x30]) + length(body.count) + body
    }
}

/// ブラウザーからの戻りを 127.0.0.1 で1回だけ受け取る。
final class LoopbackListener: @unchecked Sendable {
    private let queue = DispatchQueue(label: "oauth.loopback")
    private var listener: NWListener?
    private let stream: AsyncStream<[String: String]>
    private let continuation: AsyncStream<[String: String]>.Continuation

    init() { (stream, continuation) = AsyncStream<[String: String]>.makeStream() }

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] in self?.handle($0) }
        return try await withCheckedThrowingContinuation { c in
            nonisolated(unsafe) var done = false // 同じ直列キューからだけ触る
            listener.stateUpdateHandler = { state in
                guard !done else { return }
                switch state {
                case .ready: done = true; c.resume(returning: listener.port!.rawValue)
                case .failed(let error): done = true; c.resume(throwing: error)
                case .cancelled: done = true; c.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            let query = data.flatMap { String(data: $0, encoding: .utf8) }.flatMap(Self.parse)
            let text = query == nil ? "Not Found" : "<!doctype html><html lang=ja><meta charset=utf-8><title>Smart Glasses</title><p>Smart Glasses に戻ってください。このタブは閉じて構いません。"
            let body = Data(text.utf8)
            let head = "HTTP/1.1 \(query == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            if let query { self?.continuation.yield(query); self?.continuation.finish() }
        }
    }

    static func parse(_ request: String) -> [String: String]? {
        let parts = request.split(separator: "\r\n").first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET", let c = URLComponents(string: String(parts[1])), c.path == "/auth/callback",
              let encoded = c.percentEncodedQuery else { return nil }
        var out: [String: String] = [:]
        for pair in encoded.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    /// 5分待っても戻らなければ中断する。
    func result() async throws -> [String: String] {
        try await withThrowingTaskGroup(of: [String: String]?.self) { group in
            group.addTask { [stream] in for await q in stream { return q }; return nil }
            group.addTask { try await Task.sleep(for: .seconds(300)); return nil }
            defer { group.cancelAll() }
            if let first = try await group.next(), let query = first { return query }
            try Task.checkCancellation()
            throw AppError(title: "サインインが時間切れになりました", advice: "もう一度「ChatGPTで続ける」を選んでください。")
        }
    }

    func stop() { listener?.cancel(); continuation.finish() }
}
