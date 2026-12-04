package seating

import (
	"errors"
	"math"
	"math/rand/v2"
	"slices"
	"testing"

	"github.com/SimonZhang04/chain-of-command/server/internal/config"
)

// exactReports returns noise-free reports in both directions for players
// evenly spaced around a circle in the given order.
func exactReports(order []string) Reports {
	n := len(order)
	reports := Reports{}
	for i, a := range order {
		reports[a] = map[string]float64{}
		for j, b := range order {
			if i != j {
				reports[a][b] = chord(n, i, j)
			}
		}
	}
	return reports
}

// chord is the distance between seats i and j of n on a unit-radius circle.
func chord(n, i, j int) float64 {
	return 2 * math.Sin(math.Pi*float64(abs(i-j))/float64(n))
}

func abs(x int) int {
	if x < 0 {
		return -x
	}
	return x
}

func shuffled(rng *rand.Rand, s []string) []string {
	out := slices.Clone(s)
	rng.Shuffle(len(out), func(i, j int) { out[i], out[j] = out[j], out[i] })
	return out
}

func mustSolve(t *testing.T, players []string, anchor string, reports Reports, previous []string) Result {
	t.Helper()
	res, err := Solve(players, anchor, reports, previous)
	if err != nil {
		t.Fatalf("Solve: %v", err)
	}
	if len(res.Order) != len(players) || res.Order[0] != anchor {
		t.Fatalf("Order = %v, want %d players with anchor %q first", res.Order, len(players), anchor)
	}
	return res
}

var names = []string{"zed", "amy", "kim", "bob", "lea", "dan", "max", "eve", "ian", "fay", "gus", "hal", "joy", "ned", "oli", "pam"}

func TestMaxPlayersMatchesConfig(t *testing.T) {
	if MaxPlayers != config.MaxPlayersLimit {
		t.Errorf("MaxPlayers = %d, config.MaxPlayersLimit = %d", MaxPlayers, config.MaxPlayersLimit)
	}
}

// TestPreviousReturnedExactly: noise-free input with previous equal to the
// true order (anchor first) gives back previous exactly, and a mirrored
// previous gives back the mirrored order.
func TestPreviousReturnedExactly(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 2))
	for n := 3; n <= MaxPlayers; n++ {
		truth := names[:n]
		reports := exactReports(truth)
		players := shuffled(rng, truth)
		anchor := truth[0]

		if got := mustSolve(t, players, anchor, reports, truth).Order; !slices.Equal(got, truth) {
			t.Errorf("n=%d previous=truth: Order = %v, want %v", n, got, truth)
		}
		mirrored := Mirror(truth)
		if got := mustSolve(t, players, anchor, reports, mirrored).Order; !slices.Equal(got, mirrored) {
			t.Errorf("n=%d previous=mirrored: Order = %v, want %v", n, got, mirrored)
		}
	}
}

// TestPreviousDirectionAfterHostChange: the anchor is not at index 0 of
// previous (e.g. the host changed), and the result still follows previous's
// direction.
func TestPreviousDirectionAfterHostChange(t *testing.T) {
	truth := names[:7]
	reports := exactReports(truth)
	for _, previous := range [][]string{truth, Mirror(truth)} {
		anchor := truth[3]
		got := mustSolve(t, truth, anchor, reports, previous).Order
		if sharedSuccessors(got, previous) != len(truth) {
			t.Errorf("previous=%v anchor=%q: Order = %v, not in previous's direction", previous, anchor, got)
		}
	}
}

func TestOneSidedReports(t *testing.T) {
	rng := rand.New(rand.NewPCG(3, 4))
	truth := names[:8]
	reports := exactReports(truth)
	// Keep only one direction of every pair (chosen at random).
	for i, a := range truth {
		for _, b := range truth[i+1:] {
			if rng.IntN(2) == 0 {
				delete(reports[a], b)
			} else {
				delete(reports[b], a)
			}
		}
	}
	res := mustSolve(t, shuffled(rng, truth), truth[0], reports, nil)
	if !EquivalentCycles(res.Order, truth) {
		t.Errorf("Order = %v, want cycle %v", res.Order, truth)
	}
	if res.MissingPairs != 0 {
		t.Errorf("MissingPairs = %d, want 0", res.MissingPairs)
	}
}

