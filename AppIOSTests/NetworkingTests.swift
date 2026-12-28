import XCTest
@testable import AgentSamiOS

final class NetworkingTests: XCTestCase {
    private let baseURL = URL(string: "https://ada.example.com")!

    func testMeDecodesFixtureAndUsesPersonalBearerToken() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: try fixtureData("auth-me"), statusCode: 200))]
        let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", language: .english, httpClient: http)

        let me = try await client.me()

        XCTAssertEqual(me.name, "Example Person")
        XCTAssertEqual(me.role, .member)
        XCTAssertEqual(me.user?.email, "person@example.com")
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://ada.example.com/api/auth/me")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer unit-test-secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en")
        XCTAssertEqual(request.httpMethod, "GET")
    }

    func testConversationDecodesOptionalFieldsAndUnknownActivityState() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: try fixtureData("conversation"), statusCode: 200))]
        let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", httpClient: http)
        let id = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!

        let conversation = try await client.conversation(id: id)

        XCTAssertTrue(conversation.running)
        XCTAssertEqual(conversation.messages.count, 2)
        XCTAssertNil(conversation.messages[0].steps)
        XCTAssertEqual(conversation.messages[1].activity.first?.state, "waitingForFutureState")
        XCTAssertEqual(conversation.messages[1].steps?.first?.label, "Reading notes")
    }

    func testMessageBodyContainsLanguageAndTimeZone() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: try fixtureData("conversation"), statusCode: 202))]
        let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", language: .spanish, httpClient: http)
        let id = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!

        _ = try await client.sendMessage("Hello Ada", conversationID: id, timeZone: "America/New_York")

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(object["text"] as? String, "Hello Ada")
        XCTAssertEqual(object["language"] as? String, "es")
        XCTAssertEqual(object["timeZone"] as? String, "America/New_York")
        XCTAssertEqual(http.requests.count, 1, "A message send must never be retried automatically")
    }

    func testMapsTypedServerErrorsWithoutLeakingToken() async {
        let cases: [(Int, String, AdaAPIError)] = [
            (400, "No model provider", .badRequest("No model provider")),
            (401, "Raw server detail", .invalidCredentials),
            (403, "Admins only", .permissionDenied("Admins only")),
            (404, "Conversation missing", .notFound("Conversation missing")),
            (409, "Already running", .conflict("Already running")),
            (500, "Server unavailable", .server(status: 500, message: "Server unavailable")),
        ]

        for (status, reason, expected) in cases {
            let http = FakeHTTPClient()
            let data = try! JSONSerialization.data(withJSONObject: ["reason": reason])
            http.results = [.success(HTTPResponse(data: data, statusCode: status))]
            let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", httpClient: http)
            do {
                _ = try await client.me()
                XCTFail("Expected HTTP \(status) to throw")
            } catch {
                XCTAssertEqual(error as? AdaAPIError, expected)
                XCTAssertFalse(error.localizedDescription.contains("unit-test-secret"))
            }
        }
    }

    func testConversationEndpointsUseExpectedMethodsPathsAndBody() async throws {
        let http = FakeHTTPClient()
        http.results = [
            .success(HTTPResponse(data: Data("[]".utf8), statusCode: 200)),
            .success(HTTPResponse(data: try fixtureData("conversation"), statusCode: 201)),
            .success(HTTPResponse(data: Data("{\"ok\":true}".utf8), statusCode: 202))
        ]
        let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", httpClient: http)
        let id = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")!

        _ = try await client.conversations()
        _ = try await client.createConversation(projectName: "Personal")
        try await client.stopConversation(id: id)

        XCTAssertEqual(http.requests.map(\.httpMethod), ["GET", "POST", "POST"])
        XCTAssertEqual(http.requests[0].url?.path, "/api/conversations")
        XCTAssertEqual(http.requests[1].url?.path, "/api/conversations")
        XCTAssertEqual(http.requests[2].url?.path, "/api/conversations/\(id.uuidString)/stop")
        let body = try XCTUnwrap(http.requests[1].httpBody)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["projectName"] as? String, "Personal")
    }

    func testMalformedSuccessResponseIsDecodingFailure() async {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: Data("not-json".utf8), statusCode: 200))]
        let client = AdaAPIClient(baseURL: baseURL, token: "unit-test-secret", httpClient: http)
        do {
            _ = try await client.me()
            XCTFail("Expected decoding to fail")
        } catch {
            XCTAssertEqual(error as? AdaAPIError, .decodingFailed)
        }
    }
}
