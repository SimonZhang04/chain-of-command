package seating

import (
	"errors"
	"math"
	"math/rand/v2"
	"slices"
	"testing"
)

// square: A, B, C, D clockwise on a 1 m square (sides 1, diagonals √2).
var square = []point{{0, 1}, {1, 1}, {1, 0}, {0, 0}}

func exactReports(ids []string, pts []point) Reports {
	r := Reports{}
	for i, a := range ids {
		r[a] = map[string]float64{}
		for j, b := range ids {
			if i != j {
				r[a][b] = distance(pts[i], pts[j])
			}
		}
	}
	return r
}

func TestNoiseFreeWithPreviousReturnsPreviousExactly(t *testing.T) {
	rng := rand.New(rand.NewPCG(7, 7))
	for n := 3; n <= 10; n++ {
		_, truth, anchor, _ := trial(rng, shapes[0], n, 0)
		reports := exactReportsForTruth(rng, n, truth)
		previous := Orient(truth, anchor, nil)
		res, err := Solve(shuffled(rng, truth), anchor, reports, previous)
		if err != nil {
			t.Fatal(err)
		}
		if !slices.Equal(res.Order, previous) {
			t.Errorf("n=%d: Order = %v, want previous %v", n, res.Order, previous)
		}
		mirrored := Mirror(previous)
		res, err = Solve(shuffled(rng, truth), anchor, reports, mirrored)
		if err != nil {
			t.Fatal(err)
		}
		if !slices.Equal(res.Order, mirrored) {
			t.Errorf("n=%d: with mirrored previous, Order = %v, want %v", n, res.Order, mirrored)
		}
	}
}

// exactReportsForTruth seats truth evenly on a circle and returns exact distances.
func exactReportsForTruth(rng *rand.Rand, n int, truth []string) Reports {
	pts := make([]point, n)
	offset := rng.Float64()
	for k := range n {
		a := 2 * math.Pi * (offset + float64(k)/float64(n))
		pts[k] = point{math.Cos(a), math.Sin(a)}
	}
	return exactReports(truth, pts)
}

func shuffled(rng *rand.Rand, ids []string) []string {
	out := slices.Clone(ids)
	rng.Shuffle(len(out), func(i, j int) { out[i], out[j] = out[j], out[i] })
	return out
}

func TestOneSidedReportsAndMissingPairs(t *testing.T) {
	ids := []string{"A", "B", "C", "D"}
	full := exactReports(ids, square)

	// Only one direction for every pair: keep a→b where a < b.
	oneSided := Reports{}
	for a, peers := range full {
		for b, d := range peers {
			if a < b {
				if oneSided[a] == nil {
					oneSided[a] = map[string]float64{}
				}
				oneSided[a][b] = d
			}
		}
	}
	res, err := Solve(ids, "A", oneSided, nil)
	if err != nil {
		t.Fatal(err)
	}
	if !EquivalentCycles(res.Order, ids) || res.MissingPairs != 0 {
		t.Errorf("one-sided: got %+v", res)
	}

	// Remove both diagonals entirely: 2 missing pairs, imputed long, so the
	// solver still avoids them and finds the square.
	for _, pair := range [][2]string{{"A", "C"}, {"B", "D"}} {
		delete(full[pair[0]], pair[1])
		delete(full[pair[1]], pair[0])
	}
	res, err = Solve(ids, "A", full, nil)
	if err != nil {
		t.Fatal(err)
	}
	if res.MissingPairs != 2 {
		t.Errorf("MissingPairs = %d, want 2", res.MissingPairs)
	}
	if !EquivalentCycles(res.Order, ids) {
		t.Errorf("Order = %v, want a rotation/reflection of %v", res.Order, ids)
	}
}

