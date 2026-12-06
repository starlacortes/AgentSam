import XCTest
@testable import AgentSamCore

/// Limits, the kill switch, the health probe, the dry-run statement, the journal and the
/// "done means checked" rule for machine work.
final class MachineSafetyTests: XCTestCase {
    private var directory: URL!
    private var savedHome: String?
    private let provider = ProviderConfig(id: "stub", name: "Stub", kind: .openAICompatible, baseURL: "https://example.invalid/v1", models: ["stub-pro"], defaultModel: "stub-pro")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("machine-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The journal lives in the machine account's home folder; keep it out of the real one.
        savedHome = getenv("HOME").map { String(cString: $0) }
        setenv("HOME", directory.path, 1)
    }

    override func tearDownWithError() throws {
        if let savedHome { setenv("HOME", savedHome, 1) } else { unsetenv("HOME") }
        try? FileManager.default.removeItem(at: directory)
    }

    private func machine(safety: MachineSafetyStore? = nil) -> Workstation {
        Workstation(config: WorkstationConfig(enabled: true, home: directory, name: "Testbox"), dataDir: directory.appendingPathComponent("data"), safety: safety)
    }

    // MARK: Pure logic

    func testLimitsAreCleanedAndBounded() {
        let limits = MachineLimits(allowedFolders: [" /srv/site/ ", "~/projects", "relative/dir", "/a/../b", "/srv/site", "", "/with'quote"], maxTimeoutSeconds: 9_000).normalized
        XCTAssertEqual(limits.allowedFolders, ["/srv/site", "~/projects"])
        XCTAssertEqual(limits.maxTimeoutSeconds, 600)
        XCTAssertEqual(MachineLimits(maxTimeoutSeconds: 1).normalized.maxTimeoutSeconds, 5)
        XCTAssertTrue(MachineLimits().isEmpty)
    }

    func testRiskTellsLooksFromChanges() {
        for look in ["ls -la", "cat /etc/os-release", "df -h", "systemctl status nginx", "pacman -Q linux", "git status", "git diff HEAD", "ps aux | grep nginx", "curl -s https://example.com/health", "find . -name '*.md'", "npm test", "swift test"] {
            XCTAssertEqual(MachineSafety.risk(of: look), .looksOnly, look)
        }
        for change in ["rm -rf build", "pacman -S --noconfirm htop", "systemctl restart nginx", "echo hi > file", "ls; rm x", "curl -X POST https://example.com", "curl -o out.bin https://example.com/x", "find . -delete", "git push origin main", "cat a | sh", "env FOO=1 rm x", "sort -o out in", ""] {
            XCTAssertEqual(MachineSafety.risk(of: change), .changes, change)
        }
    }

    func testDryRunNeedsBothSentences() {
        XCTAssertNil(MachineSafety.dryRun(from: ["what_changes": .string("Installs htop")]))
        XCTAssertNil(MachineSafety.dryRun(from: ["what_changes": .string("x"), "how_to_undo": .string("y")]))
        let found = MachineSafety.dryRun(from: ["what_changes": .string("Installs htop\nwith pacman"), "how_to_undo": .string("pacman -Rns htop")])
        XCTAssertEqual(found, MachineSafety.DryRun(change: "Installs htop with pacman", undo: "pacman -Rns htop"))
        let card = MachineSafety.cardDetail(base: "Base.", machine: "ada@host over SSH", directory: "~/site", dryRun: found, timeoutSeconds: 120)
        XCTAssertTrue(card.contains("What changes: Installs htop with pacman"))
        XCTAssertTrue(card.contains("Where: ada@host over SSH, in ~/site"))
        XCTAssertTrue(card.contains("How to undo: pacman -Rns htop"))
        XCTAssertTrue(card.contains("after 120 seconds"))
        XCTAssertTrue(MachineSafety.cardDetail(base: "Base.", machine: "m", directory: nil, dryRun: nil, timeoutSeconds: nil).contains("only looks"))
    }

