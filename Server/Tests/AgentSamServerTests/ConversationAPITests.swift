@testable import AgentSamServer
import XCTVapor
import AgentSamCore
import Foundation

final class ConversationAPITests: XCTestCase {
    private let token = "conversation-test-token"
    private var directory: URL!
    private var app: Application!
    private var hostDirectory: URL?

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentsam-conversation-api-\(UUID().uuidString)")
        setenv("AGENTSAM_DATA", directory.path, 1)
        setenv("AGENTSAM_TOKEN", token, 1)
        setenv("AGENTSAM_WEB_DIR", directory.appendingPathComponent("none").path, 1)
        app = try await Application.make(.testing)
        try await configure(app)
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
        if let hostDirectory { try? FileManager.default.removeItem(at: hostDirectory) }
        hostDirectory = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func authorize(_ req: inout XCTHTTPRequest) {
        req.headers.bearerAuthorization = BearerAuthorization(token: token)
    }

    private func createConversation() async throws -> Conversation {
        var created: Conversation?
        try await app.test(.POST, "api/conversations", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ConversationCreateBody(projectName: "Launch"), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .created, res.body.string)
            created = try res.content.decode(Conversation.self)
        })
        return try XCTUnwrap(created)
    }

    func testConversationPersistenceValidationAndAuthentication() async throws {
        try await app.test(.GET, "api/conversations", afterResponse: { res async in
            XCTAssertEqual(res.status, .unauthorized)
        })
        let conversation = try await createConversation()
        XCTAssertEqual(conversation.projectName, "Launch")
        try await app.test(.GET, "api/conversations", beforeRequest: authorize, afterResponse: { res async throws in
            let list = try res.content.decode([ConversationSummary].self)
            XCTAssertEqual(list.map(\.id), [conversation.id])
        })
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/messages", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ConversationMessageBody(text: " ", language: nil), as: .json)
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .badRequest)
        })
        try await app.test(.GET, "api/conversations/\(UUID().uuidString)", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
    }

    func testArchiveHidesRestoresAndPurgesPastRetention() async throws {
        let kept = try await createConversation()
        let archived = try await createConversation()
        let id = archived.id.uuidString

        // Nothing configured yet: the web app asks the first time.
        try await app.test(.GET, "api/workspace/archive", beforeRequest: authorize, afterResponse: { res async throws in
            let settings = try res.content.decode(ArchiveSettings.self)
            XCTAssertFalse(settings.configured)
            XCTAssertNil(settings.retentionDays)
        })
        try await app.test(.POST, "api/conversations/\(id)/archive", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            XCTAssertNotNil(try res.content.decode(Conversation.self).archivedAt)
        })
        try await app.test(.GET, "api/conversations", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([ConversationSummary].self).map(\.id), [kept.id])
        })
        try await app.test(.GET, "api/conversations?archived=1", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([ConversationSummary].self).map(\.id), [archived.id])
        })

        // Restore puts it back in the sidebar list.
        try await app.test(.DELETE, "api/conversations/\(id)/archive", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            XCTAssertNil(try res.content.decode(Conversation.self).archivedAt)
        })
        try await app.test(.GET, "api/conversations?archived=true", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([ConversationSummary].self), [])
        })

        // Retention must be one of the offered choices.
        try await app.test(.PUT, "api/workspace/archive", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ArchiveSettingsBody(retentionDays: 12), as: .json)
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .badRequest)
        })
        // "Never delete" keeps even an old archive.
        let store = try XCTUnwrap(app.storage[ServerContextKey.self]).conversations
        try await store.setArchived(id: archived.id, ownerID: "shared-server-token", archived: true, now: Date().addingTimeInterval(-40 * 86_400))
        try await app.test(.PUT, "api/workspace/archive", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ArchiveSettingsBody(retentionDays: nil), as: .json)
        }, afterResponse: { res async throws in
            let settings = try res.content.decode(ArchiveSettings.self)
            XCTAssertTrue(settings.configured)
            XCTAssertNil(settings.retentionDays)
        })
        try await app.test(.GET, "api/conversations?archived=1", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([ConversationSummary].self).map(\.id), [archived.id])
        })

        // 30 days: the 40-day-old archive is deleted, with its folder; the live chat stays.
        let folder = directory.appendingPathComponent("conversations/\(id)/files", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await app.test(.PUT, "api/workspace/archive", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ArchiveSettingsBody(retentionDays: 30), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode(ArchiveSettings.self).retentionDays, 30)
        })
        try await app.test(.GET, "api/conversations?archived=1", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([ConversationSummary].self), [])
        })
        try await app.test(.GET, "api/conversations/\(id)", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path))
        try await app.test(.GET, "api/conversations", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([ConversationSummary].self).map(\.id), [kept.id])
        })
    }

    func testRenameChangesOnlyTheTitleAndRefusesBlankNames() async throws {
        let conversation = try await createConversation()
        let id = conversation.id.uuidString
        try await app.test(.PATCH, "api/conversations/\(id)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ConversationPatchBody(title: "  Spring   launch\nplan  "), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let renamed = try res.content.decode(Conversation.self)
            XCTAssertEqual(renamed.title, "Spring launch plan")
            XCTAssertEqual(renamed.projectName, "Launch")
        })
        try await app.test(.PATCH, "api/conversations/\(id)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ConversationPatchBody(title: "   "), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .badRequest)
        })
        try await app.test(.PATCH, "api/conversations/\(UUID().uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ConversationPatchBody(title: "Somebody else's"), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .notFound)
        })
        // The first message no longer renames a chat the person named.
        let store = try XCTUnwrap(app.storage[ServerContextKey.self]).conversations
        let updated = try await store.append(id: conversation.id, ownerID: "shared-server-token", message: ConversationMessage(role: .user, text: "Draft the plan"))
        XCTAssertEqual(updated.title, "Spring launch plan")
    }

    func testWritingInAnArchivedChatRestoresIt() async throws {
        let conversation = try await createConversation()
        let store = try XCTUnwrap(app.storage[ServerContextKey.self]).conversations
        try await store.setArchived(id: conversation.id, ownerID: "shared-server-token", archived: true)
        let updated = try await store.append(id: conversation.id, ownerID: "shared-server-token", message: ConversationMessage(role: .user, text: "Back to this"))
        XCTAssertNil(updated.archivedAt)
    }

    func testChatWorkspaceFilesAreServedOnlyToTheirConversation() async throws {
        let conversation = try await createConversation()
        let workspace = ChatWorkspaceStore(root: URL(fileURLWithPath: directory.path))
        _ = await workspace.write(conversationID: conversation.id, name: "site/index.html", content: "<h1>Jelly</h1>")
        _ = await workspace.write(conversationID: conversation.id, name: "plan.md", content: "# Plan")

        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)/files", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok)
            let names = try res.content.decode([String].self)
            XCTAssertEqual(names, ["plan.md", "site/index.html"])
        })
        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)/files/site%2Findex.html", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok)
            XCTAssertEqual(res.body.string, "<h1>Jelly</h1>")
            XCTAssertEqual(res.headers.contentType?.description, "text/plain; charset=utf-8")
        })
        // A different conversation (and a different owner) sees nothing.
        let other = try await createConversation()
        try await app.test(.GET, "api/conversations/\(other.id.uuidString)/files", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok)
            XCTAssertEqual(try res.content.decode([String].self), [])
        })
        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)/files/..%2Fkeys.json", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)/files", afterResponse: { res async in
            XCTAssertEqual(res.status, .unauthorized)
        })
    }

    func testGuideResetDoesNotChangeWorkspaceData() async throws {
        let conversation = try await createConversation()
        let memory = WorkspaceMemoryStore(root: directory)
        _ = try await memory.setEnabled(ownerID: "shared-server-token", true)
        await MissionStore(root: directory).saveTeam(Team.starterTeam())
        try await app.test(.PATCH, "api/workspace/guide", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(GuidePatchBody(completed: true), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertTrue(try res.content.decode(GuideState.self).completed)
        })
        try await app.test(.PATCH, "api/workspace/guide", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(GuidePatchBody(completed: false), as: .json)
        }, afterResponse: { res async throws in
            let guide = try res.content.decode(GuideState.self)
            XCTAssertFalse(guide.completed)
            XCTAssertNotNil(guide.resetAt)
        })
        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok)
        })
        try await app.test(.GET, "api/teams", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([Team].self).count, 1)
        })
        try await app.test(.GET, "api/workspace/memory", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertTrue(try res.content.decode(WorkspaceMemory.self).enabled)
        })
    }

    func testProfileRoutesEditAndForgetWhatAdaKnowsAboutYou() async throws {
        // Seed one answer and one remembered fact through the same stores the server uses.
        let memory = try XCTUnwrap(app.storage[ServerContextKey.self]).memory
        try await memory.profile.recordAnswers(ownerID: "shared-server-token", items: [("Which city?", "Lisbon")])
        let pinned = try await memory.pin(ownerID: "shared-server-token", text: "I prefer Lisbon", origin: .person)

        try await app.test(.GET, "api/workspace/profile", beforeRequest: authorize, afterResponse: { res async throws in
            let view = try res.content.decode(ProfileView.self)
            XCTAssertTrue(view.enabled)
            XCTAssertEqual(view.answered.map(\.answer), ["Lisbon"])
        })
        try await app.test(.PUT, "api/workspace/profile", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ProfileUpdateBody(length: .brief, approval: .light, language: nil, clear: nil), as: .json)
        }, afterResponse: { res async throws in
            let view = try res.content.decode(ProfileView.self)
            XCTAssertEqual(view.length, .brief)
            XCTAssertEqual(view.approval, .light)
        })
        try await app.test(.PUT, "api/workspace/profile", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ProfileUpdateBody(length: nil, approval: nil, language: nil, clear: ["length"]), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertNil(try res.content.decode(ProfileView.self).length)
        })
        try await app.test(.PUT, "api/workspace/memory/pinned/\(pinned.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(MemoryPinBody(text: "I prefer Porto"), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode(WorkspaceMemory.self).pinned.map(\.text), ["I prefer Porto"])
        })
        try await app.test(.PUT, "api/workspace/memory/pinned/\(pinned.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(MemoryPinBody(text: "my password is hunter2"), as: .json)
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .badRequest, "secrets are refused on edit too")
        })
        let seeded = await memory.profile.profile(ownerID: "shared-server-token")
        let answerID = try XCTUnwrap(seeded.answered.first?.id)
        try await app.test(.DELETE, "api/workspace/profile/answered/\(answerID.uuidString)", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertTrue(try res.content.decode(ProfileView.self).answered.isEmpty)
        })
        // Forgetting by topic reaches answers too.
        try await memory.profile.recordAnswers(ownerID: "shared-server-token", items: [("Seat?", "Aisle")])
        try await app.test(.POST, "api/workspace/memory/forget", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(MemoryForgetBody(about: "aisle"), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode(MemoryForgetView.self).result.indexRemoved, 1)
        })
    }

    private func postAutomation(_ body: AutomationBody, expect status: HTTPResponseStatus = .created) async throws -> AutomationView? {
        var view: AutomationView?
        try await app.test(.POST, "api/automations", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(body, as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, status, res.body.string)
            if res.status == .created { view = try res.content.decode(AutomationView.self) }
        })
        return view
    }

    func testAutomationRoutesValidateCreateRunSwitchAndDelete() async throws {
        let conversation = try await createConversation()
        try await app.test(.GET, "api/automations", afterResponse: { res async in
            XCTAssertEqual(res.status, .unauthorized)
        })
        _ = try await postAutomation(AutomationBody(prompt: "Refresh", when: "interval", intervalMinutes: 45), expect: .badRequest)
        _ = try await postAutomation(AutomationBody(prompt: "  "), expect: .badRequest)
        _ = try await postAutomation(AutomationBody(prompt: "Digest", when: "time", at: "8am"), expect: .badRequest)
        _ = try await postAutomation(AutomationBody(prompt: "File it", when: "gmail", query: "from:billing@example.com"), expect: .badRequest)
        _ = try await postAutomation(AutomationBody(prompt: "Check", workspace: "chat", chatID: UUID()), expect: .badRequest)

        let digestView = try await postAutomation(AutomationBody(name: "Morning digest", prompt: "Send the morning digest", when: "time", at: "08:00", days: "weekdays", workspace: "own", projectName: "Launch", timeZone: "Europe/Madrid"))
        let digest = try XCTUnwrap(digestView)
        XCTAssertEqual(digest.automation.schedule?.at?.label, "weekdays at 08:00")
        XCTAssertEqual(digest.automation.workspace, .own)
        XCTAssertEqual(digest.automation.projectName, "Launch")
        XCTAssertEqual(digest.automation.timeZone, "Europe/Madrid")
        XCTAssertEqual(digest.automation.origin, .panel)
        XCTAssertNil(digest.chat, "its own chat is made on the first run")

        let hookView = try await postAutomation(AutomationBody(name: "Deploy news", prompt: "Tell me how the deploy went", when: "webhook", workspace: "chat", chatID: conversation.id))
        let hook = try XCTUnwrap(hookView)
        let token = try XCTUnwrap(hook.automation.trigger?.token)
        XCTAssertEqual(hook.chat?.id, conversation.id)
        XCTAssertEqual(hook.chat?.own, false)

        try await app.test(.GET, "api/automations", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([AutomationView].self).count, 2)
        })
        try await app.test(.GET, "api/automations?chat=\(conversation.id.uuidString)", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([AutomationView].self).map(\.automation.id), [hook.automation.id])
        })

        // The webhook needs no login, only the secret address. Its run lands in the chat and the history.
        try await app.test(.POST, "api/hooks/\(String(repeating: "a", count: 64))", afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        try await app.test(.POST, "api/hooks/\(token)", beforeRequest: { req in
            req.headers.contentType = .json
            req.body = ByteBuffer(string: #"{"status":"ok"}"#)
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .accepted, res.body.string)
        })
        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)", beforeRequest: authorize, afterResponse: { res async throws in
            let stored = try res.content.decode(Conversation.self)
            let run = try XCTUnwrap(stored.messages.first { $0.role == .user })
            XCTAssertEqual(run.text, "Tell me how the deploy went")
            XCTAssertTrue(run.scheduled)
            XCTAssertTrue(run.trigger?.data.contains(#"{"status":"ok"}"#) ?? false)
        })
        try await app.test(.GET, "api/automations/\(hook.automation.id.uuidString)", beforeRequest: authorize, afterResponse: { res async throws in
            let view = try res.content.decode(AutomationView.self)
            XCTAssertEqual(view.automation.runs.first?.reason, .trigger)
            XCTAssertEqual(view.automation.runs.first?.chatID, conversation.id)
        })

        // Turned off, the webhook is refused; turned on, it works again.
        try await app.test(.POST, "api/automations/\(hook.automation.id.uuidString)/switch", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(AutomationSwitchBody(on: false), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            XCTAssertTrue(try res.content.decode(AutomationView.self).automation.isOff)
        })
        try await app.test(.POST, "api/hooks/\(token)", afterResponse: { res async in
            XCTAssertEqual(res.status, .locked)
        })

        // Changing it keeps the webhook address; a different "when" replaces it.
        try await app.test(.PATCH, "api/automations/\(hook.automation.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(AutomationBody(name: "Deploys", prompt: "Summarize the deploy"), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let view = try res.content.decode(AutomationView.self)
            XCTAssertEqual(view.automation.name, "Deploys")
            XCTAssertEqual(view.automation.trigger?.token, token)
            XCTAssertEqual(view.automation.trigger?.prompt, "Summarize the deploy")
            XCTAssertEqual(view.automation.runs.count, 1, "changing settings keeps the history")
        })
        try await app.test(.PATCH, "api/automations/\(digest.automation.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(AutomationBody(when: "manual"), as: .json)
        }, afterResponse: { res async throws in
            let view = try res.content.decode(AutomationView.self)
            XCTAssertNil(view.automation.schedule)
            XCTAssertEqual(view.automation.whenLabel, "only when you run it")
        })

        // Run now makes its own chat, which stays out of the chat list.
        try await app.test(.POST, "api/automations/\(digest.automation.id.uuidString)/run", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .accepted, res.body.string)
            let view = try res.content.decode(AutomationView.self)
            XCTAssertEqual(view.automation.runs.first?.reason, .manual)
            XCTAssertEqual(view.chat?.own, true)
            XCTAssertEqual(view.chat?.projectName, "Launch")
        })
        try await app.test(.GET, "api/conversations", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([ConversationSummary].self).map(\.id), [conversation.id])
        })

        // Cookie writes need the CSRF header; bearer-token writes do not.
        try await app.test(.DELETE, "api/automations/\(hook.automation.id.uuidString)", afterResponse: { res async in
            XCTAssertEqual(res.status, .unauthorized)
        })
        try await app.test(.DELETE, "api/automations/\(hook.automation.id.uuidString)", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .noContent)
        })
        try await app.test(.POST, "api/hooks/\(token)", afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        try await app.test(.GET, "api/automations/\(hook.automation.id.uuidString)", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
    }

    func testConversationVoiceUsesPersistentConversationOwnership() async throws {
        let conversation = try await createConversation()
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/transcribe", beforeRequest: { req in
            self.authorize(&req)
            req.headers.contentType = HTTPMediaType(type: "audio", subType: "webm")
            req.body = ByteBuffer(bytes: [1, 2, 3])
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .conflict, res.body.string)
        })
        try await app.test(.POST, "api/conversations/\(UUID().uuidString)/transcribe", beforeRequest: { req in
            self.authorize(&req)
            req.headers.contentType = HTTPMediaType(type: "audio", subType: "webm")
            req.body = ByteBuffer(bytes: [1, 2, 3])
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
    }

    func testMemberCannotReadAnotherUsersConversationAndWritesNeedCSRF() async throws {
        var cookie = ""
        var adminID: UUID?
        try await app.test(.POST, "api/auth/setup", beforeRequest: { req in
            try req.content.encode(SetupBody(setupToken: token, email: "owner@example.com", name: "Owner", password: "a long test password"), as: .json)
        }, afterResponse: { res async throws in
            cookie = try XCTUnwrap(res.headers.setCookie?[AuthConfig.cookieName]?.string)
        })
        try await app.test(.GET, "api/auth/me", beforeRequest: { req in
            req.headers.replaceOrAdd(name: .cookie, value: "\(AuthConfig.cookieName)=\(cookie)")
        }, afterResponse: { res async throws in
            adminID = try res.content.decode(MeResponse.self).user?.id
        })
        let owner = try XCTUnwrap(adminID?.uuidString)
        let store = try XCTUnwrap(app.storage[ServerContextKey.self]).conversations
        let conversation = try await store.create(ownerID: owner)
        let accounts = try XCTUnwrap(app.storage[ServerContextKey.self]).accounts
        let passwordHash = try await Passwords.hash("member test password")
        let created = try await accounts.createUser(email: "member@example.com", name: "Member", role: .member, passwordHash: passwordHash)
        let passwordVerified = await Passwords.verify("member test password", hash: passwordHash)
        XCTAssertTrue(passwordVerified)
        let persisted = await accounts.user(email: "member@example.com")
        XCTAssertEqual(persisted?.id, created.id)
        XCTAssertEqual(persisted?.passwordHash, passwordHash)
        let reloaded = await AccountStore(dataDir: directory).user(email: "member@example.com")
        XCTAssertEqual(reloaded?.passwordHash, passwordHash)
        var memberCookie = ""
        try await app.test(.POST, "api/auth/login", beforeRequest: { req in
            try req.content.encode(LoginBody(email: "member@example.com", password: "member test password"), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            memberCookie = try XCTUnwrap(res.headers.setCookie?[AuthConfig.cookieName]?.string)
        })
        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)", beforeRequest: { req in
            req.headers.replaceOrAdd(name: .cookie, value: "\(AuthConfig.cookieName)=\(memberCookie)")
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/messages", beforeRequest: { req in
            req.headers.replaceOrAdd(name: .cookie, value: "\(AuthConfig.cookieName)=\(cookie)")
            try req.content.encode(ConversationMessageBody(text: "Hello", language: nil), as: .json)
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .forbidden)
        })
        try await app.test(.GET, "api/conversations/\(conversation.id.uuidString)", beforeRequest: { req in
            req.headers.replaceOrAdd(name: .cookie, value: "\(AuthConfig.cookieName)=\(cookie)")
        }, afterResponse: { res async throws in
            XCTAssertTrue(try res.content.decode(Conversation.self).messages.isEmpty)
        })
    }

    func testProjectUploadDownloadAndOwnerIsolation() async throws {
        let conversation = try await createConversation()
        let id = conversation.id.uuidString
        try await app.test(.POST, "api/conversations/\(id)/project/uploads", beforeRequest: { req in
            self.authorize(&req)
            req.headers.replaceOrAdd(name: "X-AgentSam-Path", value: "assets%2Fsample.bin")
            req.headers.contentType = HTTPMediaType(type: "application", subType: "octet-stream")
            req.body = ByteBuffer(bytes: [0, 1, 2, 255])
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .created, res.body.string)
            XCTAssertEqual(try res.content.decode(UploadedProjectFile.self).path, "project:assets/sample.bin")
        })
        try await app.test(.POST, "api/conversations/\(id)/project/uploads", beforeRequest: { req in
            self.authorize(&req)
            req.headers.replaceOrAdd(name: "X-AgentSam-Path", value: "index.html")
            req.body = ByteBuffer(string: "<h1>Shared</h1>")
        }, afterResponse: { res async in XCTAssertEqual(res.status, .created, res.body.string) })
        try await app.test(.GET, "api/conversations/\(id)/project/files/assets%2Fsample.bin", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        try await app.test(.GET, "api/conversations/\(id)/project/files/index.html", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok)
            XCTAssertEqual(res.body.string, "<h1>Shared</h1>")
        })
        try await app.test(.GET, "api/conversations/\(id)/project/download/assets%2Fsample.bin", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok)
            XCTAssertEqual(Array(res.body.readableBytesView), [0, 1, 2, 255])
        })
        let sameProject = try await createConversation()
        try await app.test(.GET, "api/conversations/\(sameProject.id.uuidString)/project/files", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([String].self), ["assets/sample.bin", "index.html"])
        })
        let otherOwner = try await XCTUnwrap(app.storage[ServerContextKey.self]).conversations.create(ownerID: "another-owner", projectName: "Launch")
        try await app.test(.GET, "api/conversations/\(otherOwner.id.uuidString)/project/files", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
        try await app.test(.POST, "api/conversations/\(id)/project/uploads", beforeRequest: { req in
            self.authorize(&req)
            req.headers.replaceOrAdd(name: "X-AgentSam-Path", value: "..%2Fescape.txt")
            req.body = ByteBuffer(string: "no")
        }, afterResponse: { res async in XCTAssertEqual(res.status, .badRequest) })
    }

    func testApprovingAHelperProposalSavesItAndUndoPutsItBack() async throws {
        let conversation = try await createConversation()
        let access = try XCTUnwrap(app.storage[ServerContextKey.self]).access
        @Sendable func propose(_ raw: String) async -> AgentActionRequest {
            await access.actions.request(AgentActionRequest(ownerID: conversation.ownerID, conversationID: conversation.id, kind: .helperSave, title: "Save a role", detail: "Test", toolName: "helper_save", arguments: .object([("raw", .string(raw))])))
        }
        func decide(_ action: AgentActionRequest, approve: Bool) async throws -> AgentActionRequest? {
            var decided: AgentActionRequest?
            try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/actions/\(action.id.uuidString)", beforeRequest: { req in
                self.authorize(&req)
                try req.content.encode(ActionDecisionBody(approve: approve), as: .json)
            }, afterResponse: { res async throws in
                XCTAssertEqual(res.status, .ok, res.body.string)
                decided = try res.content.decode([AgentActionRequest].self).first { $0.id == action.id }
            })
            return decided
        }
        let denied = try await decide(await propose(#"{"function":"research","role":"Never cite anything at all.","reason":"test"}"#), approve: false)
        XCTAssertEqual(denied?.status, .denied)
        var saved = await HelperStore(root: directory).all(ownerID: conversation.ownerID)
        XCTAssertTrue(saved.isEmpty, "a denied proposal changes nothing")

        let approved = try await decide(await propose(#"{"function":"research","role":"Cite a primary source for every claim.","reason":"Reports lacked sources"}"#), approve: true)
        XCTAssertEqual(approved?.status, .completed)
        XCTAssertTrue(approved?.result?.contains("Saved researchAda version 1") == true, approved?.result ?? "")
        try await app.test(.GET, "api/helpers", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([SavedHelper].self).map(\.name), ["researchAda"])
        })
        let undone = try await decide(await propose(#"{"function":"research","reason":"Undo","undo":true}"#), approve: true)
        XCTAssertEqual(undone?.status, .completed)
        saved = await HelperStore(root: directory).all(ownerID: conversation.ownerID)
        XCTAssertTrue(saved.isEmpty)
        let audit = await access.audit.entries(ownerID: conversation.ownerID).map(\.action)
        XCTAssertTrue(audit.contains("helper.saved"))
        XCTAssertTrue(audit.contains("helper.undone"))
    }

    func testPendingActionsListsOpenRequestsAcrossChatsNewestFirst() async throws {
        let first = try await createConversation()
        let second = try await createConversation()
        let access = try XCTUnwrap(app.storage[ServerContextKey.self]).access
        // Saved dates keep whole seconds, so the older request is made clearly older.
        var olderRequest = AgentActionRequest(ownerID: first.ownerID, conversationID: first.id, kind: .fileDelete, title: "Delete a.txt?", detail: "Test", toolName: "chat_delete_file", arguments: .object([("path", .string("a.txt"))]), fileScope: .conversation)
        olderRequest.createdAt = Date().addingTimeInterval(-120)
        let older = await access.actions.request(olderRequest)
        let newer = await access.actions.request(AgentActionRequest(ownerID: second.ownerID, conversationID: second.id, kind: .fileDelete, title: "Delete b.txt?", detail: "Test", toolName: "chat_delete_file", arguments: .object([("path", .string("b.txt"))]), fileScope: .conversation))
        let denied = await access.actions.request(AgentActionRequest(ownerID: second.ownerID, conversationID: second.id, kind: .fileDelete, title: "Delete c.txt?", detail: "Test", toolName: "chat_delete_file", arguments: .object([("path", .string("c.txt"))]), fileScope: .conversation))
        _ = await access.actions.resolve(ownerID: second.ownerID, id: denied.id, approve: false)
        try await app.test(.GET, "api/actions/pending", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            XCTAssertEqual(try res.content.decode([AgentActionRequest].self).map(\.id), [newer.id, older.id])
        })
        try await app.test(.GET, "api/actions/pending", afterResponse: { res async in
            XCTAssertEqual(res.status, .unauthorized)
        })
    }

    func testFileDeletionApprovalExecutesOnlyOnce() async throws {
        let conversation = try await createConversation()
        let workspace = ChatWorkspaceStore(root: directory)
        _ = await workspace.write(conversationID: conversation.id, name: "remove.txt", content: "remove after approval")
        _ = await workspace.write(conversationID: conversation.id, name: "keep.txt", content: "keep after denial")
        let access = try XCTUnwrap(app.storage[ServerContextKey.self]).access
        let deletion = await access.actions.request(AgentActionRequest(ownerID: conversation.ownerID, conversationID: conversation.id, kind: .fileDelete, title: "Delete remove.txt?", detail: "Test", toolName: "chat_delete_file", arguments: .object([("path", .string("remove.txt"))]), fileScope: .conversation))
        let denied = await access.actions.request(AgentActionRequest(ownerID: conversation.ownerID, conversationID: conversation.id, kind: .fileDelete, title: "Delete keep.txt?", detail: "Test", toolName: "chat_delete_file", arguments: .object([("path", .string("keep.txt"))]), fileScope: .conversation))
        let before = await workspace.read(conversationID: conversation.id, name: "remove.txt")
        XCTAssertEqual(before, "remove after approval")
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/actions/\(deletion.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ActionDecisionBody(approve: true), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            XCTAssertEqual(try res.content.decode([AgentActionRequest].self).first(where: { $0.id == deletion.id })?.status, .completed)
        })
        let removed = await workspace.read(conversationID: conversation.id, name: "remove.txt")
        XCTAssertNil(removed)
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/actions/\(deletion.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ActionDecisionBody(approve: true), as: .json)
        }, afterResponse: { res async in XCTAssertEqual(res.status, .conflict) })
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/actions/\(denied.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ActionDecisionBody(approve: false), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([AgentActionRequest].self).first(where: { $0.id == denied.id })?.status, .denied)
        })
        let kept = await workspace.read(conversationID: conversation.id, name: "keep.txt")
        XCTAssertEqual(kept, "keep after denial")
    }

    func testConnectorApprovalIsSingleUseAndDoesNotCallDisabledProvider() async throws {
        let conversation = try await createConversation()
        let context = try XCTUnwrap(app.storage[ServerContextKey.self])
        var cloudflare = await context.connectors.config(for: .cloudflare)
        cloudflare.enabled = false
        await context.connectors.setConfig(cloudflare)
        let access = context.access
        let action = await access.actions.request(AgentActionRequest(ownerID: conversation.ownerID, conversationID: conversation.id, kind: .connectorWrite, title: "Approve Cloudflare write", detail: "Test", toolName: "cloudflare_dns_create", arguments: .object([("raw", .string("{}"))])))
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/actions/\(action.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ActionDecisionBody(approve: true), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let saved = try XCTUnwrap(try res.content.decode([AgentActionRequest].self).first(where: { $0.id == action.id }))
            XCTAssertEqual(saved.status, .failed)
            XCTAssertTrue(saved.result?.contains("disabled") == true)
        })
        try await app.test(.POST, "api/conversations/\(conversation.id.uuidString)/actions/\(action.id.uuidString)", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(ActionDecisionBody(approve: true), as: .json)
        }, afterResponse: { res async in XCTAssertEqual(res.status, .conflict) })
    }

    func testHostGrantRoutesAreAdminOnlyAndRevocable() async throws {
        let host = FileManager.default.temporaryDirectory.appendingPathComponent("agentsam-host-grant-\(UUID().uuidString)")
        hostDirectory = host
        try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true)
        var grant: HostFolderGrant?
        try await app.test(.POST, "api/access/host-grants", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(HostGrantBody(path: host.path, canWrite: false), as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .created, res.body.string)
            grant = try res.content.decode(HostFolderGrant.self)
        })
        let id = try XCTUnwrap(grant?.id)
        try await app.test(.GET, "api/access/host-grants", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(try res.content.decode([HostFolderGrant].self).map(\.id), [id])
        })
        let accounts = try XCTUnwrap(app.storage[ServerContextKey.self]).accounts
        let member = try await accounts.createUser(email: "member@example.com", name: "Member", role: .member, passwordHash: try await Passwords.hash("member test password"))
        let (_, memberToken) = try await accounts.createAPIToken(userID: member.id, name: "Member token")
        try await app.test(.GET, "api/access/host-grants", beforeRequest: { req in
            req.headers.bearerAuthorization = BearerAuthorization(token: memberToken)
        }, afterResponse: { res async in XCTAssertEqual(res.status, .forbidden) })
        try await app.test(.POST, "api/access/host-grants", beforeRequest: { req in
            req.headers.bearerAuthorization = BearerAuthorization(token: memberToken)
            try req.content.encode(HostGrantBody(path: host.path, canWrite: true), as: .json)
        }, afterResponse: { res async in XCTAssertEqual(res.status, .forbidden) })
        try await app.test(.POST, "api/access/host-grants", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(HostGrantBody(path: directory.path, canWrite: true), as: .json)
        }, afterResponse: { res async in XCTAssertEqual(res.status, .badRequest) })
        try await app.test(.DELETE, "api/access/host-grants/\(id.uuidString)", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok, res.body.string)
        })
    }

    func testStandingPermissionsAreAdminEditableAndOwnerScoped() async throws {
        try await app.test(.GET, "api/access/permissions", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let view = try res.content.decode(PermissionsView.self)
            XCTAssertTrue(view.canEdit)
            XCTAssertTrue(view.policy.rules.isEmpty)
            XCTAssertTrue(view.tools.contains("gmail_send"))
            XCTAssertFalse(view.workstation, "the workstation is off unless AGENTSAM_WORKSTATION=1")
            XCTAssertFalse(view.tools.contains("workstation_run"))
        })
        let policy = PermissionPolicy(rules: ["gmail_draft": PermissionRule(mode: .allow, maxPerDay: 5), "run_terminal": PermissionRule(mode: .allow)], approvalMinutes: 720)
        try await app.test(.PUT, "api/access/permissions", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(policy, as: .json)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let view = try res.content.decode(PermissionsView.self)
            XCTAssertEqual(view.policy.rules["gmail_draft"], PermissionRule(mode: .allow, maxPerDay: 5))
            XCTAssertNil(view.policy.rules["run_terminal"], "only write tools can have a rule")
            XCTAssertEqual(view.policy.approvalMinutes, 720)
        })
        let accounts = try XCTUnwrap(app.storage[ServerContextKey.self]).accounts
        let member = try await accounts.createUser(email: "member-perms@example.com", name: "Member", role: .member, passwordHash: try await Passwords.hash("member test password"))
        let (_, memberToken) = try await accounts.createAPIToken(userID: member.id, name: "Member token")
        try await app.test(.GET, "api/access/permissions", beforeRequest: { req in
            req.headers.bearerAuthorization = BearerAuthorization(token: memberToken)
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok)
            let view = try res.content.decode(PermissionsView.self)
            XCTAssertFalse(view.canEdit)
            XCTAssertTrue(view.policy.rules.isEmpty, "rules belong to the admin who set them")
        })
        try await app.test(.PUT, "api/access/permissions", beforeRequest: { req in
            req.headers.bearerAuthorization = BearerAuthorization(token: memberToken)
            try req.content.encode(policy, as: .json)
        }, afterResponse: { res async in XCTAssertEqual(res.status, .forbidden) })
    }

    func testMCPServersAndWorkstationAreAdminOnly() async throws {
        try await app.test(.GET, "api/mcp/servers", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            XCTAssertEqual(try res.content.decode([MCPServerView].self).count, 0)
        })
        try await app.test(.POST, "api/mcp/servers", beforeRequest: { req in
            self.authorize(&req)
            try req.content.encode(MCPServerAddBody(name: "x", url: "http://example.test/mcp", token: nil), as: .json)
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .badRequest, "plain HTTP to another machine is refused")
        })
        try await app.test(.GET, "api/mcp/catalog", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let catalog = try res.content.decode([MCPSuggestionView].self)
            XCTAssertEqual(catalog.count, MCPSuggestion.catalog.count)
            XCTAssertTrue(catalog.allSatisfy { !$0.added && $0.url.hasPrefix("https://") })
        })
        try await app.test(.GET, "api/access/workstation", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok)
            XCTAssertFalse(try res.content.decode(WorkstationView.self).enabled)
        })
        let accounts = try XCTUnwrap(app.storage[ServerContextKey.self]).accounts
        let member = try await accounts.createUser(email: "member-mcp@example.com", name: "Member", role: .member, passwordHash: try await Passwords.hash("member test password"))
        let (_, memberToken) = try await accounts.createAPIToken(userID: member.id, name: "Member token")
        for path in ["api/mcp/servers", "api/mcp/catalog", "api/access/workstation"] {
            try await app.test(.GET, path, beforeRequest: { req in
                req.headers.bearerAuthorization = BearerAuthorization(token: memberToken)
            }, afterResponse: { res async in XCTAssertEqual(res.status, .forbidden, path) })
        }
    }

    func testWorkspaceKnowledgeDiscoversRefreshesAndExportsDocuments() async throws {
        _ = try await createConversation()
        try await app.test(.GET, "api/workspace/knowledge", afterResponse: { res async in
            XCTAssertEqual(res.status, .unauthorized)
        })
        try await app.test(.GET, "api/workspace/knowledge", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            let knowledge = try res.content.decode(WorkspaceKnowledge.self)
            XCTAssertEqual(knowledge.status, .ready)
            XCTAssertEqual(knowledge.refreshCount, 1)
            XCTAssertEqual(knowledge.documents.map(\.id), WorkspaceKnowledgeDocumentID.allCases)
            XCTAssertTrue(knowledge.documents.first { $0.id == .projects }?.markdown.contains("Launch") == true)
            XCTAssertFalse(knowledge.promptSummary.contains(token))
        })
        try await app.test(.POST, "api/workspace/knowledge/refresh", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok, res.body.string)
            XCTAssertEqual(try res.content.decode(WorkspaceKnowledge.self).refreshCount, 2)
        })
        try await app.test(.GET, "api/workspace/knowledge/connections/export", beforeRequest: authorize, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok)
            XCTAssertEqual(res.headers.contentType?.description, "text/markdown; charset=utf-8")
            XCTAssertTrue(res.body.string.contains("# Workspace connections"))
            XCTAssertTrue(res.body.string.contains("Gmail"))
        })
        try await app.test(.GET, "api/workspace/knowledge/not-a-document/export", beforeRequest: authorize, afterResponse: { res async in
            XCTAssertEqual(res.status, .notFound)
        })
    }
}
