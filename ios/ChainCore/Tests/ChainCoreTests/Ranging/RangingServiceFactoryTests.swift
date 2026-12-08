import Foundation
import Testing
@testable import ChainCore

@Suite("RangingServiceFactory.backend")
struct RangingServiceFactoryTests {
    private let defaults: UserDefaults

    init() {
        let suite = "RangingServiceFactoryTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    @Test("Simulator → simulated, regardless of the toggle or build")
    func simulator() {
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: true, debugToolsEnabled: false) == .simulated)
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: true, debugToolsEnabled: true) == .simulated)
    }

    @Test("Device with Debug toggle on → simulated")
    func toggleOn() {
        defaults.set(true, forKey: AppConfig.useSimulatedRangingKey)
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: false, debugToolsEnabled: true) == .simulated)
    }

    @Test("Device with toggle off → NearbyInteraction")
    func toggleOff() {
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: false, debugToolsEnabled: true) == .nearbyInteraction)
    }

    @Test("Toggle ignored in Release")
    func toggleIgnoredInRelease() {
        defaults.set(true, forKey: AppConfig.useSimulatedRangingKey)
        #expect(RangingServiceFactory.backend(defaults: defaults, isSimulator: false, debugToolsEnabled: false) == .nearbyInteraction)
    }
}
