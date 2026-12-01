import Vapor
import AgentSamCore
import Foundation

/// Creating or changing an automation. Every field is optional on a change.
/// `when` is "manual", "interval", "time", "gmail" or "webhook"; `workspace` is "own" or "chat".
struct AutomationBody: Content {
    var name: String?
    var prompt: String?
    var language: String?
    var when: String?
    var intervalMinutes: Int?
    /// With "time": 24-hour "HH:MM" in the person's time zone.
    var at: String?
    /// With "time": "every day", "weekdays", "weekends", or "mon,wed,fri".
    var days: String?
    /// With "gmail": a Gmail search.
    var query: String?
    var workspace: String?
    /// With workspace "chat": the chat it runs in.
    var chatID: UUID?
    /// With workspace "own": the project whose shared files it sees.
    var projectName: String?
    var timeZone: String?
}

struct AutomationSwitchBody: Content {
    /// false turns it off; true turns it on and clears a pause after failed runs.
    var on: Bool
}

/// The chat an automation runs in, as the panel shows it.
struct AutomationChatRef: Content {
    var id: UUID
    var title: String
    var projectName: String
    var archived: Bool
    /// True for a chat only this automation uses (hidden from the chat list).
    var own: Bool
}

/// One automation as the panel shows it: its settings and history, where it runs, and the
/// approval cards its runs are waiting on.
struct AutomationView: Content {
    var automation: Automation
    var chat: AutomationChatRef?
    var pending: [AgentActionRequest]
}

