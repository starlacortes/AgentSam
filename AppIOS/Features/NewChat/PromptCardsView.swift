import SwiftUI

/// Lists, adds, edits and deletes prompt cards. They are saved on the server, so they follow the
/// person to the web app too.
struct PromptCardsSheet: View {
    let model: NewChatModel
    var use: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editing: PromptCardDraft?

    var body: some View {
        NavigationStack {
            List {
                if model.cards.isEmpty {
                    ContentUnavailableView {
                        Label("No prompt cards yet", systemImage: "sparkles.rectangle.stack")
                            .font(AdaFont.title3)
                            .foregroundStyle(AdaTheme.bright)
                    } description: {
                        Text("Save prompts you use often. Open them from the cards button on a new chat, or the + menu on the web.")
                            .foregroundStyle(AdaTheme.secondaryText)
                    } actions: {
                        Button("Add a prompt card") { editing = PromptCardDraft() }
                            .buttonStyle(AdaPrimaryButtonStyle())
                    }
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(model.cards) { card in
                            Button {
                                use(card.text)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(card.title.isEmpty ? card.text : card.title)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(AdaTheme.bright)
                                        .lineLimit(2)
                                    Text(card.text)
                                        .font(.subheadline)
                                        .foregroundStyle(AdaTheme.secondaryText)
                                        .lineLimit(2)
                                }
                                .padding(.vertical, AdaSpace.xs)
                            }
                            .adaOpenRow()
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await model.deleteCard(card) }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    editing = PromptCardDraft(card)
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .tint(AdaTheme.accent)
                            }
                            .contextMenu {
                                Button { editing = PromptCardDraft(card) } label: { Label("Edit", systemImage: "pencil") }
                                Button(role: .destructive) { Task { await model.deleteCard(card) } } label: { Label("Delete", systemImage: "trash") }
                            }
                            .accessibilityAction(named: Text("Edit")) { editing = PromptCardDraft(card) }
                            .accessibilityAction(named: Text("Delete")) { Task { await model.deleteCard(card) } }
                        }
                    } footer: {
                        Text("Tap a card to use it. Swipe left to edit or delete.")
                            .foregroundStyle(AdaTheme.dim)
                    }
                }
            }
            .adaOpenList()
            .navigationTitle("Prompt cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editing = PromptCardDraft()
                    } label: {
                        Image(systemName: "plus")
                            .accessibilityLabel("Add a prompt card")
                    }
                    .disabled(model.cards.count >= 30)
                }
            }
            .sheet(item: $editing) { draft in
                PromptCardEditor(draft: draft) { title, text in
                    await model.saveCard(id: draft.cardID, title: title, text: text)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(AdaTheme.background)
    }
}

struct PromptCardDraft: Identifiable {
    /// Stable for `.sheet(item:)`, even for a card that isn't saved yet.
    let id = UUID()
    /// The saved card being edited, or nil for a new one.
    var cardID: UUID?
    var title = ""
    var text = ""

    init() {}

    init(_ card: PromptCard) {
        cardID = card.id
        title = card.title
        text = card.text
    }
}

private struct PromptCardEditor: View {
    let draft: PromptCardDraft
    let save: (String, String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var text: String
    @State private var saving = false
    @State private var saved = 0
    @FocusState private var focus: Field?

    private enum Field { case title, text }

    init(draft: PromptCardDraft, save: @escaping (String, String) async -> Bool) {
        self.draft = draft
        self.save = save
        _title = State(initialValue: draft.title)
        _text = State(initialValue: draft.text)
    }

    private var canSave: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !saving }

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("Weekly jobs summary", text: $title)
                        .focused($focus, equals: .title)
                        .submitLabel(.next)
                        .onSubmit { focus = .text }
                        .onChange(of: title) { _, value in if value.count > 80 { title = String(value.prefix(80)) } }
                }
                .listRowBackground(AdaTheme.field)
                Section {
                    TextField("What Ada should do", text: $text, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($focus, equals: .text)
                        .onChange(of: text) { _, value in if value.count > 4000 { text = String(value.prefix(4000)) } }
                } header: {
                    Text("Prompt")
                } footer: {
                    Text("Tapping the card puts this in the message box, ready to send or finish.")
                }
                .listRowBackground(AdaTheme.field)
            }
            .adaSettingsForm()
            .navigationTitle(draft.cardID == nil ? "New prompt card" : "Edit prompt card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            if await save(title.trimmingCharacters(in: .whitespacesAndNewlines), text) {
                                saved += 1
                                dismiss()
                            }
                            saving = false
                        }
                    }
                    .disabled(!canSave)
                    .fontWeight(.semibold)
                }
            }
            .onAppear { focus = draft.cardID == nil ? .title : .text }
        }
        .sensoryFeedback(.success, trigger: saved)
        .presentationBackground(AdaTheme.background)
    }
}
