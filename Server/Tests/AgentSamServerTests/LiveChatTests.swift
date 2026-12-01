@testable import AgentSamServer
import AgentSamCore
import XCTVapor
import Foundation

/// The live chat stream: Server-Sent Events of a chat's running reply.
final class LiveChatRouteTests: XCTestCase {
    private let token = "live-chat-test-token"
    private var directory: URL!
    private var app: Application!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentsam-live-chat-\(UUID().uuidString)")
        setenv("AGENTSAM_DATA", directory.path, 1)
        setenv("AGENTSAM_TOKEN", token, 1)
        setenv("AGENTSAM_WEB_DIR", directory.appendingPathComponent("none").path, 1)
        app = try await Application.make(.testing)
        try await configure(app)
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func authorize(_ req: inout XCTHTTPRequest) {
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
    }

    func testAChatWithNothingRunningSendsASnapshotThenDone() async throws {
        var created: Conversation?
        try await app.test(.POST, "api/conversations", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ConversationCreateBody(projectName: nil), as: .json)
        }, afterResponse: { res async throws in
            created = try res.content.decode(Conversation.self)
        })
        let chat = try XCTUnwrap(created)
        try await app.test(.GET, "api/conversations/\(chat.id.uuidString)/live", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok)
            XCTAssertEqual(res.headers.contentType?.type, "text")
            XCTAssertEqual(res.headers.contentType?.subType, "event-stream")
            let body = res.body.string
            XCTAssertTrue(body.contains("event: snapshot\n"), body)
            XCTAssertTrue(body.contains(chat.id.uuidString), body)
            XCTAssertTrue(body.contains("event: done\n"), body)
        })
        try await app.test(.GET, "api/conversations/\(UUID().uuidString)/live", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        try await app.test(.GET, "api/conversations/\(chat.id.uuidString)/live", afterResponse: { res async in
            XCTAssertEqual(res.status, .unauthorized)
        })
    }

    func testARunningReplyStreamsMessagesActionsAndDone() async throws {
        let reply = ConversationMessage(role: .assistant, text: "", status: .running)
        let chat = Conversation(ownerID: "owner", messages: [reply])
        let (events, continuation) = AsyncStream<LiveChatEvent>.makeStream()
        var partial = reply
        partial.text = "Hel"
        var final = reply
        final.text = "Hello"
        final.status = .complete
        continuation.yield(.message(partial))
        continuation.yield(.actions)
        continuation.yield(.done(final))
        // Anything after done is not sent.
        continuation.yield(.actions)

        let output = Collected()
        try await LiveChatStream.run(snapshot: chat, events: events, heartbeat: 60) { chunk in await output.add(chunk) }
        let frames = await output.text
        let names = frames.split(separator: "\n").filter { $0.hasPrefix("event: ") }.map { String($0.dropFirst(7)) }
        XCTAssertEqual(names, ["snapshot", "message", "actions", "done"])
        XCTAssertTrue(frames.hasPrefix("retry: 2000\n\n"))
        XCTAssertTrue(frames.contains("\"text\":\"Hel\""), frames)
        XCTAssertTrue(frames.contains("\"status\":\"complete\""), frames)
    }

    func testTheHeartbeatClosesAStreamWhoseReplyEndedUnseen() async throws {
        let chat = Conversation(ownerID: "owner", messages: [ConversationMessage(role: .assistant, text: "", status: .running)])
        let (events, continuation) = AsyncStream<LiveChatEvent>.makeStream()
        defer { continuation.finish() }
        let output = Collected()
        try await LiveChatStream.run(snapshot: chat, events: events, heartbeat: 0.05, stillRunning: { false }) { chunk in await output.add(chunk) }
        let frames = await output.text
        XCTAssertTrue(frames.hasSuffix("event: done\ndata: null\n\n"), frames)
    }
}

private actor Collected {
    private(set) var text = ""
    func add(_ chunk: String) { text += chunk }
}
