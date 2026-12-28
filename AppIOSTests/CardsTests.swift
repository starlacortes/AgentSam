import XCTest
@testable import AgentSamiOS

final class CardsDecodingTests: XCTestCase {
    func testDecodesEveryTemplateFromAMessage() {
        let message = CardSamples.message(["cards": [
            CardSamples.stats, CardSamples.lineChart, CardSamples.barChart, CardSamples.comparison,
            CardSamples.ranking, CardSamples.steps, CardSamples.timeline, CardSamples.summary, CardSamples.callout,
        ]])
        XCTAssertEqual(message.cards.map(\.template), ["stats", "chart", "chart", "comparison", "ranking", "steps", "timeline", "summary", "callout"])
        XCTAssertTrue(message.cards.allSatisfy(\.isDrawable))
        XCTAssertEqual(message.cards[0].items[0].tone, "good")
        XCTAssertEqual(message.cards[1].items.last?.number, 1410)
        XCTAssertEqual(message.cards[3].highlight, 0)
        XCTAssertEqual(message.cards[3].rows[1].values, ["18 h", "14 h", "11 h"])
        XCTAssertEqual(message.cards[8].tone, "warning")
    }

    func testUnknownOrBrokenCardsDoNotBreakTheMessage() {
        let message = CardSamples.message([
            "text": "Here you go.",
            "cards": [
                ["template": "hologram", "title": "From a newer server"],
                ["title": "No template at all"],
                ["template": "stats", "items": "not a list"],
                CardSamples.summary,
            ],
            "choice": ["questions": "broken"],
        ])
        XCTAssertEqual(message.text, "Here you go.")
        XCTAssertEqual(message.cards.map(\.template), ["hologram", "stats", "summary"])
        XCTAssertFalse(message.cards[0].isDrawable, "An unknown template is skipped, not drawn")
        XCTAssertFalse(message.cards[1].isDrawable, "A card with no items has nothing to draw")
        XCTAssertNil(message.choice)
    }

    func testOlderMessagesWithoutCardsStillDecode() throws {
        let conversation = try decodeFixture(Conversation.self, name: "conversation")
        XCTAssertTrue(conversation.messages.allSatisfy { $0.cards.isEmpty && $0.choice == nil && $0.choiceReply == nil })
    }

    func testDecodesChoiceCardAndAnswers() throws {
        let asked = CardSamples.message(["choice": CardSamples.choice(state: "answered", answer: CardSamples.answer)])
        let card = try XCTUnwrap(asked.choice)
        XCTAssertEqual(card.id, CardSamples.choiceID)
        XCTAssertEqual(card.state, .answered)
        XCTAssertEqual(card.questions.map(\.id), ["where", "area", "plans"])
        XCTAssertEqual(card.questions[1].showIf, ChoiceCard.Condition(question: "where", anyOf: ["Lisbon"]))
        XCTAssertEqual(card.answer?.summary, "Lisbon · Alfama · Dinner, A walk")

        let reply = CardSamples.message(["role": "user", "text": "My answers…", "choiceReply": CardSamples.answer])
        XCTAssertEqual(reply.choiceReply?.items.count, 3)
    }

    func testUnknownChoiceStateReadsAsClosed() throws {
        let message = CardSamples.message(["choice": CardSamples.choice(state: "snoozed")])
        XCTAssertEqual(message.choice?.state, .closed)
    }

    func testUnitsAndTrends() {
        XCTAssertEqual(CardFormat.withUnit("40", unit: "$"), "$40")
        XCTAssertEqual(CardFormat.withUnit("40", unit: "%"), "40%")
        XCTAssertEqual(CardFormat.withUnit("40", unit: "visits"), "40 visits")
        XCTAssertEqual(CardFormat.withUnit("40", unit: nil), "40")
        XCTAssertEqual(CardFormat.trend("+12%"), "arrow.up.right")
        XCTAssertEqual(CardFormat.trend("−3"), "arrow.down.right")
        XCTAssertNil(CardFormat.trend("flat"))
        XCTAssertEqual(CardFormat.number(1234.5, locale: Locale(identifier: "en_US")), "1,234.5")
        XCTAssertEqual(CardFormat.number(1234.5, locale: Locale(identifier: "es_ES")), "1234,5")
    }
}