    func testFolderLimitsCheckTheFolderAndThePathsInACommand() {
        let limits = MachineLimits(allowedFolders: ["/srv/site", "~/projects"])
        let home = "/home/ada"
        func check(_ command: String, _ directory: String? = nil) -> String? { MachineSafety.folderViolation(directory: directory, command: command, limits: limits, home: home) }
        XCTAssertNil(check("ls /srv/site/css"))
        XCTAssertNil(check("cat ~/projects/a.txt"))
        XCTAssertNil(check("ls /etc /usr/bin /tmp/x"))
        XCTAssertNil(check("curl -s https://example.com/a/b"), "a web address is not a path")
        XCTAssertNil(check("ls", "/srv/site"))
        XCTAssertNil(check("ls", "projects"), "a relative folder is under the home folder")
        XCTAssertNotNil(check("ls /home/other"))
        XCTAssertNotNil(check("cat ~/.ssh/id_ed25519"))
        XCTAssertNotNil(check("cp /srv/site/a ../b"))
        XCTAssertNotNil(check("ls /srv/site/../secret"))
        XCTAssertNotNil(check("ls", "/root"))
        XCTAssertNil(MachineSafety.folderViolation(directory: "/anywhere", command: "ls /home/other", limits: MachineLimits(), home: home), "no folders set means no folder limit")
        XCTAssertEqual(MachineSafety.startFolder(requested: nil, limits: limits), "/srv/site")
        XCTAssertEqual(MachineSafety.startFolder(requested: "/x", limits: limits), "/x")
    }

    func testProbeOutputIsReadAndFailuresAreInPlainWords() {
        let raw = """
        Exit code 0. Output:
        __ADA_PROBE ok
        __home /home/ada
        __os Arch Linux
        __disk 20480 31
        __mem 16000 9000
        __tool git
        __tool node
        __sudo yes
        __agent 1
        """
        let health = MachineHealth.parse(raw)
        XCTAssertTrue(health.reachable)
        XCTAssertEqual(health.home, "/home/ada")
        XCTAssertEqual(health.os, "Arch Linux")
        XCTAssertEqual(health.diskFreeMB, 20480)
        XCTAssertEqual(health.diskUsedPercent, 31)
        XCTAssertEqual(health.memoryTotalMB, 16000)
        XCTAssertEqual(health.tools, ["git", "node"])
        XCTAssertTrue(health.sudoWithoutPassword)
        XCTAssertEqual(health.browserAgentVersion, "1")
        XCTAssertTrue(health.warnings.contains { $0.contains("older") }, "an old browser agent is reported")
        let full = MachineHealth.parse("__ADA_PROBE ok\n__disk 120 99\n")
        XCTAssertTrue(full.warnings.contains { $0.contains("almost full") })
        let down = MachineHealth.unreachable("ssh: connect to host x port 22: Connection timed out", machine: "Kokofast")
        XCTAssertFalse(down.reachable)
        XCTAssertTrue(down.problem?.contains("did not answer in time") == true, down.problem ?? "")
        XCTAssertTrue(down.problem?.contains("Nothing was run") == true)
        XCTAssertTrue(MachineHealth.unreachable("Permission denied (publickey)", machine: "m").problem?.contains("refused Ada's key") == true)
        XCTAssertFalse(MachineHealth.parse("garbage").reachable)
    }

    func testCapabilityCardNamesTheMachineAndWhoMayUseIt() {
        let health = MachineHealth(reachable: true, checkedAt: Date(), os: "Arch Linux", diskFreeMB: 5000, diskUsedPercent: 40, memoryTotalMB: 16384, tools: ["git", "node"], sudoWithoutPassword: true, browserAgentVersion: MachineHealth.expectedBrowserAgentVersion)
        let card = MachineCard.lines(name: "Kokofast", address: "ada@84.0.0.1", health: health, limits: MachineLimits(allowedFolders: ["~/work"], maxTimeoutSeconds: 90), who: "admins").joined(separator: "\n")
        for part in ["Kokofast", "ada@84.0.0.1", "Arch Linux", "16 GB", "git, node", "sudo without a password: yes", "installed and current", "admins", "~/work", "90 seconds", "5000 MB free"] {
            XCTAssertTrue(card.contains(part), part)
        }
        XCTAssertFalse(MachineCard.lines(name: "K", address: "a", health: health, limits: MachineLimits(), who: "admins", live: false).joined().contains("MB free"), "the card in Ada's notes has no live numbers")
        XCTAssertTrue(MachineCard.lines(name: nil, address: "ada@h", health: nil, limits: MachineLimits(), who: "admins").joined().contains("Not checked yet"))
    }