func automationRoutes(_ api: RoutesBuilder, ctx: ServerContext) {
    let automations = ctx.scheduler.automations

    @Sendable func view(_ automation: Automation, owner: String, pending: [AgentActionRequest], fullOutput: Bool) async -> AutomationView {
        var shown = automation
        if !fullOutput {
            // The list keeps answers short; opening a run reads the whole answer.
            for index in shown.runs.indices {
                if let output = shown.runs[index].output, output.count > 600 { shown.runs[index].output = String(output.prefix(600)) + "…" }
            }
        }
        var chat: AutomationChatRef?
        if let id = automation.chatID, let conversation = try? await ctx.conversations.get(id: id, ownerID: owner) {
            chat = AutomationChatRef(id: id, title: conversation.title, projectName: conversation.projectName, archived: conversation.archivedAt != nil, own: conversation.automationID == automation.id)
        }
        // Cards its runs asked for: pending ones in its chat, made while one of its runs was going.
        let now = Date()
        let mine = pending.filter { action in
            guard action.conversationID == automation.chatID else { return false }
            return automation.runs.contains { run in
                action.createdAt >= run.startedAt.addingTimeInterval(-1) && action.createdAt <= (run.finishedAt ?? now).addingTimeInterval(5)
            }
        }
        return AutomationView(automation: shown, chat: chat, pending: mine)
    }

    @Sendable func owned(_ req: Request) async throws -> (owner: String, automation: Automation) {
        let owner = try req.requirePrincipal().conversationOwnerID
        guard let id = req.parameters.get("id").flatMap(UUID.init(uuidString:)),
              let automation = await automations.get(id: id, ownerID: owner) else {
            throw Abort(.notFound, reason: AutomationError.notFound.message)
        }
        return (owner, automation)
    }

    /// Applies a create or change body. Throws a 400 with a reason the panel shows.
    @Sendable func apply(_ body: AutomationBody, to automation: inout Automation, owner: String, req: Request) async throws {
        if let zone = body.timeZone, TimeZone(identifier: zone) != nil { automation.timeZone = zone }
        if let language = body.language { automation.language = language.lowercased().hasPrefix("es") ? "es" : "en" }
        if let prompt = body.prompt {
            let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.count <= 4_000 else { throw Abort(.badRequest, reason: "Write what Ada should do (under 4,000 characters).") }
            automation.prompt = clean
        }
        if let name = body.name { automation.name = Automation.cleanName(name, fallback: automation.prompt) }

        // Where it runs.
        if let raw = body.workspace {
            guard let workspace = Automation.Workspace(rawValue: raw) else { throw Abort(.badRequest, reason: "workspace must be own or chat.") }
            switch workspace {
            case .chat:
                guard let chatID = body.chatID ?? (automation.workspace == .chat ? automation.chatID : nil),
                      let chat = try await ctx.conversations.get(id: chatID, ownerID: owner) else {
                    throw Abort(.badRequest, reason: "Pick one of your chats for it to run in.")
                }
                automation.workspace = .chat
                automation.chatID = chat.id
                automation.projectName = chat.projectName
            case .own:
                if automation.workspace != .own { automation.chatID = nil }
                automation.workspace = .own
                if let project = body.projectName?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    let name = project.isEmpty ? "Personal" : String(project.prefix(80))
                    // Its own chat belongs to one project; a new project gets a new chat on the next run.
                    if name != automation.projectName { automation.chatID = nil }
                    automation.projectName = name
                }
            }
        }

        // When it runs.
        let when = body.when ?? (automation.schedule.map { $0.at == nil ? "interval" : "time" } ?? automation.trigger.map(\.kind.rawValue) ?? "manual")
        let explicit = body.when != nil || body.intervalMinutes != nil || body.at != nil || body.query != nil
        switch when {
        case "manual":
            automation.schedule = nil
            automation.trigger = nil
        case "interval", "time":
            var at: ScheduleTime?
            if when == "time" {
                guard let raw = body.at ?? automation.schedule?.at?.clock,
                      let parsed = ScheduleTime.parse(time: raw, days: body.days ?? automation.schedule?.at.map(Automation.daysParam)) else {
                    throw Abort(.badRequest, reason: "Give the time as 24-hour HH:MM and the days as every day, weekdays, weekends, or a list like mon,wed,fri.")
                }
                at = parsed
            }
            if explicit || automation.schedule == nil {
                guard let schedule = ConversationSchedule.validate(prompt: automation.prompt, intervalMinutes: body.intervalMinutes ?? automation.schedule?.intervalMinutes ?? 60, language: automation.language, at: at, timeZone: automation.zone) else {
                    throw Abort(.badRequest, reason: "Pick how often: every \(ConversationSchedule.allowedIntervals.map(String.init).joined(separator: ", ")) minutes.")
                }
                automation.schedule = schedule
            } else {
                automation.schedule?.prompt = automation.prompt
                automation.schedule?.language = automation.language
            }
            automation.trigger = nil
        case "gmail", "webhook":
            let kind: ConversationTrigger.Kind = when == "gmail" ? .gmail : .webhook
            if kind == .gmail {
                guard ctx.connectors.isConfigured(.gmail), await ctx.access.sharedAccountsOwner(owner) else {
                    throw Abort(.badRequest, reason: "Connect Gmail in Settings > Connections first.")
                }
            }
            let query = body.query ?? automation.trigger?.query
            if let current = automation.trigger, current.kind == kind, kind == .webhook || current.query == query {
                // Same trigger: keep its address, seen emails and limits.
                automation.trigger?.prompt = automation.prompt
                automation.trigger?.language = automation.language
            } else {
                switch ConversationTrigger.validate(kind: kind, prompt: automation.prompt, query: query, language: automation.language) {
                case .failure(let error): throw Abort(.badRequest, reason: error.message)
                case .success(let trigger): automation.trigger = trigger
                }
            }
            automation.schedule = nil
        default:
            throw Abort(.badRequest, reason: "when must be manual, interval, time, gmail or webhook.")
        }
    }

    api.get("automations") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        var list = await automations.list(ownerID: owner)
        if let chat = req.query[String.self, at: "chat"].flatMap(UUID.init(uuidString:)) {
            list = list.filter { $0.chatID == chat }
        }
        let pending = await ctx.access.actions.pending(ownerID: owner, limit: 100)
        var views: [AutomationView] = []
        for automation in list { views.append(await view(automation, owner: owner, pending: pending, fullOutput: false)) }
        return try req.json(views)
    }

    api.get("automations", ":id") { req async throws -> Response in
        let (owner, automation) = try await owned(req)
        let pending = await ctx.access.actions.pending(ownerID: owner, limit: 100)
        return try req.json(await view(automation, owner: owner, pending: pending, fullOutput: true))
    }

    api.post("automations") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let body = try req.decodeJSON(AutomationBody.self)
        guard let prompt = body.prompt else { throw Abort(.badRequest, reason: "Write what Ada should do.") }
        var automation = Automation(ownerID: owner, name: body.name ?? "", prompt: prompt, workspace: .own, origin: .panel)
        var full = body
        full.when = body.when ?? "manual"
        full.workspace = body.workspace ?? "own"
        full.language = body.language ?? SrvL10n.lang(for: req)
        try await apply(full, to: &automation, owner: owner, req: req)
        do {
            automation = try await automations.create(automation)
        } catch let error as AutomationError {
            throw Abort(.badRequest, reason: error.message)
        }
        return try req.json(await view(automation, owner: owner, pending: [], fullOutput: true), status: .created)
    }

    api.patch("automations", ":id") { req async throws -> Response in
        let (owner, current) = try await owned(req)
        let body = try req.decodeJSON(AutomationBody.self)
        var draft = current
        try await apply(body, to: &draft, owner: owner, req: req)
        let changed = draft
        guard let saved = try await automations.update(id: current.id, ownerID: owner, { automation in
            // Runs may have finished meanwhile: keep the stored history, take the new settings.
            let runs = automation.runs
            automation = changed
            automation.runs = runs
        }) else { throw Abort(.notFound, reason: AutomationError.notFound.message) }
        let pending = await ctx.access.actions.pending(ownerID: owner, limit: 100)
        return try req.json(await view(saved, owner: owner, pending: pending, fullOutput: true))
    }

    api.post("automations", ":id", "switch") { req async throws -> Response in
        let (owner, current) = try await owned(req)
        let body = try req.decodeJSON(AutomationSwitchBody.self)
        guard let saved = try await automations.update(id: current.id, ownerID: owner, { automation in
            if body.on { automation.resume() } else { automation.offAt = automation.offAt ?? Date() }
        }) else { throw Abort(.notFound, reason: AutomationError.notFound.message) }
        let pending = await ctx.access.actions.pending(ownerID: owner, limit: 100)
        return try req.json(await view(saved, owner: owner, pending: pending, fullOutput: true))
    }

    api.post("automations", ":id", "run") { req async throws -> Response in
        let (owner, current) = try await owned(req)
        switch await ctx.scheduler.runNow(automationID: current.id, ownerID: owner) {
        case .started:
            break
        case .busy:
            throw Abort(.conflict, reason: "Ada is still working on this automation's chat. Try again when that reply finishes.")
        case .notFound, .paused, .rateLimited:
            if let failed = await automations.get(id: current.id, ownerID: owner)?.runs.first, failed.status == .failed, let note = failed.note {
                throw Abort(.conflict, reason: note)
            }
            throw Abort(.conflict, reason: "The run could not start.")
        }
        guard let saved = await automations.get(id: current.id, ownerID: owner) else { throw Abort(.notFound) }
        let pending = await ctx.access.actions.pending(ownerID: owner, limit: 100)
        return try req.json(await view(saved, owner: owner, pending: pending, fullOutput: true), status: .accepted)
    }

    api.delete("automations", ":id") { req async throws -> Response in
        let (owner, current) = try await owned(req)
        // Its own chat goes with it, unless a run is still going there.
        if current.workspace == .own, let chatID = current.chatID,
           let chat = try? await ctx.conversations.get(id: chatID, ownerID: owner), chat.automationID == current.id {
            try? await ctx.conversations.delete(id: chatID, ownerID: owner)
        }
        await automations.delete(id: current.id, ownerID: owner)
        return Response(status: .noContent)
    }
}

extension Automation {
    /// Days as `ScheduleTime.parse` reads them.
    static func daysParam(_ at: ScheduleTime) -> String {
        let names = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
        return at.weekdays.isEmpty ? "every day" : at.weekdays.map { names[$0 - 1] }.joined(separator: ",")
    }
}
