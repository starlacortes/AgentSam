import Foundation

public actor ConversationEngine {
    public typealias Completion = @Sendable (ProviderConfig, String, AgentProfile, String, [APIMessage], [APIToolDef]?) async throws -> LLMReply

    private let store: MissionStore
    private let conversations: ConversationStore
    private let memory: WorkspaceMemoryStore
    private let knowledge: WorkspaceKnowledgeStore?
    private let workspace: ChatWorkspaceStore
    private let photos: ConversationPhotoStore
    private let keyRing: KeyRing
    private let client: LLMClient
    private let connectors: ConnectorHub?
    private let promptStore: PromptStore
    private let access: ConversationAccess?
    private let skills: SkillStore
    private let helpers: HelperStore
    /// Every person's automations. Ada's chat tools for schedules and triggers write here.
    public nonisolated let automations: AutomationStore
    /// Output cap for spoken replies written without tools (team summaries, the last answer after the tool
    /// budget). A backstop only: voice replies are shown and read in full, however long, so this is
    /// high enough for a long answer the user asked for (a story, a full report read out).
    /// Turns that offer tools are not capped, because a capped tool call (a file write) would be cut off.
    static let voiceMaxTokens = 8_000
    private let completionOverride: Completion?
    private var running: [UUID: Task<Void, Never>] = [:]
    /// Whether a machine answered lately, and the browser's state, so the state of the world costs one check a minute, not one per message.
    private let machineProbes = StatusCache<Bool>(ttl: 60)
    private let browserProbes = StatusCache<BrowserState>(ttl: 30)
    private var memoryJobs: [UUID: Task<Void, Never>] = [:]
    /// Running helper tasks: mission ID to the reply they run in, so a task can be stopped from its page.
    private var taskReplies: [UUID: (conversationID: UUID, ownerID: String)] = [:]

    public init(store: MissionStore, conversations: ConversationStore, memory: WorkspaceMemoryStore, workspace: ChatWorkspaceStore? = nil, keyRing: KeyRing, client: LLMClient = LLMClient(), connectors: ConnectorHub? = nil, promptStore: PromptStore? = nil, access: ConversationAccess? = nil, knowledge: WorkspaceKnowledgeStore? = nil, photos: ConversationPhotoStore? = nil, skills: SkillStore? = nil, helpers: HelperStore? = nil, automations: AutomationStore? = nil) {
        self.store = store
        self.conversations = conversations
        self.memory = memory
        self.knowledge = knowledge
        self.workspace = workspace ?? ChatWorkspaceStore(root: store.root)
        self.photos = photos ?? ConversationPhotoStore(root: store.root)
        self.keyRing = keyRing
        self.client = client
        self.connectors = connectors
        self.promptStore = promptStore ?? PromptStore(builtins: PromptStore.builtins)
        self.access = access
        self.skills = skills ?? SkillStore(root: store.root)
        self.helpers = helpers ?? HelperStore(root: store.root)
        self.automations = automations ?? AutomationStore(root: store.root)
        self.completionOverride = nil
    }

    init(store: MissionStore, conversations: ConversationStore, memory: WorkspaceMemoryStore, workspace: ChatWorkspaceStore? = nil, keyRing: KeyRing, connectors: ConnectorHub? = nil, promptStore: PromptStore? = nil, access: ConversationAccess? = nil, knowledge: WorkspaceKnowledgeStore? = nil, photos: ConversationPhotoStore? = nil, skills: SkillStore? = nil, helpers: HelperStore? = nil, automations: AutomationStore? = nil, completion: @escaping Completion) {
        self.store = store
        self.conversations = conversations
        self.memory = memory
        self.knowledge = knowledge
        self.workspace = workspace ?? ChatWorkspaceStore(root: store.root)
        self.photos = photos ?? ConversationPhotoStore(root: store.root)
        self.keyRing = keyRing
        self.client = LLMClient()
        self.connectors = connectors
        self.promptStore = promptStore ?? PromptStore(builtins: PromptStore.builtins)
        self.access = access
        self.skills = skills ?? SkillStore(root: store.root)
        self.helpers = helpers ?? HelperStore(root: store.root)
        self.automations = automations ?? AutomationStore(root: store.root)
        self.completionOverride = completion
    }

    @discardableResult
    /// `choice` answers a choice card Ada asked: its answers become the message text, and the card
    /// shows them. Any other message the person sends closes a waiting card, showing what they
    /// picked when their words clearly name its options.
    public func send(conversationID: UUID, ownerID: String, text rawText: String, launchedBy: String, language: String, scheduled: Bool = false, photos: [PhotoAttachment] = [], files: [String] = [], spoken: Bool = false, timeZone: String? = nil, trigger: TriggerEvent? = nil, choice: ChoiceReply? = nil, source: MessageSource? = nil) async throws -> Conversation {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let photos = Array(photos.prefix(ConversationPhotoStore.maxPerMessage))
        // Project files the user uploaded and attached to this message, as `project:<path>`.
        let files = Array(files.filter { $0.hasPrefix("project:") }.prefix(Self.maxAttachedFiles))
        guard !text.isEmpty || !photos.isEmpty || !files.isEmpty || choice != nil else { throw ConversationError.emptyMessage }
        guard text.count <= 20_000 else { throw ConversationError.messageTooLong }
        guard running[conversationID] == nil else { throw ConversationError.alreadyRunning }
        guard let conversation = try await conversations.get(id: conversationID, ownerID: ownerID) else { throw ConversationError.notFound }
        guard !conversation.messages.contains(where: { $0.status == .running }) else { throw ConversationError.alreadyRunning }
        let lang = language.lowercased().hasPrefix("es") ? "es" : "en"
        var choiceReply: ChoiceAnswer?
        if let choice {
            guard let card = conversation.messages.last(where: { $0.choice?.id == choice.cardID })?.choice else {
                throw ConversationError.choice(lang == "es" ? "Esta tarjeta ya no está en el chat." : "This card is no longer in the chat.")
            }
            guard card.state == .pending else {
                throw ConversationError.choice(lang == "es" ? "Esta tarjeta ya tiene respuesta. Escribe tu mensaje para cambiarla." : "This card was already answered. Write a message to change your answer.")
            }
            switch ChoiceCardTools.answer(card, reply: choice) {
            case .failure(let error): throw ConversationError.choice(error.message)
            case .success(let answer):
                choiceReply = answer
                text = answer.text(title: card.title, language: lang)
            }
        }
        if let timeZone { _ = try? await conversations.setTimeZone(id: conversationID, ownerID: ownerID, timeZone: timeZone) }
        // A waiting card takes one answer: this message, on the card or in words.
        if !scheduled && trigger == nil {
            let latestReply = conversation.messages.last(where: { $0.role == .assistant })?.id
            for message in conversation.messages where message.role == .assistant && message.choice?.state == .pending {
                guard let card = message.choice else { continue }
                let answer = card.id == choiceReply?.cardID ? choiceReply : (message.id == latestReply ? ChoiceCardTools.match(text, card: card) : nil)
                _ = try await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: message.id) { updated in
                    updated.choice?.state = answer == nil ? .closed : .answered
                    updated.choice?.answer = answer
                }
            }
        }
        let userMessage = ConversationMessage(role: .user, text: text, fileIDs: files, scheduled: scheduled || trigger != nil, photos: photos, spoken: spoken, trigger: trigger, choiceReply: choiceReply)
        let messageSource = source ?? MessageSource(channel: spoken ? .voice : .typed)
        // Learn from real messages only; automatic runs say nothing about how the person works.
        if !scheduled, trigger == nil, await memory.state(ownerID: ownerID).enabled {
            try? await memory.profile.observe(ownerID: ownerID, language: lang, source: messageSource)
            if let choiceReply {
                try? await memory.profile.recordAnswers(ownerID: ownerID, items: choiceReply.items.map { ($0.question, $0.value(language: lang)) })
            }
        }
        let thinking = StepLabel.thinking(lang)
        let pending = ConversationMessage(role: .assistant, text: "", status: .running, activity: [AgentActivity(agentID: UUID(), agentName: "Ada", summary: thinking, state: "working")], steps: [MessageStep(label: thinking)])
        _ = try await conversations.append(id: conversationID, ownerID: ownerID, message: userMessage)
        let result = try await conversations.append(id: conversationID, ownerID: ownerID, message: pending)
        running[conversationID] = Task {
            // Every model call made for this reply adds its estimated cost to one meter.
            let meter = CostMeter()
            let trace = ReplyTrace(conversationID: conversationID)
            await CostMeter.$current.withValue(meter) {
                await ReplyTrace.$current.withValue(trace) {
                    await self.drive(conversationID: conversationID, ownerID: ownerID, userMessage: userMessage, responseID: pending.id, launchedBy: launchedBy, language: lang, source: messageSource)
                }
            }
            EngineLog.write(.info, trace.summaryLine(costUSD: meter.total))
            await self.access?.spend.add(ownerID: ownerID, usd: meter.total)
        }
        return result
    }

    public func isRunning(_ id: UUID) -> Bool { running[id] != nil }

    /// Waits for the conversation's current reply to finish, then returns how that response ended.
    public func waitForReply(conversationID: UUID, ownerID: String, responseID: UUID) async -> ConversationMessageStatus? {
        if let task = running[conversationID] { await task.value }
        let conversation = try? await conversations.get(id: conversationID, ownerID: ownerID)
        return conversation?.messages.first { $0.id == responseID }?.status
    }

    public func stop(conversationID: UUID, ownerID: String, language: String) async {
        running[conversationID]?.cancel()
        guard let conversation = try? await conversations.get(id: conversationID, ownerID: ownerID) else { return }
        for message in conversation.messages where message.status == .running {
            _ = try? await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: message.id) { message in
                message.status = .failed
                message.text = language == "es" ? "Respuesta detenida." : "Response stopped."
                message.activity = []
                Self.settleSteps(&message.steps, as: "failed")
                message.completedAt = Date()
            }
        }
    }

    /// The missions of the helper tasks running now.
    public var runningTaskIDs: [UUID] { Array(taskReplies.keys) }

    /// Whether a helper task is still running for this mission.
    public func isTaskRunning(missionID: UUID) -> Bool { taskReplies[missionID] != nil }

    /// Stops the reply a helper task runs in, which stops the task. False when no task is running.
    @discardableResult
    public func stopTask(missionID: UUID, language: String) async -> Bool {
        guard let reply = taskReplies[missionID] else { return false }
        await stop(conversationID: reply.conversationID, ownerID: reply.ownerID, language: language)
        return true
    }

    /// Starts a helper task outside a chat: the missions API and the Maloon workflows. The task gets
    /// a conversation of its own, so its approval cards, files and progress have a home, and runs
    /// exactly like `start_task` there (same tools, approvals, budgets and audit). `attachment` is
    /// saved as a file in that conversation for the helpers to read. Returns the running mission.
    public func launchTask(ownerID: String, launchedBy: String, objective rawObjective: String, attachment: (name: String, content: String)? = nil, skillID: String? = nil, language: String, sourceName: String = "Ada task", workflowID: String? = nil) async throws -> Mission {
        let lang = language.lowercased().hasPrefix("es") ? "es" : "en"
        let objective = rawObjective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !objective.isEmpty else { throw ConversationError.emptyMessage }
        guard objective.count <= 20_000 else { throw ConversationError.messageTooLong }
        if let notice = await dailyCapNotice(ownerID: ownerID, language: lang) { throw ConversationError.persistence(notice) }
        let skill: Skill?
        switch await enabledSkill(skillID, ownerID: ownerID) {
        case .failure(let error): throw ConversationError.persistence(error.message)
        case .success(let found): skill = found
        }
        let coordinator = try coordinator(providers: await store.loadProviders())
        var conversation = try await conversations.create(ownerID: ownerID)
        var text = objective
        if let attachment, let saved = await workspace.write(conversationID: conversation.id, name: attachment.name, content: attachment.content) {
            text += lang == "es" ? "\n\nEl contexto está en el archivo \(saved) de esta conversación." : "\n\nThe context is in the file \(saved) in this conversation."
        }
        let planning = lang == "es" ? "Planificando el trabajo" : "Planning the job"
        let userMessage = ConversationMessage(role: .user, text: text)
        let pending = ConversationMessage(role: .assistant, text: "", status: .running, activity: [AgentActivity(agentID: coordinator.id, agentName: "Ada", summary: planning, state: "working")], steps: [MessageStep(label: planning)])
        _ = try await conversations.append(id: conversation.id, ownerID: ownerID, message: userMessage)
        conversation = try await conversations.append(id: conversation.id, ownerID: ownerID, message: pending)
        let ref = ResponseRef(conversationID: conversation.id, ownerID: ownerID, responseID: pending.id, launchedBy: launchedBy, language: lang)
        let history = conversation.messages.filter { $0.status != .running }
        let context = await promptContext(conversation: conversation, history: history, memory: await memory.state(ownerID: ownerID).promptText, knowledge: "", scheduled: false, personName: launchedBy)
        let mission = await prepareTask(objective: text, skill: skill, context: context, language: lang, ref: ref, sourceName: sourceName, workflowID: workflowID, inputContext: attachment?.content)
        let conversationID = conversation.id
        running[conversationID] = Task {
            let meter = CostMeter()
            let trace = ReplyTrace(conversationID: conversationID)
            await CostMeter.$current.withValue(meter) {
                await ReplyTrace.$current.withValue(trace) {
                    await self.driveTask(mission, skill: skill, userMessage: userMessage, coordinator: coordinator, context: context, history: history, language: lang, ref: ref)
                }
            }
            EngineLog.write(.info, trace.summaryLine(costUSD: meter.total))
            await self.access?.spend.add(ownerID: ownerID, usd: meter.total)
        }
        return mission
    }

    /// Runs a launched task in its own reply, then writes Ada's answer from its report.
    private func driveTask(_ mission: Mission, skill: Skill?, userMessage: ConversationMessage, coordinator: AgentProfile, context: ConversationPromptContext, history: [ConversationMessage], language: String, ref: ResponseRef) async {
        defer { running[ref.conversationID] = nil }
        let es = language == "es"
        do {
            let tools = await directTools(ref: ref, context: context)
            let state = ToolRunState()
            let run = await performTask(mission, skill: skill, reason: nil, parent: tools.offered, state: state, coordinator: coordinator, context: context, language: language, ref: ref, conversationID: ref.conversationID, workstation: tools.workstation)
            try Task.checkCancellation()
            await beginStep(es ? "Redactando la respuesta" : "Writing the answer", in: ref)
            var answer = try await consolidate(userText: userMessage.text, missions: run.mission.map { [$0] } ?? [], coordinator: coordinator, context: context, history: history, language: language)
            let split = ConversationPrompts.extractSuggestions(answer)
            if !split.text.isEmpty { answer = split.text }
            let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileIDs = Array(NSOrderedSet(array: state.writtenFiles).array.compactMap { $0 as? String }) as [String]
            let completed = try await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
                message.text = trimmed.isEmpty ? (run.mission?.finalReport ?? run.outcome.resultText) : trimmed
                message.status = .complete
                message.activity = message.activity.map { line in
                    var line = line
                    if line.agentName == "Ada" { line.summary = es ? "Respuesta consolidada" : "Response consolidated" }
                    line.state = "done"
                    return line
                }
                message.fileIDs = fileIDs
                message.quickReplies = split.suggestions
                Self.settleSteps(&message.steps, as: "done")
                message.completedAt = Date()
            }
            if let assistant = completed.messages.first(where: { $0.id == ref.responseID }) {
                remember(conversationID: ref.conversationID, ownerID: ref.ownerID, user: userMessage, assistant: assistant, coordinator: coordinator)
            }
        } catch {
            let stopped = error is CancellationError
            _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
                guard message.status == .running else { return }
                message.status = .failed
                message.text = stopped ? (es ? "Trabajo detenido." : "Job stopped.") : (es ? "No pude terminar el trabajo. \(error.localizedDescription)" : "I couldn’t finish the job. \(error.localizedDescription)")
                message.activity = []
                Self.settleSteps(&message.steps, as: "failed")
                message.completedAt = Date()
            }
        }
    }

    public func shutdown() async {
        for task in running.values { task.cancel() }
        for task in memoryJobs.values { task.cancel() }
    }

    /// Identifies the running response that live steps are written to.
    private struct ResponseRef: Sendable {
        var conversationID: UUID
        var ownerID: String
        var responseID: UUID
        /// The user spoke this message: a ```details part of the reply is shown but not spoken.
        var spoken: Bool = false
        /// Who the reply is for, recorded on missions Ada starts during it.
        var launchedBy: String = "Ada"
        /// The person's language ("en" or "es"), for the live step labels.
        var language: String = "en"
        /// The person's message answers a choice card, so another card would only stall the work.
        var answeredChoice: Bool = false
    }

    /// The labels of the steps between tool calls, where Ada is working something out or writing.
    enum StepLabel {
        static func thinking(_ language: String) -> String { language == "es" ? "Pensándolo" : "Thinking it through" }
        static func reviewing(_ language: String) -> String { language == "es" ? "Revisando lo que encontré" : "Reviewing what I found" }
        static func nextStep(_ language: String) -> String { language == "es" ? "Decidiendo el siguiente paso" : "Working out the next step" }
        static func writing(_ language: String) -> String { language == "es" ? "Redactando la respuesta" : "Writing the answer" }

        /// The step after a round of tools: reading what came back, or deciding what to do after a change.
        static func afterTools(_ names: [String], language: String) -> String {
            names.allSatisfy { ToolCatalog.spec($0)?.access == .read } ? reviewing(language) : nextStep(language)
        }

        /// True while the model is still working out what to do, so the first streamed words can
        /// turn the step into "Writing the answer". A tool's step is never replaced this way.
        static func isWaiting(_ label: String) -> Bool {
            ["en", "es"].contains { label == thinking($0) || label == reviewing($0) || label == nextStep($0) }
        }
    }

    /// Marks every unfinished step as finished with the given state.
    static func settleSteps(_ steps: inout [MessageStep], as state: String, at date: Date = Date()) {
        for index in steps.indices where steps[index].state == "working" {
            steps[index].state = state
            steps[index].finishedAt = date
        }
    }

    /// Finishes the current step and starts a new one; Ada's activity line mirrors it.
    private func beginStep(_ label: String, in ref: ResponseRef?) async {
        guard let ref else { return }
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
            guard message.status == .running else { return }
            Self.advanceStep(&message, to: label)
        }
    }

    /// Finishes the working step and starts `label`; Ada's activity line mirrors it.
    static func advanceStep(_ message: inout ConversationMessage, to label: String) {
        if message.steps.last?.label == label && message.steps.last?.state == "working" { return }
        // Words written just before a tool call were a lead-in, not the answer: that step gives way.
        if let last = message.steps.last, last.state == "working", ["en", "es"].contains(where: { last.label == StepLabel.writing($0) }) {
            message.steps.removeLast()
        }
        settleSteps(&message.steps, as: "done")
        message.steps.append(MessageStep(label: label))
        if let index = message.activity.firstIndex(where: { $0.agentName == "Ada" }) {
            message.activity[index].summary = label
            message.activity[index].state = "working"
            message.activity[index].updatedAt = Date()
        }
    }

    /// How long workspace knowledge is reused between messages before the workspace is looked at again.
    static let knowledgeFreshSeconds: TimeInterval = 300

    private func drive(conversationID: UUID, ownerID: String, userMessage: ConversationMessage, responseID: UUID, launchedBy: String, language: String, source: MessageSource = MessageSource()) async {
        defer { running[conversationID] = nil }
        let ref = ResponseRef(conversationID: conversationID, ownerID: ownerID, responseID: responseID, spoken: userMessage.spoken, launchedBy: launchedBy, language: language == "es" ? "es" : "en", answeredChoice: userMessage.choiceReply != nil)
        do {
            guard let conversation = try await conversations.get(id: conversationID, ownerID: ownerID) else { return }
            if let notice = await dailyCapNotice(ownerID: ownerID, language: language) {
                _ = try await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: responseID) { message in
                    message.text = notice
                    message.status = .complete
                    message.activity = []
                    Self.settleSteps(&message.steps, as: "done")
                    message.completedAt = Date()
                }
                return
            }
            // Any saved team becomes a skill the first time it is seen; the teams are only read
            // again after one changes. The solo team is Ada's own roster and is never a skill.
            await skills.migrateTeams(from: store, skipping: [Self.soloTeamID])
            let providers = await store.loadProviders()
            let coordinator = try coordinator(providers: providers)
            // Voice: say a few words right away while the real answer is worked out. It runs beside
            // the reply and is dropped if the reply finishes first.
            let acknowledgement = userMessage.spoken && !userMessage.scheduled
                ? Task { await self.acknowledge(userMessage, previous: conversation.messages, coordinator: coordinator, providers: providers, language: language, ref: ref) }
                : nil
            defer { acknowledgement?.cancel() }
            let history = conversation.messages.filter { $0.status != .running && (!$0.text.isEmpty || !$0.photos.isEmpty || !$0.fileIDs.isEmpty) }
            let workspaceMemory = await memory.state(ownerID: ownerID)
            let memoryText = workspaceMemory.promptText
            // Knowledge written in the last few minutes is used as it is; looking again reads every chat.
            let currentKnowledge = await knowledge?.refresh(ownerID: ownerID, freshFor: Self.knowledgeFreshSeconds)
            var context = await promptContext(conversation: conversation, history: history, memory: memoryText, knowledge: currentKnowledge?.stablePromptSummary ?? "", activity: currentKnowledge?.activityPromptSummary ?? "", scheduled: userMessage.scheduled, spoken: userMessage.spoken, personName: userMessage.scheduled ? nil : launchedBy, event: userMessage.trigger)
            if workspaceMemory.enabled { await addContinuity(to: &context, conversation: conversation, history: history, userMessage: userMessage, source: source) }
            // Where the message came from still matters with memory off; nothing is learned or recalled then.
            else if !userMessage.scheduled, userMessage.trigger == nil { context.person = PersonProfile().promptText(source: source, now: context.now) }
            // Photos: only Ada's direct reply looks at them; specialists and jobs get a note that they exist.
            // Photos go to the configured vision model when there is one; otherwise Ada's own model looks.
            let replyCoordinator = await visionCoordinator(for: coordinator, providers: providers, hasPhotos: !userMessage.photos.isEmpty)
            // A model chosen as the vision model is trusted to see, whatever its family name suggests.
            let canSee = replyCoordinator != coordinator || providers.first(where: { $0.id == replyCoordinator.providerID }).map { VisionSupport.accepts(provider: $0, model: replyCoordinator.model) } ?? true
            let photoInput = canSee ? photoInputs(conversationID: conversationID, current: userMessage, history: history) : PhotoInputs()
            let directText = Self.directText(for: userMessage, canSee: canSee, model: replyCoordinator.model, language: language)
            // Ada answers in one loop. When the work needs more, she asks a question herself, hands
            // parts to specialists with `delegate`, or starts a job with `start_task`.
            var activity = [AgentActivity(agentID: coordinator.id, agentName: "Ada", summary: language == "es" ? "Respondiendo directamente" : "Answering directly", state: "working")]
            var quickReplies: [String] = []
            var writtenFiles: [String] = []
            var toolLog: [String] = []
            var toolActivity: [String] = []
            await beginStep(StepLabel.thinking(language), in: ref)
            var responseText = try await directAnswer(userText: directText, photos: photoInput, coordinator: replyCoordinator, context: context, history: history, language: language, ref: ref, conversationID: conversationID, writtenFiles: &writtenFiles, toolLog: &toolLog, toolActivity: &toolActivity)
            // Split even in voice mode, so a stray block never reaches the speaker.
            let split = ConversationPrompts.extractSuggestions(responseText)
            if !split.text.isEmpty {
                responseText = split.text
                quickReplies = split.suggestions
            }
            // A spoken reply is shown and read the same: what Ada says matches the chat word for word.
            var speech: String? = nil
            if userMessage.spoken { responseText = ConversationPrompts.extractDetails(responseText).screen }

            try Task.checkCancellation()
            var trimmed = responseText.trimmingCharacters(in: .whitespacesAndNewlines)
            // A reply that ends on a choice card: its text is the card's lead-in, or the first question
            // when Ada wrote none. It is read aloud with the questions and options, and the card
            // takes the place of suggested replies.
            if let asked = try await conversations.get(id: conversationID, ownerID: ownerID)?.messages.first(where: { $0.id == responseID })?.choice, let first = asked.questions.first {
                if trimmed.isEmpty { trimmed = first.question }
                quickReplies = []
                let card = ChoiceCardTools.spokenText(asked, language: SpokenNumbers.language(of: trimmed, fallback: language))
                speech = trimmed == first.question ? card : trimmed + "\n\n" + card
            }
            guard !trimmed.isEmpty else { throw ConversationError.persistence("Ada received an empty response from the model. Please try again.") }
            for index in activity.indices { activity[index].state = "done" }
            let fileIDs = Array(NSOrderedSet(array: writtenFiles).array.compactMap { $0 as? String }) as [String]
            let completed = try await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: responseID) { message in
                message.text = trimmed
                message.speech = speech
                message.status = .complete
                // Helpers Ada delegated to stay on the reply, so the app can show who worked on it.
                let helpers = message.activity.filter { line in line.teamName == HelperTools.activityLabel && !activity.contains { $0.id == line.id } }.map { line -> AgentActivity in
                    var line = line
                    if line.state == "working" { line.state = "done" }
                    return line
                }
                message.activity = activity + helpers
                message.quickReplies = quickReplies
                message.fileIDs = fileIDs
                message.toolLog = toolLog
                Self.settleSteps(&message.steps, as: "done")
                message.completedAt = Date()
            }
            if let assistant = completed.messages.first(where: { $0.id == responseID }) {
                remember(conversationID: conversationID, ownerID: ownerID, user: userMessage, assistant: assistant, coordinator: coordinator, toolActivity: toolActivity)
            }
        } catch is CancellationError {
            _ = try? await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: responseID) { message in
                message.status = .failed
                message.text = language == "es" ? "Respuesta detenida." : "Response stopped."
                message.activity = []
                Self.settleSteps(&message.steps, as: "failed")
                message.completedAt = Date()
            }
        } catch {
            _ = try? await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: responseID) { message in
                message.status = .failed
                message.text = language == "es" ? "No pude completar la respuesta. \(error.localizedDescription)" : "I couldn’t complete the response. \(error.localizedDescription)"
                message.activity = []
                Self.settleSteps(&message.steps, as: "failed")
                message.completedAt = Date()
            }
        }
    }

    /// Ada's profile for a reply that carries photos: the vision model chosen in settings, or the
    /// image processor provider when Ada's own model cannot see and that provider has a key.
    /// Without photos, or with no usable choice, Ada keeps her own model.
    private func visionCoordinator(for ada: AgentProfile, providers: [ProviderConfig], hasPhotos: Bool) async -> AgentProfile {
        guard hasPhotos else { return ada }
        var target: VisionModelSetting? = await store.loadVisionModel()
        if target == nil {
            let adaCanSee = providers.first(where: { $0.id == ada.providerID }).map { VisionSupport.accepts(provider: $0, model: ada.model) } ?? true
            if adaCanSee { return ada }
            if let fallback = providers.first(where: { $0.id == "image-processor" }) {
                target = VisionModelSetting(providerID: fallback.id, model: fallback.defaultModel ?? fallback.models.first ?? "")
            }
        }
        guard let target, let provider = providers.first(where: { $0.id == target.providerID }),
              keyRing.get(provider.keyAccount) != nil, !target.model.isEmpty else { return ada }
        var vision = ada
        vision.providerID = provider.id
        vision.model = target.model
        return vision
    }

    /// The model that looks at Ada's browser screenshots for her: the vision model chosen in
    /// settings, or her own model when it can see, or the image processor provider. A model an
    /// admin chose is trusted as chosen (if it refuses pictures, the error says so); Ada's own
    /// model is used only when it is known to see. Nil when there is none.
    private func screenshotViewer(for ada: AgentProfile) async -> BrowserTools.Viewer? {
        let providers = await store.loadProviders()
        let viewer = await visionCoordinator(for: ada, providers: providers, hasPhotos: true)
        guard let provider = providers.first(where: { $0.id == viewer.providerID }), keyRing.get(provider.keyAccount) != nil else { return nil }
        let chosen = viewer.providerID != ada.providerID || viewer.model != ada.model
        guard chosen || VisionSupport.accepts(provider: provider, model: viewer.model) else { return nil }
        return BrowserTools.Viewer(model: viewer.model) { [self] image, prompt in
            let reply = try await self.complete(coordinator: viewer, system: BrowserTools.visionSystem, messages: [.user(prompt, images: [image])], tools: nil, maxTokens: 1_500, purpose: "vision")
            return reply.message.content ?? ""
        }
    }

    private func coordinator(providers: [ProviderConfig]) throws -> AgentProfile {
        guard !providers.isEmpty else { throw ConversationError.noProvider }
        var ada = AgentProfile.rosterTemplates[0]
        ada.systemPrompt = promptStore.render("ada_base")
        var provider = providers.first(where: { $0.id == ada.providerID })
        if provider == nil || keyRing.get(provider!.keyAccount) == nil {
            if let configured = providers.first(where: { keyRing.get($0.keyAccount) != nil }) {
                ada.providerID = configured.id
                ada.model = configured.defaultModel ?? configured.models[0]
                provider = configured
            }
        }
        guard let provider else { throw ConversationError.noProvider }
        guard keyRing.get(provider.keyAccount) != nil else { throw ConversationError.missingProviderKey(provider.name) }
        if !provider.models.contains(ada.model) { ada.model = provider.defaultModel ?? provider.models[0] }
        ada.name = "Ada"
        ada.role = .coordinator
        return ada
    }

    /// The ID of the one-agent "Ada (solo)" team older releases saved for SOLO missions. Kept so a
    /// saved copy is never migrated into a skill.
    public static let soloTeamID = UUID(uuidString: "AE4DA0A1-5F1D-4C4B-9A5A-DACA0E1E0F1F")!

    /// Earlier turns as real chat messages, oldest first, ending on an assistant turn so the caller can
    /// append the user's latest message. Consecutive same-role turns are merged because providers
    /// expect alternating roles (a failed reply leaves two user messages in a row).
    static let maxToolLogEntries = 12

    /// "chat_read_file {"path":"notes.md"} → ok" or "… → failed: reason", short enough to carry in history.
    static func toolLogLine(call: APIToolCall, outcome: ToolOutcome) -> String {
        // A card's data is on screen and in the message; the log only needs to say which card it was.
        if call.function.name == InfoCardTools.toolName, outcome.succeeded, case .success(let card) = InfoCardTools.card(from: AgentTools.arguments(of: call)) {
            return card.logLine + " → ok"
        }
        // A choice card's questions and options, so a later turn knows what the person's answers are to.
        if call.function.name == ChoiceCardTools.toolName, outcome.succeeded, case .success(let card) = ChoiceCardTools.card(from: AgentTools.arguments(of: call)) {
            return card.logLine + " → shown; the person's next message answers it"
        }
        let arguments = call.function.arguments.replacingOccurrences(of: "\n", with: " ")
        let shortArguments = arguments.count > 120 ? String(arguments.prefix(120)) + "…" : arguments
        let firstLine = outcome.resultText.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        let result = outcome.succeeded ? "ok" : "failed: " + String(firstLine.prefix(120))
        return "\(call.function.name) \(shortArguments) → \(result)"
    }

    /// How many recent messages a chat call carries at least.
    static let historyLimit = 40
    /// Older messages leave the window this many at a time, so its first message (and with it the
    /// cached prefix of the conversation) stays the same for several turns instead of moving every turn.
    static let historyBlock = 10

    /// The messages a chat call sends: at least the last `limit`, at most `limit + block - 1`, and
    /// the first one only moves in steps of `block`.
    static func historyWindow<C: Collection>(_ history: C, limit: Int = historyLimit, block: Int = historyBlock) -> C.SubSequence {
        let overflow = history.count - limit
        guard overflow > 0 else { return history[...] }
        let dropped = block > 1 ? (overflow / block) * block : overflow
        return history.dropFirst(dropped)
    }

    static func chatTurns(from history: [ConversationMessage], limit: Int = historyLimit, characters: Int = 6_000, images: [UUID: [APIImage]] = [:]) -> [APIMessage] {
        var turns: [APIMessage] = []
        let window = historyWindow(history, limit: limit)
        for message in window {
            let role = message.role == .user ? "user" : "assistant"
            // Raw tool-call markup from an earlier reply teaches the model to write calls as text again.
            var body = String(DSMLToolCalls.strip(message.text).prefix(characters))
            if message.role != .user, !message.toolLog.isEmpty {
                // What Ada did with tools in that reply, so she doesn't redo or contradict it.
                body += "\n\n[Tools used in this reply: " + message.toolLog.joined(separator: "; ") + "]"
            }
            if message.role != .user, let findings = message.findings {
                // Tool results are not kept, so the note of what they found stands in for them.
                body += "\n[What those tools found:\n" + findings + "]"
            }
            let attached = images[message.id] ?? []
            if !message.photos.isEmpty && attached.isEmpty {
                // The photo itself is no longer sent; say it was there so the turn still makes sense.
                let note = message.photos.count == 1 ? "[The user attached a photo here.]" : "[The user attached \(message.photos.count) photos here.]"
                body = body.isEmpty ? note : body + "\n" + note
            }
            if message.role == .user, let note = fileNote(message) {
                body = body.isEmpty ? note : body + "\n" + note
            }
            if let last = turns.last, last.role == role {
                let merged = (last.images ?? []) + attached
                turns[turns.count - 1] = APIMessage(role: role, content: (last.content ?? "") + "\n\n" + body, images: merged.isEmpty ? nil : merged)
            } else {
                turns.append(APIMessage(role: role, content: body, images: attached.isEmpty ? nil : attached))
            }
        }
        while turns.first?.role == "assistant" { turns.removeFirst() }
        if turns.last?.role == "user" { turns.removeLast() }
        // Messages older than the window are gone from the call; their summary leads the first turn.
        if !turns.isEmpty, let summary = history.prefix(history.count - window.count).last(where: { $0.earlierSummary != nil })?.earlierSummary {
            turns[0].content = ChatRecall.earlierBlock(summary) + "\n\n" + (turns[0].content ?? "")
        }
        return turns
    }

    /// Model calls with tools in one direct reply before Ada must answer without them.
    static let maxToolRounds = 20

    /// The tools offered to Ada's direct reply, and to the helpers and tasks that run inside it.
    private func directTools(ref: ResponseRef?, context: ConversationPromptContext) async -> (offered: OfferedTools, connectorTools: [APIToolDef], workstation: Workstation?) {
        // The connectors and MCP servers hold the server's shared credentials: only owners an admin allowed get them.
        let sharedAllowed = await mayUseSharedAccounts(ownerID: ref?.ownerID)
        let connectorTools = sharedAllowed ? (await connectors?.toolDefs(readOnly: access == nil) ?? []) : []
        // Only tools offered in this request may run, and each runs by the family it was offered from.
        let workstation = await workstation(ownerID: ref?.ownerID)
        let mcpTools = sharedAllowed ? (await access?.mcp?.toolDefs() ?? []) : []
        // Handing work to a task needs a user-owned reply to show its progress in.
        let taskTools = ref == nil ? [] : TaskTools.definitions(catalog: SkillTeams.catalog(await skills.enabled(for: ref?.ownerID)))
        // Helpers run inside this reply, so they need a user-owned reply to show their work in too.
        // Proposing a saved helper role needs an approval card, so it is offered only with access.
        let hasBrowser = await browser(ownerID: ref?.ownerID) != nil
        let delegateTools = ref == nil ? [] : HelperTools.definitions(hasWorkstation: workstation != nil, hasMCP: !mcpTools.isEmpty, hasBrowser: hasBrowser, saved: await helpers.all(ownerID: ref?.ownerID), canSave: access != nil, skills: await skills.enabled(for: ref?.ownerID).map(\.id))
        let offered = OfferedTools.direct(connectorTools: connectorTools, hasLinkedMissions: !context.missionIDs.isEmpty, hasExtendedAccess: access != nil, hasWorkstation: workstation != nil, hasBrowser: hasBrowser, browserOpen: Self.browserInUse(history: context.history), mcpTools: mcpTools, taskTools: taskTools, delegateTools: delegateTools, cards: ref != nil, cardsOpen: Self.cardsInUse(history: context.history), choices: ref != nil)
        return (offered, connectorTools, workstation)
    }

    /// Replies back that count as "cards are in use", so show_card is sent from the start.
    static let cardHistoryWindow = 6

    /// Whether one of Ada's replies in this chat used her browser. Then a page is likely open and
    /// the person may come back to it at any point, so every browser tool is sent from the first
    /// call for the rest of the chat. Otherwise only `browser_open`, `browser_look` and
    /// `browser_tabs` are, and the rest follow once she uses one of them or the person asks her
    /// to act on a page.
    public static func browserInUse(history: [ConversationMessage]) -> Bool {
        history.contains { $0.role == .assistant && $0.usedBrowser }
    }

    /// Whether one of Ada's recent replies showed a card: then the person likely wants more of them,
    /// so show_card is sent from the first call. Otherwise it follows once she has used a tool.
    public static func cardsInUse(history: [ConversationMessage]) -> Bool {
        history.suffix(cardHistoryWindow).contains { $0.role == .assistant && !$0.cards.isEmpty }
    }

    private func directAnswer(userText: String, photos photoInput: PhotoInputs = PhotoInputs(), coordinator: AgentProfile, context: ConversationPromptContext, history: [ConversationMessage], language: String, ref: ResponseRef? = nil, conversationID: UUID, writtenFiles: inout [String], toolLog: inout [String], toolActivity: inout [String]) async throws -> String {
        let direct = await directTools(ref: ref, context: context)
        let connectorTools = direct.connectorTools
        let workstation = direct.workstation
        // A message that asks for a card or a click gets those tools from the first call.
        var offeredTools = direct.offered.revealing(askedFor: userText)
        let system = ConversationPrompts.directResponseSystem(coordinator: coordinator, context: context, connectorTools: connectorTools, hasLinkedMissions: !context.missionIDs.isEmpty, hasExtendedTools: access != nil, store: promptStore, language: language)
        let text = context.userTurn(userText, language: language)
        // The context (and, when talking, the voice rules) rides in the user turn instead of the
        // system prompt; budget for it on top of the conversation, so it doesn't crowd out earlier turns.
        let allowance = max(0, ConversationCompactor.estimateTokens(text) - ConversationCompactor.estimateTokens(userText))
        var messages = Self.chatTurns(from: history.dropLast(), images: photoInput.history)
        messages.append(.user(text, images: photoInput.current))
        let state = ToolRunState()
        let summaries = ConversationCompactor.SummaryState()
        let replyCap = await replySpendCap(ownerID: ref?.ownerID)
        var overCap = false
        // Where each finished round's tool results sit in `messages`, so old ones can be shortened.
        var toolRounds: [[Int]] = []
        for round in 0..<Self.maxToolRounds {
            try Task.checkCancellation()
            let stream = streamer(for: ref)
            let reply = try await completeDirect(coordinator: coordinator, system: system, messages: messages, tools: offeredTools.definitions, contextAllowance: allowance, summaries: summaries, onDelta: stream?.handler)
            messages.append(reply.message)
            let calls = reply.message.tool_calls ?? []
            if calls.isEmpty {
                // Machine or browser work that nobody looked at is not done: ask once for a check.
                if state.evidence.shouldNudge {
                    state.evidence.markNudged()
                    stream?.close()
                    if stream != nil { await publishPartial("", in: ref) }
                    messages.append(.user(state.evidence.nudgeText(language: language)))
                    continue
                }
                return reply.message.content ?? ""
            }
            // Text before a tool call is a preamble, not the answer; drop it so the next turn starts clean.
            // Closing the stream keeps a late flush from bringing the preamble back over a tool's step.
            stream?.close()
            if stream != nil { await publishPartial("", in: ref) }
            var roundResults: [Int] = []
            // The reads at the start of the round run side by side; the rest run in order below.
            let together = await runReadsTogether(calls.map { offeredTools.resolved($0) }, offeredTools: offeredTools, state: state, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation)
            for asked in calls {
                // A file or terminal call for the project runs as its project tool.
                let call = offeredTools.resolved(asked)
                let outcome: ToolOutcome
                if let done = together[call.id] {
                    outcome = done
                } else {
                    await beginStep(ToolCatalog.label(for: call, language: language), in: ref)
                    outcome = await executeTool(call: call, offeredTools: offeredTools, state: state, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation)
                }
                writtenFiles.append(contentsOf: state.writtenFiles)
                state.writtenFiles = []
                let shown = Self.workstationFallback(toolName: call.function.name, outcome: outcome, hasWorkstation: workstation != nil)
                messages.append(.tool(id: call.id, content: String(shown.resultText.prefix(32_000)), isError: !shown.succeeded))
                roundResults.append(messages.count - 1)
                toolActivity.append(ChatRecall.transcriptEntry(tool: call.function.name, arguments: call.function.arguments, result: shown.resultText, succeeded: shown.succeeded))
                if toolLog.count < Self.maxToolLogEntries { toolLog.append(Self.toolLogLine(call: call, outcome: shown)) }
                // Once Ada uses her browser, the tools that act on a page are sent from the next call on.
                if offeredTools.family(of: call.function.name) == .browser, offeredTools.holds(.browser) {
                    offeredTools = offeredTools.revealing(.browser)
                }
            }
            // Old results are shortened a block of rounds at a time, so the cached prefix holds in between.
            toolRounds.append(roundResults)
            ToolResultTrim.apply(to: &messages, rounds: toolRounds)
            // A choice card ends the reply: the person answers next. Its lead-in text, if any, is the reply.
            if state.choice != nil { return DSMLToolCalls.strip(reply.message.content ?? "") }
            // Once Ada has used a tool she may have data worth a card, so show_card is sent from the next call.
            if offeredTools.holds(.card) { offeredTools = offeredTools.revealing(.card) }
            // The reply's spending limit stops further tool rounds; Ada answers with what she has.
            if let replyCap, (CostMeter.current?.total ?? 0) >= replyCap {
                overCap = true
                break
            }
            // Warn before the budget runs out, so Ada can wrap up instead of being cut off mid-task.
            let left = Self.maxToolRounds - round - 1
            if left > 0, left <= 2, let last = messages.indices.last, messages[last].role == "tool" {
                messages[last].content = (messages[last].content ?? "") + "\n\n[\(left) tool round\(left == 1 ? "" : "s") left in this reply; finish or say what is still missing.]"
            }
            await beginStep(StepLabel.afterTools(calls.map(\.function.name), language: language), in: ref)
        }
        // The tool budget is spent. Say so, or some models keep "calling" tools by writing the calls as text.
        if overCap {
            messages.append(.user(language == "es"
                ? "Esta respuesta alcanzó el límite de gasto que fijó la persona. Responde ahora con lo que ya sabes, sin llamar a herramientas, y di qué falta y que puede pedirte que continúes."
                : "This reply reached the spending limit the person set. Answer now with what you already have, without calling any tools, and say what is still missing and that they can ask you to continue."))
        } else {
            messages.append(.user(language == "es"
                ? "Ya no quedan pasos de herramientas para esta respuesta. Responde ahora con lo que ya sabes, sin llamar a herramientas, y di qué falta si no pudiste terminar."
                : "No tool steps are left for this reply. Answer now with what you already have, without calling any tools, and say what is still missing if you could not finish."))
        }
        // The same tool list as every round before, with calls switched off: dropping the list
        // would change the request's prefix and lose the provider's cache for the whole reply.
        let final = try await completeDirect(coordinator: coordinator, system: system, messages: messages, tools: offeredTools.definitions, maxTokens: context.spoken ? Self.voiceMaxTokens : nil, allowToolCalls: false, contextAllowance: allowance, summaries: summaries, onDelta: streamer(for: ref)?.handler)
        let answer = final.message.content ?? ""
        if answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return language == "es"
                ? "Usé todos los pasos de herramientas de esta respuesta antes de terminar. Pídeme que continúe y seguiré desde aquí."
                : "I used all the tool steps for this reply before finishing. Ask me to continue and I will pick up from here."
        }
        return answer
    }

    /// Mutable counters for one tool loop: the run budget, how many tasks started, whether a
    /// self-review ran, and the files written so far. One per reply, or one per helper.
    final class ToolRunState {
        var runs = 0
        var tasks = 0
        var delegations = 0
        var helperSaves = 0
        var selfEdits = 0
        var cards = 0
        /// The choice card asked in this reply; the reply ends once it is shown.
        var choice: ChoiceCard?
        /// Set once a self-review runs: memory and skill tools then only suggest.
        var reviewed = false
        var writtenFiles: [String] = []
        /// Machine and browser changes made in this reply that nothing has checked yet.
        var evidence = MachineEvidence()
    }

    /// Runs one tool call. The call must have been offered in this request: the family it was
    /// offered from decides how it runs, which is the same for Ada and for the helpers she delegates to.
    private func executeTool(call: APIToolCall, offeredTools: OfferedTools, state: ToolRunState, context: ConversationPromptContext, language: String, ref: ResponseRef?, conversationID: UUID, coordinator: AgentProfile, workstation: Workstation?, stepID: UUID? = nil) async -> ToolOutcome {
        let offered = offeredTools.names
        let outcome: ToolOutcome
        switch offeredTools.family(of: call.function.name) {
        case nil, .worker:
            outcome = .failure(Self.unknownToolMessage(call.function.name, offered: offered))
        case .chat:
            if call.function.name == "run_program" {
                state.runs += 1
                if state.runs > ChatWorkspaceTools.maxRunsPerTurn {
                    outcome = .failure("Program and terminal run limit reached for this reply (\(ChatWorkspaceTools.maxRunsPerTurn)).")
                } else {
                    outcome = await ChatWorkspaceTools.run(call: call, workspace: workspace, conversationID: conversationID)
                }
            } else if call.function.name == "chat_schedule_run" || call.function.name == "chat_schedule_cancel" {
                let owner = ref?.ownerID
                let automations = self.automations
                let name = AgentTools.arguments(of: call)["name"]?.stringValue
                let projectName = context.projectName, zoneID = context.timeZoneID
                outcome = await ChatWorkspaceTools.run(call: call, workspace: workspace, conversationID: conversationID, timeZone: context.timeZone) { next in
                    guard let owner else { return nil }
                    return try? await automations.setChatSchedule(ownerID: owner, chatID: conversationID, schedule: next, name: name, projectName: projectName, timeZone: zoneID)
                }
            } else {
                outcome = await ChatWorkspaceTools.run(call: call, workspace: workspace, conversationID: conversationID)
            }
            if !outcome.wroteFiles.isEmpty {
                state.writtenFiles.append(contentsOf: outcome.wroteFiles)
                if let ref { await access?.audit.record(ownerID: ref.ownerID, action: "conversation.write", detail: outcome.wroteFiles.joined(separator: ", ")) }
            }
        case .extended:
            guard let access else { outcome = .failure("Workspace access is not available here."); break }
            let isTerminal = call.function.name == "run_terminal" || call.function.name == "project_terminal"
            if isTerminal { state.runs += 1 }
            if isTerminal && state.runs > ChatWorkspaceTools.maxRunsPerTurn {
                outcome = .failure("Program and terminal run limit reached for this reply (\(ChatWorkspaceTools.maxRunsPerTurn)).")
            } else {
                let project = ProjectScope(ownerID: ref?.ownerID ?? "", projectName: context.projectName)
                outcome = await ExtendedWorkspaceTools.run(call: call, workspace: workspace, conversationID: conversationID, project: project, terminal: access.terminal, hosts: access.hosts, actions: access.actions, audit: access.audit)
            }
            if !outcome.wroteFiles.isEmpty { state.writtenFiles.append(contentsOf: outcome.wroteFiles) }
        case .skill:
            if state.reviewed { outcome = .failure(SelfReviewTools.applyLaterMessage) } else { outcome = await SkillTools.run(call: call, skills: skills, ownerID: ref?.ownerID) }
        case .task:
            state.tasks += 1
            if state.tasks > TaskTools.maxPerReply {
                outcome = .failure("Job limit reached for this reply (\(TaskTools.maxPerReply)). Finish with what you have.")
            } else if let ref {
                outcome = await startTask(call: call, parent: offeredTools, state: state, coordinator: coordinator, context: context, language: language, ref: ref, conversationID: conversationID, workstation: workstation)
            } else {
                outcome = .failure("Jobs need a user-owned conversation.")
            }
        case .delegate where call.function.name == HelperTools.saveToolName:
            state.helperSaves += 1
            if state.reviewed {
                outcome = .failure(SelfReviewTools.applyLaterMessage)
            } else if state.helperSaves > HelperTools.maxSavesPerReply {
                outcome = .failure("Specialist role proposal limit reached for this reply (\(HelperTools.maxSavesPerReply)).")
            } else if let ref, let access {
                outcome = await proposeHelper(call: call, access: access, ref: ref, conversationID: conversationID, language: language)
            } else {
                outcome = .failure("Saving a specialist role needs a user-owned conversation with approvals.")
            }
        case .delegate:
            state.delegations += 1
            if state.delegations > HelperTools.maxPerReply {
                outcome = .failure("Specialist limit reached for this reply (\(HelperTools.maxPerReply)). Finish with what you have.")
            } else if let ref {
                outcome = await runHelper(call: call, parent: offeredTools, state: state, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation, stepID: stepID)
            } else {
                outcome = .failure("Specialists need a user-owned conversation.")
            }
        case .trigger:
            let owner = ref?.ownerID
            let automations = self.automations
            let name = AgentTools.arguments(of: call)["name"]?.stringValue
            let projectName = context.projectName, zoneID = context.timeZoneID
            let sink = owner.map { owner in
                TriggerTools.Sink(
                    add: { trigger in
                        await automations.addChatTrigger(ownerID: owner, chatID: conversationID, trigger: trigger, name: name, projectName: projectName, timeZone: zoneID)
                    },
                    remove: { id in
                        await automations.removeChatTrigger(ownerID: owner, chatID: conversationID, triggerID: id)
                    },
                    gmailConnected: offered.contains("gmail_search")
                )
            }
            outcome = await TriggerTools.run(call: call, sink: sink, language: language)
        case .memory:
            if state.reviewed { outcome = .failure(SelfReviewTools.applyLaterMessage) } else { outcome = await MemoryTools.run(call: call, memory: memory, ownerID: ref?.ownerID) }
        case .card:
            state.cards += 1
            if state.cards > InfoCardTools.maxPerReply {
                outcome = .failure("Card limit reached for this reply (\(InfoCardTools.maxPerReply)). Say the rest in text.")
            } else if let ref {
                outcome = await showCard(call: call, in: ref, number: state.cards)
            } else {
                outcome = .failure("Cards need a chat reply to appear in.")
            }
        case .choice:
            if state.choice != nil {
                outcome = .failure("A choice card is already shown in this reply; put every question in that one card.")
            } else if ref?.answeredChoice == true {
                // The person just answered a card: a second card in a row stalls the work.
                outcome = .failure("The person just answered your choice card. Do the work now with their answers, and assume what you must; say what you assumed.")
            } else if context.scheduled {
                outcome = .failure("This run was started by a schedule or trigger, so nobody is here to tap a card. Decide yourself, or ask in your text.")
            } else if let ref {
                outcome = await askChoice(call: call, in: ref, state: state)
            } else {
                outcome = .failure("Choice cards need a chat reply to appear in.")
            }
        case .selfReview where call.function.name == SelfEditTools.toolName:
            state.selfEdits += 1
            if !state.reviewed {
                outcome = .failure("Self-edit proposals come out of a self-review: call self_review_recent first, then propose. Nothing was proposed.")
            } else if state.selfEdits > SelfEditTools.maxPerReply {
                outcome = .failure("Proposal limit reached for this reply (\(SelfEditTools.maxPerReply)). Say the rest in your review.")
            } else if let ref, let access {
                outcome = await proposeSelfEdit(call: call, access: access, ref: ref, conversationID: conversationID, language: language)
            } else {
                outcome = .failure("Proposals need a user-owned conversation with approvals.")
            }
        case .selfReview:
            // From here on this reply only suggests; memory and skill tools refuse until the user picks.
            state.reviewed = true
            outcome = await SelfReviewTools.run(call: call, ownerID: ref?.ownerID, conversations: conversations, missions: store, actions: access?.actions, spend: access?.spend)
        case .selfCheck:
            outcome = await selfCheck(offered: offeredTools, ref: ref, context: context)
        case .mission:
            outcome = await ConversationMissionTools.run(call: call, store: store, allowedMissionIDs: Set(context.missionIDs))
        case .workstation:
            guard let workstation, let access, let ref else { outcome = .failure("Workstation access is not available here."); break }
            guard WorkstationTools.approvalNames.contains(call.function.name) else {
                outcome = await WorkstationTools.run(call: call, workstation: workstation)
                if outcome.succeeded, ["workstation_status", "workstation_job", "workstation_jobs"].contains(call.function.name) { state.evidence.recordCheck() }
                if call.function.name == "workstation_status" { state.evidence.journalRead.insert(await workstation.limitsKey) }
                break
            }
            state.runs += 1
            if state.runs > ChatWorkspaceTools.maxRunsPerTurn {
                outcome = .failure("Program and terminal run limit reached for this reply (\(ChatWorkspaceTools.maxRunsPerTurn)).")
                break
            }
            let command = (AgentTools.arguments(of: call)["command"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { outcome = .failure("A command is required. Nothing ran."); break }
            let shown = command.count > 80 ? String(command.prefix(77)) + "…" : command
            // The machine is checked before a card is made: kill switch, health probe, folder limits and,
            // for a change, the statement of what changes and how to undo it.
            if let refused = await WorkstationTools.review(call: call, workstation: workstation) { outcome = refused; break }
            let changes = WorkstationTools.changesMachine(call)
            // Before changing a machine again, Ada reads what was changed on it before.
            let machineKey = await workstation.limitsKey
            if changes, !state.evidence.journalRead.contains(machineKey) {
                state.evidence.journalRead.insert(machineKey)
                let lines = await workstation.journalTail()
                if !lines.isEmpty {
                    outcome = .failure(MachineSafety.journalReport(lines, machine: workstation.config.name ?? machineKey) + "\nIf your command still fits after reading this, call it again unchanged. Nothing ran.")
                    break
                }
            }
            let machineLocation = await workstation.location
            let machineName = workstation.config.name ?? machineLocation
            outcome = await gatedWrite(
                call: call, kind: .workstation, access: access, ownerID: ref.ownerID, conversationID: conversationID,
                title: "Run on the workstation: \(shown)", ranTitle: "Ran on the workstation: \(shown)", detail: WorkstationTools.cardDetail(call: call, machine: machineName)
            ) {
                let result = await WorkstationTools.execute(toolName: call.function.name, rawArguments: call.function.arguments, workstation: workstation, by: String(ref.ownerID.prefix(8)))
                if result.succeeded {
                    if MachineSafety.isCheck(command) { state.evidence.recordCheck() } else if changes { state.evidence.recordChange("workstation: \(shown)") }
                }
                return result
            }
        case .browser:
            guard let access, let ref, let link = await browser(ownerID: ref.ownerID) else { outcome = .failure("Ada's browser is not available here."); break }
            if let workstation, let stop = await workstation.stopReason() { outcome = .failure(stop); break }
            await markUsedBrowser(in: ref)
            let workspace = self.workspace
            let see = call.function.name == "browser_screenshot" ? await screenshotViewer(for: coordinator) : nil
            let step = await BrowserTools.run(call: call, link: link, see: see, readFile: { name in
                await workspace.readData(conversationID: conversationID, name: name, limit: BrowserTools.maxFileBytes)
            }) { name, data in
                await workspace.writeData(conversationID: conversationID, name: name, data: data, limit: 4_000_000)
            }
            switch step {
            case .done(let result):
                outcome = result
                if result.succeeded {
                    // A picture or a look at the page checks earlier work; typing, pasting and uploading are changes to check.
                    if ["browser_look", "browser_screenshot"].contains(call.function.name) {
                        state.evidence.recordCheck()
                    } else if ["browser_type", "browser_paste", "browser_upload_file", "browser_select", "browser_drag"].contains(call.function.name) {
                        state.evidence.recordChange("browser: " + BrowserTools.auditLine(call: call))
                    }
                }
                if !result.wroteFiles.isEmpty { state.writtenFiles.append(contentsOf: result.wroteFiles) }
                if !BrowserTools.readNames.contains(call.function.name) {
                    await access.audit.record(ownerID: ref.ownerID, action: "browser.action", detail: BrowserTools.auditLine(call: call) + (result.succeeded ? "" : " (did not run)"))
                }
            case .needsApproval(let title, let detail, let arguments, let risk):
                let lifetime = await access.permissions.approvalLifetime(ownerID: ref.ownerID)
                let action = AgentActionRequest(
                    ownerID: ref.ownerID, conversationID: conversationID, kind: .browser,
                    title: title, detail: detail,
                    toolName: call.function.name, arguments: .object([("raw", .string(arguments))]), lifetime: lifetime
                )
                let saved = await access.actions.request(action)
                await access.audit.record(ownerID: ref.ownerID, action: "browser.approval-requested", detail: "\(risk.rawValue): \(title.prefix(200))")
                outcome = ToolOutcome(resultText: "Approval requested (\(saved.id.uuidString)): this would \(risk.phrase), so the person approves it on a card; this is the routine flow. Do not retry it and do not ask whether to go ahead. Nothing has happened yet. Do other work that does not depend on it, or end your reply saying it is waiting for approval. Once approved it runs once, only on this same page, and the outcome appears under approval requests on a later turn; look at the page again then.")
            }
        case .mcp:
            guard let mcp = access?.mcp, await mayUseSharedAccounts(ownerID: ref?.ownerID) else { outcome = .failure("MCP servers are not available here."); break }
            if await mcp.isReadOnly(call.function.name) {
                outcome = await mcp.call(call.function.name, rawArguments: call.function.arguments)
            } else if let access, let ref {
                outcome = await gatedWrite(
                    call: call, kind: .mcpCall, access: access, ownerID: ref.ownerID, conversationID: conversationID,
                    title: "Approve \(call.function.name)", ranTitle: "Ran \(call.function.name) automatically", detail: "Ada wants to call a tool on a connected MCP server. Review the exact arguments. Nothing has been sent yet."
                ) {
                    await mcp.call(call.function.name, rawArguments: call.function.arguments)
                }
            } else {
                outcome = .failure("A user-owned conversation is required to approve MCP tool calls.")
            }
        case .connector:
            guard let connectors, await mayUseSharedAccounts(ownerID: ref?.ownerID) else { outcome = .failure("No connector is available for this tool."); break }
            if ConnectorHub.readOnlyToolNames.contains(call.function.name) {
                outcome = await connectors.run(call: call, readOnly: true)
            } else if let ref {
                let decision = await access?.permissions.decide(ownerID: ref.ownerID, toolName: call.function.name, arguments: AgentTools.arguments(of: call)) ?? .ask(nil)
                if case .deny(let reason) = decision {
                    outcome = .failure(reason)
                    break
                }
                if case .allow = decision {
                    let result = await connectors.run(call: call, approved: true)
                    let record = AgentActionRequest(
                        ownerID: ref.ownerID, conversationID: conversationID, kind: .connectorWrite,
                        title: "Ran \(call.function.name) automatically", detail: "Your standing permission for this tool allowed it without an approval card.",
                        toolName: call.function.name, arguments: .object([("raw", .string(call.function.arguments))])
                    )
                    await access?.actions.recordAutomatic(record, result: result.resultText, succeeded: result.succeeded)
                    outcome = result.succeeded
                        ? ToolOutcome(resultText: "Ran without an approval card because the user's standing permission allows it.\n\n" + result.resultText)
                        : result
                    break
                }
                var reason: String?
                if case .ask(let why) = decision { reason = why }
                let lifetime = await access?.permissions.approvalLifetime(ownerID: ref.ownerID) ?? 15 * 60
                let action = AgentActionRequest(
                    ownerID: ref.ownerID, conversationID: conversationID, kind: .connectorWrite,
                    title: "Approve \(call.function.name)", detail: "Ada requested an external connector write. Review the exact arguments. Nothing has been sent or changed yet." + (reason.map { " " + $0 } ?? ""),
                    toolName: call.function.name, arguments: .object([("raw", .string(call.function.arguments))]), lifetime: lifetime
                )
                if let saved = await access?.actions.request(action) {
                    let why = reason.map { " \($0)" } ?? ""
                    outcome = ToolOutcome(resultText: "Approval requested (\(saved.id.uuidString)).\(why) The user sees the approval card with the exact action and approves or denies it there; this is the routine flow. Do not retry this write, do not explain approvals or point the user to the card, and do not ask whether to go ahead. Nothing has run yet; the outcome will appear under approval requests in your context on a later turn.")
                } else {
                    outcome = .failure("Connector approvals are not available. No external write was performed.")
                }
            } else {
                outcome = .failure("A user-owned conversation is required to approve connector writes.")
            }
        }
        return outcome
    }

    /// Puts Ada's proposed helper role on an approval card. It always asks: no standing permission
    /// covers it, and the approval route applies it (see AccessRoutes).
    private func proposeHelper(call: APIToolCall, access: ConversationAccess, ref: ResponseRef, conversationID: UUID, language: String) async -> ToolOutcome {
        let request: HelperTools.SaveRequest
        switch HelperTools.saveRequest(from: call) {
        case .failure(let error): return .failure(error.message)
        case .success(let valid): request = valid
        }
        let current = await helpers.helper(for: request.function, ownerID: ref.ownerID)
        if request.undo && current == nil { return .failure("There is no saved role for \(request.name) to undo.") }
        let card = HelperTools.card(for: request, current: current, language: language)
        let lifetime = await access.permissions.approvalLifetime(ownerID: ref.ownerID)
        let action = AgentActionRequest(
            ownerID: ref.ownerID, conversationID: conversationID, kind: .helperSave,
            title: card.title, detail: card.detail,
            toolName: call.function.name, arguments: .object([("raw", .string(call.function.arguments))]), lifetime: lifetime
        )
        let saved = await access.actions.request(action)
        await access.audit.record(ownerID: ref.ownerID, action: "helper.proposed", detail: "\(request.name)\(request.undo ? " undo" : ""): \(request.reason.prefix(200))")
        return ToolOutcome(resultText: "Approval requested (\(saved.id.uuidString)). The user sees the proposed role on an approval card and approves or denies it there; this is the routine flow. Do not retry this call. Nothing has changed yet; until it is approved, specialists keep their current role.")
    }

    /// Puts one proposed change to Ada's own notes on an approval card. It always asks: no standing
    /// permission covers it, and the approval route applies it (see AccessRoutes).
    private func proposeSelfEdit(call: APIToolCall, access: ConversationAccess, ref: ResponseRef, conversationID: UUID, language: String) async -> ToolOutcome {
        let request: SelfEditTools.Request
        switch SelfEditTools.request(from: call) {
        case .failure(let error): return .failure(error.message)
        case .success(let valid): request = valid
        }
        let open = await access.actions.recent(ownerID: ref.ownerID, since: Date().addingTimeInterval(-3 * 86_400)).filter { $0.kind == .selfEdit && $0.status == .pending }.count
        if open >= SelfEditTools.maxOpen {
            return .failure("\(open) of your proposals are still waiting for an answer (the limit is \(SelfEditTools.maxOpen)). Mention the rest in your review and wait.")
        }
        let notes = await memory.state(ownerID: ref.ownerID)
        guard notes.enabled else { return .failure("Workspace memory is turned off, so notes cannot change. Nothing was proposed.") }
        var current: PinnedMemory?
        var undoing: SelfEditEntry?
        switch request.kind {
        case .add:
            if notes.pinned.contains(where: { $0.text.caseInsensitiveCompare(request.text) == .orderedSame }) { return .failure("That note is already remembered. Nothing was proposed.") }
        case .replace, .remove:
            switch SelfEditTools.resolve(request.target, in: notes.pinned) {
            case .failure(let error): return .failure(error.message)
            case .success(let found): current = found
            }
        case .undo:
            guard let entry = await SelfEditLog(root: store.root).entry(ownerID: ref.ownerID, matching: request.change), entry.kind != .undo, entry.undoneAt == nil else {
                return .failure("There is no applied self-edit \(request.change) left to undo. Nothing was proposed.")
            }
            undoing = entry
        }
        let card = SelfEditTools.card(for: request, current: current, undoing: undoing, language: language)
        let lifetime = await access.permissions.approvalLifetime(ownerID: ref.ownerID)
        let action = AgentActionRequest(
            ownerID: ref.ownerID, conversationID: conversationID, kind: .selfEdit,
            title: card.title, detail: card.detail,
            toolName: call.function.name, arguments: .object([("raw", .string(call.function.arguments))]), lifetime: lifetime
        )
        let saved = await access.actions.request(action)
        await access.audit.record(ownerID: ref.ownerID, action: "self.edit.proposed", detail: "\(request.kind.rawValue): \(request.reason.prefix(200)) (\(saved.id.uuidString.prefix(8)))")
        return ToolOutcome(resultText: SelfEditTools.proposedMessage)
    }

    /// What `self_check` answers: the tools in this reply's list, the gates behind them and what is held back.
    private func selfCheck(offered: OfferedTools, ref: ResponseRef?, context: ConversationPromptContext) async -> ToolOutcome {
        var gates: [SelfCheckTool.Gate] = []
        let ownerID = ref?.ownerID
        let shared = await mayUseSharedAccounts(ownerID: ownerID)
        gates.append(.init(name: "Shared accounts (Gmail, Google Ads, GitHub, Cloudflare, MCP servers)", isOn: shared, detail: shared ? "you may use them." : "an admin has not given this person access, so those tools are not offered."))
        if let connectors, shared {
            for id in ConnectorID.allCases where id != .web {
                let status = await connectors.status(for: id)
                guard status.enabled, status.configured else {
                    gates.append(.init(name: status.name, isOn: false, detail: status.enabled ? "not connected; the person or an admin connects it in Settings > Connections." : "switched off in Settings > Connections."))
                    continue
                }
                let writes: [(String, Bool)]
                switch id {
                case .gmail: writes = [("send email", status.permissions.sendEmail), ("create drafts", status.permissions.createDraft)]
                case .googleads: writes = [("\"Allow Google Ads changes\"", status.permissions.adsWrite)]
                case .cloudflare: writes = [("DNS writes and cache purge", status.permissions.dnsWrite)]
                case .github: writes = [("branch writes and comments", status.permissions.githubWrite)]
                case .indigo: writes = [("\"Allow Indigo changes\"", status.permissions.indigoWrite)]
                case .web: writes = []
                }
                let offOnes = writes.filter { !$0.1 }.map(\.0)
                gates.append(.init(name: status.name, isOn: offOnes.isEmpty, detail: offOnes.isEmpty ? "connected; changes still need the person's approval." : "connected, reading only: \(offOnes.joined(separator: ", ")) switched off. An admin turns it on in Settings > Connections > \(status.name)."))
            }
        }
        let hasMachine = await workstation(ownerID: ownerID) != nil
        gates.append(.init(name: "Workstation", isOn: hasMachine, detail: hasMachine ? "you can run commands on it; each command needs approval unless a standing permission allows it." : "not available to this person (an admin allows it per person), or switched off on this server."))
        let hasBrowser = await browser(ownerID: ownerID) != nil
        gates.append(.init(name: "Browser", isOn: hasBrowser, detail: hasBrowser ? "you can drive it." : "not available to this person, or switched off on this server."))
        if let ownerID, let access {
            let policy = await access.permissions.policy(ownerID: ownerID)
            if policy.paused { gates.append(.init(name: "\"Pause all\"", isOn: true, detail: "every action asks first, whatever the standing permissions say.")) }
            if let cap = policy.dailySpendCapUSD {
                let spent = await access.spend.today(ownerID: ownerID)
                gates.append(.init(name: "Daily spending limit", isOn: true, detail: String(format: "$%.2f spent of $%.2f today (UTC).", spent, cap)))
            }
        }
        if context.scheduled { gates.append(.init(name: "Scheduled run", isOn: true, detail: "nobody is here to tap a choice card; decide yourself or say it in text.")) }
        return ToolOutcome(resultText: SelfCheckTool.report(offered: offered, gates: gates))
    }

    /// Runs one `delegate` call to the end: the helper gets the tools Ada handed it (a subset of her
    /// own, dispatched exactly as hers are), works for a few rounds, and reports back. Approval cards,
    /// standing permissions, the run budget and the spending limit apply as they do for Ada.
    private func runHelper(call: APIToolCall, parent: OfferedTools, state: ToolRunState, context: ConversationPromptContext, language: String, ref: ResponseRef, conversationID: UUID, coordinator: AgentProfile, workstation: Workstation?, maxRounds: Int = HelperTools.maxRounds, stepID: UUID? = nil) async -> ToolOutcome {
        let request: HelperTools.Request
        switch HelperTools.request(from: call, saved: await helpers.all(ownerID: ref.ownerID)) {
        case .failure(let error): return .failure(error.message)
        case .success(var valid):
            if let id = valid.skillID {
                guard let skill = await skills.skill(id: id, for: ref.ownerID), skill.enabled else {
                    let known = await skills.enabled(for: ref.ownerID).map(\.id).joined(separator: ", ")
                    return .failure("No enabled skill \"\(id)\". Enabled skills: \(known.isEmpty ? "none" : known). Leave skill out, or put the steps in the brief.")
                }
                valid.procedure = String(SkillTeams.procedureBlock(skill).trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000))
            }
            request = valid
        }
        // A specialist has a narrow job and a short run, so it gets every tool its groups allow at once.
        let offeredTools = parent.restricted { name, family in HelperTools.allows(name: name, family: family, groups: request.groups) }.revealingAll()
        let es = language == "es"
        // A specialist running beside others has a step of its own, which it relabels as it works.
        await showHelperStep(es ? "\(request.name) está trabajando" : "\(request.name) is working", stepID: stepID, in: ref)
        var line = AgentActivity(agentID: UUID(), agentName: request.name, summary: HelperTools.firstLine(request.task, limit: 160), state: "working", teamName: HelperTools.activityLabel)
        await showHelper(line, in: ref)
        await access?.audit.record(ownerID: ref.ownerID, action: "delegate", detail: "\(request.name) [\(request.groups.map(\.rawValue).sorted().joined(separator: ","))]: \(request.task.prefix(200))")
        let system = HelperTools.systemPrompt(request: request, language: language, tools: offeredTools.definitions.map(\.function.name).sorted(), background: Self.helperBackground(context))
        var messages: [APIMessage] = [.user(request.task)]
        let helperState = ToolRunState()
        // The same trimming as Ada's own reply: old rounds are summed up when the run outgrows the
        // model's window, and a context overflow is retried smaller instead of failing the specialist.
        let summaries = ConversationCompactor.SummaryState()
        var toolLog: [String] = []
        var rounds = 0
        var stopped = false
        let replyCap = await replySpendCap(ownerID: ref.ownerID)
        // Specialists run on the provider's fast model; judgeAda keeps Ada's own.
        var profile = Self.specialistProfile(for: coordinator, function: request.function, providers: await store.loadProviders())
        do {
            var report = ""
            var finished = false
            for _ in 0..<maxRounds {
                try Task.checkCancellation()
                let reply: LLMReply
                do {
                    reply = try await completeDirect(coordinator: profile, system: system, messages: messages, tools: offeredTools.definitions.isEmpty ? nil : offeredTools.definitions, purpose: "helper", summaries: summaries)
                } catch let error as LLMError where rounds == 0 && profile.model != coordinator.model && Self.mayBeModelRejection(error) {
                    // The provider does not know the fast model (an older account, a proxy with other
                    // names). Do the work on Ada's own model rather than fail the specialist.
                    await access?.audit.record(ownerID: ref.ownerID, action: "delegate.model_fallback", detail: "\(request.name): \(profile.model) refused (\(error.message.prefix(160))); using \(coordinator.model)")
                    profile = coordinator
                    reply = try await completeDirect(coordinator: profile, system: system, messages: messages, tools: offeredTools.definitions.isEmpty ? nil : offeredTools.definitions, purpose: "helper", summaries: summaries)
                }
                rounds += 1
                messages.append(reply.message)
                let calls = reply.message.tool_calls ?? []
                if calls.isEmpty {
                    if helperState.evidence.shouldNudge {
                        helperState.evidence.markNudged()
                        messages.append(.user(helperState.evidence.nudgeText(language: language)))
                        continue
                    }
                    report = reply.message.content ?? ""
                    finished = true
                    break
                }
                let together = await runReadsTogether(calls.map { offeredTools.resolved($0) }, offeredTools: offeredTools, state: helperState, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation, helperName: request.name, stepID: stepID)
                for askedInner in calls {
                    let inner = offeredTools.resolved(askedInner)
                    let outcome: ToolOutcome
                    if let done = together[inner.id] {
                        outcome = done
                    } else {
                        // The helper's own tool calls show as steps too: "researchAda: Searching the web for …".
                        await showHelperStep("\(request.name): \(ToolCatalog.label(for: inner, language: language))", stepID: stepID, in: ref)
                        outcome = await executeTool(call: inner, offeredTools: offeredTools, state: helperState, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation)
                    }
                    messages.append(.tool(id: inner.id, content: String(outcome.resultText.prefix(32_000)), isError: !outcome.succeeded))
                    if toolLog.count < Self.maxToolLogEntries { toolLog.append(Self.toolLogLine(call: inner, outcome: outcome)) }
                }
                if let replyCap, (CostMeter.current?.total ?? 0) >= replyCap { break }
            }
            if !finished {
                stopped = true
                messages.append(.user("No tool steps are left. Report now with what you have, without calling tools, and say what is missing."))
                report = try await completeDirect(coordinator: profile, system: system, messages: messages, tools: nil, purpose: "helper", summaries: summaries).message.content ?? ""
                rounds += 1
            }
            // Changes the specialist left unchecked go to its report, to the reply that asked, and to a job's check.
            if let unchecked = helperState.evidence.reportLine { report += "\n\n" + unchecked }
            state.evidence.absorb(helperState.evidence)
            line.state = report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "failed" : "done"
            line.summary = HelperTools.firstLine(report, limit: 160, fallback: line.summary)
            line.updatedAt = Date()
            await showHelper(line, in: ref)
            state.writtenFiles.append(contentsOf: helperState.writtenFiles)
            if stepID == nil { await beginStep(es ? "Revisando el informe de \(request.name)" : "Checking \(request.name)'s report", in: ref) }
            return HelperTools.result(request: request, report: report, files: Array(NSOrderedSet(array: helperState.writtenFiles).array.compactMap { $0 as? String }), toolLog: toolLog, rounds: rounds, stoppedEarly: stopped)
        } catch is CancellationError {
            return .failure("\(request.name) was stopped.")
        } catch {
            line.state = "failed"
            line.updatedAt = Date()
            await showHelper(line, in: ref)
            return .failure("\(request.name) could not finish: \(error.localizedDescription)")
        }
    }

    // MARK: - Reads side by side

    /// Whether a call only reads, so it can run beside other reads: workspace, project and job
    /// file reads, connector reads, and specialists handed nothing but reading. Writes, programs,
    /// approvals, the browser (there is one), the workstation, MCP tools and cards stay in order.
    static func readsOnly(_ call: APIToolCall, family: ToolFamily?, saved: [SavedHelper] = []) -> Bool {
        let name = call.function.name
        switch family {
        case .chat?, .extended?, .mission?:
            if ["run_program", "run_terminal", "project_terminal", "chat_schedule_run", "chat_schedule_cancel"].contains(name) { return false }
            return ToolCatalog.spec(name)?.access == .read
        case .connector?:
            return ConnectorHub.readOnlyToolNames.contains(name)
        case .delegate?:
            guard name != HelperTools.saveToolName, case .success(let request) = HelperTools.request(from: call, saved: saved) else { return false }
            return request.groups == [.read]
        default:
            return false
        }
    }

    /// Runs the read-only calls at the start of a round at the same time and returns their outcomes
    /// by call ID. Calls after the first one that changes something are left to run in order, so a
    /// read never overtakes a write it was meant to see. Each read gets its own step, finished as
    /// it comes back. With one read or none, nothing runs here.
    private func runReadsTogether(_ calls: [APIToolCall], offeredTools: OfferedTools, state: ToolRunState, context: ConversationPromptContext, language: String, ref: ResponseRef?, conversationID: UUID, coordinator: AgentProfile, workstation: Workstation?, helperName: String? = nil, stepID: UUID? = nil) async -> [String: ToolOutcome] {
        let saved = ref == nil ? [] : await helpers.all(ownerID: ref?.ownerID)
        let reads = Array(calls.prefix { Self.readsOnly($0, family: offeredTools.family(of: $0.function.name), saved: saved) })
        guard reads.count > 1 else { return [:] }
        let labels = reads.map { call in
            let label = ToolCatalog.label(for: call, language: language)
            return helperName.map { "\($0): \(label)" } ?? label
        }
        // Inside a specialist that runs beside others, its one step says what it is doing.
        var steps: [UUID] = []
        if let stepID {
            await showHelperStep(labels.joined(separator: " · "), stepID: stepID, in: ref)
        } else {
            steps = await beginSteps(labels, in: ref)
        }
        return await withTaskGroup(of: (Int, ToolOutcome).self) { group in
            for (index, call) in reads.enumerated() {
                let own = index < steps.count ? steps[index] : nil
                group.addTask {
                    // A specialist started here relabels its own step instead of taking over the list.
                    let outcome = await self.executeTool(call: call, offeredTools: offeredTools, state: state, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation, stepID: own)
                    return (index, outcome)
                }
            }
            var outcomes: [String: ToolOutcome] = [:]
            for await (index, outcome) in group {
                outcomes[reads[index].id] = outcome
                if index < steps.count { await finishStep(steps[index], failed: !outcome.succeeded, in: ref) }
            }
            return outcomes
        }
    }

    /// Finishes the working steps and starts several at once, for calls that run side by side.
    private func beginSteps(_ labels: [String], in ref: ResponseRef?) async -> [UUID] {
        guard let ref else { return [] }
        let steps = labels.map { MessageStep(label: $0) }
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
            guard message.status == .running else { return }
            Self.advanceStep(&message, to: steps[0].label)
            message.steps[message.steps.count - 1] = steps[0]
            message.steps.append(contentsOf: steps.dropFirst())
        }
        return steps.map(\.id)
    }

    /// Marks one of several side-by-side steps finished, leaving the others working.
    private func finishStep(_ id: UUID, failed: Bool, in ref: ResponseRef?) async {
        guard let ref else { return }
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
            guard message.status == .running, let index = message.steps.firstIndex(where: { $0.id == id }), message.steps[index].state == "working" else { return }
            message.steps[index].state = failed ? "failed" : "done"
            message.steps[index].finishedAt = Date()
        }
    }

    /// A specialist's progress: its own step when it runs beside others, else the next step of the reply.
    private func showHelperStep(_ label: String, stepID: UUID?, in ref: ResponseRef?) async {
        guard let stepID else {
            await beginStep(label, in: ref)
            return
        }
        guard let ref else { return }
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
            guard message.status == .running, let index = message.steps.firstIndex(where: { $0.id == stepID }), message.steps[index].state == "working" else { return }
            message.steps[index].label = label
        }
    }

    /// The time, person, language and remembered preferences a specialist works with.
    static func helperBackground(_ context: ConversationPromptContext) -> HelperTools.Background {
        let zone = context.timeZone
        let known = context.timeZoneID.flatMap(TimeZone.init(identifier:)) != nil
        let time = "Current time for the person: \(ConversationPromptContext.describe(context.now, in: zone))" + (known ? "." : " (their time zone is unknown, so this is UTC).")
        return HelperTools.Background(time: time, person: context.personName, preferences: context.memory)
    }

    /// Adds or updates a helper's line in the running reply's activity.
    private func showHelper(_ line: AgentActivity, in ref: ResponseRef) async {
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
            guard message.status == .running else { return }
            if let index = message.activity.firstIndex(where: { $0.id == line.id }) {
                message.activity[index] = line
            } else {
                message.activity.append(line)
            }
        }
    }

    /// Where the OS sandbox is missing (Railway cannot start bubblewrap), `run_program` and the terminals
    /// refuse to run. When Ada has a workstation, that refusal points her there instead of ending the task.
    static func workstationFallback(toolName: String, outcome: ToolOutcome, hasWorkstation: Bool) -> ToolOutcome {
        guard hasWorkstation, !outcome.succeeded, ["run_program", "run_terminal", "project_terminal"].contains(toolName),
              outcome.resultText.contains("OS sandbox") || outcome.resultText.contains("persistent terminal is unavailable") else { return outcome }
        let reason = outcome.resultText
            .replacingOccurrences(of: " Tell the user; do not try to work around it.", with: "")
            .replacingOccurrences(of: " No command was run.", with: "")
        return .failure(reason + " Your workstation is available, so do the work there instead of telling the user it cannot be done: write files and run programs with workstation_run (for example a heredoc into a file, then python3 or node on it), and use git there for commits and branches. It goes through the normal approval cards unless a standing permission allows the command. If a git push is refused for missing credentials, say exactly that.")
    }

    /// The workstation, when the server turned it on and this owner may use it.
    /// Ada's browser, when the server has one she can drive and this owner may use it (admins only).
    private func browser(ownerID: String?) async -> BrowserLink? {
        guard let ownerID, let access, let browser = await access.browserFor(ownerID), browser.drivable else { return nil }
        return browser
    }

    /// True when there is no owner to check (nothing user-owned runs) or the owner may use shared accounts.
    private func mayUseSharedAccounts(ownerID: String?) async -> Bool {
        guard let ownerID, let access else { return true }
        return await access.sharedAccountsOwner(ownerID)
    }

    private func workstation(ownerID: String?) async -> Workstation? {
        guard let ownerID, let access, let workstation = await access.workstationFor(ownerID), await workstation.enabled else { return nil }
        return workstation
    }

    /// A call that changes something outside the workspace: refused, run under a standing
    /// permission, or turned into an approval card that runs `execute` once approved.
    private func gatedWrite(call: APIToolCall, kind: AgentActionRequest.Kind, access: ConversationAccess, ownerID: String, conversationID: UUID, title: String, ranTitle: String, detail: String, execute: () async -> ToolOutcome) async -> ToolOutcome {
        let raw: JSONValue = .object([("raw", .string(call.function.arguments))])
        let decision = await access.permissions.decide(ownerID: ownerID, toolName: call.function.name, arguments: AgentTools.arguments(of: call))
        switch decision {
        case .deny(let reason):
            return .failure(reason)
        case .allow:
            let result = await execute()
            let record = AgentActionRequest(
                ownerID: ownerID, conversationID: conversationID, kind: kind,
                title: ranTitle,
                detail: "Your standing permission for this tool allowed it without an approval card.",
                toolName: call.function.name, arguments: raw
            )
            await access.actions.recordAutomatic(record, result: result.resultText, succeeded: result.succeeded)
            return result.succeeded ? ToolOutcome(resultText: "Ran without an approval card because the user's standing permission allows it.\n\n" + result.resultText) : result
        case .ask(let reason):
            let lifetime = await access.permissions.approvalLifetime(ownerID: ownerID)
            let action = AgentActionRequest(
                ownerID: ownerID, conversationID: conversationID, kind: kind,
                title: title, detail: detail + (reason.map { " " + $0 } ?? ""),
                toolName: call.function.name, arguments: raw, lifetime: lifetime
            )
            let saved = await access.actions.request(action)
            let why = reason.map { " \($0)" } ?? ""
            return ToolOutcome(resultText: "Approval requested (\(saved.id.uuidString)).\(why) The user sees the approval card with the exact action and approves or denies it there; this is the routine flow. Do not retry this call, do not explain approvals or point the user to the card, and do not ask whether to go ahead. Nothing has run yet; the outcome will appear under approval requests in your context on a later turn.")
        }
    }

    /// The owner's per-reply spending limit, if one is set.
    private func replySpendCap(ownerID: String?) async -> Double? {
        guard let ownerID, let access else { return nil }
        return await access.permissions.policy(ownerID: ownerID).replySpendCapUSD
    }

    /// The reply to send instead of working when today's estimated spend has reached the owner's cap.
    private func dailyCapNotice(ownerID: String, language: String) async -> String? {
        guard let access, let cap = await access.permissions.policy(ownerID: ownerID).dailySpendCapUSD else { return nil }
        let spent = await access.spend.today(ownerID: ownerID)
        guard spent >= cap else { return nil }
        let amount = String(format: "%.2f", cap)
        return language == "es"
            ? "Hoy ya alcancé el límite de gasto diario de $\(amount), así que no empecé este trabajo. El límite se reinicia a medianoche (UTC), o un administrador puede subirlo en Ajustes, en Lo que Ada puede hacer sola."
            : "I've reached today's spending limit of $\(amount), so I didn't start on this. It resets at midnight UTC, or an admin can raise it in Settings under What Ada can do alone."
    }

    /// The result for a call to a tool that was not offered: names the closest real tools so the
    /// model can correct itself instead of guessing again.
    static func unknownToolMessage(_ name: String, offered: Set<String>) -> String {
        let words = Set(name.lowercased().split(whereSeparator: { $0 == "_" || $0 == "-" }).map(String.init))
        let scored = offered.map { candidate -> (String, Int) in
            let parts = Set(candidate.split(separator: "_").map(String.init))
            return (candidate, parts.intersection(words).count)
        }
        let close = scored.filter { $0.1 > 0 }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.prefix(3).map(\.0)
        let suggestion = close.isEmpty ? "" : " Closest available: \(close.joined(separator: ", "))."
        return "Unknown tool: \(name). It is not available in this reply, so nothing ran and no approval was requested.\(suggestion) Use only the tools listed for this reply."
    }

    /// Streams text into the running response, throttled so storage is not rewritten per token.
    private func streamer(for ref: ResponseRef?) -> PartialTextStream? {
        guard let ref else { return nil }
        return PartialTextStream { [weak self] text in
            await self?.publishPartial(text, in: ref)
        }
    }

    /// Shows in-progress text on the running response. Never touches a response that has finished.
    /// Flags the reply as using the browser, so the web app opens the live window beside the chat.
    /// Checks a `show_card` call and adds the card to the running reply, so it shows at once and stays in the chat.
    private func showCard(call: APIToolCall, in ref: ResponseRef, number: Int) async -> ToolOutcome {
        switch InfoCardTools.card(from: AgentTools.arguments(of: call)) {
        case .failure(let error):
            return .failure(error.message)
        case .success(let card):
            do {
                _ = try await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
                    message.cards.append(card)
                }
                return ToolOutcome(resultText: InfoCardTools.shownMessage(card, number: number))
            } catch {
                return .failure("The card could not be saved, so it is not shown. Give the information in text.")
            }
        }
    }

    /// Checks an `ask_choice` call and puts the card on the running reply, which then ends.
    private func askChoice(call: APIToolCall, in ref: ResponseRef, state: ToolRunState) async -> ToolOutcome {
        switch ChoiceCardTools.card(from: AgentTools.arguments(of: call)) {
        case .failure(let error):
            return .failure(error.message)
        case .success(let card):
            do {
                _ = try await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
                    message.choice = card
                }
                state.choice = card
                return ToolOutcome(resultText: ChoiceCardTools.shownMessage)
            } catch {
                return .failure("The choice card could not be saved, so it is not shown. Ask in text instead.")
            }
        }
    }

    private func markUsedBrowser(in ref: ResponseRef) async {
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
            guard message.status == .running, !message.usedBrowser else { return }
            message.usedBrowser = true
        }
    }

    private func publishPartial(_ text: String, in ref: ResponseRef?) async {
        guard let ref else { return }
        // The trailing suggestions block is metadata for quick replies, not part of what Ada says.
        var visible = text.range(of: "```suggestions", options: .caseInsensitive).map { String(text[..<$0.lowerBound]) } ?? text
        // A spoken reply is read in full, so it has no separate spoken part. A stray ```details line
        // from an older prompt is folded into the text, and read with the rest.
        if ref.spoken { visible = ConversationPrompts.extractDetails(visible).screen }
        // Streamed text stays in memory; the chat file is written on the next step change and at the end.
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID, persist: false) { message in
            guard message.status == .running else { return }
            message.text = visible
            message.speech = nil
            // "Writing the answer" starts when words actually arrive, not while Ada is still thinking.
            if !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let last = message.steps.last, last.state == "working", StepLabel.isWaiting(last.label) {
                Self.advanceStep(&message, to: StepLabel.writing(ref.language))
            }
        }
    }

    private func consolidate(userText: String, missions: [Mission], coordinator: AgentProfile, context: ConversationPromptContext, history: [ConversationMessage], language: String) async throws -> String {
        let system = ConversationPrompts.consolidationSystem(coordinator: coordinator, context: context, store: promptStore, language: language)
        let prompt = ConversationPrompts.consolidationPrompt(userText: userText, missions: missions, store: promptStore, language: language)
        var turn = context.turnPreamble + prompt
        if context.spoken {
            // The request above asks for evidence, files and caveats; for a spoken reply the voice rules win.
            turn += language == "es"
                ? "\n\nEsta respuesta se leerá en voz alta: sigue las reglas de VOICE REPLY del mensaje de sistema por encima del formato anterior."
                : "\n\nThis reply is read aloud: follow the VOICE REPLY rules in the system prompt over the format above."
        }
        let reply = try await complete(coordinator: coordinator, system: system, messages: Self.chatTurns(from: history.dropLast()) + [.user(turn)], tools: nil, maxTokens: context.spoken ? Self.voiceMaxTokens : nil, purpose: "consolidate")
        if reply.message.content?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false { return reply.message.content ?? "" }
        return missions.compactMap(\.finalReport).joined(separator: "\n\n")
    }

    private func startTask(call: APIToolCall, parent: OfferedTools, state: ToolRunState, coordinator: AgentProfile, context: ConversationPromptContext, language: String, ref: ResponseRef, conversationID: UUID, workstation: Workstation?) async -> ToolOutcome {
        await runTask(call: call, parent: parent, state: state, coordinator: coordinator, context: context, language: language, ref: ref, conversationID: conversationID, workstation: workstation).outcome
    }

    /// Runs one `start_task` call on helpers: Ada plans up to four steps, each runs as a helper with
    /// the tools it needs (under the same approvals, budgets and audit as her own tools), judgeAda
    /// checks the result, and the whole run is recorded as a mission for its history and files page.
    /// Returns the finished mission too, when one was recorded.
    private func runTask(call: APIToolCall, parent: OfferedTools, state: ToolRunState, coordinator: AgentProfile, context: ConversationPromptContext, language: String, ref: ResponseRef, conversationID: UUID, workstation: Workstation?) async -> (outcome: ToolOutcome, mission: Mission?) {
        let request: TaskTools.Request
        switch TaskTools.request(from: call) {
        case .failure(let error): return (.failure(error.message), nil)
        case .success(let valid): request = valid
        }
        let skill: Skill?
        switch await enabledSkill(request.skill, ownerID: ref.ownerID) {
        case .failure(let error): return (.failure(error.message), nil)
        case .success(let found): skill = found
        }
        let mission = await prepareTask(objective: request.objective, skill: skill, context: context, language: language, ref: ref, sourceName: "Ada conversation")
        return await performTask(mission, skill: skill, reason: request.reason, parent: parent, state: state, coordinator: coordinator, context: context, language: language, ref: ref, conversationID: conversationID, workstation: workstation)
    }

    /// The enabled skill with this ID, nil for none, or an error that lists the enabled skills.
    private func enabledSkill(_ id: String?, ownerID: String) async -> Result<Skill?, TriggerError> {
        guard let id else { return .success(nil) }
        guard let found = await skills.skill(id: id, for: ownerID), found.enabled else {
            let known = await skills.enabled(for: ownerID).map(\.id).joined(separator: ", ")
            return .failure(.invalid("No enabled skill \"\(id)\". Enabled skills: \(known.isEmpty ? "none" : known). Leave skill out to plan it yourself."))
        }
        return .success(found)
    }

    /// Records a new task as a running mission linked to the reply, so it shows up at once.
    private func prepareTask(objective: String, skill: Skill?, context: ConversationPromptContext, language: String, ref: ResponseRef, sourceName: String, workflowID: String? = nil, inputContext: String? = nil) async -> Mission {
        let es = language == "es"
        var mission = Mission(teamID: TaskTools.teamID, teamName: skill?.name ?? (es ? "Trabajo de Ada" : "Ada's job"), objective: objective, sourceName: sourceName, workflowID: workflowID, inputContext: inputContext ?? context.missionHandoff, status: .running, phase: .planning, outputLanguage: language)
        mission.launchedBy = ref.launchedBy
        mission.ownerID = ref.ownerID
        mission.skillID = skill?.id
        mission.startedAt = Date()
        await store.saveMission(mission)
        taskReplies[mission.id] = (ref.conversationID, ref.ownerID)
        await access?.actions.link(missionID: mission.id, conversationID: ref.conversationID, ownerID: ref.ownerID)
        await access?.audit.record(ownerID: ref.ownerID, action: "task.start", detail: "\(mission.id.uuidString)\(skill.map { " [\($0.id)]" } ?? ""): \(objective.prefix(200))")
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { message in
            if !message.missionIDs.contains(mission.id) { message.missionIDs.append(mission.id) }
        }
        await store.appendEvent(mission.id, kind: .missionStart, text: mission.objective)
        await store.appendEvent(mission.id, kind: .phase, text: MissionPhase.planning.rawValue)
        return mission
    }

    /// Plans, works and checks a task recorded by `prepareTask`, and finishes its mission.
    private func performTask(_ prepared: Mission, skill: Skill?, reason: String?, parent: OfferedTools, state: ToolRunState, coordinator: AgentProfile, context: ConversationPromptContext, language: String, ref: ResponseRef, conversationID: UUID, workstation: Workstation?) async -> (outcome: ToolOutcome, mission: Mission?) {
        var mission = prepared
        let request = (objective: mission.objective, reason: reason)
        let es = language == "es"
        let procedure = skill.map { String(SkillTeams.procedureBlock($0).trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_000)) }
        let started = CostMeter.current?.total ?? 0
        defer { taskReplies[prepared.id] = nil }
        await beginStep(request.reason ?? (es ? "Planificando el trabajo" : "Planning the job"), in: ref)

        func finish(_ status: MissionStatus, report: String, verdict: VerificationReport.Verdict?) async -> Mission {
            mission.status = status
            mission.phase = .done
            mission.finishedAt = Date()
            mission.finalReport = report
            mission.totalCostUSD = max(0, (CostMeter.current?.total ?? 0) - started)
            await store.writeDeliverable(missionID: mission.id, name: "final-report.md", content: report)
            await store.appendEvent(mission.id, kind: .deliverable, text: "final-report.md", deliverableName: "final-report.md")
            await store.appendEvent(mission.id, kind: .report, text: String(report.prefix(20_000)))
            if mission.totalCostUSD > 0 { await store.appendEvent(mission.id, kind: .cost, costUSD: mission.totalCostUSD) }
            await store.appendEvent(mission.id, kind: .missionEnd, text: status == .completed ? "Job finished\(verdict.map { " (\($0.rawValue))" } ?? "")." : "Job \(status.rawValue).")
            await store.saveMission(mission)
            await access?.audit.record(ownerID: ref.ownerID, action: "task.finished", detail: "\(mission.id.uuidString): \(status.rawValue)\(verdict.map { ", \($0.rawValue)" } ?? "")")
            return mission
        }

        do {
            // Plan.
            let hasMCP = parent.definitions.contains { parent.family(of: $0.function.name) == .mcp }
            let hasBrowser = parent.definitions.contains { parent.family(of: $0.function.name) == .browser }
            let planTool = TaskTools.planDefinition(hasWorkstation: workstation != nil, hasMCP: hasMCP, hasBrowser: hasBrowser)
            var plan: [TaskTools.Step]?
            // A skill whose procedure names a specialist per step already is the plan.
            let fixed = skill.flatMap(TaskTools.fixedPlan(for:))
            if let fixed, let skill {
                plan = fixed.steps
                await store.appendEvent(mission.id, kind: .notice, text: "The skill \(skill.name) sets the steps, so no planning call was made.")
            } else {
                let planMessages: [APIMessage] = [.user("OBJECTIVE:\n\(request.objective)\(context.missionHandoff.isEmpty ? "" : "\n\nCONTEXT FROM THE CONVERSATION:\n\(context.missionHandoff.prefix(6_000))")")]
                if let reply = try? await completeSide(coordinator: coordinator, system: TaskTools.planSystemPrompt(language: language, procedure: procedure), messages: planMessages, tools: [planTool], purpose: "plan") {
                    plan = reply.message.tool_calls?.lazy.compactMap { TaskTools.steps(from: $0) }.first
                }
            }
            try Task.checkCancellation()
            if plan == nil { await store.appendEvent(mission.id, kind: .notice, text: "No usable plan came back, so one specialist does the whole objective.") }
            let steps = plan ?? TaskTools.fallbackPlan(objective: request.objective)
            await store.appendEvent(mission.id, kind: .plan, text: TaskTools.planSummary(steps))
            await store.appendEvent(mission.id, kind: .phase, text: MissionPhase.working.rawValue)

            // Work: each step is a helper.
            var reports: [(name: String, report: String)] = []
            var files: [String] = []
            var failures = 0
            var uncheckedMachine: [String] = []
            for step in steps {
                try Task.checkCancellation()
                let task = TaskTools.stepTask(step, objective: request.objective, earlier: reports)
                await store.appendEvent(mission.id, kind: .taskStarted, agentName: step.name, text: HelperTools.firstLine(step.task, limit: 300))
                var arguments: [(String, JSONValue)] = [("function", .string(step.function)), ("task", .string(task)), ("tools", .array(step.groups.map(\.rawValue).sorted().map { .string($0) }))]
                if let id = skill?.id { arguments.append(("skill", .string(id))) }
                let stepCall = APIToolCall(id: UUID().uuidString, function: .init(name: "delegate", arguments: TaskTools.json(.object(arguments))))
                let stepState = ToolRunState()
                let outcome = await runHelper(call: stepCall, parent: parent, state: stepState, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation, maxRounds: TaskTools.stepRounds)
                let report = TaskTools.reportBody(outcome)
                reports.append((step.name, report))
                for item in stepState.evidence.unchecked where !uncheckedMachine.contains(item) { uncheckedMachine.append(item) }
                state.writtenFiles.append(contentsOf: stepState.writtenFiles)
                for name in stepState.writtenFiles where !files.contains(name) {
                    files.append(name)
                    if let content = await workspace.read(conversationID: conversationID, name: name) {
                        await store.writeDeliverable(missionID: mission.id, name: name, content: content)
                        await store.appendEvent(mission.id, kind: .deliverable, agentName: step.name, text: name, deliverableName: name)
                    }
                }
                if outcome.succeeded {
                    await store.appendEvent(mission.id, kind: .taskDone, agentName: step.name, text: HelperTools.firstLine(report, limit: 300, fallback: "Done"))
                } else {
                    failures += 1
                    await store.appendEvent(mission.id, kind: .error, agentName: step.name, text: HelperTools.firstLine(outcome.resultText, limit: 300))
                }
            }

            // Check: judgeAda reads the files and reports, read-only. A job Ada planned as a single
            // step skips it: there is one report, and Ada reads it herself before she answers.
            try Task.checkCancellation()
            // Work done on a machine or in the browser gets its own check by a specialist that looks, because
            // judgeAda only reads files. Without a real look, the job stays unverified.
            let verifyGroups = [("workstation", ToolFamily.workstation), ("browser", ToolFamily.browser)].filter { entry in parent.definitions.contains { parent.family(of: $0.function.name) == entry.1 } }.map { $0.0 }
            if !uncheckedMachine.isEmpty, !verifyGroups.isEmpty {
                await store.appendEvent(mission.id, kind: .phase, text: MissionPhase.verifying.rawValue)
                await beginStep(es ? "Comprobando los cambios en la máquina" : "Checking the changes on the machine", in: ref)
                let verifyArguments = TaskTools.json(.object([
                    ("function", .string("verify")), ("task", .string(MachineEvidence.verifyTask(objective: request.objective, unchecked: uncheckedMachine))), ("tools", .array(verifyGroups.map { .string($0) })),
                ]))
                let verifyState = ToolRunState()
                let verified = await runHelper(call: APIToolCall(id: UUID().uuidString, function: .init(name: "delegate", arguments: verifyArguments)), parent: parent, state: verifyState, context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation, maxRounds: 6)
                reports.append(("verifyAda", TaskTools.reportBody(verified)))
                if verifyState.evidence.checks > 0 { uncheckedMachine = [] }
            }
            var verdict: VerificationReport.Verdict?
            var check = ""
            // A skill that names Judge in its procedure always gets the check.
            if TaskTools.needsJudge(planned: plan != nil, steps: steps.count) || fixed?.judge == true {
                await store.appendEvent(mission.id, kind: .phase, text: MissionPhase.verifying.rawValue)
                await beginStep(es ? "judgeAda está revisando el resultado" : "judgeAda is checking the result", in: ref)
                let judgeArguments = TaskTools.json(.object([
                    ("function", .string("judge")), ("task", .string(TaskTools.judgeTask(objective: request.objective, reports: reports, files: files, unchecked: uncheckedMachine))), ("tools", .array([])),
                ]))
                let judgeCall = APIToolCall(id: UUID().uuidString, function: .init(name: "delegate", arguments: judgeArguments))
                let judged = await runHelper(call: judgeCall, parent: parent, state: ToolRunState(), context: context, language: language, ref: ref, conversationID: conversationID, coordinator: coordinator, workstation: workstation)
                check = TaskTools.reportBody(judged)
                let found = judged.succeeded ? TaskTools.verdict(in: check) : .unverified
                verdict = found
                await store.appendEvent(mission.id, kind: .verifyVerdict, agentName: "judgeAda", text: found.rawValue.uppercased())
                await store.writeDeliverable(missionID: mission.id, name: "verification.md", content: "# Check by judgeAda: \(found.rawValue.uppercased())\n\n\(check)\n")
            } else {
                await store.appendEvent(mission.id, kind: .notice, text: "One-step job: judgeAda's check is skipped, and Ada reads the result herself.")
            }
            if !uncheckedMachine.isEmpty {
                verdict = MachineEvidence.adjusted(verdict, unchecked: uncheckedMachine)
                await store.appendEvent(mission.id, kind: .notice, text: "Changes on a machine or in the browser were never checked: " + uncheckedMachine.prefix(6).joined(separator: "; "))
            }

            // Report.
            await store.appendEvent(mission.id, kind: .phase, text: MissionPhase.reporting.rawValue)
            let status: MissionStatus = failures == steps.count ? .failed : .completed
            let done = await finish(status, report: TaskTools.finalReport(objective: request.objective, reports: reports, verdict: verdict, check: check, files: files), verdict: verdict)
            await beginStep(es ? "Revisando el resultado" : "Checking the result", in: ref)
            return (TaskTools.result(mission: done, skillName: skill?.name ?? (es ? "especialistas de Ada" : "Ada's specialists"), files: files), done)
        } catch is CancellationError {
            let stopped = await finish(.stopped, report: "The job was stopped.", verdict: nil)
            return (.failure("The job was stopped."), stopped)
        } catch {
            let failed = await finish(.failed, report: "The job failed: \(error.localizedDescription)", verdict: nil)
            return (.failure("The job failed: \(error.localizedDescription)"), failed)
        }
    }

    private func promptContext(conversation: Conversation, history: [ConversationMessage], memory: String, knowledge: String, activity: String = "", scheduled: Bool, spoken: Bool = false, personName: String? = nil, event: TriggerEvent? = nil) async -> ConversationPromptContext {
        let prior = Array(history.dropLast())
        var seen = Set<UUID>()
        var ids: [UUID] = []
        for message in prior.reversed() {
            for id in message.missionIDs.reversed() where !seen.contains(id) {
                seen.insert(id)
                ids.append(id)
                if ids.count == 8 { break }
            }
            if ids.count == 8 { break }
        }
        var references: [String] = []
        for id in ids {
            guard let mission = await store.mission(id: id) else { continue }
            let files = await store.deliverables(missionID: id)
            references.append("ID: \(id.uuidString)\nJob: \(mission.teamName); status: \(mission.status.rawValue); objective: \(String(mission.objective.replacingOccurrences(of: "\n", with: " ").prefix(240)))\nFiles: \(files.isEmpty ? "none" : files.joined(separator: ", "))")
        }
        let manifest = await workspace.manifest(conversationID: conversation.id).joined(separator: "\n")
        let scope = ProjectScope(ownerID: conversation.ownerID, projectName: conversation.projectName)
        let projectManifest = access == nil ? "" : await workspace.projectManifest(scope)
        let hostGrants = await access?.hosts.summary(ownerID: conversation.ownerID) ?? ""
        let approvals = await access?.actions.list(ownerID: conversation.ownerID, conversationID: conversation.id) ?? []
        // The automations whose runs go to this chat: Ada's schedule for it, and its triggers.
        let linked = await automations.inChat(ownerID: conversation.ownerID, chatID: conversation.id)
        return ConversationPromptContext(
            projectName: conversation.projectName,
            history: prior,
            memory: memory,
            workspaceManifest: manifest,
            missionReferences: references.joined(separator: "\n\n"),
            missionIDs: ids,
            schedule: (linked.first { $0.schedule != nil && $0.origin != .panel } ?? linked.first { $0.schedule != nil })?.schedule,
            scheduled: scheduled,
            projectManifest: projectManifest,
            hostGrants: hostGrants,
            knowledge: knowledge,
            activity: activity,
            spoken: spoken,
            timeZoneID: conversation.timeZone,
            personName: personName,
            approvals: approvals,
            triggers: linked.compactMap(\.trigger),
            event: event,
            worldState: await worldSnapshot(ownerID: conversation.ownerID).promptText
        )
    }

    /// What is true about the person's world right now. Machines and the browser are checked at most
    /// once a minute; everything else is read from stores.
    func worldSnapshot(ownerID: String) async -> WorldSnapshot {
        var snapshot = WorldSnapshot()
        if let access {
            if let machine = await workstation(ownerID: ownerID) {
                let key = "\(ownerID)|\(await machine.location)"
                let online = await machineProbes.value(for: key) { await machine.answers() }
                snapshot.machines = [.init(name: "Ada's workstation", location: await machine.location, online: online)]
                if online, let link = await browser(ownerID: ownerID) {
                    snapshot.browser = await browserProbes.value(for: key) { await link.state() }
                }
            }
            snapshot.spentTodayUSD = await access.spend.today(ownerID: ownerID)
            let policy = await access.permissions.policy(ownerID: ownerID)
            snapshot.dailyCapUSD = policy.dailySpendCapUSD
            snapshot.replyCapUSD = policy.replySpendCapUSD
            snapshot.approvalsPaused = policy.paused
        }
        let all = await automations.list(ownerID: ownerID)
        snapshot.automationsRunning = all.filter { $0.isRunning && !$0.isOff }.map(\.name)
        snapshot.automationsPaused = all.filter { $0.isPaused && !$0.isOff }.count
        return snapshot
    }

    /// Every model call the engine makes goes through here, so each one is costed and logged.
    /// `purpose` says in the log what the call was for.
    private func complete(coordinator: AgentProfile, system: String, messages: [APIMessage], tools: [APIToolDef]?, maxTokens: Int? = nil, purpose: String = "other", allowToolCalls: Bool = true, onDelta: TextDeltaHandler? = nil) async throws -> LLMReply {
        let registry = ProviderRegistry(providers: await store.loadProviders())
        guard let provider = registry.provider(id: coordinator.providerID) else { throw ConversationError.noProvider }
        let trace = ReplyTrace.current
        let call = trace?.beginCall(purpose: purpose) ?? 0
        let started = ModelCallLog.now()
        let firstWord = ModelCallLog.FirstWord(started: started)
        var timedDelta: TextDeltaHandler?
        if let onDelta {
            timedDelta = { text in
                firstWord.mark()
                onDelta(text)
            }
        }
        let reply: LLMReply
        do {
            if let completionOverride {
                // The test hook sees a call that may not use tools as one without tools.
                var overridden = try await completionOverride(provider, keyRing.get(provider.keyAccount) ?? "", coordinator, system, messages, allowToolCalls ? tools : nil)
                if !allowToolCalls { overridden.message.tool_calls = nil }
                reply = overridden
            } else {
                reply = try await client.complete(provider: provider, key: keyRing.get(provider.keyAccount) ?? "", model: coordinator.model, system: system, messages: messages, tools: tools, temperature: coordinator.temperature, maxTokens: maxTokens, allowToolCalls: allowToolCalls, onDelta: timedDelta)
            }
        } catch {
            EngineLog.write(.info, ModelCallLog.failureLine(conversation: trace?.conversation ?? "-", call: call, purpose: purpose, provider: provider.id, model: coordinator.model, error: error, totalMilliseconds: ModelCallLog.milliseconds(since: started)))
            throw error
        }
        let cost = Pricing.estimate(model: reply.model, inputTokens: reply.inputTokens, outputTokens: reply.outputTokens, cachedInputTokens: reply.cachedInputTokens, local: provider.isLocal)
        CostMeter.current?.add(cost)
        trace?.record(reply)
        EngineLog.write(.info, ModelCallLog.line(conversation: trace?.conversation ?? "-", call: call, purpose: purpose, provider: provider.id, reply: reply, messages: messages.count, tools: tools?.count ?? 0, firstWordMilliseconds: firstWord.milliseconds, totalMilliseconds: ModelCallLog.milliseconds(since: started), costUSD: cost))
        return reply
    }

    /// Side calls run on the fast model of Ada's provider: summaries of old turns, memory upkeep,
    /// job planning and the coverage index. They are short and shaped by their prompts, so the
    /// stronger model buys little there. `AGENTSAM_SPECIALIST_MODEL` steers them as it does
    /// specialists. A provider that does not know the fast model gets the call on Ada's own model.
    private func completeSide(coordinator: AgentProfile, system: String, messages: [APIMessage], tools: [APIToolDef]? = nil, maxTokens: Int? = nil, purpose: String) async throws -> LLMReply {
        let fast = Self.specialistProfile(for: coordinator, function: purpose, providers: await store.loadProviders())
        guard fast.model != coordinator.model else {
            return try await complete(coordinator: coordinator, system: system, messages: messages, tools: tools, maxTokens: maxTokens, purpose: purpose)
        }
        do {
            return try await complete(coordinator: fast, system: system, messages: messages, tools: tools, maxTokens: maxTokens, purpose: purpose)
        } catch let error as LLMError where Self.mayBeModelRejection(error) {
            return try await complete(coordinator: coordinator, system: system, messages: messages, tools: tools, maxTokens: maxTokens, purpose: purpose)
        }
    }

    private func completeDirect(coordinator: AgentProfile, system: String, messages: [APIMessage], tools: [APIToolDef]?, maxTokens: Int? = nil, purpose: String = "reply", allowToolCalls: Bool = true, contextAllowance: Int = 0, summaries: ConversationCompactor.SummaryState = .init(), onDelta: TextDeltaHandler? = nil) async throws -> LLMReply {
        var budget = ModelLimits.conversationBudget(model: coordinator.model) + contextAllowance
        var overflowRetries = 0
        var messages = messages
        while true {
            let compacted = await ConversationCompactor.compact(messages: messages, budgetTokens: budget, summarizer: { previous, transcript in
                let request = ConversationCompactor.summaryRequest(previous: previous, transcript: transcript)
                let reply = try? await self.completeSide(coordinator: coordinator, system: ConversationCompactor.summarySystem, messages: [.user(request)], maxTokens: 900, purpose: "summary")
                return reply?.message.content
            }, state: summaries)
            do {
                return try await complete(coordinator: coordinator, system: system, messages: compacted.messages, tools: tools, maxTokens: maxTokens, purpose: purpose, allowToolCalls: allowToolCalls, onDelta: onDelta)
            } catch let error as LLMError where error.isContextOverflow {
                overflowRetries += 1
                guard overflowRetries <= 2 else { throw error }
                budget = max(ConversationCompactor.minimumBudgetTokens, budget / 2)
            } catch let error as LLMError where Self.mayBeImageRejection(error) && messages.contains(where: { $0.images?.isEmpty == false }) {
                // The provider refused the photos (a text-only model we did not know about, or a
                // format it does not take). Answer without them and say so, rather than failing.
                messages = Self.withoutImages(messages, model: coordinator.model)
            }
        }
    }

    static func mayBeImageRejection(_ error: LLMError) -> Bool {
        guard let status = error.statusCode, !error.isContextOverflow else { return false }
        return [400, 404, 413, 415, 422].contains(status)
    }

    /// Drops every image and tells the model, in the turn that had them, why it cannot see them.
    static func withoutImages(_ messages: [APIMessage], model: String) -> [APIMessage] {
        messages.map { message in
            guard let images = message.images, !images.isEmpty else { return message }
            var copy = message
            copy.images = nil
            copy.content = (copy.content ?? "") + "\n\n(The user attached \(images.count == 1 ? "a photo" : "\(images.count) photos"), but the model \(model) rejected it. Say in one sentence that this model can't look at photos and that a vision model such as Claude or GPT can be chosen for Ada in Settings, then help with the rest of the message.)"
            return copy
        }
    }

    /// The images sent with a direct reply: the current message's photos, plus photos from the last
    /// few turns so follow-ups like "and the one on the left?" still work. Capped to keep cost sane.
    struct PhotoInputs: Sendable {
        var current: [APIImage] = []
        var history: [UUID: [APIImage]] = [:]
    }

    static let maxHistoryPhotos = 4
    static let photoHistoryWindow = 6

    private func photoInputs(conversationID: UUID, current: ConversationMessage, history: [ConversationMessage]) -> PhotoInputs {
        var inputs = PhotoInputs()
        inputs.current = current.photos.compactMap { photos.image(conversationID: conversationID, attachment: $0) }
        var budget = Self.maxHistoryPhotos
        for message in history.dropLast().suffix(Self.photoHistoryWindow).reversed() where message.role == .user && !message.photos.isEmpty {
            guard budget > 0 else { break }
            let loaded = message.photos.prefix(budget).compactMap { photos.image(conversationID: conversationID, attachment: $0) }
            if !loaded.isEmpty { inputs.history[message.id] = Array(loaded) }
            budget -= message.photos.count
        }
        return inputs
    }

    // MARK: - Spoken acknowledgement

    /// How long the quick acknowledgement may take. After this, the app's own short line is used instead.
    static let acknowledgementTimeout: Duration = .seconds(4)

    /// Model names that are quick to answer: the small model of each family.
    static let fastModelHints = ["haiku", "-mini", "flash", "-lite", "nano", "instant", "deepseek-chat", "-8b"]

    /// The model for the acknowledgement: a small, fast one, on Ada's own provider if it has one,
    /// else on any provider with a key, else Ada's own model.
    static func acknowledgementProfile(for coordinator: AgentProfile, providers: [ProviderConfig], hasKey: (ProviderConfig) -> Bool) -> AgentProfile {
        func fast(_ model: String) -> Bool { fastModelHints.contains { model.lowercased().contains($0) } }
        var profile = coordinator
        if fast(coordinator.model) { return profile }
        if let own = providers.first(where: { $0.id == coordinator.providerID }), let model = own.models.first(where: fast) {
            profile.model = model
            return profile
        }
        for provider in providers where hasKey(provider) {
            if let model = provider.models.first(where: fast) {
                profile.providerID = provider.id
                profile.model = model
                return profile
            }
        }
        return profile
    }

    // MARK: - The specialists' model

    /// `AGENTSAM_SPECIALIST_MODEL` overrides the choice below: `main` keeps specialists on Ada's own
    /// model, and any other value is used as the model name on her provider.
    static let specialistModelOverride: String? = ProcessInfo.processInfo.environment["AGENTSAM_SPECIALIST_MODEL"].flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }

    /// DeepSeek's fast model, as its API names it. Used when Ada talks to DeepSeek's own API and
    /// the provider's saved model list has no flash model yet.
    static let deepSeekFlashModel = "deepseek-flash"

    /// The model one of Ada's specialists runs on: the flash model of Ada's own provider, so reading,
    /// searching and drafting cost less and come back sooner. judgeAda keeps Ada's model, because a
    /// check is only worth having from the stronger one. Providers without a flash model are left
    /// as they are, and the same key is used either way.
    static func specialistProfile(for coordinator: AgentProfile, function: String, providers: [ProviderConfig], override: String? = specialistModelOverride) -> AgentProfile {
        guard HelperTools.key(for: function) != "judge" else { return coordinator }
        var profile = coordinator
        if let override {
            if override.lowercased() != "main" { profile.model = override }
            return profile
        }
        func flash(_ model: String) -> Bool { model.lowercased().contains("flash") }
        guard !flash(coordinator.model), let provider = providers.first(where: { $0.id == coordinator.providerID }) else { return coordinator }
        if let model = provider.models.first(where: flash) {
            profile.model = model
        } else if provider.kind == .openAICompatible, provider.baseURL.lowercased().contains("api.deepseek.com") {
            profile.model = deepSeekFlashModel
        }
        return profile
    }

    /// True when a provider's answer reads like "I don't know this model", not like a passing fault.
    static func mayBeModelRejection(_ error: LLMError) -> Bool {
        guard let status = error.statusCode, !error.isContextOverflow else { return false }
        return [400, 403, 404, 422].contains(status)
    }

    static func acknowledgementSystem(language: String, avoid: String?) -> String {
        let spanish = language == "es"
        var lines = [
            "You are Ada, a warm voice assistant. The person just asked you something out loud, and you are starting on it now.",
            "Reply with ONE short spoken acknowledgement of 2 to 7 words, in \(spanish ? "Spanish" : "English"), that tells them you're on it.",
            "Name the topic when it is natural, for example \(spanish ? "\"Déjame revisar tu calendario.\" or \"Un momento, busco esas cifras.\"" : "\"Let me check your calendar.\" or \"One sec, pulling up those numbers.\"").",
            "Never answer the question, never guess a result, never promise anything, never ask a question.",
            "Plain text only: no quotes, emoji, Markdown, or name.",
        ]
        if let avoid, !avoid.isEmpty { lines.append("Don't repeat your last one (\"\(avoid)\"); word it differently.") }
        return lines.joined(separator: "\n")
    }

    /// One short spoken line, or nil when the model's text isn't usable as one.
    static func cleanAcknowledgement(_ raw: String) -> String? {
        let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        var text = firstLine
            .replacingOccurrences(of: "[*_`#\"“”«»]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("Ada:") { text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        let words = text.split(separator: " ").count
        guard words >= 1, words <= 10, text.count <= 80, !text.contains("?") else { return nil }
        if let last = text.last, !".!…".contains(last) { text += "." }
        return text
    }

    /// Asks a small model for the acknowledgement and puts it on the reply, if the reply is still being written.
    private func acknowledge(_ message: ConversationMessage, previous: [ConversationMessage], coordinator: AgentProfile, providers: [ProviderConfig], language: String, ref: ResponseRef) async {
        let profile = Self.acknowledgementProfile(for: coordinator, providers: providers) { self.keyRing.get($0.keyAccount) != nil }
        let spoken = SpokenNumbers.language(of: message.text, fallback: language)
        let avoid = previous.last(where: { $0.role == .assistant && $0.acknowledgement != nil })?.acknowledgement
        let system = Self.acknowledgementSystem(language: spoken, avoid: avoid)
        let request = String(message.text.prefix(600))
        let line: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let reply = try? await self.complete(coordinator: profile, system: system, messages: [.user(request)], tools: nil, maxTokens: 40, purpose: ModelCallLog.acknowledgement)
                return reply?.message.content.flatMap(Self.cleanAcknowledgement)
            }
            group.addTask {
                try? await Task.sleep(for: Self.acknowledgementTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let line, !Task.isCancelled else { return }
        _ = try? await conversations.updateMessage(id: ref.conversationID, ownerID: ref.ownerID, messageID: ref.responseID) { reply in
            guard reply.status == .running, reply.acknowledgement == nil else { return }
            reply.acknowledgement = line
        }
    }

    /// The user's words plus a note about attached photos, for jobs and consolidation,
    /// none of which look at the images themselves.
    static func textWithPhotoNote(_ message: ConversationMessage) -> String {
        let text = withFileNote(message.text, message)
        guard !message.photos.isEmpty else { return text }
        let count = message.photos.count
        let note = "[The user attached \(count == 1 ? "a photo" : "\(count) photos"). Only Ada's own reply can look at photos; her specialists and jobs cannot see them.]"
        return text.isEmpty ? note : text + "\n\n" + note
    }

    /// At most this many uploaded files go with one message.
    public static let maxAttachedFiles = 5

    /// A note naming the project files the user attached to a message, so Ada knows to open them.
    static func fileNote(_ message: ConversationMessage) -> String? {
        let names = message.fileIDs.filter { $0.hasPrefix("project:") }.map { String($0.dropFirst("project:".count)) }
        guard message.role == .user, !names.isEmpty else { return nil }
        let list = names.map { "\"\($0)\"" }.joined(separator: ", ")
        return "[The user uploaded and attached \(names.count == 1 ? "this file" : "these files"): \(list). \(names.count == 1 ? "It is" : "They are") saved in the shared project files; open \(names.count == 1 ? "it" : "them") with your file tools and location \"project\" (for a PDF or other non-text file, use run_terminal with location \"project\").]"
    }

    private static func withFileNote(_ text: String, _ message: ConversationMessage) -> String {
        guard let note = fileNote(message) else { return text }
        return text.isEmpty ? note : text + "\n\n" + note
    }

    /// The user's turn for Ada's direct reply, which carries the photos as images when the model can see them.
    static func directText(for message: ConversationMessage, canSee: Bool, model: String, language: String) -> String {
        let text = withFileNote(message.text, message)
        guard !message.photos.isEmpty else {
            if message.text.isEmpty, fileNote(message) != nil {
                return text + "\n(The user sent only the file, without a message. Open it, say briefly what it is and what you can do with it.)"
            }
            return text
        }
        let count = message.photos.count
        let photoWord = count == 1 ? "a photo" : "\(count) photos"
        if !canSee {
            let note = "(The user attached \(photoWord), but your current model, \(model), can't look at images. Say so in one short sentence, mention that a vision model such as Claude or GPT can be chosen for Ada in Settings, then help with the rest of the message if there is any.)"
            return text.isEmpty ? note : text + "\n\n" + note
        }
        return message.text.isEmpty ? withFileNote("(The user sent \(photoWord) without a message. Say briefly what matters in it and what you can do with it.)", message) : text
    }

    /// Adds the digest (as of the chat's start) and the coverage index's matches for this message.
    /// The server looks these up itself on every message, so Ada never has to remember to.
    private func addContinuity(to context: inout ConversationPromptContext, conversation: Conversation, history: [ConversationMessage], userMessage: ConversationMessage, source: MessageSource) async {
        let ownerID = conversation.ownerID
        context.digest = await memory.coverage.digest(ownerID: ownerID, asOf: conversation.createdAt).promptText(timeZone: context.timeZone)
        // Scheduled and triggered runs are automations: no "as we covered" there.
        guard !userMessage.scheduled, userMessage.trigger == nil else { return }
        let profile = await memory.profile.profile(ownerID: ownerID)
        context.person = profile.promptText(source: source, now: context.now)
        let query = userMessage.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 12 else { return }
        // Replies still in the chat window are already in front of Ada.
        let visible = Set(Self.historyWindow(history.dropLast()).map(\.id))  // what chatTurns sends
        let matched = await memory.coverage.matches(ownerID: ownerID, query: query, excluding: visible)
        context.coverage = CoverageIndex.promptBlock(matched, timeZone: context.timeZone)
    }

    /// The upkeep call for the coverage index and digest: one short call on the fast model after a
    /// substantive reply. A failure only means this answer is not indexed.
    private func runCoverageUpkeep(conversationID: UUID, ownerID: String, user: ConversationMessage, assistant: ConversationMessage, coordinator: AgentProfile) async {
        guard CoverageIndex.isSubstantive(user: user, assistant: assistant) else { return }
        let title = (try? await conversations.get(id: conversationID, ownerID: ownerID))?.title ?? ""
        let known = await memory.coverage.upkeepContext(ownerID: ownerID)
        let prompt = CoverageIndex.prompt(user: user.text, assistant: assistant.text, chatTitle: title, projects: known.projects, openLoops: known.openLoops)
        var reply: LLMReply?
        do {
            reply = try await completeSide(coordinator: coordinator, system: CoverageIndex.system, messages: [.user(prompt)], maxTokens: 700, purpose: "coverage")
        } catch {
            EngineLog.write(.info, "coverage upkeep skipped: \(error.localizedDescription)")
        }
        guard let text = reply?.message.content, let extraction = CoverageIndex.parse(text) else { return }
        // Memory may have been turned off while the call ran.
        guard await memory.state(ownerID: ownerID).enabled else { return }
        _ = try? await memory.coverage.apply(extraction, ownerID: ownerID, conversationID: conversationID, conversationTitle: title, messageID: assistant.id, openLoops: known.openLoops)
    }

    private func remember(conversationID: UUID, ownerID: String, user: ConversationMessage, assistant: ConversationMessage, coordinator: AgentProfile, toolActivity: [String] = []) {
        memoryJobs[assistant.id] = Task(priority: .utility) {
            defer { self.memoryJobs[assistant.id] = nil }
            // Memory upkeep runs on after the reply has been costed and summed up, so it keeps its
            // own meter and call count, and adds what it spent to the day itself.
            let meter = CostMeter()
            let trace = ReplyTrace(conversationID: conversationID)
            await CostMeter.$current.withValue(meter) {
                await ReplyTrace.$current.withValue(trace) {
                    // Within-chat recall comes first: the next reply in this chat reads it.
                    if !toolActivity.isEmpty {
                        await self.runFindingsUpkeep(conversationID: conversationID, ownerID: ownerID, user: user, assistant: assistant, coordinator: coordinator, toolActivity: toolActivity)
                    }
                    await self.runEarlierSummaryUpkeep(conversationID: conversationID, ownerID: ownerID, coordinator: coordinator)
                    if await self.memory.state(ownerID: ownerID).enabled {
                        await self.runCoverageUpkeep(conversationID: conversationID, ownerID: ownerID, user: user, assistant: assistant, coordinator: coordinator)
                    }
                    await self.runMemoryUpkeep(conversationID: conversationID, ownerID: ownerID, user: user, assistant: assistant, coordinator: coordinator)
                }
            }
            await self.access?.spend.add(ownerID: ownerID, usd: meter.total)
        }
    }

    /// One short fast-model call after a reply that used tools: what they found, kept on the reply.
    private func runFindingsUpkeep(conversationID: UUID, ownerID: String, user: ConversationMessage, assistant: ConversationMessage, coordinator: AgentProfile, toolActivity: [String]) async {
        let request = ChatRecall.findingsRequest(user: user.text, reply: assistant.text, transcript: ChatRecall.transcript(toolActivity))
        let text = await recallCall(system: ChatRecall.findingsSystem, request: request, maxTokens: 400, purpose: "findings", coordinator: coordinator)
        guard let findings = ChatRecall.cleanFindings(text) else { return }
        _ = try? await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: assistant.id) { $0.findings = findings }
    }

    /// Once messages leave the window of recent messages, summarizes them (on top of the summary so
    /// far) and keeps the summary on the last of them, so the next reply carries it in their place.
    private func runEarlierSummaryUpkeep(conversationID: UUID, ownerID: String, coordinator: AgentProfile) async {
        guard let conversation = try? await conversations.get(id: conversationID, ownerID: ownerID) else { return }
        // The chat as the next reply's chatTurns will see it.
        let history = conversation.messages.filter { $0.status != .running && (!$0.text.isEmpty || !$0.photos.isEmpty || !$0.fileIDs.isEmpty) }
        guard let pending = ChatRecall.pendingSummary(history: history) else { return }
        let request = ChatRecall.summaryRequest(previous: pending.previous, messages: pending.messages)
        let text = await recallCall(system: ChatRecall.summarySystem, request: request, maxTokens: 900, purpose: "earlier-summary", coordinator: coordinator)
        guard let summary = ChatRecall.cleanSummary(text) else { return }
        _ = try? await conversations.updateMessage(id: conversationID, ownerID: ownerID, messageID: pending.target) { $0.earlierSummary = summary }
    }

    /// A within-chat recall call on the fast model, falling back to Ada's model if the fast one is refused.
    private func recallCall(system: String, request: String, maxTokens: Int, purpose: String, coordinator: AgentProfile) async -> String? {
        let fast = Self.specialistProfile(for: coordinator, function: purpose, providers: await store.loadProviders())
        do {
            return try await complete(coordinator: fast, system: system, messages: [.user(request)], tools: nil, maxTokens: maxTokens, purpose: purpose).message.content
        } catch let error as LLMError where fast.model != coordinator.model && Self.mayBeModelRejection(error) {
            return try? await complete(coordinator: coordinator, system: system, messages: [.user(request)], tools: nil, maxTokens: maxTokens, purpose: purpose).message.content
        } catch {
            EngineLog.write(.info, "\(purpose) upkeep skipped: \(error.localizedDescription)")
            return nil
        }
    }

    private func runMemoryUpkeep(conversationID: UUID, ownerID: String, user: ConversationMessage, assistant: ConversationMessage, coordinator: AgentProfile) async {
        do {
            var job = try await memory.record(conversationID: conversationID, ownerID: ownerID, userMessage: user, assistantMessage: assistant)
            var attempts = 0
            while let compaction = job, attempts < 3, !Task.isCancelled {
                attempts += 1
                do {
                    let reply = try await completeSide(coordinator: coordinator, system: ConversationPrompts.memorySystem(store: promptStore), messages: [.user(compaction.prompt)], purpose: "memory")
                    _ = try await memory.finishCompaction(compaction, markdown: reply.message.content ?? "")
                } catch {
                    await memory.compactionFailed(ownerID: ownerID)
                    break
                }
                job = await memory.nextCompaction(ownerID: ownerID)
            }
        } catch {
            await memory.compactionFailed(ownerID: ownerID)
        }
    }

    private func shortSummary(_ text: String?, fallback: String) -> String {
        let clean = (text ?? "").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return fallback }
        return String(clean.prefix(180))
    }
}