    func testJournalLineIsOneLineWithTheFieldsInOrder() {
        let line = MachineSafety.journalLine(date: Date(timeIntervalSince1970: 0), person: "star", tool: "workstation_run", succeeded: true, change: "Installs htop | with pacman", command: "pacman -S htop\nsudo true")
        XCTAssertFalse(line.contains("\n"))
        let fields = line.components(separatedBy: " | ")
        XCTAssertEqual(fields.count, 6, line)
        XCTAssertEqual(fields[0], "1970-01-01T00:00:00Z")
        XCTAssertEqual(Array(fields[1...3]), ["star", "run", "ok"])
        XCTAssertTrue(fields[4].contains("Installs htop ¦ with pacman"))
    }

    func testEvidenceAsksOnceForACheckAndAChecklessJobCannotBeClean() {
        var evidence = MachineEvidence()
        XCTAssertFalse(evidence.shouldNudge)
        evidence.recordChange("workstation: pacman -S htop")
        XCTAssertTrue(evidence.shouldNudge)
        XCTAssertTrue(evidence.nudgeText(language: "en").contains("pacman -S htop"))
        XCTAssertTrue(evidence.nudgeText(language: "es").contains("Comprueba"))
        evidence.markNudged()
        XCTAssertFalse(evidence.shouldNudge, "one nudge per reply")
        XCTAssertEqual(MachineEvidence.uncheckedChanges(inReport: "Done.\n\n" + (evidence.reportLine ?? "")), ["workstation: pacman -S htop"])
        evidence.recordCheck()
        XCTAssertFalse(evidence.hasUnchecked)
        XCTAssertNil(evidence.reportLine)
        XCTAssertEqual(evidence.checks, 1)

        XCTAssertEqual(MachineEvidence.adjusted(.clean, unchecked: ["x"]), .unverified)
        XCTAssertEqual(MachineEvidence.adjusted(nil, unchecked: ["x"]), .unverified)
        XCTAssertEqual(MachineEvidence.adjusted(.failed, unchecked: ["x"]), .failed)
        XCTAssertEqual(MachineEvidence.adjusted(.clean, unchecked: []), .clean)
        var parent = MachineEvidence()
        parent.absorb(evidence)
        var child = MachineEvidence()
        child.recordChange("browser: typed")
        parent.absorb(child)
        XCTAssertEqual(parent.unchecked, ["browser: typed"])
        XCTAssertTrue(TaskTools.judgeTask(objective: "o", reports: [], files: [], unchecked: ["browser: typed"]).contains("NOBODY CHECKED"))
    }

    // MARK: Store

    func testTheKillSwitchPauseAndLimitsSurviveARestart() async {
        let store = MachineSafetyStore(root: directory)
        var reason = await store.stopReason(machine: "ada@host")
        XCTAssertNil(reason)
        await store.setKilled(true, by: "star")
        await store.setPaused(true, machine: "adau0123456789ab@host")
        await store.setLimits(MachineLimits(allowedFolders: ["/srv/site"], maxTimeoutSeconds: 60), machine: MachineSafetyStore.allMachines)
        await store.setLimits(MachineLimits(maxTimeoutSeconds: 30), machine: "ada@host")

        let again = MachineSafetyStore(root: directory)
        reason = await again.stopReason(machine: "ada@host")
        XCTAssertTrue(reason?.contains("switched off") == true && reason?.contains("star") == true, reason ?? "")
        await again.setKilled(false, by: nil)
        let reasonAfter = await again.stopReason(machine: "ada@host")
        XCTAssertNil(reasonAfter)
        let paused = await again.stopReason(machine: "adau0123456789ab@host")
        XCTAssertTrue(paused?.contains("paused") == true)
        let own = await again.limits(for: "ada@host")
        let fallback = await again.limits(for: "other@host")
        XCTAssertEqual(own.maxTimeoutSeconds, 30)
        XCTAssertEqual(fallback.allowedFolders, ["/srv/site"], "the * entry covers machines without limits of their own")
        await again.setLimits(MachineLimits(), machine: "ada@host")
        let cleared = await again.limits(for: "ada@host")
        XCTAssertEqual(cleared, fallback)
    }

    // MARK: On a machine (the server's own, with a stand-in for ssh)

