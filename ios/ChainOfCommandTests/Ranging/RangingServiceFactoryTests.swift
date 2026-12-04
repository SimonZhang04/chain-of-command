import Foundation
import Testing
@testable import ChainOfCommand

@MainActor
@Suite("RangingServiceFactory")
struct RangingServiceFactoryTests {
    private let defaults: UserDefaults

    init() {
        let suite = "RangingServiceFactoryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Simulator → simulated, regardless of the toggle")
    func simulator() {
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: true, isDebugBuild: false) == .simulated)
        #expect(RangingServiceFactory.make(localPlayerID: "a", defaults: defaults, isSimulator: true) is SimulatedRangingService)
    }

    @Test("Device with Debug toggle on → simulated")
    func toggleOn() {
        defaults.set(true, forKey: AppConfig.useSimulatedRangingKey)
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: false, isDebugBuild: true) == .simulated)
    }

    @Test("Device with toggle off → NearbyInteraction")
    func toggleOff() {
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: false, isDebugBuild: true) == .nearbyInteraction)
        let service = RangingServiceFactory.make(localPlayerID: "a", defaults: defaults, isSimulator: false, isDebugBuild: true)
        #expect(service is NearbyInteractionRangingService)
    }

    @Test("Toggle ignored in Release")
    func toggleIgnoredInRelease() {
        defaults.set(true, forKey: AppConfig.useSimulatedRangingKey)
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: false, isDebugBuild: false) == .nearbyInteraction)
    }

    @Test("Tests run in the Simulator, so the default backend is simulated")
    func defaultInSimulator() {
        #expect(RangingServiceFactory.isSimulator)
        #expect(RangingServiceFactory.backend(defaults: defaults) == .simulated)
    }
}
