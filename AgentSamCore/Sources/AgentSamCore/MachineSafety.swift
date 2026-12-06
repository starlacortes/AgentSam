import Foundation

// Safer machine use: limits, a kill switch, a dry-run statement for risky commands, a health
// probe's result, the task journal's line format, and a record of what Ada changed but has not
// checked yet. Everything here is plain logic and storage; `WorkstationSafety.swift` runs it on a
// machine and `ConversationEngine` wires it into Ada's tool loop.

/// What one machine (one account on it) may be used for. Empty means no limit of that kind.
public struct MachineLimits: Codable, Sendable, Equatable {
    /// Folders commands may work in: absolute (`/srv/site`) or under the home folder (`~/projects`).
    public var allowedFolders: [String]
    /// The longest a foreground command may run, in seconds (5 to 600).
    public var maxTimeoutSeconds: Int?

    public init(allowedFolders: [String] = [], maxTimeoutSeconds: Int? = nil) {
        self.allowedFolders = allowedFolders
        self.maxTimeoutSeconds = maxTimeoutSeconds
    }

    public var isEmpty: Bool { allowedFolders.isEmpty && maxTimeoutSeconds == nil }

    /// Trimmed, deduplicated and within bounds: what is safe to store and show.
    public var normalized: MachineLimits {
        var folders: [String] = []
        for raw in allowedFolders {
            var folder = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while folder.count > 1 && folder.hasSuffix("/") { folder.removeLast() }
            guard folder.hasPrefix("/") || folder.hasPrefix("~/"), folder.count <= 300,
                  !folder.contains(".."), !folder.contains("\n"), !folder.contains("'"), !folder.contains("\""),
                  !folders.contains(folder) else { continue }
            folders.append(folder)
            if folders.count == 20 { break }
        }
        return MachineLimits(allowedFolders: folders, maxTimeoutSeconds: maxTimeoutSeconds.map { min(max($0, 5), 600) })
    }
}

public struct MachineSafetyState: Codable, Sendable, Equatable {
    /// Everything on every machine stops: no command, no job, no browser action.
    public var killed: Bool
    public var killedAt: Date?
    public var killedBy: String?
    /// Machines (by SSH destination, or `local`) one person paused for themselves.
    public var pausedMachines: [String]
    /// Limits per machine; `*` applies to every machine without an entry of its own.
    public var limits: [String: MachineLimits]

    public init(killed: Bool = false, killedAt: Date? = nil, killedBy: String? = nil, pausedMachines: [String] = [], limits: [String: MachineLimits] = [:]) {
        self.killed = killed
        self.killedAt = killedAt
        self.killedBy = killedBy
        self.pausedMachines = pausedMachines
        self.limits = limits
    }

    enum CodingKeys: String, CodingKey { case killed, killedAt, killedBy, pausedMachines, limits }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        killed = try container.decodeIfPresent(Bool.self, forKey: .killed) ?? false
        killedAt = try container.decodeIfPresent(Date.self, forKey: .killedAt)
        killedBy = try container.decodeIfPresent(String.self, forKey: .killedBy)
        pausedMachines = try container.decodeIfPresent([String].self, forKey: .pausedMachines) ?? []
        limits = try container.decodeIfPresent([String: MachineLimits].self, forKey: .limits) ?? [:]
    }
}

