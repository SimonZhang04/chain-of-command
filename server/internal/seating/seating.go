// Package seating computes the seating order around a table from pairwise
// UWB distances (docs/architecture.md §6 and §7, issue #7).
//
// # Why the shortest closed tour is the seating order
//
// Players sit around a table, so their positions are in convex position (each
// is a vertex of the convex hull of all positions). For points in convex
// position, the minimum-cost Hamiltonian cycle (the shortest closed tour that
// visits every point once) is exactly the order around the hull: any other
// tour has two crossing edges, and uncrossing them strictly shortens it
// (triangle inequality). With at most MaxPlayers players the cycle can be
// found exactly with the Held-Karp dynamic program, which needs only
// distances, not directions.
//
// # Rotation and reflection
//
// Distances fix the cycle only up to rotation (where the list starts) and
// reflection (clockwise versus counter-clockwise): mirroring every position
// changes no distance. The solver removes the rotation by putting the anchor
// (the host) at index 0, and picks a direction either to match the expected
// order (the previous one, or the previous one with a known swap applied; see
// Orient and Swap) or, without one, by a canonical rule. It cannot know the
// true direction; the host corrects it with the Mirror control (#9/#18).
//
// The package is pure: no I/O, no global mutable state, and the same inputs
// always produce the same output (independent of map iteration order and of
// the order of the players slice).
package seating

import (
	"errors"
	"fmt"
	"math"
	"math/bits"
	"slices"
)

// MaxPlayers is the largest room the solver accepts. It matches
// config.MaxPlayersLimit: Held-Karp is O(n²·2ⁿ), so 16 players take a few
// milliseconds while each extra player doubles time and memory.
const MaxPlayers = 16

// missingPairFactor scales the largest observed distance to get the distance
// imputed for a pair with no measurement in either direction. Being longer
// than every real distance discourages unknown pairs from being adjacent.
const missingPairFactor = 1.5

// Reports holds every device's measured distances: reporter ID → peer ID →
// distance in metres.
type Reports map[string]map[string]float64

// Result is the outcome of Solve.
type Result struct {
	// Order lists every player around the table, anchor at index 0.
	Order []string
	// MissingPairs counts unordered pairs with no usable measurement in
	// either direction; their distances were imputed.
	MissingPairs int
	// Cost is the length of the chosen cycle in metres, using symmetrised
	// and imputed distances.
	Cost float64
	// MatchesPrevious reports whether the detected seating is the same
	// cycle as previous (up to rotation and reflection). Order then equals
	// previous exactly, provided previous starts with the anchor. After a
	// known swap, pass Swap(last, a, b) as previous: false means the players
	// are not seated as expected. With 5 or more players every single swap
	// changes the cycle, so true confirms the swap happened. With 3–4
	// players some swaps give the same cycle as before (e.g. diagonal
	// players at a 4-player table), and detection cannot tell them apart.
	MatchesPrevious bool
}

var (
	// ErrNoPlayers is returned when players is empty.
	ErrNoPlayers = errors.New("seating: no players")
	// ErrTooManyPlayers is returned when there are more than MaxPlayers players.
	ErrTooManyPlayers = errors.New("seating: too many players")
	// ErrDuplicatePlayer is returned when a player ID appears twice in players.
	ErrDuplicatePlayer = errors.New("seating: duplicate player")
	// ErrAnchorNotFound is returned when the anchor is not one of the players.
	ErrAnchorNotFound = errors.New("seating: anchor is not a player")
	// ErrUnknownPlayer is returned by Swap when a player is not in the order.
	ErrUnknownPlayer = errors.New("seating: unknown player")
	// ErrNoData is returned when there are at least two players but no usable
	// distance between any of them.
	ErrNoData = errors.New("seating: no distance data")
)

// Solve computes the seating order of players from reports.
//
// Steps:
//  1. Symmetrise each unordered pair {a, b}: the mean of reports[a][b] and
//     reports[b][a] if both are usable, otherwise the one that is. Negative,
//     NaN and infinite values, self-measurements, and reporters or peers not
//     in players are ignored.
//  2. Impute each missing pair (no usable value in either direction) as
//     1.5 × the largest symmetrised distance, counting it in MissingPairs.
//  3. Find the exact minimum-cost Hamiltonian cycle (Held-Karp).
//  4. Rotate the cycle so anchor is at index 0 and choose its direction
//     with Orient(cycle, anchor, previous).
//
// previous is the expected order: the last order for a plain re-detect, or
// Swap(last, a, b) after a known swap (see Orient for why the pre-swap order
// must not be passed). anchor must be in players. previous may be nil. With one player the result
// is just that player; with two or more players and no usable distance at all
// Solve returns ErrNoData.
func Solve(players []string, anchor string, reports Reports, previous []string) (Result, error) {
	n := len(players)
	switch {
	case n == 0:
		return Result{}, ErrNoPlayers
	case n > MaxPlayers:
		return Result{}, fmt.Errorf("%w: %d > %d", ErrTooManyPlayers, n, MaxPlayers)
	}

	// Sort a copy so the solve does not depend on the caller's order.
	ids := slices.Clone(players)
	slices.Sort(ids)
	for i := 1; i < n; i++ {
		if ids[i] == ids[i-1] {
			return Result{}, fmt.Errorf("%w: %q", ErrDuplicatePlayer, ids[i])
		}
	}
	if _, found := slices.BinarySearch(ids, anchor); !found {
		return Result{}, fmt.Errorf("%w: %q", ErrAnchorNotFound, anchor)
	}
	if n == 1 {
		return Result{Order: ids, MatchesPrevious: slices.Equal(previous, ids)}, nil
	}

	dist, missing, err := distanceMatrix(ids, reports)
	if err != nil {
		return Result{}, err
	}

	var cycle []int
	var cost float64
	if n == 2 {
		cycle, cost = []int{0, 1}, 2*dist[1]
	} else {
		cycle, cost = heldKarp(n, dist)
	}

	order := make([]string, n)
	for i, idx := range cycle {
		order[i] = ids[idx]
	}
	return Result{
		Order:           Orient(order, anchor, previous),
		MissingPairs:    missing,
		Cost:            cost,
		MatchesPrevious: len(previous) == n && EquivalentCycles(order, previous),
	}, nil
}

