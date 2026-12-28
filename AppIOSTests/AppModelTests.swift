import XCTest
@testable import AgentSamiOS

@MainActor
final class AppModelTests: XCTestCase {
    func testSuccessfulConnectValidatesBeforePersisting() async {
        let tokens = InMemoryTokenStore()
        let urls = InMemoryServerURLStore()
        let api = FakeAdaAPIClient(result: .success(makeMe(role: .admin)))
        let model = AppModel(tokenStore: tokens, serverURLStore: urls) { _, _ in api }

        await model.connect(rawURL: "ada.example.com/", rawToken: "  personal-token  ")

        XCTAssertEqual(model.state, .connected(makeMe(role: .admin)))
        XCTAssertEqual(model.connectedServerURL?.absoluteString, "https://ada.example.com")
        XCTAssertEqual(tokens.token, "personal-token")
        XCTAssertEqual(tokens.saveCount, 1)
        XCTAssertEqual(urls.value, "https://ada.example.com")
    }

    func testFailedReplacementPreservesWorkingCredentials() async {
        let tokens = InMemoryTokenStore(token: "working-token")
        let urls = InMemoryServerURLStore(value: "https://working.example.com")
        let api = FakeAdaAPIClient(result: .failure(AdaAPIError.invalidCredentials))
        let model = AppModel(tokenStore: tokens, serverURLStore: urls) { _, _ in api }

        await model.connect(rawURL: "new.example.com", rawToken: "new-token")

        guard case .failed(let message, let canEdit) = model.state else {
            return XCTFail("Expected a visible connection failure")
        }
        XCTAssertTrue(canEdit)
        XCTAssertFalse(message.isEmpty)
        XCTAssertEqual(tokens.token, "working-token")
        XCTAssertEqual(tokens.saveCount, 0)
        XCTAssertEqual(urls.value, "https://working.example.com")
    }

    func testRestoreUsesSavedPersonalToken() async {
        let tokens = InMemoryTokenStore(token: "saved-token")
        let urls = InMemoryServerURLStore(value: "https://ada.example.com")
        let api = FakeAdaAPIClient(result: .success(makeMe(name: "Restored Person")))
        let model = AppModel(tokenStore: tokens, serverURLStore: urls) { url, token in
            XCTAssertEqual(url.absoluteString, "https://ada.example.com")
            XCTAssertEqual(token, "saved-token")
            return api
        }

        await model.restore()

        XCTAssertEqual(model.state, .connected(makeMe(name: "Restored Person")))
    }

    func testMissingSavedTokenShowsConnect() async {
        let model = AppModel(
            tokenStore: InMemoryTokenStore(),
            serverURLStore: InMemoryServerURLStore(value: "https://ada.example.com")
        ) { _, _ in
            XCTFail("No request should run without a token")
            return FakeAdaAPIClient(result: .failure(AdaAPIError.invalidCredentials))
        }

        await model.restore()
        XCTAssertEqual(model.state, .disconnected)
    }

    func testSignOutRemovesTokenAndClearsAccountState() async {
        let tokens = InMemoryTokenStore()
        let urls = InMemoryServerURLStore()
        let api = FakeAdaAPIClient(result: .success(makeMe()))
        let model = AppModel(tokenStore: tokens, serverURLStore: urls) { _, _ in api }
        await model.connect(rawURL: "ada.example.com", rawToken: "personal-token")

        model.signOut()

        XCTAssertNil(tokens.token)
        XCTAssertNil(model.connectedServerURL)
        XCTAssertEqual(model.state, .disconnected)
        XCTAssertEqual(urls.value, "https://ada.example.com", "The non-secret server address remains available for reconnection")
    }

    func testBlankTokenDoesNotRunNetworkRequest() async {
        let model = AppModel(tokenStore: InMemoryTokenStore(), serverURLStore: InMemoryServerURLStore()) { _, _ in
            XCTFail("No request should run for a blank token")
            return FakeAdaAPIClient(result: .failure(AdaAPIError.invalidCredentials))
        }

        await model.connect(rawURL: "ada.example.com", rawToken: "  ")

        guard case .failed(let message, _) = model.state else {
            return XCTFail("Expected validation failure")
        }
        XCTAssertEqual(message, "Enter a personal app token.")
    }
    func testRestoreWhileOfflineKeepsTokenAndShowsUnreachable() async {
        let tokens = InMemoryTokenStore(token: "saved-token")
        let urls = InMemoryServerURLStore(value: "https://ada.example.com")
        let api = FakeAdaAPIClient(result: .failure(AdaAPIError.transport("The Internet connection appears to be offline.")))
        let model = AppModel(tokenStore: tokens, serverURLStore: urls) { _, _ in api }

        await model.restore()

        XCTAssertEqual(model.state, .unreachable(message: "The Internet connection appears to be offline."))
        XCTAssertEqual(tokens.token, "saved-token", "Being offline must not cost the saved token")
        XCTAssertTrue(model.hasSavedToken)
    }

    func testRestoreWhenServerIsDownShowsUnreachable() async {
        let api = FakeAdaAPIClient(result: .failure(AdaAPIError.server(status: 502, message: "Bad gateway")))
        let model = AppModel(
            tokenStore: InMemoryTokenStore(token: "saved-token"),
            serverURLStore: InMemoryServerURLStore(value: "https://ada.example.com")
        ) { _, _ in api }

        await model.restore()

        XCTAssertEqual(model.state, .unreachable(message: "Bad gateway"))
    }

    func testRestoreWithRevokedTokenStillAsksForANewOne() async {
        let api = FakeAdaAPIClient(result: .failure(AdaAPIError.invalidCredentials))
        let model = AppModel(
            tokenStore: InMemoryTokenStore(token: "revoked-token"),
            serverURLStore: InMemoryServerURLStore(value: "https://ada.example.com")
        ) { _, _ in api }

        await model.restore()

        guard case .failed = model.state else { return XCTFail("A revoked token should open the connect form") }
    }

    func testRetryRestoreConnectsOnceAdaIsReachable() async {
        let api = FakeAdaAPIClient(result: .failure(AdaAPIError.transport("Offline")))
        let model = AppModel(
            tokenStore: InMemoryTokenStore(token: "saved-token"),
            serverURLStore: InMemoryServerURLStore(value: "https://ada.example.com")
        ) { _, _ in api }
        await model.restore()

        api.result = .success(makeMe(name: "Back Online"))
        await model.retryRestore()

        XCTAssertEqual(model.state, .connected(makeMe(name: "Back Online")))
    }

    func testEditConnectionKeepsTokenAndBlankTokenReusesIt() async {
        let tokens = InMemoryTokenStore(token: "saved-token")
        let api = FakeAdaAPIClient(result: .failure(AdaAPIError.transport("Offline")))
        var usedTokens: [String] = []
        let model = AppModel(tokenStore: tokens, serverURLStore: InMemoryServerURLStore(value: "https://old.example.com")) { _, token in
            usedTokens.append(token)
            return api
        }
        await model.restore()

        model.editConnection()
        XCTAssertEqual(model.state, .disconnected)
        XCTAssertEqual(tokens.token, "saved-token")

        api.result = .success(makeMe())
        await model.connect(rawURL: "new.example.com", rawToken: "   ")

        XCTAssertEqual(model.state, .connected(makeMe()))
        XCTAssertEqual(usedTokens.last, "saved-token")
    }
}
