import SwiftUI
import WebKit

/// What the app knows: which server to show, whether the page is loading or failed, and the web view itself
/// (so menu commands and the error screen can reload it).
@MainActor
final class AdaModel: ObservableObject {
    @Published private(set) var serverURL: URL?
    @Published var isChoosingServer = false
    @Published var isLoading = false
    @Published var loadError: String?
    /// How far the current page load has got, from 0 to 1.
    @Published var progress: Double = 0
    /// True once a page has started to show, so the opening splash can go away.
    @Published var hasLoaded = false
    /// Set when someone is sent to Google to sign in, so the page is refreshed when they come back.
    var reloadOnReturn = false

    private let defaults: UserDefaults
    weak var webView: WKWebView?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.string(forKey: AdaConfig.serverURLKey), let url = AdaConfig.normalize(saved) {
            serverURL = url
        } else {
            serverURL = AdaConfig.bundledServerURL
        }
    }

    /// Saves a typed address. Returns false when it isn't a usable address.
    @discardableResult
    func submitServer(_ text: String) -> Bool {
        guard let url = AdaConfig.normalize(text) else { return false }
        defaults.set(url.absoluteString, forKey: AdaConfig.serverURLKey)
        let unchanged = url == serverURL
        serverURL = url
        isChoosingServer = false
        // A new address is loaded by the web view itself; the same one typed again starts over.
        if unchanged { reload() } else { loadError = nil }
        return true
    }

    func askForServer() { isChoosingServer = true }

    /// Called whenever the app comes to the front: picks up an address changed in iOS Settings → Ada,
    /// and refreshes the page after a trip to the browser to sign in to Google.
    func returnedToApp() {
        syncServerFromDefaults()
        if reloadOnReturn {
            reloadOnReturn = false
            reload()
        }
    }

    private func syncServerFromDefaults() {
        let saved = (defaults.string(forKey: AdaConfig.serverURLKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty field means "use the built-in address"; one that isn't an address is left alone.
        let target = saved.isEmpty ? AdaConfig.bundledServerURL : AdaConfig.normalize(saved)
        guard saved.isEmpty || target != nil, target != serverURL else { return }
        serverURL = target
        loadError = nil
        hasLoaded = false
    }

    func reload() {
        guard let webView else { return }
        // After a failed first load there is no page to reload, so ask for the server's address again.
        let startOver = loadError != nil || webView.url == nil
        loadError = nil
        if startOver, let serverURL { webView.load(URLRequest(url: serverURL)) } else { webView.reload() }
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }

    func isOwnServer(_ url: URL) -> Bool {
        guard let serverURL else { return false }
        return AdaConfig.isSameServer(url, as: serverURL)
    }

    func isOwnHost(_ host: String) -> Bool {
        host.lowercased() == serverURL?.host?.lowercased()
    }
}
