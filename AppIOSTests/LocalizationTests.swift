import XCTest
@testable import AgentSamiOS

/// The app's words follow the iPhone's language. English is the source; Spanish comes from the String Catalogs.
final class LocalizationTests: XCTestCase {
    private func catalog(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AppIOS/Resources/\(name).xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(json?["strings"] as? [String: Any])
    }

    private func spanish(_ entry: Any) -> String? {
        let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any]
        let unit = (localizations?["es"] as? [String: Any])?["stringUnit"] as? [String: Any]
        return unit?["value"] as? String
    }

    private func specifiers(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "%(lld|ld|d|@)")
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }
    }

    func testEveryStringHasSpanishWithTheSamePlaceholders() throws {
        for name in ["Localizable", "InfoPlist"] {
            for (key, entry) in try catalog(name) {
                if (entry as? [String: Any])?["shouldTranslate"] as? Bool == false { continue }
                let value = try XCTUnwrap(spanish(entry), "\(name): no Spanish for \"\(key)\"")
                XCTAssertFalse(value.isEmpty, "\(name): empty Spanish for \"\(key)\"")
                XCTAssertEqual(specifiers(value), specifiers(key), "\(name): placeholders differ for \"\(key)\"")
            }
        }
    }

    func testPermissionPromptsHaveSpanish() throws {
        let info = try catalog("InfoPlist")
        XCTAssertNotNil(spanish(info["NSMicrophoneUsageDescription"] as Any))
        XCTAssertNotNil(spanish(info["NSSpeechRecognitionUsageDescription"] as Any))
    }

    func testBuiltAppCarriesSpanish() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj"), "The app has no Spanish localization")
        let spanishBundle = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(spanishBundle.localizedString(forKey: "Sign out", value: nil, table: nil), "Cerrar sesión")
        XCTAssertEqual(spanishBundle.localizedString(forKey: "Message Ada", value: nil, table: nil), "Mensaje para Ada")
        XCTAssertEqual(
            spanishBundle.localizedString(forKey: "Enter your Ada server address.", value: nil, table: nil),
            "Escribe la dirección de tu servidor de Ada."
        )
    }

    func testErrorsAndRolesStayEnglishInEnglish() {
        XCTAssertEqual(ServerURLValidationError.empty.errorDescription, "Enter your Ada server address.")
        XCTAssertEqual(UserRole.admin.displayName, "Admin")
        XCTAssertEqual(UserRole.member.displayName, "Member")
    }
}
