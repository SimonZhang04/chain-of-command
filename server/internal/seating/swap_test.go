package seating

import (
	"errors"
	"math/rand/v2"
	"slices"
	"testing"
)

func TestSwap(t *testing.T) {
	order := []string{"H", "B", "C", "D", "E"}
	cases := []struct {
		name string
		a, b string
		want []string
	}{
		{"neighbours", "B", "C", []string{"H", "C", "B", "D", "E"}},
		{"far apart", "B", "E", []string{"H", "E", "C", "D", "B"}},
		{"order of arguments", "E", "B", []string{"H", "E", "C", "D", "B"}},
		{"self", "C", "C", []string{"H", "B", "C", "D", "E"}},
		// The host moves into C's seat; counted from the host's new seat the
		// order is H, D, E, C, B.
		{"host involved", "H", "C", []string{"H", "D", "E", "C", "B"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			in := slices.Clone(order)
			got, err := Swap(in, tc.a, tc.b)
			if err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(got, tc.want) {
				t.Errorf("Swap(%v, %s, %s) = %v, want %v", order, tc.a, tc.b, got, tc.want)
			}
			if !slices.Equal(in, order) {
				t.Error("Swap modified its input")
			}
		})
	}
	// #9's example: H↔C in [H,B,C,D] → [H,D,C,B].
	if got, _ := Swap([]string{"H", "B", "C", "D"}, "H", "C"); !slices.Equal(got, []string{"H", "D", "C", "B"}) {
		t.Errorf("#9 example: got %v", got)
	}
	for _, bad := range [][2]string{{"X", "B"}, {"B", "X"}} {
		if _, err := Swap(order, bad[0], bad[1]); !errors.Is(err, ErrUnknownPlayer) {
			t.Errorf("Swap(%v) error = %v, want ErrUnknownPlayer", bad, err)
		}
	}
}

// TestSolveAfterKnownSwap re-detects after every possible single swap
// (host included) at every table size, passing Swap(last, a, b) as previous.
// The result must be exactly the expected order: when the host is not
// involved, exactly the two swapped players change index.
func TestSolveAfterKnownSwap(t *testing.T) {
	rng := rand.New(rand.NewPCG(3, 4))
	for n := 3; n <= MaxPlayers; n++ {
		last := names[:n]
		host := last[0]
		for i := 0; i < n; i++ {
			for j := i + 1; j < n; j++ {
				if !testedSwap(n, i, j) {
					continue
				}
				expected, err := Swap(last, last[i], last[j])
				if err != nil {
					t.Fatal(err)
				}
				// The players now physically sit in the expected order.
				res := mustSolve(t, shuffled(rng, last), host, exactReports(expected), expected)
				if !slices.Equal(res.Order, expected) {
					t.Errorf("n=%d swap %s↔%s: Order = %v, want %v", n, last[i], last[j], res.Order, expected)
				}
				if !res.MatchesPrevious {
					t.Errorf("n=%d swap %s↔%s: MatchesPrevious = false", n, last[i], last[j])
				}
				if i > 0 {
					moved := 0
					for k := range expected {
						if expected[k] != last[k] {
							moved++
						}
					}
					if moved != 2 {
						t.Errorf("n=%d swap %s↔%s: %d players changed index, want 2", n, last[i], last[j], moved)
					}
				}
			}
		}
	}
}

// TestPreSwapPreviousIsAmbiguous documents why callers must pass the
// expected order: matching against the pre-swap order picks the wrong
// direction in these cases.
func TestPreSwapPreviousIsAmbiguous(t *testing.T) {
	cases := []struct {
		name string
		last []string
		a, b string
	}{
		// Diagonal swap at 4 players: the same cycle as before.
		{"4 players, diagonal", []string{"H", "A", "B", "C"}, "A", "C"},
		// Two players symmetric about the host at 5 players: the mirror image
		// of swapping B and C.
		{"5 players, symmetric about host", []string{"H", "A", "B", "C", "D"}, "A", "D"},
		{"host involved", []string{"H", "A", "B", "C", "D", "E", "F"}, "H", "C"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expected, _ := Swap(tc.last, tc.a, tc.b)
			reports := exactReports(expected)
			if got := mustSolve(t, tc.last, "H", reports, tc.last).Order; slices.Equal(got, expected) {
				t.Errorf("pre-swap previous unexpectedly gave the expected order %v", got)
			}
			if got := mustSolve(t, tc.last, "H", reports, expected).Order; !slices.Equal(got, expected) {
				t.Errorf("expected previous: Order = %v, want %v", got, expected)
			}
		})
	}
}

// TestMatchesPrevious: false when players did not sit as expected, which
// detection can always see from 5 players up.
func TestMatchesPrevious(t *testing.T) {
	for n := 5; n <= MaxPlayers; n++ {
		last := names[:n]
		reports := exactReports(last) // nobody actually moved
		for i := 1; i < n; i++ {
			for j := i + 1; j < n; j++ {
				if !testedSwap(n, i, j) {
					continue
				}
				expected, _ := Swap(last, last[i], last[j])
				if mustSolve(t, last, last[0], reports, expected).MatchesPrevious {
					t.Errorf("n=%d: swap %s↔%s not done but MatchesPrevious = true", n, last[i], last[j])
				}
			}
		}
	}
	// At 4 players a diagonal swap can't be seen.
	last := []string{"H", "A", "B", "C"}
	expected, _ := Swap(last, "A", "C")
	if !mustSolve(t, last, "H", exactReports(last), expected).MatchesPrevious {
		t.Error("4-player diagonal swap: MatchesPrevious = false, want true (indistinguishable)")
	}
	if mustSolve(t, last, "H", exactReports(last), nil).MatchesPrevious {
		t.Error("no previous: MatchesPrevious = true")
	}
}

// testedSwap limits the exhaustive swap tests to keep the race-detector run
// short: every pair up to 10 players; above that, the cases that are
// ambiguous without the expected order (host involved, or the two players
// symmetric about the host) plus neighbours.
func testedSwap(n, i, j int) bool {
	return n <= 10 || i == 0 || i+j == n || j == i+1
}
