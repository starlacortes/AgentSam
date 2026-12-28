import XCTest
import SwiftUI
@testable import AgentSamiOS

/// Saves screenshots of Ada's cards in the chat, for design review. Skipped unless ADA_CARD_SCREENSHOTS
/// names a folder (pass TEST_RUNNER_ADA_CARD_SCREENSHOTS to xcodebuild). Run with `-testLanguage es`
/// for the Spanish set; file names carry the language.
@MainActor
final class CardsScreenshots: XCTestCase {
    func testScreenshots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["ADA_CARD_SCREENSHOTS"], !folder.isEmpty else {
            throw XCTSkip("Set ADA_CARD_SCREENSHOTS to save screenshots.")
        }
        let output = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let language = AppLanguage.preferred.rawValue
        let es = language == "es"

        func user(_ text: String) -> ConversationMessage { CardSamples.message(["role": "user", "text": text]) }
        func ada(_ text: String, cards: [[String: Any]] = [], choice: [String: Any]? = nil) -> ConversationMessage {
            var json: [String: Any] = ["text": text, "cards": cards]
            if let choice { json["choice"] = choice }
            return CardSamples.message(json)
        }
        let active = ChoiceCardContext(active: true, busy: false, answer: { _, _ in })
        var picks: [String: ChoicePick] = [:]
        picks["where"] = ChoicePick(picked: [0])
        picks["area"] = ChoicePick(picked: [0])
        picks["plans"] = ChoicePick(picked: [0, 2])

        let shots: [(String, [ConversationMessage], DynamicTypeSize, (picks: [String: ChoicePick], reviewing: Bool)?)] = [
            ("1-stats-chart", [
                user(es ? "¿Cómo va diciembre?" : "How is December going?"),
                ada(es ? "Diciembre va bien: los ingresos suben un **12 %** y las visitas siguen creciendo." : "December is going well: revenue is up **12%** and visits keep climbing.", cards: [CardSamples.stats, CardSamples.lineChart]),
            ], .large, nil),
            ("2-comparison-ranking", [
                ada(es ? "La Air 13 es la que mejor encaja: más batería y menos peso." : "The Air 13 fits best: the longest battery and the lightest.", cards: [CardSamples.comparison, CardSamples.ranking]),
            ], .large, nil),
            ("3-steps-timeline", [
                ada(es ? "La mudanza va por la mitad. Te aviso cuando cambie el DNS." : "The move is halfway done. I'll tell you when DNS switches over.", cards: [CardSamples.steps, CardSamples.timeline]),
            ], .large, nil),
            ("4-summary-bars-callout", [
                ada(es ? "Todo reservado. Una cosa importante antes de viajar:" : "All booked. One thing to check before you go:", cards: [CardSamples.summary, CardSamples.barChart, CardSamples.callout]),
            ], .large, nil),
            ("5-choice-question", [
                user(es ? "Planea mi fin de semana" : "Plan my weekend"),
                ada(es ? "Un par de preguntas rápidas:" : "A couple of quick questions:", choice: CardSamples.choice()),
            ], .large, nil),
            ("6-choice-review", [
                ada(es ? "Un par de preguntas rápidas:" : "A couple of quick questions:", choice: CardSamples.choice()),
            ], .large, (picks, true)),
            ("7-choice-answered", [
                ada(es ? "Un par de preguntas rápidas:" : "A couple of quick questions:", choice: CardSamples.choice(state: "answered", answer: CardSamples.answer)),
                CardSamples.message(["role": "user", "text": "My answers", "choiceReply": CardSamples.answer]),
                ada(es ? "Perfecto: cena en Alfama el sábado y un paseo por el río el domingo." : "Perfect: dinner in Alfama on Saturday and a river walk on Sunday."),
            ], .large, nil),
            ("8-large-text", [
                ada(es ? "Resumen:" : "Here's the summary:", cards: [CardSamples.stats, CardSamples.comparison]),
            ], .accessibility2, nil),
        ]
        for (name, messages, size, showcase) in shots {
            let lastID = messages.last?.id
            let view = ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(messages) { message in
                        if let showcase, message.choice != nil {
                            HStack(alignment: .top, spacing: 10) {
                                AdaAvatar()
                                VStack(alignment: .leading, spacing: 8) {
                                    MarkdownView(source: message.text).foregroundStyle(AdaTheme.ink)
                                    ChoiceCardView(card: message.choice!, context: active, showcase: showcase)
                                }
                            }
                        } else {
                            MessageView(message: message, choice: message.id == lastID && message.choice?.state == .pending ? active : nil)
                        }
                    }
                }
                .padding(16)
            }
            .background(AdaTheme.background)
            .dynamicTypeSize(size)
            let image = try await render(view)
            try image.pngData()?.write(to: output.appendingPathComponent("cards-\(language)-\(name).png"))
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
        // Let bars grow and charts lay out.
        try await Task.sleep(for: .milliseconds(1200))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        return image
    }
}