/// The kill switch and the limits, kept in one small file so a restart does not forget a stop.
public actor MachineSafetyStore {
    public static let allMachines = "*"

    private let url: URL
    private var current: MachineSafetyState

    public init(root: URL) {
        url = root.appendingPathComponent("machine-safety.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url), let saved = try? decoder.decode(MachineSafetyState.self, from: data) {
            current = saved
        } else {
            current = MachineSafetyState()
        }
    }

    public func state() -> MachineSafetyState { current }

    /// A plain sentence when this machine must not be used right now; nil when it may be.
    public func stopReason(machine: String) -> String? {
        if current.killed {
            let when = current.killedAt.map { " at " + ISO8601DateFormatter().string(from: $0) } ?? ""
            let who = current.killedBy.map { " by \($0)" } ?? ""
            return "Ada's machine access is switched off (the kill switch was pressed\(who)\(when)). Nothing ran. An admin turns it back on in Settings, under What Ada can do alone."
        }
        if current.pausedMachines.contains(machine) {
            return "This machine is paused: the person it belongs to stopped Ada from using it. Nothing ran. They can start it again in Settings, under What Ada can do alone."
        }
        return nil
    }

    public func limits(for machine: String) -> MachineLimits {
        current.limits[machine] ?? current.limits[Self.allMachines] ?? MachineLimits()
    }

    public func setKilled(_ on: Bool, by name: String?) {
        current.killed = on
        current.killedAt = on ? Date() : nil
        current.killedBy = on ? name : nil
        save()
    }

    public func setPaused(_ on: Bool, machine: String) {
        current.pausedMachines.removeAll { $0 == machine }
        if on { current.pausedMachines.append(machine) }
        save()
    }

    public func setLimits(_ limits: MachineLimits, machine: String) {
        let clean = limits.normalized
        if clean.isEmpty { current.limits[machine] = nil } else { current.limits[machine] = clean }
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? encoder.encode(current) { try? data.write(to: url, options: .atomic) }
    }
}

/// What the health probe found on a machine.
public struct MachineHealth: Codable, Sendable, Equatable {
    public var reachable: Bool
    public var checkedAt: Date
    /// Plain words for the person when the machine cannot be used; nil when it can.
    public var problem: String?
    public var os: String?
    public var diskFreeMB: Int?
    public var diskUsedPercent: Int?
    public var memoryTotalMB: Int?
    public var memoryAvailableMB: Int?
    public var tools: [String]
    public var sudoWithoutPassword: Bool
    /// The browser agent's version on the machine; nil when it is not installed there.
    public var browserAgentVersion: String?
    /// The account's home folder on the machine, for resolving `~/` in folder limits.
    public var home: String?

    public init(reachable: Bool, checkedAt: Date, problem: String? = nil, os: String? = nil, diskFreeMB: Int? = nil, diskUsedPercent: Int? = nil, memoryTotalMB: Int? = nil, memoryAvailableMB: Int? = nil, tools: [String] = [], sudoWithoutPassword: Bool = false, browserAgentVersion: String? = nil, home: String? = nil) {
        self.home = home
        self.reachable = reachable
        self.checkedAt = checkedAt
        self.problem = problem
        self.os = os
        self.diskFreeMB = diskFreeMB
        self.diskUsedPercent = diskUsedPercent
        self.memoryTotalMB = memoryTotalMB
        self.memoryAvailableMB = memoryAvailableMB
        self.tools = tools
        self.sudoWithoutPassword = sudoWithoutPassword
        self.browserAgentVersion = browserAgentVersion
    }

    /// The browser agent version this server expects (`AGENT_VERSION` in deploy/browser-agent).
    public static let expectedBrowserAgentVersion = "2"
    /// Below this, a command that writes may fill the disk, so Ada is told first.
    public static let lowDiskMB = 500

    public static let probeScript = """
    echo "__ADA_PROBE ok"
    echo "__home $HOME"
    . /etc/os-release 2>/dev/null; echo "__os ${PRETTY_NAME:-$(uname -sr)}"
    df -Pk "$HOME" 2>/dev/null | awk 'NR==2{gsub("%","",$5); print "__disk " int($4/1024) " " $5}'
    awk '/^MemTotal/{t=$2}/^MemAvailable/{a=$2}END{if(t>0) print "__mem " int(t/1024) " " int(a/1024)}' /proc/meminfo 2>/dev/null
    for t in git node npm python3 pip docker chromium gh curl pacman systemctl swift go cargo make; do command -v "$t" >/dev/null 2>&1 && echo "__tool $t"; done
    if sudo -n true 2>/dev/null; then echo "__sudo yes"; else echo "__sudo no"; fi
    for f in /usr/local/lib/ada-browser/browser-agent.mjs /var/lib/ada-browser/bin/browser-agent.mjs; do
      if [ -r "$f" ]; then v=$(grep -m1 -o "AGENT_VERSION = '[^']*'" "$f" 2>/dev/null | cut -d"'" -f2); echo "__agent ${v:-0}"; break; fi
    done
    """

