package simgeo

import (
	"fmt"
	"math"
	"slices"
	"testing"
)

func TestWorkedExamples(t *testing.T) {
	// docs/architecture.md §8, σ = 0, r = 0.8.
	for _, c := range []struct {
		n, k int
		want float64
	}{
		{4, 1, 1.1314}, {4, 2, 1.6000},
		{5, 1, 0.9405}, {5, 2, 1.5217},
		{6, 1, 0.8000}, {6, 2, 1.3856}, {6, 3, 1.6000},
	} {
		if got := ChordLength(c.k, c.n, Radius); math.Abs(got-c.want) > 1e-4 {
			t.Errorf("n=%d |i-j|=%d: %.4f, want %.4f", c.n, c.k, got, c.want)
		}
	}
}

func TestNoiselessSamplesAreExactChords(t *testing.T) {
	ids := []string{"d", "b", "e", "a", "c"} // sorted: a b c d e
	s := NewSampler(1, 0)
	for i, a := range Sorted(ids) {
		for j, b := range Sorted(ids) {
			if i == j {
				continue
			}
			got, ok := s.Sample(ids, a, b)
			k := int(math.Abs(float64(i - j)))
			if want := 2 * 0.8 * math.Sin(math.Pi*float64(k)/5); !ok || math.Abs(got-want) > 1e-12 {
				t.Errorf("%s→%s: %v %v, want %v", a, b, got, ok, want)
			}
		}
	}
	if _, ok := s.Sample(ids, "a", "zzz"); ok {
		t.Error("unknown player should not be ok")
	}
}

func TestDeterministicForSeed(t *testing.T) {
	ids := []string{"p1", "p2", "p3", "p4"}
	draw := func(seed uint64) []float64 {
		s := NewSampler(seed, DefaultSigma)
		var out []float64
		for range 20 {
			d, _ := s.Sample(ids, "p1", "p3")
			out = append(out, d)
		}
		return out
	}
	a, b, c := draw(42), draw(42), draw(43)
	if !slices.Equal(a, b) {
		t.Error("same seed gave different samples")
	}
	if slices.Equal(a, c) {
		t.Error("different seeds gave identical samples")
	}
}

func TestSortIsByteWise(t *testing.T) {
	got := Sorted([]string{"b", "a", "B", "a"})
	if fmt.Sprint(got) != "[B a b]" {
		t.Errorf("Sorted = %v", got)
	}
}
