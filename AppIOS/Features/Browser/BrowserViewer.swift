import Foundation
import WebKit

/// What the live picture tells the app.
enum BrowserViewerEvent: Equatable {
    case connected
    case disconnected
    /// The display refused the VNC password.
    case refused
}

/// The live picture of Ada's browser. `BrowserViewer` is the real one; tests use a fake.
@MainActor
protocol BrowserViewing: AnyObject {
    var onEvent: ((BrowserViewerEvent) -> Void)? { get set }
    /// Loads the viewer page as one of the server's own pages. Returns once it is ready.
    func load(serverURL: URL) async
    /// True when the viewer already holds a browser session for the server.
    func hasSession() async -> Bool
    /// Signs in with the person's Ada password. Returns nil when it worked, else why not.
    func signIn(email: String, password: String) async -> String?
    func signOut() async
    func connect(password: String, viewOnly: Bool) async
    func setViewOnly(_ viewOnly: Bool)
    func type(_ text: String)
    func disconnect()
}

/// Draws Ada's browser with noVNC in a web view, like the web app.
///
/// The server only streams the live picture to a browser session from its own pages: app tokens are
/// refused, because whoever holds the stream sees everything in the window. So the viewer page is
/// loaded with the server as its address, and the person signs in to it once with their Ada password.
/// The session cookie stays in the app's web data for 14 days, like the web app's; the password is
/// never kept.
@MainActor
final class BrowserViewer: NSObject, BrowserViewing {
    let webView: WKWebView
    var onEvent: ((BrowserViewerEvent) -> Void)?

    private var loadedURL: URL?
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var isLoaded = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.suppressesIncrementalRendering = false
        let controller = WKUserContentController()
        configuration.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        controller.add(WeakScriptHandler(self), name: "ada")
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        // VoiceOver can't read a remote picture: the sheet around it describes what is going on.
        webView.accessibilityElementsHidden = true
        #if DEBUG
        webView.isInspectable = true
        #endif
    }

    deinit {
        let webView = webView
        Task { @MainActor in webView.configuration.userContentController.removeScriptMessageHandler(forName: "ada") }
    }

    func load(serverURL: URL) async {
        if loadedURL == serverURL, isLoaded { return }
        isLoaded = false
        loadedURL = serverURL
        webView.loadHTMLString(Self.page(), baseURL: serverURL)
        await withCheckedContinuation { continuation in
            if isLoaded { continuation.resume() } else { loadWaiters.append(continuation) }
        }
    }

    func hasSession() async -> Bool {
        (try? await webView.callAsyncJavaScript("return await window.adaViewer.hasSession()", contentWorld: .page)) as? Bool ?? false
    }

    func signIn(email: String, password: String) async -> String? {
        do {
            let reason = try await webView.callAsyncJavaScript(
                "return await window.adaViewer.signIn(email, password)",
                arguments: ["email": email, "password": password],
                contentWorld: .page
            ) as? String ?? ""
            return reason.isEmpty ? nil : reason
        } catch {
            return error.localizedDescription
        }
    }

    func signOut() async {
        _ = try? await webView.callAsyncJavaScript("return await window.adaViewer.signOut()", contentWorld: .page)
    }

    func connect(password: String, viewOnly: Bool) async {
        _ = try? await webView.callAsyncJavaScript(
            "return await window.adaViewer.connect(password, viewOnly)",
            arguments: ["password": password, "viewOnly": viewOnly],
            contentWorld: .page
        )
    }

    func setViewOnly(_ viewOnly: Bool) {
        Task { _ = try? await webView.callAsyncJavaScript("return window.adaViewer.setViewOnly(v)", arguments: ["v": viewOnly], contentWorld: .page) }
    }

    func type(_ text: String) {
        Task { _ = try? await webView.callAsyncJavaScript("return window.adaViewer.type(text)", arguments: ["text": text], contentWorld: .page) }
    }

    func disconnect() {
        Task { _ = try? await webView.callAsyncJavaScript("return window.adaViewer && window.adaViewer.disconnect()", contentWorld: .page) }
    }

    fileprivate func received(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        switch type {
        case "loaded":
            isLoaded = true
            let waiters = loadWaiters
            loadWaiters.removeAll()
            waiters.forEach { $0.resume() }
        case "connected": onEvent?(.connected)
        case "disconnected": onEvent?(.disconnected)
        case "refused": onEvent?(.refused)
        default: break
        }
    }

    /// The viewer page: noVNC and the viewer script, inlined so the page needs nothing from the server
    /// but the sign-in and the stream.
    static func page(bundle: Bundle = .main) -> String {
        func script(_ name: String) -> String {
            guard let url = bundle.url(forResource: name, withExtension: "js"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
            return text.replacingOccurrences(of: "</script", with: "<\\/script")
        }
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>
        html, body { margin: 0; height: 100%; background: transparent; overflow: hidden; -webkit-user-select: none; -webkit-touch-callout: none; }
        #screen { position: absolute; inset: 0; }
        #screen canvas { border-radius: 10px; }
        </style></head>
        <body><div id="screen"></div>
        <script type="module">\(script("novnc.bundle"))</script>
        <script type="module">\(script("browser-viewer"))</script>
        </body></html>
        """
    }
}

/// Keeps the web view's message handler from holding the viewer alive.
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var viewer: BrowserViewer?
    init(_ viewer: BrowserViewer) { self.viewer = viewer }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { viewer?.received(body) }
    }
}
