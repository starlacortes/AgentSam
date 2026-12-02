import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#endif

/// Hosts Ada's web app. It handles what a plain web view leaves undone: the microphone for voice, links to
/// other sites, JavaScript dialogs, file pickers on Mac, downloads, and a crashed web process.
@MainActor
final class AdaWebCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private let model: AdaModel
    private var loadedURL: URL?
    private var downloadFiles: [ObjectIdentifier: URL] = [:]
    private var progressObservation: NSKeyValueObservation?

    init(model: AdaModel) { self.model = model }

    /// Reports how far the page has loaded, for the thin bar at the top.
    func observeProgress(of webView: WKWebView) {
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] web, _ in
            let value = web.estimatedProgress
            Task { @MainActor in self?.model.progress = value }
        }
    }

    /// Loads the server's address the first time, and again whenever it changes.
    func loadIfNeeded(into webView: WKWebView) {
        guard let url = model.serverURL, url != loadedURL else { return }
        loadedURL = url
        webView.load(URLRequest(url: url))
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload { decisionHandler(.download); return }
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["about", "blob", "data"].contains(scheme) { decisionHandler(.allow); return }
        if scheme == "http" || scheme == "https" {
            // Pages inside frames (the live browser view, for one) load as they are; only the app's own
            // window is kept on Ada's server.
            if navigationAction.targetFrame?.isMainFrame == false || model.isOwnServer(url) {
                decisionHandler(.allow)
                return
            }
        }
        // Another site (Google's sign-in page refuses embedded web views), a mail or phone link, or a store link.
        if AdaConfig.isGoogleSignIn(url) { model.reloadOnReturn = true }
        AdaPlatform.openExternally(url)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased(),
           disposition.hasPrefix("attachment") {
            decisionHandler(.download)
            return
        }
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        model.isLoading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        model.hasLoaded = true
        model.pageChanged()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        model.isLoading = false
        model.hasLoaded = true
        model.loadError = nil
        model.pageReady = true
        model.deliverShares()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(with: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(with: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // iOS ends the page's process when the app has been in the background a while. Bring Ada back.
        model.pageChanged()
        webView.reload()
    }

    private func fail(with error: Error) {
        model.isLoading = false
        let nsError = error as NSError
        // Cancelled loads and "this became a download" are not failures.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
        model.loadError = nsError.localizedDescription
    }

    // MARK: Windows, permissions and dialogs

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A link meant for a new tab: keep Ada's own pages in this window, send everything else to the browser.
        guard let url = navigationAction.request.url else { return nil }
        if model.isOwnServer(url) { webView.load(navigationAction.request) } else { AdaPlatform.openExternally(url) }
        return nil
    }

    @available(iOS 15.0, macOS 12.0, *)
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // Voice mode listens through the microphone. The system still asks the person the first time.
        decisionHandler(model.isOwnHost(origin.host) ? .grant : .deny)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        AdaPlatform.showDialog(message: message, confirm: false) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        AdaPlatform.showDialog(message: message, confirm: true, completion: completionHandler)
    }

    #if os(macOS)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.begin { response in completionHandler(response == .OK ? panel.urls : nil) }
    }
    #endif

    // MARK: Downloads

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ada-download-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            completionHandler(nil)
            return
        }
        let file = folder.appendingPathComponent(AdaConfig.safeFilename(suggestedFilename))
        downloadFiles[ObjectIdentifier(download)] = file
        completionHandler(file)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloadFiles.removeValue(forKey: ObjectIdentifier(download)) else { return }
        AdaPlatform.deliver(file)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloadFiles.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        AdaPlatform.showDialog(message: (error as NSError).localizedDescription, confirm: false) { _ in }
    }
}

/// Receives `{done: "<share id>"}` from Ada's page once a shared item is in the composer.
/// Holds the model weakly, because the web view's configuration keeps its message handlers alive.
@MainActor
final class AdaShareMessageHandler: NSObject, WKScriptMessageHandler {
    static let name = "adaShare"
    private weak var model: AdaModel?

    init(model: AdaModel) { self.model = model }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let model, message.frameInfo.isMainFrame, model.isOwnHost(message.frameInfo.securityOrigin.host),
              let body = message.body as? [String: Any], let id = body["done"] as? String else { return }
        model.shareAttached(id: id)
    }
}

enum AdaWebViewFactory {
    @MainActor
    static func make(coordinator: AdaWebCoordinator, model: AdaModel) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        // Ada's spoken replies start after a network call, so they can't count on a fresh tap.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        configuration.applicationNameForUserAgent = "AdaApp/\(version)"
        if model.shareInbox != nil {
            configuration.userContentController.add(AdaShareMessageHandler(model: model), name: AdaShareMessageHandler.name)
        }
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsBackForwardNavigationGestures = true
        #if DEBUG
        if #available(iOS 16.4, macOS 13.3, *) { webView.isInspectable = true }
        #endif

        #if os(iOS)
        let background = UIColor(red: 10 / 255, green: 16 / 255, blue: 13 / 255, alpha: 1)
        webView.isOpaque = false
        webView.backgroundColor = background
        webView.scrollView.backgroundColor = background
        webView.underPageBackgroundColor = background
        // The page lays itself out around the notch and home bar with env(safe-area-inset-*).
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #else
        webView.underPageBackgroundColor = NSColor(red: 10 / 255, green: 16 / 255, blue: 13 / 255, alpha: 1)
        #endif

        model.webView = webView
        coordinator.observeProgress(of: webView)
        return webView
    }
}

#if os(iOS)
struct AdaWebView: UIViewRepresentable {
    @ObservedObject var model: AdaModel

    func makeCoordinator() -> AdaWebCoordinator { AdaWebCoordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        AdaWebViewFactory.make(coordinator: context.coordinator, model: model)
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.loadIfNeeded(into: webView)
    }
}
#else
struct AdaWebView: NSViewRepresentable {
    @ObservedObject var model: AdaModel

    func makeCoordinator() -> AdaWebCoordinator { AdaWebCoordinator(model: model) }

    func makeNSView(context: Context) -> WKWebView {
        AdaWebViewFactory.make(coordinator: context.coordinator, model: model)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.loadIfNeeded(into: webView)
    }
}
#endif
