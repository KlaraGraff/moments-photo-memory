import Foundation
import Network
import Observation

/// Whether macOS says this Mac is online: one path monitor for the whole
/// app. Nothing here asks a server. Until macOS has answered, the Mac counts
/// as online, so nothing claims "offline" without its word.
@MainActor
@Observable
final class NetworkStatus {
    static let shared = NetworkStatus()

    private(set) var isOnline = true

    @ObservationIgnored private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { (path: NWPath) in
            let online: Bool = path.status == .satisfied
            Task { @MainActor in
                NetworkStatus.shared.update(online)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.momentsphotomemory.Moments.network-status"))
    }

    private func update(_ online: Bool) {
        if isOnline != online { isOnline = online }
    }
}
