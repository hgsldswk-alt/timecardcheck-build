import Foundation
import Security

actor TrialMarker {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.hgsldswk.timecardcheck",
        kSecAttrAccount as String: "trial-v1"
    ]

    func read() -> Entitlement? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data
        else { return nil }
        return try? JSONDecoder().decode(Entitlement.self, from: data)
    }

    func save(_ entitlement: Entitlement) {
        guard let data = try? JSONEncoder().encode(entitlement) else { return }
        let values: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, values as CFDictionary) == errSecItemNotFound {
            let item = query.merging(values) { _, new in new }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, new in new }
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
