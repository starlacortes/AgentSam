import Foundation

/// What the widgets show, written by the app into the App Group whenever it hears from Ada.
///
/// The widgets never talk to the server and never see the app token: they only read this small summary.
/// Approval titles are short ("Send the invoice email?"), and the summary leaves out details and arguments.
struct AdaWidgetSnapshot: Codable, Equatable, Sendable {
    struct Approval: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var conversationID: UUID
        var title: String
        var createdAt: Date
        var expiresAt: Date
    }

    /// False after signing out, so the widget says to open Ada instead of showing old approvals.
    var signedIn: Bool
    /// Newest first, at most `maxApprovals`.
    var approvals: [Approval]
    /// How many approvals were waiting in all, which can be more than `approvals` holds.
    var waitingCount: Int
    var updatedAt: Date

    static let maxApprovals = 5
    static let signedOut = AdaWidgetSnapshot(signedIn: false, approvals: [], waitingCount: 0, updatedAt: .distantPast)

    init(signedIn: Bool, approvals: [Approval], waitingCount: Int? = nil, updatedAt: Date = Date()) {
        self.signedIn = signedIn
        self.approvals = Array(approvals.sorted { $0.createdAt > $1.createdAt }.prefix(Self.maxApprovals))
        self.waitingCount = max(waitingCount ?? approvals.count, self.approvals.count)
        self.updatedAt = updatedAt
    }

    /// Approvals still open at `date`; the ones that expired since the app last wrote are dropped.
    func waiting(at date: Date) -> [Approval] {
        approvals.filter { $0.expiresAt > date }
    }

    /// The count to show at `date`. Expired ones we can see come off the total.
    func waitingCount(at date: Date) -> Int {
        let expired = approvals.count - waiting(at: date).count
        return max(0, waitingCount - expired)
    }

    /// When the widget should look again without being told: the next approval that expires.
    func nextChange(after date: Date) -> Date? {
        approvals.map(\.expiresAt).filter { $0 > date }.min()
    }
}

/// The App Group's shared settings, where the app leaves the widget snapshot and where a control or widget
/// running in the extension leaves the place it asked Ada to open.
struct AdaWidgetStore {
    static let snapshotKey = "ada.widget.snapshot"
    static let pendingLinkKey = "ada.widget.pendingLink"
    /// Must match the widget's `kind`, so the app can ask WidgetKit to redraw it.
    static let widgetKind = "AdaWidget"

    let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// The store in the App Group named in Info.plist (`AdaAppGroup`), or nil without one.
    static func shared(bundle: Bundle = .main) -> AdaWidgetStore? {
        guard let group = bundle.object(forInfoDictionaryKey: "AdaAppGroup") as? String,
              !group.isEmpty, !group.contains("$("),
              let defaults = UserDefaults(suiteName: group) else { return nil }
        return AdaWidgetStore(defaults: defaults)
    }

    func readSnapshot() -> AdaWidgetSnapshot? {
        guard let data = defaults.data(forKey: Self.snapshotKey) else { return nil }
        return try? JSONDecoder().decode(AdaWidgetSnapshot.self, from: data)
    }

    /// Saves the snapshot and says whether it changed, so the app only redraws the widget when it did.
    @discardableResult
    func write(_ snapshot: AdaWidgetSnapshot) -> Bool {
        let old = readSnapshot()
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: Self.snapshotKey)
        guard let old else { return true }
        return old.signedIn != snapshot.signedIn || old.approvals != snapshot.approvals || old.waitingCount != snapshot.waitingCount
    }

    /// A control in Control Center or on the Action button ran in the extension: leave its link for the app.
    func leaveLink(_ url: URL, at date: Date = Date()) {
        defaults.set(["url": url.absoluteString, "at": date.timeIntervalSince1970], forKey: Self.pendingLinkKey)
    }

    /// The link a control left, once. Links older than a minute are dropped: opening Ada later shouldn't
    /// suddenly start voice mode because of a tap long ago.
    func takeLink(now: Date = Date()) -> URL? {
        guard let saved = defaults.dictionary(forKey: Self.pendingLinkKey) else { return nil }
        defaults.removeObject(forKey: Self.pendingLinkKey)
        guard let text = saved["url"] as? String, let at = saved["at"] as? TimeInterval,
              now.timeIntervalSince1970 - at < 60, now.timeIntervalSince1970 >= at - 5 else { return nil }
        return URL(string: text)
    }
}
