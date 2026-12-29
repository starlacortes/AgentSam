import Vapor
import AgentSamCore
import Foundation

public func configure(_ app: Application) async throws {
    let ctx = try ServerContext.make()
    await ctx.seedIfEmpty()
    await ctx.reconcileInterruptedMissions()
    await ctx.provisioningRunner.start()
    await ctx.scheduler.start()
    await ctx.knowledgeScheduler.start()
    await ctx.startPushAlerts()
    ctx.syncGoogleAdsMCP()
    await app.storage.setWithAsyncShutdown(ServerContextKey.self, to: ctx) { context in
        await context.shutdown()
    }

    if Environment.get("AGENTSAM_BIND_ALL") != nil || Environment.get("AGENTSAM_HOST") != nil {
        app.http.server.configuration.hostname = Environment.get("AGENTSAM_HOST") ?? "0.0.0.0"
    }
    if let portText = Environment.get("AGENTSAM_PORT") ?? Environment.get("PORT"), let port = Int(portText) {
        app.http.server.configuration.port = port
    }

    // Chat and list replies are JSON that shrinks several times over, which matters on phone
    // networks. Pictures and audio are left as they are.
    app.http.server.configuration.responseCompression = .enabled

    app.middleware.use(SecurityHeadersMiddleware())
    let webDir = WebApp.directory()
    if let webDir {
        app.middleware.use(FileMiddleware(publicDirectory: webDir, defaultFile: "index.html"))
    }

    routes(app, ctx: ctx)
    WebApp.registerFallback(app, directory: webDir)

    // The engine's own log lines (model calls, pricing warnings) go to the server log.
    let engineLogger = app.logger
    EngineLog.setSink { level, line in
        switch level {
        case .info: engineLogger.info("\(line)")
        case .warning: engineLogger.warning("\(line)")
        }
    }

    let dataPath = ctx.dataDir.path
    app.logger.info("AgentSam server running. Data directory: \(dataPath)")
    // run_program and the terminal need bubblewrap to create namespaces, which some hosts block.
    // Say so at startup, so a host that cannot sandbox shows up in its logs, not only in a chat.
    if let reason = ProgramSandbox.unavailableReason {
        app.logger.warning("Programs and the terminal are off: the OS sandbox is unavailable (\(reason)).")
    } else {
        app.logger.info("OS sandbox ready: programs and the terminal can run.")
    }
}

struct ServerContextKey: StorageKey {
    typealias Value = ServerContext
}

