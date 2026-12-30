import Foundation
import Observation

/// Settings › Skills & specialists: what the server lists, and sharing for admins.
@MainActor
@Observable
final class SkillsModel {
    private(set) var skills: [ListedSkill] = []
    private(set) var helpers: [SavedHelper] = []
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var isSharing = false
    var errorMessage: String?
    private(set) var successCount = 0

    let api: any AdaSkillsAPI
    /// Admins may share their own skills with everyone.
    let canShare: Bool
    private let authenticationFailed: () -> Void

    init(api: any AdaSkillsAPI, canShare: Bool, authenticationFailed: @escaping () -> Void = {}) {
        self.api = api
        self.canShare = canShare
        self.authenticationFailed = authenticationFailed
    }

    /// Skills Ada saved, without the built-in ones (like the web), newest first.
    var saved: [ListedSkill] {
        skills.filter { !$0.isBuiltIn }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The checks an admin ticks before sharing a skill, the same four the web app asks for.
    static let shareChecks: [String] = [
        settingsText("No names of people or companies"),
        settingsText("No emails, phone numbers or addresses"),
        settingsText("No account numbers, keys or passwords"),
        settingsText("No customer or order details"),
    ]

    func skill(listID: String) -> ListedSkill? { skills.first { $0.listID == listID } }
    func helper(id: String) -> SavedHelper? { helpers.first { $0.id == id } }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let loadedSkills = try await api.skills()
            let loadedHelpers = try await api.helpers()
            skills = loadedSkills
            helpers = loadedHelpers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            hasLoaded = true
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = message(for: error)
        }
    }

    /// Returns true when the server took the change.
    @discardableResult
    func share(_ skill: ListedSkill, general: Bool) async -> Bool {
        guard canShare, !isSharing else { return false }
        isSharing = true
        defer { isSharing = false }
        do {
            skills = try await api.shareSkill(id: skill.id, general: general)
            errorMessage = nil
            successCount += 1
            return true
        } catch {
            errorMessage = message(for: error)
            return false
        }
    }

    static func sharingText(for skill: ListedSkill) -> String {
        if skill.general { return settingsText("Shared with everyone") }
        return skill.sharedCopy ? settingsText("Yours, also shared") : settingsText("Only you")
    }

    /// Plain names for the tool groups a specialist may use.
    static func toolName(_ group: String) -> String {
        switch group {
        case "read": settingsText("Read")
        case "files": settingsText("Files")
        case "run": settingsText("Run programs")
        case "workstation": settingsText("Workstation")
        case "browser": settingsText("Browser")
        case "write": settingsText("Changes with approval")
        default: group
        }
    }

    private func message(for error: Error) -> String {
        if case AdaAPIError.invalidCredentials = error { authenticationFailed() }
        return (error as? LocalizedError)?.errorDescription ?? settingsText("Check your connection, then try again.")
    }
}
