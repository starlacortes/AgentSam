import XCTest
@testable import AgentSamCore

final class SkillsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agentsam-skills-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let provider = ProviderConfig(id: "test", name: "Test", kind: .openAICompatible, baseURL: "http://localhost/v1", models: ["stub"], defaultModel: "stub")

    private func agent(_ name: String, role: AgentProfile.Role, prompt: String = "Do careful, focused work.") -> AgentProfile {
        AgentProfile(name: name, emoji: "•", title: "Specialist", role: role, systemPrompt: prompt, providerID: "test", model: "stub")
    }

    func testSlugKeepsLettersAndDigits() {
        XCTAssertEqual(Skill.slug("Weekly Ads Report"), "weekly-ads-report")
        XCTAssertEqual(Skill.slug("  Análisis de datos!! "), "analisis-de-datos")
        XCTAssertEqual(Skill.slug("***"), "")
    }

    func testBuiltInSkillsHaveUniqueIDsAndTeams() {
        XCTAssertEqual(Set(Skill.builtIns.map(\.id)).count, Skill.builtIns.count)
        XCTAssertEqual(Set(Skill.builtIns.map(\.teamID)).count, Skill.builtIns.count)
        XCTAssertFalse(Skill.builtIns.map(\.teamID).contains(ConversationEngine.soloTeamID))
    }

    func testMigrationConvertsCustomTeamsOnceAndSkipsStockSoloAndSkillTeams() async throws {
        let custom = Team(name: "Ad Ops", goal: "Watch ad spend.", agents: [agent("Ada", role: .coordinator), agent("Penny", role: .worker)])
        let starter = Team.starterTeam()
        let solo = Team(id: ConversationEngine.soloTeamID, name: "Ada (solo)", agents: [agent("Ada", role: .coordinator), agent("Ada", role: .worker)])
        let skillTeam = Team(id: Skill.builtIns[0].teamID, name: "Research", agents: [agent("Ada", role: .coordinator), agent("Scout", role: .worker)])
        let empty = Team(name: "Just Ada", agents: [agent("Ada", role: .coordinator)])

        let skills = SkillStore(root: directory)
        let created = await skills.migrate(teams: [custom, starter, solo, skillTeam, empty], skipping: [ConversationEngine.soloTeamID])
        XCTAssertEqual(created.map(\.id), ["ad-ops"])
        XCTAssertEqual(created.first?.teamID, custom.id)
        XCTAssertEqual(created.first?.origin, .migratedTeam)
        XCTAssertTrue(created.first?.whenToUse.contains("Watch ad spend.") == true)

        // Running again, or after a reload from disk, changes nothing.
        let again = await skills.migrate(teams: [custom, starter], skipping: [])
        XCTAssertTrue(again.isEmpty)
        let reloaded = SkillStore(root: directory)
        let ids = await reloaded.all(for: nil).map(\.id)
        XCTAssertEqual(ids, Skill.builtIns.map(\.id) + ["ad-ops"])
        let third = await reloaded.migrate(teams: [custom], skipping: [])
        XCTAssertTrue(third.isEmpty)
    }

    func testTeamsAreReadAgainOnlyAfterOneChanges() async throws {
        let store = MissionStore(root: directory)
        let skills = SkillStore(root: directory)
        await store.saveTeam(Team(name: "Ad Ops", agents: [agent("Ada", role: .coordinator), agent("Penny", role: .worker)]))
        await skills.migrateTeams(from: store)
        var ids = await skills.all(for: nil).map(\.id)
        XCTAssertTrue(ids.contains("ad-ops"))

        // A team file that appears without a save through the store is not looked for on every message.
        let quiet = Team(name: "Quiet", agents: [agent("Ada", role: .coordinator), agent("Q", role: .worker)])
        let file = directory.appendingPathComponent("teams/\(quiet.id.uuidString).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(quiet).write(to: file)
        await skills.migrateTeams(from: store)
        ids = await skills.all(for: nil).map(\.id)
        XCTAssertFalse(ids.contains("quiet"))

        // The next save through the store is noticed, and the other new team with it.
        await store.saveTeam(Team(name: "Sales", agents: [agent("Ada", role: .coordinator), agent("S", role: .worker)]))
        await skills.migrateTeams(from: store)
        ids = await skills.all(for: nil).map(\.id)
        XCTAssertTrue(ids.contains("sales"))
        XCTAssertTrue(ids.contains("quiet"))
    }

    func testEditedStarterTeamIsKeptAsItsOwnSkill() async {
        var edited = Team.starterTeam()
        edited.agents[1].systemPrompt = "Only use primary sources."
        let skills = SkillStore(root: directory)
        let created = await skills.migrate(teams: [edited], skipping: [])
        XCTAssertEqual(created.count, 1)
    }

    func testMigratedNameThatClashesWithABuiltInGetsASuffix() async {
        let team = Team(name: "Research", agents: [agent("Ada", role: .coordinator), agent("Scout", role: .worker)])
        let skills = SkillStore(root: directory)
        let created = await skills.migrate(teams: [team], skipping: [])
        XCTAssertEqual(created.map(\.id), ["research-2"])
    }

    func testSkillSaveValidatesAndRefusesBuiltIns() async {
        let skills = SkillStore(root: directory)
        func call(_ json: String) -> APIToolCall {
            APIToolCall(id: "1", function: .init(name: "skill_save", arguments: json))
        }
        let saved = await SkillTools.run(call: call(#"{"name":"Weekly ads report","when_to_use":"Weekly Google Ads summaries.","procedure":["Pull last week's campaigns","Summarize changes"],"specialists":["Plot","Judge","Nobody"]}"#), skills: skills, ownerID: "alice")
        XCTAssertTrue(saved.succeeded, saved.resultText)
        let skill = await skills.skill(id: "weekly-ads-report", for: "alice")
        XCTAssertEqual(skill?.specialists, ["Plot", "Judge"])
        XCTAssertEqual(skill?.origin, .ada)

        let onlyVerifier = await SkillTools.run(call: call(#"{"name":"Checks","when_to_use":"x","procedure":["a"],"specialists":["Judge"]}"#), skills: skills, ownerID: "alice")
        XCTAssertFalse(onlyVerifier.succeeded)
        let builtIn = await SkillTools.run(call: call(#"{"name":"Research","when_to_use":"x","procedure":["a"],"specialists":["Scout"]}"#), skills: skills, ownerID: "alice")
        XCTAssertFalse(builtIn.succeeded)
        let noSteps = await SkillTools.run(call: call(#"{"name":"Empty","when_to_use":"x","procedure":[],"specialists":["Scout"]}"#), skills: skills, ownerID: "alice")
        XCTAssertFalse(noSteps.succeeded)

        // A skill is procedure text: specialists are optional, and helpers follow its steps.
        let textOnly = await SkillTools.run(call: call(#"{"name":"Invoice check","when_to_use":"Checking supplier invoices.","procedure":["Match each line to the order","Flag differences"]}"#), skills: skills, ownerID: "alice")
        XCTAssertTrue(textOnly.succeeded, textOnly.resultText)
        let invoice = await skills.skill(id: "invoice-check", for: "alice")
        XCTAssertEqual(invoice?.specialists, [])
        let steps = invoice.map(SkillTeams.procedureBlock) ?? ""
        XCTAssertTrue(steps.contains("Match each line to the order"), steps)

        // Updating keeps the skill's team, so its mission history stays linked.
        let firstTeam = skill?.teamID
        _ = await SkillTools.run(call: call(#"{"name":"Weekly ads report","when_to_use":"Weekly summaries.","procedure":["One step"],"specialists":["Plot"],"enabled":false}"#), skills: skills, ownerID: "alice")
        let updated = await skills.skill(id: "weekly-ads-report", for: "alice")
        XCTAssertEqual(updated?.teamID, firstTeam)
        XCTAssertEqual(updated?.enabled, false)
        let enabledIDs = await skills.enabled(for: "alice").map(\.id)
        XCTAssertFalse(enabledIDs.contains("weekly-ads-report"))
    }

    func testSavedSkillsArePrivateUntilAnAdminSharesThem() async throws {
        let skills = SkillStore(root: directory)
        func call(_ json: String) -> APIToolCall {
            APIToolCall(id: "1", function: .init(name: "skill_save", arguments: json))
        }
        let saved = await SkillTools.run(call: call(#"{"name":"Invoice check","when_to_use":"Checking supplier invoices.","procedure":["Match each line to the order"]}"#), skills: skills, ownerID: "alice")
        XCTAssertTrue(saved.succeeded, saved.resultText)
        let aliceIDs = await skills.all(for: "alice").map(\.id)
        XCTAssertTrue(aliceIDs.contains("invoice-check"))
        let bobIDs = await skills.all(for: "bob").map(\.id)
        XCTAssertFalse(bobIDs.contains("invoice-check"), "Bob's Ada never sees Alice's skill")
        let bobLookup = await skills.skill(id: "invoice-check", for: "bob")
        XCTAssertNil(bobLookup)
        let noOwner = await SkillTools.run(call: call(#"{"name":"Loose","when_to_use":"x","procedure":["a"]}"#), skills: skills, ownerID: nil)
        XCTAssertFalse(noOwner.succeeded, "a skill always belongs to someone")

        // Bob can save a skill with the same name; each person keeps their own.
        _ = await SkillTools.run(call: call(#"{"name":"Invoice check","when_to_use":"Bob's invoices.","procedure":["Bob's step"]}"#), skills: skills, ownerID: "bob")
        let bobOwn = await skills.skill(id: "invoice-check", for: "bob")
        XCTAssertEqual(bobOwn?.whenToUse, "Bob's invoices.")
        let aliceOwn = await skills.skill(id: "invoice-check", for: "alice")
        XCTAssertEqual(aliceOwn?.whenToUse, "Checking supplier invoices.")

        // Sharing copies Alice's skill as a general one; her own stays, and others see the copy.
        let shared = try await skills.share(id: "invoice-check", from: "alice")
        XCTAssertTrue(shared.general)
        let carolSees = await SkillStore(root: directory).skill(id: "invoice-check", for: "carol")
        XCTAssertEqual(carolSees?.whenToUse, "Checking supplier invoices.")
        XCTAssertTrue(carolSees?.general == true)
        let bobStillOwn = await skills.skill(id: "invoice-check", for: "bob")
        XCTAssertEqual(bobStillOwn?.whenToUse, "Bob's invoices.", "a person's own skill wins over a general one")
        let aliceStillOwn = await skills.skill(id: "invoice-check", for: "alice")
        XCTAssertEqual(aliceStillOwn?.ownerID, "alice")
        let generalIDs = await skills.generalIDs()
        XCTAssertEqual(generalIDs, ["invoice-check"])
        do {
            _ = try await skills.share(id: "invoice-check", from: "carol")
            XCTFail("only one's own skills can be shared")
        } catch {}

        // Unsharing removes the copy, since Alice still has her own.
        try await skills.unshare(id: "invoice-check", to: "alice")
        let carolAfter = await skills.skill(id: "invoice-check", for: "carol")
        XCTAssertNil(carolAfter)
        do {
            try await skills.unshare(id: "research", to: "alice")
            XCTFail("built-ins stay shared")
        } catch {}
    }

    func testSkillsSavedBeforeSkillsWerePrivateStayGeneral() async throws {
        let legacy = """
        {"migratedTeamIDs":[],"skills":[{"createdAt":"2026-11-01T00:00:00Z","enabled":true,"id":"old-report","name":"Old report","origin":"ada","procedure":["One"],"specialists":[],"teamID":"5C111A00-0000-4000-8000-0000000000AA","updatedAt":"2026-11-01T00:00:00Z","whenToUse":"Old reports."}]}
        """
        try Data(legacy.utf8).write(to: directory.appendingPathComponent("skills.json"))
        let skills = SkillStore(root: directory)
        let anyone = await skills.skill(id: "old-report", for: "bob")
        XCTAssertTrue(anyone?.general == true)
        // An admin who stops sharing it takes it over, so it is not lost.
        try await skills.unshare(id: "old-report", to: "admin")
        let bobAfter = await skills.skill(id: "old-report", for: "bob")
        XCTAssertNil(bobAfter)
        let adminAfter = await skills.skill(id: "old-report", for: "admin")
        XCTAssertEqual(adminAfter?.ownerID, "admin")
    }

    func testUseSkillRunsTheSkillAsAHelperTaskWithoutAnyTeam() async throws {
        let store = MissionStore(root: directory)
        await store.saveProviders([provider])
        let keys = FileKeyRing(url: directory.appendingPathComponent("keys.json"))
        try keys.set("test-key", for: provider.keyAccount)
        let conversations = ConversationStore(root: directory)
        let memory = WorkspaceMemoryStore(root: directory)
        let research = try XCTUnwrap(Skill.builtIns.first { $0.id == "research" })
        actor Seen {
            var routing = ""
            var plan = ""
            func set(routing: String) { self.routing = routing }
            func set(plan: String) { self.plan = plan }
        }
        let seen = Seen()
        let engine = ConversationEngine(store: store, conversations: conversations, memory: memory, keyRing: keys, completion: { _, _, _, system, _, _ in
            if system.contains("Decide how to handle") {
                await seen.set(routing: system)
                return LLMReply(message: .assistant(#"{"action":"USE_SKILL","skillIDs":["research"],"rationale":"Looking into it"}"#), inputTokens: 0, outputTokens: 0, model: "stub")
            }
            if system.contains("planning a job that your specialists") { await seen.set(plan: system) }
            return LLMReply(message: .assistant("Here is what I found."), inputTokens: 0, outputTokens: 0, model: "stub")
        })
        let conversation = try await conversations.create(ownerID: "owner")
        _ = try await engine.send(conversationID: conversation.id, ownerID: "owner", text: "What's new in solid-state batteries?", launchedBy: "Owner", language: "en")
        var result = try await conversations.get(id: conversation.id, ownerID: "owner")
        for _ in 0..<150 where result?.messages.last?.status == .running {
            try await Task.sleep(nanoseconds: 20_000_000)
            result = try await conversations.get(id: conversation.id, ownerID: "owner")
        }
        let last = try XCTUnwrap(result?.messages.last)
        XCTAssertEqual(last.text, "Here is what I found.")
        XCTAssertEqual(last.missionIDs.count, 1)
        XCTAssertTrue(last.teamIDs.isEmpty)
        let routing = await seen.routing
        XCTAssertTrue(routing.contains("- research (Research): use when the user wants facts found"))
        XCTAssertFalse(routing.contains("SKILL: Research"))
        XCTAssertTrue(routing.contains("USE_SKILL"))
        XCTAssertFalse(routing.contains("PROPOSE_TEAM"))
        // The skill's steps guide the plan, and the run is a helper task, not a team mission.
        let plan = await seen.plan
        XCTAssertTrue(plan.contains(research.name))
        let loaded = await store.mission(id: last.missionIDs[0])
        let mission = try XCTUnwrap(loaded)
        XCTAssertEqual(mission.teamID, TaskTools.teamID)
        XCTAssertEqual(mission.teamName, research.name)
        XCTAssertEqual(mission.status, .completed)
        let stored = await store.team(id: research.teamID)
        XCTAssertNil(stored)
        await engine.shutdown()
    }
}
