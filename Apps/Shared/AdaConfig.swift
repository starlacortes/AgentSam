import Foundation

/// Where Ada lives, and what counts as "the same server". Kept free of UI so it can be tested on its own.
enum AdaConfig {
    static let serverURLKey = "ada.serverURL"

    /// Turns what someone typed into a server address, or nil when it can't be one.
    /// A bare host gets `https://` (or `http://` for this device and `.local` names); other schemes are refused.
    static func normalize(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = (isLocalHost(trimmed) ? "http://" : "https://") + trimmed }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else { return nil }
        switch scheme {
        case "https": break
        case "http": guard isLocalHost(host) else { return nil }
        default: return nil
        }
        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }

    /// True for this device and for `.local` network names, the only hosts allowed to use plain http.
    static func isLocalHost(_ text: String) -> Bool {
        let withoutScheme = text.lowercased().components(separatedBy: "://").last ?? ""
        let host = withoutScheme.split(whereSeparator: { $0 == ":" || $0 == "/" }).first.map(String.init) ?? ""
        return host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".local")
    }

    /// Whether `url` is on the same site (scheme, host and port) as the server.
    static func isSameServer(_ url: URL, as server: URL) -> Bool {
        guard let host = url.host?.lowercased(), let serverHost = server.host?.lowercased() else { return false }
        return host == serverHost
            && url.scheme?.lowercased() == server.scheme?.lowercased()
            && effectivePort(url) == effectivePort(server)
    }

    private static func effectivePort(_ url: URL) -> Int {
        if let port = url.port { return port }
        return url.scheme?.lowercased() == "http" ? 80 : 443
    }

    /// Google's sign-in page, which Ada opens in the system browser because Google refuses embedded web views.
    static func isGoogleSignIn(_ url: URL) -> Bool {
        url.host?.lowercased() == "accounts.google.com"
    }

    /// The address baked in at build time (`ADA_SERVER_URL`), if any.
    static var bundledServerURL: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "AdaServerURL") as? String,
              !text.contains("$(") else { return nil }
        return normalize(text)
    }

    /// A file name that is safe to create in a folder of our own.
    static func safeFilename(_ suggested: String) -> String {
        let name = (suggested as NSString).lastPathComponent
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "." || name == ".." ? "download" : name
    }
}
