import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Indigo, Maloon's field app: read its business snapshot and, when an admin switches on
/// "Allow Indigo changes", create and update jobs, assign workers and create draft quotes.
///
/// The contract is `docs/indigo-write-api.md`. Reads use Indigo's read token; changes use a
/// separate write token that Indigo only accepts on its write endpoints. Every change goes
/// through Ada's approval card (the hub asks before `run`), carries the approval id as the
/// `Idempotency-Key` so an approved card runs at most once, and is recorded in Indigo's own
/// append-only change log as well as Ada's audit log.
public struct IndigoConnector: ConnectorToolProvider {
    public static let urlAccount = "connector.indigo.url"
    public static let tokenAccount = "connector.indigo.token"
    public static let writeTokenAccount = "connector.indigo.writeToken"
    /// Same variables the Maloon workflows already use, plus the write token.
    static let urlEnv = "AGENTSAM_MALOON_URL"
    static let tokenEnv = "AGENTSAM_MALOON_TOKEN"
    static let writeTokenEnv = "AGENTSAM_MALOON_WRITE_TOKEN"
    static let maxResponseBytes = 512_000

    public var id: ConnectorID { .indigo }

    public init() {}

    // MARK: Credentials (environment first, then the key ring)

    static func credential(_ env: String, _ account: String, keyRing: KeyRing) -> String {
        let fromEnv = (ProcessInfo.processInfo.environment[env] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromEnv.isEmpty { return fromEnv }
        return (keyRing.get(account) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func baseURL(keyRing: KeyRing) -> String {
        let raw = credential(urlEnv, urlAccount, keyRing: keyRing)
        return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }

    public func isConfigured(keyRing: KeyRing) -> Bool {
        !Self.baseURL(keyRing: keyRing).isEmpty && !Self.credential(Self.tokenEnv, Self.tokenAccount, keyRing: keyRing).isEmpty
    }

    /// True when Indigo's write token is set on this server. Without it the change tools are not offered.
    public static func hasWriteToken(keyRing: KeyRing) -> Bool {
        !credential(writeTokenEnv, writeTokenAccount, keyRing: keyRing).isEmpty
    }

    // MARK: Tool definitions

    public func toolDefs(permissions: ConnectorPermissions) -> [APIToolDef] {
        var defs = [Self.snapshotTool, Self.changesTool]
        if permissions.indigoWrite {
            defs += [Self.previewTool] + Self.actions.map(\.tool)
        }
        return defs
    }

    /// Change tools need both the switch and the write token, so the hub asks with the key ring.
    public func toolDefs(permissions: ConnectorPermissions, keyRing: KeyRing) -> [APIToolDef] {
        Self.hasWriteToken(keyRing: keyRing) ? toolDefs(permissions: permissions) : toolDefs(permissions: ConnectorPermissions())
    }

    static let writesDisabled = "Indigo changes are turned off. An admin turns on \"Allow Indigo changes\" under Settings → Connections → Indigo."
    static let noWriteToken = "Indigo changes need Indigo's write token on Ada's server (AGENTSAM_MALOON_WRITE_TOKEN, the same value as AGENTSAM_INTEGRATION_WRITE_TOKEN on Indigo). Nothing was changed."

    private static func prop(_ type: String, _ description: String) -> JSONValue {
        .object([("type", .string(type)), ("description", .string(description))])
    }

    private static let reasonProperty: (String, JSONValue) = ("reason", prop("string", "Why this change is being made, in the person's terms (1 to 500 characters). Shown on the approval card and kept in Indigo's change log."))
    private static let expectedUpdatedAtProperty: (String, JSONValue) = ("expected_updated_at", prop("string", "The job's updatedAt exactly as indigo_preview returned it (UTC with milliseconds). Indigo refuses the change if the job changed since."))
    private static let dateNote = "ISO 8601. With an offset it is taken as is; without one (2027-01-04T09:00) it is read in the business time zone; a date alone means that day with no time."

    static let snapshotTool = APIToolDef(
        name: "indigo_snapshot",
        description: "Read Indigo's current business snapshot: open quotes, jobs from 7 days back to 14 days ahead (with assignments), workers with weekly availability, clients, services and dispatch. Ids from here are what the Indigo change tools take. Contact details, street notes and W-9 data are never included.",
        parameters: .object([
            ("type", .string("object")),
            ("properties", .object([
                ("sections", .object([
                    ("type", .string("array")),
                    ("items", .object([("type", .string("string")), ("enum", .array(["business", "quotes", "jobs", "clients", "workers", "services", "dispatch"].map { JSONValue.string($0) }))])),
                    ("description", .string("Only these parts of the snapshot. Default: all of it.")),
                ])),
            ])),
        ])
    )

    static let changesTool = APIToolDef(
        name: "indigo_changes",
        description: "Read Indigo's log of changes Ada made, newest first: time, action, record, reason and outcome (applied or rejected).",
        parameters: .object([
            ("type", .string("object")),
            ("properties", .object([
                ("limit", prop("integer", "How many, 1 to 200. Default 20.")),
                ("since", prop("string", "Only changes after this ISO 8601 time.")),
            ])),
        ])
    )

    // MARK: Change actions

    /// One Indigo change: its tool, its endpoint, and the fields it may send (tool argument → Indigo field).
    struct Action: Sendable {
        let name: String
        let path: String
        let label: String
        let fields: [String: String]
        let required: [String]
        let tool: APIToolDef
    }

    private static let lineItemFields: [String: String] = ["line_item_id": "lineItemId", "name": "name", "price": "price", "size": "size", "quantity": "quantity"]
    private static let addonFields: [String: String] = ["name": "name", "price": "price"]

    static let actions: [Action] = [
        Action(
            name: "create_job", path: "/api/integrations/agentsam/jobs/create", label: "create a job",
            fields: ["client_id": "clientId", "client_name": "clientName", "address": "address", "scheduled_date": "scheduledDate", "total": "total", "notes": "notes"],
            required: [],
            tool: APIToolDef(
                name: "indigo_create_job",
                description: "Create a pending job in Indigo, for an existing client (client_id) or by name. Contact details are not taken; staff add them in Indigo. Run indigo_preview with action create_job first. The person approves each call on a card before it runs.",
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("client_id", prop("string", "Client id from indigo_snapshot.")),
                        ("client_name", prop("string", "Client name, when there is no client_id.")),
                        ("address", prop("string", "Job address. Needed unless the client has one on file.")),
                        ("scheduled_date", prop("string", "When the job is. " + dateNote)),
                        ("total", prop("number", "Job total in dollars, 0 to 100000.")),
                        ("notes", prop("string", "Notes for the team, at most 2000 characters.")),
                        reasonProperty,
                    ])),
                    ("required", .array([.string("reason")])),
                ])
            )
        ),
        Action(
            name: "update_job", path: "/api/integrations/agentsam/jobs/update", label: "update a job",
            fields: ["job_id": "jobId", "scheduled_date": "scheduledDate", "address": "address", "total": "total", "notes_append": "notesAppend", "status": "status", "expected_updated_at": "expectedUpdatedAt"],
            required: ["job_id", "expected_updated_at"],
            tool: APIToolDef(
                name: "indigo_update_job",
                description: "Change an Indigo job: reschedule it (an empty scheduled_date clears the date; assignments on the old date move with it), change its address or total, add to its notes, or set it pending, in progress or cancelled. It cannot complete a job or replace notes. Run indigo_preview with action update_job first. The person approves each call on a card before it runs.",
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("job_id", prop("string", "Job id from indigo_snapshot.")),
                        ("scheduled_date", prop("string", "New date and time, or an empty string to clear it. " + dateNote)),
                        ("address", prop("string", "New address.")),
                        ("total", prop("number", "New total in dollars, 0 to 100000.")),
                        ("notes_append", prop("string", "Text added to the job's notes on a new line, at most 2000 characters.")),
                        ("status", .object([("type", .string("string")), ("enum", .array([.string("pending"), .string("in_progress"), .string("cancelled")])), ("description", .string("New status, where Indigo allows the move."))])),
                        expectedUpdatedAtProperty,
                        reasonProperty,
                    ])),
                    ("required", .array([.string("job_id"), .string("expected_updated_at"), .string("reason")])),
                ])
            )
        ),
        Action(
            name: "assign_worker", path: "/api/integrations/agentsam/jobs/assign", label: "assign a worker",
            fields: ["job_id": "jobId", "worker_id": "workerId", "scheduled_date": "scheduledDate", "expected_updated_at": "expectedUpdatedAt"],
            required: ["job_id", "worker_id", "expected_updated_at"],
            tool: APIToolDef(
                name: "indigo_assign_worker",
                description: "Assign an active worker to an Indigo job. Indigo refuses it when the worker has another job that day (or within two hours), is outside their weekly availability, or is already on the job. Nobody is notified. Run indigo_preview with action assign_worker first. The person approves each call on a card before it runs.",
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("job_id", prop("string", "Job id from indigo_snapshot.")),
                        ("worker_id", prop("string", "Worker id from indigo_snapshot.")),
                        ("scheduled_date", prop("string", "When this worker is on the job, if not the job's own time. " + dateNote)),
                        expectedUpdatedAtProperty,
                        reasonProperty,
                    ])),
                    ("required", .array([.string("job_id"), .string("worker_id"), .string("expected_updated_at"), .string("reason")])),
                ])
            )
        ),
        Action(
            name: "create_quote_draft", path: "/api/integrations/agentsam/quotes/create-draft", label: "create a draft quote",
            fields: ["client_id": "clientId", "client_name": "clientName", "address": "address", "square_footage": "squareFootage", "rate_per_sq_ft": "ratePerSqFt", "worker_count": "workerCount", "notes": "notes", "line_items": "lineItems", "addons": "addons"],
            required: [],
            tool: APIToolDef(
                name: "indigo_create_quote_draft",
                description: "Create a quote in Indigo in draft status. A service from the price list (line_item_id) uses its list price unless price is given, which overrides it; other items need name and price. Indigo computes the total (square footage × rate + items × quantity + add-ons) and nothing is sent to the client; staff review and send it in Indigo. Run indigo_preview with action create_quote_draft first to see the total. The person approves each call on a card before it runs.",
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("client_id", prop("string", "Client id from indigo_snapshot.")),
                        ("client_name", prop("string", "Client name, when there is no client_id.")),
                        ("address", prop("string", "Address to quote for.")),
                        ("square_footage", prop("number", "Square footage.")),
                        ("rate_per_sq_ft", prop("number", "Rate per square foot in dollars. Default 0.15.")),
                        ("worker_count", prop("integer", "Workers needed, 1 to 50.")),
                        ("notes", prop("string", "Notes, at most 2000 characters.")),
                        ("line_items", .object([
                            ("type", .string("array")),
                            ("items", .object([
                                ("type", .string("object")),
                                ("properties", .object([
                                    ("line_item_id", prop("string", "A service id from the snapshot; Indigo takes its name, and its list price unless price is given.")),
                                    ("name", prop("string", "Name (at most 180 characters), only when there is no line_item_id.")),
                                    ("price", prop("number", "Unit price in dollars. Required without line_item_id; with it, overrides the list price.")),
                                    ("size", .object([("type", .string("string")), ("enum", .array([.string("Small"), .string("Medium"), .string("Large")])), ("description", .string("For services priced by size."))])),
                                    ("quantity", prop("integer", "1 to 100. Default 1.")),
                                ])),
                            ])),
                            ("description", .string("Services on the quote, at most 50.")),
                        ])),
                        ("addons", .object([
                            ("type", .string("array")),
                            ("items", .object([("type", .string("object")), ("properties", .object([("name", prop("string", "Add-on name.")), ("price", prop("number", "Price."))]))])),
                            ("description", .string("Add-ons, at most 20.")),
                        ])),
                        reasonProperty,
                    ])),
                    ("required", .array([.string("reason")])),
                ])
            )
        ),
        Action(
            name: "create_service", path: "/api/integrations/agentsam/services/create", label: "add a service to the price list",
            fields: ["name": "name", "description": "description", "price": "price", "price_by_size": "priceBySize"],
            required: ["name"],
            tool: APIToolDef(
                name: "indigo_create_service",
                description: "Add a service to Indigo's saved price list (the services in indigo_snapshot), active from the start. Indigo refuses a name an active service already has. Existing quotes are not changed. Run indigo_preview with action create_service first. The person approves each call on a card before it runs.",
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("name", prop("string", "Service name, 1 to 191 characters.")),
                        ("description", prop("string", "Short description, at most 191 characters.")),
                        ("price", prop("number", "Price in dollars, 0 to 100000.")),
                        priceBySizeProperty,
                        reasonProperty,
                    ])),
                    ("required", .array([.string("name"), .string("price"), .string("reason")])),
                ])
            )
        ),
        Action(
            name: "update_service", path: "/api/integrations/agentsam/services/update", label: "change the price list",
            fields: ["service_id": "serviceId", "expected_updated_at": "expectedUpdatedAt", "name": "name", "description": "description", "price": "price", "price_by_size": "priceBySize", "one_price": "priceBySize", "active": "active"],
            required: ["service_id", "expected_updated_at"],
            tool: APIToolDef(
                name: "indigo_update_service",
                description: "Change a service on Indigo's saved price list: rename it, change its description (an empty one clears it) or price, set prices by size or go back to one price (one_price), or retire it (active false) or restore it (active true). Nothing is deleted, and existing quotes are not changed. Run indigo_preview with action update_service first. The person approves each call on a card before it runs.",
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("service_id", prop("string", "Service id from indigo_snapshot.")),
                        ("expected_updated_at", prop("string", "The service's updatedAt exactly as indigo_snapshot or indigo_preview gave it. Indigo refuses the change if the service changed since.")),
                        ("name", prop("string", "New name, 1 to 191 characters.")),
                        ("description", prop("string", "New description, at most 191 characters; empty clears it.")),
                        ("price", prop("number", "New price in dollars, 0 to 100000.")),
                        priceBySizeProperty,
                        ("one_price", prop("boolean", "true drops the prices by size so one price applies to every size.")),
                        ("active", prop("boolean", "false retires the service, true restores it.")),
                        reasonProperty,
                    ])),
                    ("required", .array([.string("service_id"), .string("expected_updated_at"), .string("reason")])),
                ])
            )
        ),
    ]

    private static let priceBySizeProperty: (String, JSONValue) = ("price_by_size", .object([
        ("type", .string("object")),
        ("properties", .object([("small", prop("number", "Small, 0 to 100000.")), ("medium", prop("number", "Medium, 0 to 100000.")), ("large", prop("number", "Large, 0 to 100000."))])),
        ("description", .string("Prices by size; all three are needed.")),
    ]))

    static let previewTool = APIToolDef(
        name: "indigo_preview",
        description: "Dry-run an Indigo change: Indigo checks it exactly as it would for real (including schedule conflicts and availability) and says what would change, but changes nothing. Needs no approval. For update_job, assign_worker and update_service it returns the record's updatedAt, which the real call sends back as expected_updated_at; in a preview expected_updated_at may be left out. Call it before any Indigo change tool, with the same arguments in changes.",
        parameters: .object([
            ("type", .string("object")),
            ("properties", .object([
                ("action", .object([("type", .string("string")), ("enum", .array(actions.map { JSONValue.string($0.name) })), ("description", .string("Which change to check."))])),
                ("changes", .object([("type", .string("object")), ("description", .string("The arguments the matching change tool would take, without reason."))])),
                reasonProperty,
            ])),
            ("required", .array([.string("action"), .string("changes"), .string("reason")])),
        ])
    )

    static func action(forTool name: String) -> Action? {
        actions.first { $0.tool.function.name == name }
    }

    // MARK: Building a change

    /// Maps tool arguments to Indigo's body, refusing fields the tool does not know so a typo never silently does nothing.
    static func body(for action: Action, args: [String: JSONValue], dryRun: Bool) throws -> [String: JSONValue] {
        let reason = (args["reason"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { throw ConnectorError("Say why in reason: it goes on the approval card and in Indigo's change log.") }
        guard reason.count <= 500 else { throw ConnectorError("reason is at most 500 characters.") }
        var body: [String: JSONValue] = ["reason": .string(reason)]
        if dryRun { body["dryRun"] = .bool(true) }
        for (key, value) in args where key != "reason" {
            guard let field = action.fields[key] else {
                throw ConnectorError("\(action.tool.function.name) does not take \(key). It takes: \(action.fields.keys.sorted().joined(separator: ", ")), reason.")
            }
            switch key {
            case "line_items": body[field] = try mapItems(value, fields: lineItemFields, max: 50, label: "line_items")
            case "addons": body[field] = try mapItems(value, fields: addonFields, max: 20, label: "addons")
            case "scheduled_date" where action.name == "update_job" && value.stringValue?.isEmpty == true: body[field] = .null
            case "description" where action.name == "update_service" && value.stringValue?.isEmpty == true: body[field] = .null
            case "one_price":
                guard value == .bool(true) else { throw ConnectorError("one_price is only ever true.") }
                guard args["price_by_size"] == nil else { throw ConnectorError("Send price_by_size or one_price, not both.") }
                body[field] = .null
            case "price_by_size":
                guard case .object(let sizes) = value, Set(sizes.keys) == ["small", "medium", "large"], sizes.values.allSatisfy({ $0.numberValue != nil }) else {
                    throw ConnectorError("price_by_size needs small, medium and large, each a number.")
                }
                body[field] = value
            default: body[field] = value
            }
        }
        for key in action.required where (args[key]?.stringValue?.isEmpty ?? true) && !(dryRun && key == "expected_updated_at") {
            throw ConnectorError("\(action.tool.function.name) needs \(key).")
        }
        switch action.name {
        case "create_job", "create_quote_draft":
            guard args["client_id"]?.stringValue?.isEmpty == false || args["client_name"]?.stringValue?.isEmpty == false else {
                throw ConnectorError("\(action.tool.function.name) needs client_id or client_name.")
            }
        case "update_job", "update_service":
            guard args.keys.contains(where: { !["job_id", "service_id", "reason", "expected_updated_at"].contains($0) }) else {
                throw ConnectorError("\(action.tool.function.name) needs at least one change.")
            }
        default: break
        }
        return body
    }

    private static func mapItems(_ value: JSONValue, fields: [String: String], max: Int, label: String) throws -> JSONValue {
        if label == "line_items", case .array(let items) = value,
           items.contains(where: { $0.objectValue?["line_item_id"] != nil && $0.objectValue?["name"] != nil }) {
            throw ConnectorError("A line item takes line_item_id or name, not both.")
        }
        guard case .array(let items) = value else { throw ConnectorError("\(label) is a list.") }
        guard items.count <= max else { throw ConnectorError("\(label) holds at most \(max).") }
        return .array(try items.map { item in
            guard case .object(let object) = item else { throw ConnectorError("Each entry in \(label) is an object.") }
            var mapped: [String: JSONValue] = [:]
            for (key, inner) in object {
                guard let field = fields[key] else { throw ConnectorError("Entries in \(label) do not take \(key). They take: \(fields.keys.sorted().joined(separator: ", ")).") }
                mapped[field] = inner
            }
            return .object(mapped)
        })
    }

    // MARK: Running

    public func run(_ name: String, args: [String: JSONValue], permissions: ConnectorPermissions, runtime: ConnectorRuntime) async -> ToolOutcome {
        let keyRing = runtime.keyRing
        do {
            switch name {
            case "indigo_snapshot":
                let data = try await get("/api/integrations/agentsam/snapshot", query: [], runtime: runtime)
                return .success(try Self.snapshotText(data, sections: args["sections"]))
            case "indigo_changes":
                var query: [URLQueryItem] = []
                let limit = min(max(Int(args["limit"]?.numberValue ?? 20), 1), 200)
                query.append(URLQueryItem(name: "limit", value: String(limit)))
                if let since = args["since"]?.stringValue, !since.isEmpty { query.append(URLQueryItem(name: "since", value: since)) }
                let data = try await get("/api/integrations/agentsam/changes", query: query, runtime: runtime)
                return .success(Self.compact(data))
            case "indigo_preview":
                guard permissions.indigoWrite else { return .failure(Self.writesDisabled) }
                guard Self.hasWriteToken(keyRing: keyRing) else { return .failure(Self.noWriteToken) }
                guard let actionName = args["action"]?.stringValue, let action = Self.actions.first(where: { $0.name == actionName }) else {
                    return .failure("action is one of: \(Self.actions.map(\.name).joined(separator: ", ")).")
                }
                guard case .object(var changes) = args["changes"] ?? .null else { return .failure("changes is an object with the change tool's arguments.") }
                changes["reason"] = args["reason"]
                let body = try Self.body(for: action, args: changes, dryRun: true)
                let data = try await post(action.path, body: body, idempotencyKey: nil, runtime: runtime)
                return .success("Preview only: nothing changed in Indigo. Indigo says this would work:\n" + Self.compact(data))
            default:
                guard let action = Self.action(forTool: name) else { return .failure("Unknown Indigo tool: \(name).") }
                guard permissions.indigoWrite else { return .failure(Self.writesDisabled) }
                guard Self.hasWriteToken(keyRing: keyRing) else { return .failure(Self.noWriteToken) }
                let body = try Self.body(for: action, args: args, dryRun: false)
                let key = runtime.requestID.flatMap { (8...128).contains($0.count) ? $0 : nil } ?? UUID().uuidString
                let data = try await post(action.path, body: body, idempotencyKey: key, runtime: runtime)
                let replayed = ((try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue?["replayed"]) == .bool(true)
                let head = replayed
                    ? "Indigo already had this change (same approval), so nothing ran twice:"
                    : "Done in Indigo (\(action.label)); it is in Indigo's change log:"
                return .success(head + "\n" + Self.compact(data))
            }
        } catch let error as ConnectorError {
            return .failure(error.message)
        } catch {
            return .failure("Indigo could not be reached: \(error.localizedDescription)")
        }
    }

    public func test(runtime: ConnectorRuntime) async -> (ok: Bool, message: String) {
        do {
            _ = try await get("/api/integrations/agentsam/snapshot", query: [], runtime: runtime)
        } catch {
            return (false, (error as? ConnectorError)?.message ?? error.localizedDescription)
        }
        guard Self.hasWriteToken(keyRing: runtime.keyRing) else {
            return (true, "Indigo answered. Reading works; changes need AGENTSAM_MALOON_WRITE_TOKEN on this server.")
        }
        do {
            _ = try await request("GET", "/api/integrations/agentsam/write/status", query: [], body: nil, token: Self.credential(Self.writeTokenEnv, Self.writeTokenAccount, keyRing: runtime.keyRing), headers: [:], runtime: runtime)
            return (true, "Indigo answered, and its write token works.")
        } catch {
            return (false, "Reading works, but Indigo refused the write token: " + ((error as? ConnectorError)?.message ?? error.localizedDescription))
        }
    }

    // MARK: HTTP

    private func get(_ path: String, query: [URLQueryItem], runtime: ConnectorRuntime) async throws -> Data {
        try await request("GET", path, query: query, body: nil, token: Self.credential(Self.tokenEnv, Self.tokenAccount, keyRing: runtime.keyRing), headers: [:], runtime: runtime)
    }

    private func post(_ path: String, body: [String: JSONValue], idempotencyKey: String?, runtime: ConnectorRuntime) async throws -> Data {
        var headers: [String: String] = [:]
        if let idempotencyKey {
            headers["Idempotency-Key"] = idempotencyKey
            headers["X-AgentSam-Approval"] = idempotencyKey
        }
        let data = try JSONEncoder().encode(JSONValue.object(body))
        return try await request("POST", path, query: [], body: data, token: Self.credential(Self.writeTokenEnv, Self.writeTokenAccount, keyRing: runtime.keyRing), headers: headers, runtime: runtime)
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem], body: Data?, token: String, headers: [String: String], runtime: ConnectorRuntime) async throws -> Data {
        let base = Self.baseURL(keyRing: runtime.keyRing)
        guard !base.isEmpty, !token.isEmpty else { throw ConnectorError("Indigo is not connected: set AGENTSAM_MALOON_URL and AGENTSAM_MALOON_TOKEN on Ada's server.") }
        guard let url = ConnectorHTTP.url(base, path, query: query),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else {
            throw ConnectorError("AGENTSAM_MALOON_URL is not a valid http(s) address.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await runtime.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard data.count <= Self.maxResponseBytes else { throw ConnectorError("Indigo's answer was too large.") }
        guard (200..<300).contains(status) else { throw Self.error(status: status, data: data, write: body != nil || path.hasSuffix("/write/status")) }
        return data
    }

    /// Indigo's `{ "error": { "code", "message" } }` (or the older `{ "error": "…" }`) as a plain sentence. Never echoes headers or tokens.
    static func error(status: Int, data: Data, write: Bool) -> ConnectorError {
        let object = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue
        var code: String?
        var message: String?
        if let error = object?["error"]?.objectValue {
            code = error["code"]?.stringValue
            message = error["message"]?.stringValue
            if let field = error["field"]?.stringValue, let text = message { message = "\(text) (\(field))" }
        } else {
            message = object?["error"]?.stringValue
        }
        switch status {
        case 401, 403:
            return ConnectorError(write
                ? "Indigo did not accept Ada's write token. AGENTSAM_MALOON_WRITE_TOKEN on Ada must match AGENTSAM_INTEGRATION_WRITE_TOKEN on Indigo. Nothing was changed."
                : "Indigo did not accept Ada's token. AGENTSAM_MALOON_TOKEN on Ada must match AGENTSAM_INTEGRATION_TOKEN on Indigo.")
        case 404 where code == nil:
            return ConnectorError(write
                ? "Indigo does not offer Ada's change endpoints yet (HTTP 404). Nothing was changed."
                : "Indigo does not offer this yet (HTTP 404).")
        case 429:
            return ConnectorError("Indigo is limiting requests right now; try again in a minute. Nothing was changed.")
        case 503:
            return ConnectorError(write
                ? "Indigo's write access is not set up (AGENTSAM_INTEGRATION_WRITE_TOKEN on Indigo). Nothing was changed."
                : "Indigo's integration is not set up on Indigo's side.")
        default:
            let detail = [code, message].compactMap { $0 }.joined(separator: ": ")
            let what = write ? "Indigo refused this change" : "Indigo answered"
            return ConnectorError("\(what) (HTTP \(status))" + (detail.isEmpty ? "." : ": \(detail)") + (write ? " Nothing was changed." : ""))
        }
    }

    // MARK: Results

    static func compact(_ data: Data) -> String {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return ConnectorHTTP.snippet(data, limit: 2000) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let out = try? encoder.encode(value), let text = String(data: out, encoding: .utf8) else { return "" }
        return text
    }

    static func snapshotText(_ data: Data, sections: JSONValue?) throws -> String {
        guard case .object(var object) = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null, object["schemaVersion"] != nil else {
            throw ConnectorError("Indigo's snapshot was not in the expected format.")
        }
        if case .array(let wanted) = sections ?? .null {
            let names = Set(wanted.compactMap(\.stringValue))
            if !names.isEmpty {
                let keep: Set<String> = ["schemaVersion", "generatedAt", "timeZone"]
                object = object.filter { keep.contains($0.key) || names.contains($0.key) }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let out = try? encoder.encode(JSONValue.object(object)), let text = String(data: out, encoding: .utf8) else {
            throw ConnectorError("Indigo's snapshot could not be read.")
        }
        return text
    }
}