    /// Reads the probe script's output. Output without the marker means the machine did not answer properly.
    public static func parse(_ raw: String, now: Date = Date()) -> MachineHealth {
        guard raw.contains("__ADA_PROBE ok") else {
            return MachineHealth(reachable: false, checkedAt: now, problem: "The machine did not answer the check.")
        }
        var health = MachineHealth(reachable: true, checkedAt: now)
        for line in raw.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            let numbers = value.split(separator: " ").compactMap { Int($0) }
            switch parts[0] {
            case "__os": health.os = value
            case "__home": health.home = value
            case "__disk": if numbers.count == 2 { health.diskFreeMB = numbers[0]; health.diskUsedPercent = numbers[1] }
            case "__mem": if numbers.count == 2 { health.memoryTotalMB = numbers[0]; health.memoryAvailableMB = numbers[1] }
            case "__tool": health.tools.append(value)
            case "__sudo": health.sudoWithoutPassword = value == "yes"
            case "__agent": health.browserAgentVersion = value
            default: break
            }
        }
        return health
    }

    /// The plain message when the probe failed. SSH's own words are cut down to what a person can use.
    public static func unreachable(_ output: String, machine: String, now: Date = Date()) -> MachineHealth {
        let lower = output.lowercased()
        let reason: String
        if lower.contains("permission denied") { reason = "it refused Ada's key" }
        else if lower.contains("host key") || lower.contains("remote host identification") { reason = "its host key does not match the one Ada remembers" }
        else if lower.contains("timed out") || lower.contains("timeout") { reason = "it did not answer in time" }
        else if lower.contains("could not resolve") || lower.contains("no route") || lower.contains("unreachable") { reason = "its address could not be reached" }
        else if lower.contains("refused") { reason = "the connection was refused" }
        else if lower.contains("ssh-keygen") || lower.contains("ssh client") { reason = "the server cannot start ssh" }
        else { reason = "it did not answer" }
        return MachineHealth(reachable: false, checkedAt: now, problem: "Ada cannot reach \(machine) right now: \(reason). Nothing was run. Check that the machine is on and that Ada's key is still in its authorized_keys, then ask again.")
    }

    /// Short sentences about things worth knowing before work starts; empty when all is well.
    public var warnings: [String] {
        var notes: [String] = []
        if let free = diskFreeMB, free < Self.lowDiskMB { notes.append("Disk is almost full (\(free) MB free\(diskUsedPercent.map { ", \($0)% used" } ?? "")); commands that write may fail.") }
        if let available = memoryAvailableMB, available < 300 { notes.append("Memory is low (\(available) MB available).") }
        if let version = browserAgentVersion, version != Self.expectedBrowserAgentVersion { notes.append("The browser program on the machine is older than the server expects (version \(version), expected \(Self.expectedBrowserAgentVersion)); update it with deploy/browser-agent/install.sh.") }
        return notes
    }
}

/// A command's effect, a dry-run statement, folder checks and the journal line.
public enum MachineSafety {
    public enum Risk: Sendable, Equatable { case looksOnly, changes }

    static let readOnlyPrefixes = [
        "ls", "cat", "head", "tail", "grep", "egrep", "wc", "sort", "uniq", "cut", "df", "du", "free", "uptime", "uname", "id", "whoami",
        "hostname", "date", "pwd", "ps", "stat", "file", "which", "type", "echo", "printf", "ss", "lsblk", "ip addr", "ip a", "ip route",
        "journalctl", "systemctl status", "systemctl is-active", "systemctl is-enabled", "systemctl list-units", "systemctl list-unit-files",
        "systemctl --failed", "systemctl show", "pacman -Q", "pacman -Qi", "pacman -Ss", "pacman -Si", "git status", "git log", "git diff",
        "git show", "git branch -a", "git branch -vv", "git remote -v", "git rev-parse", "node --version", "python3 --version", "docker ps",
        "docker images", "docker logs", "npm test", "npm run test", "swift test", "pytest", "cargo test", "go test", "make check", "top -bn1", "env", "find", "curl", "diff", "test", "ls -la", "tree",
    ]

