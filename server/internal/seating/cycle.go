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

// Orient rotates the cycle order so anchor is at index 0, then picks one of
// its two directions. It returns a new slice and does not modify its inputs.
//
// previous is the order the caller expects to see: the last order for a plain
// re-detect, or, when the caller knows two players swapped seats, the last
// order with that swap applied (Swap). If previous holds the same players as
// order and starts with anchor, Orient picks the direction that puts the most
// players at the same index as in previous. So when the detected cycle is the
// expected one, Orient returns previous exactly: after a known swap, exactly
// the two swapped players move and everyone else keeps their index.
//
// Callers must pass the expected order, not the pre-swap one, after a known
// swap. Matching the pre-swap order is ambiguous: with 3–4 players some swaps
// give the same cycle as before (it looks like nothing changed), with 5–6
// players a swap of two players seated symmetrically about the host matches
// its mirror image equally well, and when the host is one of the two, nearly
// every index shifts because indices are counted from the host.
//
// If both directions match equally many, Orient picks the one going the same
// way round as previous (more players whose next neighbour is the same as in
// previous). If that is also tied, or previous is empty, holds different
// players, or does not start with anchor, the direction is canonical: the
// element at index 1 is lexicographically smaller than the last element. The
// host never changes once the game has started, so in practice previous
// always starts with the anchor.
//
// If anchor is not in order, the rotation is skipped (order[0] stays first)
// and only the direction is chosen.
func Orient(order []string, anchor string, previous []string) []string {
	n := len(order)
	rotated := rotateTo(order, anchor)
	if n < 3 {
		return rotated // both directions are the same cycle
	}
	mirrored := Mirror(rotated)

	if len(previous) > 0 && previous[0] == rotated[0] && sameMembers(rotated, previous) {
		if r, m := sameIndex(rotated, previous), sameIndex(mirrored, previous); r != m {
			if r > m {
				return rotated
			}
			return mirrored
		}
		if r, m := sharedSuccessors(rotated, previous), sharedSuccessors(mirrored, previous); r != m {
			if r > m {
				return rotated
			}
			return mirrored
		}
	}

	if rotated[1] < rotated[n-1] {
		return rotated
	}
	return mirrored
}

// Swap returns order with players a and b exchanging seats. Everyone else
// keeps their index. If one of them is order[0] (the host, whose seat is
// index 0), the result is rotated so the host is back at index 0; the host's
// neighbours change, so the other indices shift. Swapping a player with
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
	return rotateTo(out, order[0]), nil
}

// rotateTo returns a copy of order rotated so that id is at index 0, or an
// unrotated copy if id is not in order.
func rotateTo(order []string, id string) []string {
	n := len(order)
	start := max(slices.Index(order, id), 0)
	out := make([]string, n)
	for i := range n {
		out[i] = order[(start+i)%n]
	}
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
