import Foundation

public actor MissionStore {
    public nonisolated let root: URL

    private var subscribers: [UUID: [UUID: AsyncStream<RunEvent>.Continuation]] = [:]
    private var seqCounters: [UUID: Int] = [:]

    public init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: teamsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: missionsDirectory, withIntermediateDirectories: true)
    }

    public nonisolated var teamsDirectory: URL { root.appendingPathComponent("teams", isDirectory: true) }
    public nonisolated var missionsDirectory: URL { root.appendingPathComponent("missions", isDirectory: true) }

    public nonisolated func missionDirectory(_ missionID: UUID) -> URL {
        missionsDirectory.appendingPathComponent(missionID.uuidString, isDirectory: true)
    }

    public nonisolated func deliverablesDirectory(_ missionID: UUID) -> URL {
        missionDirectory(missionID).appendingPathComponent("deliverables", isDirectory: true)
    }

    public nonisolated func conversationsDirectory(_ missionID: UUID) -> URL {
        missionDirectory(missionID).appendingPathComponent("conversations", isDirectory: true)
    }

    public nonisolated func eventsURL(_ missionID: UUID) -> URL {
        missionDirectory(missionID).appendingPathComponent("events.jsonl")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: Providers

    /// The provider list as last read, with the file's date and size at that moment. Every model
    /// call asks for the list, so it is read and decoded again only when the file has changed.
    private var providersCache: (modified: Date, size: Int, providers: [ProviderConfig])?

    private nonisolated var providersURL: URL { root.appendingPathComponent("providers.json") }

    private func providersStamp() -> (modified: Date, size: Int)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: providersURL.path),
              let modified = attributes[.modificationDate] as? Date,
              let size = (attributes[.size] as? NSNumber)?.intValue else { return nil }
        return (modified, size)
    }

    public func loadProviders() -> [ProviderConfig] {
        let stamp = providersStamp()
        if let stamp, let cached = providersCache, cached.modified == stamp.modified, cached.size == stamp.size {
            return cached.providers
        }
        providersCache = nil
        guard let data = try? Data(contentsOf: providersURL),
              let providers = try? Self.decoder.decode([ProviderConfig].self, from: data),
              !providers.isEmpty else {
            return ProviderConfig.builtin
        }
        // Only remember what matches the file as it was before the read; a write in between is
        // picked up on the next call.
        if let stamp, let after = providersStamp(), after.modified == stamp.modified, after.size == stamp.size {
            providersCache = (stamp.modified, stamp.size, providers)
        }
        return providers
    }

    public func saveProviders(_ providers: [ProviderConfig]) {
        providersCache = nil
        if let data = try? Self.encoder.encode(providers) {
            try? data.write(to: providersURL, options: .atomic)
        }
    }

    // MARK: Vision model

    /// The model that looks at attached photos. Nil means Ada's own model is used when it can see,
    /// else the built-in image processor provider when it has a key.
    public func loadVisionModel() -> VisionModelSetting? {
        let url = root.appendingPathComponent("vision-model.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(VisionModelSetting.self, from: data)
    }

    public func saveVisionModel(_ setting: VisionModelSetting?) {
        let url = root.appendingPathComponent("vision-model.json")
        guard let setting, let data = try? Self.encoder.encode(setting) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Connectors

    public func loadConnectorConfigs() -> [ConnectorConfig] {
        let url = root.appendingPathComponent("connectors.json")
        guard let data = try? Data(contentsOf: url),
              let configs = try? Self.decoder.decode([ConnectorConfig].self, from: data) else {
            return ConnectorConfig.defaults()
        }
        var merged = configs
        for connectorID in ConnectorID.allCases where !merged.contains(where: { $0.id == connectorID }) {
            merged.append(ConnectorConfig(id: connectorID))
        }
        return merged
    }

    public func saveConnectorConfigs(_ configs: [ConnectorConfig]) {
        let url = root.appendingPathComponent("connectors.json")
        if let data = try? Self.encoder.encode(configs) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: Teams

    public func loadTeams() -> [Team] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: teamsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? Self.decoder.decode(Team.self, from: data)
            }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Counts team saves and deletes, so callers can skip work when no team changed.
    private var teamChanges = 0
    public func teamChangeCount() -> Int { teamChanges }

    public func saveTeam(_ team: Team) {
        teamChanges += 1
        let url = teamsDirectory.appendingPathComponent("\(team.id.uuidString).json")
        if let data = try? Self.encoder.encode(team) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func deleteTeam(id: UUID) {
        teamChanges += 1
        try? FileManager.default.removeItem(at: teamsDirectory.appendingPathComponent("\(id.uuidString).json"))
    }

    public func team(id: UUID) -> Team? {
        loadTeams().first(where: { $0.id == id })
    }

    // MARK: Missions

    public func createMission(
        team: Team,
        objective: String,
        sourceName: String? = nil,
        workflowID: String? = nil,
        inputContext: String? = nil,
        outputLanguage: String? = nil
    ) -> Mission {
        let mission = Mission(
            teamID: team.id,
            teamName: team.name,
            objective: objective,
            sourceName: sourceName,
            workflowID: workflowID,
            inputContext: inputContext,
            outputLanguage: outputLanguage
        )
        try? FileManager.default.createDirectory(at: deliverablesDirectory(mission.id), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: conversationsDirectory(mission.id), withIntermediateDirectories: true)
        saveMission(mission)
        return mission
    }

    public func saveMission(_ mission: Mission) {
        let url = missionDirectory(mission.id).appendingPathComponent("mission.json")
        if let data = try? Self.encoder.encode(mission) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func mission(id: UUID) -> Mission? {
        let url = missionDirectory(id).appendingPathComponent("mission.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(Mission.self, from: data)
    }

    public func listMissions(limit: Int = 100) -> [Mission] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: missionsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return files
            .compactMap { url -> Mission? in
                let missionURL = url.appendingPathComponent("mission.json")
                guard let data = try? Data(contentsOf: missionURL) else { return nil }
                return try? Self.decoder.decode(Mission.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(limit)
            .map { $0 }
    }

    public func deleteMission(id: UUID) {
        try? FileManager.default.removeItem(at: missionDirectory(id))
    }

    // MARK: Events

    @discardableResult
    public func appendEvent(
        _ missionID: UUID,
        kind: RunEvent.Kind,
        agent: AgentProfile? = nil,
        agentName: String? = nil,
        text: String? = nil,
        deliverableName: String? = nil,
        costUSD: Double? = nil
    ) -> RunEvent {
        let seq = (seqCounters[missionID] ?? nextSeq(missionID: missionID)) + 1
        seqCounters[missionID] = seq
        let event = RunEvent(
            seq: seq,
            missionID: missionID,
            kind: kind,
            agentID: agent?.id,
            agentName: agent?.name ?? agentName,
            text: text,
            deliverableName: deliverableName,
            costUSD: costUSD
        )
        if let data = try? Self.encoder.encode(event),
           let line = String(data: data, encoding: .utf8) {
            appendLine(line, to: eventsURL(missionID))
        }
        for continuation in subscribers[missionID, default: [:]].values {
            continuation.yield(event)
        }
        return event
    }

    public func events(missionID: UUID, afterSeq: Int = 0) -> [RunEvent] {
        let url = eventsURL(missionID)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text
            .split(separator: "\n")
            .compactMap { line -> RunEvent? in
                guard let lineData = String(line).data(using: .utf8) else { return nil }
                guard let event = try? Self.decoder.decode(RunEvent.self, from: lineData) else { return nil }
                return event.seq > afterSeq ? event : nil
            }
            .sorted { $0.seq < $1.seq }
    }

    private func nextSeq(missionID: UUID) -> Int {
        events(missionID: missionID).last?.seq ?? 0
    }

    private func appendLine(_ line: String, to url: URL) {
        let payload = Data((line + "\n").utf8)
        if let handle = FileHandle(forWritingAtPath: url.path) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: payload)
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? payload.write(to: url, options: .atomic)
        }
    }

    // MARK: Deliverables

    public func deliverables(missionID: UUID) -> [String] {
        AgentTools.listWorkspace(deliverablesDirectory(missionID))
            .compactMap { line -> String? in
                let parts = line.split(separator: " — ")
                return parts.first.map(String.init)
            }
    }

    /// Text formats the web app may read back, including the pieces of a site the chat can preview.
    public static let readableDeliverableExtensions: Set<String> = [
        "", "md", "markdown", "txt", "html", "htm", "css", "js", "mjs", "json", "svg", "csv", "tsv", "xml", "yaml", "yml",
    ]

    public func deliverable(missionID: UUID, name: String) -> String? {
        guard let url = AgentTools.resolve(name, in: deliverablesDirectory(missionID)),
              Self.readableDeliverableExtensions.contains(url.pathExtension.lowercased()),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func writeDeliverable(missionID: UUID, name: String, content: String) {
        guard let url = AgentTools.resolve(name, in: deliverablesDirectory(missionID)) else { return }
        try? FileManager.default.createDirectory(at: deliverablesDirectory(missionID), withIntermediateDirectories: true)
        try? Data(content.utf8).write(to: url, options: .atomic)
    }

    // MARK: Conversations

    public func saveConversation(missionID: UUID, agentName: String, messages: [APIMessage]) {
        let dir = conversationsDirectory(missionID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(AgentTools.normalized(agentName).replacingOccurrences(of: " ", with: "-")).json")
        if let data = try? Self.encoder.encode(messages) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func conversation(missionID: UUID, agentName: String) -> [APIMessage] {
        let dir = conversationsDirectory(missionID)
        let url = dir.appendingPathComponent("\(AgentTools.normalized(agentName).replacingOccurrences(of: " ", with: "-")).json")
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? Self.decoder.decode([APIMessage].self, from: data)) ?? []
    }

    public func conversationFiles(missionID: UUID) -> [String] {
        let dir = conversationsDirectory(missionID)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return files.map(\.lastPathComponent).sorted()
    }

    // MARK: Live subscriptions

    public func subscribe(missionID: UUID) -> AsyncStream<RunEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<RunEvent>.makeStream(bufferingPolicy: .bufferingNewest(512))
        subscribers[missionID, default: [:]][id] = continuation
        continuation.onTermination = { _ in
            Task { await self.unsubscribe(missionID: missionID, id: id) }
        }
        return stream
    }

    public func unsubscribe(missionID: UUID, id: UUID) {
        subscribers[missionID]?[id] = nil
        if subscribers[missionID]?.isEmpty == true { subscribers[missionID] = nil }
    }
}
