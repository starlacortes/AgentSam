import Foundation

/// Who drives Ada's browser. The agent on the workstation enforces it: while the person is in
/// control, every request from Ada is refused.
enum BrowserControl: String, Codable, Equatable, Sendable {
    case ada
    case paused
    case person
}

/// What `GET /api/browser` says: whether this person has a browser, and whether it runs.
struct BrowserAvailability: Decodable, Equatable, Sendable {
    var available: Bool
    /// "running", "stopped" or "unreachable".
    var state: String?
    var idleMinutes: Int?
    var drivable: Bool?

    static let unavailable = BrowserAvailability(available: false)
}

/// The answer to starting the browser: what the live picture needs to connect.
struct BrowserSession: Decodable, Equatable, Sendable {
    var state: String
    /// The VNC password of the browser display, only reachable through the server's relay.
    var password: String
    var drivable: Bool?
    var control: BrowserControl?
}

/// Ada's browser over the app's token. Starting, stopping and who is in control all work with the
/// token; only the live picture needs a browser session (see `BrowserViewer`).
protocol AdaBrowserAPI {
    /// The server the live window signs in to and streams from.
    var serverURL: URL { get }
    func browserAvailability() async throws -> BrowserAvailability
    func startBrowser() async throws -> BrowserSession
    func stopBrowser() async throws
    func browserControl() async throws -> BrowserControl
    func setBrowserControl(_ control: BrowserControl) async throws -> BrowserControl
    /// Signs out of every site by erasing the browser's profile.
    func eraseBrowserSignIns() async throws -> BrowserControl
    /// The signed-in person's email, so the live window's one-time sign-in is already filled in.
    func accountEmail() async -> String?
}

private struct BrowserControlBody: Codable { var control: BrowserControl }

extension AdaAPIClient: AdaBrowserAPI {
    var serverURL: URL { baseURL }

    func browserAvailability() async throws -> BrowserAvailability {
        try Self.decodeBrowser(BrowserAvailability.self, try await perform(request: makeRequest(path: ["browser"])))
    }

    func startBrowser() async throws -> BrowserSession {
        var request = makeRequest(path: ["browser", "start"], method: "POST")
        // Starting can take a while: the workstation boots Chromium first.
        request.timeoutInterval = 60
        return try Self.decodeBrowser(BrowserSession.self, try await perform(request: request))
    }

    func stopBrowser() async throws {
        _ = try await perform(request: makeRequest(path: ["browser", "stop"], method: "POST"))
    }

    func browserControl() async throws -> BrowserControl {
        try Self.decodeBrowser(BrowserControlBody.self, try await perform(request: makeRequest(path: ["browser", "control"]))).control
    }

    func setBrowserControl(_ control: BrowserControl) async throws -> BrowserControl {
        let body = try JSONEncoder().encode(BrowserControlBody(control: control))
        return try Self.decodeBrowser(BrowserControlBody.self, try await perform(request: makeRequest(path: ["browser", "control"], method: "POST", body: body))).control
    }

    func eraseBrowserSignIns() async throws -> BrowserControl {
        try Self.decodeBrowser(BrowserControlBody.self, try await perform(request: makeRequest(path: ["browser", "erase"], method: "POST"))).control
    }

    func accountEmail() async -> String? {
        (try? await me())?.user?.email
    }

    private static func decodeBrowser<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AdaAPIError.decodingFailed
        }
    }
}
