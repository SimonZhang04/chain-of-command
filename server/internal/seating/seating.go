// Package seating computes the seating order around a table from pairwise
// UWB distances (docs/architecture.md §7).
//
// # Why the shortest closed tour is the seating order
//
// Players sit around a table, so their positions are in convex position: each
// one is a vertex of the convex hull of all of them. For points in convex
// position, the shortest closed tour that visits every point exactly once
// (the minimum-cost Hamiltonian cycle) is the order around the hull; any tour
// that crosses the table is strictly longer, because uncrossing two crossing
// edges always shortens a tour. So Solve finds the minimum-cost cycle over the
// measured distances. It solves exactly with Held-Karp dynamic programming,
// which is cheap for the room sizes we allow (n ≤ MaxPlayers).
//
// # Rotation and reflection
//
// Distances fix the cycle only up to rotation (where the circle "starts") and
// reflection (mirror image): reflecting every position changes no distance.
// Rotation is removed by putting the anchor (the host) at index 0. Reflection
// can't be recovered from distances, so Orient picks the direction that best
// matches the previous order, or a canonical one; the host fixes a mirrored
// result manually (Mirror, #9/#18).
//
// The package is pure: no I/O and no global mutable state.
package seating

import (
	"errors"
	"fmt"
	"math"
	"slices"
)

// MaxPlayers is the largest room Solve accepts. It matches
// config.MaxPlayersLimit. A 10-player solve takes well under 1 ms and a
// 16-player solve about 16 ms (Apple M-series; see BenchmarkSolve16).
const MaxPlayers = 16

// missingPairFactor scales the largest observed distance to impute pairs with
// no measurement in either direction, so unknown pairs are discouraged from
// being adjacent.
const missingPairFactor = 1.5

var (
	// ErrNoPlayers is returned when players is empty.
	ErrNoPlayers = errors.New("seating: no players")
	// ErrTooManyPlayers is returned when there are more than MaxPlayers players.
	ErrTooManyPlayers = fmt.Errorf("seating: more than %d players", MaxPlayers)
	// ErrAnchorNotFound is returned when the anchor isn't one of the players.
	ErrAnchorNotFound = errors.New("seating: anchor is not a player")
	// ErrDuplicatePlayer is returned when a player ID appears twice.
	ErrDuplicatePlayer = errors.New("seating: duplicate player ID")
	// ErrNoData is returned when no usable distance was reported for any pair.
	ErrNoData = errors.New("seating: no usable distance measurements")
)

// Reports maps reporter ID → peer ID → measured distance in metres.
type Reports map[string]map[string]float64

// Result is a solved seating.
type Result struct {
	// Order lists player IDs clockwise or counter-clockwise (see Orient),
	// with the anchor at index 0.
	Order []string
	// MissingPairs counts unordered pairs with no usable measurement in
	// either direction.
	MissingPairs int
	// Cost is the total length of the cycle in metres, using imputed
	// distances for missing pairs.
	Cost float64
}

// Solve computes the seating order for players from their reports.
//
//  1. Each unordered pair {a, b} gets the mean of reports[a][b] and
//     reports[b][a] when both exist, otherwise whichever exists. Negative,
//     NaN and infinite values, self-measurements and peers that aren't players
//     are ignored.
//  2. Pairs with no measurement are counted in MissingPairs and imputed as
//     1.5 × the largest observed distance.
//  3. The exact minimum-cost Hamiltonian cycle is found (Held-Karp).
//  4. The cycle is anchored and oriented with Orient.
//
// The result doesn't depend on the order of players.
func Solve(players []string, anchor string, reports Reports, previous []string) (Result, error) {
	n := len(players)
	switch {
	case n == 0:
		return Result{}, ErrNoPlayers
	case n > MaxPlayers:
		return Result{}, ErrTooManyPlayers
	}
	sorted := slices.Clone(players)
	slices.Sort(sorted)
	if len(slices.Compact(slices.Clone(sorted))) != n {
		return Result{}, ErrDuplicatePlayer
	}
	if !slices.Contains(sorted, anchor) {
		return Result{}, ErrAnchorNotFound
	}
	if n == 1 {
		return Result{Order: []string{anchor}}, nil
	}

	dist, missing, err := distanceMatrix(sorted, reports)
	if err != nil {
		return Result{}, err
	}
	tour, cost := heldKarp(dist)

	order := make([]string, n)
	for i, idx := range tour {
		order[i] = sorted[idx]
	}
	return Result{Order: Orient(order, anchor, previous), MissingPairs: missing, Cost: cost}, nil
}

// distanceMatrix symmetrizes the reports over the sorted players and imputes
// missing pairs. It returns the matrix and the number of missing pairs.
func distanceMatrix(players []string, reports Reports) ([][]float64, int, error) {
	n := len(players)
	index := make(map[string]int, n)
	for i, p := range players {
		index[p] = i
	}

	sum := make([][]float64, n)
	count := make([][]int, n)
	for i := range n {
		sum[i] = make([]float64, n)
		count[i] = make([]int, n)
	}
	for reporter, peers := range reports {
		i, ok := index[reporter]
		if !ok {
			continue
		}
		for peer, d := range peers {
			j, ok := index[peer]
			if !ok || i == j || !usable(d) {
				continue
			}
			a, b := min(i, j), max(i, j)
			sum[a][b] += d
			count[a][b]++
		}
	}

	dist := make([][]float64, n)
	for i := range n {
		dist[i] = make([]float64, n)
	}
	maxObserved, missing, observed := 0.0, 0, 0
	for a := range n {
		for b := a + 1; b < n; b++ {
			if count[a][b] == 0 {
				missing++
				dist[a][b] = math.NaN() // placeholder until imputed
				continue
			}
			d := sum[a][b] / float64(count[a][b])
			dist[a][b] = d
			maxObserved = max(maxObserved, d)
			observed++
		}
	}
	if observed == 0 {
		return nil, 0, ErrNoData
	}
	imputed := missingPairFactor * maxObserved
	for a := range n {
		for b := a + 1; b < n; b++ {
			if math.IsNaN(dist[a][b]) {
				dist[a][b] = imputed
			}
			dist[b][a] = dist[a][b]
		}
	}
	return dist, missing, nil
}