final class ChoiceFlowTests: XCTestCase {
    private var card: ChoiceCard { CardSamples.message(["choice": CardSamples.choice()]).choice! }

    func testFollowUpShowsOnlyForItsAnswer() {
        var flow = ChoiceFlow(card: card)
        XCTAssertEqual(flow.visibleQuestions.map(\.id), ["where", "plans"])
        flow.choose(0, in: card.questions[0])
        XCTAssertEqual(flow.visibleQuestions.map(\.id), ["where", "area", "plans"])
        flow.choose(1, in: card.questions[0])
        XCTAssertEqual(flow.visibleQuestions.map(\.id), ["where", "plans"], "Porto hides the Lisbon question again")
    }

    func testOnePickReplacesAndSeveralToggle() {
        var flow = ChoiceFlow(card: card)
        flow.choose(0, in: card.questions[0])
        flow.choose(2, in: card.questions[0])
        XCTAssertEqual(flow.pick(card.questions[0]).picked, [2])
        let plans = card.questions[2]
        flow.choose(2, in: plans)
        flow.choose(0, in: plans)
        flow.choose(2, in: plans)
        XCTAssertEqual(flow.pick(plans).picked, [0])
        flow.choose(9, in: plans)
        XCTAssertEqual(flow.pick(plans).picked, [0], "An option that isn't there is ignored")
    }

    func testOwnWordsReplaceAOnePick() {
        var flow = ChoiceFlow(card: card)
        let question = card.questions[0]
        flow.choose(1, in: question)
        flow.toggleOther(in: question)
        XCTAssertFalse(flow.isAnswered(question), "An empty box is not an answer")
        flow.setOther("  Madrid, by train  ", in: question)
        XCTAssertTrue(flow.isAnswered(question))
        XCTAssertFalse(flow.isOn(1, in: question))
        XCTAssertEqual(flow.label(for: question), "Madrid, by train")
        XCTAssertEqual(flow.reply.answers.first, ChoiceReply.Pick(question: "where", picked: [], other: "Madrid, by train"))
    }

    func testReplyAndWordsMatchTheWeb() {
        var flow = ChoiceFlow(card: card)
        XCTAssertFalse(flow.isComplete)
        flow.choose(0, in: card.questions[0])
        flow.choose(0, in: card.questions[1])
        flow.choose(2, in: card.questions[2])
        flow.choose(0, in: card.questions[2])
        XCTAssertTrue(flow.isComplete)
        XCTAssertEqual(flow.reply, ChoiceReply(cardID: CardSamples.choiceID, answers: [
            .init(question: "where", picked: [0], other: nil),
            .init(question: "area", picked: [0], other: nil),
            .init(question: "plans", picked: [0, 2], other: nil),
        ]))
        XCTAssertEqual(flow.answerText, "Where should we go? → Lisbon\nWhich part of Lisbon? → Alfama\nWhat should I plan? → Dinner, A walk")

        // Switching to Porto drops the Lisbon answer from what is sent.
        flow.choose(1, in: card.questions[0])
        XCTAssertEqual(flow.reply.answers.map(\.question), ["where", "plans"])
    }

    func testOwnWordsAreCapped() {
        var flow = ChoiceFlow(card: card)
        let question = card.questions[0]
        flow.toggleOther(in: question)
        flow.setOther(String(repeating: "a", count: 400), in: question)
        XCTAssertEqual(flow.pick(question).other.count, ChoiceFlow.maxOtherLength)
    }
}

final class ChoiceSendingTests: XCTestCase {
    private let baseURL = URL(string: "https://ada.example.test")!

