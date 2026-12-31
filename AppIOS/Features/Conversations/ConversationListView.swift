import SwiftUI

/// Screens the chat list opens besides a chat itself, which is pushed by its UUID.
enum ChatListRoute: Hashable {
    /// A chat that isn't saved yet. `token` makes each New chat its own screen.
    case newChat(project: String, token: UUID = UUID())
    /// Talk to Ada: a new chat that opens straight into voice mode.
    case voiceChat(project: String, token: UUID = UUID())
    /// Ask Ada from Siri or Shortcuts: a new chat that sends the question as soon as it opens.
    case ask(project: String, question: String, token: UUID = UUID())
    case archived
}

struct ConversationListView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(NetworkMonitor.self) private var network
    @State private var model: ConversationListModel
    @State private var library: ChatLibrary
    @State private var path = NavigationPath()
    /// Shares from other apps, by the new chat they open in.
    @State private var shares: [UUID: IncomingShare] = [:]
    @State private var query = ""
    /// The project chip chosen over the list; nil shows every project.
    @State private var projectFilter: String?
    @State private var renaming: ConversationSummary?
    @State private var renameText = ""
    @State private var confirmingDelete: ConversationSummary?
    @State private var namingProject = false
    @State private var newProjectName = ""
    /// The chat last opened, marked read again once the list catches up after it closes.
    @State private var lastOpened: UUID?
    /// Quick actions, links and the start screen chosen on first launch.
    @State private var router = AdaLaunchRouter.shared
    @State private var showingNotifications = false
    @State private var showingSettings = false
    @State private var push = PushNotifications.shared
    /// Automations, for the places row and the account menu; nil when the server has none.
    @State private var automations: AutomationsModel?

    let me: Me
    let client: any AdaAPIClientProtocol

    init(me: Me, client: any AdaAPIClientProtocol) {
        self.me = me
        self.client = client
        _model = State(initialValue: ConversationListModel(client: client))
        _library = State(initialValue: ChatLibrary(api: client as? any ChatListAPI))
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var projects: [(name: String, count: Int)] { ChatGrouping.projects(model.conversations) }
    private var shown: [ConversationSummary] {
        guard let projectFilter else { return model.conversations }
        return model.conversations.filter { ChatGrouping.projectName($0.projectName) == projectFilter }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                statusSection
                if searching {
                    searchResults
                } else if model.conversations.isEmpty, !model.isLoading, model.errorMessage == nil {
                    emptyState
                } else {
                    if projects.count > 1 {
                        ProjectFilterBar(projects: projects, selection: $projectFilter, total: model.conversations.count)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(ChatGrouping.byDay(shown)) { section in
                        Section {
                            ForEach(section.conversations) { conversation in
                                row(conversation)
                            }
                        } header: {
                            AdaSectionLabel(text: section.title)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
                placesSection
            }
            .adaOpenList()
            .animation(.default, value: model.conversations)
            .animation(.easeOut(duration: 0.2), value: projectFilter)
            .overlay {
                if model.isLoading, model.conversations.isEmpty, model.errorMessage == nil, !searching {
                    ProgressView("Loading conversations…")
                        .foregroundStyle(AdaTheme.secondaryText)
                }
            }
            .overlay(alignment: .bottom) { noticeToast }
            .animation(.spring(duration: 0.3), value: library.notice)
            .navigationTitle("Ada")
            .automationsScreens(model: automations)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Text("Search chats"))
            .toolbar { toolbar }
            .navigationDestination(for: UUID.self) { id in
                ConversationView(
                    conversationID: id,
                    client: client,
                    authenticationFailed: { appModel.authenticationFailed() },
                    replyCompleted: { await model.refresh() },
                    share: shares[id],
                    shareSent: { shareID in
                        appModel.shareSent(id: shareID)
                        shares[id] = nil
                    }
                )
                .onAppear { opened(id) }
            }
            .navigationDestination(for: ChatListRoute.self) { route in
                switch route {
                case .newChat(let project, _):
                    NewChatView(
                        projectName: project,
                        projects: projects.map(\.name),
                        client: client,
                        authenticationFailed: { appModel.authenticationFailed() },
                        started: { conversation in
                            model.upsert(conversation.summary)
                            opened(conversation.id)
                        },
                        replyCompleted: { await model.refresh() },
                        openChat: { path.append($0) }
                    )
                case .ask(let project, let question, _):
                    NewChatView(
                        projectName: project,
                        projects: projects.map(\.name),
                        client: client,
                        question: question,
                        authenticationFailed: { appModel.authenticationFailed() },
                        started: { conversation in
                            model.upsert(conversation.summary)
                            opened(conversation.id)
                        },
                        replyCompleted: { await model.refresh() },
                        openChat: { path.append($0) }
                    )
                case .voiceChat(let project, _):
                    VoiceChatLaunchView(
                        projectName: project,
                        client: client,
                        authenticationFailed: { appModel.authenticationFailed() },
                        replyCompleted: { await model.refresh() }
                    )
                case .archived:
                    ArchivedChatsView(library: library, list: model)
                }
            }
            .refreshable { await refresh() }
            .onChange(of: path.count) { oldCount, newCount in
                if newCount < oldCount { Task { await refresh() } }
            }
            .onChange(of: query) { _, text in
                // Search covers archived chats too; load them the first time someone searches.
                if !text.isEmpty, !library.archivedLoaded, library.canManage { Task { await library.loadArchived() } }
            }
            .onChange(of: projects.map(\.name)) { _, names in
                if let projectFilter, !names.contains(projectFilter) { self.projectFilter = nil }
            }
            .task {
                model.setAuthenticationFailedHandler { appModel.authenticationFailed() }
                router.connected(hasIncomingShare: appModel.incomingShare != nil)
                await model.refresh()
                await AdaWidgetSync.refresh(using: client)
                await loadAutomations()
            }
            .onChange(of: network.isOnline) { _, online in
                if online { Task { await model.refresh(); await automations?.refresh(quiet: true) } }
            }
            .onChange(of: library.notice) { _, notice in
                if let notice { AccessibilityNotification.Announcement(notice.message).post() }
            }
            .sensoryFeedback(trigger: model.isCreating) { old, new in
                !old && new ? .impact(weight: .light) : nil
            }
            .sensoryFeedback(trigger: library.notice) { _, notice in
                switch notice?.kind {
                case .archived, .restored: .success
                case .deleted: .impact(weight: .medium)
                case .failed: .error
                case nil: nil
                }
            }
            // `presenting` hands each button the chat, since the binding clears before a button's action runs.
            .alert("Rename chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { chat in
                TextField("Chat name", text: $renameText)
                    .textInputAutocapitalization(.sentences)
                    .accessibilityIdentifier("chatList.renameField")
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let title = renameText
                    Task { await library.rename(chat, to: title, in: model) }
                }
                .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: { _ in
                Text("A short name you'll recognize in the list.")
            }
            .alert("New project", isPresented: $namingProject) {
                TextField("Project name", text: $newProjectName)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) {}
                Button("Start chat") {
                    let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { newChat(in: String(name.prefix(80))) }
                }
                .disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text("Chats in a project are grouped together. The project is saved with the chat's first message.")
            }
            .deleteConfirmation(for: $confirmingDelete) { chat in
                Task { await library.delete(chat, from: model) }
            }
            .confirmationDialog(
                "How long should archived chats be kept?",
                isPresented: Binding(get: { library.pendingArchive != nil }, set: { if !$0 { library.pendingArchive = nil } }),
                titleVisibility: .visible,
                presenting: library.pendingArchive
            ) { chat in
                ForEach(ArchiveSettings.choices, id: \.self) { days in
                    Button(ArchiveSettings.label(for: days)) {
                        Task { await library.chooseRetention(days, for: chat, list: model) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Archived chats leave your list but stay in Archived chats, where you can open or restore them. After this long they're deleted with their files and photos. You can change this any time.")
            }
        }
        // On the NavigationStack, not the list, so a share also opens while a chat is on screen.
        .onChange(of: appModel.incomingShare?.id, initial: true) { _, _ in openIncomingShare() }
        .onChange(of: router.pending, initial: true) { _, _ in openLaunchRoute() }
        .fullScreenCover(isPresented: Binding(get: { router.asksForStartScreen }, set: { _ in })) {
            StartScreenChoiceView { screen in
                router.choose(screen)
                // Open it once this screen has slid away, so voice mode isn't presented over a closing screen.
                guard let route = screen.route else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    router.request(route, instant: true)
                }
            }
        }
        // A tapped notification opens its chat, on top of the list.
        .onChange(of: push.chatToOpen, initial: true) { _, id in
            guard let id else { return }
            push.chatToOpen = nil
            var fresh = NavigationPath()
            fresh.append(id)
            path = fresh
        }
        .sheet(isPresented: $showingNotifications) { NotificationSettingsView() }
        .sheet(isPresented: $showingSettings) { SettingsView(me: me, client: client) }
    }

    // MARK: Sections

    @ViewBuilder
    private var statusSection: some View {
        if !network.isOnline {
            Section {
                Label("You're offline. Chats will refresh when you're back.", systemImage: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("conversations.offline")
            }
        } else if let errorMessage = model.errorMessage {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    AdaErrorMessage(message: errorMessage)
                    Button("Try again") { Task { await model.refresh() } }
                        .buttonStyle(AdaSecondaryButtonStyle())
                        .accessibilityIdentifier("conversations.retry")
                }
                .listRowBackground(Color.clear)
            }
        }
    }

    private var emptyState: some View {
        Section {
            ContentUnavailableView {
                Label("No conversations yet", systemImage: "bubble.left.and.bubble.right")
                    .font(AdaFont.title3)
                    .foregroundStyle(AdaTheme.bright)
            } description: {
                Text("Ask Ada a question or start something new.")
                    .foregroundStyle(AdaTheme.secondaryText)
            } actions: {
                Button("Start a conversation") { newChat(in: projectFilter ?? "Personal") }
                    .buttonStyle(AdaPrimaryButtonStyle())
                    .accessibilityIdentifier("conversations.emptyCreate")
            }
            .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let active = ChatGrouping.search(model.conversations, query: query)
        let archived = ChatGrouping.search(library.archived, query: query)
        if active.isEmpty, archived.isEmpty {
            ContentUnavailableView.search(text: query)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("chatList.noResults")
        }
        if !active.isEmpty {
            Section {
                ForEach(active) { row($0, query: query) }
            } header: {
                AdaSectionLabel(text: "\(String(localized: "Chats")) · \(active.count)")
            }
        }
        if !archived.isEmpty {
            Section {
                ForEach(archived) { conversation in
                    NavigationLink(value: conversation.id) {
                        ChatRow(conversation: conversation, query: query, archived: true)
                    }
                    .adaOpenRow()
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            Task { await library.restore(conversation, into: model) }
                        } label: {
                            Label("Restore", systemImage: "tray.and.arrow.up")
                        }
                        .tint(AdaTheme.accent)
                    }
                }
            } header: {
                AdaSectionLabel(text: "\(String(localized: "Archived")) · \(archived.count)")
            }
        }
    }

    /// Places beside the chats: automations and archived chats, one row each, then the one-time
    /// notifications offer. They sit under the chats so the opening screen starts with your chats.
    @ViewBuilder
    private var placesSection: some View {
        if !searching, let automations {
            Section {
                AutomationsPlaceRow(model: automations)
                    .adaOpenRow(vertical: AdaSpace.xs)
                    .accessibilityIdentifier("conversations.automations")
            }
        }
        if !searching {
            NotificationsOffer()
        }
        if library.canManage, !searching {
            Section {
                NavigationLink(value: ChatListRoute.archived) {
                    Label {
                        HStack {
                            Text("Archived chats")
                                .foregroundStyle(AdaTheme.ink)
                            Spacer()
                            if library.archivedLoaded, !library.archived.isEmpty {
                                Text(library.archived.count, format: .number)
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(AdaTheme.dim)
                            }
                        }
                    } icon: {
                        Image(systemName: "archivebox")
                            .foregroundStyle(AdaTheme.gold2)
                    }
                }
                .adaOpenRow(vertical: AdaSpace.xs)
                .accessibilityIdentifier("chatList.archived")
            }
        }
    }

    private func row(_ conversation: ConversationSummary, query: String = "") -> some View {
        let unread = library.isUnread(conversation)
        return NavigationLink(value: conversation.id) {
            ChatRow(conversation: conversation, unread: unread, showsProject: projectFilter == nil && projects.count > 1 || !query.isEmpty, query: query)
        }
        .adaOpenRow()
        .disabled(library.busy.contains(conversation.id))
        .modifier(ChatRowActions(
            canManage: library.canManage,
            unread: unread,
            running: conversation.running,
            rename: { startRename(conversation) },
            toggleRead: { unread ? library.markSeen(conversation.id, at: max(Date(), conversation.updatedAt)) : library.markUnread(conversation.id) },
            archive: { Task { await library.requestArchive(conversation, from: model) } },
            delete: { confirmingDelete = conversation }
        ))
        .accessibilityIdentifier("conversation.\(conversation.id.uuidString)")
    }

    @ViewBuilder
    private var noticeToast: some View {
        if let notice = library.notice {
            ChatNoticeToast(
                notice: notice,
                undo: notice.canUndo ? { Task { await library.undoArchive(into: model) } } : nil,
                dismiss: { library.clearNotice() }
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                LabeledContent("Account", value: me.name)
                LabeledContent("Role", value: me.role.displayName)
                if automations != nil {
                    Button {
                        path.append(AutomationRoute.list)
                    } label: {
                        Label("Automations", systemImage: "clock.arrow.2.circlepath")
                    }
                    .accessibilityIdentifier("conversations.menuAutomations")
                }
                if library.canManage {
                    Button {
                        path.append(ChatListRoute.archived)
                    } label: {
                        Label("Archived chats", systemImage: "archivebox")
                    }
                }
                Picker(selection: Binding(get: { router.startScreen }, set: { router.choose($0) })) {
                    ForEach(StartScreen.allCases) { screen in
                        Label(screen.title, systemImage: screen.systemImage).tag(screen)
                    }
                } label: {
                    Label("Start Ada with", systemImage: "arrow.up.forward.app")
                    Text(router.startScreen.title)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("conversations.startScreen")
                Button {
                    showingNotifications = true
                } label: {
                    Label(pushText("Notifications"), systemImage: "bell")
                }
                .accessibilityIdentifier("conversations.notifications")
                Button {
                    showingSettings = true
                } label: {
                    Label(settingsText("Settings"), systemImage: "gearshape")
                }
                .accessibilityIdentifier("conversations.settings")
                Button("Sign out", role: .destructive) { appModel.signOut() }
                    .accessibilityIdentifier("connection.signOut")
            } label: {
                // A gold dot while an automatic run waits for an approval; the Automations row says how many.
                Image(systemName: "person.circle")
                    .overlay(alignment: .topTrailing) {
                        if (automations?.waitingApprovals ?? 0) > 0 {
                            Circle()
                                .fill(AdaTheme.gold2)
                                .frame(width: 9, height: 9)
                                .overlay(Circle().strokeBorder(AdaTheme.background, lineWidth: 1.5))
                                .offset(x: 3, y: -2)
                        }
                    }
                    .accessibilityLabel("Account")
                    .accessibilityValue((automations?.waitingApprovals ?? 0) > 0 ? Text("An automatic run is waiting for your approval.") : Text(verbatim: ""))
            }
            .accessibilityIdentifier("conversations.account")
        }
        if client is any AdaVoiceAPI {
            ToolbarItem(placement: .topBarTrailing) {
                Button { talkToAda() } label: {
                    Image(systemName: "waveform")
                        .accessibilityLabel(VoiceText.openVoice.text())
                }
                .accessibilityHint(Text("Starts a new voice chat"))
                .accessibilityIdentifier("conversations.voice")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section("Start a chat in") {
                    ForEach(projectChoices, id: \.self) { project in
                        Button(ChatGrouping.displayProject(project)) { newChat(in: project) }
                    }
                }
                Button {
                    newProjectName = ""
                    namingProject = true
                } label: {
                    Label("New project…", systemImage: "folder.badge.plus")
                }
            } label: {
                if model.isCreating {
                    ProgressView()
                        .tint(AdaTheme.accent)
                } else {
                    Image(systemName: "square.and.pencil")
                        .accessibilityLabel("New conversation")
                }
            } primaryAction: {
                newChat(in: projectFilter ?? "Personal")
            }
            .disabled(model.isCreating)
            .accessibilityIdentifier("conversations.new")
            .accessibilityHint(Text("Touch and hold to choose a project"))
        }
    }

    private var projectChoices: [String] {
        var names = projects.map(\.name)
        if !names.contains("Personal") { names.insert("Personal", at: 0) }
        return names
    }

    // MARK: Actions

    private func newChat(in project: String) {
        path.append(ChatListRoute.newChat(project: project))
    }

    private func talkToAda() {
        path.append(ChatListRoute.voiceChat(project: projectFilter ?? "Personal"))
    }

    /// Opens what a quick action, a link or the start screen asked for. A launch opens it without the push
    /// animation, so Ada seems to start right there.
    private func openLaunchRoute() {
        guard router.pending != nil, router.asksForStartScreen == false else { return }
        let instant = router.pendingIsLaunch
        guard let route = router.take() else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = instant
        withTransaction(transaction) {
            path = NavigationPath()
            switch route {
            case .voice: path.append(ChatListRoute.voiceChat(project: "Personal"))
            case .newChat: path.append(ChatListRoute.newChat(project: "Personal"))
            case .ask(let question): path.append(ChatListRoute.ask(project: "Personal", question: question))
            case .conversation(let id): path.append(id)
            }
        }
    }

    private func startRename(_ conversation: ConversationSummary) {
        renameText = ChatGrouping.displayTitle(conversation.title)
        renaming = conversation
    }

    private func opened(_ id: UUID) {
        lastOpened = id
        library.markSeen(id)
    }

    /// A quiet look, so the Automations row and the account button can show runs waiting for an approval.
    private func loadAutomations() async {
        if automations == nil, let api = client as? any AdaAutomationsAPI {
            automations = AutomationsModel(api: api, authenticationFailed: { appModel.authenticationFailed() })
        }
        await automations?.refresh(quiet: true)
    }

    private func refresh() async {
        await automations?.refresh(quiet: true)
        await model.refresh()
        await AdaWidgetSync.refresh(using: client)
        // What the person just read counts as read, even if the reply finished a moment later.
        if let lastOpened, let chat = model.conversations.first(where: { $0.id == lastOpened }), !chat.running {
            library.markSeen(lastOpened, at: max(Date(), chat.updatedAt))
        }
        if library.archivedLoaded { await library.loadArchived() }
    }

    /// Opens a new chat with what was shared in the composer. Nothing is sent until the person taps Send.
    private func openIncomingShare() {
        guard appModel.incomingShare != nil, !model.isCreating, let share = appModel.takeIncomingShare() else { return }
        Task {
            if let conversation = await model.createConversation() {
                shares[conversation.id] = share
                path.append(conversation.id)
            }
        }
    }
}

/// Swipe, long-press and VoiceOver actions for one chat: rename, read or unread, archive, delete.
private struct ChatRowActions: ViewModifier {
    let canManage: Bool
    let unread: Bool
    let running: Bool
    let rename: () -> Void
    let toggleRead: () -> Void
    let archive: () -> Void
    let delete: () -> Void

    func body(content: Content) -> some View {
        if canManage {
            content
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(action: archive) {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .tint(AdaTheme.gold)
                    .accessibilityIdentifier("chatList.swipeArchive")
                    if !running {
                        Button(action: delete) {
                            Label("Delete", systemImage: "trash")
                        }
                        .tint(AdaTheme.danger)
                    }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button(action: toggleRead) {
                        Label(unread ? "Mark as read" : "Mark as unread", systemImage: unread ? "envelope.open" : "envelope.badge")
                    }
                    .tint(AdaTheme.accent)
                    Button(action: rename) {
                        Label("Rename", systemImage: "pencil")
                    }
                    .tint(Color(hex: 0x3B6E8F))
                }
                .contextMenu {
                    Button(action: rename) { Label("Rename…", systemImage: "pencil") }
                    Button(action: toggleRead) {
                        Label(unread ? "Mark as read" : "Mark as unread", systemImage: unread ? "envelope.open" : "envelope.badge")
                    }
                    Button(action: archive) { Label("Archive", systemImage: "archivebox") }
                    if !running {
                        Divider()
                        Button(role: .destructive, action: delete) { Label("Delete…", systemImage: "trash") }
                    }
                }
                .accessibilityAction(named: Text("Archive"), archive)
                .accessibilityAction(named: Text("Rename"), rename)
                .accessibilityAction(named: Text(unread ? "Mark as read" : "Mark as unread"), toggleRead)
                .accessibilityAction(named: Text("Delete"), delete)
        } else {
            content
        }
    }
}
