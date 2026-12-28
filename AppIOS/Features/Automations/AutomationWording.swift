import SwiftUI

/// Plain-language words for automations: "Every weekday at 8:00 AM", "Next run in 3 hours", status names.
/// Times and weekday names follow the iPhone's locale; sentences come from the String Catalog.
enum AutomationWording {
    /// The time the way this iPhone writes it: "8:00 AM" or "8:00".
    static func time(hour: Int, minute: Int, locale: Locale = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2024, month: 1, day: 1, hour: hour, minute: minute)) ?? Date()
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.locale = locale
        style.timeZone = .current
        return date.formatted(style)
    }

    /// Short weekday names, Monday first.
    static func shortDayNames(locale: Locale = .current) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let symbols = calendar.shortStandaloneWeekdaySymbols // Sunday first
        return (1...7).map { symbols[$0 % 7] }
    }

    /// Full weekday names, Monday first.
    static func dayNames(locale: Locale = .current) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let symbols = calendar.weekdaySymbols
        return (1...7).map { symbols[$0 % 7] }
    }

    /// One letter per day for the day toggles, Monday first.
    static func dayInitials(locale: Locale = .current) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return (1...7).map { symbols[$0 % 7] }
    }

    /// "Every weekday at 8:00 AM", "Every day at 7:30 AM", "Weekends at 10:00 AM", "Every Monday at 9:00 AM", "Mon, Wed, Fri at 6:00 PM".
    static func schedule(_ at: ScheduleTime, locale: Locale = .current) -> String {
        let clock = time(hour: at.hour, minute: at.minute, locale: locale)
        let days = Array(Set(at.weekdays)).sorted()
        switch days {
        case [], [1, 2, 3, 4, 5, 6, 7]:
            return String(localized: "Every day at \(clock)")
        case AutomationDraft.weekdays:
            return String(localized: "Every weekday at \(clock)")
        case AutomationDraft.weekends:
            return String(localized: "Weekends at \(clock)")
        case let single where single.count == 1:
            return String(localized: "Every \(dayNames(locale: locale)[single[0] - 1]) at \(clock)")
        default:
            let names = shortDayNames(locale: locale)
            let list = days.map { names[$0 - 1] }.formatted(.list(type: .and).locale(locale))
            return String(localized: "\(list) at \(clock)")
        }
    }

    static func interval(_ minutes: Int) -> String {
        switch minutes {
        case 15: String(localized: "Every 15 minutes")
        case 30: String(localized: "Every 30 minutes")
        case 60: String(localized: "Every hour")
        case 360: String(localized: "Every 6 hours")
        case 720: String(localized: "Every 12 hours")
        case 1440: String(localized: "Once a day")
        default: String(localized: "Every \(minutes) minutes")
        }
    }

    /// When it runs, in words.
    static func when(_ automation: Automation, locale: Locale = .current) -> String {
        if let schedule = automation.schedule {
            if let at = schedule.at { return self.schedule(at, locale: locale) }
            return interval(schedule.intervalMinutes)
        }
        if let trigger = automation.trigger {
            switch trigger.kind {
            case .gmail: return String(localized: "When a new email matches “\(trigger.query ?? "")”")
            case .webhook: return String(localized: "When its webhook is called")
            }
        }
        return String(localized: "Only when you run it")
    }

    /// The same sentence for the form, as the person picks.
    static func when(_ draft: AutomationDraft, locale: Locale = .current) -> String {
        switch draft.when {
        case .manual: String(localized: "Only when you run it")
        case .interval: interval(draft.intervalMinutes)
        case .time: schedule(draft.scheduleTime, locale: locale)
        case .gmail:
            draft.query.trimmingCharacters(in: .whitespaces).isEmpty
                ? String(localized: "When a new email arrives")
                : String(localized: "When a new email matches “\(draft.query.trimmingCharacters(in: .whitespaces))”")
        case .webhook: String(localized: "When its webhook is called")
        }
    }

    /// "in 3 hours", "2 hours ago", in the iPhone's language.
    static func relative(_ date: Date, now: Date = Date()) -> String {
        if abs(date.timeIntervalSince(now)) < 45 { return String(localized: "just now") }
        return date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }

    /// "Mon, Dec 29, 8:00 AM".
    static func moment(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    /// The first words of an answer, without Markdown marks, for a folded row.
    static func preview(_ output: String?, length: Int = 140) -> String {
        var text = output ?? ""
        text = text.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "[#*_>`|]", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return text.count > length ? String(text.prefix(length - 1)) + "…" : text
    }

    /// Notes the server writes on runs, in the iPhone's language when they are known.
    static func note(_ note: String) -> String {
        switch note {
        case "Its chat was still busy with another reply.": String(localized: "Its chat was still busy with another reply.")
        case "The server restarted during this run.": String(localized: "The server restarted during this run.")
        case "Its chat could not be made.": String(localized: "Its chat could not be made.")
        default: note
        }
    }

    static func reason(_ reason: AutomationRun.Reason) -> String {
        switch reason {
        case .manual: String(localized: "Run by you")
        case .schedule: String(localized: "On schedule")
        case .trigger: String(localized: "Triggered")
        }
    }

    /// Where it runs, in words.
    static func workspace(_ entry: AutomationEntry) -> String {
        let automation = entry.automation
        if automation.workspace == .own { return String(localized: "Its own workspace in \(projectName(automation.projectName))") }
        if let chat = entry.chat { return String(localized: "In the chat “\(chat.title)”") }
        return String(localized: "In one of your chats")
    }

    static func projectName(_ name: String) -> String {
        name == "Personal" ? String(localized: "Personal") : name
    }
}

/// How a status looks: words, a symbol and a color, so it never relies on color alone.
struct AutomationStatusStyle: Equatable {
    let label: String
    let symbol: String
    let color: Color

    init(_ state: AutomationState) {
        switch state {
        case .approval: (label, symbol, color) = (String(localized: "Needs your approval"), "hand.raised.fill", AdaTheme.gold2)
        case .running: (label, symbol, color) = (String(localized: "Running"), "arrow.triangle.2.circlepath", AdaTheme.accent)
        case .paused: (label, symbol, color) = (String(localized: "Paused"), "pause.circle.fill", AdaTheme.danger)
        case .off: (label, symbol, color) = (String(localized: "Off"), "moon.zzz.fill", AdaTheme.secondaryText)
        case .on: (label, symbol, color) = (String(localized: "On"), "checkmark.circle.fill", AdaTheme.accent)
        }
    }

    init(_ status: AutomationRun.Status) {
        switch status {
        case .running: (label, symbol, color) = (String(localized: "Running"), "arrow.triangle.2.circlepath", AdaTheme.accent)
        case .complete: (label, symbol, color) = (String(localized: "Done"), "checkmark.circle.fill", AdaTheme.accent)
        case .failed: (label, symbol, color) = (String(localized: "Failed"), "xmark.octagon.fill", AdaTheme.danger)
        case .skipped: (label, symbol, color) = (String(localized: "Skipped"), "forward.end.circle.fill", AdaTheme.secondaryText)
        }
    }
}

/// A small capsule with a status's symbol and words.
struct AutomationStatusChip: View {
    let style: AutomationStatusStyle

    var body: some View {
        Label {
            Text(style.label)
        } icon: {
            Image(systemName: style.symbol)
        }
        .labelStyle(.titleAndIcon)
        .font(.caption.weight(.semibold))
        .foregroundStyle(style.color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(style.color.opacity(0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(style.color.opacity(0.28), lineWidth: 1))
        .fixedSize()
    }
}
