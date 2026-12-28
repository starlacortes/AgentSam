import XCTest
@testable import AgentSamiOS

private actor TestGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private actor TestCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private actor CancellationProbe {
    private var cancelled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func recordCancellation() {
        cancelled = true
        continuation?.resume()
        continuation = nil
    }

    func wait() async {
        if cancelled { return }
        await withCheckedContinuation { continuation = $0 }
    }
}

@MainActor
final class ConversationModelTests: XCTestCase {
    private func api(loading conversation: Conversation) -> FakeAdaAPIClient {
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationHandler = { id in
            XCTAssertEqual(id, conversation.id)
            return conversation
        }
        return api
    }

    func testEmptyDraftAndRunningConversationCannotSend() async {
        let running = makeConversation(messages: [makeMessage(status: .running, text: "")])
        let api = api(loading: running)
        var sends = 0
        api.sendHandler = { _, _, _ in sends += 1; return running }
        let model = ConversationModel(conversationID: running.id, client: api, sleep: { _ in throw CancellationError() })
        await model.start()

        model.draft = "  \n"
        await model.send()
        model.draft = "Another request"
        await model.send()

        XCTAssertEqual(sends, 0)
        model.stop()
    }

    func testConcurrentSendsProduceOneRequest() async {
        let initial = makeConversation()
        let accepted = makeConversation(messages: [makeMessage(role: .user, text: "Hello")])
        let gate = TestGate()
        let api = api(loading: initial)
        var sends = 0
        api.sendHandler = { _, _, _ in
            sends += 1
            await gate.wait()
            return accepted
        }
        let model = ConversationModel(conversationID: initial.id, client: api)
        await model.start()
        model.draft = "Hello"

        async let first: Void = model.send()
        await Task.yield()
        async let second: Void = model.send()
        await second
        await gate.open()
        await first

        XCTAssertEqual(sends, 1)
        XCTAssertEqual(model.draft, "")
    }

