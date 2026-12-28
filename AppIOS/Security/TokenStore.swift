import Foundation
import Security

protocol TokenStore {
    func readToken() throws -> String?
    func saveToken(_ token: String) throws
    func removeToken() throws
}

enum TokenStoreError: LocalizedError, Equatable {
    case unexpectedData
    case unhandledStatus(Int32)

    var errorDescription: String? {
        switch self {
        case .unexpectedData:
            String(localized: "The saved app token could not be read.")
        case .unhandledStatus:
            String(localized: "The Keychain could not save or read the app token.")
        }
    }
}

struct KeychainTokenStore: TokenStore {
    private let service: String
    private let account: String

    init(service: String = "local.agentsam.server", account: String = "ios.personal-token") {
        self.service = service
        self.account = account
    }

    func readToken() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw TokenStoreError.unhandledStatus(status) }
        guard let data = item as? Data, let token = String(data: data, encoding: .utf8) else {
            throw TokenStoreError.unexpectedData
        }
        return token
    }

    func saveToken(_ token: String) throws {
        let data = Data(token.utf8)
        let status = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw TokenStoreError.unhandledStatus(status) }

        var item = baseQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw TokenStoreError.unhandledStatus(addStatus) }
    }

    func removeToken() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw TokenStoreError.unhandledStatus(status)
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