func TestSymmetrizesAndIgnoresInvalidValues(t *testing.T) {
	ids := []string{"A", "B", "C", "D"}
	r := exactReports(ids, square)
	// Asymmetric pair is averaged: A–B becomes 1.0 either way.
	r["A"]["B"], r["B"]["A"] = 0.9, 1.1
	// Garbage that must be ignored.
	r["A"]["A"] = 0.1
	r["A"]["ghost"] = 0.1
	r["ghost"] = map[string]float64{"A": 0.1}
	r["C"]["A"] = math.NaN()
	r["D"]["B"] = math.Inf(1)
	r["B"]["C"] = -1
	res, err := Solve(ids, "A", r, nil)
	if err != nil {
		t.Fatal(err)
	}
	if !EquivalentCycles(res.Order, ids) || res.MissingPairs != 0 {
		t.Errorf("got %+v", res)
	}
	if math.Abs(res.Cost-4) > 1e-9 {
		t.Errorf("Cost = %v, want 4 (perimeter)", res.Cost)
	}
}

func TestEdgeCases(t *testing.T) {
	someData := Reports{"a": {"b": 1}}

	if _, err := Solve(nil, "a", someData, nil); !errors.Is(err, ErrNoPlayers) {
		t.Errorf("n=0: err = %v", err)
	}

	res, err := Solve([]string{"a"}, "a", nil, nil)
	if err != nil || !slices.Equal(res.Order, []string{"a"}) {
		t.Errorf("n=1: %+v, %v", res, err)
	}

	res, err = Solve([]string{"a", "b"}, "b", someData, nil)
	if err != nil || !slices.Equal(res.Order, []string{"b", "a"}) {
		t.Errorf("n=2: %+v, %v", res, err)
	}

	res, err = Solve([]string{"c", "a", "b"}, "b", Reports{"a": {"b": 1, "c": 1}, "b": {"c": 1}}, nil)
	if err != nil || res.Order[0] != "b" || !EquivalentCycles(res.Order, []string{"a", "b", "c"}) {
		t.Errorf("n=3: %+v, %v", res, err)
	}
	if !slices.Equal(res.Order, []string{"b", "a", "c"}) {
		t.Errorf("n=3: want canonical direction [b a c], got %v", res.Order)
	}

	many := make([]string, MaxPlayers+1)
	for i := range many {
		many[i] = string(rune('a' + i))
	}
	if _, err := Solve(many, "a", someData, nil); !errors.Is(err, ErrTooManyPlayers) {
		t.Errorf("n=17: err = %v", err)
	}

	if _, err := Solve([]string{"a", "b", "c"}, "a", Reports{"a": {"a": 1, "x": 2}}, nil); !errors.Is(err, ErrNoData) {
		t.Errorf("no data: err = %v", err)
	}
	if _, err := Solve([]string{"a", "b"}, "z", someData, nil); !errors.Is(err, ErrAnchorNotFound) {
		t.Errorf("bad anchor: err = %v", err)
	}
	if _, err := Solve([]string{"a", "b", "a"}, "a", someData, nil); !errors.Is(err, ErrDuplicatePlayer) {
		t.Errorf("duplicate: err = %v", err)
	}
}

func TestSixteenPlayers(t *testing.T) {
	rng := rand.New(rand.NewPCG(16, 16))
	players, truth, anchor, reports := trial(rng, shapes[0], MaxPlayers, 0.02)
	res, err := Solve(players, anchor, reports, nil)
	if err != nil {
		t.Fatal(err)
	}
	if res.Order[0] != anchor || !EquivalentCycles(res.Order, truth) {
		t.Errorf("16 players: got %v, want equivalent to %v", res.Order, truth)
	}
}

func TestDoesNotModifyInputs(t *testing.T) {
	players := []string{"D", "B", "A", "C"}
	previous := []string{"A", "B", "C", "D"}
	_, err := Solve(players, "A", exactReports([]string{"A", "B", "C", "D"}, square), previous)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(players, []string{"D", "B", "A", "C"}) || !slices.Equal(previous, []string{"A", "B", "C", "D"}) {
		t.Errorf("inputs modified: players=%v previous=%v", players, previous)
	}
}