    static let curlWrites = ["-X", "--request", "-d", "--data", "--data-raw", "--data-binary", "-F", "--form", "-T", "--upload-file", "-o", "-O", "--output", "-K", "--config"]

    /// Whether a command only looks, as far as a plain reading of it can tell. Anything that is
    /// not clearly a look counts as a change, so the dry-run statement is asked for.
    public static func risk(of raw: String) -> Risk {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return .changes }
        for segment in command.components(separatedBy: "|") {
            let part = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard WorkstationTools.matchesPrefix(part, prefixes: readOnlyPrefixes) else { return .changes }
            let words = part.split(separator: " ").map(String.init)
            switch words.first ?? "" {
            case "find": if words.contains(where: { ["-delete", "-exec", "-execdir", "-ok", "-fprint"].contains($0) }) { return .changes }
            case "curl": if words.contains(where: { curlWrites.contains($0) }) { return .changes }
            case "sort": if words.contains("-o") { return .changes }
            case "env": if words.count > 1 { return .changes }
            default: break
            }
        }
        return .looksOnly
    }

    /// Whether running this command is itself a check of earlier work: a look, a test run, a diff or a status.
    public static func isCheck(_ raw: String) -> Bool { risk(of: raw) == .looksOnly }

    /// Ada's statement of a risky change: what it changes and how to put it back.
    public struct DryRun: Sendable, Equatable {
        public var change: String
        public var undo: String
    }

    static func clean(_ text: String?, limit: Int = 400) -> String {
        String((text ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    public static func dryRun(from args: [String: JSONValue]) -> DryRun? {
        let change = clean(args["what_changes"]?.stringValue)
        let undo = clean(args["how_to_undo"]?.stringValue)
        guard change.count >= 6, undo.count >= 4 else { return nil }
        return DryRun(change: change, undo: undo)
    }

    /// What Ada is told when a risky command arrives without the statement.
    public static let dryRunRequired = "This command changes the machine, so before it can run, state it: call the tool again with what_changes (one plain sentence on what will change) and how_to_undo (how to put it back, or \"cannot be undone\" and why). The person reads both on the approval card. Nothing ran."

    /// The approval card's text for a machine command: the change, the machine, the folder, and the undo.
    public static func cardDetail(base: String, machine: String, directory: String?, dryRun: DryRun?, timeoutSeconds: Int?) -> String {
        var lines = [base]
        if let dryRun {
            lines.append("What changes: \(dryRun.change)")
            lines.append("Where: \(machine)\(directory.map { ", in \($0)" } ?? "")")
            lines.append("How to undo: \(dryRun.undo)")
        } else {
            lines.append("Where: \(machine)\(directory.map { ", in \($0)" } ?? "")")
            lines.append("This command only looks; it changes nothing.")
        }
        if let timeoutSeconds { lines.append("Stops by itself after \(timeoutSeconds) seconds.") }
        return lines.joined(separator: "\n")
    }

    // MARK: Folders

    /// System places a command may read or use whatever the folder limits say.
    static let systemPrefixes = ["/usr", "/bin", "/sbin", "/lib", "/lib64", "/opt", "/etc", "/proc", "/sys", "/dev", "/tmp", "/var", "/run", "/boot"]

    static func expand(_ folder: String, home: String) -> String {
        if folder == "~" { return home }
        if folder.hasPrefix("~/") { return home + "/" + folder.dropFirst(2) }
        return folder
    }

    static func inside(_ path: String, folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Where a command starts when the folder limits are set and no folder was named.
    public static func startFolder(requested: String?, limits: MachineLimits) -> String? {
        let named = requested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !named.isEmpty { return named }
        return limits.allowedFolders.first
    }

    /// A plain sentence when the command or its folder lies outside the allowed folders; nil when it is fine.
    /// This is a guard rail on what Ada asks for, not a sandbox: a shell can still reach more than it names.
    public static func folderViolation(directory: String?, command: String, limits: MachineLimits, home: String) -> String? {
        guard !limits.allowedFolders.isEmpty else { return nil }
        let allowed = limits.allowedFolders.map { expand($0, home: home) }
        let list = limits.allowedFolders.joined(separator: ", ")
        func allowedPath(_ raw: String) -> Bool {
            let path = expand(raw, home: home)
            guard !path.contains("/../"), !path.hasSuffix("/.."), !path.hasPrefix("../") else { return false }
            return allowed.contains { inside(path, folder: $0) }
        }
        if let directory = startFolder(requested: directory, limits: limits), !allowedPath(directory.hasPrefix("/") || directory.hasPrefix("~") ? directory : home + "/" + directory) {
            return "The folder \(directory) is outside the folders Ada may work in on this machine (\(list)). Nothing ran."
        }
        let separators = CharacterSet(charactersIn: " \t\n;&|<>()=\"'`$,")
        for token in command.components(separatedBy: separators) where !token.isEmpty {
            if token.contains("../") || token == ".." {
                return "The command goes up out of its folder (\(token)). Ada may only work in \(list) on this machine. Nothing ran."
            }
            guard token.hasPrefix("/") || token.hasPrefix("~"), !token.hasPrefix("//") else { continue }
            if systemPrefixes.contains(where: { inside(token, folder: $0) }) { continue }
            if token == "/" || token.hasPrefix("/dev/") { continue }
            if !allowedPath(token) {
                return "The command uses \(token), which is outside the folders Ada may work in on this machine (\(list)). Nothing ran."
            }
        }
        return nil
    }

    // MARK: Journal

    static func field(_ text: String, limit: Int) -> String {
        String(text.replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "|", with: "¦").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    /// One line of the task journal: when, who, what it did, how it ended and the command itself.
    public static func journalLine(date: Date = Date(), person: String, tool: String, succeeded: Bool, change: String?, command: String) -> String {
        [ISO8601DateFormatter().string(from: date), field(person, limit: 40), tool.replacingOccurrences(of: "workstation_", with: ""), succeeded ? "ok" : "failed", field(change ?? "(no statement)", limit: 200), field(command, limit: 300)].joined(separator: " | ")
    }

    /// What Ada reads before touching a machine again.
    public static func journalReport(_ lines: [String], machine: String) -> String {
        "Task journal of \(machine), newest last (what Ada changed there before; read it so you do not repeat or undo earlier work):\n" + lines.joined(separator: "\n")
    }
}

/// What Ada changed in one reply and has not checked yet. A change is checked when a look, a test,
/// a diff, a status or a screenshot ran after it; until then Ada may not call the work done.
public struct MachineEvidence: Sendable, Equatable {
    public private(set) var unchecked: [String] = []
    /// Machines whose journal Ada has read in this reply.
    public var journalRead: Set<String> = []
    public private(set) var nudged = false

    public init() {}

    public var hasUnchecked: Bool { !unchecked.isEmpty }

    public mutating func recordChange(_ summary: String) {
        let text = MachineSafety.field(summary, limit: 120)
        if !unchecked.contains(text) { unchecked.append(text) }
        if unchecked.count > 12 { unchecked.removeFirst() }
    }

    /// A look, a test, a diff, a status or a screenshot after the changes.
    public mutating func recordCheck() {
        unchecked.removeAll()
        checks += 1
    }

    /// How many checks ran in this reply (or this specialist's run).
    public private(set) var checks = 0

    public mutating func markNudged() { nudged = true }

    /// A nudge is sent once per reply, and only while something is unchecked.
    public var shouldNudge: Bool { hasUnchecked && !nudged }

    public mutating func absorb(_ other: MachineEvidence) {
        for item in other.unchecked { recordChange(item) }
        checks += other.checks
        journalRead.formUnion(other.journalRead)
    }

    public func nudgeText(language: String) -> String {
        let list = unchecked.prefix(6).map { "- \($0)" }.joined(separator: "\n")
        if language == "es" {
            return "Cambiaste cosas en una máquina o en el navegador y todavía no las comprobaste:\n\(list)\nComprueba ahora con una herramienta (una orden que solo mire, una prueba, un diff, workstation_status, browser_look o browser_screenshot) y responde con lo que viste. Si no puedes comprobarlo, di claramente que no está verificado."
        }
        return "You changed things on a machine or in the browser and have not checked them yet:\n\(list)\nCheck now with a tool (a command that only looks, a test run, a diff, workstation_status, browser_look or browser_screenshot) and answer with what you saw. If you cannot check, say plainly that it is not verified."
    }

    /// The line a specialist's report ends with when it left changes unchecked; a job's check reads it.
    public static let reportMarker = "UNCHECKED CHANGES:"

    public var reportLine: String? {
        hasUnchecked ? "\(Self.reportMarker) " + unchecked.joined(separator: "; ") : nil
    }

    /// The unchecked changes a report names, empty when it names none.
    public static func uncheckedChanges(inReport report: String) -> [String] {
        for line in report.split(whereSeparator: \.isNewline) where line.hasPrefix(reportMarker) {
            return line.dropFirst(reportMarker.count).split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }

    /// The brief for the check step of a job whose specialists changed a machine or the browser.
    public static func verifyTask(objective: String, unchecked: [String]) -> String {
        "A job changed a machine or the browser, and nobody has checked the changes. Check them now. Use only tools that look: workstation_status, a command that only looks (ls, cat, git diff, systemctl status, a test run), browser_look or browser_screenshot. Change nothing. For each change say what you saw and whether it matches. Do not claim a check you did not run.\n\nOBJECTIVE:\n\(objective.prefix(1_500))\n\nUNCHECKED CHANGES:\n" + unchecked.prefix(10).map { "- \($0)" }.joined(separator: "\n")
    }

    /// A job's verdict with machine work in mind: a clean verdict cannot stand when machine or browser
    /// changes were never checked by anyone.
    public static func adjusted(_ verdict: VerificationReport.Verdict?, unchecked: [String]) -> VerificationReport.Verdict? {
        guard !unchecked.isEmpty else { return verdict }
        return verdict == nil || verdict == .clean ? .unverified : verdict
    }
}

/// The capability card of one machine: what it is, what is on it and who may use it, so Ada picks a machine without trial and error.
public enum MachineCard {
    public static func lines(name: String?, address: String, health: MachineHealth?, limits: MachineLimits, who: String, live: Bool = true) -> [String] {
        var lines = ["**\(name ?? address)** (\(address))"]
        guard let health, health.reachable else {
            lines.append("- Not checked yet. `workstation_status` runs the check and shows OS, memory, disk and installed tools.")
            lines.append("- Who can use it: \(who).")
            return lines
        }
        lines.append("- OS: \(health.os ?? "unknown").")
        if let total = health.memoryTotalMB { lines.append("- Memory: \(total / 1024) GB total.") }
        if live, let free = health.diskFreeMB {
            lines.append("- Disk: \(free) MB free\(health.diskUsedPercent.map { " (\($0)% used)" } ?? "") when last checked.")
        }
        if !health.tools.isEmpty { lines.append("- Installed: \(health.tools.joined(separator: ", ")).") }
        lines.append("- sudo without a password: \(health.sudoWithoutPassword ? "yes" : "no").")
        let agent = health.browserAgentVersion.map { $0 == MachineHealth.expectedBrowserAgentVersion ? "browser program installed and current (version \($0))" : "browser program installed but older (version \($0))" } ?? "browser program not installed"
        lines.append("- Browser: \(agent).")
        lines.append("- Who can use it: \(who).")
        if !limits.allowedFolders.isEmpty { lines.append("- Allowed folders: \(limits.allowedFolders.joined(separator: ", ")).") }
        if let timeout = limits.maxTimeoutSeconds { lines.append("- Longest foreground command: \(timeout) seconds.") }
        return lines
    }
}
