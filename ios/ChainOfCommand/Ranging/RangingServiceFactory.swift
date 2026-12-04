import Foundation

/// Picks the ranging backend for this run.
@MainActor
enum RangingServiceFactory {
    enum Backend: Equatable {
        case simulated
        case nearbyInteraction
    }

    static let isSimulator: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    /// Simulated in the iOS Simulator (no UWB) or when the Debug toggle
    /// "Use simulated ranging" is on; NearbyInteraction otherwise. Like the
    /// server URL override, the toggle is ignored in Release builds.
    static func backend(
        defaults: UserDefaults = .standard,
        isSimulator: Bool = isSimulator,
        isDebugBuild: Bool = AppConfig.isDebugBuild
    ) -> Backend {
        if isSimulator { return .simulated }
        if isDebugBuild, defaults.bool(forKey: AppConfig.useSimulatedRangingKey) { return .simulated }
        return .nearbyInteraction
    }

    static func make(
        localPlayerID: String,
        defaults: UserDefaults = .standard,
        isSimulator: Bool = isSimulator,
        isDebugBuild: Bool = AppConfig.isDebugBuild
    ) -> any RangingService {
        switch backend(defaults: defaults, isSimulator: isSimulator, isDebugBuild: isDebugBuild) {
        case .simulated:
            SimulatedRangingService(localPlayerID: localPlayerID)
        case .nearbyInteraction:
            NearbyInteractionRangingService(localPlayerID: localPlayerID)
        }
    }
}