func TestEquivalentCycles(t *testing.T) {
	base := []string{"A", "B", "C", "D", "E"}
	for _, c := range []struct {
		other []string
		want  bool
	}{
		{[]string{"A", "B", "C", "D", "E"}, true},
		{[]string{"C", "D", "E", "A", "B"}, true},  // rotation
		{[]string{"A", "E", "D", "C", "B"}, true},  // reflection
		{[]string{"D", "C", "B", "A", "E"}, true},  // rotation + reflection
		{[]string{"A", "C", "B", "D", "E"}, false}, // swapped neighbours
		{[]string{"A", "B", "C", "D"}, false},      // different length
		{[]string{"A", "B", "C", "D", "X"}, false}, // different member
	} {
		if got := EquivalentCycles(base, c.other); got != c.want {
			t.Errorf("EquivalentCycles(%v, %v) = %v, want %v", base, c.other, got, c.want)
		}
	}
	if !EquivalentCycles(nil, []string{}) {
		t.Error("two empty cycles should be equivalent")
	}
}

func TestMirror(t *testing.T) {
	order := []string{"A", "B", "C", "D"}
	if got := Mirror(order); !slices.Equal(got, []string{"A", "D", "C", "B"}) {
		t.Errorf("Mirror = %v", got)
	}
	if got := Mirror(Mirror(order)); !slices.Equal(got, order) {
		t.Errorf("Mirror twice = %v, want identity", got)
	}
	if !slices.Equal(order, []string{"A", "B", "C", "D"}) {
		t.Error("Mirror modified its input")
	}
	if got := Mirror(nil); len(got) != 0 {
		t.Errorf("Mirror(nil) = %v", got)
	}
}

func TestOrient(t *testing.T) {
	cycle := []string{"C", "D", "A", "B"} // A,B,C,D clockwise, rotated

	// Anchored, canonical direction: index 1 sorts before the last element.
	if got := Orient(cycle, "A", nil); !slices.Equal(got, []string{"A", "B", "C", "D"}) {
		t.Errorf("canonical = %v", got)
	}
	if got := Orient(cycle, "C", nil); !slices.Equal(got, []string{"C", "B", "A", "D"}) {
		t.Errorf("canonical anchored at C = %v", got)
	}
	// Follows previous's direction.
	if got := Orient(cycle, "A", []string{"A", "D", "C", "B"}); !slices.Equal(got, []string{"A", "D", "C", "B"}) {
		t.Errorf("follow previous = %v", got)
	}
	// previous with a different player set is ignored.
	if got := Orient(cycle, "A", []string{"A", "D", "X", "B"}); !slices.Equal(got, []string{"A", "B", "C", "D"}) {
		t.Errorf("different set = %v", got)
	}
	// Full tie (same positions and same edges in both directions) → canonical.
	// previous [A,C,B,D]: both candidates keep only A in place, and each shares
	// exactly one directed edge with it (D→A forward, C→B backward).
	if got := Orient(cycle, "A", []string{"A", "C", "B", "D"}); !slices.Equal(got, []string{"A", "B", "C", "D"}) {
		t.Errorf("full tie should fall back to canonical, got %v", got)
	}
	// Two players: anchored, nothing to orient.
	if got := Orient([]string{"B", "A"}, "A", nil); !slices.Equal(got, []string{"A", "B"}) {
		t.Errorf("n=2 = %v", got)
	}
}

func TestOrientTieBrokenByPreviousDirection(t *testing.T) {
	// previous = [A,E,D,C,B] (edges A→E, E→D, D→C, C→B, B→A).
	// Candidates for the cycle A,B,D,C,E:
	//   forward  [A,B,D,C,E]: same index as previous for A, D, C → 3; shares D→C → 1 edge.
	//   backward [A,E,C,D,B]: same index for A, E, B → 3;           shares A→E, B→A → 2 edges.
	// Positions tie, so previous's direction (more shared edges) wins, even
	// though forward is the canonical choice (B < E).
	previous := []string{"A", "E", "D", "C", "B"}
	cycle := []string{"A", "B", "D", "C", "E"}
	if canonical := Orient(cycle, "A", nil); !slices.Equal(canonical, cycle) {
		t.Fatalf("fixture assumption broken: canonical = %v", canonical)
	}
	if got := Orient(cycle, "A", previous); !slices.Equal(got, []string{"A", "E", "C", "D", "B"}) {
		t.Errorf("got %v, want previous's direction [A E C D B]", got)
	}
}
