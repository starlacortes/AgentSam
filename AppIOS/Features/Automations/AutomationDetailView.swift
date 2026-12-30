import SwiftUI

/// One automation: its status and next run up top, Run now and Turn off within thumb reach,
/// approval cards its runs wait on, what it does and where, and the history of runs with Ada's answers.
struct AutomationDetailView: View {
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: AutomationsModel
    let automationID: UUID
    @State private var editor: AutomationEditorRequest?
    @State private var deleting: AutomationEntry?
    @State private var showAllRuns = false
    @State private var expandedRun: UUID?
    @State private var copiedHook = false
    @State private var revealHook = false

    private static let foldedRuns = 5

    var body: some View {
        Group {
            if let entry = model.entry(id: automationID) {
                content(entry)
            } else if model.isLoading || !model.hasLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("This automation was deleted.", systemImage: "trash")
                    .foregroundStyle(AdaTheme.secondaryText)
            }
        }
        .background(AdaTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.loadFull(id: automationID)
            while !Task.isCancelled {
                let running = model.entry(id: automationID)?.automation.isRunning == true
                try? await Task.sleep(for: .seconds(running ? 4 : 15))
                if Task.isCancelled { break }
                if network.isOnline { await model.loadFull(id: automationID) }
            }
        }
        .sheet(item: $editor) { request in
            AutomationEditorView(model: model, request: request)
        }
        // Haptics for changes come from the list underneath, which stays in the stack.
        .automationDeleteConfirmation($deleting, model: model) { dismiss() }
    }

    private func content(_ entry: AutomationEntry) -> some View {
        let automation = entry.automation
        let busy = model.busy.contains(entry.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: AdaSpace.xl) {
                header(entry)
                actions(entry, busy: busy)
                if !network.isOnline {
                    Label("You're offline. Changes wait until you're back.", systemImage: "wifi.slash")
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .accessibilityIdentifier("automation.offline")
                } else if let message = model.errorMessage {
                    AdaErrorMessage(message: message)
                }
                if !entry.pending.isEmpty { approvals(entry, busy: busy) }
                facts(entry)
                if let token = automation.trigger?.token, automation.trigger?.kind == .webhook {
                    webhook(token)
                }
                runs(entry)
                deleteButton(entry)
            }
            .padding(.horizontal, AdaSpace.gutter)
            .padding(.vertical, AdaSpace.l)
            .frame(maxWidth: AdaTheme.readingWidth)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await model.loadFull(id: automationID) }
        .navigationTitle(automation.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") {
                    editor = AutomationEditorRequest(draft: AutomationDraft(automation), editing: automation.id, chat: entry.chat)
                }
                .disabled(!network.isOnline)
                .accessibilityIdentifier("automation.edit")
            }
        }
    }

    // MARK: Sections

    private func header(_ entry: AutomationEntry) -> some View {
        let automation = entry.automation
        let style = AutomationStatusStyle(entry.state)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                AutomationStatusChip(style: style)
                    .accessibilityIdentifier("automation.status")
                Spacer()
                if automation.isRunning {
                    Text("Ada is working on it…")
                        .font(.caption)
                        .foregroundStyle(AdaTheme.secondaryText)
                }
            }
            Text(automation.name)
                .font(AdaFont.title2)
                .foregroundStyle(AdaTheme.bright)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Label(AutomationWording.when(automation), systemImage: "clock")
                .font(.headline)
                .foregroundStyle(AdaTheme.ink)
            if let next = automation.nextRunAt {
                Label {
                    Text("Next run \(AutomationWording.relative(next)) · \(AutomationWording.moment(next))")
                } icon: {
                    Image(systemName: "calendar.badge.clock")
                }
                .font(.subheadline)
                .foregroundStyle(AdaTheme.secondaryText)
            } else if automation.isOff {
                Label("Turned off. It runs only when you tap Run now.", systemImage: "moon.zzz")
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            if automation.isPaused {
                Label {
                    Text("Paused after \(automation.failures) failed runs in a row. Turn it on to try again.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AdaTheme.danger)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [style.color.opacity(0.10), AdaTheme.panel], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(style.color.opacity(0.28), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func actions(_ entry: AutomationEntry, busy: Bool) -> some View {
        let automation = entry.automation
        let turnOn = automation.isOff || automation.isPaused
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { runButton(entry, busy: busy); switchButton(entry, turnOn: turnOn, busy: busy) }
            VStack(spacing: 10) { runButton(entry, busy: busy); switchButton(entry, turnOn: turnOn, busy: busy) }
        }
    }

    private func runButton(_ entry: AutomationEntry, busy: Bool) -> some View {
        Button {
            Task { await model.runNow(entry.id) }
        } label: {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(AdaTheme.onAccent) } else { Image(systemName: "play.fill") }
                Text("Run now")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AdaPrimaryButtonStyle())
        .disabled(busy || !network.isOnline || entry.automation.isRunning)
        .accessibilityIdentifier("automation.run")
        .accessibilityHint(Text("Ada runs the prompt once now, even while it's turned off."))
    }

    private func switchButton(_ entry: AutomationEntry, turnOn: Bool, busy: Bool) -> some View {
        Button {
            Task { await model.setOn(entry.id, turnOn) }
        } label: {
            Label(turnOn ? String(localized: "Turn on") : String(localized: "Turn off"), systemImage: turnOn ? "power" : "pause.fill")
                .frame(maxWidth: .infinity)
                .frame(minHeight: 32)
        }
        .buttonStyle(AdaSecondaryButtonStyle())
        .disabled(busy || !network.isOnline)
        .accessibilityIdentifier("automation.switch")
    }

    private func approvals(_ entry: AutomationEntry, busy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaSectionLabel(text: String(localized: "Waiting for your approval"))
            ForEach(entry.pending) { action in
                ActionCardView(action: action, busy: busy || !network.isOnline) { approve in
                    Task { await model.decide(action, approve: approve, automationID: entry.id) }
                }
            }
        }
    }

    private func facts(_ entry: AutomationEntry) -> some View {
        let automation = entry.automation
        return VStack(alignment: .leading, spacing: 14) {
            AdaSectionLabel(text: String(localized: "What Ada does"))
            Text(automation.prompt)
                .font(.body)
                .foregroundStyle(AdaTheme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Divider().overlay(AdaTheme.lineSoft)
            fact(symbol: "folder", title: String(localized: "Where"), value: AutomationWording.workspace(entry) + (entry.chat?.archived == true ? " · " + String(localized: "archived") : ""))
            fact(symbol: "brain", title: String(localized: "Sees"), value: automation.workspace == .own
                 ? String(localized: "Its own files, the project’s shared files, your memory and connections")
                 : String(localized: "The chat’s messages and files, the project’s shared files, your memory and connections"))
            if let chat = entry.chat, !chat.own {
                NavigationLink(value: chat.id) {
                    Label("Open chat", systemImage: "bubble.left.and.bubble.right")
                }
                .buttonStyle(AdaSecondaryButtonStyle())
                .accessibilityIdentifier("automation.openChat")
            }
        }
        // Sits straight on the background, like a reply: the facts read as content, not a box.
    }

    private func fact(symbol: String, title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(AdaTheme.accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(AdaTheme.dim)
                Text(value).font(.subheadline).foregroundStyle(AdaTheme.ink).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func webhook(_ token: String) -> some View {
        let address = (model.api as? AdaAPIClient)?.baseURL.appendingPathComponent("api/hooks/\(token)").absoluteString ?? "/api/hooks/\(token)"
        return VStack(alignment: .leading, spacing: 10) {
            AdaSectionLabel(text: String(localized: "Webhook address"))
            Text(revealHook ? address : String(address.prefix(max(0, address.count - 56))) + String(repeating: "•", count: 12))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(AdaTheme.ink)
                .textSelection(.enabled)
                .lineLimit(revealHook ? nil : 1)
                .accessibilityLabel(revealHook ? Text(address) : Text("Webhook address hidden"))
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = address
                    copiedHook = true
                    Task { try? await Task.sleep(for: .seconds(1.6)); copiedHook = false }
                } label: {
                    Label(copiedHook ? String(localized: "Copied") : String(localized: "Copy"), systemImage: copiedHook ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(AdaSecondaryButtonStyle())
                .sensoryFeedback(.success, trigger: copiedHook) { _, new in new }
                Button(revealHook ? String(localized: "Hide") : String(localized: "Show")) { revealHook.toggle() }
                    .buttonStyle(AdaSecondaryButtonStyle())
            }
            Text("Anything that sends a POST to this address starts a run. Keep it secret.")
                .font(.caption)
                .foregroundStyle(AdaTheme.dim)
        }
        .padding(16)
        .adaCard()
    }

    private func runs(_ entry: AutomationEntry) -> some View {
        let all = entry.automation.runs
        let shown = showAllRuns ? all : Array(all.prefix(Self.foldedRuns))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                AdaSectionLabel(text: String(localized: "Runs"))
                Spacer()
                if !all.isEmpty { RunTally(runs: all) }
            }
            if all.isEmpty {
                Text("No runs yet. Tap Run now to try it.")
                    .font(.callout)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .adaCard(cornerRadius: 14)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, run in
                        if index > 0 { Divider().overlay(AdaTheme.line) }
                        AutomationRunRow(run: run, expanded: expandedRun == run.id) {
                            withAnimation(.snappy) { expandedRun = expandedRun == run.id ? nil : run.id }
                        }
                    }
                }
                .adaCard(cornerRadius: 14)
                if all.count > Self.foldedRuns {
                    Button(showAllRuns ? String(localized: "Show fewer runs") : String(localized: "Show all \(all.count) runs")) {
                        withAnimation(.snappy) { showAllRuns.toggle() }
                    }
                    .buttonStyle(AdaSecondaryButtonStyle())
                    .accessibilityIdentifier("automation.allRuns")
                }
            }
        }
    }

    private func deleteButton(_ entry: AutomationEntry) -> some View {
        Button(role: .destructive) {
            deleting = entry
        } label: {
            Label("Delete automation", systemImage: "trash")
                .font(.body.weight(.semibold))
                .foregroundStyle(AdaTheme.danger)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(AdaTheme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AdaTheme.danger.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!network.isOnline || model.busy.contains(entry.id))
        .padding(.top, 8)
        .accessibilityIdentifier("automation.delete")
    }
}

