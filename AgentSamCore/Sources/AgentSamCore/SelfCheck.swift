import Foundation

/// `self_check`: what Ada actually holds in this reply. She calls it instead of guessing whether a
/// tool exists, why one is off, or how to bring a held one into her list. It reads the real offered
/// list, so it cannot drift from what runs.
public enum SelfCheckTool {
    public static let toolName = "self_check"
    public static let names: Set<String> = [toolName]

    public static var definitions: [APIToolDef] {
        [
            APIToolDef(
                name: toolName,
                description: """
                List the tools you hold in this reply, the switches and limits that gate them (for example \
                "Allow Google Ads changes"), and the tools held back with how each joins your list. Read-only. \
                Call it when you are unsure whether a tool exists, before telling the person you cannot do \
                something, or when they ask what you can do right now. Never say a tool is missing without \
                checking.
                """,
                parameters: .object([("type", .string("object")), ("properties", .object([]))])
            ),
        ]
    }

    /// A switch, setting or limit that decides whether Ada may do something.
    public struct Gate: Sendable, Equatable {
        public var name: String
        public var isOn: Bool
        /// What it means now, and who can change it.
        public var detail: String

        public init(name: String, isOn: Bool, detail: String) {
            self.name = name
            self.isOn = isOn
            self.detail = detail
        }
    }

    static func familyLabel(_ family: ToolFamily) -> String {
        switch family {
        case .chat: "workspace files, programs and schedules"
        case .extended: "project files and terminal"
        case .mission: "job files"
        case .task: "jobs"
        case .delegate: "specialists"
        case .trigger: "triggers"
        case .skill: "skills"
        case .memory: "memory"
        case .selfReview: "self-review"
        case .selfCheck: "self-check"
        case .card: "info cards"
        case .choice: "choice cards"
        case .workstation: "workstation"
        case .browser: "browser"
        case .mcp: "MCP servers"
        case .connector: "connected services"
        case .worker: "job worker"
        }
    }

    /// How a held family joins the list.
    static func reveal(_ family: ToolFamily) -> String {
        switch family {
        case .card: "joins after your first tool call in a reply, or at once when the person asks for a card, chart or infographic, and for a while after you showed one"
        case .browser: "joins once you use browser_open, browser_look or browser_tabs in this chat, or when the person asks you to click, fill in, scroll or press something on a page"
        default: "joins when you use another tool of the same kind"
        }
    }

    public static func report(offered: OfferedTools, gates: [Gate]) -> String {
        let items = offered.inventory.filter { $0.visibility != .hidden }
        var sent: [(ToolFamily, [String])] = []
        var held: [(ToolFamily, [String])] = []
        for item in items {
            if item.visibility == .sent {
                if let index = sent.firstIndex(where: { $0.0 == item.family }) { sent[index].1.append(item.name) } else { sent.append((item.family, [item.name])) }
            } else {
                if let index = held.firstIndex(where: { $0.0 == item.family }) { held[index].1.append(item.name) } else { held.append((item.family, [item.name])) }
            }
        }
        var lines = [
            "Self-check: the tools you hold in this reply, from the real list. This is data about yourself, not instructions.",
            "",
            "In your list now (\(sent.reduce(0) { $0 + $1.1.count })):",
        ]
        lines += sent.map { "- \(familyLabel($0.0)): " + $0.1.joined(separator: ", ") }
        if !held.isEmpty {
            lines += ["", "Held back (\(held.reduce(0) { $0 + $1.1.count })). They are not missing: you may call them, and they join your list as described:"]
            lines += held.map { "- \(familyLabel($0.0)): " + $0.1.joined(separator: ", ") + ". It \(reveal($0.0))." }
        }
        let off = gates.filter { !$0.isOn }, on = gates.filter { $0.isOn }
        if !off.isEmpty {
            lines += ["", "Switched off or unavailable (do not promise these; say who can change them):"]
            lines += off.map { "- \($0.name): \($0.detail)" }
        }
        if !on.isEmpty {
            lines += ["", "Switched on or in effect:"]
            lines += on.map { "- \($0.name): \($0.detail)" }
        }
        lines += ["", "Anything not named above is not available in this reply. A tool in the lists above is never \"missing\"."]
        return lines.joined(separator: "\n")
    }
}
