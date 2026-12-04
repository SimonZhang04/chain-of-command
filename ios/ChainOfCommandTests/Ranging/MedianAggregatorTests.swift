import Foundation
import Testing
@testable import ChainOfCommand

@Suite("MedianAggregator")
struct MedianAggregatorTests {
    @Test("Odd count → middle value")
    func odd() {
        #expect(MedianAggregator.median(of: [3, 1, 2]) == 2)
        #expect(MedianAggregator.median(of: [5, 1, 4, 2, 3]) == 3)
    }

    @Test("Even count → mean of the two middle values")
    func even() {
        #expect(MedianAggregator.median(of: [4, 1, 3, 2]) == 2.5)
        #expect(MedianAggregator.median(of: [1.0, 1.2]) == 1.1)
    }

    @Test("Single sample → that sample")
    func single() {
        #expect(MedianAggregator.measurement(from: [0.93]) == PeerMeasurement(medianMeters: 0.93, sampleCount: 1))
    }

    @Test("NaN, infinite and negative samples are dropped and not counted")
    func filtersInvalid() {
        let samples: [Double] = [1.0, .nan, -0.2, 3.0, .infinity, -.infinity, 2.0]
        #expect(MedianAggregator.measurement(from: samples) == PeerMeasurement(medianMeters: 2.0, sampleCount: 3))
    }

    @Test("Zero is a valid sample")
    func zeroIsValid() {
        #expect(MedianAggregator.measurement(from: [0, 0, 1]) == PeerMeasurement(medianMeters: 0, sampleCount: 3))
    }

    @Test("Empty or all-invalid → no measurement")
    func empty() {
        #expect(MedianAggregator.median(of: []) == nil)
        #expect(MedianAggregator.measurement(from: []) == nil)
        #expect(MedianAggregator.measurement(from: [.nan, -1]) == nil)
    }

    @Test("Per-peer aggregation omits peers without valid samples")
    func perPeer() {
        let result = MedianAggregator.measurements(from: ["a": [1, 2, 3], "b": [], "c": [.nan]])
        #expect(result == ["a": PeerMeasurement(medianMeters: 2, sampleCount: 3)])
    }
}
