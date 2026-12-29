import XCTest
@testable import AgentSamiOS

final class PushNotificationsTests: XCTestCase {
    private let baseURL = URL(string: "https://ada.example.com")!
    private let token = String(repeating: "ab", count: 32)

    func testPayloadReadsWhatTheServerSends() throws {
        let conversation = UUID(), action = UUID()
        // The server's JSON, as iOS hands it to the app.
        let json = #"{"aps":{"alert":{"title":"Ada needs your approval","body":"Send"},"category":"ADA_APPROVAL"},"ada":{"kind":"approval","conversationID":"\#(conversation.uuidString)","actionID":"\#(action.uuidString)","expiresAt":1900000000}}"#
        let userInfo = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [AnyHashable: Any])
        let payload = try XCTUnwrap(PushPayload(userInfo: userInfo))
        XCTAssertEqual(payload.kind, .approval)
        XCTAssertEqual(payload.conversationID, conversation)
        XCTAssertEqual(payload.actionID, action)
        XCTAssertEqual(payload.expiresAt, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertNil(PushPayload(userInfo: ["aps": [:]]), "not Ada's")
        XCTAssertNil(PushPayload(userInfo: ["ada": ["kind": "something-new"]]))
    }

    func testTheOpenChatStaysQuiet() {
        let open = UUID()
        XCTAssertFalse(PushPayload(kind: .reply, conversationID: open).showsWhileOpen(visibleChats: [open]))
        XCTAssertFalse(PushPayload(kind: .approval, conversationID: open).showsWhileOpen(visibleChats: [open]))
        XCTAssertTrue(PushPayload(kind: .reply, conversationID: UUID()).showsWhileOpen(visibleChats: [open]))
        XCTAssertTrue(PushPayload(kind: .test).showsWhileOpen(visibleChats: [open]))
    }

    func testDeviceTokenIsLowercaseHex() {
        XCTAssertEqual(Data([0x00, 0xAB, 0x10, 0xFF]).hexToken, "00ab10ff")
    }

    func testChatsOnScreenAreCounted() async {
        await MainActor.run {
            let push = PushNotifications.shared
            let chat = UUID()
            push.chatAppeared(chat)
            push.chatAppeared(chat) // voice mode over the same chat
            push.chatDisappeared(chat)
            XCTAssertTrue(push.visibleChatIDs.contains(chat))
            push.chatDisappeared(chat)
            XCTAssertFalse(push.visibleChatIDs.contains(chat))
        }
    }

    func testRegisterSendsTokenEnvironmentAndLanguage() async throws {
        let http = FakeHTTPClient()
        let status = #"{"configured":false,"registered":true,"preferences":{"approvals":true,"jobs":true,"automations":true,"replies":false,"previews":true},"devices":1,"problem":"Ada's server isn't set up to send iPhone notifications yet."}"#
        http.results = [.success(HTTPResponse(data: Data(status.utf8), statusCode: 200))]
        let client = AdaAPIClient(baseURL: baseURL, token: "secret", language: .english, httpClient: http)

        let result = try await client.registerPush(token: token, environment: .sandbox, label: "iPhone", preferences: nil)

        XCTAssertFalse(result.configured)
        XCTAssertTrue(result.registered)
        XCTAssertFalse(result.preferences.replies)
        XCTAssertEqual(result.problem, "Ada's server isn't set up to send iPhone notifications yet.")
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://ada.example.com/api/push/apns/register")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["token"] as? String, token)
        XCTAssertEqual(body["environment"] as? String, "sandbox")
        XCTAssertNotNil(body["language"] as? String)
    }

    func testStatusAsksAboutThisIPhoneAndPreferencesUseTheServersKeys() async throws {
        let http = FakeHTTPClient()
        let status = #"{"configured":true,"registered":true,"preferences":{"approvals":true,"jobs":false,"automations":true,"replies":true,"previews":false},"devices":2}"#
        http.results = [
            .success(HTTPResponse(data: Data(status.utf8), statusCode: 200)),
            .success(HTTPResponse(data: Data(status.utf8), statusCode: 200)),
        ]
        let client = AdaAPIClient(baseURL: baseURL, token: "secret", httpClient: http)

        let loaded = try await client.pushStatus(token: token)
        XCTAssertNil(loaded.problem)
        XCTAssertFalse(loaded.preferences.jobs)
        XCTAssertEqual(http.requests.first?.url?.absoluteString, "https://ada.example.com/api/push/apns?token=\(token)")

        _ = try await client.setPushPreferences(PushPreferences(replies: false), token: token)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(http.requests.last?.httpBody)) as? [String: Any])
        let preferences = try XCTUnwrap(sent["preferences"] as? [String: Bool])
        XCTAssertEqual(Set(preferences.keys), ["approvals", "jobs", "automations", "replies", "previews"])
        XCTAssertEqual(preferences["replies"], false)
    }

    func testEveryNotificationStringHasSpanish() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("AppIOS/Resources/Notifications.xcstrings"))) as? [String: Any]
        let strings = try XCTUnwrap(catalog?["strings"] as? [String: Any])
        for (key, entry) in strings {
            let unit = (((entry as? [String: Any])?["localizations"] as? [String: Any])?["es"] as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = try XCTUnwrap(unit?["value"] as? String, "No Spanish for \"\(key)\"")
            XCTAssertFalse(value.isEmpty)
        }
        // Every key the code uses is in the catalog.
        let regex = try NSRegularExpression(pattern: #"pushText\("((?:[^"\\]|\\.)*)"\)"#)
        var used: Set<String> = []
        for case let url as URL in FileManager.default.enumerator(at: root.appendingPathComponent("AppIOS"), includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                used.insert((source as NSString).substring(with: match.range(at: 1)).replacingOccurrences(of: #"\""#, with: "\""))
            }
        }
        XCTAssertGreaterThan(used.count, 20)
        XCTAssertEqual(used.subtracting(strings.keys), [], "Keys used in code but missing from Notifications.xcstrings")
    }

    func testBuiltAppCarriesSpanishNotifications() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj"))
        let spanish = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(spanish.localizedString(forKey: "Approve", value: nil, table: "Notifications"), "Aprobar")
        XCTAssertEqual(spanish.localizedString(forKey: "Deny", value: nil, table: "Notifications"), "Rechazar")
    }
}
