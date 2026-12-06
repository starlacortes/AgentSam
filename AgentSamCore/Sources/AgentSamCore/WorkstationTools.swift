import Foundation

/// Ada's tools for her own machine. `WorkstationTools.run` handles the calls that need no approval;
/// `workstation_run` and `workstation_start_job` go through the owner's standing permissions first
/// (see `ConversationEngine`), and an approved card runs through `execute`.
public enum WorkstationTools {
    public static let names: Set<String> = ["workstation_status", "workstation_run", "workstation_start_job", "workstation_job", "workstation_jobs", "workstation_stop_job"]
    /// The calls that change the machine and so go through permissions and approval cards.
    public static let approvalNames: Set<String> = ["workstation_run", "workstation_start_job"]

    public static var definitions: [APIToolDef] {
        let command: (String, JSONValue) = ("command", .object([("type", .string("string")), ("description", .string("The shell command, run with /bin/sh -c. Use non-interactive flags (pacman --noconfirm, systemctl --no-pager). sudo never prompts: it fails if a password would be needed."))]))
        let directory: (String, JSONValue) = ("directory", .object([("type", .string("string")), ("description", .string("Optional working directory: absolute, or relative to the workstation home."))]))
        let whatChanges: (String, JSONValue) = ("what_changes", .object([("type", .string("string")), ("description", .string("Required when the command changes anything (installs, edits, deletes, restarts, writes, pushes): one plain sentence on what will change. The person reads it on the approval card. Leave out for a command that only looks."))]))
        let howToUndo: (String, JSONValue) = ("how_to_undo", .object([("type", .string("string")), ("description", .string("Required with what_changes: how to put it back (for example the reverse command), or \"cannot be undone\" and why."))]))
        let jobID: (String, JSONValue) = ("job_id", .object([("type", .string("string")), ("description", .string("The job ID workstation_start_job returned."))]))
        return [
            APIToolDef(
                name: "workstation_status",
                description: "See the state of your Linux workstation (capabilities.md says which machine it is): OS, uptime, disk, memory, failed services, package counts and whether sudo works without a password. Runs at once and changes nothing.",
                parameters: .object([("type", .string("object")), ("properties", .object([]))])
            ),
            APIToolDef(
                name: "workstation_run",
                description: """
                Run a shell command on your own Linux workstation, outside the sandbox, as the workstation's user: \
                install or update packages, manage systemd services, edit config, check logs. It changes a real \
                machine, so unless a standing permission allows the command it creates an approval card and \
                nothing runs until the user approves; the output then appears under approval requests on a later \
                turn. Do not retry while a card is pending. Prefer one clear command per call. For anything that \
                takes more than a couple of minutes, use workstation_start_job. A command that changes anything needs \
                what_changes and how_to_undo (the card shows them with the machine); the machine is checked first, so an \
                unreachable machine comes back as a plain message, and what you change is written to a journal on the machine \
                that you read before changing it again. After a change, check it (a command that only looks, a test, a diff) \
                before you say it is done.
                """,
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        command, directory, whatChanges, howToUndo,
                        ("timeout_seconds", .object([("type", .string("integer")), ("description", .string("Optional time limit, 1 to 600 seconds (default 120)."))])),
                    ])),
                    ("required", .array([.string("command")])),
                ])
            ),
            APIToolDef(
                name: "workstation_start_job",
                description: "Start a long-running command on your workstation in the background (a build, a big upgrade, a server). Needs approval like workstation_run unless a standing permission allows it. Check progress with workstation_job.",
                parameters: .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        command, directory, whatChanges, howToUndo,
                        ("label", .object([("type", .string("string")), ("description", .string("A short name for the job."))])),
                    ])),
                    ("required", .array([.string("command")])),
                ])
            ),
            APIToolDef(
                name: "workstation_job",
                description: "Show one background job on your workstation: its state, exit code and the end of its output.",
                parameters: .object([("type", .string("object")), ("properties", .object([jobID])), ("required", .array([.string("job_id")]))])
            ),
            APIToolDef(
                name: "workstation_jobs",
                description: "List recent background jobs on your workstation.",
                parameters: .object([("type", .string("object")), ("properties", .object([]))])
            ),
            APIToolDef(
                name: "workstation_stop_job",
                description: "Stop a running background job on your workstation, and everything it started.",
                parameters: .object([("type", .string("object")), ("properties", .object([jobID])), ("required", .array([.string("job_id")]))])
            ),
        ]
    }

    /// Runs the calls that need no approval. Approval tools are refused here; they go through `execute`.
    public static func run(call: APIToolCall, workstation: Workstation) async -> ToolOutcome {
        let args = AgentTools.arguments(of: call)
        switch call.function.name {
        case "workstation_status":
            return await workstation.status()
        case "workstation_job":
            guard let id = (args["job_id"]?.stringValue).flatMap(UUID.init(uuidString:)) else { return .failure("A valid job_id is required.") }
            return await workstation.job(id: id)
        case "workstation_jobs":
            guard await workstation.enabled else { return .failure("Ada's workstation access is off on this server.") }
            let jobs = await workstation.listJobs()
            if jobs.isEmpty { return ToolOutcome(resultText: "No background jobs yet.") }
            return ToolOutcome(resultText: jobs.map(Workstation.describe).joined(separator: "\n"))
        case "workstation_stop_job":
            guard let id = (args["job_id"]?.stringValue).flatMap(UUID.init(uuidString:)) else { return .failure("A valid job_id is required.") }
            return await workstation.stopJob(id: id)
        case "workstation_run", "workstation_start_job":
            return .failure("This command needs the standing-permission check first; it did not run.")
        default:
            return .failure("Unknown workstation tool.")
        }
    }

    /// Runs an approval tool that a person or a standing permission has allowed.
    public static func execute(toolName: String, rawArguments: String, workstation: Workstation, by person: String = "Ada") async -> ToolOutcome {
        let args = AgentTools.arguments(of: APIToolCall(id: "approved", function: .init(name: toolName, arguments: rawArguments)))
        let command = args["command"]?.stringValue ?? ""
        let directory = args["directory"]?.stringValue
        var outcome: ToolOutcome
        switch toolName {
        case "workstation_run":
            let timeout = args["timeout_seconds"]?.numberValue ?? args["timeout_seconds"]?.stringValue.flatMap(Double.init)
            outcome = await workstation.run(command: command, directory: directory, timeout: timeout)
        case "workstation_start_job":
            outcome = await workstation.startJob(command: command, directory: directory, label: args["label"]?.stringValue)
        default:
            return .failure("Unknown workstation tool.")
        }
        // A command that ran and changes the machine goes in the journal kept on that machine.
        // Refusals (kill switch, unreachable, folder limits) did not run, so they leave no entry.
        guard MachineSafety.risk(of: command) == .changes else { return outcome }
        let ran = outcome.resultText.contains("\nRan on ") || outcome.resultText.hasPrefix("Started job")
        guard ran else { return outcome }
        await workstation.appendJournal(MachineSafety.journalLine(person: person, tool: toolName, succeeded: outcome.succeeded, change: MachineSafety.dryRun(from: args)?.change, command: command))
        if outcome.succeeded { outcome.resultText += "\n\nNot checked yet: look at the result (a command that only looks, a test run, a diff or a status) before telling the person it is done." }
        return outcome
    }

    /// Whether the call changes the machine, as far as its command can tell.
    public static func changesMachine(_ call: APIToolCall) -> Bool {
        let command = (AgentTools.arguments(of: call)["command"]?.stringValue ?? "")
        return MachineSafety.risk(of: command) == .changes
    }

    /// The checks that come before an approval card: the machine's state (kill switch, health probe, folder
    /// limits) and, for a command that changes something, its dry-run statement. A refusal is a plain
    /// message; nothing has run and no card is made.
    public static func review(call: APIToolCall, workstation: Workstation) async -> ToolOutcome? {
        let args = AgentTools.arguments(of: call)
        let command = (args["command"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let refused = await workstation.refusal(command: command, directory: args["directory"]?.stringValue) { return refused }
        if MachineSafety.risk(of: command) == .changes, MachineSafety.dryRun(from: args) == nil { return .failure(MachineSafety.dryRunRequired) }
        return nil
    }

    /// The text of the approval card for a call: what changes, where, how to undo it, and when it stops itself.
    public static func cardDetail(call: APIToolCall, machine: String) -> String {
        let args = AgentTools.arguments(of: call)
        let command = (args["command"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let timeout = call.function.name == "workstation_run" ? Int(min(max(args["timeout_seconds"]?.numberValue ?? args["timeout_seconds"]?.stringValue.flatMap(Double.init) ?? Workstation.defaultRunSeconds, 1), Workstation.maxRunSeconds)) : nil
        return MachineSafety.cardDetail(base: "Ada wants to run this on her Linux workstation, outside the sandbox. Nothing has run yet.", machine: machine, directory: args["directory"]?.stringValue, dryRun: MachineSafety.risk(of: command) == .changes ? MachineSafety.dryRun(from: args) : nil, timeoutSeconds: timeout)
    }

    /// Characters that let one command become several, or redirect into files. A command with any of
    /// them never matches a "commands starting with" rule, so the prefix cannot be stretched.
    static let shellControl: [String] = [";", "&", "|", "`", "$(", ">", "<", "\n", "\r"]

    /// True when the command is exactly a prefix or starts with one followed by a space, and is a single plain command.
    public static func matchesPrefix(_ raw: String, prefixes: [String]) -> Bool {
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !shellControl.contains(where: { command.contains($0) }) else { return false }
        return prefixes.contains { prefix in
            let prefix = prefix.trimmingCharacters(in: .whitespaces)
            return !prefix.isEmpty && (command == prefix || command.hasPrefix(prefix + " "))
        }
    }
}