func usable(d float64) bool {
	return d >= 0 && !math.IsNaN(d) && !math.IsInf(d, 0)
}

// heldKarp returns the minimum-cost Hamiltonian cycle over dist as node
// indices starting at 0, plus its cost. O(n²·2ⁿ) time, O(n·2ⁿ) memory.
// Ties are broken toward lower indices, so the result is deterministic.
func heldKarp(dist [][]float64) ([]int, float64) {
	n := len(dist)
	if n == 2 {
		return []int{0, 1}, 2 * dist[0][1]
	}
	// Node 0 is the fixed start. Subsets are over nodes 1..n-1, with bit k-1
	// standing for node k. cost[mask][k-1] is the cheapest path from 0 that
	// visits exactly mask and ends at k.
	// Flat tables: entry (mask, k) lives at mask*m + k.
	m := n - 1
	full := 1<<m - 1
	cost := make([]float64, (full+1)*m)
	parent := make([]int8, (full+1)*m)
	for i := range cost {
		cost[i] = math.Inf(1)
		parent[i] = -1
	}
	for k := range m {
		cost[(1<<k)*m+k] = dist[0][k+1]
	}
	for mask := 1; mask <= full; mask++ {
		for k := range m {
			here := cost[mask*m+k]
			if mask&(1<<k) == 0 || math.IsInf(here, 1) {
				continue
			}
			for next := range m {
				if mask&(1<<next) != 0 {
					continue
				}
				at := (mask|1<<next)*m + next
				if c := here + dist[k+1][next+1]; c < cost[at] {
					cost[at] = c
					parent[at] = int8(k)
				}
			}
		}
	}

	best, last := math.Inf(1), 0
	for k := range m {
		if c := cost[full*m+k] + dist[k+1][0]; c < best {
			best, last = c, k
		}
	}

	tour := make([]int, 0, n)
	for mask, k := full, last; k >= 0; {
		tour = append(tour, k+1)
		prev := int(parent[mask*m+k])
		mask &^= 1 << k
		k = prev
	}
	tour = append(tour, 0)
	slices.Reverse(tour)
	return tour, best
}

// Orient rotates a cycle so anchor is at index 0 and picks one of its two
// directions:
//
//   - If previous holds the same player set, the direction that keeps the most
//     players at the same index as in previous, so a re-detect that finds the
//     same seating returns previous exactly. Ties go to previous's direction.
//   - Otherwise the canonical direction: the one whose index-1 element sorts
//     before its last element.
//
// order must contain anchor; Orient returns a new slice.
func Orient(order []string, anchor string, previous []string) []string {
	n := len(order)
	start := slices.Index(order, anchor)
	if start < 0 {
		return slices.Clone(order)
	}
	forward := append(slices.Clone(order[start:]), order[:start]...)
	if n <= 2 {
		return forward
	}
	backward := Mirror(forward)

	if sameSet(forward, previous) {
		fwdHits, bwdHits := samePositions(forward, previous), samePositions(backward, previous)
		switch {
		case fwdHits > bwdHits:
			return forward
		case bwdHits > fwdHits:
			return backward
		}
		fwdDir, bwdDir := sameDirectionEdges(forward, previous), sameDirectionEdges(backward, previous)
		switch {
		case fwdDir > bwdDir:
			return forward
		case bwdDir > fwdDir:
			return backward
		}
	}
	if forward[1] < forward[n-1] {
		return forward
	}
	return backward
}

// Mirror reverses a cycle's direction, keeping index 0 fixed:
// [A,B,C,D] → [A,D,C,B]. It returns a new slice.
func Mirror(order []string) []string {
	if len(order) == 0 {
		return []string{}
	}
	out := append([]string{order[0]}, order[1:]...)
	slices.Reverse(out[1:])
	return out
}

// EquivalentCycles reports whether a and b describe the same cycle up to
// rotation and/or reflection.
func EquivalentCycles(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	if len(a) == 0 {
		return true
	}
	start := slices.Index(b, a[0])
	if start < 0 {
		return false
	}
	n := len(a)
	forward, backward := true, true
	for i := range n {
		if a[i] != b[(start+i)%n] {
			forward = false
		}
		if a[i] != b[(start-i+n)%n] {
			backward = false
		}
	}
	return forward || backward
}

func sameSet(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	x, y := slices.Clone(a), slices.Clone(b)
	slices.Sort(x)
	slices.Sort(y)
	return slices.Equal(x, y)
}

func samePositions(a, b []string) int {
	hits := 0
	for i := range a {
		if a[i] == b[i] {
			hits++
		}
	}
	return hits
}

// sameDirectionEdges counts consecutive pairs (a[i], a[i+1]) that are also
// consecutive, in that order, in the cycle b.
func sameDirectionEdges(a, b []string) int {
	n := len(b)
	next := make(map[string]string, n)
	for i, p := range b {
		next[p] = b[(i+1)%n]
	}
	edges := 0
	for i, p := range a {
		if next[p] == a[(i+1)%n] {
			edges++
		}
	}
	return edges
}
