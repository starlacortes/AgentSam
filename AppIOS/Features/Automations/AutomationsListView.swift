import SwiftUI

/// Everything Ada does without being asked, at a glance: what each automation does, its status,
/// when it runs next and how its last run went. Swipe a row to run, pause or delete it.
struct AutomationsListView: View {
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var model: AutomationsModel
    @State private var editor: AutomationEditorRequest?
    @State private var deleting: AutomationEntry?

    var body: some View {
        List {
            if !network.isOnline {
                Section {
                    Label("You're offline. Automations still run on the server and will refresh when you're back.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("automations.offline")
                }
            } else if let message = model.errorMessage {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        AdaErrorMessage(message: message)
                        if !model.hasLoaded {
                            Button("Try again") { Task { await model.refresh() } }
                                .buttonStyle(AdaSecondaryButtonStyle())
                                .accessibilityIdentifier("automations.retry")
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }

            if model.waitingApprovals > 0 {
                Section {
                    Label {
                        Text(model.waitingApprovals == 1
                             ? String(localized: "An automatic run is waiting for your approval.")
                             : String(localized: "\(model.waitingApprovals) automatic runs are waiting for your approval."))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AdaTheme.bright)
                    } icon: {
                        Image(systemName: "hand.raised.fill").foregroundStyle(AdaTheme.gold2)
                    }
                    .listRowBackground(AdaTheme.gold.opacity(0.12))
                    .accessibilityIdentifier("automations.waiting")
                }
            }

            if model.hasLoaded, model.entries.isEmpty {
                Section {
                    AutomationsEmptyState { template in
                        editor = AutomationEditorRequest(draft: template?.draft ?? AutomationDraft())
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                }
            } else {
                Section {
                    ForEach(model.sorted) { entry in
                        NavigationLink(value: AutomationRoute.detail(entry.id)) {
                            AutomationRow(entry: entry, busy: model.busy.contains(entry.id))
                        }
                        .listRowBackground(AdaTheme.panel)
                        .listRowSeparatorTint(AdaTheme.line)
                        .accessibilityIdentifier("automation.\(entry.automation.name)")
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                Task { await model.runNow(entry.id) }
                            } label: {
                                Label("Run now", systemImage: "play.fill")
                            }
                            .tint(AdaTheme.accent.opacity(0.85))
                            .disabled(!network.isOnline || entry.automation.isRunning)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleting = entry
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(!network.isOnline)
                            toggleButton(entry)
                        }
                        .contextMenu { menu(entry) }
                    }
                } header: {
                    if !model.entries.isEmpty {
                        AdaSectionLabel(text: String(localized: "Work Ada does without being asked"))
                    }
                } footer: {
                    if !model.entries.isEmpty {
                        Text("Swipe right to run one now, or left to turn it off or delete it.")
                            .font(.caption)
                            .foregroundStyle(AdaTheme.dim)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .overlay {
            if !model.hasLoaded, model.isLoading || model.errorMessage == nil, network.isOnline {
                ProgressView("Loading automations…")
                    .foregroundStyle(AdaTheme.secondaryText)
            }
        }
        .navigationTitle("Automations")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editor = AutomationEditorRequest(draft: AutomationDraft())
                } label: {
                    Image(systemName: "plus")
                        .accessibilityLabel("New automation")
                }
                .disabled(!network.isOnline)
                .accessibilityIdentifier("automations.new")
            }
        }
        .refreshable { await model.refresh() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.refresh(quiet: model.hasLoaded)
            // Keep the list current while it is on screen, like the web page, faster while a run is going.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(model.anyRunning ? 5 : 15))
                if Task.isCancelled { break }
                if network.isOnline { await model.refresh(quiet: true) }
            }
        }
        .onChange(of: network.isOnline) { _, online in
            if online { Task { await model.refresh(quiet: true) } }
        }
        .sheet(item: $editor) { request in
            AutomationEditorView(model: model, request: request)
        }
        .automationDeleteConfirmation($deleting, model: model)
        .sensoryFeedback(.success, trigger: model.successCount)
        .sensoryFeedback(.error, trigger: model.failureCount)
    }

