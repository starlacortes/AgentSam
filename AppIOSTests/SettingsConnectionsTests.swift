import XCTest
@testable import AgentSamiOS

final class SettingsConnectionsTests: XCTestCase {
    static func data(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }

    static func status(_ id: String = "github", configured: Bool = true, enabled: Bool = true, permissions: [String: Bool]? = nil) -> [String: Any] {
        [
            "id": id, "name": id == "github" ? "GitHub" : "Gmail", "detail": "Reads code.", "enabled": enabled,
            "configured": configured, "oauthAvailable": true,
            "permissions": permissions ?? ["sendEmail": false, "createDraft": false, "dnsWrite": false, "githubWrite": false, "adsWrite": false],
        ]
    }

    private func client(_ http: FakeHTTPClient) -> AdaAPIClient {
        AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "secret", httpClient: http)
    }

    private func ok(_ value: Any) -> Result<HTTPResponse, Error> { .success(HTTPResponse(data: Self.data(value), statusCode: 200)) }

    func testDecodesOlderPermissionsWithoutAdsWrite() throws {
        let json: [String: Any] = Self.status(permissions: ["sendEmail": true, "createDraft": true, "dnsWrite": false, "githubWrite": true])
        let status: ConnectorStatus = try AdaAPIClient.decodeConnections(Self.data(json))
        XCTAssertTrue(status.permissions.sendEmail)
        XCTAssertTrue(status.permissions.githubWrite)
        XCTAssertFalse(status.permissions.adsWrite)
        XCTAssertTrue(status.usesToken)
        XCTAssertFalse(status.usesGoogleSignIn)
    }

    func testRequestsMatchTheWebApp() async throws {
        let http = FakeHTTPClient()
        http.results = [
            ok([Self.status()]),
            ok(Self.status(enabled: false)),
            ok(["ok": true, "message": "Signed in as octo."]),
            ok(["ok": true, "detail": "Disconnected"]),
            ok(["ok": true, "detail": "Stored"]),
            ok(["ok": true, "detail": "Stored"]),
            ok(["url": "https://accounts.google.com/o/oauth2/v2/auth?x=1"]),
        ]
        let api = client(http)
        _ = try await api.connectors()
        _ = try await api.updateConnector(id: "github", enabled: false, permissions: nil)
        let result = try await api.testConnector(id: "github")
        try await api.disconnectConnector(id: "github")
        try await api.saveConnectorToken(id: "github", token: "ghp_example")
        try await api.saveGoogleAdsCredentials(developerToken: nil, customerID: "123-456")
        let url = try await api.authorizeConnector(id: "gmail")

        XCTAssertEqual(result, ConnectorTestResult(ok: true, message: "Signed in as octo."))
        XCTAssertEqual(url.host, "accounts.google.com")
        let requests = http.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "PATCH", "POST", "POST", "POST", "POST", "POST"])
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/api/connectors", "/api/connectors/github", "/api/connectors/github/test", "/api/connectors/github/disconnect",
            "/api/connectors/github/token", "/api/connectors/googleads/credentials", "/api/connectors/gmail/authorize",
        ])
        let patch = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[1].httpBody)) as? [String: Any]
        XCTAssertEqual(patch?["enabled"] as? Bool, false)
        XCTAssertNil(patch?["permissions"])
        let token = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[4].httpBody)) as? [String: Any]
        XCTAssertEqual(token?["key"] as? String, "ghp_example")
        let ads = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[5].httpBody)) as? [String: Any]
        XCTAssertEqual(ads?["customerId"] as? String, "123-456")
        XCTAssertNil(ads?["developerToken"])
        let authorize = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[6].httpBody)) as? [String: Any]
        XCTAssertEqual(authorize?["clientKind"] as? String, "browser")
    }

    func testRefusesANonHTTPSSignInAddress() async {
        let http = FakeHTTPClient()
        http.results = [ok(["url": "javascript:alert(1)"])]
        do {
            _ = try await client(http).authorizeConnector(id: "gmail")
            XCTFail("Expected a refusal")
        } catch {
            XCTAssertEqual((error as? AdaAPIError).map { if case .badRequest = $0 { true } else { false } }, true)
        }
    }

    @MainActor
    func testModelChangesPermissionTestsAndSavesToken() async throws {
        let http = FakeHTTPClient()
        http.results = [
            ok([Self.status()]),
            ok(Self.status(permissions: ["githubWrite": true])),
            ok(["ok": false, "message": "Token expired."]),
            ok(["ok": true, "detail": "Stored"]),
            ok(Self.status()),
        ]
        let model = ConnectionsModel(api: client(http), canEdit: true)
        await model.refresh()
        XCTAssertEqual(model.connectors.map(\.id), ["github"])

        await model.setPermission(\.githubWrite, to: true, id: "github")
        XCTAssertTrue(model.connector(id: "github")?.permissions.githubWrite == true)
        let patch = try JSONSerialization.jsonObject(with: XCTUnwrap(http.requests[1].httpBody)) as? [String: Any]
        XCTAssertEqual((patch?["permissions"] as? [String: Any])?["githubWrite"] as? Bool, true)

        await model.test(id: "github")
        XCTAssertEqual(model.notices["github"], .init(message: "Token expired.", ok: false))
        XCTAssertEqual(model.failureCount, 1)

        let saved = await model.saveToken("  ghp_new  ", id: "github")
        XCTAssertTrue(saved)
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(http.requests[3].httpBody)) as? [String: Any]
        XCTAssertEqual(body?["key"] as? String, "ghp_new")
        XCTAssertEqual(model.notices["github"]?.ok, true)
        XCTAssertTrue(model.busy.isEmpty)
    }

    @MainActor
    func testMembersGetAPlainAnswerWhenTheServerRefuses() async {
        let http = FakeHTTPClient()
        http.results = [
            ok([Self.status()]),
            .success(HTTPResponse(data: Self.data(["reason": "Admin access required."]), statusCode: 403)),
        ]
        let model = ConnectionsModel(api: client(http), canEdit: false)
        await model.refresh()
        await model.setEnabled(false, id: "github")
        XCTAssertEqual(model.notices["github"]?.ok, false)
        XCTAssertTrue(model.connector(id: "github")?.enabled == true)
    }

    @MainActor
    func testAnExpiredTokenSignsOut() async {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: Data(), statusCode: 401))]
        var signedOut = false
        let model = ConnectionsModel(api: client(http), canEdit: true, authenticationFailed: { signedOut = true })
        await model.refresh()
        XCTAssertTrue(signedOut)
        XCTAssertNotNil(model.errorMessage)
    }
}