    func testDraftClearsOnAcceptanceAndSurvivesFailure() async {
        let initial = makeConversation()
        let accepted = makeConversation(messages: [makeMessage(role: .user, text: "Keep this")])
        let api = api(loading: initial)
        var shouldFail = true
        api.sendHandler = { _, _, _ in
            if shouldFail { throw AdaAPIError.transport("Offline") }
            return accepted
        }
        let model = ConversationModel(conversationID: initial.id, client: api)
        await model.start()
        model.draft = "Keep this"

        await model.send()
        XCTAssertEqual(model.draft, "Keep this")
        XCTAssertEqual(model.errorMessage, "Offline")

        shouldFail = false
        await model.send()
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.conversation, accepted)
    }

    func testTryAgainResendsAFailedMessageAndRefreshKeepsTheNotice() async {
        let initial = makeConversation()
        let accepted = makeConversation(messages: [makeMessage(role: .user, text: "Send me")])
        let api = api(loading: initial)
        var shouldFail = true
        var sends = 0
        api.sendHandler = { _, _, _ in
            sends += 1
            if shouldFail { throw AdaAPIError.transport("Offline") }
            return accepted
        }
        let model = ConversationModel(conversationID: initial.id, client: api)
        await model.start()
        model.draft = "Send me"

        await model.send()
        XCTAssertTrue(model.errorIsFailedSend)

        await model.refresh()
        XCTAssertEqual(model.errorMessage, "Offline", "A working refresh must not hide that the message didn't send")

        shouldFail = false
        await model.retryAfterError()
        XCTAssertEqual(sends, 2)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.errorIsFailedSend)
        XCTAssertEqual(model.draft, "")
    }

    func testDismissErrorClearsTheNotice() async {
        let initial = makeConversation()
        let api = api(loading: initial)
        api.sendHandler = { _, _, _ in throw AdaAPIError.transport("Offline") }
        let model = ConversationModel(conversationID: initial.id, client: api)
        await model.start()
        model.draft = "Hello"
        await model.send()

        model.dismissError()

        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.errorIsFailedSend)
        XCTAssertEqual(model.draft, "Hello")
    }

    func testPollDelayMatchesStreamingState() {
        let waiting = makeConversation(messages: [makeMessage(status: .running, text: "")])
        let streaming = makeConversation(messages: [makeMessage(status: .running, text: "Partial")])
        let complete = makeConversation(messages: [makeMessage(status: .complete)])

        XCTAssertEqual(ConversationModel.pollDelay(for: waiting), .milliseconds(900))
        XCTAssertEqual(ConversationModel.pollDelay(for: streaming), .milliseconds(250))
        XCTAssertNil(ConversationModel.pollDelay(for: complete))
    }

    func testCompletedConversationDoesNotPoll() async {
        let conversation = makeConversation(messages: [makeMessage()])
        let api = api(loading: conversation)
        let sleepCalls = TestCounter()
        let model = ConversationModel(conversationID: conversation.id, client: api, sleep: { _ in await sleepCalls.increment() })

        await model.start()
        await model.refresh()

        let count = await sleepCalls.value
        XCTAssertEqual(count, 0)
    }

    func testLeavingCancelsPendingPolling() async {
        let conversation = makeConversation(messages: [makeMessage(status: .running, text: "")])
        let api = api(loading: conversation)
        let probe = CancellationProbe()
        let model = ConversationModel(conversationID: conversation.id, client: api, sleep: { _ in
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                await probe.recordCancellation()
                throw error
            }
        })
        await model.start()
        await Task.yield()

        model.stop()
        await probe.wait()
    }

    func testBackgroundStopsPollingAndForegroundRefreshes() async {
        let initial = makeConversation(title: "Before")
        let updated = makeConversation(title: "After")
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        var loads = 0
        api.conversationHandler = { _ in
            loads += 1
            return loads == 1 ? initial : updated
        }
        let model = ConversationModel(conversationID: initial.id, client: api)
        await model.start()

        model.didEnterBackground()
        await model.didBecomeActive()

        XCTAssertEqual(loads, 2)
        XCTAssertEqual(model.conversation?.title, "After")
    }

    func testSlowResponseCannotReplaceStoppedScreen() async {
        let conversation = makeConversation()
        let gate = TestGate()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationHandler = { _ in
            await gate.wait()
            return conversation
        }
        let model = ConversationModel(conversationID: conversation.id, client: api)

        async let load: Void = model.start()
        await Task.yield()
        model.stop()
        await gate.open()
        await load

        XCTAssertNil(model.conversation)
    }

    func testRefreshDoesNotOverlap() async {
        let conversation = makeConversation()
        let gate = TestGate()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        var loads = 0
        var activeLoads = 0
        var maximumActiveLoads = 0
        api.conversationHandler = { _ in
            loads += 1
            activeLoads += 1
            maximumActiveLoads = max(maximumActiveLoads, activeLoads)
            if loads == 1 { await gate.wait() }
            activeLoads -= 1
            return conversation
        }
        let model = ConversationModel(conversationID: conversation.id, client: api)

        async let first: Void = model.start()
        await Task.yield()
        async let second: Void = model.refresh()
        await second
        XCTAssertEqual(loads, 1)
        await gate.open()
        await first
        for _ in 0..<10 where loads < 2 { await Task.yield() }

        XCTAssertEqual(maximumActiveLoads, 1)
        model.stop()
    }

    func testConflictReloadsInsteadOfRetryingMessage() async {
        let initial = makeConversation()
        let running = makeConversation(messages: [makeMessage(status: .running, text: "")])
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        var loads = 0
        var sends = 0
        api.conversationHandler = { _ in loads += 1; return loads == 1 ? initial : running }
        api.sendHandler = { _, _, _ in sends += 1; throw AdaAPIError.conflict("Ada is already working") }
        let model = ConversationModel(conversationID: initial.id, client: api, sleep: { _ in throw CancellationError() })
        await model.start()
        XCTAssertEqual(model.conversation, initial)
        XCTAssertFalse(model.conversation?.running ?? true)
        XCTAssertFalse(model.isSending)
        model.draft = "Hello"

        await model.send()

        XCTAssertEqual(sends, 1)
        XCTAssertEqual(loads, 2)
        XCTAssertEqual(model.draft, "Hello")
        XCTAssertEqual(model.errorMessage, "Ada is already working")
        model.stop()
    }

    func testStopSendsOnceReloadsAndNotifiesCompletion() async {
        let running = makeConversation(messages: [makeMessage(status: .running, text: "")])
        let complete = makeConversation(messages: [makeMessage(status: .complete)])
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        var loads = 0
        var stops = 0
        var completions = 0
        api.conversationHandler = { _ in loads += 1; return loads == 1 ? running : complete }
        api.stopHandler = { _ in stops += 1 }
        let model = ConversationModel(
            conversationID: running.id,
            client: api,
            replyCompleted: { completions += 1 },
            sleep: { _ in throw CancellationError() }
        )
        await model.start()

        await model.stopReply()
        await model.stopReply()

        XCTAssertEqual(stops, 1)
        XCTAssertEqual(loads, 2)
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(model.conversation, complete)
    }

    func testInvalidCredentialsStopPollingAndNotifyApp() async {
        let conversation = makeConversation()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        api.conversationHandler = { _ in throw AdaAPIError.invalidCredentials }
        var notified = false
        let model = ConversationModel(conversationID: conversation.id, client: api, authenticationFailed: { notified = true })

        await model.start()
        await model.refresh()

        XCTAssertTrue(notified)
        XCTAssertNil(model.conversation)
    }
}
