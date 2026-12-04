package seating

import (
	"fmt"
	"slices"
)

// EquivalentCycles reports whether a and b describe the same cycle up to
// rotation and/or reflection, that is, the same seating with the same
// neighbours for everyone.
func EquivalentCycles(a, b []string) bool {
	n := len(a)
	if n != len(b) {
		return false
	}
	if n == 0 {
		return true
	}
	for start := 0; start < n; start++ {
		if b[start] != a[0] {
			continue
		}
		forward, backward := true, true
		for i := 0; i < n && (forward || backward); i++ {
			if a[i] != b[(start+i)%n] {
				forward = false
			}
			if a[i] != b[(start-i+n)%n] {
				backward = false
			}
		}
		if forward || backward {
			return true
		}
	}
	return false
}

// Mirror reverses the direction of order while keeping index 0 fixed:
// [A,B,C,D] → [A,D,C,B]. It returns a new slice; Mirror(Mirror(x)) equals x.
func Mirror(order []string) []string {
	n := len(order)
	out := make([]string, n)
	if n == 0 {
		return out
	}
	out[0] = order[0]
	for i := 1; i < n; i++ {
		out[i] = order[n-i]
	}
	return out
}

// Orient picks where the cycle order starts and which way it runs, and
// returns it as a new slice. It does not modify its inputs.
//
// Indices in an order are seat slots: stable positions around the table. No
// player, the host included, is special; every phone's local rotation is
// relative to the slots (docs/architecture.md §6). So a new detection must
// line up with the slots of the order before it.
//
// previous is the order the caller expects to see: the last order for a plain
// re-detect, or, when the caller knows two players swapped seats, the last
// order with that swap applied (Swap). If previous holds the same players,
// Orient tries every rotation and both directions of order and picks the one
// that puts the most players at the same index as in previous. When the
// detected cycle is the expected one, Orient therefore returns previous
// exactly: after a known swap only the two swapped players change slot, and
// everyone else, the host included, keeps theirs.
//
// Callers must pass the expected order, not the pre-swap one, after a known
// swap: distances cannot tell a seating from its mirror image, so matching the
// pre-swap order can pick the mirror image of a different swap.
//
// Ties go to the candidate running the same way round as previous (more
// players whose next neighbour is the same), then to the lexicographically
// smallest candidate. With previous empty or holding different players, the
// result is canonical: the lexicographically smallest ID at index 0, and the
// smaller of its two neighbours at index 1.
func Orient(order []string, previous []string) []string {
	n := len(order)
	if n == 0 {
		return []string{}
	}
	candidates := make([][]string, 0, 2*n)
	for _, dir := range [][]string{order, reversed(order)} {
		for r := 0; r < n; r++ {
			candidates = append(candidates, rotateBy(dir, r))
		}
	}

	if len(previous) == n && sameMembers(order, previous) {
		best := candidates[0]
		bestSame, bestSucc := sameIndex(best, previous), sharedSuccessors(best, previous)
		for _, c := range candidates[1:] {
			same, succ := sameIndex(c, previous), sharedSuccessors(c, previous)
			if same > bestSame ||
				same == bestSame && succ > bestSucc ||
				same == bestSame && succ == bestSucc && slices.Compare(c, best) < 0 {
				best, bestSame, bestSucc = c, same, succ
			}
		}
		return best
	}

	// Canonical: smallest ID first, then its smaller neighbour.
	start := slices.Index(order, slices.Min(order))
	out := rotateBy(order, start)
	if n >= 3 && out[1] > out[n-1] {
		out = Mirror(out)
	}
	return out
}

// Swap returns order with players a and b exchanging seat slots. Every other
// player, the host included, keeps their index. Swapping a player with
// themselves returns a copy of order. Swap does not modify order.
//
// Use the result as previous for Solve or Orient when re-detecting after a
// known swap, so the detected order is returned exactly when it agrees.
func Swap(order []string, a, b string) ([]string, error) {
	i, j := slices.Index(order, a), slices.Index(order, b)
	if i < 0 {
		return nil, fmt.Errorf("%w: %q", ErrUnknownPlayer, a)
	}
	if j < 0 {
		return nil, fmt.Errorf("%w: %q", ErrUnknownPlayer, b)
	}
	out := slices.Clone(order)
	out[i], out[j] = out[j], out[i]
	return out, nil
}

// rotateBy returns a copy of order starting at index k.
func rotateBy(order []string, k int) []string {
	n := len(order)
	out := make([]string, n)
	for i := range n {
		out[i] = order[(k+i)%n]
	}
	return out
}

// reversed returns a reversed copy of order.
func reversed(order []string) []string {
	out := slices.Clone(order)
	slices.Reverse(out)
	return out
}

// sameMembers reports whether a and b hold the same multiset of IDs.
func sameMembers(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	count := make(map[string]int, len(a))
	for _, id := range a {
		count[id]++
	}
	for _, id := range b {
		if count[id] == 0 {
			return false
		}
		count[id]--
	}
	return true
}

// sameIndex counts the indices at which a and b hold the same ID.
func sameIndex(a, b []string) int {
	same := 0
	for i := range a {
		if a[i] == b[i] {
			same++
		}
	}
	return same
}

// sharedSuccessors counts the players whose next neighbour (next index,
// wrapping) is the same in order as in previous.
func sharedSuccessors(order, previous []string) int {
	n := len(previous)
	next := make(map[string]string, n)
	for i, id := range previous {
		next[id] = previous[(i+1)%n]
	}
	shared := 0
	for i, id := range order {
		if next[id] == order[(i+1)%n] {
			shared++
		}
	}
	return shared
}
