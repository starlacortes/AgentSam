import XCTest
@testable import AgentSamCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A stand-in for Indigo's integration API: records each request and answers with the queued reply.
final class FakeIndigoProtocol: URLProtocol {
    struct Seen { let method: String; let path: String; let query: String?; let headers: [String: String]; let body: [String: JSONValue] }
    nonisolated(unsafe) static var seen: [Seen] = []
    nonisolated(unsafe) static var replies: [(Int, String)] = []
    static let lock = NSLock()

    static func reset(_ replies: [(Int, String)]) {
        lock.withLock { seen = []; self.replies = replies }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let data = FakeMCPProtocol.body(of: request)
        let body = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue ?? [:]
        let reply: (Int, String) = Self.lock.withLock {
            Self.seen.append(Seen(method: request.httpMethod ?? "GET", path: request.url?.path ?? "", query: request.url?.query, headers: Dictionary((request.allHTTPHeaderFields ?? [:]).map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a }), body: body))
            return Self.replies.isEmpty ? (500, "{}") : Self.replies.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class IndigoConnectorTests: XCTestCase {
    private func makeHub(writeToken: Bool = true, indigoWrite: Bool = false) async throws -> (ConnectorHub, MissionStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = MissionStore(root: directory)
        let keys = FileKeyRing(url: directory.appendingPathComponent("keys.json"))
        try keys.set("https://indigo.example/", for: IndigoConnector.urlAccount)
        try keys.set("read-token", for: IndigoConnector.tokenAccount)
        if writeToken { try keys.set("write-token", for: IndigoConnector.writeTokenAccount) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeIndigoProtocol.self]
        let hub = ConnectorHub(store: store, keyRing: keys, session: URLSession(configuration: configuration), google: GoogleOAuth(clientID: "", clientSecret: ""), hiddenConnectors: [])
        await store.saveConnectorConfigs([ConnectorConfig(id: .indigo, enabled: true, permissions: ConnectorPermissions(indigoWrite: indigoWrite))])
        return (hub, store)
    }

    private func call(_ name: String, _ arguments: String, id: String = "approval-0001") -> APIToolCall {
        APIToolCall(id: id, function: .init(name: name, arguments: arguments))
    }

    private let changeTools: Set<String> = ["indigo_preview", "indigo_create_job", "indigo_update_job", "indigo_assign_worker", "indigo_create_quote_draft", "indigo_create_service", "indigo_update_service"]

    func testChangesAreOffByDefaultAndNeedTheSwitchAndTheWriteToken() async throws {
        XCTAssertFalse(ConnectorPermissions().indigoWrite)
        XCTAssertFalse(ConnectorConfig(id: .indigo).permissions.indigoWrite)

        let (off, _) = try await makeHub(indigoWrite: false)
        let offNames = Set(await off.toolDefs().map(\.function.name).filter { $0.hasPrefix("indigo_") })
        XCTAssertEqual(offNames, ["indigo_snapshot", "indigo_changes"])

        let (noToken, _) = try await makeHub(writeToken: false, indigoWrite: true)
        let noTokenNames = Set(await noToken.toolDefs().map(\.function.name))
        XCTAssertTrue(noTokenNames.isDisjoint(with: changeTools))

        let (on, _) = try await makeHub(indigoWrite: true)
        let onNames = Set(await on.toolDefs().map(\.function.name).filter { $0.hasPrefix("indigo_") })
        XCTAssertEqual(onNames, changeTools.union(["indigo_snapshot", "indigo_changes"]))
        // Read-only conversations keep reading and previewing, never changing.
        let readOnly = Set(await on.toolDefs(readOnly: true).map(\.function.name).filter { $0.hasPrefix("indigo_") })
        XCTAssertEqual(readOnly, ["indigo_snapshot", "indigo_changes", "indigo_preview"])

        // Even an approved call is refused while the switch is off, and Indigo is never called.
        FakeIndigoProtocol.reset([])
        let refused = await off.run(call: call("indigo_create_job", #"{"client_name":"Ana","reason":"New client"}"#), approved: true)
        XCTAssertFalse(refused.succeeded)
        XCTAssertTrue(refused.resultText.contains("Allow Indigo changes"))
        XCTAssertTrue(FakeIndigoProtocol.seen.isEmpty)
    }

    func testEveryChangeToolNeedsApprovalAndHasACatalogEntry() async throws {
        let (hub, _) = try await makeHub(indigoWrite: true)
        for name in ["indigo_create_job", "indigo_update_job", "indigo_assign_worker", "indigo_create_quote_draft", "indigo_create_service", "indigo_update_service"] {
            XCTAssertFalse(ConnectorHub.readOnlyToolNames.contains(name), name)
            XCTAssertEqual(ToolCatalog.spec(name)?.access, .approval, name)
            XCTAssertTrue(PermissionStore.ruleTools.contains(name), name)
            let unapproved = await hub.run(call: call(name, #"{"reason":"x"}"#))
            XCTAssertFalse(unapproved.succeeded)
            XCTAssertTrue(unapproved.resultText.contains("approval"), unapproved.resultText)
        }
        for name in ["indigo_snapshot", "indigo_changes", "indigo_preview"] {
            XCTAssertEqual(ToolCatalog.spec(name)?.access, .read, name)
        }
        XCTAssertEqual(ConnectorID.indigo.credentialAccounts.count, 3)
    }

    func testApprovedAssignmentSendsWriteTokenApprovalIDAndOnlyKnownFields() async throws {
        let (hub, _) = try await makeHub(indigoWrite: true)
        FakeIndigoProtocol.reset([(201, #"{"ok":true,"dryRun":false,"replayed":false,"changeId":"chg1","action":"job.assign","entity":{"type":"assignment","id":"a1"}}"#)])
        let outcome = await hub.run(
            call: call("indigo_assign_worker", #"{"job_id":"j1","worker_id":"w1","expected_updated_at":"2027-01-04T15:00:00.123Z","reason":"Covers Ana's clean"}"#, id: "6F1C2D3E-0000-4000-8000-000000000001"),
            approved: true
        )
        XCTAssertTrue(outcome.succeeded, outcome.resultText)
        XCTAssertTrue(outcome.resultText.contains("change log"))
        let request = try XCTUnwrap(FakeIndigoProtocol.seen.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/api/integrations/agentsam/jobs/assign")
        XCTAssertEqual(request.headers["authorization"], "Bearer write-token")
        XCTAssertEqual(request.headers["idempotency-key"], "6F1C2D3E-0000-4000-8000-000000000001")
        XCTAssertEqual(request.headers["x-agentsam-approval"], "6F1C2D3E-0000-4000-8000-000000000001")
        XCTAssertEqual(request.body, [
            "jobId": .string("j1"), "workerId": .string("w1"),
            "expectedUpdatedAt": .string("2027-01-04T15:00:00.123Z"), "reason": .string("Covers Ana's clean"),
        ])
    }

    func testPreviewIsADryRunWithoutAnIdempotencyKey() async throws {
        let (hub, _) = try await makeHub(indigoWrite: true)
        FakeIndigoProtocol.reset([(200, #"{"ok":true,"dryRun":true,"after":{"scheduledDate":"2027-01-05T09:00:00-06:00"},"updatedAt":"2027-01-04T15:00:00.123Z"}"#)])
        let outcome = await hub.run(call: call("indigo_preview", #"{"action":"update_job","changes":{"job_id":"j1","scheduled_date":"2027-01-05T09:00"},"reason":"Client asked to move it"}"#), readOnly: true)
        XCTAssertTrue(outcome.succeeded, outcome.resultText)
        XCTAssertTrue(outcome.resultText.contains("nothing changed"))
        let request = try XCTUnwrap(FakeIndigoProtocol.seen.first)
        XCTAssertEqual(request.path, "/api/integrations/agentsam/jobs/update")
        XCTAssertEqual(request.body["dryRun"], .bool(true))
        XCTAssertEqual(request.body["scheduledDate"], .string("2027-01-05T09:00"))
        XCTAssertNil(request.headers["idempotency-key"])
        XCTAssertEqual(request.headers["authorization"], "Bearer write-token")
    }

    func testBadArgumentsAreRefusedBeforeIndigoIsCalled() async throws {
        let (hub, _) = try await makeHub(indigoWrite: true)
        FakeIndigoProtocol.reset([])
        let cases: [(String, String, String)] = [
            ("indigo_create_job", #"{"client_name":"Ana"}"#, "reason"),
            ("indigo_create_job", #"{"reason":"x"}"#, "client_id or client_name"),
            ("indigo_create_job", #"{"client_name":"Ana","quote_id":"q1","reason":"x"}"#, "does not take quote_id"),
            ("indigo_update_job", #"{"job_id":"j1","reason":"x","expected_updated_at":"t"}"#, "at least one change"),
            ("indigo_update_job", #"{"job_id":"j1","status":"cancelled","reason":"x"}"#, "expected_updated_at"),
            ("indigo_assign_worker", #"{"job_id":"j1","worker_id":"w1","reason":"x"}"#, "expected_updated_at"),
            ("indigo_create_quote_draft", #"{"client_name":"Ana","total":120,"reason":"x"}"#, "does not take total"),
            ("indigo_create_quote_draft", #"{"client_name":"Ana","line_items":[{"lineItemId":"s1"}],"reason":"x"}"#, "do not take lineItemId"),
            ("indigo_create_quote_draft", #"{"client_name":"Ana","line_items":[{"line_item_id":"s1","name":"Deep clean"}],"reason":"x"}"#, "not both"),
            ("indigo_create_service", #"{"name":"Windows","price":40,"price_by_size":{"small":10},"reason":"x"}"#, "small, medium and large"),
            ("indigo_update_service", #"{"service_id":"s1","price":45,"reason":"x"}"#, "expected_updated_at"),
            ("indigo_update_service", #"{"service_id":"s1","expected_updated_at":"t","reason":"x"}"#, "at least one change"),
            ("indigo_update_service", #"{"service_id":"s1","expected_updated_at":"t","one_price":true,"price_by_size":{"small":1,"medium":2,"large":3},"reason":"x"}"#, "not both"),
        ]
        for (name, arguments, expected) in cases {
            let outcome = await hub.run(call: call(name, arguments), approved: true)
            XCTAssertFalse(outcome.succeeded, name)
            XCTAssertTrue(outcome.resultText.contains(expected), "\(name): \(outcome.resultText)")
        }
        XCTAssertTrue(FakeIndigoProtocol.seen.isEmpty)
    }

    func testQuoteDraftMapsLineItemsAndClearingADateSendsNull() throws {
        let quote = try XCTUnwrap(IndigoConnector.action(forTool: "indigo_create_quote_draft"))
        let body = try IndigoConnector.body(for: quote, args: [
            "client_id": .string("c1"), "reason": .string("Walkthrough today"),
            "line_items": .array([.object(["line_item_id": .string("s1"), "size": .string("Large"), "quantity": .number(2)])]),
            "addons": .array([.object(["name": .string("Fridge"), "price": .number(25)])]),
        ], dryRun: false)
        XCTAssertEqual(body["lineItems"], .array([.object(["lineItemId": .string("s1"), "size": .string("Large"), "quantity": .number(2)])]))
        XCTAssertEqual(body["addons"], .array([.object(["name": .string("Fridge"), "price": .number(25)])]))
        XCTAssertNil(body["dryRun"])

        let update = try XCTUnwrap(IndigoConnector.action(forTool: "indigo_update_job"))
        let cleared = try IndigoConnector.body(for: update, args: ["job_id": .string("j1"), "scheduled_date": .string(""), "expected_updated_at": .string("t"), "reason": .string("Unscheduled")], dryRun: false)
        XCTAssertEqual(cleared["scheduledDate"], .null)

        // A list price can be overridden on the quote, and the price list itself edited.
        let priced = try IndigoConnector.body(for: quote, args: ["client_name": .string("Ana"), "reason": .string("x"), "line_items": .array([.object(["line_item_id": .string("s1"), "price": .number(80)])])], dryRun: false)
        XCTAssertEqual(priced["lineItems"], .array([.object(["lineItemId": .string("s1"), "price": .number(80)])]))
        let service = try XCTUnwrap(IndigoConnector.action(forTool: "indigo_update_service"))
        XCTAssertEqual(service.path, "/api/integrations/agentsam/services/update")
        let retire = try IndigoConnector.body(for: service, args: ["service_id": .string("s1"), "expected_updated_at": .string("t"), "active": .bool(false), "one_price": .bool(true), "description": .string(""), "reason": .string("Not offered any more")], dryRun: false)
        XCTAssertEqual(retire, ["serviceId": .string("s1"), "expectedUpdatedAt": .string("t"), "active": .bool(false), "priceBySize": .null, "description": .null, "reason": .string("Not offered any more")])
        let create = try XCTUnwrap(IndigoConnector.action(forTool: "indigo_create_service"))
        XCTAssertEqual(create.path, "/api/integrations/agentsam/services/create")
    }

    func testIndigoErrorsBecomePlainSentencesWithoutSecrets() async throws {
        let (hub, _) = try await makeHub(indigoWrite: true)
        let args = #"{"job_id":"j1","worker_id":"w1","expected_updated_at":"t","reason":"x"}"#
        FakeIndigoProtocol.reset([(409, #"{"ok":false,"error":{"code":"schedule_conflict","message":"Worker already assigned to another job on this date","field":"workerId"}}"#)])
        let conflict = await hub.run(call: call("indigo_assign_worker", args), approved: true)
        XCTAssertFalse(conflict.succeeded)
        XCTAssertTrue(conflict.resultText.contains("schedule_conflict"))
        XCTAssertTrue(conflict.resultText.contains("Nothing was changed"))

        FakeIndigoProtocol.reset([(401, #"{"error":"Unauthorized"}"#)])
        let unauthorized = await hub.run(call: call("indigo_assign_worker", args), approved: true)
        XCTAssertTrue(unauthorized.resultText.contains("AGENTSAM_MALOON_WRITE_TOKEN"))
        XCTAssertFalse(unauthorized.resultText.contains("write-token"))

        FakeIndigoProtocol.reset([(404, "<html>Not found</html>")])
        let missing = await hub.run(call: call("indigo_assign_worker", args), approved: true)
        XCTAssertTrue(missing.resultText.contains("does not offer Ada's change endpoints yet"))

        FakeIndigoProtocol.reset([(200, #"{"ok":true,"replayed":true}"#)])
        let replayed = await hub.run(call: call("indigo_assign_worker", args), approved: true)
        XCTAssertTrue(replayed.succeeded)
        XCTAssertTrue(replayed.resultText.contains("nothing ran twice"))
    }

    func testSnapshotUsesTheReadTokenAndCanBeNarrowed() async throws {
        let (hub, _) = try await makeHub()
        FakeIndigoProtocol.reset([(200, #"{"schemaVersion":1,"generatedAt":"g","timeZone":"America/Chicago","business":{"name":"Maloon"},"jobs":[{"id":"j1"}],"quotes":[],"workers":[],"services":[]}"#)])
        let outcome = await hub.run(call: call("indigo_snapshot", #"{"sections":["jobs"]}"#), readOnly: true)
        XCTAssertTrue(outcome.succeeded, outcome.resultText)
        XCTAssertTrue(outcome.resultText.contains("\"j1\""))
        XCTAssertFalse(outcome.resultText.contains("Maloon"))
        XCTAssertEqual(FakeIndigoProtocol.seen.first?.headers["authorization"], "Bearer read-token")
        XCTAssertEqual(FakeIndigoProtocol.seen.first?.path, "/api/integrations/agentsam/snapshot")
    }

    func testOldPermissionsLoadWithIndigoChangesOff() throws {
        let old = try JSONDecoder().decode(ConnectorPermissions.self, from: Data(#"{"sendEmail":true,"createDraft":false,"dnsWrite":false,"githubWrite":false,"adsWrite":true}"#.utf8))
        XCTAssertFalse(old.indigoWrite)
        XCTAssertTrue(ConnectorPermissions.all.indigoWrite)
        XCTAssertFalse(ConnectorPermissions(indigoWrite: true).intersected(with: ConnectorPermissions()).indigoWrite)
    }
}
