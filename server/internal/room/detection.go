package room

import (
	"log/slog"
	"sort"
	"time"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/seating"
)

// Seat detection (PROTOCOL.md §7.5–§7.8, §8; #8). The host's Detect seats
// button starts an attempt; phones swap NearbyInteraction tokens through the
// server, range for windowMs and report median distances; the attempt
// completes when every expected reporter has reported or on a timeout, and
// the seating solver (#7) produces the new order.
//
// The attempt logic lives in its own type so Milestone 2's swap phase can
// reuse it outside phase seating.

// maxReportedDistance is the upper bound for a usable distance (§7.8).
const maxReportedDistance = 20.0

// detectionAttempt is one running attempt. Room.attempt is nil when none is
// running.
type detectionAttempt struct {
	id        int
	expected  map[string]bool // player IDs still expected to report
	reports   map[string]rangingEntry
	startedAt time.Time
	stopTimer func() bool
}

// rangingEntry is one player's stored report.
type rangingEntry struct {
	supported bool
	distances map[string]float64 // peer ID → metres (validated)
	// accepted holds the validated measurements as reported, for the
	// diagnostic DetectionState.Reports.
	accepted []protocol.Measurement
}

// hasData reports whether the entry contributes at least one distance.
func (e rangingEntry) hasData() bool { return e.supported && len(e.distances) > 0 }

// inGameRejected sends invalid_phase if p can't issue an in-game seating
// command right now (wrong phase, or the game is paused), and reports
// whether it did.
func (r *Room) inGameRejected(p *player, requestID string) bool {
	if r.phase != PhaseSeating {
		sendError(p.conn, protocol.CodeInvalidPhase, "That command is only valid during seating.", requestID)
		return true
	}
	if r.paused() {
		sendError(p.conn, protocol.CodeInvalidPhase, pausedMessage, requestID)
		return true
	}
	return false
}

func (r *Room) handleSeatingReady(p *player, requestID string) {
	if r.inGameRejected(p, requestID) {
		return
	}
	for _, id := range r.seating.readyPlayerIDs {
		if id == p.id {
			return // already ready: no-op, no broadcast
		}
	}
	r.seating.readyPlayerIDs = append(r.seating.readyPlayerIDs, p.id)
	r.version++
	r.broadcast(nil)
}

func (r *Room) handleStartDetection(p *player, requestID string) {
	// While paused, every in-game command is rejected for the pause first
	// (§7.3), whoever sends it.
	if r.phase == PhaseSeating && r.paused() {
		sendError(p.conn, protocol.CodeInvalidPhase, pausedMessage, requestID)
		return
	}
	if p.id != r.hostID {
		sendError(p.conn, protocol.CodeNotHost, "Only the host can start seat detection.", requestID)
		return
	}
	if r.inGameRejected(p, requestID) {
		return
	}
	if r.attempt != nil {
		sendError(p.conn, protocol.CodeDetectionInProgress, "Seat detection is already running.", requestID)
		return
	}

	id := r.seating.detection.AttemptID + 1
	a := &detectionAttempt{
		id:        id,
		expected:  make(map[string]bool),
		reports:   make(map[string]rangingEntry),
		startedAt: time.Now(),
	}
	for _, q := range r.players {
		if q.connected {
			a.expected[q.id] = true
		}
	}
	a.stopTimer = r.manager.afterFunc(r.cfg.DetectionTimeout, func() {
		r.call(func() { r.detectionTimedOut(id) })
	})
	r.attempt = a
	r.seating.detection = protocol.DetectionState{
		Status:    protocol.DetectionDetecting,
		AttemptID: id,
		WindowMs:  int(r.cfg.DetectionWindow.Milliseconds()),
	}
	r.version++
	r.broadcast(nil)
}

func (r *Room) handleNiToken(p *player, requestID string, t protocol.ClientNiToken) {
	if r.inGameRejected(p, requestID) {
		return
	}
	if r.attempt == nil || t.AttemptID != r.attempt.id {
		sendError(p.conn, protocol.CodeStaleAttempt, "That detection attempt isn't running.", requestID)
		return
	}
	target := r.playerByID(t.ToPlayerID)
	if target == nil || !target.connected || target == p {
		sendError(p.conn, protocol.CodeUnknownPlayer, "That player can't receive a token.", requestID)
		return
	}
	target.conn.Send(protocol.Message{Payload: protocol.ServerNiToken{
		AttemptID:    t.AttemptID,
		FromPlayerID: p.id,
		Token:        t.Token,
	}})
}

