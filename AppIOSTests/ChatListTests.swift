import XCTest
@testable import AgentSamiOS

/// The chat list's extras: day groups, search, unread marks, archive with undo, rename, delete,
/// and new chats that are saved only with their first message.
@MainActor
final class ChatListTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }()

    private func summary(_ title: String, project: String = "Personal", updated: Date, running: Bool = false, archivedAt: Date? = nil) -> ConversationSummary {
        ConversationSummary(id: UUID(), title: title, projectName: project, updatedAt: updated, running: running, archivedAt: archivedAt)
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    // MARK: Grouping and search

    func testGroupsByDayNewestFirst() {
        let now = date("2026-12-28T18:00:00Z")
        let chats = [
            summary("Older", updated: date("2026-10-03T12:00:00Z")),
            summary("Today", updated: date("2026-12-28T15:00:00Z")),
            summary("Yesterday", updated: date("2026-12-27T15:00:00Z")),
            summary("This week", updated: date("2026-12-23T15:00:00Z")),
            summary("This month", updated: date("2026-12-05T15:00:00Z")),
        ]

        let sections = ChatGrouping.byDay(chats, now: now, calendar: calendar)

        XCTAssertEqual(sections.map(\.conversations.first?.title), ["Today", "Yesterday", "This week", "This month", "Older"])
        XCTAssertEqual(sections.prefix(4).map(\.period), [.today, .yesterday, .week, .month])
        guard case .calendarMonth = sections.last?.period else { return XCTFail("Older chats go under their month") }
    }

    func testSearchMatchesEveryWordInTitleOrProjectIgnoringCaseAndAccents() {
        let now = Date()
        let chats = [
            summary("Reunión con el banco", updated: now),
            summary("Spring launch plan", project: "Launch", updated: now),
            summary("Groceries", updated: now),
        ]

        XCTAssertEqual(ChatGrouping.search(chats, query: "reunion BANCO").map(\.title), ["Reunión con el banco"])
        XCTAssertEqual(ChatGrouping.search(chats, query: "launch").map(\.title), ["Spring launch plan"])
        XCTAssertEqual(ChatGrouping.search(chats, query: "plan launch").map(\.title), ["Spring launch plan"])
        XCTAssertEqual(ChatGrouping.search(chats, query: "  ").count, 3)
        XCTAssertTrue(ChatGrouping.search(chats, query: "taxes").isEmpty)
    }

    func testProjectsPutPersonalFirstWithCounts() {
        let now = Date()
        let chats = [
            summary("A", project: "Launch", updated: now),
            summary("B", project: "Launch", updated: now.addingTimeInterval(-10)),
            summary("C", project: " ", updated: now.addingTimeInterval(-20)),
        ]

        let projects = ChatGrouping.projects(chats)

        XCTAssertEqual(projects.map(\.name), ["Personal", "Launch"])
        XCTAssertEqual(projects.map(\.count), [1, 2])
    }

    func testUntitledChatShowsAFriendlyTitle() {
        XCTAssertEqual(ChatGrouping.displayTitle("New conversation"), String(localized: "New conversation"))
        XCTAssertEqual(ChatGrouping.displayTitle("  "), String(localized: "New conversation"))
        XCTAssertEqual(ChatGrouping.displayTitle("Budget"), "Budget")
    }

    // MARK: Unread

    func testChatsStartReadAndTurnUnreadWhenTheyChangeAfterBeingSeen() {
        let defaults = UserDefaults(suiteName: "ChatListTests.\(UUID().uuidString)")!
        let start = Date()
        let state = ChatReadState(defaults: defaults, now: start)
        var chat = summary("Plan", updated: start.addingTimeInterval(-600))

        XCTAssertFalse(state.isUnread(chat), "Chats from before the feature start read")

        chat.updatedAt = start.addingTimeInterval(60)
        XCTAssertTrue(state.isUnread(chat), "A reply after the last look is unread")

        chat.running = true
        XCTAssertFalse(state.isUnread(chat), "A reply still being written isn't unread yet")
        chat.running = false

        state.markSeen(chat.id, at: start.addingTimeInterval(61))
        XCTAssertFalse(state.isUnread(chat))

        state.markUnread(chat.id)
        XCTAssertTrue(state.isUnread(chat))

        // The marks survive a relaunch.
        state.markSeen(chat.id, at: start.addingTimeInterval(120))
        let relaunched = ChatReadState(defaults: defaults, now: start.addingTimeInterval(9_999))
        XCTAssertFalse(relaunched.isUnread(chat))
    }

    // MARK: Archive, rename, delete

    func testFirstArchiveAsksHowLongToKeepThenArchivesAndUndoRestores() async {
        let api = FakeChatListAPI()
        let chat = makeConversation(title: "Venues")
        let list = await loadedList([chat.summary])
        let library = ChatLibrary(api: api, readState: ChatReadState(defaults: UserDefaults(suiteName: UUID().uuidString)!), sleep: { _ in try await Task.sleep(for: .seconds(60)) })

        await library.requestArchive(chat.summary, from: list)
        XCTAssertEqual(library.pendingArchive?.id, chat.id, "Nothing archived until a retention is chosen")
        XCTAssertEqual(list.conversations.count, 1)

        await library.chooseRetention(30, for: chat.summary, list: list)
        XCTAssertEqual(api.savedRetention, [30])
        XCTAssertEqual(api.archived, [chat.id])
        XCTAssertTrue(list.conversations.isEmpty)
        XCTAssertEqual(library.archived.map(\.id), [chat.id])
        XCTAssertEqual(library.notice?.canUndo, true)

        await library.undoArchive(into: list)
        XCTAssertEqual(api.restored, [chat.id])
        XCTAssertEqual(list.conversations.map(\.id), [chat.id])
        XCTAssertTrue(library.archived.isEmpty)
        XCTAssertNil(library.notice)
    }

    func testArchiveAfterRetentionIsSetDoesNotAskAndPutsTheChatBackIfItFails() async {
        let api = FakeChatListAPI()
        api.settings = ArchiveSettings(retentionDays: nil, configured: true)
        api.failArchive = true
        let chat = makeConversation(title: "Venues")
        let list = await loadedList([chat.summary])
        let library = ChatLibrary(api: api, readState: ChatReadState(defaults: UserDefaults(suiteName: UUID().uuidString)!))

        await library.requestArchive(chat.summary, from: list)

        XCTAssertNil(library.pendingArchive)
        XCTAssertEqual(list.conversations.map(\.id), [chat.id], "A failed archive leaves the chat in the list")
        XCTAssertEqual(library.notice?.kind, .failed)
    }

    func testRenameKeepsTheChatsPlaceAndDeleteRemovesIt() async {
        let api = FakeChatListAPI()
        let first = makeConversation(id: UUID(), title: "First")
        let second = makeConversation(id: UUID(), title: "Second")
        let list = await loadedList([first.summary, second.summary])
        let library = ChatLibrary(api: api, readState: ChatReadState(defaults: UserDefaults(suiteName: UUID().uuidString)!))

        let renamed = await library.rename(second.summary, to: "  Budget review ", in: list)
        XCTAssertTrue(renamed)
        XCTAssertEqual(api.renamed.first?.title, "Budget review")
        XCTAssertEqual(list.conversations.first(where: { $0.id == second.id })?.title, "Budget review")
        XCTAssertEqual(list.conversations.first(where: { $0.id == second.id })?.updatedAt, second.updatedAt)

        let unchanged = await library.rename(first.summary, to: "   ", in: list)
        XCTAssertFalse(unchanged, "A blank name changes nothing")

        let deleted = await library.delete(first.summary, from: list)
        XCTAssertTrue(deleted)
        XCTAssertEqual(api.deleted, [first.id])
        XCTAssertEqual(list.conversations.map(\.id), [second.id])
    }

    func testRestoreFromTheArchivedList() async {
        let api = FakeChatListAPI()
        var archivedChat = makeConversation(title: "Old trip").summary
        archivedChat.archivedAt = Date()
        api.archivedList = [archivedChat]
        let list = await loadedList([])
        let library = ChatLibrary(api: api, readState: ChatReadState(defaults: UserDefaults(suiteName: UUID().uuidString)!))

        await library.loadArchived()
        XCTAssertEqual(library.archived.map(\.id), [archivedChat.id])

        await library.restore(archivedChat, into: list)
        XCTAssertTrue(library.archived.isEmpty)
        XCTAssertEqual(list.conversations.map(\.id), [archivedChat.id])
        XCTAssertEqual(library.notice?.kind, .restored)
    }

    func testDaysUntilAnArchiveIsDeleted() {
        let now = date("2026-12-28T12:00:00Z")
        let settings = ArchiveSettings(retentionDays: 30, configured: true)
        XCTAssertEqual(settings.daysLeft(archivedAt: date("2026-12-27T12:00:00Z"), now: now), 29)
        XCTAssertEqual(settings.daysLeft(archivedAt: date("2026-10-01T12:00:00Z"), now: now), 0)
        XCTAssertNil(ArchiveSettings(retentionDays: nil, configured: true).daysLeft(archivedAt: now, now: now))
    }

    // MARK: New chat

    func testNewChatSavesNothingUntilTheFirstMessage() async {
        let client = FakeAdaAPIClient(result: .success(makeMe()))
        var created: [String] = []
        var sent: [(String, UUID)] = []
        let conversation = makeConversation(projectName: "Launch")
        client.createHandler = { project in
            created.append(project)
            return conversation
        }
        client.sendHandler = { text, id, _ in
            sent.append((text, id))
            return conversation
        }
        let extras = FakeChatListAPI()
        extras.digestValue = ContextDigest(enabled: true, projects: [], decisions: [], openLoops: [], updatedAt: nil)
        let model = NewChatModel(projectName: "Launch", client: client, extras: extras)

        await model.load()
        model.useStarter("Plan the launch")
        XCTAssertTrue(created.isEmpty, "Opening a new chat and typing saves nothing")
        XCTAssertNil(model.digest, "An empty digest shows no card")

        let started = await model.send()

        XCTAssertEqual(created, ["Launch"])
        XCTAssertEqual(sent.first?.0, "Plan the launch")
        XCTAssertEqual(sent.first?.1, conversation.id)
        XCTAssertEqual(started?.id, conversation.id)
        XCTAssertFalse(model.canSend, "The screen is the saved chat now")
    }

    func testNewChatDeletesTheChatAgainWhenTheFirstMessageFails() async {
        let client = FakeAdaAPIClient(result: .success(makeMe()))
        let conversation = makeConversation()
        client.createHandler = { _ in conversation }
        client.sendHandler = { _, _, _ in throw AdaAPIError.server(status: 500, message: "Ada is busy.") }
        let extras = FakeChatListAPI()
        let model = NewChatModel(client: client, extras: extras)
        model.draft = "Hello"

        let started = await model.send()

        XCTAssertNil(started)
        XCTAssertEqual(extras.deleted, [conversation.id], "No empty chat is left on the server")
        XCTAssertEqual(model.draft, "Hello", "The message waits to be sent again")
        XCTAssertEqual(model.errorMessage, "Ada is busy.")
    }

    func testDigestAndPromptCards() async {
        let client = FakeAdaAPIClient(result: .success(makeMe()))
        let extras = FakeChatListAPI()
        let loop = ContextDigest.Item(id: UUID(), text: "Send the hero copy to Kim", conversationID: nil, conversationTitle: nil, createdAt: Date())
        extras.digestValue = ContextDigest(enabled: true, projects: [], decisions: [], openLoops: [loop], updatedAt: Date())
        extras.cards = (1...8).map { PromptCard(id: UUID(), title: "Card \($0)", text: "Do \($0)", createdAt: Date()) }
        let model = NewChatModel(client: client, extras: extras)

        await model.load()
        XCTAssertEqual(model.digest?.openLoops.count, 1)
        XCTAssertEqual(model.shownCards.count, NewChatModel.shownCards)

        await model.closeLoop(loop)
        XCTAssertEqual(extras.closedLoops, [loop.id])
        XCTAssertNil(model.digest, "With the last loop done the card goes away")

        let saved = await model.saveCard(id: nil, title: "Weekly", text: "Summarize the week")
        XCTAssertTrue(saved)
        XCTAssertEqual(model.cards.last?.title, "Weekly")
        await model.deleteCard(model.cards[0])
        XCTAssertEqual(model.cards.count, 8)
    }

    // MARK: API requests

    func testRequestsUseTheServerRoutes() async throws {
        let http = FakeHTTPClient()
        let conversationJSON = """
        {"id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","ownerID":"o","title":"Budget","projectName":"Personal","createdAt":"2026-12-01T10:00:00Z","updatedAt":"2026-12-01T10:00:00Z","messages":[]}
        """
        http.results = [
            .success(HTTPResponse(data: Data("[]".utf8), statusCode: 200)),
            .success(HTTPResponse(data: Data(conversationJSON.utf8), statusCode: 200)),
            .success(HTTPResponse(data: Data(#"{"retentionDays":null,"configured":true}"#.utf8), statusCode: 200)),
            .success(HTTPResponse(data: Data(#"{"reason":"Not Found"}"#.utf8), statusCode: 404)),
        ]
        let client = AdaAPIClient(baseURL: URL(string: "https://ada.example")!, token: "t", httpClient: http)
        let id = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")!

        _ = try await client.archivedConversations()
        _ = try await client.renameConversation(id: id, title: "Budget")
        _ = try await client.saveArchiveSettings(retentionDays: nil)
        do {
            _ = try await client.renameConversation(id: id, title: "Again")
            XCTFail("An old server can't rename")
        } catch let error as AdaAPIError {
            guard case .badRequest = error else { return XCTFail("Expected a plain explanation, got \(error)") }
        }

        XCTAssertEqual(http.requests[0].url?.absoluteString, "https://ada.example/api/conversations?archived=1")
        XCTAssertEqual(http.requests[1].httpMethod, "PATCH")
        XCTAssertEqual(http.requests[1].url?.path, "/api/conversations/\(id.uuidString)")
        XCTAssertEqual(String(data: http.requests[1].httpBody ?? Data(), encoding: .utf8), #"{"title":"Budget"}"#)
        XCTAssertEqual(http.requests[2].httpMethod, "PUT")
        XCTAssertEqual(String(data: http.requests[2].httpBody ?? Data(), encoding: .utf8), #"{"retentionDays":null}"#)
    }

    // MARK: Helpers

    private func loadedList(_ chats: [ConversationSummary]) async -> ConversationListModel {
        let client = FakeAdaAPIClient(result: .success(makeMe()))
        client.conversationsHandler = { chats }
        let list = ConversationListModel(client: client)
        await list.refresh()
        return list
    }
}

/// The chat list's extra routes, recorded in memory.
final class FakeChatListAPI: ChatListAPI {
    var settings = ArchiveSettings(retentionDays: nil, configured: false)
    var archivedList: [ConversationSummary] = []
    var failArchive = false
    var digestValue = ContextDigest(enabled: false, projects: [], decisions: [], openLoops: [], updatedAt: nil)
    var cards: [PromptCard] = []
    private(set) var savedRetention: [Int?] = []
    private(set) var archived: [UUID] = []
    private(set) var restored: [UUID] = []
    private(set) var deleted: [UUID] = []
    private(set) var renamed: [(id: UUID, title: String)] = []
    private(set) var closedLoops: [UUID] = []

    private func conversation(_ id: UUID, title: String = "Chat", archivedAt: Date? = nil) -> Conversation {
        var conversation = makeConversation(id: id, title: title)
        conversation.archivedAt = archivedAt
        return conversation
    }

    func archivedConversations() async throws -> [ConversationSummary] { archivedList }

    func archiveConversation(id: UUID) async throws -> Conversation {
        if failArchive { throw AdaAPIError.server(status: 500, message: "Couldn't archive.") }
        archived.append(id)
        return conversation(id, archivedAt: Date())
    }

    func restoreConversation(id: UUID) async throws -> Conversation {
        restored.append(id)
        return conversation(id)
    }

    func deleteConversation(id: UUID) async throws { deleted.append(id) }

    func renameConversation(id: UUID, title: String) async throws -> Conversation {
        renamed.append((id, title))
        return conversation(id, title: title)
    }

    func archiveSettings() async throws -> ArchiveSettings { settings }

    func saveArchiveSettings(retentionDays: Int?) async throws -> ArchiveSettings {
        savedRetention.append(retentionDays)
        settings = ArchiveSettings(retentionDays: retentionDays, configured: true)
        return settings
    }

    func digest() async throws -> ContextDigest { digestValue }

    func closeDigestLoop(id: UUID) async throws -> ContextDigest {
        closedLoops.append(id)
        digestValue.openLoops.removeAll { $0.id == id }
        return digestValue
    }

    func removeDigestItem(id: UUID) async throws -> ContextDigest {
        digestValue.decisions.removeAll { $0.id == id }
        return digestValue
    }

    func promptCards() async throws -> [PromptCard] { cards }

    func savePromptCard(id: UUID?, title: String, text: String) async throws -> PromptCard {
        PromptCard(id: id ?? UUID(), title: title, text: text, createdAt: Date())
    }

    func deletePromptCard(id: UUID) async throws {}
}