func routes(_ app: Application, ctx: ServerContext) {
    PreviewFrame.register(app)
    app.get("healthz") { _ async -> String in
        "ok"
    }

    // Google OAuth callback — deliberately NOT token-protected: Google redirects the browser here.
    app.get("api", "connectors", ":id", "callback") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let connectorID = ConnectorID(rawValue: idString) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: lang))
        }
        guard let state = req.query[String.self, at: "state"], let entry = await ctx.oauthStates.consume(state) else {
            return oauthResultPage(title: SrvL10n.t("srv.connectionFailed", lang: lang), message: SrvL10n.t("srv.oauthSessionExpired", lang: lang))
        }
        guard entry.connectorID == connectorID else {
            return oauthResultPage(title: SrvL10n.t("srv.connectionFailed", lang: lang), message: SrvL10n.t("srv.oauthMismatch", lang: lang))
        }
        guard let code = req.query[String.self, at: "code"], !code.isEmpty else {
            return oauthResultPage(title: SrvL10n.t("srv.connectionFailed", lang: lang), message: SrvL10n.t("srv.oauthNoCode", lang: lang))
        }
        do {
            let result = try await ctx.connectors.google.exchangeCode(code: code, redirectURI: entry.redirectURI)
            guard let refreshToken = result.refreshToken, !refreshToken.isEmpty else {
                return oauthResultPage(title: SrvL10n.t("srv.connectionFailed", lang: lang), message: SrvL10n.t("srv.oauthNoRefreshToken", lang: lang))
            }
            try ctx.keyRing.set(refreshToken, for: GoogleTokenProvider.refreshAccount(for: connectorID))
            ctx.keyRing.remove(GoogleTokenProvider.cacheAccount(for: connectorID))
            if connectorID == .googleads { ctx.syncGoogleAdsMCP() }
            // Back to Settings > Connections in the web app, which shows the new connection.
            var headers = HTTPHeaders()
            headers.replaceOrAdd(name: .location, value: "/settings/connections?connected=\(connectorID.rawValue)")
            return Response(status: .seeOther, headers: headers, body: .init())
        } catch {
            return oauthResultPage(title: SrvL10n.t("srv.connectionFailed", lang: lang), message: error.localizedDescription)
        }
    }

    webhookRoutes(app, ctx: ctx)

    let api = app.grouped("api").grouped(AuthMiddleware(ctx: ctx))
    let adminAPI = api.grouped(RequireAdminMiddleware())

    authRoutes(app, ctx: ctx, authed: api)
    provisioningRoutes(app, ctx: ctx, admin: adminAPI)
    conversationRoutes(api, ctx: ctx)
    automationRoutes(api, ctx: ctx)
    accessRoutes(api, ctx: ctx)
    machineSafetyRoutes(api, ctx: ctx)
    pushRoutes(api, ctx: ctx)
    apnsRoutes(api, ctx: ctx)
    promptCardRoutes(api, ctx: ctx)
    mcpRoutes(api, ctx: ctx)
    mcpCatalogRoutes(api, ctx: ctx)
    browserRoutes(api, ctx: ctx)
    voiceRoutes(api, admin: adminAPI, ctx: ctx)

    api.get("info") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        let teams = await ctx.store.loadTeams()
        let missions = await ctx.visibleMissions(to: principal, limit: 500)
        let visible = Set(missions.map(\.id))
        let running = await ctx.conversationEngine.runningTaskIDs.filter { visible.contains($0) }
        let info = ServerInfo(
            name: "AgentSam Server",
            teams: teams.count,
            missions: missions.count,
            runningMissions: running
        )
        return try req.json(info)
    }

    // MARK: Skills

    /// The caller's skills: built-ins, general skills, and their own. People do not edit them; Ada
    /// saves skills with skill_save, private to the person she is talking to.
    api.get("skills") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        return try req.json(await skillViews(ctx, owner: principal.conversationOwnerID))
    }

    /// An admin shares one of their own skills with everyone (a copy; their own stays), or stops
    /// sharing a general one. The web app asks them to check it holds no personal details first.
    api.post("skills", ":id", "share") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        guard principal.isAdmin else { throw Abort(.forbidden, reason: "Only admins can share skills with everyone.") }
        guard let id = req.parameters.get("id") else { throw Abort(.badRequest) }
        let body = try req.decodeJSON(SkillShareBody.self)
        let owner = principal.conversationOwnerID
        do {
            if body.general {
                try await ctx.skills.share(id: id, from: owner)
            } else {
                try await ctx.skills.unshare(id: id, to: owner)
            }
        } catch let error as SkillError {
            throw Abort(.badRequest, reason: error.localizedDescription)
        }
        await ctx.access.audit.record(ownerID: owner, action: body.general ? "skill.shared" : "skill.unshared", detail: id)
        return try req.json(await skillViews(ctx, owner: owner))
    }

    /// Roles Ada saved for the caller's helpers, read-only. Ada proposes changes with helper_save and
    /// the user approves them on a card.
    api.get("helpers") { req async throws -> Response in
        let principal = try req.requirePrincipal()
        return try req.json(await HelperStore(root: ctx.dataDir).all(ownerID: principal.conversationOwnerID))
    }

    // MARK: Teams (read-only backend record: who worked on a mission)

    api.get("teams") { req async throws -> Response in
        let teams = await ctx.store.loadTeams()
        return try req.json(teams)
    }

    api.get("teams", ":id") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let id = UUID(uuidString: idString) else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.badTeamID", lang: lang))
        }
        guard let team = await ctx.store.team(id: id) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.teamNotFound", lang: lang))
        }
        return try req.json(team)
    }

    // MARK: Providers

    api.get("providers") { req async throws -> Response in
        let providers = await ctx.store.loadProviders()
        var statuses: [ProviderStatus] = []
        for provider in providers {
            let key = ctx.keyRing.get(provider.keyAccount)
            statuses.append(ProviderStatus(provider: provider, hasKey: key != nil))
        }
        return try req.json(statuses)
    }

    adminAPI.post("providers") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        var provider = try req.decodeJSON(ProviderConfig.self)
        provider.models = provider.models.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let idAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        guard !provider.id.isEmpty, provider.id.count <= 40,
              provider.id.unicodeScalars.allSatisfy(idAllowed.contains) else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.providerIDInvalid", lang: lang))
        }
        guard !provider.name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.providerNeedsName", lang: lang))
        }
        guard let url = URL(string: provider.baseURL), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.providerBadURL", lang: lang))
        }
        guard !provider.models.isEmpty else { throw Abort(.badRequest, reason: SrvL10n.t("srv.providerNeedsModels", lang: lang)) }
        var providers = await ctx.store.loadProviders()
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        await ctx.store.saveProviders(providers)
        return try req.json(provider, status: .created)
    }

    // The model that looks at photos; null means Ada's own model (or the image processor) is used.
    api.get("vision-model") { req async throws -> Response in
        try req.json(VisionModelBody(setting: await ctx.store.loadVisionModel()))
    }

    adminAPI.put("vision-model") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        let body = try req.decodeJSON(VisionModelBody.self)
        if let setting = body.setting {
            let providers = await ctx.store.loadProviders()
            guard providers.contains(where: { $0.id == setting.providerID }) else {
                throw Abort(.notFound, reason: SrvL10n.tf("srv.unknownProvider", setting.providerID, lang: lang))
            }
            guard !setting.model.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw Abort(.badRequest, reason: SrvL10n.t("srv.providerNeedsModels", lang: lang))
            }
        }
        await ctx.store.saveVisionModel(body.setting)
        return try req.json(body)
    }

    adminAPI.post("providers", ":id", "key") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id") else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.missingProviderID", lang: lang))
        }
        let providers = await ctx.store.loadProviders()
        guard let provider = providers.first(where: { $0.id == idString }) else {
            throw Abort(.notFound, reason: SrvL10n.tf("srv.unknownProvider", idString, lang: lang))
        }
        let body = try req.decodeJSON(KeyBody.self)
        try ctx.keyRing.set(body.key, for: provider.keyAccount)
        return try req.json(AckResult(ok: true, detail: SrvL10n.tf("srv.keyStored", provider.name, lang: lang)))
    }

    adminAPI.delete("providers", ":id", "key") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id") else {
            throw Abort(.notFound, reason: SrvL10n.tf("srv.unknownProvider", "", lang: lang))
        }
        guard let provider = await ctx.store.loadProviders().first(where: { $0.id == idString }) else {
            throw Abort(.notFound, reason: SrvL10n.tf("srv.unknownProvider", idString, lang: lang))
        }
        ctx.keyRing.remove(provider.keyAccount)
        return try req.json(AckResult(ok: true, detail: SrvL10n.tf("srv.keyRemoved", provider.name, lang: lang)))
    }

    adminAPI.delete("providers", ":id") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id") else { throw Abort(.badRequest, reason: SrvL10n.t("srv.missingProviderID", lang: lang)) }
        var providers = await ctx.store.loadProviders()
        guard let provider = providers.first(where: { $0.id == idString }) else {
            throw Abort(.notFound, reason: SrvL10n.tf("srv.unknownProvider", idString, lang: lang))
        }
        providers.removeAll { $0.id == idString }
        guard !providers.isEmpty else { throw Abort(.conflict, reason: SrvL10n.t("srv.keepProvider", lang: lang)) }
        await ctx.store.saveProviders(providers)
        ctx.keyRing.remove(provider.keyAccount)
        return try req.json(AckResult(ok: true, detail: nil))
    }

    adminAPI.post("providers", ":id", "test") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id") else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.missingProviderID", lang: lang))
        }
        let providers = await ctx.store.loadProviders()
        guard let provider = providers.first(where: { $0.id == idString }) else {
            throw Abort(.notFound, reason: SrvL10n.tf("srv.unknownProvider", idString, lang: lang))
        }
        guard let key = ctx.keyRing.get(provider.keyAccount) else {
            return try req.json(ProviderTestResult(ok: false, message: SrvL10n.tf("srv.noAPIKey", provider.name, lang: lang)))
        }
        let result = await LLMClient().testConnection(provider: provider, key: key)
        return try req.json(ProviderTestResult(ok: result.ok, message: result.message))
    }

    // MARK: Integrations

    api.get("integrations") { req async throws -> Response in
        try req.json([ctx.maloon.status(lang: SrvL10n.lang(for: req))])
    }

    api.post("integrations", "maloon", "test") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard ctx.maloon.isConfigured else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.maloonNotConfigured", lang: lang))
        }
        return try req.json(await ctx.maloon.test(lang: lang))
    }

    // MARK: Connectors

    api.get("connectors") { req async throws -> Response in
        var statuses: [ConnectorStatus] = []
        for connectorID in ctx.connectors.visibleConnectorIDs {
            statuses.append(await ctx.connectors.status(for: connectorID))
        }
        return try req.json(statuses)
    }

    api.get("connectors", ":id") { req async throws -> Response in
        guard let idString = req.parameters.get("id"), let connectorID = ConnectorID(rawValue: idString) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: SrvL10n.lang(for: req)))
        }
        return try req.json(await ctx.connectors.status(for: connectorID))
    }

    adminAPI.patch("connectors", ":id") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let connectorID = ConnectorID(rawValue: idString) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: lang))
        }
        let body = try req.decodeJSON(ConnectorPatchBody.self)
        var config = await ctx.connectors.config(for: connectorID)
        if let enabled = body.enabled { config.enabled = enabled }
        if let permissions = body.permissions { config.permissions = permissions }
        await ctx.connectors.setConfig(config)
        return try req.json(await ctx.connectors.status(for: connectorID))
    }

    adminAPI.post("connectors", ":id", "disconnect") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let connectorID = ConnectorID(rawValue: idString) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: lang))
        }
        ctx.connectors.disconnect(connectorID)
        if connectorID == .googleads { ctx.syncGoogleAdsMCP() }
        return try req.json(AckResult(ok: true, detail: SrvL10n.tf("srv.disconnected", connectorID.displayName, lang: lang)))
    }

    adminAPI.post("connectors", ":id", "test") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let connectorID = ConnectorID(rawValue: idString) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: lang))
        }
        let result = await ctx.connectors.test(connectorID)
        return try req.json(ConnectorTestResult(ok: result.ok, message: result.message))
    }

    // These take `:id` and validate it: constant paths like "googleads" here would shadow
    // the `connectors/:id/...` POST routes for that connector (Vapor prefers constants).
    adminAPI.post("connectors", ":id", "token") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let connectorID = req.parameters.get("id").flatMap(ConnectorID.init(rawValue:)), connectorID == .cloudflare || connectorID == .github else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: lang))
        }
        let body = try req.decodeJSON(KeyBody.self)
        let token = body.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw Abort(.badRequest, reason: SrvL10n.t(connectorID == .github ? "srv.githubTokenRequired" : "srv.cloudflareTokenRequired", lang: lang))
        }
        if connectorID == .github {
            let verified = await GitHubConnector.verifyToken(token, session: ctx.connectors.session)
            guard verified.ok else {
                throw Abort(.badRequest, reason: verified.message)
            }
            try ctx.keyRing.set(token, for: GitHubConnector.tokenAccount)
            return try req.json(AckResult(ok: true, detail: SrvL10n.t("srv.githubStored", lang: lang)))
        }
        let verified = await CloudflareConnector.verifyToken(token, session: ctx.connectors.session)
        guard verified.ok else {
            throw Abort(.badRequest, reason: verified.message)
        }
        try ctx.keyRing.set(token, for: CloudflareConnector.tokenAccount)
        return try req.json(AckResult(ok: true, detail: SrvL10n.t("srv.cloudflareStored", lang: lang)))
    }

    adminAPI.post("connectors", ":id", "key") { req async throws -> Response in
        guard req.parameters.get("id").flatMap(ConnectorID.init(rawValue:)) == .web else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: SrvL10n.lang(for: req)))
        }
        let body = try req.decodeJSON(KeyBody.self)
        let key = body.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw Abort(.badRequest, reason: "Paste a Brave Search API key.")
        }
        let verified = await WebConnector.verifyBraveKey(key, session: ctx.connectors.session)
        guard verified.ok else {
            throw Abort(.badRequest, reason: verified.message)
        }
        try ctx.keyRing.set(key, for: WebConnector.braveKeyAccount)
        return try req.json(AckResult(ok: true, detail: verified.message))
    }

    adminAPI.post("connectors", ":id", "credentials") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard req.parameters.get("id").flatMap(ConnectorID.init(rawValue:)) == .googleads else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: lang))
        }
        let body = try req.decodeJSON(GoogleAdsCredentialsBody.self)
        if let developerToken = body.developerToken?.trimmingCharacters(in: .whitespacesAndNewlines), !developerToken.isEmpty {
            try ctx.keyRing.set(developerToken, for: GoogleAdsConnector.developerTokenAccount)
        }
        if let customerId = body.customerId?.trimmingCharacters(in: .whitespacesAndNewlines), !customerId.isEmpty {
            let normalized = customerId
                .replacingOccurrences(of: "customers/", with: "")
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: " ", with: "")
            try ctx.keyRing.set(normalized, for: GoogleAdsConnector.customerIdAccount)
        }
        ctx.syncGoogleAdsMCP()
        return try req.json(AckResult(ok: true, detail: SrvL10n.t("srv.adsStored", lang: lang)))
    }

    adminAPI.post("connectors", ":id", "authorize") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let connectorID = ConnectorID(rawValue: idString) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.unknownConnector", lang: lang))
        }
        guard connectorID == .gmail || connectorID == .googleads else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.notGoogleOAuth", lang: lang))
        }
        guard ctx.connectors.google.isConfigured else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.googleOAuthNotConfigured", lang: lang))
        }
        let body = try req.decodeJSON(OAuthAuthorizeBody.self)
        let clientKind = (body.clientKind ?? "browser").lowercased() == "app" ? "app" : "browser"
        let redirectURI = try connectorRedirectURI(for: req, connector: connectorID)
        let config = await ctx.connectors.config(for: connectorID)
        let scopes = connectorID == .gmail
            ? GmailConnector.scopes(permissions: config.permissions)
            : [GoogleAdsConnector.oauthScope]
        let state = await ctx.oauthStates.issue(connectorID: connectorID, redirectURI: redirectURI, clientKind: clientKind)
        guard let url = ctx.connectors.google.authorizeURL(redirectURI: redirectURI, state: state, scopes: scopes, prompt: "consent") else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.googleAuthURLFailed", lang: lang))
        }
        return try req.json(OAuthStartResult(url: url.absoluteString))
    }

    // MARK: Missions

    api.post("missions") { req async throws -> Response in
        let body = try req.decodeJSON(MissionStartBody.self)
        let language = body.language ?? SrvL10n.lang(for: req)
        let mission = try await ctx.startMission(
            ownerID: try req.requirePrincipal().conversationOwnerID,
            teamID: body.teamID,
            objective: body.objective,
            workflowID: body.workflowID,
            skillID: body.skillID,
            launchedBy: req.principal?.name,
            language: language
        )
        return try req.json(mission.publicRepresentation, status: .created)
    }

    api.get("missions") { req async throws -> Response in
        let requested = req.query[Int.self, at: "limit"] ?? 100
        let limit = min(500, max(1, requested))
        let missions = await ctx.visibleMissions(to: try req.requirePrincipal(), limit: limit)
        return try req.json(missions.map(\.publicRepresentation))
    }

    api.get("missions", ":id") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let id = UUID(uuidString: idString) else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.badMissionID", lang: lang))
        }
        guard let mission = await ctx.mission(id: id, for: try req.requirePrincipal()) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.missionNotFound", lang: lang))
        }
        let events = await ctx.store.events(missionID: id, afterSeq: 0)
        let deliverables = await ctx.store.deliverables(missionID: id)
        let running = await ctx.conversationEngine.isTaskRunning(missionID: id)
        return try req.json(MissionDetail(mission: mission.publicRepresentation, events: events, deliverables: deliverables, running: running))
    }

    api.get("missions", ":id", "events") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let id = UUID(uuidString: idString) else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.badMissionID", lang: lang))
        }
        guard await ctx.mission(id: id, for: try req.requirePrincipal()) != nil else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.missionNotFound", lang: lang))
        }
        let afterSeq = req.query[Int.self, at: "afterSeq"] ?? 0
        let events = await ctx.store.events(missionID: id, afterSeq: afterSeq)
        return try req.json(events)
    }

    api.get("missions", ":id", "deliverables", ":name") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let id = UUID(uuidString: idString) else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.badMissionID", lang: lang))
        }
        guard let name = req.parameters.get("name") else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.missingDeliverable", lang: lang))
        }
        guard await ctx.mission(id: id, for: try req.requirePrincipal()) != nil else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.deliverableNotFound", lang: lang))
        }
        guard let content = await ctx.store.deliverable(missionID: id, name: name) else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.deliverableNotFound", lang: lang))
        }
        var headers = HTTPHeaders()
        // Always plain text: HTML deliverables are previewed in a sandboxed frame, never rendered from this origin.
        headers.replaceOrAdd(name: .contentType, value: "text/markdown; charset=utf-8")
        headers.replaceOrAdd(name: "X-Content-Type-Options", value: "nosniff")
        return Response(status: .ok, headers: headers, body: .init(string: content))
    }

    api.post("missions", ":id", "stop") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let id = UUID(uuidString: idString) else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.badMissionID", lang: lang))
        }
        guard await ctx.mission(id: id, for: try req.requirePrincipal()) != nil else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.missionNotFound", lang: lang))
        }
        await ctx.conversationEngine.stopTask(missionID: id, language: lang)
        return try req.json(AckResult(ok: true, detail: SrvL10n.t("srv.stopRequested", lang: lang)))
    }

    adminAPI.delete("missions", ":id") { req async throws -> Response in
        let lang = SrvL10n.lang(for: req)
        guard let idString = req.parameters.get("id"), let id = UUID(uuidString: idString) else {
            throw Abort(.badRequest, reason: SrvL10n.t("srv.badMissionID", lang: lang))
        }
        guard await ctx.mission(id: id, for: try req.requirePrincipal()) != nil else {
            throw Abort(.notFound, reason: SrvL10n.t("srv.missionNotFound", lang: lang))
        }
        await ctx.conversationEngine.stopTask(missionID: id, language: lang)
        try? await Task.sleep(nanoseconds: 500_000_000)
        await ctx.store.deleteMission(id: id)
        return try req.json(AckResult(ok: true, detail: nil))
    }

    // MARK: Prompts

    api.get("prompts") { req async throws -> Response in
        try req.json(ctx.prompts.records())
    }

    adminAPI.put("prompts", ":id") { req async throws -> Response in
        guard let id = req.parameters.get("id") else {
            throw Abort(.badRequest, reason: "Missing prompt id")
        }
        let body = try req.decodeJSON(PromptUpdateBody.self)
        let text = body.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Abort(.badRequest, reason: "Prompt text is required") }
        guard text.count <= 20_000 else { throw Abort(.badRequest, reason: "Prompt is too long (20,000 characters max)") }
        guard let version = ctx.prompts.update(id: id, text: text) else {
            throw Abort(.notFound, reason: "Unknown prompt: \(id)")
        }
        return try req.json(PromptUpdateResult(id: id, version: version))
    }

    // MARK: Live updates

    api.webSocket("missions", ":id", "live") { req, ws in
        let missionID: UUID
        guard let idString = req.parameters.get("id"), let id = UUID(uuidString: idString), let principal = req.principal else {
            Task { try? await ws.close(code: .goingAway) }
            return
        }
        missionID = id
        var liveTask: Task<Void, Never>!
        liveTask = Task {
            // Only the account that owns the mission may watch it; anyone else is closed out unheard.
            guard await ctx.mission(id: missionID, for: principal) != nil else {
                try? await ws.close(code: .policyViolation)
                return
            }
            let stream = await ctx.store.subscribe(missionID: missionID)
            for await event in stream {
                if let data = try? Request.jsonEncoder.encode(event),
                   let text = String(data: data, encoding: .utf8) {
                    try? await ws.send(text)
                }
                if event.kind == .missionEnd {
                    try? await ws.close()
                    break
                }
            }
        }
        ws.onClose.whenComplete { _ in
            liveTask.cancel()
        }
    }
}