func TestMissingPairs(t *testing.T) {
	truth := names[:6]
	reports := exactReports(truth)
	// Remove both directions of two non-adjacent pairs.
	for _, p := range [][2]int{{0, 3}, {1, 4}} {
		a, b := truth[p[0]], truth[p[1]]
		delete(reports[a], b)
		delete(reports[b], a)
	}
	res := mustSolve(t, truth, truth[2], reports, nil)
	if res.MissingPairs != 2 {
		t.Errorf("MissingPairs = %d, want 2", res.MissingPairs)
	}
	if !EquivalentCycles(res.Order, truth) {
		t.Errorf("Order = %v, want cycle %v", res.Order, truth)
	}
}

// TestMissingReporter: a player who reported nothing is still placed using
// the others' measurements of it.
func TestMissingReporter(t *testing.T) {
	truth := names[:6]
	reports := exactReports(truth)
	delete(reports, truth[4])
	res := mustSolve(t, truth, truth[0], reports, nil)
	if res.MissingPairs != 0 || !EquivalentCycles(res.Order, truth) {
		t.Errorf("Order = %v, MissingPairs = %d; want cycle %v, 0", res.Order, res.MissingPairs, truth)
	}
}

func TestInvalidMeasurementsIgnored(t *testing.T) {
	truth := names[:5]
	reports := exactReports(truth)
	a, b, c := truth[0], truth[1], truth[2]
	// Corrupt one direction of three pairs; the other direction still counts.
	reports[a][b] = math.NaN()
	reports[b][c] = math.Inf(1)
	reports[c][a] = -1
	// Self-measurements and unknown players are ignored.
	reports[a][a] = 100
	reports[a]["ghost"] = 0
	reports["ghost"] = map[string]float64{a: 0, b: 0}
	res := mustSolve(t, truth, a, reports, nil)
	if res.MissingPairs != 0 || !EquivalentCycles(res.Order, truth) {
		t.Errorf("Order = %v, MissingPairs = %d; want cycle %v, 0", res.Order, res.MissingPairs, truth)
	}
	// Corrupting both directions of a pair makes it missing.
	reports[b][a] = math.Inf(-1)
	if res := mustSolve(t, truth, a, reports, nil); res.MissingPairs != 1 {
		t.Errorf("MissingPairs = %d, want 1", res.MissingPairs)
	}
}

func TestSymmetrisesByMean(t *testing.T) {
	// Square A,B,C,D with side 1. A→B over-reads and B→A under-reads by the
	// same amount, so the mean is exact and the cycle costs 4.
	order := []string{"A", "B", "C", "D"}
	reports := Reports{}
	for i, a := range order {
		reports[a] = map[string]float64{}
		for j, b := range order {
			if i == j {
				continue
			}
			d := 1.0
			if (i-j+4)%4 == 2 {
				d = math.Sqrt2
			}
			reports[a][b] = d
		}
	}
	reports["A"]["B"], reports["B"]["A"] = 1.3, 0.7
	res := mustSolve(t, order, "A", reports, nil)
	if math.Abs(res.Cost-4) > 1e-9 {
		t.Errorf("Cost = %v, want 4", res.Cost)
	}
	if want := []string{"A", "B", "C", "D"}; !slices.Equal(res.Order, want) {
		t.Errorf("Order = %v, want %v", res.Order, want)
	}
}

func TestDeterministicAndInputsUntouched(t *testing.T) {
	rng := rand.New(rand.NewPCG(5, 6))
	truth := names[:9]
	reports := exactReports(truth)
	// A tie-prone input: every distance equal, so all cycles cost the same.
	for _, a := range truth {
		for _, b := range truth {
			if a != b {
				reports[a][b] = 1
			}
		}
	}
	first := mustSolve(t, truth, truth[0], reports, nil).Order
	for range 20 {
		players := shuffled(rng, truth)
		before := slices.Clone(players)
		got := mustSolve(t, players, truth[0], reports, nil).Order
		if !slices.Equal(got, first) {
			t.Fatalf("Order = %v, want %v for every input order", got, first)
		}
		if !slices.Equal(players, before) {
			t.Fatal("Solve modified players")
		}
	}
}

