package seating

import (
	"math/rand/v2"
	"testing"
)

func benchmarkSolve(b *testing.B, n int) {
	rng := rand.New(rand.NewPCG(42, uint64(n)))
	tr := makeTrial(rng, shapes[0], n, 0.05)
	b.ReportAllocs()
	for b.Loop() {
		if _, err := Solve(tr.players, tr.anchor, tr.reports, nil); err != nil {
			b.Fatal(err)
		}
	}
}

// BenchmarkSolve10 must stay under 20 ms per solve (#7).
func BenchmarkSolve10(b *testing.B) { benchmarkSolve(b, 10) }

// BenchmarkSolve16 covers the largest room, config.MaxPlayersLimit.
func BenchmarkSolve16(b *testing.B) { benchmarkSolve(b, 16) }
