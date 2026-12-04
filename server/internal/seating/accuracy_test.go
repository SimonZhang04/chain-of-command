package seating

import (
	"fmt"
	"math"
	"math/rand/v2"
	"testing"
)

type point struct{ x, y float64 }

// shape is a closed convex curve: at(t) for t in [0, 1) traces it once.
type shape struct {
	name string
	// curve draws random dimensions for one trial and returns the curve.
	curve func(rng *rand.Rand) func(t float64) point
}

var shapes = []shape{
	{"circle", func(rng *rand.Rand) func(float64) point {
		r := uniform(rng, 0.6, 1.0)
		return func(t float64) point {
			a := 2 * math.Pi * t
			return point{r * math.Cos(a), r * math.Sin(a)}
		}
	}},
	{"ellipse", func(rng *rand.Rand) func(float64) point {
		a := uniform(rng, 0.6, 1.0)
		b := a / uniform(rng, 1, 2) // axes ratio up to 2:1
		return func(t float64) point {
			th := 2 * math.Pi * t
			return point{a * math.Cos(th), b * math.Sin(th)}
		}
	}},
	{"rounded-rectangle", func(rng *rand.Rand) func(float64) point {
		w := uniform(rng, 1.2, 2.0)     // full width
		h := w / uniform(rng, 1, 2)     // full height, aspect up to 2:1
		c := uniform(rng, 0.1, 0.3) * h // corner radius
		return roundedRect(w, h, c)
	}},
}

// roundedRect returns a curve tracing a w×h rectangle with corner radius c,
// centred on the origin, parametrised proportionally to arc length.
func roundedRect(w, h, c float64) func(float64) point {
	sx, sy := w-2*c, h-2*c // straight side lengths
	arc := math.Pi / 2 * c
	perimeter := 2*sx + 2*sy + 4*arc
	hw, hh := w/2, h/2
	return func(t float64) point {
		s := t * perimeter
		// Bottom side, left to right.
		if s < sx {
			return point{-hw + c + s, -hh}
		}
		s -= sx
		corner := func(cx, cy, from float64) point {
			a := from + s/c
			return point{cx + c*math.Cos(a), cy + c*math.Sin(a)}
		}
		if s < arc {
			return corner(hw-c, -hh+c, -math.Pi/2)
		}
		s -= arc
		if s < sy {
			return point{hw, -hh + c + s}
		}
		s -= sy
		if s < arc {
			return corner(hw-c, hh-c, 0)
		}
		s -= arc
		if s < sx {
			return point{hw - c - s, hh}
		}
		s -= sx
		if s < arc {
			return corner(-hw+c, hh-c, math.Pi/2)
		}
		s -= arc
		if s < sy {
			return point{-hw, hh - c - s}
		}
		s -= sy
		return corner(-hw+c, -hh+c, math.Pi)
	}
}

func uniform(rng *rand.Rand, lo, hi float64) float64 { return lo + (hi-lo)*rng.Float64() }

// seatJitter is how far each seat may move from an even spacing along the
// table edge, as a fraction of that spacing. Players spread out around a
// table but not perfectly evenly.
const seatJitter = 0.25

// placeSeats returns n points on the curve, in order along it: evenly spaced
// by arc length, each moved by up to ±seatJitter of the spacing, with a
// random starting offset.
func placeSeats(rng *rand.Rand, curve func(float64) point, n int) []point {
	const samples = 4096
	cum := make([]float64, samples+1) // arc length from t=0 to t=i/samples
	prev := curve(0)
	for i := 1; i <= samples; i++ {
		p := curve(float64(i) / samples)
		cum[i] = cum[i-1] + math.Hypot(p.x-prev.x, p.y-prev.y)
		prev = p
	}
	total := cum[samples]
	offset := rng.Float64()
	seats := make([]point, n)
	for i := range n {
		frac := offset + (float64(i)+uniform(rng, -seatJitter, seatJitter))/float64(n)
		target := (frac - math.Floor(frac)) * total
		// Find the sample segment containing target and interpolate t.
		lo, hi := 0, samples
		for hi-lo > 1 {
			mid := (lo + hi) / 2
			if cum[mid] <= target {
				lo = mid
			} else {
				hi = mid
			}
		}
		seg := cum[hi] - cum[lo]
		t := float64(lo) / samples
		if seg > 0 {
			t += (target - cum[lo]) / seg / samples
		}
		seats[i] = curve(t)
	}
	return seats
}

// trial is one generated table: the true order, the shuffled players input,
// the anchor and noisy directed reports.
type trial struct {
	truth   []string
	players []string
	anchor  string
	reports Reports
}

func makeTrial(rng *rand.Rand, sh shape, n int, sigma float64) trial {
	seats := placeSeats(rng, sh.curve(rng), n)
	truth := make([]string, n)
	for i, j := range rng.Perm(n) {
		truth[i] = fmt.Sprintf("player-%02d", j)
	}
	reports := Reports{}
	for i := range n {
		reports[truth[i]] = map[string]float64{}
		for j := range n {
			if i == j {
				continue
			}
			d := math.Hypot(seats[i].x-seats[j].x, seats[i].y-seats[j].y)
			reports[truth[i]][truth[j]] = d + sigma*rng.NormFloat64()
		}
	}
	players := append([]string(nil), truth...)
	rng.Shuffle(n, func(i, j int) { players[i], players[j] = players[j], players[i] })
	return trial{truth: truth, players: players, anchor: truth[rng.IntN(n)], reports: reports}
}

// runAccuracy solves trials random tables per shape at size n and fails if
// fewer than minRate of them recover the true cycle.
func runAccuracy(t *testing.T, n, trials int, minRate float64) {
	t.Helper()
	const sigma = 0.05
	for si, sh := range shapes {
		t.Run(fmt.Sprintf("%s/n=%d", sh.name, n), func(t *testing.T) {
			t.Parallel()
			rng := rand.New(rand.NewPCG(uint64(n), uint64(si)))
			correct := 0
			for range trials {
				tr := makeTrial(rng, sh, n, sigma)
				res, err := Solve(tr.players, tr.anchor, tr.reports, nil)
				if err != nil {
					t.Fatalf("Solve: %v", err)
				}
				if res.Order[0] != tr.anchor {
					t.Fatalf("Order[0] = %q, want anchor %q", res.Order[0], tr.anchor)
				}
				if EquivalentCycles(res.Order, tr.truth) {
					correct++
				}
			}
			rate := float64(correct) / float64(trials)
			t.Logf("%s n=%d: %d/%d correct (%.1f%%)", sh.name, n, correct, trials, 100*rate)
			if rate < minRate {
				t.Errorf("%s n=%d: accuracy %.1f%% < %.0f%%", sh.name, n, 100*rate, 100*minRate)
			}
		})
	}
}

// TestAccuracy is the acceptance property test from #7: n = 5..10, 1000
// seeded trials per shape, σ = 0.05 m noise on each directed measurement.
func TestAccuracy(t *testing.T) {
	for n := 5; n <= 10; n++ {
		runAccuracy(t, n, 1000, 0.99)
	}
}

// TestAccuracy16 checks the largest supported room (config.MaxPlayersLimit).
// A 16-player solve costs ~200× a 10-player one (~6 ms, ~40 ms under the
// race detector), so it runs 200 trials per shape instead of 1000.
func TestAccuracy16(t *testing.T) {
	runAccuracy(t, 16, 200, 0.99)
}
