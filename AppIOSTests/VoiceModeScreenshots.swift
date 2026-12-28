import XCTest
import SwiftUI
@testable import AgentSamiOS

/// Saves a screenshot of voice mode in each state, for design review. Skipped unless
/// ADA_VOICE_SCREENSHOTS names a folder (pass TEST_RUNNER_ADA_VOICE_SCREENSHOTS to xcodebuild).
@MainActor
final class VoiceModeScreenshots: XCTestCase {
    func testScreenshots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["ADA_VOICE_SCREENSHOTS"], !folder.isEmpty else {
            throw XCTSkip("Set ADA_VOICE_SCREENSHOTS to save screenshots.")
        }
        let output = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let id = UUID()
        let api = FakeVoiceAPI(conversationID: id)
        api.sent = ["What's on my calendar today?"]
        let chat = try api.conversation(reply: ("You have two meetings today. The first is the design review at **10:00** with Marta, and the second is a call with the bank at **3:30**.", "complete"))

        let shots: [(String, AppLanguage, Conversation?, (VoiceModeModel) -> Void)] = [
            ("1-listening", .english, nil, { $0.showcase(phase: .listening, transcript: "What's on my calendar today") }),
            ("2-thinking", .english, nil, { $0.showcase(phase: .thinking, said: "What's on my calendar today?", activity: "Checking Google Calendar") }),
            ("3-speaking-chat", .english, chat, { $0.showcase(phase: .speaking, said: "What's on my calendar today?", canReplay: true, speakingLine: "You have two meetings today. The first is the design review at 10:00 with Marta.") }),
            ("8-approval", .english, chat, { $0.showcase(phase: .listening, canReplay: true, pendingAction: api.action(status: .pending)) }),
            ("9-approval-es", .spanish, chat, { $0.showcase(phase: .idle, canReplay: true, pendingAction: api.action(status: .pending)) }),
            ("4-replied-chat", .english, chat, { $0.showcase(phase: .idle, rest: .replied, said: "What's on my calendar today?", canReplay: true) }),
            ("5-error", .english, nil, { $0.showcase(phase: .idle, error: .errorHearing) }),
            ("6-ready-es", .spanish, nil, { $0.showcase(phase: .idle) }),
            ("7-listening-es", .spanish, nil, { $0.showcase(phase: .listening) }),
        ]
        for (name, language, conversation, setUp) in shots {
            let model = VoiceModeModel(conversationID: id, conversation: conversation, api: api, language: language, autoListen: false)
            setUp(model)
            let image = try await render(VoiceModeView(model: model))
            try image.pngData()?.write(to: output.appendingPathComponent("voice-\(name).png"))
            model.close()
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
        // Let the orb's animation run for a moment so it is mid-motion, like it looks live.
        try await Task.sleep(for: .milliseconds(1400))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        return image
    }
}
