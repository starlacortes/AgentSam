import XCTest
@testable import AgentSamiOS

@MainActor
final class ConversationListModelTests: XCTestCase {
    func testGroupsPreserveServerOrder() {
        let first = makeConversation(title: "One", projectName: "Research")
        let second = makeConversation(id: UUID(), title: "Two", projectName: "Personal")
        let third = makeConversation(id: UUID(), title: "Three", projectName: "Research")
        let summaries = [first.summary, second.summary, third.summary]

        let groups = ConversationListModel.group(summaries)

        XCTAssertEqual(groups.map(\.projectName), ["Research", "Personal"])
        XCTAssertEqual(groups[0].conversations.map(\.title), ["One", "Three"])
        XCTAssertEqual(groups[1].conversations.map(\.title), ["Two"])
    }

    func testRefreshFiltersArchivedConversations() async {
        var archived = makeConversation(title: "Old").summary
        archived.archivedAt = Date()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationsHandler = { [makeConversation().summary, archived] }
        let model = ConversationListModel(client: api)

        await model.refresh()

        XCTAssertEqual(model.conversations.count, 1)
        XCTAssertNil(model.errorMessage)
    }

    func testCreateUsesPersonalProjectAndReturnsConversation() async {
        let created = makeConversation()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        var requestedProject: String?
        api.createHandler = { project in
            requestedProject = project
            return created
        }
        let model = ConversationListModel(client: api)

        let result = await model.createConversation()

        XCTAssertEqual(result, created)
        XCTAssertEqual(requestedProject, "Personal")
        XCTAssertEqual(model.conversations.first?.id, created.id)
    }

    func testCreateFailureDoesNotOpenConversation() async {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.createHandler = { _ in throw AdaAPIError.badRequest("No model provider") }
        let model = ConversationListModel(client: api)

        let result = await model.createConversation()

        XCTAssertNil(result)
        XCTAssertEqual(model.errorMessage, "No model provider")
        XCTAssertFalse(model.isCreating)
    }

    func testInvalidCredentialsNotifyApp() async {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationsHandler = { throw AdaAPIError.invalidCredentials }
        var notified = false
        let model = ConversationListModel(client: api, authenticationFailed: { notified = true })

        await model.refresh()

        XCTAssertTrue(notified)
    }
}