    func testTheKillSwitchRefusesCommandsAndJobsAndNothingRuns() async throws {
        #if os(Linux) || os(macOS)
        let store = MachineSafetyStore(root: directory)
        let ws = machine(safety: store)
        let before = await ws.run(command: "echo works", directory: nil, timeout: 10)
        XCTAssertTrue(before.succeeded, before.resultText)
        await store.setKilled(true, by: "star")
        let blocked = await ws.run(command: "touch should-not-exist", directory: nil, timeout: 10)
        XCTAssertFalse(blocked.succeeded)
        XCTAssertTrue(blocked.resultText.contains("switched off"), blocked.resultText)
        let job = await ws.startJob(command: "touch also-not", directory: nil, label: "x")
        XCTAssertFalse(job.succeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("should-not-exist").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("also-not").path))
        let stop = await ws.stopReason()
        XCTAssertNotNil(stop)
        await store.setKilled(false, by: nil)
        let after = await ws.run(command: "echo back", directory: nil, timeout: 10)
        XCTAssertTrue(after.succeeded, after.resultText)
        #endif
    }

    func testKillingStopsRunningJobs() async throws {
        #if os(Linux) || os(macOS)
        let ws = machine(safety: MachineSafetyStore(root: directory))
        _ = await ws.startJob(command: "sleep 60", directory: nil, label: "sleeper")
        let stopped = await ws.stopAllJobs()
        XCTAssertEqual(stopped, 1)
        let jobs = await ws.listJobs()
        XCTAssertEqual(jobs.first?.state, .stopped)
        #endif
    }

    func testFolderAndTimeLimitsApplyToRuns() async throws {
        #if os(Linux) || os(macOS)
        let work = directory.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let store = MachineSafetyStore(root: directory)
        let ws = machine(safety: store)
        await store.setLimits(MachineLimits(allowedFolders: [work.path], maxTimeoutSeconds: 5), machine: await ws.limitsKey)
        let inside = await ws.run(command: "pwd", directory: nil, timeout: 10)
        XCTAssertTrue(inside.succeeded, inside.resultText)
        XCTAssertTrue(inside.resultText.contains("/work"), "with folder limits, a command starts in the first allowed folder: \(inside.resultText)")
        let outside = await ws.run(command: "ls /home/someone", directory: nil, timeout: 10)
        XCTAssertFalse(outside.succeeded)
        XCTAssertTrue(outside.resultText.contains("outside the folders"), outside.resultText)
        let elsewhere = await ws.run(command: "pwd", directory: "/", timeout: 10)
        XCTAssertFalse(elsewhere.succeeded)
        let slow = await ws.run(command: "sleep 30", directory: nil, timeout: 600)
        XCTAssertTrue(slow.resultText.contains("still running after 5s"), "the longest command time caps the request: \(slow.resultText)")
        #endif
    }

    func testStatusShowsTheCardTheProbeAndTheJournal() async throws {
        #if os(Linux) || os(macOS)
        let ws = machine()
        await ws.appendJournal(MachineSafety.journalLine(person: "star", tool: "workstation_run", succeeded: true, change: "Installed htop", command: "pacman -S htop"))
        let lines = await ws.journalTail()
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].contains("Installed htop"), lines.joined())
        let status = await ws.status()
        XCTAssertTrue(status.succeeded, status.resultText)
        XCTAssertTrue(status.resultText.contains("== capability card"), status.resultText)
        XCTAssertTrue(status.resultText.contains("Testbox"))
        XCTAssertTrue(status.resultText.contains("Task journal"), status.resultText)
        XCTAssertTrue(status.resultText.contains("Installed htop"))
        let health = await ws.cachedHealth
        XCTAssertEqual(health?.reachable, true)
        XCTAssertEqual(health?.home, directory.path)
        #endif
    }

    func testAnUnreachableMachineIsAPlainMessageAndIsNotProbedAgainAtOnce() async throws {
        #if os(Linux) || os(macOS)
        let fake = directory.appendingPathComponent("fake-ssh")
        let counter = directory.appendingPathComponent("tries")
        let script = "#!/bin/sh\necho x >> \(Workstation.quoted(counter.path))\necho 'ssh: connect to host kokofast port 22: Connection timed out' >&2\nexit 255\n"
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let data = directory.appendingPathComponent("data")
        let keys = data.appendingPathComponent("workstation/ssh")
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try "fake".write(to: keys.appendingPathComponent("id_ed25519"), atomically: true, encoding: .utf8)
        try "ssh-ed25519 AAAA ada@agentsam".write(to: keys.appendingPathComponent("id_ed25519.pub"), atomically: true, encoding: .utf8)
        let ws = Workstation(config: WorkstationConfig(enabled: true, home: directory, ssh: SSHTarget(destination: "ada@kokofast.example.com", binary: fake.path), name: "Kokofast"), dataDir: data)
        let first = await ws.run(command: "touch x", directory: nil, timeout: 10)
        XCTAssertFalse(first.succeeded)
        XCTAssertTrue(first.resultText.contains("cannot reach Kokofast"), first.resultText)
        XCTAssertTrue(first.resultText.contains("did not answer in time"), first.resultText)
        XCTAssertTrue(first.resultText.contains("Nothing was run"))
        let second = await ws.startJob(command: "touch y", directory: nil, label: "y")
        XCTAssertFalse(second.succeeded)
        let tries = try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
        XCTAssertEqual(tries, 1, "a failed check is remembered for a while, so the machine's ssh server is not hammered")
        #endif
    }

    // MARK: The tools

    func testReviewAsksForTheStatementOnlyForChangesAndCardsShowIt() async throws {
        #if os(Linux) || os(macOS)
        let ws = machine()
        func call(_ arguments: String, name: String = "workstation_run") -> APIToolCall { APIToolCall(id: "c", function: .init(name: name, arguments: arguments)) }
        let look = await WorkstationTools.review(call: call(#"{"command":"ls -la"}"#), workstation: ws)
        XCTAssertNil(look, "a command that only looks needs no statement")
        let bare = await WorkstationTools.review(call: call(#"{"command":"rm -rf build"}"#), workstation: ws)
        XCTAssertEqual(bare?.succeeded, false)
        XCTAssertTrue(bare?.resultText.contains("what_changes") == true)
        let stated = call(#"{"command":"rm -rf build","what_changes":"Deletes the build folder","how_to_undo":"Run the build again"}"#)
        let ok = await WorkstationTools.review(call: stated, workstation: ws)
        XCTAssertNil(ok)
        let detail = WorkstationTools.cardDetail(call: stated, machine: "Kokofast")
        XCTAssertTrue(detail.contains("What changes: Deletes the build folder"), detail)
        XCTAssertTrue(detail.contains("Where: Kokofast"))
        XCTAssertTrue(detail.contains("How to undo: Run the build again"))
        for tool in WorkstationTools.definitions where WorkstationTools.approvalNames.contains(tool.function.name) {
            let text = String(data: try JSONEncoder().encode(tool), encoding: .utf8) ?? ""
            XCTAssertTrue(text.contains("what_changes") && text.contains("how_to_undo"), tool.function.name)
        }
        #endif
    }

    func testARunThatChangesTheMachineIsJournaledAndToldToBeChecked() async throws {
        #if os(Linux) || os(macOS)
        let ws = machine()
        let result = await WorkstationTools.execute(toolName: "workstation_run", rawArguments: #"{"command":"touch made.txt","what_changes":"Creates made.txt","how_to_undo":"rm made.txt"}"#, workstation: ws, by: "star")
        XCTAssertTrue(result.succeeded, result.resultText)
        XCTAssertTrue(result.resultText.contains("Not checked yet"))
        let lines = await ws.journalTail()
        XCTAssertEqual(lines.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(lines[0].contains("| star | run | ok | Creates made.txt | touch made.txt"), lines[0])
        let look = await WorkstationTools.execute(toolName: "workstation_run", rawArguments: #"{"command":"ls"}"#, workstation: ws)
        XCTAssertFalse(look.resultText.contains("Not checked yet"))
        let after = await ws.journalTail()
        XCTAssertEqual(after.count, 1, "a look is not a change and leaves no entry")
        #endif
    }

    // MARK: Ada's tool loop

    private func call(_ name: String, _ arguments: String) -> APIToolCall { APIToolCall(id: UUID().uuidString, function: .init(name: name, arguments: arguments)) }
    private func reply(_ text: String) -> LLMReply { LLMReply(message: .assistant(text), inputTokens: 0, outputTokens: 0, model: "stub") }
    private func calling(_ calls: [APIToolCall]) -> LLMReply {
        LLMReply(message: APIMessage(role: "assistant", content: nil, tool_calls: calls), inputTokens: 0, outputTokens: 0, model: "stub")
    }

    private actor Rounds {
        var count = 0
        var nudged = false
        func next() -> Int { count += 1; return count }
        func sawNudge() { nudged = true }
    }

    private func makeEngine(workstation: Workstation, completion: @escaping ConversationEngine.Completion) async throws -> (ConversationEngine, ConversationStore, ConversationAccess) {
        let store = MissionStore(root: directory)
        await store.saveProviders([provider])
        let keys = FileKeyRing(url: directory.appendingPathComponent("keys.json"))
        try keys.set("test-key", for: provider.keyAccount)
        let conversations = ConversationStore(root: directory)
        let access = ConversationAccess(root: directory, workstation: workstation, workstationOwner: { _ in true })
        let engine = ConversationEngine(store: store, conversations: conversations, memory: WorkspaceMemoryStore(root: directory), keyRing: keys, access: access, completion: completion)
        return (engine, conversations, access)
    }

    private func finished(_ conversations: ConversationStore, id: UUID) async throws -> Conversation {
        for _ in 0..<300 {
            if let conversation = try await conversations.get(id: id, ownerID: "owner"), conversation.messages.last?.status != .running { return conversation }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Conversation did not finish")
        return try await conversations.get(id: id, ownerID: "owner")!
    }

    func testAdaIsAskedToCheckBeforeSayingDoneAndMayNotSkipTheStatement() async throws {
        #if os(Linux) || os(macOS)
        let rounds = Rounds()
        let ws = machine()
        let (engine, conversations, access) = try await makeEngine(workstation: ws) { [self] _, _, _, system, messages, _ in
            if system.contains("Summarize only durable") || system.contains("coverage index") { return reply("{}") }
            switch await rounds.next() {
            case 1:
                // A change without its statement is refused before any card or run.
                return calling([call("workstation_run", #"{"command":"touch made.txt"}"#)])
            case 2:
                XCTAssertTrue(messages.last?.content?.contains("what_changes") == true, messages.last?.content ?? "")
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("made.txt").path))
                return calling([call("workstation_run", #"{"command":"touch made.txt","what_changes":"Creates made.txt","how_to_undo":"rm made.txt"}"#)])
            case 3:
                XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("made.txt").path))
                return reply("Done, the file is there.")
            case 4:
                // The first answer was held back: Ada is asked to check what she changed.
                await rounds.sawNudge()
                XCTAssertTrue(messages.last?.content?.contains("have not checked") == true, messages.last?.content ?? "")
                return calling([call("workstation_status", "{}")])
            default:
                return reply("Verified: made.txt is there.")
            }
        }
        await access.permissions.save(ownerID: "owner", policy: PermissionPolicy(rules: ["workstation_run": PermissionRule(mode: .allow)]))
        let conversation = try await conversations.create(ownerID: "owner")
        _ = try await engine.send(conversationID: conversation.id, ownerID: "owner", text: "Create made.txt on your workstation", launchedBy: "Owner", language: "en")
        let result = try await finished(conversations, id: conversation.id)
        XCTAssertEqual(result.messages.last?.text, "Verified: made.txt is there.")
        let nudged = await rounds.nudged
        XCTAssertTrue(nudged)
        let lines = await ws.journalTail()
        XCTAssertEqual(lines.count, 1, "the change is in the machine's journal")
        await engine.shutdown()
        #endif
    }

    func testAnApprovalCardShowsTheDryRunAndNothingRunsUntilApproved() async throws {
        #if os(Linux) || os(macOS)
        let rounds = Rounds()
        let ws = machine()
        let (engine, conversations, access) = try await makeEngine(workstation: ws) { [self] _, _, _, system, messages, _ in
            if system.contains("Summarize only durable") || system.contains("coverage index") { return reply("{}") }
            if await rounds.next() == 1 {
                return calling([call("workstation_run", #"{"command":"touch made.txt","what_changes":"Creates made.txt","how_to_undo":"rm made.txt"}"#)])
            }
            return reply("Waiting for your approval.")
        }
        let conversation = try await conversations.create(ownerID: "owner")
        _ = try await engine.send(conversationID: conversation.id, ownerID: "owner", text: "Create made.txt on your workstation", launchedBy: "Owner", language: "en")
        _ = try await finished(conversations, id: conversation.id)
        let pending = await access.actions.pending(ownerID: "owner")
        let card = try XCTUnwrap(pending.first)
        XCTAssertTrue(card.detail.contains("What changes: Creates made.txt"), card.detail)
        XCTAssertTrue(card.detail.contains("How to undo: rm made.txt"), card.detail)
        XCTAssertTrue(card.detail.contains("Where: Testbox"), card.detail)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("made.txt").path))
        await engine.shutdown()
        #endif
    }
}
