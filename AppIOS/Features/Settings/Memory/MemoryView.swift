import SwiftUI

/// Settings › Memory: facts Ada keeps word for word, "forget anything about…", what earlier answers
/// covered, and the running summary, with memory on or off.
struct MemoryView: View {
    @Bindable var model: MemoryModel

    @State private var newFact = ""
    @State private var forgetAbout = ""
    @State private var editing: PinnedMemory?
    @State private var editText = ""
    @State private var showAllCovered = false
    @FocusState private var focus: Field?

    private enum Field { case fact, forget }
    private static let coveredShown = 8

    var body: some View {
        Form {
            Section {
                Text(settingsText("What Ada remembers across your chats. Everything here can be changed or forgotten."))
                    .font(.callout)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }

            if let memory = model.memory {
                loaded(memory)
            } else if let error = model.errorMessage {
                ContentUnavailableView {
                    Label(settingsText("Couldn't load memory"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(settingsText("Try again")) { Task { await model.refresh() } }
                        .buttonStyle(AdaSecondaryButtonStyle())
                }
                .listRowBackground(Color.clear)
            } else {
                HStack {
                    Spacer()
                    ProgressView(settingsText("Loading memory…"))
                        .tint(AdaTheme.secondaryText)
                        .foregroundStyle(AdaTheme.secondaryText)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .navigationTitle(Text(settingsText("Memory")))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .sensoryFeedback(.success, trigger: model.successCount)
        .alert(settingsText("Edit this fact"), isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { item in
            TextField(settingsText("Fact"), text: $editText, axis: .vertical)
                .accessibilityIdentifier("memory.editField")
            Button(settingsText("Cancel"), role: .cancel) {}
            Button(settingsText("Save")) {
                let text = editText
                Task { await model.edit(item, to: text) }
            }
            .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .accessibilityIdentifier("memory.screen")
    }

    @ViewBuilder
    private func loaded(_ memory: WorkspaceMemory) -> some View {
        Section {
            Toggle(isOn: Binding(get: { memory.enabled }, set: { on in Task { await model.setEnabled(on) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(settingsText("Workspace memory")).foregroundStyle(AdaTheme.ink)
                    Text(settingsText("A short summary shared across your chats."))
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                }
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("memory.enabled")
        } footer: {
            Text(settingsText("Turning it off stops new memories from being recorded. It doesn't delete what's already there."))
        }
        .listRowBackground(AdaTheme.panel)

        Section {
            if memory.pinned.isEmpty {
                Text(settingsText("Nothing yet."))
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            ForEach(memory.pinned) { item in
                Text(item.text)
                    .foregroundStyle(AdaTheme.ink)
                    .padding(.vertical, 2)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            Task { await model.remove(item) }
                        } label: {
                            Label(settingsText("Remove"), systemImage: "trash")
                        }
                        Button {
                            editText = item.text
                            editing = item
                        } label: {
                            Label(settingsText("Edit"), systemImage: "pencil")
                        }
                        .tint(AdaTheme.accent)
                    }
                    .contextMenu {
                        Button {
                            editText = item.text
                            editing = item
                        } label: {
                            Label(settingsText("Edit"), systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            Task { await model.remove(item) }
                        } label: {
                            Label(settingsText("Remove"), systemImage: "trash")
                        }
                    }
                    .accessibilityIdentifier("memory.fact")
            }
            HStack(spacing: 10) {
                TextField(settingsText("Something Ada should always know"), text: $newFact, axis: .vertical)
                    .focused($focus, equals: .fact)
                    .submitLabel(.done)
                    .onChange(of: newFact) { _, text in
                        if text.count > MemoryModel.maxFactLength { newFact = String(text.prefix(MemoryModel.maxFactLength)) }
                    }
                    .accessibilityIdentifier("memory.newFact")
                Button {
                    let text = newFact
                    Task { if await model.remember(text) { newFact = "" } }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(newFact.trimmingCharacters(in: .whitespaces).isEmpty ? AdaTheme.dim : AdaTheme.accent)
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking || newFact.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel(Text(settingsText("Remember")))
                .accessibilityIdentifier("memory.remember")
            }
        } header: {
            Text(settingsText("Remembered on request"))
        } footer: {
            Text(settingsText("Facts Ada keeps word for word. Ask her to remember or forget something in any chat, or change the list here. Swipe a fact to edit or remove it."))
        }
        .listRowBackground(AdaTheme.panel)

        Section {
            HStack(spacing: 10) {
                TextField(settingsText("Forget anything about…"), text: $forgetAbout)
                    .focused($focus, equals: .forget)
                    .submitLabel(.done)
                    .accessibilityIdentifier("memory.forgetField")
                Button(settingsText("Forget")) {
                    focus = nil
                    let topic = forgetAbout
                    Task { if await model.forget(about: topic) { forgetAbout = "" } }
                }
                .buttonStyle(AdaSecondaryButtonStyle())
                .disabled(model.isWorking || forgetAbout.trimmingCharacters(in: .whitespaces).count < 3)
                .accessibilityIdentifier("memory.forget")
            }
            if let note = model.forgetNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.accent2)
                    .accessibilityIdentifier("memory.forgetNote")
            }
        } footer: {
            Text(settingsText("Removes every fact, summary line and covered topic that mentions it."))
        }
        .listRowBackground(AdaTheme.panel)

        if memory.enabled {
            covered
        }

        Section {
            DisclosureGroup {
                Text(memory.markdown.isEmpty ? settingsText("Nothing yet.") : memory.markdown)
                    .font(.footnote.monospaced())
                    .foregroundStyle(AdaTheme.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(settingsText("Show what Ada remembers")).foregroundStyle(AdaTheme.ink)
            }
            .accessibilityIdentifier("memory.summary")
        } footer: {
            Text(Self.stats(memory))
        }
        .listRowBackground(AdaTheme.panel)

        if let error = model.errorMessage {
            Section { AdaErrorMessage(message: error) }
                .listRowBackground(AdaTheme.panel)
        }
    }

    static func stats(_ memory: WorkspaceMemory) -> String {
        let compactions = String(memory.compactionCount)
        let sources = String(memory.sources.count)
        return settingsText("\(compactions) compactions · \(sources) source exchanges")
    }

    @ViewBuilder
    private var covered: some View {
        let shown = showAllCovered ? model.coverage : Array(model.coverage.prefix(Self.coveredShown))
        Section {
            if model.coverage.isEmpty {
                Text(settingsText("Nothing covered yet."))
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            ForEach(shown) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.topic)
                        .foregroundStyle(AdaTheme.ink)
                    Text([entry.createdAt.formatted(.dateTime.month(.abbreviated).day()), entry.conversationTitle].joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .lineLimit(1)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        Task { await model.removeCoverage(entry) }
                    } label: {
                        Label(settingsText("Remove"), systemImage: "trash")
                    }
                }
            }
            if !showAllCovered, model.coverage.count > Self.coveredShown {
                let count = String(model.coverage.count)
                Button(settingsText("Show all \(count)")) { showAllCovered = true }
            }
        } header: {
            Text(settingsText("Covered topics"))
        } footer: {
            Text(settingsText("One line per substantive answer, so Ada can point back to it in a new chat instead of explaining it again."))
        }
        .listRowBackground(AdaTheme.panel)
    }
}
