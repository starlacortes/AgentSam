import XCTest
@testable import AgentSamiOS

final class ServerConnectionTests: XCTestCase {
    func testAddsHTTPSAndRemovesTrailingSlash() throws {
        let url = try ServerURLValidator.normalize(" ada.example.com/ ", allowsLocalHTTP: false)
        XCTAssertEqual(url.absoluteString, "https://ada.example.com")
    }

    func testAllowsLoopbackHTTPOnlyWhenExplicitlyEnabled() throws {
        let url = try ServerURLValidator.normalize("http://127.0.0.1:8080", allowsLocalHTTP: true)
        XCTAssertEqual(url.host(), "127.0.0.1")
        XCTAssertEqual(url.port, 8080)
        XCTAssertThrowsError(try ServerURLValidator.normalize("http://127.0.0.1:8080", allowsLocalHTTP: false)) {
            XCTAssertEqual($0 as? ServerURLValidationError, .insecureRemoteServer)
        }
    }

    func testRejectsRemoteHTTP() {
        XCTAssertThrowsError(try ServerURLValidator.normalize("http://ada.example.com", allowsLocalHTTP: true)) {
            XCTAssertEqual($0 as? ServerURLValidationError, .insecureRemoteServer)
        }
    }

    func testRejectsCredentialsPathsAndQueries() {
        let inputs = [
            "https://person:secret@ada.example.com",
            "https://ada.example.com/api",
            "https://ada.example.com?token=secret",
        ]
        for input in inputs {
            XCTAssertThrowsError(try ServerURLValidator.normalize(input, allowsLocalHTTP: true), input) {
                XCTAssertEqual($0 as? ServerURLValidationError, .invalid)
            }
        }
    }

    func testRejectsEmptyAndUnsupportedSchemes() {
        XCTAssertThrowsError(try ServerURLValidator.normalize(" ", allowsLocalHTTP: true)) {
            XCTAssertEqual($0 as? ServerURLValidationError, .empty)
        }
        XCTAssertThrowsError(try ServerURLValidator.normalize("ftp://ada.example.com", allowsLocalHTTP: true)) {
            XCTAssertEqual($0 as? ServerURLValidationError, .invalid)
        }
    }
}

final class TokenStoreTests: XCTestCase {
    func testInMemoryStoreSaveReadReplaceAndDelete() throws {
        let store = InMemoryTokenStore()
        XCTAssertNil(try store.readToken())
        try store.saveToken("first")
        XCTAssertEqual(try store.readToken(), "first")
        try store.saveToken("replacement")
        XCTAssertEqual(try store.readToken(), "replacement")
        try store.removeToken()
        XCTAssertNil(try store.readToken())
    }
}
