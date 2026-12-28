import SwiftUI

/// Archived chats: out of the main list but still here to open, restore or delete,
/// until the retention the person chose runs out.
struct ArchivedChatsView: View {
    let library: ChatLibrary
    let list: ConversationListModel

    @State private var confirmingDelete: ConversationSummary?

    var body: some View {
        List {
            Section {
                retentionRow
            } footer: {
                Text("Archived chats keep their messages and files. After this long they are deleted for good. Project files and jobs are never touched.")
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            .listRowBackground(AdaTheme.panel)

            if let error = library.archivedError {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        AdaErrorMessage(message: error)
                        Button("Try again") { Task { await library.loadArchived() } }
                            .buttonStyle(AdaSecondaryButtonStyle())
                    }
                    .listRowBackground(Color.clear)
                }
            } else if library.archivedLoaded, library.archived.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No archived chats", systemImage: "archivebox")
                            .font(AdaFont.title3)
                            .foregroundStyle(AdaTheme.bright)
                    } description: {
                        Text("Swipe left on a chat to archive it. It leaves your list but stays here.")
                            .foregroundStyle(AdaTheme.secondaryText)
                    }
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("archived.empty")
                }
            } else {
                Section {
                    ForEach(library.archived) { conversation in
                        NavigationLink(value: conversation.id) {
                            VStack(alignment: .leading, spacing: 2) {
                                ChatRow(conversation: conversation, archived: true)
                                if let note = purgeNote(conversation) {
                                    note
                                        .font(.caption)
                                        .foregroundStyle(AdaTheme.dim)
                                        .padding(.leading, 22)
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                        .listRowBackground(AdaTheme.panel)
                        .listRowSeparatorTint(AdaTheme.line)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                Task { await library.restore(conversation, into: list) }
                            } label: {
                                Label("Restore", systemImage: "tray.and.arrow.up")
                            }
                            .tint(AdaTheme.accent)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                confirmingDelete = conversation
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(AdaTheme.danger)
                        }
                        .contextMenu {
                            Button {
                                Task { await library.restore(conversation, into: list) }
                            } label: {
                                Label("Restore to chats", systemImage: "tray.and.arrow.up")
                            }
                            Button(role: .destructive) {
                                confirmingDelete = conversation
                            } label: {
                                Label("Delete…", systemImage: "trash")
                            }
                        }
                        .accessibilityAction(named: Text("Restore")) {
                            Task { await library.restore(conversation, into: list) }
                        }
                        .accessibilityAction(named: Text("Delete")) { confirmingDelete = conversation }
                        .accessibilityIdentifier("archived.\(conversation.id.uuidString)")
                    }
                } header: {
                    AdaSectionLabel(text: "\(String(localized: "Archived")) · \(library.archived.count)")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .overlay {
            if library.isLoadingArchived, !library.archivedLoaded {
                ProgressView("Loading archived chats…")
                    .foregroundStyle(AdaTheme.secondaryText)
            }
        }
        .overlay(alignment: .bottom) {
            // An archive's Undo belongs to the chat list; here only restores, deletes and failures show.
            if let notice = library.notice, !notice.canUndo {
                ChatNoticeToast(notice: notice, dismiss: { library.clearNotice() })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: library.notice)
        .navigationTitle("Archived chats")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await library.loadArchived() }
        .task { await library.loadArchived() }
        .deleteConfirmation(for: $confirmingDelete) { conversation in
            Task { await library.delete(conversation, from: list) }
        }
        .sensoryFeedback(trigger: library.archived.count) { old, new in new < old ? .success : nil }
    }

    private var retentionRow: some View {
        Menu {
            ForEach(ArchiveSettings.choices, id: \.self) { days in
                Button {
                    Task { await library.setRetention(days) }
                } label: {
                    if library.settings?.retentionDays == days, library.settings?.configured == true {
                        Label(ArchiveSettings.label(for: days), systemImage: "checkmark")
                    } else {
                        Text(ArchiveSettings.label(for: days))
                    }
                }
            }
        } label: {
            HStack {
                Label("Keep archived chats for", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(AdaTheme.ink)
                Spacer()
                Text(library.settings?.configured == true ? ArchiveSettings.label(for: library.settings?.retentionDays) : String(localized: "Not set"))
                    .foregroundStyle(AdaTheme.accent2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AdaTheme.dim)
                    .accessibilityHidden(true)
            }
            .font(.body)
            .frame(minHeight: 44)
        }
        .accessibilityIdentifier("archived.retention")
    }

    private func purgeNote(_ conversation: ConversationSummary) -> Text? {
        guard let settings = library.settings, let archivedAt = conversation.archivedAt,
              let days = settings.daysLeft(archivedAt: archivedAt) else { return nil }
        return days <= 0 ? Text("Deleted today") : Text("Deleted in ^[\(days) day](inflect: true)")
    }
}

extension View {
    /// The "Delete this chat?" question, shared by the chat list and the archived list.
    func deleteConfirmation(for conversation: Binding<ConversationSummary?>, delete: @escaping (ConversationSummary) -> Void) -> some View {
        let title = conversation.wrappedValue.map { ChatGrouping.displayTitle($0.title) } ?? ""
        return alert(
            Text("Delete “\(title)”?"),
            isPresented: Binding(get: { conversation.wrappedValue != nil }, set: { if !$0 { conversation.wrappedValue = nil } }),
            presenting: conversation.wrappedValue
        ) { chat in
            Button("Delete", role: .destructive) { delete(chat) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its messages, files and photos are removed for good. This can't be undone. To keep it out of the way instead, archive it.")
        }
    }
}
