package seating

import (
	"slices"
	"testing"
)

func rotate(s []string, k int) []string {
	out := make([]string, len(s))
	for i := range s {
		out[i] = s[(i+k)%len(s)]
	}
	return out
}

func reverse(s []string) []string {
	out := slices.Clone(s)
	slices.Reverse(out)
	return out
}

func TestEquivalentCyclesRotationsAndReflections(t *testing.T) {
	base := []string{"A", "B", "C", "D", "E"}
	for k := range base {
		if r := rotate(base, k); !EquivalentCycles(base, r) {
			t.Errorf("rotation %v not equivalent to %v", r, base)
		}
		if r := reverse(rotate(base, k)); !EquivalentCycles(base, r) {
			t.Errorf("reflection %v not equivalent to %v", r, base)
		}
		if r := rotate(base, k); !EquivalentCycles(r, base) {
			t.Errorf("not symmetric for %v", r)
		}
	}
}

func TestEquivalentCyclesNotEquivalent(t *testing.T) {
	base := []string{"A", "B", "C", "D", "E"}
	cases := map[string][]string{
		"adjacent swap":   {"A", "C", "B", "D", "E"},
		"distant swap":    {"D", "B", "C", "A", "E"},
		"different ids":   {"A", "B", "C", "D", "X"},
		"shorter":         {"A", "B", "C", "D"},
		"longer":          {"A", "B", "C", "D", "E", "F"},
		"swap then shift": rotate([]string{"A", "B", "D", "C", "E"}, 2),
	}
	for name, other := range cases {
		if EquivalentCycles(base, other) {
			t.Errorf("%s: %v reported equivalent to %v", name, other, base)
		}
	}
}

func TestEquivalentCyclesSmall(t *testing.T) {
	if !EquivalentCycles(nil, []string{}) {
		t.Error("empty cycles should be equivalent")
	}
	if !EquivalentCycles([]string{"A"}, []string{"A"}) {
		t.Error("single equal element should be equivalent")
	}
	if EquivalentCycles([]string{"A"}, []string{"B"}) {
		t.Error("different single elements should not be equivalent")
	}
	if !EquivalentCycles([]string{"A", "B", "C"}, []string{"C", "B", "A"}) {
		t.Error("all 3-cycles over the same players are equivalent")
	}
}

func TestMirror(t *testing.T) {
	got := Mirror([]string{"A", "B", "C", "D"})
	if want := []string{"A", "D", "C", "B"}; !slices.Equal(got, want) {
		t.Errorf("Mirror = %v, want %v", got, want)
	}
	all := []string{"A", "B", "C", "D", "E", "F", "G"}
	for n := 0; n <= len(all); n++ {
		in := slices.Clone(all[:n])
		once := Mirror(in)
		if n > 0 && once[0] != in[0] {
			t.Errorf("n=%d: Mirror moved index 0: %v", n, once)
		}
		if n > 0 && !EquivalentCycles(once, in) {
			t.Errorf("n=%d: Mirror changed the cycle: %v", n, once)
		}
		if twice := Mirror(once); !slices.Equal(twice, in) {
			t.Errorf("n=%d: Mirror twice = %v, want %v", n, twice, in)
		}
		if !slices.Equal(in, all[:n]) {
			t.Errorf("n=%d: Mirror modified its input", n)
		}
	}
}

func TestOrient(t *testing.T) {
	cycle := []string{"C", "D", "A", "B"} // the cycle A,B,C,D starting at C
	cases := []struct {
		name     string
		order    []string
		previous []string
		want     []string
	}{
		{"canonical", cycle, nil, []string{"A", "B", "C", "D"}},
		{"canonical, reversed input", reverse(cycle), nil, []string{"A", "B", "C", "D"}},
		// previous starts at any slot and runs either way: it comes back
		// exactly, so nobody changes slot.
		{"previous same", cycle, []string{"A", "B", "C", "D"}, []string{"A", "B", "C", "D"}},
		{"previous starts elsewhere", cycle, []string{"C", "D", "A", "B"}, []string{"C", "D", "A", "B"}},
		{"previous mirrored", cycle, []string{"A", "D", "C", "B"}, []string{"A", "D", "C", "B"}},
		{"previous mirrored, starts elsewhere", cycle, []string{"B", "A", "D", "C"}, []string{"B", "A", "D", "C"}},
		// One swap (D↔E) since previous, passed as the expected order.
		{"known swap", []string{"C", "E", "D", "A", "B"}, []string{"A", "B", "C", "E", "D"}, []string{"A", "B", "C", "E", "D"}},
		{"previous has other players", reverse(cycle), []string{"A", "D", "C", "X"}, []string{"A", "B", "C", "D"}},
		{"previous has other size", reverse(cycle), []string{"A", "D", "C"}, []string{"A", "B", "C", "D"}},
		{"two players", []string{"B", "A"}, nil, []string{"A", "B"}},
		{"two players, previous", []string{"A", "B"}, []string{"B", "A"}, []string{"B", "A"}},
		{"one player", []string{"A"}, nil, []string{"A"}},
		{"empty", []string{}, nil, []string{}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			in := slices.Clone(tc.order)
			prev := slices.Clone(tc.previous)
			got := Orient(in, prev)
			if !slices.Equal(got, tc.want) {
				t.Errorf("Orient(%v, %v) = %v, want %v", tc.order, tc.previous, got, tc.want)
			}
			if !slices.Equal(in, tc.order) || !slices.Equal(prev, tc.previous) {
				t.Error("Orient modified its inputs")
			}
		})
	}
}

// TestOrientPrefersMostSameIndex checks that with a partly changed seating
// and no known swap (a plain re-detect) the direction keeping more players in
// place wins.
func TestOrientPrefersMostSameIndex(t *testing.T) {
	// Previous seating A,B,C,D,E,F; B and C swapped seats since.
	previous := []string{"A", "B", "C", "D", "E", "F"}
	detected := []string{"E", "D", "B", "C", "A", "F"} // A,C,B,D,E,F reversed and rotated
	got := Orient(detected, previous)
	if want := []string{"A", "C", "B", "D", "E", "F"}; !slices.Equal(got, want) {
		t.Errorf("Orient = %v, want %v", got, want)
	}
}
