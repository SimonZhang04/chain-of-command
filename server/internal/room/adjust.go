package room

import (
	"slices"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/seating"
)

// Host seat adjustments (PROTOCOL.md §7.9, §7.10; #9). Rotation is not a
// server command: each phone rotates its own view (architecture §6). Both
// commands change only the players they move, because every phone's local
// rotation is relative to the seat slots; the host is a player like any other.

// seatAdjustRejected applies the shared checks for host seating commands, in
// the protocol's order: pause first (§5), then not_host, invalid_phase and
// detection_in_progress. It sends the error and reports whether it did.
func (r *Room) seatAdjustRejected(p *player, requestID string) bool {
	if r.phase == PhaseSeating && r.paused() {
		sendError(p.conn, protocol.CodeInvalidPhase, pausedMessage, requestID)
		return true
	}
	if p.id != r.hostID {
		sendError(p.conn, protocol.CodeNotHost, "Only the host can change the seating.", requestID)
		return true
	}
	if r.inGameRejected(p, requestID) {
		return true
	}
	if r.attempt != nil {
		sendError(p.conn, protocol.CodeDetectionInProgress, "Wait for seat detection to finish.", requestID)
		return true
	}
	return false
}

func (r *Room) handleSwapSeats(p *player, requestID string, s protocol.SwapSeats) {
	if r.seatAdjustRejected(p, requestID) {
		return
	}
	order, err := seating.Swap(r.seating.order, s.PlayerIDA, s.PlayerIDB)
	if err != nil {
		sendError(p.conn, protocol.CodeUnknownPlayer, "Both players must be in the seating.", requestID)
		return
	}
	if s.PlayerIDA == s.PlayerIDB {
		return // no-op, no broadcast
	}
	r.seating.order = order
	r.version++
	r.broadcast(nil)
}

func (r *Room) handleMirrorSeating(p *player, requestID string) {
	if r.seatAdjustRejected(p, requestID) {
		return
	}
	order := seating.Mirror(r.seating.order)
	if slices.Equal(order, r.seating.order) {
		return // n ≤ 2: nothing changes, no broadcast
	}
	r.seating.order = order
	r.version++
	r.broadcast(nil)
}
