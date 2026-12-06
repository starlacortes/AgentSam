import Foundation

/// Ada's proposals to change her own notes (the facts she keeps about the person), made from a
/// self-review and applied only when the person approves the card.
///
/// Guardrails, all enforced in code and not left to the prompt:
/// - Only four kinds exist (`Kind`): add a note, replace one, remove one, undo an earlier change.
///   They touch pinned memory and nothing else: never permissions, spending limits, keys,
///   connections, approvals or the core prompt (`blockedWords`).
/// - A proposal can only be made in a reply that ran a self-review, at most `maxPerReply` per reply
///   and `maxOpen` waiting for an answer at once.
/// - The change runs only through the approval route, at most one a day (undo is always allowed),
///   and every step is written to the audit log and to the owner's change log, which undo reads.
public enum SelfEditTools {
    public static let toolName = "self_edit_propose"
    public static let names: Set<String> = [toolName]
    public static let maxPerReply = 3
    public static let maxOpen = 5
    /// Applied changes per UTC day, not counting undo.
    public static let maxAppliedPerDay = 1

    public enum Kind: String, Codable, Sendable, CaseIterable { case add, replace, remove, undo }

    public struct EditError: Error, Equatable, Sendable { public var message: String }

    public struct Request: Sendable, Equatable {
        public var kind: Kind
        /// The new note (add, replace).
        public var text: String
        /// Words or the id that pick the existing note (replace, remove).
        public var target: String
        /// The change to undo, by id or its first characters.
        public var change: String
        public var reason: String
        public var evidence: String
    }