/// Small colored squares for the latest runs, newest on the right, so a streak of failures stands out.
private struct RunTally: View {
    let runs: [AutomationRun]

    var body: some View {
        let recent = Array(runs.prefix(10).reversed())
        HStack(spacing: 3) {
            ForEach(recent) { run in
                RoundedRectangle(cornerRadius: 2)
                    .fill(AutomationStatusStyle(run.status).color.opacity(run.status == .skipped ? 0.5 : 0.9))
                    .frame(width: 7, height: 12)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(summary))
    }

    private var summary: String {
        let recent = runs.prefix(10)
        let done = recent.filter { $0.status == .complete }.count
        let failed = recent.filter { $0.status == .failed }.count
        return String(localized: "Last \(recent.count) runs: \(done) done, \(failed) failed")
    }
}

/// One run: when, why, how it ended, and a preview of the answer. Tap to read the whole answer.
struct AutomationRunRow: View {
    let run: AutomationRun
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let style = AutomationStatusStyle(run.status)
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 11) {
                    Image(systemName: style.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(style.color)
                        .frame(width: 22)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(AutomationWording.moment(run.startedAt))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AdaTheme.bright)
                            Text(verbatim: "·").foregroundStyle(AdaTheme.dim)
                            Text(style.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(style.color)
                        }
                        Text(AutomationWording.reason(run.reason))
                            .font(.caption)
                            .foregroundStyle(AdaTheme.dim)
                        if !expanded {
                            Text(summary)
                                .font(.footnote)
                                .foregroundStyle(AdaTheme.secondaryText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AdaTheme.dim)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            .accessibilityHint(expanded ? Text("Hides Ada's answer.") : Text("Shows Ada's whole answer."))

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    if let event = run.event, !event.isEmpty {
                        (Text("What set it off: ").bold() + Text(event))
                            .font(.footnote)
                            .foregroundStyle(AdaTheme.secondaryText)
                    }
                    if let note = run.note, !note.isEmpty {
                        Text(AutomationWording.note(note))
                            .font(.footnote)
                            .foregroundStyle(run.status == .failed ? AdaTheme.danger : AdaTheme.secondaryText)
                    }
                    if let output = run.output, !output.isEmpty {
                        MarkdownView(source: output)
                            .textSelection(.enabled)
                    } else if run.status == .running {
                        Text("Ada is working on it…")
                            .font(.footnote)
                            .foregroundStyle(AdaTheme.secondaryText)
                    }
                    if !run.files.isEmpty {
                        Label(run.files.joined(separator: ", "), systemImage: "doc")
                            .font(.caption)
                            .foregroundStyle(AdaTheme.secondaryText)
                    }
                    if let chatID = run.chatID, run.responseID != nil {
                        NavigationLink(value: chatID) {
                            Label("Open this run in its chat", systemImage: "arrow.up.forward.square")
                                .font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(AdaTheme.accent2)
                    }
                }
                .padding(.leading, 33)
            }
        }
        .padding(14)
    }

    private var summary: String {
        if run.status == .running { return String(localized: "Ada is working on it…") }
        if let note = run.note, !note.isEmpty { return AutomationWording.note(note) }
        let text = AutomationWording.preview(run.output)
        return text.isEmpty ? String(localized: "No answer.") : text
    }
}
