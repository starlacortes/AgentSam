import SwiftUI

/// Opens the form: a new automation (maybe from an idea), or changes to one.
struct AutomationEditorRequest: Identifiable {
    let id = UUID()
    var draft: AutomationDraft
    var editing: UUID?
    /// The chat it runs in now, which may be archived and so missing from the chat list.
    var chat: AutomationChatRef?
}

/// Makes or changes an automation: what Ada should do, when (in plain words, with one-tap
/// presets), and where it runs. The sentence at the top always says what will happen.
struct AutomationEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(NetworkMonitor.self) private var network
    @Bindable var model: AutomationsModel
    let request: AutomationEditorRequest
    @State private var draft: AutomationDraft
    @State private var saving = false
    @State private var error: String?
    @FocusState private var promptFocused: Bool

    init(model: AutomationsModel, request: AutomationEditorRequest) {
        self.model = model
        self.request = request
        _draft = State(initialValue: request.draft)
    }

    private var isNew: Bool { request.editing == nil }

    var body: some View {
        NavigationStack {
            Form {
                summarySection
                whatSection
                whenSection
                whereSection
                Section {
                    Label("Ada runs the prompt with her normal tools. Anything that changes something outside still asks you on an approval card.", systemImage: "checkmark.shield")
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
            .navigationTitle(isNew ? String(localized: "New automation") : String(localized: "Edit automation"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView().tint(AdaTheme.accent)
                    } else {
                        Button(isNew ? String(localized: "Create") : String(localized: "Save")) { Task { await save() } }
                            .fontWeight(.semibold)
                            .disabled(!draft.isReady || !network.isOnline)
                            .accessibilityIdentifier("automationForm.save")
                    }
                }
            }
            .task { await model.loadFormOptions() }
            .interactiveDismissDisabled(saving)
            .sensoryFeedback(.selection, trigger: draft.when)
            .sensoryFeedback(.selection, trigger: draft.days)
            .sensoryFeedback(.selection, trigger: draft.intervalMinutes)
        }
        .tint(AdaTheme.accent)
        .preferredColorScheme(.dark)
    }

    // MARK: Sections

    /// The plain sentence of what will happen, updated as the person picks.
    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "New automation") : draft.name)
                    .font(AdaFont.headline)
                    .foregroundStyle(AdaTheme.bright)
                    .lineLimit(2)
                Label(AutomationWording.when(draft), systemImage: symbol(for: draft.when))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AdaTheme.accent2)
                    .accessibilityIdentifier("automationForm.summary")
                Text(whereSummary)
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            if !network.isOnline {
                Label("You're offline. You can save when you're back.", systemImage: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            if let error {
                AdaErrorMessage(message: error)
            }
        }
        .listRowBackground(AdaTheme.panel)
    }

    private var whatSection: some View {
        Section {
            TextField("Name (optional)", text: $draft.name, prompt: Text("Morning digest"))
                .textInputAutocapitalization(.sentences)
                .onChange(of: draft.name) { _, name in
                    if name.count > 80 { draft.name = String(name.prefix(80)) }
                }
                .accessibilityLabel(Text("Name"))
                .accessibilityIdentifier("automationForm.name")
            TextField("What Ada should do", text: $draft.prompt, prompt: Text("Check my inbox for anything urgent and give me a short summary"), axis: .vertical)
                .lineLimit(3...10)
                .focused($promptFocused)
                .accessibilityLabel(Text("What Ada should do"))
                .accessibilityIdentifier("automationForm.prompt")
        } header: {
            AdaSectionLabel(text: String(localized: "What Ada should do"))
        } footer: {
            if draft.prompt.count > 3_600 {
                Text("\(4_000 - draft.prompt.count) characters left")
                    .foregroundStyle(draft.prompt.count > 4_000 ? AdaTheme.danger : AdaTheme.dim)
            }
        }
        .listRowBackground(AdaTheme.panel)
    }

    private var whenSection: some View {
        Section {
            // One tap for the common ones.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SchedulePreset.all) { preset in
                        ChoiceChip(title: preset.title, symbol: preset.symbol, selected: preset.matches(draft)) {
                            preset.apply(&draft)
                        }
                        .accessibilityIdentifier("automationForm.preset.\(preset.id)")
                    }
                }
                .padding(.vertical, 2)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

            Picker("Runs", selection: $draft.when) {
                Label("At a set time", systemImage: "clock").tag(AutomationDraft.When.time)
                Label("Repeating", systemImage: "repeat").tag(AutomationDraft.When.interval)
                Label("Only when I run it", systemImage: "hand.tap").tag(AutomationDraft.When.manual)
                if model.gmailConnected || draft.when == .gmail {
                    Label("When a new email arrives", systemImage: "envelope").tag(AutomationDraft.When.gmail)
                }
                Label("When its webhook is called", systemImage: "link").tag(AutomationDraft.When.webhook)
            }
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("automationForm.when")

            switch draft.when {
            case .time: timeControls
            case .interval: intervalControls
            case .gmail:
                TextField("Gmail search", text: $draft.query, prompt: Text(verbatim: "from:billing@example.com has:attachment"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                    .accessibilityIdentifier("automationForm.query")
            case .webhook:
                Text("You get a private address. Anything that sends a POST to it starts a run, with the request body attached. Keep the address secret.")
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
            case .manual:
                Text("It runs only when you tap Run now.")
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
            }
        } header: {
            AdaSectionLabel(text: String(localized: "When it runs"))
        } footer: {
            switch draft.when {
            case .time: Text("Times are in your time zone (\(TimeZone.current.localizedName(for: .generic, locale: .current) ?? TimeZone.current.identifier)).")
            case .gmail: Text("Checked every 5 minutes. It runs at most 6 times an hour.")
            default:
                if !model.gmailConnected {
                    Text("To run when an email arrives, connect Gmail in Ada's settings on the web.")
                }
            }
        }
        .listRowBackground(AdaTheme.panel)
    }

    @ViewBuilder
    private var timeControls: some View {
        DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
            .accessibilityIdentifier("automationForm.time")
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { dayPresetChips }
                VStack(alignment: .leading, spacing: 8) { dayPresetChips }
            }
            DayToggles(days: $draft.days)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var dayPresetChips: some View {
        ChoiceChip(title: String(localized: "Weekdays"), selected: Set(draft.days) == Set(AutomationDraft.weekdays)) { draft.days = AutomationDraft.weekdays }
        ChoiceChip(title: String(localized: "Weekends"), selected: Set(draft.days) == Set(AutomationDraft.weekends)) { draft.days = AutomationDraft.weekends }
        ChoiceChip(title: String(localized: "Every day"), selected: draft.days.isEmpty || draft.days.count == 7) { draft.days = [] }
    }

    private var intervalControls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(AutomationDraft.intervals, id: \.self) { minutes in
                ChoiceChip(title: AutomationWording.interval(minutes), selected: draft.intervalMinutes == minutes, fill: true) {
                    draft.intervalMinutes = minutes
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var whereSection: some View {
        Section {
            Picker("Where it runs", selection: $draft.workspace) {
                Text("Its own workspace").tag(AutomationDraft.Workspace.own)
                Text("In one of my chats").tag(AutomationDraft.Workspace.chat)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("automationForm.workspace")

            if draft.workspace == .own {
                Picker("Project", selection: $draft.projectName) {
                    ForEach(projects, id: \.self) { name in
                        Text(AutomationWording.projectName(name)).tag(name)
                    }
                }
            } else {
                Picker("Chat", selection: $draft.chatID) {
                    Text("Pick a chat").tag(UUID?.none)
                    ForEach(chatOptions, id: \.id) { chat in
                        Text(chat.title.isEmpty ? String(localized: "New conversation") : chat.title).tag(UUID?.some(chat.id))
                    }
                }
                .accessibilityIdentifier("automationForm.chat")
            }
        } header: {
            AdaSectionLabel(text: String(localized: "Where it runs"))
        } footer: {
            Text(draft.workspace == .own
                 ? String(localized: "It keeps its own files between runs, and sees this project’s shared files and your memory. Its chat stays out of your chat list.")
                 : String(localized: "It sees that chat’s messages and files, its project’s shared files and your memory. Each run appears in the chat, labeled as automatic."))
        }
        .listRowBackground(AdaTheme.panel)
    }

    // MARK: Helpers

    private var projects: [String] {
        var names = ["Personal"]
        for chat in model.chats where !names.contains(chat.projectName) { names.append(chat.projectName) }
        if !names.contains(draft.projectName) { names.append(draft.projectName) }
        return names
    }

    private var chatOptions: [(id: UUID, title: String)] {
        var options = model.chats.map { (id: $0.id, title: $0.title) }
        if let chat = request.chat, !options.contains(where: { $0.id == chat.id }) {
            options.insert((id: chat.id, title: chat.title), at: 0)
        }
        return options
    }

    private var whereSummary: String {
        switch draft.workspace {
        case .own: String(localized: "Its own workspace in \(AutomationWording.projectName(draft.projectName))")
        case .chat:
            if let id = draft.chatID, let chat = chatOptions.first(where: { $0.id == id }) {
                String(localized: "In the chat “\(chat.title)”")
            } else {
                String(localized: "Pick a chat")
            }
        }
    }

    private var timeBinding: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: draft.hour, minute: draft.minute, second: 0, of: Date()) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            draft.hour = parts.hour ?? 8
            draft.minute = parts.minute ?? 0
        }
    }

    private func symbol(for when: AutomationDraft.When) -> String {
        switch when {
        case .time: "clock"
        case .interval: "repeat"
        case .manual: "hand.tap"
        case .gmail: "envelope"
        case .webhook: "link"
        }
    }

    private func save() async {
        guard draft.isReady, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        if await model.save(draft, editing: request.editing) != nil {
            dismiss()
        } else {
            error = model.errorMessage
        }
    }
}