// distanceMatrix builds the symmetric n×n matrix (row-major) of symmetrised
// distances between the sorted ids, imputing missing pairs.
func distanceMatrix(ids []string, reports Reports) (dist []float64, missing int, err error) {
	n := len(ids)
	dist = make([]float64, n*n)
	known := make([]bool, n*n)
	maxObserved := 0.0
	observed := 0
	for i := 0; i < n; i++ {
		for j := i + 1; j < n; j++ {
			ab, okAB := usable(reports, ids[i], ids[j])
			ba, okBA := usable(reports, ids[j], ids[i])
			var d float64
			switch {
			case okAB && okBA:
				d = (ab + ba) / 2
			case okAB:
				d = ab
			case okBA:
				d = ba
			default:
				missing++
				continue
			}
			observed++
			maxObserved = max(maxObserved, d)
			dist[i*n+j], dist[j*n+i] = d, d
			known[i*n+j], known[j*n+i] = true, true
		}
	}
	if observed == 0 {
		return nil, 0, ErrNoData
	}
	imputed := missingPairFactor * maxObserved
	for i := 0; i < n; i++ {
		for j := 0; j < n; j++ {
			if i != j && !known[i*n+j] {
				dist[i*n+j] = imputed
			}
		}
	}
	return dist, missing, nil
}

// usable returns reports[from][to] if it is present, finite and non-negative.
func usable(reports Reports, from, to string) (float64, bool) {
	d, ok := reports[from][to]
	if !ok || math.IsNaN(d) || math.IsInf(d, 0) || d < 0 {
		return 0, false
	}
	return d, true
}

// heldKarp returns a minimum-cost Hamiltonian cycle over nodes 0..n-1
// (3 ≤ n ≤ MaxPlayers) for the row-major distance matrix dist, starting at
// node 0, and its cost.
//
// Node 0 is fixed as the start, so the table covers subsets of the other
// m = n-1 nodes: best[mask*m+j] is the cheapest path that leaves node 0,
// visits exactly the nodes in mask and ends at node j+1 (bit j of mask).
// At n = 16 that is 2^15 × 15 float64 (3.75 MiB) plus a uint8 parent table
// (0.47 MiB). Ties keep the first candidate found, so the result is
// deterministic.
func heldKarp(n int, dist []float64) ([]int, float64) {
	m := n - 1
	full := 1<<m - 1
	best := make([]float64, (full+1)*m)
	parent := make([]uint8, (full+1)*m)
	for i := range best {
		best[i] = math.Inf(1)
	}
	for j := 0; j < m; j++ {
		best[(1<<j)*m+j] = dist[j+1] // dist[0][j+1]
	}

	// Extend every path by one unvisited node. Iterating set bits directly
	// (rather than testing all m) halves the work.
	for mask := 1; mask < full; mask++ {
		row := best[mask*m : mask*m+m]
		for in := uint(mask); in != 0; in &= in - 1 {
			j := bits.TrailingZeros(in)
			cur := row[j]
			dj := dist[(j+1)*n+1 : (j+1)*n+n] // dj[k] = dist[j+1][k+1]
			for out := uint(full &^ mask); out != 0; out &= out - 1 {
				k := bits.TrailingZeros(out)
				idx := (mask|1<<k)*m + k
				if c := cur + dj[k]; c < best[idx] {
					best[idx] = c
					parent[idx] = uint8(j)
				}
			}
		}
	}

	last, cost := 0, math.Inf(1)
	for j := 0; j < m; j++ {
		if c := best[full*m+j] + dist[(j+1)*n]; c < cost { // + dist[j+1][0]
			last, cost = j, c
		}
	}

	cycle := make([]int, n)
	mask, j := full, last
	for pos := n - 1; pos >= 1; pos-- {
		cycle[pos] = j + 1
		prev := int(parent[mask*m+j])
		mask &^= 1 << j
		j = prev
	}
	return cycle, cost
}
