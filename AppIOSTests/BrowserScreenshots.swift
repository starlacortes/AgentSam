import XCTest
import SwiftUI
@testable import AgentSamiOS

/// Saves screenshots of Ada's browser in each state, for design review. Skipped unless
/// ADA_BROWSER_SCREENSHOTS names a folder (pass TEST_RUNNER_ADA_BROWSER_SCREENSHOTS to xcodebuild).
/// Run once more with `-testLanguage es` for the Spanish set.
@MainActor
final class BrowserScreenshots: XCTestCase {
    func testScreenshots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["ADA_BROWSER_SCREENSHOTS"], !folder.isEmpty else {
            throw XCTSkip("Set ADA_BROWSER_SCREENSHOTS to save screenshots.")
        }
        let output = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let language = AppLanguage.preferred.rawValue
        let fixture = BrowserFixture()
        let chat = try fixture.conversation(status: "running", usedBrowser: true, steps: [("Opening github.com in my browser", "done"), ("Looking for “notifications” on the page", "working")])
        let spanish = AppLanguage.preferred == .spanish
        let busy = BrowserActivity(
            replyID: fixture.replyID,
            step: spanish ? "Buscando “notificaciones” en la página" : "Looking for “notifications” on the page",
            site: "github.com"
        )
        let approval = FakeBrowserActions(conversationID: fixture.conversationID).browserAction

        let shots: [(String, Bool, DynamicTypeSize, (BrowserModel) -> Void)] = [
            ("1-watching-half", false, .large, { $0.showcase(phase: .live, activity: busy) }),
            ("2-approval-half", false, .large, { $0.showcase(phase: .live, activity: busy, approvals: [approval]) }),
            ("3-you-in-control", true, .large, { $0.showcase(phase: .live, control: .person, activity: busy) }),
            ("4-sign-in", true, .large, { $0.showcase(phase: .signIn, activity: .none) }),
            ("5-chat-strip", false, .large, { $0.showcase(phase: .closed, activity: busy, presented: false) }),
            ("6-done-countdown", false, .large, { $0.showcase(phase: .live, activity: .none, countdown: 7) }),
            ("7-paused-large-type", true, .accessibility2, { $0.showcase(phase: .live, control: .paused, activity: busy) }),
        ]
        for (name, full, typeSize, setUp) in shots {
            let model = fixture.model(api: FakeBrowserAPI(), viewer: FakeBrowserViewer(session: true))
            setUp(model)
            let scene = BrowserScreenshotScene(model: model, conversation: chat, full: full)
                .dynamicTypeSize(typeSize)
            let image = try await render(scene)
            try image.pngData()?.write(to: output.appendingPathComponent("browser-\(name)-\(language).png"))
        }
    }

    private func render(_ view: some View) async throws -> UIImage {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = .dark
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(900))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        return image
    }
}

/// The chat with the browser sheet over it, drawn without presenting a real sheet so it can be captured.
private struct BrowserScreenshotScene: View {
    let model: BrowserModel
    let conversation: Conversation
    let full: Bool
    @State private var detent: PresentationDetent = BrowserDock.halfDetent

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(conversation.messages) { MessageView(message: $0) }
                        }
                        .padding(16)
                    }
                    .background(AdaTheme.background)
                    .navigationTitle("Browsing")
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if model.showsMiniStrip {
                            BrowserMiniStrip(glance: model.glance) {}
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Image(systemName: "macwindow").foregroundStyle(AdaTheme.accent)
                        }
                    }
                }
                if model.isPresented {
                    Color.black.opacity(full ? 0.5 : 0.15).ignoresSafeArea()
                    BrowserSheet(model: model, detent: $detent)
                        .frame(height: proxy.size.height * (full ? 0.94 : 0.58) + proxy.safeAreaInsets.bottom)
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .continuous))
                        .overlay(alignment: .top) {
                            Capsule().fill(Color.white.opacity(0.3)).frame(width: 36, height: 5).padding(.top, 6)
                        }
                }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .preferredColorScheme(.dark)
        .tint(AdaTheme.accent)
        .onAppear { detent = full ? .large : BrowserDock.halfDetent }
    }
}