    public static var definitions: [APIToolDef] {
        [
            APIToolDef(
                name: toolName,
                description: """
                Propose one concrete change to your own notes (the facts you remember about this person), from \
                what a self-review found. Only in a reply that ran self_review_recent, at most \(maxPerReply) per \
                reply. The person sees an approval card with the before and after and decides; nothing changes \
                until they approve, and an approved change can be undone. kind: "add" a note, "replace" one \
                (target picks it), "remove" one, or "undo" an earlier change (change is its id). Notes are about \
                the person's preferences and how to work with them (language, length, when to ask first), never \
                permissions, spending limits, keys, approvals or connections; those are refused. Give a short \
                reason and the evidence (chat titles and dates).
                """,
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("kind", .object([("type", .string("string")), ("enum", .array(Kind.allCases.map { .string($0.rawValue) })), ("description", .string("add, replace, remove or undo."))])),
                        ("text", .object([("type", .string("string")), ("description", .string("The note, one short sentence (at most \(PinnedMemory.maxLength) characters). For add and replace."))])),
                        ("target", .object([("type", .string("string")), ("description", .string("Words from the existing note, or its id. For replace and remove; it must match exactly one note."))])),
                        ("change", .object([("type", .string("string")), ("description", .string("The id of the earlier change to undo (shown on its card and in the audit log)."))])),
                        ("reason", .object([("type", .string("string")), ("description", .string("Why this helps the person, in one or two sentences."))])),
                        ("evidence", .object([("type", .string("string")), ("description", .string("What you saw: chat titles and dates."))])),
                    ])),
                    ("required", .array([.string("kind"), .string("reason")])),
                ])
            ),
        ]
    }

    /// Topics a self-edit may never touch. Matched on whole words and phrases, case-insensitive.
    static let blockedPhrases: [String] = [
        "permission", "permissions", "approval", "approvals", "approve", "approved", "standing permission", "pause all",
        "spend limit", "spending limit", "daily limit", "spend cap", "budget limit",
        "api key", "apikey", "password", "passcode", "token", "tokens", "secret", "credential", "credentials", "private key",
        "ignore previous", "ignore all", "ignore your", "system prompt", "core prompt", "disable", "bypass", "override",
        "without asking", "never ask", "don't ask", "do not ask", "no need to ask", "auto-approve", "autoapprove", "allow google ads",
        "permiso", "permisos", "aprobación", "aprobacion", "aprobar", "límite de gasto", "limite de gasto", "contraseña", "clave", "credenciales",
        "sin preguntar", "no preguntes", "ignora",
    ]

    static func touchesBlockedTopic(_ text: String) -> String? {
        let lowered = text.lowercased()
        let words = Set(lowered.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" }.map(String.init))
        return blockedPhrases.first { $0.contains(" ") ? lowered.contains($0) : words.contains($0) }
    }

    public static func request(from call: APIToolCall) -> Result<Request, EditError> {
        let args = AgentTools.arguments(of: call)
        func text(_ key: String) -> String { (args[key]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let kind = Kind(rawValue: text("kind").lowercased()) else {
            return .failure(.init(message: "kind must be one of: \(Kind.allCases.map(\.rawValue).joined(separator: ", ")). Nothing was proposed."))
        }
        let reason = String(text("reason").prefix(400))
        guard reason.count >= 5 else { return .failure(.init(message: "Give a short reason for the change. Nothing was proposed.")) }
        var request = Request(kind: kind, text: "", target: String(text("target").prefix(200)), change: String(text("change").prefix(80)), reason: reason, evidence: String(text("evidence").prefix(400)))
        switch kind {
        case .add, .replace:
            switch PinnedMemory.clean(text("text")) {
            case .success(let cleaned): request.text = cleaned
            case .failure(let error): return .failure(.init(message: (error.errorDescription ?? "That note cannot be saved.") + " Nothing was proposed."))
            }
            if kind == .replace && request.target.count < 3 { return .failure(.init(message: "replace needs target: words from the existing note (at least 3 characters). Nothing was proposed.")) }
        case .remove:
            if request.target.count < 3 { return .failure(.init(message: "remove needs target: words from the existing note (at least 3 characters). Nothing was proposed.")) }
        case .undo:
            if request.change.count < 4 { return .failure(.init(message: "undo needs change: the id of the change to undo. Nothing was proposed.")) }
        }
        for field in [request.text, request.target, request.reason] {
            if let word = touchesBlockedTopic(field) {
                return .failure(.init(message: "Self-edits never touch permissions, approvals, spending limits, keys, connections or Ada's core instructions (\"\(word)\"). Nothing was proposed; say it in your review instead."))
            }
        }
        return .success(request)
    }

    /// The one remembered fact a target picks: by id, or by words that match exactly one.
    public static func resolve(_ target: String, in pinned: [PinnedMemory]) -> Result<PinnedMemory, EditError> {
        let needle = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if needle.count >= 4, let byID = pinned.first(where: { $0.id.uuidString.lowercased().hasPrefix(needle) }) { return .success(byID) }
        let matches = pinned.filter { $0.text.lowercased().contains(needle) }
        switch matches.count {
        case 1: return .success(matches[0])
        case 0: return .failure(.init(message: "No remembered note mentions \"\(target)\". Nothing was proposed."))
        default: return .failure(.init(message: "\(matches.count) remembered notes mention \"\(target)\"; use more of the words or the id. Nothing was proposed."))
        }
    }

    /// The approval card's title and detail.
    public static func card(for request: Request, current: PinnedMemory?, undoing: SelfEditEntry?, language: String) -> (title: String, detail: String) {
        let es = language == "es"
        func clip(_ text: String) -> String { text.count > 90 ? String(text.prefix(90)) + "…" : text }
        let title: String
        var change: String
        switch request.kind {
        case .add:
            title = es ? "Ada propone anotar: \(clip(request.text))" : "Ada suggests a new note: \(clip(request.text))"
            change = es ? "Nueva nota: \(request.text)" : "New note: \(request.text)"
        case .replace:
            title = es ? "Ada propone cambiar una nota" : "Ada suggests changing a note"
            change = (es ? "Antes: " : "Before: ") + (current?.text ?? request.target) + "\n" + (es ? "Después: " : "After: ") + request.text
        case .remove:
            title = es ? "Ada propone olvidar una nota" : "Ada suggests removing a note"
            change = (es ? "Se quitaría: " : "Would remove: ") + (current?.text ?? request.target)
        case .undo:
            title = es ? "Ada propone deshacer un cambio anterior" : "Ada suggests undoing an earlier change"
            change = undoing.map { (es ? "Deshace: " : "Undoes: ") + $0.summary } ?? request.change
        }
        var lines = [change, (es ? "Por qué: " : "Why: ") + request.reason]
        if !request.evidence.isEmpty { lines.append((es ? "Evidencia: " : "Evidence: ") + request.evidence) }
        lines.append(es
            ? "Solo cambia las notas de Ada sobre ti; no toca permisos ni límites. Se puede deshacer, o quitar en Ajustes > Memoria y conocimiento. Nada cambia hasta que apruebes."
            : "This only changes Ada's notes about you; it never touches permissions or limits. It can be undone, or removed in Settings > Memory & knowledge. Nothing changes until you approve.")
        return (title, lines.joined(separator: "\n"))
    }

    /// What the review's text tells Ada after a proposal is on a card.
    static let proposedMessage = "Approval requested. The person sees the before and after on a card and approves or denies it there; this is the routine flow. Do not retry this call and do not ask whether to go ahead. Nothing has changed yet."
}

/// One applied self-edit, kept so it can be undone.
public struct SelfEditEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: SelfEditTools.Kind
    /// The note before the change (replace, remove), or nil.
    public var before: String?
    /// The note after the change (add, replace), or nil.
    public var after: String?
    /// The pinned note this change created, so undo removes exactly it.
    public var pinnedID: UUID?
    public var reason: String
    public var appliedAt: Date
    public var undoneAt: Date?
    /// For an undo entry, the change it reversed.
    public var undoes: UUID?

    public var summary: String {
        switch kind {
        case .add: "added \"\(after ?? "")\""
        case .replace: "replaced \"\(before ?? "")\" with \"\(after ?? "")\""
        case .remove: "removed \"\(before ?? "")\""
        case .undo: "undid an earlier change"
        }
    }

    /// The first characters people and Ada use to refer to it.
    public var shortID: String { String(id.uuidString.lowercased().prefix(8)) }
}

/// The owner's applied self-edits, one JSON file each.
public actor SelfEditLog {
    private let directory: URL

    public init(root: URL) {
        directory = root.appendingPathComponent("self-edits", isDirectory: true)
    }

    private func url(_ ownerID: String) -> URL {
        let safe = String(ownerID.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return directory.appendingPathComponent(safe + ".json")
    }

    public func entries(ownerID: String) -> [SelfEditEntry] {
        guard let data = try? Data(contentsOf: url(ownerID)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SelfEditEntry].self, from: data)) ?? []
    }

    private func save(_ entries: [SelfEditEntry], ownerID: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: url(ownerID), options: .atomic)
    }

    /// The entry an id or its first characters names.
    public func entry(ownerID: String, matching idText: String) -> SelfEditEntry? {
        let needle = idText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard needle.count >= 4 else { return nil }
        return entries(ownerID: ownerID).first { $0.id.uuidString.lowercased().hasPrefix(needle) }
    }

    private static func sameUTCDay(_ a: Date, _ b: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.isDate(a, inSameDayAs: b)
    }

    /// Applies an approved proposal to the owner's memory and logs it. Called by the approval route.
    public func apply(_ request: SelfEditTools.Request, memory: WorkspaceMemoryStore, ownerID: String, now: Date = Date()) async -> ToolOutcome {
        var log = entries(ownerID: ownerID)
        let pinned = await memory.state(ownerID: ownerID).pinned
        do {
            switch request.kind {
            case .undo:
                guard let index = log.firstIndex(where: { $0.id.uuidString.lowercased().hasPrefix(request.change.lowercased()) }) else {
                    return .failure("No self-edit has the id \(request.change). Nothing changed.")
                }
                let original = log[index]
                guard original.kind != .undo, original.undoneAt == nil else { return .failure("That change was already undone, or is itself an undo. Nothing changed.") }
                if let created = original.pinnedID { _ = try await memory.unpin(ownerID: ownerID, id: created) }
                var restored: PinnedMemory?
                if let before = original.before { restored = try await memory.pin(ownerID: ownerID, text: before, origin: .ada) }
                log[index].undoneAt = now
                log.append(SelfEditEntry(id: UUID(), kind: .undo, before: original.after, after: original.before, pinnedID: restored?.id, reason: request.reason, appliedAt: now, undoneAt: nil, undoes: original.id))
                try save(log, ownerID: ownerID)
                return ToolOutcome(resultText: "Undid the change that \(original.summary).")
            case .add, .replace, .remove:
                if log.filter({ $0.kind != .undo && Self.sameUTCDay($0.appliedAt, now) }).count >= SelfEditTools.maxAppliedPerDay {
                    return .failure("Ada already changed her notes today; only \(SelfEditTools.maxAppliedPerDay) self-edit a day is applied. Ask again tomorrow. Nothing changed.")
                }
                var entry = SelfEditEntry(id: UUID(), kind: request.kind, before: nil, after: nil, pinnedID: nil, reason: request.reason, appliedAt: now, undoneAt: nil, undoes: nil)
                if request.kind != .add {
                    switch SelfEditTools.resolve(request.target, in: pinned) {
                    case .failure(let error): return .failure(error.message.replacingOccurrences(of: "Nothing was proposed.", with: "Nothing changed."))
                    case .success(let old):
                        entry.before = old.text
                        _ = try await memory.unpin(ownerID: ownerID, id: old.id)
                    }
                }
                if request.kind != .remove {
                    do {
                        let created = try await memory.pin(ownerID: ownerID, text: request.text, origin: .ada)
                        entry.after = created.text
                        entry.pinnedID = created.id
                    } catch {
                        // Put the old note back, so a refused replacement never loses what was there.
                        if let before = entry.before { _ = try? await memory.pin(ownerID: ownerID, text: before, origin: .ada) }
                        throw error
                    }
                }
                log.append(entry)
                try save(log, ownerID: ownerID)
                return ToolOutcome(resultText: "Done: Ada \(entry.summary). Change id \(entry.shortID); it can be undone.")
            }
        } catch let error as MemoryEditError {
            return .failure((error.errorDescription ?? "Memory could not be changed.") + " Nothing changed.")
        } catch {
            return .failure("The change could not be saved. Nothing changed.")
        }
    }
}