    @ViewBuilder
    private func toggleButton(_ entry: AutomationEntry) -> some View {
        let turnOn = entry.automation.isOff || entry.automation.isPaused
        Button {
            Task { await model.setOn(entry.id, turnOn) }
        } label: {
            if turnOn {
                Label("Turn on", systemImage: "power")
            } else {
                Label("Turn off", systemImage: "pause.fill")
            }
        }
        .tint(turnOn ? AdaTheme.accent.opacity(0.7) : Color(hex: 0x4A5B51))
        .disabled(!network.isOnline)
    }

    @ViewBuilder
    private func menu(_ entry: AutomationEntry) -> some View {
        Button {
            Task { await model.runNow(entry.id) }
        } label: {
            Label("Run now", systemImage: "play.fill")
        }
        .disabled(!network.isOnline || entry.automation.isRunning)
        Button {
            editor = AutomationEditorRequest(draft: AutomationDraft(entry.automation), editing: entry.id)
        } label: {
            Label("Edit", systemImage: "pencil")
        }
        .disabled(!network.isOnline)
        toggleButton(entry)
        Divider()
        Button(role: .destructive) {
            deleting = entry
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(!network.isOnline)
    }
}

/// One automation in the list: a status badge, its name, when it runs, its next run and last result.
struct AutomationRow: View {
    let entry: AutomationEntry
    var busy = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var badge: CGFloat = 40

    private var automation: Automation { entry.automation }
    private var style: AutomationStatusStyle { AutomationStatusStyle(entry.state) }

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            if !typeSize.isAccessibilitySize {
                statusBadge
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(automation.name)
                    .font(AdaFont.headline)
                    .foregroundStyle(AdaTheme.bright)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                Label {
                    Text(AutomationWording.when(automation))
                } icon: {
                    Image(systemName: whenSymbol)
                }
                .font(.subheadline)
                .foregroundStyle(AdaTheme.ink)
                .lineLimit(2)

                if entry.state != .on || typeSize.isAccessibilitySize {
                    AutomationStatusChip(style: style)
                }
                glanceLine
            }
            Spacer(minLength: 0)
            if busy {
                ProgressView().tint(AdaTheme.accent)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var statusBadge: some View {
        ZStack {
            Circle().fill(style.color.opacity(0.14))
            Circle().strokeBorder(style.color.opacity(0.35), lineWidth: 1)
            if entry.state == .running {
                RunningDot()
            } else {
                Image(systemName: style.symbol)
                    .font(.system(size: badge * 0.42, weight: .semibold))
                    .foregroundStyle(style.color)
            }
        }
        .frame(width: badge, height: badge)
        .accessibilityHidden(true)
    }

    private var whenSymbol: String {
        if automation.schedule?.at != nil { return "clock" }
        if automation.schedule != nil { return "repeat" }
        switch automation.trigger?.kind {
        case .gmail: return "envelope"
        case .webhook: return "link"
        case nil: return "hand.tap"
        }
    }

    /// "✓ Done 2 hours ago · Next in 3 hours", so the last result and next run read in one look.
    @ViewBuilder
    private var glanceLine: some View {
        let last = automation.lastFinishedRun
        let parts = Group {
            if let last {
                let lastStyle = AutomationStatusStyle(last.status)
                Label {
                    Text(verbatim: "\(lastStyle.label) \(AutomationWording.relative(last.finishedAt ?? last.startedAt))")
                } icon: {
                    Image(systemName: lastStyle.symbol)
                }
                .foregroundStyle(lastStyle.color)
            } else if !automation.isRunning {
                Text("No runs yet")
                    .foregroundStyle(AdaTheme.dim)
            }
            if let next = automation.nextRunAt {
                Label {
                    Text("Next \(AutomationWording.relative(next))")
                } icon: {
                    Image(systemName: "calendar.badge.clock")
                }
                .foregroundStyle(AdaTheme.secondaryText)
            }
        }
        .font(.caption.weight(.medium))
        .labelStyle(GlanceLabelStyle())

        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) { parts }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { parts }
                VStack(alignment: .leading, spacing: 4) { parts }
            }
        }
    }

    private var accessibilityText: Text {
        var words = [automation.name, style.label, AutomationWording.when(automation)]
        if let next = automation.nextRunAt {
            words.append(String(localized: "Next run \(AutomationWording.relative(next))"))
        }
        if let last = automation.lastFinishedRun {
            words.append(String(localized: "Last run \(AutomationStatusStyle(last.status).label), \(AutomationWording.relative(last.finishedAt ?? last.startedAt))"))
        } else {
            words.append(String(localized: "No runs yet"))
        }
        if entry.waitingApprovals > 0 {
            words.append(String(localized: "\(entry.waitingApprovals) waiting for your approval"))
        }
        return Text(words.joined(separator: ". "))
    }
}

