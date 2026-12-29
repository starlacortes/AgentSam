import Vapor
import AgentSamCore
import Foundation

struct PushKeyView: Content {
    var publicKey: String
    var devices: Int
}

struct PushSubscribeBody: Content {
    var endpoint: String
    var label: String?
}

struct PushTestResult: Content {
    var delivered: Int
}

/// What the service worker shows when a push arrives. The push itself carries nothing.
struct PushLatestView: Content {
    var title: String
    var body: String
    var url: String
}

/// Remembers recent test alerts so the service worker can say "alerts work" instead of "nothing waiting".
actor PushTestMarks {
    private var marks: [String: Date] = [:]
    func mark(_ owner: String) { marks[owner] = Date() }
    func recent(_ owner: String) -> Bool { marks[owner].map { Date().timeIntervalSince($0) < 120 } ?? false }
}

func pushRoutes(_ api: RoutesBuilder, ctx: ServerContext) {
    let tests = PushTestMarks()

    api.get("push", "key") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        return try req.json(PushKeyView(publicKey: await ctx.push.publicKey(), devices: await ctx.push.subscriptions(ownerID: owner).count))
    }

    api.post("push", "subscribe") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let body = try req.decodeJSON(PushSubscribeBody.self)
        guard await ctx.push.subscribe(ownerID: owner, endpoint: body.endpoint, label: body.label) else {
            throw Abort(.badRequest, reason: "This browser's push service is not supported.")
        }
        await ctx.access.audit.record(ownerID: owner, action: "push.subscribed", detail: URL(string: body.endpoint)?.host ?? "")
        return try req.json(PushKeyView(publicKey: await ctx.push.publicKey(), devices: await ctx.push.subscriptions(ownerID: owner).count))
    }

    api.post("push", "unsubscribe") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let body = try req.decodeJSON(PushSubscribeBody.self)
        await ctx.push.unsubscribe(ownerID: owner, endpoint: body.endpoint)
        return try req.json(PushKeyView(publicKey: await ctx.push.publicKey(), devices: await ctx.push.subscriptions(ownerID: owner).count))
    }

    api.post("push", "test") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        await tests.mark(owner)
        return try req.json(PushTestResult(delivered: await ctx.push.notify(ownerID: owner)))
    }

    api.get("push", "latest") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        let owner = principal.conversationOwnerID
        let language = req.headers.first(name: .acceptLanguage)?.lowercased().hasPrefix("es") == true ? "es" : "en"
        let es = language == "es"
        let pending = await ctx.access.actions.pending(ownerID: owner)
        if let newest = pending.first {
            let more = pending.count > 1 ? (es ? " (y \(pending.count - 1) más)" : " (and \(pending.count - 1) more)") : ""
            return try req.json(PushLatestView(
                title: es ? "Ada necesita tu aprobación" : "Ada needs your approval",
                body: "\(newest.toolName)\(more)",
                url: "/chats/\(newest.conversationID.uuidString)"
            ))
        }
        if await tests.recent(owner) {
            return try req.json(PushLatestView(title: es ? "Las alertas funcionan" : "Alerts are working", body: es ? "Ada te avisará aquí cuando necesite tu aprobación." : "Ada will tell you here when she needs your approval.", url: "/"))
        }
        return try req.json(PushLatestView(title: "Ada", body: es ? "No hay nada pendiente ahora mismo." : "Nothing is waiting right now.", url: "/"))
    }
}

// MARK: - iPhone (APNs)

struct APNsRegisterBody: Content {
    var token: String
    /// "production" for TestFlight and App Store builds, "sandbox" for builds run from Xcode.
    var environment: String?
    var label: String?
    var language: String?
    var preferences: APNsPreferences?
}

struct APNsTokenBody: Content {
    var token: String
}

struct APNsPreferencesBody: Content {
    var token: String
    var preferences: APNsPreferences
}

/// What the app's Notifications screen shows.
struct APNsStatusView: Content {
    /// True when the server has an APNs key and can send.
    var configured: Bool
    /// True when this iPhone is registered for this account.
    var registered: Bool
    var preferences: APNsPreferences
    var devices: Int
    /// Why the server can't send, in words for the person, when it can't.
    var problem: String?
}

struct APNsTestResult: Content {
    var delivered: Int
    var configured: Bool
}

func apnsRoutes(_ api: RoutesBuilder, ctx: ServerContext) {
    func status(_ owner: String, token: String?, language: String) async -> APNsStatusView {
        let es = language == "es"
        let configured = await ctx.apns.configured
        var found: APNsDevice?
        if let token { found = await ctx.apns.device(ownerID: owner, token: token) }
        var problem: String?
        if !configured {
            let unreadableKey = await ctx.apns.keyProblem != nil
            problem = unreadableKey
                ? (es ? "La clave de notificaciones del servidor no se puede leer. Revisa AGENTSAM_APNS_KEY." : "The server's notification key can't be read. Check AGENTSAM_APNS_KEY.")
                : (es ? "El servidor de Ada aún no está configurado para enviar notificaciones al iPhone." : "Ada's server isn't set up to send iPhone notifications yet.")
        }
        return APNsStatusView(
            configured: configured,
            registered: found != nil,
            preferences: found?.preferences ?? APNsPreferences(),
            devices: await ctx.apns.devices(ownerID: owner).count,
            problem: problem
        )
    }

    func language(_ req: Request, _ given: String? = nil) -> String {
        if let given { return given.lowercased().hasPrefix("es") ? "es" : "en" }
        return req.headers.first(name: .acceptLanguage)?.lowercased().hasPrefix("es") == true ? "es" : "en"
    }

    api.get("push", "apns") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        return try req.json(await status(owner, token: req.query[String.self, at: "token"], language: language(req)))
    }

    api.post("push", "apns", "register") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let body = try req.decodeJSON(APNsRegisterBody.self)
        let environment: APNsDevice.Environment = body.environment == "sandbox" ? .sandbox : .production
        let lang = language(req, body.language)
        guard await ctx.apns.register(ownerID: owner, token: body.token, environment: environment, label: body.label, language: lang, preferences: body.preferences) != nil else {
            throw Abort(.badRequest, reason: "That isn't an iPhone notification token.")
        }
        await ctx.access.audit.record(ownerID: owner, action: "push.apns.registered", detail: "\(environment.rawValue) \(body.label ?? "")")
        return try req.json(await status(owner, token: body.token, language: lang))
    }

    api.post("push", "apns", "preferences") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let body = try req.decodeJSON(APNsPreferencesBody.self)
        guard await ctx.apns.setPreferences(ownerID: owner, token: body.token, body.preferences) != nil else {
            throw Abort(.notFound, reason: "This iPhone isn't registered for notifications. Turn them on again.")
        }
        return try req.json(await status(owner, token: body.token, language: language(req)))
    }

    api.post("push", "apns", "unregister") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let body = try req.decodeJSON(APNsTokenBody.self)
        await ctx.apns.unregister(ownerID: owner, token: body.token)
        return try req.json(await status(owner, token: body.token, language: language(req)))
    }

    api.post("push", "apns", "test") { req async throws -> Response in
        let owner = try req.requirePrincipal().conversationOwnerID
        let body = try req.decodeJSON(APNsTokenBody.self)
        guard await ctx.apns.device(ownerID: owner, token: body.token) != nil else {
            throw Abort(.notFound, reason: "This iPhone isn't registered for notifications. Turn them on again.")
        }
        let delivered = await ctx.apns.send(APNsAlerts.test(), ownerID: owner, onlyToken: body.token)
        return try req.json(APNsTestResult(delivered: delivered, configured: await ctx.apns.configured))
    }
}
