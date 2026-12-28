import Foundation

enum ServerURLValidationError: LocalizedError, Equatable {
    case empty
    case invalid
    case insecureRemoteServer

    var errorDescription: String? {
        switch self {
        case .empty:
            String(localized: "Enter your Ada server address.")
        case .invalid:
            String(localized: "Enter a valid server address without a path, query, or embedded credentials.")
        case .insecureRemoteServer:
            String(localized: "Use HTTPS for your Ada server. Plain HTTP is available only for local development.")
        }
    }
}

enum ServerURLValidator {
    static func normalize(_ rawValue: String, allowsLocalHTTP: Bool) throws -> URL {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw ServerURLValidationError.empty }
        while value.hasSuffix("/") { value.removeLast() }
        if !value.contains("://") { value = "https://\(value)" }

        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty,
              let url = components.url else {
            throw ServerURLValidationError.invalid
        }

        if scheme == "http" {
            let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
            guard allowsLocalHTTP && isLocal else { throw ServerURLValidationError.insecureRemoteServer }
        } else if scheme != "https" {
            throw ServerURLValidationError.invalid
        }

        return url
    }
}

protocol ServerURLStore {
    func readServerURL() -> String?
    func saveServerURL(_ value: String)
}

struct UserDefaultsServerURLStore: ServerURLStore {
    private let defaults: UserDefaults
    private let key = "agentsam.server.url"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func readServerURL() -> String? {
        defaults.string(forKey: key)
    }

    func saveServerURL(_ value: String) {
        defaults.set(value, forKey: key)
    }
}
