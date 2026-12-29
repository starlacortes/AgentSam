@testable import AgentSamServer
import XCTVapor
import AgentSamCore
import Crypto
import Foundation

/// Answers APNs requests without Apple, recording each one.
final class APNsStub: APNsTransport, @unchecked Sendable {
    struct Sent { var url: URL; var headers: [(String, String)]; var body: Data }
    private let lock = NSLock()
    private var sent: [Sent] = []
    /// Status and reason per device token; anything else is accepted.
    var answers: [String: (Int, String)] = [:]

    func post(url: URL, headers: [(String, String)], body: Data) async throws -> (status: Int, body: Data) {
        lock.withLock { () -> (status: Int, body: Data) in
            sent.append(Sent(url: url, headers: headers, body: body))
            if let (status, reason) = answers[url.lastPathComponent] {
                return (status, Data(#"{"reason":"\#(reason)"}"#.utf8))
            }
            return (200, Data())
        }
    }

    var requests: [Sent] { lock.withLock { sent } }
}

final class APNsTests: XCTestCase {
    private var directory: URL!
    private let key = P256.Signing.PrivateKey()
    private let phone = String(repeating: "ab", count: 32)
    private let ipad = String(repeating: "cd", count: 32)

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentsam-apns-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private var config: APNsConfig {
        APNsConfig(keyID: "KEY1234567", teamID: "TEAM123456", privateKeyPEM: key.pemRepresentation, topic: "com.starlacortes.ada")
    }

    private func header(_ sent: APNsStub.Sent, _ name: String) -> String? {
        sent.headers.first { $0.0 == name }?.1
    }

    func testConfigNeedsEveryPartAndRepairsAOneLineKey() throws {
        XCTAssertNil(APNsConfig.fromEnvironment([:]))
        XCTAssertNil(APNsConfig.fromEnvironment(["AGENTSAM_APNS_KEY_ID": "K", "AGENTSAM_APNS_TEAM_ID": "T"]), "no key")
        let oneLine = key.pemRepresentation.replacingOccurrences(of: "\n", with: " ")
        let config = try XCTUnwrap(APNsConfig.fromEnvironment(["AGENTSAM_APNS_KEY_ID": "K", "AGENTSAM_APNS_TEAM_ID": "T", "AGENTSAM_APNS_KEY": oneLine]))
        XCTAssertEqual(config.topic, "com.starlacortes.ada")
        XCTAssertEqual(try P256.Signing.PrivateKey(pemRepresentation: config.privateKeyPEM).rawRepresentation, key.rawRepresentation)
        let escaped = key.pemRepresentation.replacingOccurrences(of: "\n", with: "\\n")
        XCTAssertEqual(APNsConfig.normalizePEM(escaped), key.pemRepresentation.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testWithoutAKeyPhonesRegisterAndNothingIsSent() async {
        let stub = APNsStub()
        let center = APNsCenter(dataDir: directory, config: nil, transport: stub)
        let configured = await center.configured
        XCTAssertFalse(configured)
        let device = await center.register(ownerID: "owner", token: phone, environment: .production, label: "iPhone", language: "es", preferences: nil)
        XCTAssertEqual(device?.language, "es")
        let delivered = await center.send(APNsAlerts.test(), ownerID: "owner")
        XCTAssertEqual(delivered, 0)
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testAnUnreadableKeyIsReportedAndSendsNothing() async {
        var broken = config
        broken.privateKeyPEM = "-----BEGIN PRIVATE KEY-----\nnot a key\n-----END PRIVATE KEY-----"
        let center = APNsCenter(dataDir: directory, config: broken, transport: APNsStub())
        let configured = await center.configured
        let problem = await center.keyProblem
        XCTAssertFalse(configured)
        XCTAssertNotNil(problem)
    }

    func testTokensAreValidatedAndMoveBetweenOwners() async {
        let center = APNsCenter(dataDir: directory, config: config, transport: APNsStub())
        let short = await center.register(ownerID: "owner", token: "abc", environment: .production, label: nil, language: "en", preferences: nil)
        XCTAssertNil(short)
        let notHex = await center.register(ownerID: "owner", token: String(repeating: "zz", count: 32), environment: .production, label: nil, language: "en", preferences: nil)
        XCTAssertNil(notHex)
        _ = await center.register(ownerID: "first", token: "<" + phone.uppercased() + ">", environment: .production, label: nil, language: "en", preferences: APNsPreferences(replies: false))
        _ = await center.register(ownerID: "second", token: phone, environment: .production, label: nil, language: "en", preferences: nil)
        let first = await center.devices(ownerID: "first")
        let second = await center.devices(ownerID: "second")
        XCTAssertTrue(first.isEmpty, "a phone signed in as someone else leaves the first owner")
        XCTAssertEqual(second.map(\.token), [phone])
        XCTAssertEqual(second.first?.preferences, APNsPreferences(), "nothing of the first owner's choices carries over")
        // Registering again keeps the choices already saved.
        _ = await center.setPreferences(ownerID: "second", token: phone, APNsPreferences(jobs: false))
        let again = await center.register(ownerID: "second", token: phone, environment: .sandbox, label: "iPhone", language: "en", preferences: nil)
        XCTAssertEqual(again?.preferences.jobs, false)
        XCTAssertEqual(again?.environment, .sandbox)
    }

    func testSendRespectsChoicesSignsAndForgetsGoneDevices() async throws {
        let stub = APNsStub()
        let center = APNsCenter(dataDir: directory, config: config, transport: stub)
        _ = await center.register(ownerID: "owner", token: phone, environment: .production, label: nil, language: "en", preferences: nil)
        _ = await center.register(ownerID: "owner", token: ipad, environment: .sandbox, label: nil, language: "es", preferences: APNsPreferences(replies: false))
        _ = await center.register(ownerID: "someone-else", token: String(repeating: "ef", count: 32), environment: .production, label: nil, language: "en", preferences: nil)

        let conversation = Conversation(ownerID: "owner", title: "Trip plans", messages: [
            ConversationMessage(role: .user, text: "Find flights"),
            ConversationMessage(role: .assistant, text: "Here are **three** flights."),
        ])
        let reply = try XCTUnwrap(APNsAlerts.finished(conversation.messages[1], in: conversation))
        XCTAssertEqual(reply.kind, .reply)
        let delivered = await center.send(reply, ownerID: "owner")
        XCTAssertEqual(delivered, 1, "the iPad turned replies off")
        XCTAssertEqual(stub.requests.map { $0.url.host }, ["api.push.apple.com"])

        let action = AgentActionRequest(ownerID: "owner", conversationID: conversation.id, kind: .connectorWrite, title: "Send an email to Sam", detail: "", toolName: "gmail_send", arguments: .object([]))
        stub.answers[ipad] = (410, "Unregistered")
        let approvals = await center.send(APNsAlerts.approval(action), ownerID: "owner")
        XCTAssertEqual(approvals, 1)
        let remaining = await center.devices(ownerID: "owner").map(\.token)
        XCTAssertEqual(remaining, [phone], "Apple said the iPad's token is gone")

        let sent = stub.requests
        XCTAssertEqual(sent.count, 3)
        let toIPad = try XCTUnwrap(sent.first { $0.url.lastPathComponent == ipad })
        XCTAssertEqual(toIPad.url.host, "api.sandbox.push.apple.com")
        let approval = try XCTUnwrap(sent.last { $0.url.lastPathComponent == phone })
        XCTAssertEqual(header(approval, "apns-topic"), "com.starlacortes.ada")
        XCTAssertEqual(header(approval, "apns-push-type"), "alert")
        XCTAssertEqual(header(approval, "apns-collapse-id"), action.id.uuidString)
        XCTAssertEqual(header(approval, "apns-expiration"), String(Int(action.expiresAt.timeIntervalSince1970)))

        // The provider token is an ES256 JWT signed with the operator's key.
        let jwt = try XCTUnwrap(header(approval, "authorization")?.replacingOccurrences(of: "bearer ", with: ""))
        let parts = jwt.split(separator: ".").map(String.init)
        XCTAssertEqual(parts.count, 3)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: WebPushTests.decode(parts[2]))
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
        let head = try XCTUnwrap(JSONSerialization.jsonObject(with: WebPushTests.decode(parts[0])) as? [String: Any])
        XCTAssertEqual(head["kid"] as? String, "KEY1234567")
        let claims = try XCTUnwrap(JSONSerialization.jsonObject(with: WebPushTests.decode(parts[1])) as? [String: Any])
        XCTAssertEqual(claims["iss"] as? String, "TEAM123456")

        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: approval.body) as? [String: Any])
        let aps = try XCTUnwrap(payload["aps"] as? [String: Any])
        XCTAssertEqual(aps["category"] as? String, "ADA_APPROVAL")
        XCTAssertEqual(aps["thread-id"] as? String, conversation.id.uuidString)
        let alert = try XCTUnwrap(aps["alert"] as? [String: Any])
        XCTAssertEqual(alert["title"] as? String, "Ada needs your approval")
        XCTAssertEqual(alert["body"] as? String, "Send an email to Sam")
        let ada = try XCTUnwrap(payload["ada"] as? [String: Any])
        XCTAssertEqual(ada["kind"] as? String, "approval")
        XCTAssertEqual(ada["actionID"] as? String, action.id.uuidString)
        XCTAssertEqual(ada["conversationID"] as? String, conversation.id.uuidString)
    }

    func testPreviewsOffAndSpanishWording() throws {
        let conversation = Conversation(ownerID: "owner", title: "Viaje", messages: [
            ConversationMessage(role: .user, text: "Busca vuelos"),
            ConversationMessage(role: .assistant, text: "Encontré tres vuelos.", missionIDs: [UUID()]),
        ])
        let job = try XCTUnwrap(APNsAlerts.finished(conversation.messages[1], in: conversation))
        XCTAssertEqual(job.kind, .job)
        var device = APNsDevice(ownerID: "owner", token: phone, environment: .production, label: nil, language: "es", preferences: APNsPreferences(previews: false), createdAt: Date(), updatedAt: Date())
        var alert = try XCTUnwrap((JSONSerialization.jsonObject(with: APNsCenter.payload(job, for: device)) as? [String: Any])?["aps"] as? [String: Any])["alert"] as? [String: Any]
        XCTAssertEqual(alert?["title"] as? String, "Tu trabajo está listo")
        XCTAssertEqual(alert?["body"] as? String, "En Viaje", "no words of the reply when previews are off")
        device.preferences.previews = true
        alert = try XCTUnwrap((JSONSerialization.jsonObject(with: APNsCenter.payload(job, for: device)) as? [String: Any])?["aps"] as? [String: Any])["alert"] as? [String: Any]
        XCTAssertEqual(alert?["body"] as? String, "Encontré tres vuelos.")
    }

    func testAutomationRunsAndFailuresAreNamed() throws {
        var conversation = Conversation(ownerID: "owner", title: "Morning news", messages: [
            ConversationMessage(role: .user, text: "Brief me", scheduled: true),
            ConversationMessage(role: .assistant, text: "", status: .failed),
        ])
        let failed = try XCTUnwrap(APNsAlerts.finished(conversation.messages[1], in: conversation))
        XCTAssertEqual(failed.kind, .automation)
        XCTAssertEqual(failed.title["en"], "Automation didn't finish: Morning news")
        XCTAssertEqual(failed.body["en"], "In Morning news")
        conversation.messages[1].status = .running
        XCTAssertNil(APNsAlerts.finished(conversation.messages[1], in: conversation), "still running")
        XCTAssertNil(APNsAlerts.finished(conversation.messages[0], in: conversation), "not Ada's message")
    }

    func testPreviewIsPlainShortText() {
        XCTAssertEqual(APNsAlerts.previewText("## Done\n\n- **Booked** [the hotel](https://x.test)\n```\ncode\n```\nSee you"), "Done Booked the hotel See you")
        let long = APNsAlerts.previewText(String(repeating: "word ", count: 100))
        XCTAssertLessThanOrEqual(long.count, 180)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testFinishedRepliesReachTheListenerOnce() async throws {
        let store = ConversationStore(root: directory)
        let seen = Seen()
        await store.setFinishListener { _, message in await seen.add(message.id) }
        let conversation = try await store.create(ownerID: "owner")
        let reply = ConversationMessage(role: .assistant, text: "", status: .running)
        _ = try await store.append(id: conversation.id, ownerID: "owner", message: reply)
        _ = try await store.updateMessage(id: conversation.id, ownerID: "owner", messageID: reply.id, persist: false) { $0.text = "Hal" }
        _ = try await store.updateMessage(id: conversation.id, ownerID: "owner", messageID: reply.id) { $0.text = "Hello"; $0.status = .complete }
        _ = try await store.updateMessage(id: conversation.id, ownerID: "owner", messageID: reply.id) { $0.text = "Hello!" }
        for _ in 0..<50 where await seen.values.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let values = await seen.values
        XCTAssertEqual(values, [reply.id])
    }

    func testAPNsRoutesWorkWithoutAKey() async throws {
        setenv("AGENTSAM_DATA", directory.path, 1)
        setenv("AGENTSAM_TOKEN", "apns-test-token", 1)
        setenv("AGENTSAM_WEB_DIR", directory.appendingPathComponent("none").path, 1)
        unsetenv("AGENTSAM_APNS_KEY"); unsetenv("AGENTSAM_APNS_KEY_FILE"); unsetenv("AGENTSAM_APNS_KEY_ID"); unsetenv("AGENTSAM_APNS_TEAM_ID")
        let app = try await Application.make(.testing)
        try await configure(app)
        let authorize: (inout XCTHTTPRequest) throws -> Void = { $0.headers.bearerAuthorization = BearerAuthorization(token: "apns-test-token") }
        let token = phone
        try await app.test(.POST, "api/push/apns/register", beforeRequest: { req in
            try authorize(&req)
            try req.content.encode(APNsRegisterBody(token: "nope", environment: "production", label: nil, language: "en", preferences: nil), as: .json)
        }, afterResponse: { res async in XCTAssertEqual(res.status, .badRequest) })
        try await app.test(.POST, "api/push/apns/register", beforeRequest: { req in
            try authorize(&req)
            try req.content.encode(APNsRegisterBody(token: token, environment: "sandbox", label: "iPhone", language: "en", preferences: nil), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let view = try res.content.decode(APNsStatusView.self)
            XCTAssertFalse(view.configured)
            XCTAssertTrue(view.registered)
            XCTAssertEqual(view.problem, "Ada's server isn't set up to send iPhone notifications yet.")
        })
        try await app.test(.POST, "api/push/apns/preferences", beforeRequest: { req in
            try authorize(&req)
            try req.content.encode(APNsPreferencesBody(token: token, preferences: APNsPreferences(replies: false)), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode(APNsStatusView.self).preferences.replies, false)
        })
        try await app.test(.POST, "api/push/apns/test", beforeRequest: { req in
            try authorize(&req)
            try req.content.encode(APNsTokenBody(token: token), as: .json)
        }, afterResponse: { res async throws in
            let result = try res.content.decode(APNsTestResult.self)
            XCTAssertEqual(result.delivered, 0)
            XCTAssertFalse(result.configured)
        })
        try await app.test(.GET, "api/push/apns?token=\(token)", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertTrue(try res.content.decode(APNsStatusView.self).registered)
        })
        try await app.test(.POST, "api/push/apns/unregister", beforeRequest: { req in
            try authorize(&req)
            try req.content.encode(APNsTokenBody(token: token), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertFalse(try res.content.decode(APNsStatusView.self).registered)
        })
        try await app.asyncShutdown()
    }

    private actor Seen {
        var values: [UUID] = []
        func add(_ value: UUID) { values.append(value) }
    }
}