func TestEdgeCases(t *testing.T) {
	t.Run("n=0", func(t *testing.T) {
		if _, err := Solve(nil, "a", nil, nil); !errors.Is(err, ErrNoPlayers) {
			t.Errorf("err = %v, want ErrNoPlayers", err)
		}
	})
	t.Run("n=1", func(t *testing.T) {
		res := mustSolve(t, []string{"solo"}, "solo", nil, nil)
		if !slices.Equal(res.Order, []string{"solo"}) || res.MissingPairs != 0 || res.Cost != 0 {
			t.Errorf("Result = %+v", res)
		}
	})
	t.Run("n=2", func(t *testing.T) {
		reports := Reports{"x": {"y": 0.8}}
		for _, anchor := range []string{"x", "y"} {
			other := map[string]string{"x": "y", "y": "x"}[anchor]
			res := mustSolve(t, []string{"y", "x"}, anchor, reports, nil)
			if !slices.Equal(res.Order, []string{anchor, other}) {
				t.Errorf("anchor %q: Order = %v", anchor, res.Order)
			}
			if math.Abs(res.Cost-1.6) > 1e-9 {
				t.Errorf("Cost = %v, want 1.6", res.Cost)
			}
		}
	})
	t.Run("n=3", func(t *testing.T) {
		reports := exactReports([]string{"c", "a", "b"})
		for _, anchor := range []string{"a", "b", "c"} {
			res := mustSolve(t, []string{"b", "c", "a"}, anchor, reports, nil)
			if res.Order[1] > res.Order[2] {
				t.Errorf("anchor %q: Order = %v, want canonical direction", anchor, res.Order)
			}
		}
	})
	t.Run("n=16", func(t *testing.T) {
		truth := names[:16]
		res := mustSolve(t, slices.Sorted(slices.Values(truth)), truth[5], exactReports(truth), nil)
		if !EquivalentCycles(res.Order, truth) {
			t.Errorf("Order = %v, want cycle %v", res.Order, truth)
		}
	})
	t.Run("n=17", func(t *testing.T) {
		players := append(slices.Clone(names), "qua")
		if _, err := Solve(players, players[0], exactReports(players), nil); !errors.Is(err, ErrTooManyPlayers) {
			t.Errorf("err = %v, want ErrTooManyPlayers", err)
		}
	})
	t.Run("no data", func(t *testing.T) {
		players := names[:4]
		for name, reports := range map[string]Reports{
			"nil":     nil,
			"empty":   {players[0]: {}},
			"invalid": {players[0]: {players[1]: math.NaN(), players[0]: 1, "ghost": 1}},
		} {
			if _, err := Solve(players, players[0], reports, nil); !errors.Is(err, ErrNoData) {
				t.Errorf("%s: err = %v, want ErrNoData", name, err)
			}
		}
		if _, err := Solve(names[:2], names[0], nil, nil); !errors.Is(err, ErrNoData) {
			t.Errorf("n=2: err = %v, want ErrNoData", err)
		}
	})
	t.Run("anchor not a player", func(t *testing.T) {
		if _, err := Solve(names[:4], "ghost", exactReports(names[:4]), nil); !errors.Is(err, ErrAnchorNotFound) {
			t.Errorf("err = %v, want ErrAnchorNotFound", err)
		}
	})
	t.Run("duplicate player", func(t *testing.T) {
		players := []string{"a", "b", "a"}
		if _, err := Solve(players, "a", exactReports([]string{"a", "b"}), nil); !errors.Is(err, ErrDuplicatePlayer) {
			t.Errorf("err = %v, want ErrDuplicatePlayer", err)
		}
	})
}