/// Collects streamed text and hands the accumulated answer to `sink` at most every 150ms.
/// A flush is always scheduled for the latest text, so the tail of a burst is never lost.
final class PartialTextStream: @unchecked Sendable {
    private let lock = NSLock()
    private let sink: @Sendable (String) async -> Void
    private let interval: TimeInterval
    private var text = ""
    private var lastFlush = Date.distantPast
    private var flushing = false
    private var closed = false

    init(interval: TimeInterval = 0.15, sink: @escaping @Sendable (String) async -> Void) {
        self.interval = interval
        self.sink = sink
    }

    var handler: TextDeltaHandler {
        { [self] delta in push(delta) }
    }

    private func push(_ delta: String) {
        guard let wait = reserveFlush(adding: delta) else { return }
        Task {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            let snapshot = takeSnapshot()
            guard !isClosed else { return }
            await sink(snapshot)
            if finishFlush(sent: snapshot) { push("") }
        }
    }

    /// Appends text; returns how long to wait before flushing, or nil when a flush is already pending.
    private func reserveFlush(adding delta: String) -> TimeInterval? {
        lock.withLock {
            text += delta
            guard !flushing else { return nil }
            flushing = true
            return max(0, interval - Date().timeIntervalSince(lastFlush))
        }
    }

    /// Stops any further text from reaching the sink.
    func close() {
        lock.withLock { closed = true }
    }

    private var isClosed: Bool { lock.withLock { closed } }

    private func takeSnapshot() -> String {
        lock.withLock {
            lastFlush = Date()
            return text
        }
    }

    /// Ends a flush; returns true when more text arrived while it was in flight.
    private func finishFlush(sent: String) -> Bool {
        lock.withLock {
            flushing = false
            return text != sent
        }
    }
}
