import Foundation

#if canImport(Darwin) && !os(iOS) || canImport(Glibc)
/// The machine-safety half of `Workstation`: limits and the kill switch, the health probe that runs
/// before work is planned, the capability card, and the task journal kept on the machine itself.
extension Workstation {
    /// How the safety store knows this machine: its SSH destination, or `local`.
    public var limitsKey: String { config.ssh?.destination ?? "local" }

    public var cachedHealth: MachineHealth? { healthCache }

    /// The shared safety store, for the server's routes.
    public func safetyStore() async -> MachineSafetyStore? { safety }

    public func currentLimits() async -> MachineLimits {
        guard let safety else { return MachineLimits() }
        return await safety.limits(for: limitsKey)
    }

    /// A plain sentence when the kill switch or a pause forbids using this machine; nil when it may be used.
    public func stopReason() async -> String? {
        guard let safety else { return nil }
        return await safety.stopReason(machine: limitsKey)
    }

    /// Checks that run before a command or a job: the kill switch, a probe of the machine, then the folder limits.
    /// A refusal is a plain message for Ada to pass on; nothing has run.
    func preflight(command: String, directory: String?, limits: MachineLimits, checkFolders: Bool) async -> ToolOutcome? {
        if let stop = await stopReason() { return .failure(stop) }
        let found = await probe()
        if !found.reachable { return .failure(found.problem ?? "Ada cannot reach \(location) right now. Nothing was run.") }
        if checkFolders {
            let home = found.home ?? config.home.path
            if let violation = MachineSafety.folderViolation(directory: directory, command: command, limits: limits, home: home) { return .failure(violation) }
        }
        return nil
    }

    /// The checks before a command or a job on this machine, for the engine to run before an approval card is made.
    public func refusal(command: String, directory: String?) async -> ToolOutcome? {
        await preflight(command: command, directory: directory, limits: await currentLimits(), checkFolders: true)
    }

    // MARK: Health probe

    static let probeFreshSeconds: TimeInterval = 60
    /// A failed probe is kept longer: the workstation's SSH server may block a client after a few failed logins.
    static let probeFailedSeconds: TimeInterval = 90

    /// SSH reachable, disk, memory, tools and the browser agent's version. A recent answer is reused.
    public func probe(force: Bool = false) async -> MachineHealth {
        if !force, let cached = healthCache, Date().timeIntervalSince(cached.checkedAt) < (cached.reachable ? Self.probeFreshSeconds : Self.probeFailedSeconds) {
            return cached
        }
        let outcome = await execute(script: MachineHealth.probeScript, directory: nil, timeout: 25)
        let result = outcome.resultText.contains("__ADA_PROBE ok")
            ? MachineHealth.parse(outcome.resultText)
            : MachineHealth.unreachable(outcome.resultText, machine: config.name ?? location)
        healthCache = result
        return result
    }

    func health(force: Bool = false) async -> MachineHealth { await probe(force: force) }

    /// The capability card, the warnings and the journal's end: what `workstation_status` adds to the system snapshot.
    func statusNotes() async -> String {
        let found = await probe()
        var parts: [String] = []
        let limits = await currentLimits()
        parts.append("== capability card\n" + MachineCard.lines(name: config.name, address: config.ssh?.destination ?? "this server", health: found, limits: limits, who: config.privateUser ? "one person (their own account)" : "admins").joined(separator: "\n"))
        if !found.warnings.isEmpty { parts.append("== warnings\n" + found.warnings.joined(separator: "\n")) }
        let lines = await journalTail()
        if !lines.isEmpty { parts.append("== " + MachineSafety.journalReport(lines, machine: config.name ?? location)) }
        return parts.joined(separator: "\n")
    }

    // MARK: Task journal

    static let journalFile = "\"$HOME/.ada/journal.log\""

    /// Adds one line to the journal on the machine (`~/.ada/journal.log`), trimmed to the newest 500 lines past 1,000.
    /// A journal that cannot be written never blocks the work.
    public func appendJournal(_ line: String) async {
        guard config.enabled else { return }
        let script = """
        mkdir -p "$HOME/.ada" && printf '%s\\n' \(Self.quoted(line)) >> \(Self.journalFile)
        n=$(wc -l < \(Self.journalFile) 2>/dev/null || echo 0)
        if [ "$n" -gt 1000 ]; then tail -n 500 \(Self.journalFile) > "$HOME/.ada/journal.tmp" && mv "$HOME/.ada/journal.tmp" \(Self.journalFile); fi
        true
        """
        _ = await execute(script: script, directory: nil, timeout: 20)
    }

    /// The newest journal lines, oldest first; empty when there is no journal or the machine cannot be reached.
    public func journalTail(limit: Int = 12) async -> [String] {
        guard config.enabled else { return [] }
        let outcome = await execute(script: "tail -n \(max(1, min(limit, 50))) \(Self.journalFile) 2>/dev/null; true", directory: nil, timeout: 20)
        guard outcome.succeeded, let range = outcome.resultText.range(of: "Output:\n") else { return [] }
        return outcome.resultText[range.upperBound...].split(whereSeparator: \.isNewline).map(String.init).filter { $0 != "(no output)" && !$0.isEmpty }
    }
}
#endif
