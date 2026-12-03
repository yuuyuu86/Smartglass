import Foundation
import Security

enum Keychain {
    private static let service = Bundle.main.bundleIdentifier ?? "io.github.yuuyuu86.smartglasses"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func write(_ data: Data, account: String) throws {
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account)
            q[kSecValueData as String] = data
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw AppError(title: "認証情報を保存できません", advice: "キーチェーンへの書き込みに失敗しました(コード \(status))。キーチェーンのロックを確認してください。")
        }
    }

    static func delete(_ account: String) { SecItemDelete(query(account) as CFDictionary) }
}
