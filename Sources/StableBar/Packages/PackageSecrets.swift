import Foundation
import Security

func packageSecret(_ account: String) -> String { (try? savedPackageSecret(account)) ?? "" }

/// Nil when nothing is saved for `account`.
func savedPackageSecret(_ account: String) throws -> String? {
    var data: CFTypeRef?
    let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: "StableBar", kSecAttrAccount: account,
                 kSecReturnData: true] as CFDictionary
    let status = SecItemCopyMatching(query, &data)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    return String(decoding: data as! Data, as: UTF8.self)
}

func packageSecretIsSaved(_ account: String) throws -> Bool {
    let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: "StableBar", kSecAttrAccount: account] as CFDictionary
    let status = SecItemCopyMatching(query, nil)
    if status == errSecItemNotFound { return false }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    return true
}

func savePackageSecret(_ value: String, account: String) throws {
    let item = [kSecClass: kSecClassGenericPassword, kSecAttrService: "StableBar", kSecAttrAccount: account] as [CFString: Any]
    var status: OSStatus
    if value.isEmpty {
        status = SecItemDelete(item as CFDictionary)
        if status == errSecItemNotFound { status = errSecSuccess }
    } else {
        let data = [kSecValueData: Data(value.utf8)] as [CFString: Any]
        status = SecItemUpdate(item as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(item.merging(data) { $1 } as CFDictionary, nil) }
    }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
}

/// Whether the Keychain holds any package or source token, read without asking for access to them.
func packageSecretsExist() -> Bool {
    let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: "StableBar", kSecReturnAttributes: true] as CFDictionary
    return SecItemCopyMatching(query, nil) == errSecSuccess
}

/// Deletes every token of package `id`, also one that only an earlier version asked for.
func deletePackageSecrets(of id: String) throws {
    let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: "StableBar", kSecReturnAttributes: true,
                 kSecMatchLimit: kSecMatchLimitAll] as CFDictionary
    var items: CFTypeRef?
    let status = SecItemCopyMatching(query, &items)
    if status == errSecItemNotFound { return }
    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    for case let account as String in (items as! [[CFString: Any]]).map({ $0[kSecAttrAccount] }) where account.hasPrefix("\(id)/") {
        try savePackageSecret("", account: account)
    }
}

/// Deletes every package and source token, for Uninstall.
func deletePackageSecrets() throws {
    let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: "StableBar"] as CFDictionary
    // macOS can delete one matching item per call, so repeat until none is left.
    for _ in 0..<1000 {
        let status = SecItemDelete(query)
        if status == errSecItemNotFound { return }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