private struct GlanceLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// Shown before the first automation: what they are for, and ideas that fill in the form.
struct AutomationsEmptyState: View {
    let create: (AutomationTemplate?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(AdaTheme.gold2)
                    .accessibilityHidden(true)
                Text("Let Ada work while you don't")
                    .font(AdaFont.title2)
                    .foregroundStyle(AdaTheme.bright)
                Text("An automation is a prompt Ada runs on a schedule, when an email arrives, or when you tap Run now. Every answer is kept here.")
                    .font(.callout)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AdaSectionLabel(text: String(localized: "Start from an idea"))
            VStack(spacing: 10) {
                ForEach(AutomationTemplate.all) { template in
                    Button { create(template) } label: {
                        AutomationTemplateCard(template: template)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("automations.template.\(template.id)")
                }
            }
            Button {
                create(nil)
            } label: {
                Label("Start from scratch", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(AdaPrimaryButtonStyle())
            .accessibilityIdentifier("automations.emptyCreate")
            Text("You can also ask Ada in any chat, like “every weekday at 8, summarize my inbox”.")
                .font(.footnote)
                .foregroundStyle(AdaTheme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }
}

struct AutomationTemplateCard: View {
    let template: AutomationTemplate

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: template.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AdaTheme.accent)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(template.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AdaTheme.bright)
                Text(AutomationWording.when(template.draft))
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AdaTheme.dim)
                .accessibilityHidden(true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaCard(cornerRadius: 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Fills in a new automation you can change before saving."))
    }
}

/// A starting point for a new automation.
struct AutomationTemplate: Identifiable {
    let id: String
    let symbol: String
    let name: String
    let draft: AutomationDraft

    static var all: [AutomationTemplate] {
        func draft(_ name: String, _ prompt: String, _ change: (inout AutomationDraft) -> Void) -> AutomationDraft {
            var draft = AutomationDraft()
            draft.name = name
            draft.prompt = prompt
            change(&draft)
            return draft
        }
        return [
            AutomationTemplate(
                id: "morning", symbol: "sun.horizon", name: String(localized: "Morning briefing"),
                draft: draft(String(localized: "Morning briefing"), String(localized: "Look at my calendar and inbox for today and give me a short briefing: meetings, anything urgent, and what to prepare.")) {
                    $0.when = .time; $0.hour = 8; $0.minute = 0; $0.days = AutomationDraft.weekdays
                }
            ),
            AutomationTemplate(
                id: "inbox", symbol: "tray.full", name: String(localized: "Inbox check"),
                draft: draft(String(localized: "Inbox check"), String(localized: "Check my inbox for anything urgent and give me a short summary.")) {
                    $0.when = .interval; $0.intervalMinutes = 360
                }
            ),
            AutomationTemplate(
                id: "weekly", symbol: "calendar", name: String(localized: "Weekly recap"),
                draft: draft(String(localized: "Weekly recap"), String(localized: "Summarize what I worked on this week and list open loops for next week.")) {
                    $0.when = .time; $0.hour = 17; $0.minute = 0; $0.days = [5]
                }
            ),
        ]
    }
}

extension View {
    /// Asks before deleting, and says what goes with it.
    func automationDeleteConfirmation(_ entry: Binding<AutomationEntry?>, model: AutomationsModel, deleted: @escaping () -> Void = {}) -> some View {
        confirmationDialog(
            Text("Delete “\(entry.wrappedValue?.automation.name ?? "")”?"),
            isPresented: Binding(get: { entry.wrappedValue != nil }, set: { if !$0 { entry.wrappedValue = nil } }),
            titleVisibility: .visible,
            presenting: entry.wrappedValue
        ) { target in
            Button("Delete", role: .destructive) {
                Task {
                    if await model.delete(target.id) { deleted() }
                }
            }
            .accessibilityIdentifier("automation.confirmDelete")
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text(target.automation.workspace == .own
                 ? String(localized: "Its run history and its own chat are deleted too.")
                 : String(localized: "Its run history is deleted. The chat it runs in stays."))
        }
    }
}
