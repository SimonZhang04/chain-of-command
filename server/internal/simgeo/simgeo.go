// Package simgeo implements the simulated seating geometry rule
// (docs/architecture.md §8), shared with the iOS SimulatedRangingService
// (#15) so that simulated phones and bots agree on one table.
//
//  1. Sort all player IDs byte-wise (Go's sort.Strings; Swift's sorted()
//     agrees for the server's lowercase UUIDs).
//  2. The player at sorted index k of n sits at k·360/n degrees on a circle
//     of radius r (0.8 m).
//  3. The true distance between sorted indices i and j is the chord
//     2·r·sin(π·|i−j|/n).
//  4. Each sample is max(0, d + N(0, σ²)), noised independently.
//
// Implementations must be deterministic for a seed; Go and Swift need not
// produce the same random stream.
package simgeo

import (
	"math"
	"math/rand/v2"
	"slices"
)

const (
	// Radius is the table radius r in metres.
	Radius = 0.8
	// DefaultSigma is the default noise standard deviation σ in metres.
	DefaultSigma = 0.05
)

// Sorted returns a sorted copy of the player IDs (byte-wise).
func Sorted(ids []string) []string {
	out := slices.Clone(ids)
	slices.Sort(out)
	return slices.Compact(out)
}

// ChordLength is the true distance between sorted indices that are
// indexDistance apart among n players.
func ChordLength(indexDistance, n int, radius float64) float64 {
	return 2 * radius * math.Sin(math.Pi*float64(indexDistance)/float64(n))
}

// TrueDistance is the noise-free distance between players a and b, given
// every player ID in the room. ok is false if either isn't in ids.
func TrueDistance(ids []string, a, b string) (d float64, ok bool) {
	sorted := Sorted(ids)
	i, j := slices.Index(sorted, a), slices.Index(sorted, b)
	if i < 0 || j < 0 {
		return 0, false
	}
	k := i - j
	if k < 0 {
		k = -k
	}
	return ChordLength(k, len(sorted), Radius), true
}

// Sampler draws noisy distance samples, deterministically for its seed.
// It is not safe for concurrent use.
type Sampler struct {
	rng   *rand.Rand
	sigma float64
}

// NewSampler returns a Sampler with noise σ (metres) seeded by seed.
func NewSampler(seed uint64, sigma float64) *Sampler {
	return &Sampler{rng: rand.New(rand.NewPCG(seed, seed^0x9e3779b97f4a7c15)), sigma: sigma}
}

// Sample returns one noisy measurement from a to b, max(0, d + N(0, σ²)).
func (s *Sampler) Sample(ids []string, a, b string) (float64, bool) {
	d, ok := TrueDistance(ids, a, b)
	if !ok {
		return 0, false
	}
	return math.Max(0, d+s.sigma*s.rng.NormFloat64()), true
}