/// The registered Google OAuth redirect URI for a connector: AGENTSAM_PUBLIC_URL when set, otherwise derived from the request.
func connectorRedirectURI(for req: Request, connector: ConnectorID) throws -> String {
    let path = "/api/connectors/\(connector.rawValue)/callback"
    if let publicURL = Environment.get("AGENTSAM_PUBLIC_URL"), !publicURL.isEmpty {
        return publicURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path
    }
    let scheme = req.headers.first(name: "x-forwarded-proto") ?? (req.url.scheme ?? "https")
    guard let host = req.headers.first(name: "x-forwarded-host") ?? req.headers.first(name: .host) else {
        throw Abort(.badRequest, reason: SrvL10n.t("srv.publicURLUnknown", lang: SrvL10n.lang(for: req)))
    }
    return "\(scheme)://\(host)\(path)"
}

func oauthResultPage(title: String, message: String) -> Response {
    let html = """
    <!doctype html><html><head><meta charset="utf-8"><title>Ada</title>
    <style>body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;background:#0A100D;color:#F2F7F2;display:flex;align-items:center;justify-content:center;height:100vh;margin:0}main{text-align:center;padding:32px;max-width:420px}h1{color:#4AD99E;font-size:24px;margin:0 0 12px}p{color:#93A89A;font-size:14px;line-height:1.5;margin:0}</style>
    </head><body><main><h1>\(title)</h1><p>\(message)</p></main></body></html>
    """
    var headers = HTTPHeaders()
    headers.replaceOrAdd(name: .contentType, value: "text/html; charset=utf-8")
    return Response(status: .ok, headers: headers, body: .init(string: html))
}

struct PromptUpdateBody: Decodable {
    var text: String
}

struct PromptUpdateResult: Encodable {
    var id: String
    var version: Int
}

/// A skill as the web app shows it. `general` is true for skills everyone sees; `sharedCopy` is true
/// when one of the caller's own skills also has a copy shared with everyone.
struct SkillView: Encodable, Sendable {
    var id: String
    var name: String
    var whenToUse: String
    var procedure: [String]
    var origin: Skill.Origin
    var enabled: Bool
    var updatedAt: Date
    var general: Bool
    var sharedCopy: Bool
}

func skillViews(_ ctx: ServerContext, owner: String) async -> [SkillView] {
    let shared = await ctx.skills.generalIDs()
    return await ctx.skills.all(for: owner).map { skill in
        SkillView(id: skill.id, name: skill.name, whenToUse: skill.whenToUse, procedure: skill.procedure, origin: skill.origin, enabled: skill.enabled, updatedAt: skill.updatedAt, general: skill.general, sharedCopy: !skill.general && shared.contains(skill.id))
    }
}
