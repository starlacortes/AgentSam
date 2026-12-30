import XCTest
@testable import AgentSamiOS

final class SettingsMemoryTests: XCTestCase {
    static func data(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }
    static let pinID = "6F9619FF-8B86-D011-B42D-00C04FC964FF"

    static func memory(enabled: Bool = true, pinned: [[String: Any]] = []) -> [String: Any] {
        ["enabled": enabled, "markdown": "- Prefers short answers.", "sources": [["conversationID": UUID().uuidString, "userMessageID": "a", "assistantMessageID": "b", "timestamp": "2026-12-20T10:00:00Z"]],
         "updatedAt": "2026-12-20T10:00:00.5Z", "compactionCount": 2, "pendingEntries": 0, "pinned": pinned]
    }

    static let pin: [String: Any] = ["id": pinID, "text": "My dog is Luna.", "createdAt": "2026-12-20T10:00:00Z", "origin": "person"]
    static let topic: [String: Any] = [
        "id": UUID().uuidString, "topic": "Q4 budget", "facts": "Approved.", "keywords": ["budget"], "conversationID": UUID().uuidString,
        "conversationTitle": "Budget", "messageID": UUID().uuidString, "createdAt": "2026-12-20T10:00:00Z",
    ]

    private func client(_ http: FakeHTTPClient) -> AdaAPIClient {
        AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "secret", httpClient: http)
    }

    private func ok(_ value: Any) -> Result<HTTPResponse, Error> { .success(HTTPResponse(data: Self.data(value), statusCode: 200)) }

    func testDecodesAnOlderMemoryWithoutPins() throws {
        var json = Self.memory()
        json["pinned"] = nil
        let memory: WorkspaceMemory = try AdaAPIClient.decodeAutomations(Self.data(json))
        XCTAssertEqual(memory.pinned, [])
        XCTAssertEqual(memory.compactionCount, 2)
    }

    @MainActor
    func testRememberEditRemoveAndToggleMatchTheWeb() async throws {
        let http = FakeHTTPClient()
        http.results = [
            ok(Self.memory()), ok([Self.topic]),
            ok(Self.memory(pinned: [Self.pin])),
            ok(Self.memory(pinned: [Self.pin])),
            ok(Self.memory()),
            ok(Self.memory(enabled: false)),
        ]
        let model = MemoryModel(api: client(http))
        await model.refresh()
        XCTAssertEqual(model.coverage.first?.topic, "Q4 budget")

        let added = await model.remember("  My dog is Luna.  ")
        XCTAssertTrue(added)
        let item = try XCTUnwrap(model.memory?.pinned.first)
        _ = await model.edit(item, to: "My dog is called Luna.")
        await model.remove(item)
        await model.setEnabled(false)
        XCTAssertEqual(model.memory?.enabled, false)

        let requests = http.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "POST", "PUT", "DELETE", "PATCH"])
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/api/workspace/memory", "/api/workspace/coverage", "/api/workspace/memory/pinned",
            "/api/workspace/memory/pinned/\(Self.pinID)", "/api/workspace/memory/pinned/\(Self.pinID)", "/api/workspace/memory",
        ])
        let add = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[2].httpBody)) as? [String: Any]
        XCTAssertEqual(add?["text"] as? String, "My dog is Luna.")
        let edit = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[3].httpBody)) as? [String: Any]
        XCTAssertEqual(edit?["text"] as? String, "My dog is called Luna.")
        let patch = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[5].httpBody)) as? [String: Any]
        XCTAssertEqual(patch?["enabled"] as? Bool, false)
    }

    @MainActor
    func testForgetSaysHowMuchWentAndNeedsThreeLetters() async throws {
        let http = FakeHTTPClient()
        http.results = [
            ok(["result": ["pinnedRemoved": 1, "summaryLinesRemoved": 2, "pendingRemoved": 0, "indexRemoved": 1], "memory": Self.memory()]),
            ok([]),
            ok(["result": ["pinnedRemoved": 0, "summaryLinesRemoved": 0, "pendingRemoved": 0], "memory": Self.memory()]),
            ok([]),
        ]
        let model = MemoryModel(api: client(http))
        let tooShort = await model.forget(about: "ab")
        XCTAssertFalse(tooShort)
        XCTAssertTrue(http.requests.isEmpty)

        _ = await model.forget(about: "Luna")
        XCTAssertEqual(model.forgetNote, settingsText("Forgot \("4") item(s) about “\("Luna")”."))
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(http.requests[0].httpBody)) as? [String: Any]
        XCTAssertEqual(body?["about"] as? String, "Luna")

        _ = await model.forget(about: "unicorns")
        XCTAssertEqual(model.forgetNote, settingsText("Nothing in memory mentions “\("unicorns")”."))
    }

    @MainActor
    func testShowsTheServerReason() async {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: Self.data(["reason": "That looks like a secret."]), statusCode: 400))]
        let model = MemoryModel(api: client(http))
        let saved = await model.remember("password 1234")
        XCTAssertFalse(saved)
        XCTAssertEqual(model.errorMessage, "That looks like a secret.")
    }
}
