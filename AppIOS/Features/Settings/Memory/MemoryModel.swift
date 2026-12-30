import Foundation
import Observation

/// Settings › Memory: what Ada remembers about you, and ways to change or forget it.
@MainActor
@Observable
final class MemoryModel {
    private(set) var memory: WorkspaceMemory?
    private(set) var coverage: [CoverageEntry] = []
    private(set) var isLoading = false
    private(set) var isWorking = false
    var errorMessage: String?
    /// The answer to the last "forget", shown under the field.
    private(set) var forgetNote: String?
    private(set) var successCount = 0

    let api: any AdaMemoryAPI
    private let authenticationFailed: () -> Void

    init(api: any AdaMemoryAPI, authenticationFailed: @escaping () -> Void = {}) {
        self.api = api
        self.authenticationFailed = authenticationFailed
    }

    /// The server keeps facts to 500 characters, like the web field.
    static let maxFactLength = 500

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            memory = try await api.memory()
            // The topics list is a nice-to-have: an older server without it still shows the rest.
            coverage = (try? await api.coverage()) ?? []
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = message(for: error)
        }
    }

    func setEnabled(_ on: Bool) async {
        await work { self.memory = try await self.api.setMemoryEnabled(on) }
    }

    @discardableResult
    func remember(_ text: String) async -> Bool {
        let fact = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxFactLength))
        guard !fact.isEmpty else { return false }
        return await work { self.memory = try await self.api.remember(fact) }
    }

    @discardableResult
    func edit(_ item: PinnedMemory, to text: String) async -> Bool {
        let fact = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxFactLength))
        guard !fact.isEmpty, fact != item.text else { return false }
        return await work { self.memory = try await self.api.editMemory(id: item.id, text: fact) }
    }

    func remove(_ item: PinnedMemory) async {
        await work { self.memory = try await self.api.removeMemory(id: item.id) }
    }

    @discardableResult
    func forget(about: String) async -> Bool {
        let topic = about.trimmingCharacters(in: .whitespacesAndNewlines)
        guard topic.count >= 3 else { return false }
        forgetNote = nil
        return await work {
            let (result, memory) = try await self.api.forget(about: topic)
            self.memory = memory
            self.coverage = (try? await self.api.coverage()) ?? self.coverage
            let count = String(result.total)
            self.forgetNote = result.total > 0
                ? settingsText("Forgot \(count) item(s) about “\(topic)”.")
                : settingsText("Nothing in memory mentions “\(topic)”.")
        }
    }

    func removeCoverage(_ entry: CoverageEntry) async {
        await work { self.coverage = try await self.api.removeCoverage(id: entry.id) }
    }

    @discardableResult
    private func work(_ body: @escaping () async throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try await body()
            errorMessage = nil
            successCount += 1
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = message(for: error)
            return false
        }
    }

    private func message(for error: Error) -> String {
        if case AdaAPIError.invalidCredentials = error { authenticationFailed() }
        return (error as? LocalizedError)?.errorDescription ?? settingsText("Check your connection, then try again.")
    }
}
