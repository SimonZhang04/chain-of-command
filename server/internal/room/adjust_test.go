package room

import (
	"reflect"
	"slices"
	"testing"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

// expectSameStateEverywhere returns the snapshot every connection received,
// failing if any differs (non-hosts see exactly what the host sees).
func expectSameStateEverywhere(t *testing.T, conns []*fakeConn) protocol.RoomState {
	t.Helper()
	s := expectState(t, conns[0])
	for _, c := range conns[1:] {
		if got := expectState(t, c); !reflect.DeepEqual(got, s) {
			t.Fatalf("%s got a different snapshot", c.id)
		}
	}
	return s
}

func TestSwapExchangesExactlyTwoSlots(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol", "Dan")
	before := sr.order

	// Swap two guests.
	send(sr.m, sr.conns[0], "", protocol.SwapSeats{PlayerIDA: before[1], PlayerIDB: before[3]})
	s := expectSameStateEverywhere(t, sr.conns)
	want := []string{before[0], before[3], before[2], before[1]}
	if !reflect.DeepEqual(s.Seating.Order, want) {
		t.Fatalf("after swap %v, want %v", s.Seating.Order, want)
	}

	// A swap involving the host also moves exactly two slots: no re-rotation.
	host := sr.ids[0]
	hostSlot := slices.Index(s.Seating.Order, host)
	other := s.Seating.Order[(hostSlot+2)%4]
	send(sr.m, sr.conns[0], "", protocol.SwapSeats{PlayerIDA: host, PlayerIDB: other})
	s2 := expectSameStateEverywhere(t, sr.conns)
	changed := 0
	for i := range s.Seating.Order {
		if s.Seating.Order[i] != s2.Seating.Order[i] {
			changed++
		}
	}
	if changed != 2 || s2.Seating.Order[(hostSlot+2)%4] != host || s2.Seating.Order[hostSlot] != other {
		t.Errorf("host swap: %v → %v", s.Seating.Order, s2.Seating.Order)
	}
	if s2.Version != s.Version+1 {
		t.Errorf("version %d → %d", s.Version, s2.Version)
	}
}

func TestSelfSwapIsSilent(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	send(sr.m, sr.conns[0], "", protocol.SwapSeats{PlayerIDA: sr.ids[1], PlayerIDB: sr.ids[1]})
	for _, c := range sr.conns {
		expectNothing(t, c)
	}
}

func TestSwapAllowsDisconnectedPlayersButNotWhilePaused(t *testing.T) {
	// Disconnected players may be swapped (§7.9), but any disconnect pauses
	// a started game, and the pause is checked first.
	sr := startSeating(t, "Alice", "Bob", "Carol")
	sr.m.OnDisconnect(sr.conns[2])
	sr.conns[0].take()
	sr.conns[1].take()
	send(sr.m, sr.conns[0], "p", protocol.SwapSeats{PlayerIDA: sr.ids[1], PlayerIDB: sr.ids[2]})
	expectError(t, sr.conns[0], protocol.CodeInvalidPhase, "p")
	send(sr.m, sr.conns[1], "q", protocol.MirrorSeating{}) // even a non-host: pause first
	expectError(t, sr.conns[1], protocol.CodeInvalidPhase, "q")
}

func TestMirrorTwiceRestoresOrder(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol", "Dan", "Erin")
	before := sr.order

	send(sr.m, sr.conns[0], "", protocol.MirrorSeating{})
	s := expectSameStateEverywhere(t, sr.conns)
	want := []string{before[0], before[4], before[3], before[2], before[1]}
	if !reflect.DeepEqual(s.Seating.Order, want) {
		t.Fatalf("mirror %v, want %v (index 0 fixed)", s.Seating.Order, want)
	}

	send(sr.m, sr.conns[0], "", protocol.MirrorSeating{})
	if s := expectSameStateEverywhere(t, sr.conns); !reflect.DeepEqual(s.Seating.Order, before) {
		t.Errorf("mirror twice %v, want %v", s.Seating.Order, before)
	}
}

func TestMirrorWithTwoPlayersIsSilent(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob")
	send(sr.m, sr.conns[0], "", protocol.MirrorSeating{})
	for _, c := range sr.conns {
		expectNothing(t, c)
	}
}

func TestSeatAdjustmentRejections(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	host, guest := sr.conns[0], sr.conns[1]
	swap := protocol.SwapSeats{PlayerIDA: sr.ids[1], PlayerIDB: sr.ids[2]}

	send(sr.m, guest, "s", swap)
	expectError(t, guest, protocol.CodeNotHost, "s")
	send(sr.m, guest, "m", protocol.MirrorSeating{})
	expectError(t, guest, protocol.CodeNotHost, "m")

	send(sr.m, host, "u", protocol.SwapSeats{PlayerIDA: sr.ids[1], PlayerIDB: "ghost"})
	expectError(t, host, protocol.CodeUnknownPlayer, "u")

	sr.startAttempt(t)
	send(sr.m, host, "d1", swap)
	expectError(t, host, protocol.CodeDetectionInProgress, "d1")
	send(sr.m, host, "d2", protocol.MirrorSeating{})
	expectError(t, host, protocol.CodeDetectionInProgress, "d2")

	// In the lobby both are invalid_phase.
	m := newTestManager(t, defaultTestConfig)
	_, conns := setupRoom(t, m, "Alice", "Bob", "Carol")
	send(m, conns[0], "l1", protocol.SwapSeats{PlayerIDA: "a", PlayerIDB: "b"})
	expectError(t, conns[0], protocol.CodeInvalidPhase, "l1")
	send(m, conns[0], "l2", protocol.MirrorSeating{})
	expectError(t, conns[0], protocol.CodeInvalidPhase, "l2")
}

func TestRedetectAfterSwapKeepsTheSwap(t *testing.T) {
	// The real seats match the order after the swap, so re-detecting returns
	// that order exactly (previous = the post-swap order, PR #42).
	sr := startSeating(t, "Alice", "Bob", "Carol", "Dan", "Erin")
	send(sr.m, sr.conns[0], "", protocol.SwapSeats{PlayerIDA: sr.order[1], PlayerIDB: sr.order[3]})
	swapped := expectSameStateEverywhere(t, sr.conns).Seating.Order

	dist := circle(swapped)
	id := sr.startAttempt(t)
	for i, c := range sr.conns {
		send(sr.m, c, "", report(id, sr.ids[i], dist))
	}
	s := expectSameStateEverywhere(t, sr.conns)
	if !reflect.DeepEqual(s.Seating.Order, swapped) {
		t.Errorf("re-detect after swap: %v, want %v", s.Seating.Order, swapped)
	}
}