    func testSendChoiceBodyMatchesTheWeb() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: try fixtureData("conversation"), statusCode: 202))]
        let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", language: .english, httpClient: http)
        let id = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!
        let reply = ChoiceReply(cardID: CardSamples.choiceID, answers: [.init(question: "where", picked: [], other: "Madrid")])

        _ = try await client.sendChoice(reply, text: "Where should we go? → Madrid", conversationID: id, spoken: false)

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertTrue(request.url?.path.hasSuffix("/api/conversations/\(id.uuidString)/messages") == true)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(object["text"] as? String, "Where should we go? → Madrid")
        XCTAssertEqual(object["device"] as? String, "phone")
        XCTAssertNil(object["spoken"], "A tapped answer in the chat is not a spoken message")
        let choice = try XCTUnwrap(object["choice"] as? [String: Any])
        XCTAssertEqual((choice["cardID"] as? String)?.lowercased(), CardSamples.choiceID.uuidString.lowercased())
        let answers = try XCTUnwrap(choice["answers"] as? [[String: Any]])
        XCTAssertEqual(answers.first?["question"] as? String, "where")
        XCTAssertEqual(answers.first?["picked"] as? [Int], [])
        XCTAssertEqual(answers.first?["other"] as? String, "Madrid")
    }

    func testSpokenChoiceIsMarkedSpoken() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: try fixtureData("conversation"), statusCode: 202))]
        let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", httpClient: http)
        _ = try await client.sendChoice(ChoiceReply(cardID: CardSamples.choiceID, answers: []), text: "x", conversationID: UUID(), spoken: true)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(http.requests.first?.httpBody)) as? [String: Any])
        XCTAssertEqual(object["spoken"] as? Bool, true)
    }

    @MainActor
    func testModelSendsChoiceOnceAndShowsTheAnsweredConversation() async {
        let asked = makeConversation(messages: [CardSamples.message(["text": "Pick one.", "choice": CardSamples.choice()])])
        let answered = makeConversation(messages: asked.messages + [CardSamples.message(["role": "user", "text": "My answers", "choiceReply": CardSamples.answer])])
        let client = FakeChoiceClient(conversation: asked, answered: answered)
        let model = ConversationModel(conversationID: asked.id, client: client)
        await model.start()
        model.draft = "Something I was typing"

        let reply = ChoiceReply(cardID: CardSamples.choiceID, answers: [.init(question: "where", picked: [0])])
        async let first: Void = model.sendChoice(reply, text: "Where should we go? → Lisbon")
        async let second: Void = model.sendChoice(reply, text: "Where should we go? → Lisbon")
        _ = await (first, second)

        XCTAssertEqual(client.sentChoices, [reply], "A double tap sends once")
        XCTAssertEqual(client.sentTexts, ["Where should we go? → Lisbon"])
        XCTAssertEqual(model.conversation, answered)
        XCTAssertEqual(model.draft, "Something I was typing", "Answering a card leaves the draft alone")
    }

    @MainActor
    func testAnsweredCardConflictShowsTheServerReason() async {
        let asked = makeConversation(messages: [CardSamples.message(["choice": CardSamples.choice()])])
        let client = FakeChoiceClient(conversation: asked, answered: asked)
        client.choiceError = AdaAPIError.conflict("This card was already answered. Write a message to change your answer.")
        let model = ConversationModel(conversationID: asked.id, client: client)
        await model.start()
        await model.sendChoice(ChoiceReply(cardID: CardSamples.choiceID, answers: []), text: "x")
        XCTAssertEqual(model.errorMessage, "This card was already answered. Write a message to change your answer.")
    }
}

/// A chat client that also answers choice cards, recording what was sent.
private final class FakeChoiceClient: AdaAPIClientProtocol, AdaChoiceAPI, @unchecked Sendable {
    let conversation: Conversation
    let answered: Conversation
    var sentChoices: [ChoiceReply] = []
    var sentTexts: [String] = []
    var choiceError: Error?

