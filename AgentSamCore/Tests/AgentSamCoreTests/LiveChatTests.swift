@testable import AgentSamCore
import Foundation
import XCTest

/// The running reply is held in memory: streamed text reaches watchers without rewriting the
/// chat file, and everything else (steps, the end of the reply) is written as before.
final class LiveChatTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentsam-live-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// What is on disk, read by a fresh store that has nothing in memory.
    private func onDisk(_ id: UUID) async throws -> Conversation? {
        try await ConversationStore(root: directory).get(id: id, ownerID: "owner")
    }

    func testStreamedTextStaysInMemoryUntilTheReplyEnds() async throws {
        let store = ConversationStore(root: directory)
        let chat = try await store.create(ownerID: "owner")
        let reply = ConversationMessage(role: .assistant, text: "", status: .running)
        _ = try await store.append(id: chat.id, ownerID: "owner", message: reply)

        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id, persist: false) { $0.text = "Hello" }
        let live = try await store.get(id: chat.id, ownerID: "owner")
        XCTAssertEqual(live?.messages.last?.text, "Hello")
        let saved = try await onDisk(chat.id)
        XCTAssertEqual(saved?.messages.last?.text, "", "streamed text should not rewrite the chat file")

        // Someone else cannot read the running chat through memory either.
        let stranger = try await store.get(id: chat.id, ownerID: "someone-else")
        XCTAssertNil(stranger)

        // A new step is written even when the caller asked not to persist.
        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id, persist: false) { message in
            message.text = "Hello there"
            message.steps.append(MessageStep(label: "Writing the answer"))
        }
        let stepped = try await onDisk(chat.id)
        XCTAssertEqual(stepped?.messages.last?.steps.count, 1)
        XCTAssertEqual(stepped?.messages.last?.text, "Hello there")

        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id) { message in
            message.text = "Hello there, done."
            message.status = .complete
        }
        let finished = try await onDisk(chat.id)
        XCTAssertEqual(finished?.messages.last?.status, .complete)
        XCTAssertEqual(finished?.messages.last?.text, "Hello there, done.")
    }

    func testOtherChangesDuringAReplyKeepTheStreamedText() async throws {
        let store = ConversationStore(root: directory)
        let chat = try await store.create(ownerID: "owner")
        let reply = ConversationMessage(role: .assistant, text: "", status: .running)
        _ = try await store.append(id: chat.id, ownerID: "owner", message: reply)
        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id, persist: false) { $0.text = "Partial" }
        // Archiving mid-reply must not lose the in-memory text, and the text must not undo the archive.
        _ = try await store.setArchived(id: chat.id, ownerID: "owner", archived: true)
        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id, persist: false) { $0.text = "Partial and more" }
        let current = try await store.get(id: chat.id, ownerID: "owner")
        XCTAssertNotNil(current?.archivedAt)
        XCTAssertEqual(current?.messages.last?.text, "Partial and more")
    }

    func testWatchersGetMessagesActionsAndDone() async throws {
        let store = ConversationStore(root: directory)
        let chat = try await store.create(ownerID: "owner")
        let reply = ConversationMessage(role: .assistant, text: "", status: .running)
        _ = try await store.append(id: chat.id, ownerID: "owner", message: reply)

        let unknown = try await store.watch(id: chat.id, ownerID: "someone-else")
        XCTAssertNil(unknown)
        let watched = try await store.watch(id: chat.id, ownerID: "owner")
        let watch = try XCTUnwrap(watched)
        XCTAssertEqual(watch.conversation.messages.last?.status, .running)

        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id, persist: false) { $0.text = "Hi" }
        // An update that changes nothing sends nothing.
        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id, persist: false) { $0.text = "Hi" }
        await store.actionsChanged(id: chat.id)
        _ = try await store.updateMessage(id: chat.id, ownerID: "owner", messageID: reply.id) { message in
            message.text = "Hi!"
            message.status = .complete
        }
        await store.unwatch(id: chat.id, token: watch.token)

        var received: [LiveChatEvent] = []
        for await event in watch.events { received.append(event) }
        XCTAssertEqual(received.count, 3)
        guard received.count == 3 else { return }
        if case .message(let message) = received[0] { XCTAssertEqual(message.text, "Hi") } else { XCTFail("expected a message first") }
        XCTAssertEqual(received[1], .actions)
        if case .done(let message) = received[2] { XCTAssertEqual(message.status, .complete) } else { XCTFail("expected done last") }
        let left = await store.watcherCount(id: chat.id)
        XCTAssertEqual(left, 0)
    }

    func testTheChatIndexFollowsSavesWithoutRereadingFiles() async throws {
        let store = ConversationStore(root: directory)
        let first = try await store.create(ownerID: "owner", title: "First")
        let second = try await store.create(ownerID: "owner", title: "Second")
        _ = try await store.create(ownerID: "someone-else", title: "Theirs")
        var list = try await store.list(ownerID: "owner")
        XCTAssertEqual(Set(list.map(\.id)), [first.id, second.id])

        let mission = UUID()
        var reply = ConversationMessage(role: .assistant, text: "Started a task")
        reply.missionIDs = [mission]
        _ = try await store.append(id: first.id, ownerID: "owner", message: reply)
        list = try await store.list(ownerID: "owner")
        XCTAssertEqual(list.first?.id, first.id, "the chat written last comes first")
        let owner = await store.ownerOfMission(mission)
        XCTAssertEqual(owner, "owner")

        _ = try await store.setArchived(id: second.id, ownerID: "owner", archived: true)
        list = try await store.list(ownerID: "owner")
        XCTAssertEqual(list.map(\.id), [first.id])
        let archived = try await store.list(ownerID: "owner", archived: true)
        XCTAssertEqual(archived.map(\.id), [second.id])

        try await store.delete(id: first.id, ownerID: "owner")
        list = try await store.list(ownerID: "owner")
        XCTAssertTrue(list.isEmpty)
        let gone = await store.ownerOfMission(mission)
        XCTAssertNil(gone)

        // A new store builds the same index from disk.
        let reopened = ConversationStore(root: directory)
        let fromDisk = try await reopened.list(ownerID: "owner", archived: true)
        XCTAssertEqual(fromDisk.map(\.id), [second.id])
    }
}