final class SettingsLocalizationTests: XCTestCase {
    private var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }

    func testEverySettingsStringHasSpanish() throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("AppIOS/Resources/Settings.xcstrings"))) as? [String: Any]
        let strings = try XCTUnwrap(json?["strings"] as? [String: Any])
        XCTAssertGreaterThan(strings.count, 20)
        for (key, entry) in strings {
            let unit = (((entry as? [String: Any])?["localizations"] as? [String: Any])?["es"] as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = try XCTUnwrap(unit?["value"] as? String, "No Spanish for \"\(key)\"")
            XCTAssertFalse(value.isEmpty)
            XCTAssertEqual(value.components(separatedBy: "%@").count, key.components(separatedBy: "%@").count, "Placeholders differ for \"\(key)\"")
        }
    }

    func testBuiltAppCarriesSpanishSettings() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj"))
        let spanish = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(spanish.localizedString(forKey: "Connections", value: nil, table: "Settings"), "Conexiones")
        XCTAssertEqual(spanish.localizedString(forKey: "Connect %@", value: nil, table: "Settings"), "Conectar %@")
    }

    func testEveryKeyTheCodeUsesIsInTheCatalog() throws {
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("AppIOS/Resources/Settings.xcstrings"))) as? [String: Any]
        let keys = Set((catalog?["strings"] as? [String: Any] ?? [:]).keys)
        let regex = try NSRegularExpression(pattern: #"settingsText\("((?:[^"\\]|\\.)*)"\)"#)
        let interpolation = try NSRegularExpression(pattern: #"\\\([^)]*\)"#)
        var used: Set<String> = []
        for case let url as URL in FileManager.default.enumerator(at: root.appendingPathComponent("AppIOS"), includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let key = (source as NSString).substring(with: match.range(at: 1))
                used.insert(interpolation.stringByReplacingMatches(in: key, range: NSRange(key.startIndex..., in: key), withTemplate: "%@"))
            }
        }
        XCTAssertFalse(used.isEmpty)
        XCTAssertEqual(used.subtracting(keys), [], "Keys used in code but missing from Settings.xcstrings")
    }
}
