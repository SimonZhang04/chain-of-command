import Foundation

/// Pure helpers that turn raw distance samples into a ``PeerMeasurement``.
///
/// Invalid samples (NaN, ±infinity, negative) are dropped before counting, so
/// `sampleCount` is the number of samples the median was actually taken over.
/// Zero is a valid sample (the simulated backend clamps to 0); the server applies
/// its own `(0, 20]` m filter.
public enum MedianAggregator {
    /// Returns `true` for samples the aggregator keeps.
    public static func isValid(_ sample: Double) -> Bool {
        sample.isFinite && sample >= 0
    }

    /// Median of the valid samples, or `nil` if there are none.
    /// For an even count, the mean of the two middle values.
    public static func median(of samples: [Double]) -> Double? {
        let valid = samples.filter(isValid).sorted()
        guard !valid.isEmpty else { return nil }
        let mid = valid.count / 2
        if valid.count.isMultiple(of: 2) {
            return (valid[mid - 1] + valid[mid]) / 2
        }
        return valid[mid]
    }

    /// A measurement for one peer, or `nil` if no sample is valid.
    public static func measurement(from samples: [Double]) -> PeerMeasurement? {
        let valid = samples.filter(isValid)
        guard let median = median(of: valid) else { return nil }
        return PeerMeasurement(medianMeters: median, sampleCount: valid.count)
    }

    /// Per-peer measurements. Peers with no valid samples are omitted.
    public static func measurements(from samplesByPeer: [String: [Double]]) -> [String: PeerMeasurement] {
        samplesByPeer.compactMapValues(measurement(from:))
    }
}
