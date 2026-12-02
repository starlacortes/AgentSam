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

    /// Files and text shared to Ada from other apps (iPhone share sheet), waiting for the page. Nil on Mac.
    let shareInbox: AdaShareInbox?
    /// True while Ada's own page is fully loaded, so shares can be handed to it.
    var pageReady = false
    /// Shares already handed to the page now showing; the page keeps them until it attaches them.
    var sharesGivenToPage = Set<String>()
    private var deliveringShares = false

    init(defaults: UserDefaults = .standard, shareInbox: AdaShareInbox? = AdaShareInbox.shared()) {
        self.defaults = defaults
        self.shareInbox = shareInbox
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
        deliverShares()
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

    // MARK: Shared from other apps

    /// Hands anything shared from another app to Ada's page, which opens a new chat with it attached.
    /// Called when a page finishes loading, when the app comes to the front, and when the share extension opens it.
    /// A share stays in the inbox until the page reports it attached (`shareAttached`), so a reload or a sign-in
    /// in between does not lose it.
    func deliverShares() {
        guard let inbox = shareInbox, let webView, pageReady, !deliveringShares,
              let current = webView.url, isOwnServer(current) else { return }
        let waiting = inbox.pending().filter { !sharesGivenToPage.contains($0.id) }
        guard !waiting.isEmpty else { return }
        deliveringShares = true
        Task { @MainActor in
            defer { deliveringShares = false }
            for share in waiting {
                guard let payload = AdaModel.payload(for: share, in: inbox) else { inbox.remove(id: share.id); continue }
                do {
                    let answer = try await webView.callAsyncJavaScript(
                        "return window.adaShare ? window.adaShare.receive(share) : 'missing'",
                        arguments: ["share": payload], in: nil, contentWorld: .page)
                    // An older web app without the share hook: keep the share for a later visit.
                    if let text = answer as? String, text == "accepted" || text == "duplicate" { sharesGivenToPage.insert(share.id) }
                } catch {
                    return
                }
            }
        }
    }

    /// The page attached a share to the composer, so its files can go.
    func shareAttached(id: String) {
        sharesGivenToPage.remove(id)
        shareInbox?.remove(id: id)
    }

    /// A new page started showing (a reload, or another address): it holds no shares yet.
    func pageChanged() {
        pageReady = false
        sharesGivenToPage.removeAll()
    }

    /// The share as the page receives it: names, types and file contents in base64.
    static func payload(for share: AdaShareInbox.Share, in inbox: AdaShareInbox) -> [String: Any]? {
        var files: [[String: String]] = []
        for file in share.files {
            guard let url = inbox.url(of: file, in: share), let data = try? Data(contentsOf: url),
                  !data.isEmpty, data.count <= AdaShareInbox.maxFileBytes else { continue }
            files.append(["name": file.name, "type": file.type, "data": data.base64EncodedString()])
        }
        guard !files.isEmpty || !share.text.isEmpty else { return nil }
        return ["id": share.id, "text": share.text, "files": files]
    }
}