    init(conversation: Conversation, answered: Conversation) {
        self.conversation = conversation
        self.answered = answered
    }

    func me() async throws -> Me { makeMe() }
    func conversations() async throws -> [ConversationSummary] { [] }
    func createConversation(projectName: String) async throws -> Conversation { conversation }
    func conversation(id: UUID) async throws -> Conversation { sentChoices.isEmpty ? conversation : answered }
    func sendMessage(_ text: String, conversationID: UUID, timeZone: String) async throws -> Conversation { throw AdaAPIError.invalidResponse }
    func sendMessage(_ text: String, conversationID: UUID, timeZone: String, attachments: MessageAttachments) async throws -> Conversation { throw AdaAPIError.invalidResponse }
    func stopConversation(id: UUID) async throws {}
    func uploadPhoto(_ data: Data, conversationID: UUID) async throws -> String { "" }
    func uploadProjectFile(_ data: Data, name: String, conversationID: UUID) async throws -> String { "" }

    func sendChoice(_ reply: ChoiceReply, text: String, conversationID: UUID, spoken: Bool) async throws -> Conversation {
        if let choiceError { throw choiceError }
        sentChoices.append(reply)
        sentTexts.append(text)
        try await Task.sleep(for: .milliseconds(30))
        return answered
    }
}

/// The cards' words have Spanish, with the same placeholders.
final class CardsLocalizationTests: XCTestCase {
    func testEveryCardStringHasSpanish() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AppIOS/Resources/Cards.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = try XCTUnwrap(json?["strings"] as? [String: Any])
        XCTAssertGreaterThan(strings.count, 30)
        let regex = try NSRegularExpression(pattern: "%(lld|ld|d|@)")
        func specifiers(_ text: String) -> [String] {
            regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }
        }
        for (key, entry) in strings {
            let unit = (((entry as? [String: Any])?["localizations"] as? [String: Any])?["es"] as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = try XCTUnwrap(unit?["value"] as? String, "No Spanish for \"\(key)\"")
            XCTAssertFalse(value.isEmpty)
            XCTAssertEqual(specifiers(value), specifiers(key), "Placeholders differ for \"\(key)\"")
        }
    }

    func testBuiltAppCarriesSpanishCards() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj"))
        let spanish = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(spanish.localizedString(forKey: "Send answers", value: nil, table: "Cards"), "Enviar respuestas")
        XCTAssertEqual(spanish.localizedString(forKey: "%lld of %lld", value: nil, table: "Cards"), "%lld de %lld")
    }

    func testEveryKeyTheCodeUsesIsInTheCatalog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("AppIOS/Resources/Cards.xcstrings"))) as? [String: Any]
        let keys = Set((catalog?["strings"] as? [String: Any] ?? [:]).keys)
        let folder = root.appendingPathComponent("AppIOS")
        let regex = try NSRegularExpression(pattern: #"cardText\("((?:[^"\\]|\\.)*)"\)"#)
        let interpolation = try NSRegularExpression(pattern: #"\\\(([^()]|\([^()]*\))*\)"#)
        var used: Set<String> = []
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                var key = (source as NSString).substring(with: match.range(at: 1))
                // Counts and numbers interpolate as %lld, everything else as %@.
                for found in interpolation.matches(in: key, range: NSRange(key.startIndex..., in: key)).reversed() {
                    let expression = (key as NSString).substring(with: found.range)
                    let isNumber = expression.contains("+ 1") || expression.contains(".count") || expression.contains("(done)")
                    key = (key as NSString).replacingCharacters(in: found.range, with: isNumber ? "%lld" : "%@")
                }
                used.insert(key)
            }
        }
        XCTAssertFalse(used.isEmpty)
        XCTAssertEqual(used.subtracting(keys), [], "Keys used in code but missing from Cards.xcstrings")
    }
}
