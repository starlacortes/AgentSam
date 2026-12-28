import SwiftUI

/// The cards on a new chat: the person's saved prompts, or three starters until they save some.
/// A tap puts the text in the composer; nothing is sent until they tap Send.
struct PromptCardStack: View {
    let cards: [PromptCard]
    let total: Int
    let canManage: Bool
    let use: (String) -> Void
    let manage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaSectionLabel(text: cards.isEmpty ? String(localized: "Try one") : String(localized: "Your prompt cards"))
                .accessibilityAddTraits(.isHeader)
            if cards.isEmpty {
                card(icon: "sparkles", title: String(localized: "Start with a question"), detail: String(localized: "Get a direct, concise answer."), text: String(localized: "What can you help me accomplish?"))
                card(icon: "macwindow", title: String(localized: "Build a web page"), detail: String(localized: "Ada builds it and shows you a live preview."), text: String(localized: "Build me a simple landing page for "))
                card(icon: "repeat", title: String(localized: "Teach Ada a routine"), detail: String(localized: "She remembers the steps and follows them next time."), text: String(localized: "Whenever I ask for "))
            } else {
                ForEach(cards) { prompt in
                    card(icon: "sparkles", title: prompt.title.isEmpty ? prompt.text : prompt.title, detail: prompt.text, text: prompt.text)
                }
            }
            if canManage {
                Button(action: manage) {
                    Label(manageTitle, systemImage: cards.isEmpty ? "plus" : "square.and.pencil")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AdaTheme.accent2)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("newChat.manageCards")
            }
        }
    }

    private var manageTitle: String {
        if total > cards.count { return String(localized: "All \(total) prompt cards") }
        return cards.isEmpty ? String(localized: "Save your own prompt cards") : String(localized: "Edit prompt cards")
    }

    private func card(icon: String, title: String, detail: String, text: String) -> some View {
        Button { use(text) } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(AdaTheme.accent)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AdaTheme.bright)
                        .lineLimit(2)
                    if detail != title {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(AdaTheme.secondaryText)
                            .lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .adaCard(cornerRadius: 16)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityHint(Text("Puts this in the message box"))
        .accessibilityIdentifier("newChat.card")
    }
}

private struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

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
                        Text("Save prompts you use often. They show on every new chat, here and on the web.")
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
                                .padding(.vertical, 4)
                            }
                            .listRowBackground(AdaTheme.panel)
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
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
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
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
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
