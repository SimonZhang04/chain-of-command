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
		anchor   string
		previous []string
		want     []string
	}{
		{"canonical, already canonical", cycle, "A", nil, []string{"A", "B", "C", "D"}},
		{"canonical, needs mirror", reverse(cycle), "A", nil, []string{"A", "B", "C", "D"}},
		{"canonical, other anchor", cycle, "C", nil, []string{"C", "B", "A", "D"}},
		{"previous same direction", cycle, "A", []string{"A", "B", "C", "D"}, []string{"A", "B", "C", "D"}},
		{"previous mirrored", cycle, "A", []string{"A", "D", "C", "B"}, []string{"A", "D", "C", "B"}},
		// The anchor isn't at index 0 of previous (e.g. the host changed):
		// indices are compared relative to the anchor.
		{"previous starts elsewhere", cycle, "A", []string{"B", "C", "D", "A"}, []string{"A", "B", "C", "D"}},
		{"previous starts elsewhere, mirrored", cycle, "A", []string{"D", "C", "B", "A"}, []string{"A", "D", "C", "B"}},
		// Both directions put 2 players at previous's index (A and B, or A
		// and D), so the tie-break follows previous's direction.
		{"index tie, previous clockwise", []string{"C", "D", "E", "A", "B"}, "A", []string{"A", "B", "D", "E", "C"}, []string{"A", "B", "C", "D", "E"}},
		{"index tie, previous mirrored", []string{"C", "D", "E", "A", "B"}, "A", []string{"A", "C", "E", "D", "B"}, []string{"A", "E", "D", "C", "B"}},
		// #9: swap H↔C in [H,B,C,D] gives [C,B,H,D]; re-anchoring it on H
		// must be a pure rotation, not a mirror back to [H,B,C,D].
		{"re-anchor after host swap", []string{"C", "B", "H", "D"}, "H", []string{"C", "B", "H", "D"}, []string{"H", "D", "C", "B"}},
		{"previous has other players", reverse(cycle), "A", []string{"A", "D", "C", "X"}, []string{"A", "B", "C", "D"}},
		{"previous has other size", reverse(cycle), "A", []string{"A", "D", "C"}, []string{"A", "B", "C", "D"}},
		{"anchor missing keeps index 0", cycle, "Z", nil, []string{"C", "B", "A", "D"}},
		{"two players", []string{"B", "A"}, "A", nil, []string{"A", "B"}},
		{"one player", []string{"A"}, "A", nil, []string{"A"}},
		{"empty", []string{}, "A", nil, []string{}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			in := slices.Clone(tc.order)
			prev := slices.Clone(tc.previous)
			got := Orient(in, tc.anchor, prev)
			if !slices.Equal(got, tc.want) {
				t.Errorf("Orient(%v, %q, %v) = %v, want %v", tc.order, tc.anchor, tc.previous, got, tc.want)
			}
			if !slices.Equal(in, tc.order) || !slices.Equal(prev, tc.previous) {
				t.Error("Orient modified its inputs")
			}
		})
	}
}

// TestOrientPrefersMostSameIndex checks that with a partly changed seating
// the direction keeping more players in place wins.
func TestOrientPrefersMostSameIndex(t *testing.T) {
	// Previous seating A,B,C,D,E,F; B and C swapped seats since.
	previous := []string{"A", "B", "C", "D", "E", "F"}
	detected := []string{"E", "D", "B", "C", "A", "F"} // A,C,B,D,E,F reversed and rotated
	got := Orient(detected, "A", previous)
	if want := []string{"A", "C", "B", "D", "E", "F"}; !slices.Equal(got, want) {
		t.Errorf("Orient = %v, want %v", got, want)
	}
}
