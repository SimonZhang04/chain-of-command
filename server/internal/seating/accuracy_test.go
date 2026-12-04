package seating

import (
	"fmt"
	"math"
	"math/rand/v2"
	"testing"
	"time"
)

type point struct{ x, y float64 }

// A shape places n players around a table, in seating order.
type shape struct {
	name  string
	place func(rng *rand.Rand, n int) []point
}

// jittered returns n evenly spaced parameters in [0, 1) with a random offset
// and per-player jitter of up to ±15% of the spacing: people sit roughly, not
// exactly, evenly.
func jittered(rng *rand.Rand, n int) []float64 {
	offset := rng.Float64()
	ts := make([]float64, n)
	for k := range n {
		jitter := (rng.Float64()*2 - 1) * 0.15
		ts[k] = math.Mod(offset+(float64(k)+jitter)/float64(n)+1, 1)
	}
	return ts
}

var shapes = []shape{
	{"circle", func(rng *rand.Rand, n int) []point {
		r := 0.6 + 0.4*rng.Float64() // radius 0.6–1.0 m
		pts := make([]point, n)
		for k, t := range jittered(rng, n) {
			pts[k] = point{r * math.Cos(2*math.Pi*t), r * math.Sin(2*math.Pi*t)}
		}
		return pts
	}},
	{"ellipse", func(rng *rand.Rand, n int) []point {
		a := 0.8 + 0.4*rng.Float64() // semi-major 0.8–1.2 m
		b := a / (1 + rng.Float64()) // axes ratio up to 2:1
		pts := make([]point, n)
		for k, t := range jittered(rng, n) {
			pts[k] = point{a * math.Cos(2*math.Pi*t), b * math.Sin(2*math.Pi*t)}
		}
		return pts
	}},
	{"rounded_rectangle", func(rng *rand.Rand, n int) []point {
		w := 1.2 + 0.8*rng.Float64() // 1.2–2.0 m long
		h := w / (1 + rng.Float64()) // aspect ratio up to 2:1
		return roundedRectangle(w, h, 0.25*min(w, h), jittered(rng, n))
	}},
}

// roundedRectangle places points at fractions ts of the perimeter of a w×h
// rectangle with corner radius rc, centred on the origin.
func roundedRectangle(w, h, rc float64, ts []float64) []point {
	sx, sy := w-2*rc, h-2*rc // straight edge lengths
	arc := math.Pi / 2 * rc
	perimeter := 2*sx + 2*sy + 4*arc
	// Segments counter-clockwise from the right edge's bottom end.
	type seg struct {
		length float64
		at     func(s float64) point
	}
	corner := func(cx, cy, start float64) func(float64) point {
		return func(s float64) point {
			a := start + s/rc
			return point{cx + rc*math.Cos(a), cy + rc*math.Sin(a)}
		}
	}
	hx, hy := sx/2, sy/2
	segs := []seg{
		{sy, func(s float64) point { return point{w / 2, -hy + s} }},
		{arc, corner(hx, hy, 0)},
		{sx, func(s float64) point { return point{hx - s, h / 2} }},
		{arc, corner(-hx, hy, math.Pi/2)},
		{sy, func(s float64) point { return point{-w / 2, hy - s} }},
		{arc, corner(-hx, -hy, math.Pi)},
		{sx, func(s float64) point { return point{-hx + s, -h / 2} }},
		{arc, corner(hx, -hy, 3*math.Pi/2)},
	}
	pts := make([]point, len(ts))
	for k, t := range ts {
		s := t * perimeter
		for _, sg := range segs {
			if s <= sg.length {
				pts[k] = sg.at(s)
				break
			}
			s -= sg.length
		}
	}
	return pts
}

func distance(a, b point) float64 { return math.Hypot(a.x-b.x, a.y-b.y) }

// trial builds one noisy detection: players with shuffled IDs, the true order,
// a random anchor, and reports with independent noise on every directed pair.
func trial(rng *rand.Rand, sh shape, n int, sigma float64) (players []string, truth []string, anchor string, reports Reports) {
	pts := sh.place(rng, n)
	ids := make([]string, n)
	for i := range n {
		ids[i] = fmt.Sprintf("player-%02d", i)
	}
	rng.Shuffle(n, func(i, j int) { ids[i], ids[j] = ids[j], ids[i] }) // seat ≠ sorted ID
	truth = ids

	reports = Reports{}
	for i := range n {
		reports[ids[i]] = map[string]float64{}
		for j := range n {
			if i != j {
				reports[ids[i]][ids[j]] = max(0, distance(pts[i], pts[j])+sigma*rng.NormFloat64())
			}
		}
	}
	players = append([]string(nil), ids...)
	rng.Shuffle(n, func(i, j int) { players[i], players[j] = players[j], players[i] })
	return players, truth, ids[rng.IntN(n)], reports
}

func TestSolveAccuracy(t *testing.T) {
	const trials = 1000
	for _, sh := range shapes {
		for n := 5; n <= 10; n++ {
			t.Run(fmt.Sprintf("%s/n=%d", sh.name, n), func(t *testing.T) {
				t.Parallel()
				rng := rand.New(rand.NewPCG(uint64(n), uint64(len(sh.name))))
				correct := 0
				for range trials {
					players, truth, anchor, reports := trial(rng, sh, n, 0.05)
					res, err := Solve(players, anchor, reports, nil)
					if err != nil {
						t.Fatalf("Solve: %v", err)
					}
					if res.Order[0] != anchor {
						t.Fatalf("Order[0] = %s, want anchor %s", res.Order[0], anchor)
					}
					if EquivalentCycles(res.Order, truth) {
						correct++
					}
				}
				rate := float64(correct) / trials
				t.Logf("%s n=%d: %.1f%% correct", sh.name, n, 100*rate)
				if rate < 0.99 {
					t.Errorf("accuracy %.1f%% < 99%%", 100*rate)
				}
			})
		}
	}
}

// TestSolve10Budget enforces the BenchmarkSolve10 budget (< 20 ms per solve)
// in the normal test run, so CI checks it on CI hardware. A solve takes
// well under 1 ms, so the margin absorbs -race and slow runners.
func TestSolve10Budget(t *testing.T) {
	if testing.Short() {
		t.Skip("benchmark budget skipped in -short mode")
	}
	result := testing.Benchmark(BenchmarkSolve10)
	perSolve := time.Duration(result.NsPerOp())
	t.Logf("BenchmarkSolve10: %v per solve", perSolve)
	if perSolve >= 20*time.Millisecond {
		t.Errorf("Solve(10 players) took %v, budget is 20ms", perSolve)
	}
}

func BenchmarkSolve10(b *testing.B) { benchmarkSolve(b, 10) }
func BenchmarkSolve16(b *testing.B) { benchmarkSolve(b, 16) }

func benchmarkSolve(b *testing.B, n int) {
	rng := rand.New(rand.NewPCG(1, 2))
	players, _, anchor, reports := trial(rng, shapes[0], n, 0.05)
	b.ResetTimer()
	for b.Loop() {
		if _, err := Solve(players, anchor, reports, nil); err != nil {
			b.Fatal(err)
		}
	}
}
