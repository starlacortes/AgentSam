import XCTest
@testable import AgentSamiOS

final class SettingsSkillsTests: XCTestCase {
    static func data(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }

    static func skill(_ id: String, origin: String = "ada", general: Bool = false, sharedCopy: Bool = false, updatedAt: String = "2026-12-20T10:00:00Z") -> [String: Any] {
        ["id": id, "name": "Weekly report", "whenToUse": "Asked for the weekly report.", "procedure": ["Pull numbers", "Write summary"],
         "origin": origin, "enabled": true, "updatedAt": updatedAt, "general": general, "sharedCopy": sharedCopy]
    }

    static let helper: [String: Any] = [
        "id": "research", "function": "research", "name": "researchAda", "role": "Find sources.", "groups": ["read", "browser"],
        "version": 3, "reason": "Cite sources.", "createdAt": "2026-12-01T10:00:00.123Z", "updatedAt": "2026-12-21T10:00:00.123Z", "history": [],
    ]

    private func client(_ http: FakeHTTPClient) -> AdaAPIClient {
        AdaAPIClient(baseURL: URL(string: "https://ada.example.com")!, token: "secret", httpClient: http)
    }

    private func ok(_ value: Any) -> Result<HTTPResponse, Error> { .success(HTTPResponse(data: Self.data(value), statusCode: 200)) }

    @MainActor
    func testLoadsSavedSkillsWithoutBuiltInsAndSpecialists() async {
        let http = FakeHTTPClient()
        http.results = [
            ok([Self.skill("builtin", origin: "builtIn"), Self.skill("old", updatedAt: "2026-12-01T10:00:00Z"), Self.skill("new", updatedAt: "2026-12-22T10:00:00Z")]),
            ok([Self.helper]),
        ]
        let model = SkillsModel(api: client(http), canShare: false)
        await model.refresh()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.saved.map(\.id), ["new", "old"])
        XCTAssertEqual(model.helpers.first?.name, "researchAda")
        XCTAssertEqual(model.helpers.first?.groups.map(SkillsModel.toolName), [settingsText("Read"), settingsText("Browser")])
        XCTAssertEqual(http.requests.compactMap { $0.url?.path }, ["/api/skills", "/api/helpers"])
    }

    @MainActor
    func testAdminSharesAndStopsSharing() async throws {
        let http = FakeHTTPClient()
        http.results = [
            ok([Self.skill("weekly", sharedCopy: true), Self.skill("weekly", general: true)]),
        ]
        let model = SkillsModel(api: client(http), canShare: true)
        let own = try JSONDecoder.iso.decode(ListedSkill.self, from: Self.data(Self.skill("weekly")))
        let shared = await model.share(own, general: true)
        XCTAssertTrue(shared)
        XCTAssertEqual(http.requests.first?.url?.path, "/api/skills/weekly/share")
        XCTAssertEqual(http.requests.first?.httpMethod, "POST")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(http.requests.first?.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["general"] as? Bool, true)
        // Both copies list, told apart by listID.
        XCTAssertEqual(Set(model.skills.map(\.listID)), ["weekly-own", "weekly-general"])
        XCTAssertEqual(SkillsModel.sharingText(for: model.skills[0]), settingsText("Yours, also shared"))
    }

    @MainActor
    func testMembersCannotShare() async throws {
        let http = FakeHTTPClient()
        let model = SkillsModel(api: client(http), canShare: false)
        let own = try JSONDecoder.iso.decode(ListedSkill.self, from: Self.data(Self.skill("weekly")))
        let shared = await model.share(own, general: true)
        XCTAssertFalse(shared)
        XCTAssertTrue(http.requests.isEmpty)
    }

    @MainActor
    func testShowsTheServerReasonWhenSharingFails() async throws {
        let http = FakeHTTPClient()
        http.results = [.success(HTTPResponse(data: Self.data(["reason": "That skill is not yours."]), statusCode: 400))]
        let model = SkillsModel(api: client(http), canShare: true)
        let own = try JSONDecoder.iso.decode(ListedSkill.self, from: Self.data(Self.skill("weekly")))
        _ = await model.share(own, general: true)
        XCTAssertEqual(model.errorMessage, "That skill is not yours.")
    }
}

extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
