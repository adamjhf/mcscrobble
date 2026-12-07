import Foundation
import Security

/// The app's secrets, kept as generic passwords in the login keychain.
enum Keychain {
    enum Item: String {
        case lastFMAPIKey = "lastfm.api-key"
        case lastFMSharedSecret = "lastfm.shared-secret"
        case lastFMSession = "lastfm.session"
    }

    private static let service = "McScrobble"

    /// Demo mode (`MCSCROBBLE_DEMO`) reads and writes nothing.
    private static let isDisabled = ProcessInfo.processInfo.environment["MCSCROBBLE_DEMO"] != nil

    private static func query(_ item: Item) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: item.rawValue]
    }

    static func data(_ item: Item) -> Data? {
        if isDisabled { return nil }
        var query = query(item)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func string(_ item: Item) -> String? {
        data(item).map { String(decoding: $0, as: UTF8.self) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func set(_ data: Data, for item: Item) {
        if isDisabled { return }
        delete(item)
        var attributes = query(item)
        attributes[kSecValueData] = data
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func set(_ string: String, for item: Item) {
        set(Data(string.utf8), for: item)
    }

    static func delete(_ item: Item) {
        if isDisabled { return }
        SecItemDelete(query(item) as CFDictionary)
    }
}
