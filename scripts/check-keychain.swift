import Foundation
import Security

SecKeychainSetUserInteractionAllowed(false)
let account = UUID().uuidString
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "org.nekopane.disposable-check",
    kSecAttrAccount as String: account
]
var item = query
item[kSecValueData as String] = Data("non-secret test".utf8)
let add = SecItemAdd(item as CFDictionary, nil)
if add == errSecSuccess {
    let removed = SecItemDelete(query as CFDictionary)
    guard removed == errSecSuccess else {
        print("Test item cleanup failed with status", removed)
        exit(2)
    }
}
print("Write status", add, "removed", add == errSecSuccess)
