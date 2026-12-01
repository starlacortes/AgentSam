import XCTest

final class AdaConfigTests: XCTestCase {
    func testBareHostGetsHTTPS() {
        XCTAssertEqual(AdaConfig.normalize("ada.example.com")?.absoluteString, "https://ada.example.com/")
        XCTAssertEqual(AdaConfig.normalize("  https://ada.example.com/  ")?.absoluteString, "https://ada.example.com/")
    }

    func testPlainHTTPOnlyForThisDeviceAndLocalNames() {
        XCTAssertEqual(AdaConfig.normalize("localhost:8080")?.absoluteString, "http://localhost:8080/")
        XCTAssertEqual(AdaConfig.normalize("http://kokofast.local:3000")?.absoluteString, "http://kokofast.local:3000/")
        XCTAssertNil(AdaConfig.normalize("http://ada.example.com"))
    }

    func testRefusesOtherSchemesAndEmptyText() {
        XCTAssertNil(AdaConfig.normalize(""))
        XCTAssertNil(AdaConfig.normalize("   "))
        XCTAssertNil(AdaConfig.normalize("ftp://ada.example.com"))
        XCTAssertNil(AdaConfig.normalize("javascript://ada.example.com"))
    }

    func testDropsCredentialsQueryAndFragment() {
        XCTAssertEqual(AdaConfig.normalize("https://me:secret@ada.example.com/?a=1#top")?.absoluteString, "https://ada.example.com/")
    }

    func testKeepsAPathPrefix() {
        XCTAssertEqual(AdaConfig.normalize("https://example.com/ada")?.absoluteString, "https://example.com/ada")
    }

    func testSameServerComparesSchemeHostAndPort() {
        let server = URL(string: "https://ada.example.com/")!
        XCTAssertTrue(AdaConfig.isSameServer(URL(string: "https://ADA.example.com/api/x")!, as: server))
        XCTAssertTrue(AdaConfig.isSameServer(URL(string: "https://ada.example.com:443/")!, as: server))
        XCTAssertFalse(AdaConfig.isSameServer(URL(string: "https://accounts.google.com/")!, as: server))
        XCTAssertFalse(AdaConfig.isSameServer(URL(string: "http://ada.example.com/")!, as: server))
        XCTAssertFalse(AdaConfig.isSameServer(URL(string: "https://ada.example.com:8443/")!, as: server))
    }

    func testRecognisesGoogleSignIn() {
        XCTAssertTrue(AdaConfig.isGoogleSignIn(URL(string: "https://accounts.google.com/o/oauth2/v2/auth?x=1")!))
        XCTAssertFalse(AdaConfig.isGoogleSignIn(URL(string: "https://www.google.com/")!))
        XCTAssertFalse(AdaConfig.isGoogleSignIn(URL(string: "https://example.com/accounts.google.com")!))
    }

    func testSafeFilename() {
        XCTAssertEqual(AdaConfig.safeFilename("report.md"), "report.md")
        XCTAssertEqual(AdaConfig.safeFilename("../../etc/passwd"), "passwd")
        XCTAssertEqual(AdaConfig.safeFilename(""), "download")
        XCTAssertEqual(AdaConfig.safeFilename(".."), "download")
    }
}
