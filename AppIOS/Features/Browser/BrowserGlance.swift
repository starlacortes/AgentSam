import SwiftUI

/// The browser screens' words, from their own String Catalog (Browser.xcstrings) in English and Spanish.
func browserText(_ key: String.LocalizationValue) -> String {
    String(localized: key, table: "Browser")
}

/// What Ada is doing with her browser in this chat, read from the conversation: the reply that is
/// using it, the step she is on ("Opening github.com in my browser") and the site it names.
struct BrowserActivity: Equatable {
    /// The running reply that has used the browser, if any.
    var replyID: UUID?
    /// Ada's current step while that reply runs.
    var step: String?
    /// The last site her steps named, such as "github.com".
    var site: String?

    static let none = BrowserActivity()

    init(replyID: UUID? = nil, step: String? = nil, site: String? = nil) {
        self.replyID = replyID
        self.step = step
        self.site = site
    }

    init(conversation: Conversation?) {
        guard let message = conversation?.messages.last(where: { $0.role == .assistant && $0.status == .running && $0.usedBrowser }) else {
            self = .none
            return
        }
        replyID = message.id
        let steps = message.steps ?? []
        step = steps.last(where: { $0.state == "working" })?.label ?? steps.last?.label
        site = steps.reversed().lazy.compactMap { Self.site(in: $0.label) }.first
    }

    /// The first web address in a line of text, as a bare host: "Opening https://www.github.com/x" → "github.com".
    static func site(in text: String) -> String? {
        let pattern = #"(?:https?://)?((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24})(?=[/:\s”"'’),.]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let hostRange = Range(match.range(at: 1), in: text) else { continue }
            var host = text[hostRange].lowercased()
            // A file name such as "report.pdf" is not a site.
            let last = host.split(separator: ".").last.map(String.init) ?? ""
            if Self.fileExtensions.contains(last) { continue }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            return host
        }
        return nil
    }

    private static let fileExtensions: Set<String> = ["pdf", "png", "jpg", "jpeg", "gif", "webp", "txt", "md", "csv", "json", "html", "zip", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "js", "ts", "swift", "py"]
}

/// The status strip's content: one state, shown with a color, an icon and words, so it reads at a
/// glance and without color too.
struct BrowserGlance: Equatable {
    enum Kind: String, Equatable {
        case starting
        case signIn
        case adaWorking
        case adaReady
        case paused
        case person
        case approval
        case done
        case disconnected
    }

    var kind: Kind
    var title: String
    /// What Ada is doing, or what the person can do next.
    var detail: String?
    var site: String?

    var symbol: String {
        switch kind {
        case .starting: "hourglass"
        case .signIn: "lock.shield"
        case .adaWorking: "cursorarrow.motionlines"
        case .adaReady: "globe"
        case .paused: "pause.circle.fill"
        case .person: "hand.point.up.left.fill"
        case .approval: "checkmark.shield.fill"
        case .done: "checkmark.circle.fill"
        case .disconnected: "wifi.exclamationmark"
        }
    }

    var tint: Color {
        switch kind {
        case .starting, .adaReady: AdaTheme.secondaryText
        case .signIn: AdaTheme.gold2
        case .adaWorking: AdaTheme.accent
        case .paused: AdaTheme.secondaryText
        case .person: AdaTheme.bright
        case .approval: AdaTheme.gold2
        case .done: AdaTheme.accent2
        case .disconnected: AdaTheme.danger
        }
    }

    /// True when the state wants the person: an approval, or a sign-in.
    var needsYou: Bool { kind == .approval || kind == .signIn }

    /// One line for VoiceOver: "Ada’s browser: Ada is browsing. Opening github.com in my browser. github.com".
    var accessibilityText: String {
        [browserText("Ada’s browser"), title, detail, site.map { browserText("Site: \($0)") }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
    }

    /// Works out the one state to show. An approval waiting on the person comes first, then Ada being done,
    /// then who is in control, then whether Ada is busy.
    static func make(
        phase: BrowserSessionPhase,
        control: BrowserControl,
        drivable: Bool,
        activity: BrowserActivity,
        approvalTitle: String?,
        done: Bool
    ) -> BrowserGlance {
        let site = activity.site
        if let approvalTitle {
            return BrowserGlance(kind: .approval, title: browserText("Waiting for your OK"), detail: approvalTitle, site: site)
        }
        // Done beats a window still starting or dropped: the sheet is about to fold away anyway.
        if done, control != .person {
            return BrowserGlance(kind: .done, title: browserText("Ada is done"), detail: browserText("She finished with the browser."), site: site)
        }
        switch phase {
        case .starting:
            return BrowserGlance(kind: .starting, title: browserText("Starting the browser…"), detail: browserText("This can take a few seconds."), site: site)
        case .ended(let message):
            return BrowserGlance(kind: .disconnected, title: browserText("Not connected"), detail: message ?? browserText("Tap Reconnect to watch again."), site: site)
        case .signIn where control != .person:
            if activity.replyID != nil, drivable, control == .ada {
                return BrowserGlance(kind: .adaWorking, title: browserText("Ada is browsing"), detail: activity.step, site: site)
            }
            return BrowserGlance(kind: .signIn, title: browserText("Sign in to watch"), detail: browserText("One quick sign-in shows the live picture."), site: site)
        default:
            break
        }
        if drivable {
            switch control {
            case .person:
                return BrowserGlance(kind: .person, title: browserText("You’re in control"), detail: browserText("Ada waits until you hand it back."), site: site)
            case .paused:
                return BrowserGlance(kind: .paused, title: browserText("Ada is paused"), detail: browserText("Resume to let her carry on."), site: site)
            case .ada:
                break
            }
        }
        if activity.replyID != nil, drivable {
            return BrowserGlance(kind: .adaWorking, title: browserText("Ada is browsing"), detail: activity.step, site: site)
        }
        if !drivable {
            return BrowserGlance(kind: .person, title: browserText("You’re in control"), detail: browserText("Ada can’t use this window yet."), site: site)
        }
        return BrowserGlance(kind: .adaReady, title: browserText("Ada’s browser is ready"), detail: browserText("She’ll use it when a task needs the web."), site: site)
    }
}

/// Opens the browser by itself once per reply that starts using it, and says when Ada is done
/// with it, like the web app.
struct BrowserAutoOpen: Equatable {
    /// Replies whose browser use already opened the sheet (or found it open), so it opens once per reply.
    private(set) var seen: Set<UUID> = []
    /// The reply the sheet opened for; while set, the sheet folds away by itself once Ada is done.
    private(set) var openedFor: UUID?

    enum Decision: Equatable { case open, none }

    /// Call whenever the conversation changes. Returns `.open` when the sheet should rise.
    mutating func update(activity: BrowserActivity, available: Bool, enabled: Bool, isOpen: Bool) -> Decision {
        guard let reply = activity.replyID, available, !seen.contains(reply) else { return .none }
        seen.insert(reply)
        guard enabled, !isOpen else { return .none }
        openedFor = reply
        return .open
    }

    /// True once the reply the sheet opened for has finished and no browser approval waits.
    func isDone(activity: BrowserActivity, approvalWaiting: Bool) -> Bool {
        guard let openedFor else { return false }
        return activity.replyID != openedFor && !approvalWaiting
    }

    /// The person opened, kept or closed the sheet themself: it no longer folds away by itself.
    mutating func keepOpen() { openedFor = nil }
}
