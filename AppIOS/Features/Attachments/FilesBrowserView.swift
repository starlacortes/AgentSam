import QuickLook
import SwiftUI

/// Every file this chat can reach: the ones Ada wrote in it, and the project's files (including everything you
/// attached before). Tap to look at one; the + attaches a project file to your next message without uploading again.
struct FilesBrowserView: View {
    let library: AttachmentLibrary
    let tray: AttachmentTray?

    @Environment(\.dismiss) private var dismiss
    @State private var chatFiles: [String] = []
    @State private var projectFiles: [String] = []
    @State private var loading = true
    @State private var loadError: String?
    @State private var query = ""
    @State private var previewURL: URL?
    @State private var attachedCount = 0

    private func matches(_ names: [String]) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return names }
        return names.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        NavigationStack {
            List {
                if loading, chatFiles.isEmpty, projectFiles.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("Loading files…").tint(AdaTheme.secondaryText).foregroundStyle(AdaTheme.secondaryText)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                } else if let loadError, chatFiles.isEmpty, projectFiles.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't load files", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Try again") { Task { await load() } }
                            .buttonStyle(AdaSecondaryButtonStyle())
                    }
                    .listRowBackground(Color.clear)
                } else if chatFiles.isEmpty, projectFiles.isEmpty {
                    ContentUnavailableView {
                        Label("No files yet", systemImage: "tray")
                    } description: {
                        Text("Files you attach and files Ada makes show up here.")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    let chat = matches(chatFiles)
                    let project = matches(projectFiles)
                    if !chat.isEmpty {
                        Section {
                            ForEach(chat, id: \.self) { name in
                                row(fileID: name, path: name, attachable: false)
                            }
                        } header: {
                            sectionHeader(String(localized: "Made in this chat"), count: chat.count)
                        }
                    }
                    if !project.isEmpty {
                        Section {
                            ForEach(project, id: \.self) { path in
                                row(fileID: "project:\(path)", path: path, attachable: tray != nil)
                            }
                        } header: {
                            sectionHeader(library.projectName.map { String(localized: "Project · \($0)") } ?? String(localized: "Project files"), count: project.count)
                        } footer: {
                            if tray != nil {
                                Text("Tap + to send a project file with your next message.")
                                    .foregroundStyle(AdaTheme.dim)
                            }
                        }
                    }
                    if chat.isEmpty, project.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AdaTheme.background)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search files"))
            .refreshable { await load() }
            .navigationTitle("Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("files.done")
                }
            }
            .quickLookPreview($previewURL)
            .alert(
                String(localized: "Couldn't open the file"),
                isPresented: Binding(get: { library.openError != nil }, set: { if !$0 { library.openError = nil } }),
                presenting: library.openError
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
            .sensoryFeedback(.success, trigger: attachedCount)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(AdaTheme.background)
        .task { await load() }
        .accessibilityIdentifier("files.browser")
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(count, format: .number)
                .monospacedDigit()
                .foregroundStyle(AdaTheme.dim)
                .accessibilityLabel(String(localized: "\(count) files"))
        }
        .font(AdaFont.kicker)
        .foregroundStyle(AdaTheme.secondaryText)
    }

    private func row(fileID: String, path: String, attachable: Bool) -> some View {
        let name = AttachmentRules.displayName(ofFileID: path)
        let folder = AttachmentRules.folder(ofPath: path)
        let attached = tray?.items.contains { $0.uploadedID == fileID } ?? false
        return HStack(spacing: 12) {
            Button {
                Task { previewURL = await library.download(fileID) }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AdaTheme.accent.opacity(0.1))
                        if library.opening == fileID {
                            ProgressView().controlSize(.small).tint(AdaTheme.accent2)
                        } else {
                            Image(systemName: AttachmentRules.systemImage(for: name))
                                .foregroundStyle(AdaTheme.accent2)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                            .font(.body)
                            .foregroundStyle(AdaTheme.ink)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            FileBadge(name: name)
                            if let folder {
                                Label(folder, systemImage: "folder")
                                    .labelStyle(.titleAndIcon)
                                    .font(.caption)
                                    .foregroundStyle(AdaTheme.dim)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(folder.map { String(localized: "\(name), in \($0)") } ?? name)
            .accessibilityHint("Opens the file.")

            if attachable {
                Button {
                    if tray?.addExisting(projectPath: path) == true { attachedCount += 1 }
                } label: {
                    Image(systemName: attached ? "checkmark.circle.fill" : "plus.circle")
                        .font(.title2)
                        .foregroundStyle(attached ? AdaTheme.accent : AdaTheme.accent2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(attached || (tray?.remainingFiles ?? 0) == 0)
                .accessibilityLabel(attached ? String(localized: "\(name) is attached") : String(localized: "Attach \(name) to your message"))
                .accessibilityIdentifier("files.attach")
            }
        }
        .listRowBackground(AdaTheme.panel)
        .listRowSeparatorTint(AdaTheme.line)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files.row")
    }

    private func load() async {
        loading = true
        loadError = nil
        defer { loading = false }
        async let chat = library.chatFileNames()
        async let project = library.projectFileNames()
        do {
            let (chatNames, projectNames) = try await (chat, project)
            chatFiles = chatNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            projectFiles = projectNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } catch is CancellationError {
            return
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? String(localized: "Check your connection, then try again.")
        }
    }
}
