import ChainCore
import Foundation
import Observation
import StoreKit

/// Facts about this app binary, compiled into the app target itself.
enum AppBuild {
    /// Whether the app was compiled with the `DEBUG` flag. Decided here, in the
    /// app target, and passed into ChainCore wherever Debug-only behaviour applies.
    static let isDebug: Bool = {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }()

    /// The server URL the app should connect to (see `AppConfig.resolveServerURL`).
    static var serverURL: URL {
        AppConfig.resolveServerURL(isDebugBuild: isDebug).url
    }
}

/// Whether this run shows the debug tools: the seating screen's debug logs and
/// the Debug Settings sheet (long-press the title). On in Debug builds and
/// TestFlight installs, off in an App Store install. The server switch and
/// server URL override stay Debug-only (`AppBuild.isDebug`): TestFlight builds
/// always use the hosted server.
@MainActor
@Observable
final class DebugTools {
    static let shared = DebugTools()

    /// False in a Release build until ``detectTestFlight()`` has run.
    private(set) var isEnabled = AppBuild.isDebug

    /// Turns the tools on if this install came from TestFlight. App Store
    /// Connect marks TestFlight installs as the sandbox environment; there's
    /// no synchronous check, so the app calls this at launch.
    func detectTestFlight() async {
        guard !isEnabled, let result = try? await AppTransaction.shared else { return }
        let transaction: AppTransaction
        switch result {
        case .verified(let value), .unverified(let value, _): transaction = value
        }
        isEnabled = transaction.environment == .sandbox
    }
}
