package room

import (
	"fmt"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

// Phase is a room's game phase, sent as RoomState.phase.
type Phase string

// Milestone 1 phases.
const (
	PhaseLobby   Phase = protocol.PhaseLobby
	PhaseSeating Phase = protocol.PhaseSeating
)

// transitions is the phase state machine: the phases reachable from each
// phase. Every pair not listed is rejected. See "Adding a new phase" in
// docs/architecture.md.
var transitions = map[Phase][]Phase{
	PhaseLobby: {PhaseSeating},
}

// enterHooks initialise per-phase state when a room enters a phase. They
// run inside transitionTo, before version is bumped and the snapshot is
// broadcast.
var enterHooks = map[Phase]func(r *Room){
	PhaseSeating: (*Room).enterSeating,
}

// CanTransition reports whether the state machine allows from → to.
func CanTransition(from, to Phase) bool {
	for _, p := range transitions[from] {
		if p == to {
			return true
		}
	}
	return false
}

// transitionTo is the ONLY code allowed to change r.phase. (Room.phase is
// unexported, and TestPhaseAssignedOnlyInTransitionTo fails if any other
// function in this package assigns it; reviewers should reject workarounds.)
// It validates the move, runs the new phase's enter hook, bumps version and
// broadcasts room_state to every connected player.
func (r *Room) transitionTo(to Phase) error {
	if !CanTransition(r.phase, to) {
		return fmt.Errorf("room %s: invalid phase transition %s → %s", r.code, r.phase, to)
	}
	if hook := enterHooks[to]; hook != nil {
		hook(r)
	}
	r.phase = to
	r.version++
	r.broadcast(nil)
	return nil
}

// enterSeating initialises seating: everyone in join order (an arbitrary
// first assignment of seat slots; no player is pinned to an index), nobody
// ready, and no detection attempt yet.
func (r *Room) enterSeating() {
	order := make([]string, len(r.players))
	for i, p := range r.players {
		order[i] = p.id
	}
	r.seating = &seatingState{
		order:          order,
		readyPlayerIDs: []string{},
		detection: protocol.DetectionState{
			Status:    protocol.DetectionPending,
			AttemptID: 0,
			WindowMs:  int(r.cfg.DetectionWindow.Milliseconds()),
		},
	}
}

// seatingState is the room's seating section (PROTOCOL.md §4.3), present
// from phase seating on.
type seatingState struct {
	order          []string
	readyPlayerIDs []string
	detection      protocol.DetectionState
}

func (s *seatingState) snapshot() *protocol.SeatingState {
	d := s.detection
	if d.MissingPairs != nil {
		d.MissingPairs = new(*d.MissingPairs)
	}
	if d.Reports != nil {
		reports := make([]protocol.DetectionReport, len(d.Reports))
		for i, rep := range d.Reports {
			rep.Measurements = append([]protocol.Measurement{}, rep.Measurements...)
			reports[i] = rep
		}
		d.Reports = reports
	}
	return &protocol.SeatingState{
		Order:          append([]string{}, s.order...),
		ReadyPlayerIDs: append([]string{}, s.readyPlayerIDs...),
		Detection:      d,
	}
}