/// A one-tap schedule in plain words.
struct SchedulePreset: Identifiable {
    let id: String
    let symbol: String
    let when: AutomationDraft.When
    var hour = 8
    var minute = 0
    var days: [Int] = []
    var interval = 60

    var title: String {
        switch when {
        case .interval: AutomationWording.interval(interval)
        default: AutomationWording.schedule(ScheduleTime(hour: hour, minute: minute, weekdays: days))
        }
    }

    func matches(_ draft: AutomationDraft) -> Bool {
        guard draft.when == when else { return false }
        if when == .interval { return draft.intervalMinutes == interval }
        let draftDays = draft.days.count == 7 ? [] : Array(Set(draft.days)).sorted()
        return draft.hour == hour && draft.minute == minute && draftDays == days
    }

    func apply(_ draft: inout AutomationDraft) {
        draft.when = when
        if when == .interval {
            draft.intervalMinutes = interval
        } else {
            draft.hour = hour
            draft.minute = minute
            draft.days = days
        }
    }

    static let all: [SchedulePreset] = [
        SchedulePreset(id: "weekdays8", symbol: "briefcase", when: .time, hour: 8, days: AutomationDraft.weekdays),
        SchedulePreset(id: "daily7", symbol: "sunrise", when: .time, hour: 7, days: []),
        SchedulePreset(id: "monday9", symbol: "calendar", when: .time, hour: 9, days: [1]),
        SchedulePreset(id: "friday17", symbol: "checklist", when: .time, hour: 17, days: [5]),
        SchedulePreset(id: "hourly", symbol: "repeat", when: .interval, interval: 60),
    ]
}