func (r *Room) handleRangingReport(p *player, requestID string, rep protocol.RangingReport) {
	if r.inGameRejected(p, requestID) {
		return
	}
	if rep.AttemptID != r.seating.detection.AttemptID {
		sendError(p.conn, protocol.CodeStaleAttempt, "That detection attempt isn't the current one.", requestID)
		return
	}
	a := r.attempt
	if a == nil {
		return // late report for the attempt that just finished: ignored
	}
	if _, done := a.reports[p.id]; done {
		return // only the first report per player counts
	}
	entry := rangingEntry{supported: rep.Supported, distances: map[string]float64{}}
	if rep.Supported {
		for _, m := range rep.Measurements {
			peer := r.playerByID(m.PeerID)
			if peer == nil || peer == p || !(m.DistanceMeters > 0 && m.DistanceMeters <= maxReportedDistance) || m.SampleCount < 1 {
				continue
			}
			if _, dup := entry.distances[m.PeerID]; !dup {
				entry.distances[m.PeerID] = m.DistanceMeters
				entry.accepted = append(entry.accepted, m)
			}
		}
	}
	a.reports[p.id] = entry
	r.completeIfAllReported()
}

// detectionPlayerGone removes a player who left or dropped from the
// expected reporters, so they don't hold up early completion.
func (r *Room) detectionPlayerGone(p *player) {
	if r.attempt == nil {
		return
	}
	delete(r.attempt.expected, p.id)
	r.completeIfAllReported()
}

func (r *Room) completeIfAllReported() {
	a := r.attempt
	if a == nil {
		return
	}
	for id := range a.expected {
		if _, ok := a.reports[id]; !ok {
			return
		}
	}
	r.completeDetection("all reported")
}

func (r *Room) detectionTimedOut(id int) {
	if r.attempt != nil && r.attempt.id == id {
		r.completeDetection("timeout")
	}
}

// completeDetection solves the seating from the reports received, updates
// seating.detection (and order, on success) and broadcasts.
func (r *Room) completeDetection(trigger string) {
	a := r.attempt
	r.attempt = nil
	if a.stopTimer != nil {
		a.stopTimer()
	}

	reports := seating.Reports{}
	reporters := 0
	for id, e := range a.reports {
		if e.hasData() {
			reporters++
			reports[id] = e.distances
		}
	}

	d := protocol.DetectionState{
		AttemptID: a.id,
		WindowMs:  r.seating.detection.WindowMs,
	}
	outcome := ""
	switch {
	case reporters < 2:
		d.Status = protocol.DetectionFailed
		d.FailureReason = protocol.FailureInsufficientData
		outcome = d.FailureReason
	default:
		res, err := seating.Solve(r.seating.order, reports, r.seating.order)
		if err != nil {
			d.Status = protocol.DetectionFailed
			d.FailureReason = protocol.FailureSolverError
			outcome = d.FailureReason + ": " + err.Error()
			break
		}
		r.seating.order = res.Order
		d.Status = protocol.DetectionComplete
		d.MissingPairs = new(res.MissingPairs)
		outcome = "complete"
	}
	d.Reports = detectionReports(a.reports)
	r.seating.detection = d

	missing := -1
	if d.MissingPairs != nil {
		missing = *d.MissingPairs
	}
	r.manager.logger.Info("detection attempt finished",
		slog.String("room", r.code),
		slog.Int("attempt", a.id),
		slog.String("trigger", trigger),
		slog.String("outcome", outcome),
		slog.Int("players", len(r.seating.order)),
		slog.Int("reports", len(a.reports)),
		slog.Int("data_reporters", reporters),
		slog.Int("missing_pairs", missing),
		slog.Duration("duration", time.Since(a.startedAt)),
	)
	r.version++
	r.broadcast(nil)
}

// detectionReports lists every received report for DetectionState.Reports,
// sorted by player ID, each with its measurements sorted by peer ID.
func detectionReports(entries map[string]rangingEntry) []protocol.DetectionReport {
	if len(entries) == 0 {
		return nil
	}
	out := make([]protocol.DetectionReport, 0, len(entries))
	for id, e := range entries {
		ms := append([]protocol.Measurement{}, e.accepted...)
		sort.Slice(ms, func(i, j int) bool { return ms[i].PeerID < ms[j].PeerID })
		out = append(out, protocol.DetectionReport{PlayerID: id, Supported: e.supported, Measurements: ms})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].PlayerID < out[j].PlayerID })
	return out
}

// stopDetection cancels a running attempt's timer (room destroyed).
func (r *Room) stopDetection() {
	if r.attempt != nil && r.attempt.stopTimer != nil {
		r.attempt.stopTimer()
	}
	r.attempt = nil
}
