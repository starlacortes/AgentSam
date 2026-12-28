import Foundation

/// The chat list's sections by day: Today, Yesterday, Previous 7 days, Previous 30 days, then one per month.
struct ChatDaySection: Identifiable, Equatable {
    enum Period: Hashable {
        case today, yesterday, week, month
        /// The first day of a calendar month, for chats older than 30 days.
        case calendarMonth(Date)
    }

    var id: Period { period }
    let period: Period
    let conversations: [ConversationSummary]

    var title: String {
        switch period {
        case .today: String(localized: "Today")
        case .yesterday: String(localized: "Yesterday")
        case .week: String(localized: "Previous 7 days")
        case .month: String(localized: "Previous 30 days")
        case .calendarMonth(let start):
            start.formatted(Calendar.current.isDate(start, equalTo: Date(), toGranularity: .year)
                ? .dateTime.month(.wide)
                : .dateTime.month(.wide).year())
        }
    }
}

enum ChatGrouping {
    /// Groups chats by when they last changed, newest first, keeping the given order inside each section.
    static func byDay(_ conversations: [ConversationSummary], now: Date = Date(), calendar: Calendar = .current) -> [ChatDaySection] {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
        let monthAgo = calendar.date(byAdding: .day, value: -30, to: startOfToday) ?? startOfToday

        var order: [ChatDaySection.Period] = []
        var grouped: [ChatDaySection.Period: [ConversationSummary]] = [:]
        for conversation in conversations.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let date = conversation.updatedAt
            let period: ChatDaySection.Period
            if date >= startOfToday {
                period = .today
            } else if date >= startOfYesterday {
                period = .yesterday
            } else if date >= weekAgo {
                period = .week
            } else if date >= monthAgo {
                period = .month
            } else {
                let month = calendar.dateInterval(of: .month, for: date)?.start ?? date
                period = .calendarMonth(month)
            }
            if grouped[period] == nil { order.append(period) }
            grouped[period, default: []].append(conversation)
        }
        return order.map { ChatDaySection(period: $0, conversations: grouped[$0] ?? []) }
    }

    /// A short time for a row: "14:05" today, "Yesterday", a weekday this week, then a date.
    static func shortTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) || calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now) ?? now) {
            return String(localized: "Yesterday")
        }
        let startOfToday = calendar.startOfDay(for: now)
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// Project names in the order chats use them, Personal first, with how many chats each has.
    static func projects(_ conversations: [ConversationSummary]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for conversation in conversations.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let name = projectName(conversation.projectName)
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        if let index = order.firstIndex(of: "Personal"), index != 0 {
            order.remove(at: index)
            order.insert("Personal", at: 0)
        }
        return order.map { ($0, counts[$0] ?? 0) }
    }

    /// The name chats in no named project go under.
    static func projectName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Personal" : trimmed
    }

    /// Shown in the reader's language for the built-in project; other names as the person typed them.
    static func displayProject(_ raw: String) -> String {
        let name = projectName(raw)
        return name == "Personal" ? String(localized: "Personal") : name
    }

    /// The server's placeholder title, shown in the reader's language.
    static func displayTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "New conversation" ? String(localized: "New conversation") : trimmed
    }

    /// Chats whose title or project contains every word of the query, ignoring case and accents.
    static func search(_ conversations: [ConversationSummary], query: String) -> [ConversationSummary] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return conversations }
        return conversations.filter { conversation in
            let haystack = "\(displayTitle(conversation.title)) \(displayProject(conversation.projectName))"
            return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// The title with each searched word marked, for bolding in results.
    static func highlighted(_ text: String, query: String) -> AttributedString {
        var attributed = AttributedString(text)
        for word in query.split(whereSeparator: \.isWhitespace) {
            var searchRange = attributed.startIndex..<attributed.endIndex
            while let found = attributed[searchRange].range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive]) {
                attributed[found].inlinePresentationIntent = .stronglyEmphasized
                attributed[found].foregroundColor = AdaTheme.accent2
                searchRange = found.upperBound..<attributed.endIndex
            }
        }
        return attributed
    }
}

/// Which chats changed since the person last looked, kept on this iPhone only.
/// A chat counts as unread when it changed after it was last opened. Chats from before the
/// first launch of this feature start read, so an upgrade doesn't light up the whole list.
@MainActor
final class ChatReadState {
    private let defaults: UserDefaults
    private static let key = "ada.chatList.seen"
    private static let baselineKey = "ada.chatList.seenBaseline"
    private var seen: [String: Date]
    private let baseline: Date

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        #if DEBUG
        // UI tests start each launch with every chat read, so their fixtures decide what is unread.
        if ProcessInfo.processInfo.arguments.contains("-AdaResetReadState") {
            defaults.removeObject(forKey: Self.key)
            defaults.removeObject(forKey: Self.baselineKey)
        }
        #endif
        let stored = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
        seen = stored.mapValues { Date(timeIntervalSince1970: $0) }
        if let existing = defaults.object(forKey: Self.baselineKey) as? Double {
            baseline = Date(timeIntervalSince1970: existing)
        } else {
            baseline = now
            defaults.set(now.timeIntervalSince1970, forKey: Self.baselineKey)
        }
    }

    func isUnread(_ conversation: ConversationSummary) -> Bool {
        guard !conversation.running else { return false }
        // A little slack for the phone's clock running behind the server's.
        return conversation.updatedAt.timeIntervalSince(seen[conversation.id.uuidString] ?? baseline) > 2
    }

    func markSeen(_ id: UUID, at date: Date = Date()) {
        let key = id.uuidString
        if let existing = seen[key], existing >= date { return }
        seen[key] = date
        save()
    }

    func markUnread(_ id: UUID) {
        seen[id.uuidString] = .distantPast
        save()
    }

    func forget(_ id: UUID) {
        seen[id.uuidString] = nil
        save()
    }

    private func save() {
        // Only the most recent few hundred matter; the list shows at most 200 chats.
        let kept = seen.sorted { $0.value > $1.value }.prefix(400)
        defaults.set(Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value.timeIntervalSince1970) }), forKey: Self.key)
    }
}