/// A selectable capsule: emerald when chosen, with a checkmark so it doesn't rely on color.
struct ChoiceChip: View {
    let title: String
    var symbol: String?
    let selected: Bool
    var fill = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected {
                    Image(systemName: "checkmark").font(.caption.weight(.bold))
                } else if let symbol {
                    Image(systemName: symbol).font(.caption.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    // A chip in a row stays on one line, so the row moves to a column instead of breaking words.
                    .lineLimit(fill ? 2 : 1)
                    .fixedSize(horizontal: !fill, vertical: false)
                    .multilineTextAlignment(.leading)
            }
            .foregroundStyle(selected ? AdaTheme.onAccent : AdaTheme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: 40, alignment: .leading)
            .background(selected ? AdaTheme.accent : AdaTheme.field, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : AdaTheme.line2, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Seven round day toggles, Monday first, with the full day name for VoiceOver.
struct DayToggles: View {
    @Binding var days: [Int]
    @ScaledMetric private var side: CGFloat = 38

    var body: some View {
        let initials = AutomationWording.dayInitials()
        let names = AutomationWording.dayNames()
        HStack(spacing: 6) {
            ForEach(1...7, id: \.self) { day in
                let on = days.isEmpty || days.contains(day)
                Button {
                    toggle(day)
                } label: {
                    Text(initials[day - 1])
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(on ? AdaTheme.onAccent : AdaTheme.secondaryText)
                        .frame(width: side, height: side)
                        .background(on ? AdaTheme.accent : AdaTheme.field, in: Circle())
                        .overlay(Circle().strokeBorder(on ? Color.clear : AdaTheme.line2, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(Text(names[day - 1]))
                .accessibilityAddTraits(on ? [.isSelected] : [])
                .accessibilityIdentifier("automationForm.day.\(day)")
            }
        }
    }

    private func toggle(_ day: Int) {
        var current = days.isEmpty ? Array(1...7) : days
        if current.contains(day) {
            // Keep at least one day.
            guard current.count > 1 else { return }
            current.removeAll { $0 == day }
        } else {
            current.append(day)
        }
        current.sort()
        days = current.count == 7 ? [] : current
    }
}
