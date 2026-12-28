import Foundation
import Network
import Observation

/// Whether the iPhone has a network path, so screens can say they're offline and refresh as soon as it returns.
@MainActor
@Observable
final class NetworkMonitor {
    /// Starts true so nothing flashes "Offline" before the first path update arrives.
    private(set) var isOnline = true

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.isOnline = online }
        }
        monitor.start(queue: DispatchQueue(label: "ada.network-monitor"))
    }
}
