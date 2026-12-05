package room

import (
	"math"
	"math/rand/v2"
	"reflect"
	"sort"
	"strings"
	"testing"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/seating"
)

// seatingRoom is a started game: phase seating, everyone's inbox cleared.
type seatingRoom struct {
	m     *Manager
	conns []*fakeConn
	ids   []string // player IDs, in join order (index matches conns)
	order []string // seating.order after start_game
}

func startSeating(t *testing.T, names ...string) seatingRoom {
	t.Helper()
	m := newTestManager(t, defaultTestConfig)
	_, conns := setupRoom(t, m, names...)
	send(m, conns[0], "", protocol.StartGame{})
	s := expectState(t, conns[1])
	for _, c := range conns {
		c.take()
	}
	ids := make([]string, len(s.Players))
	for i, p := range s.Players {
		ids[i] = p.ID
	}
	return seatingRoom{m: m, conns: conns, ids: ids, order: s.Seating.Order}
}

// startAttempt has the host start detection and returns the attempt ID.
func (sr seatingRoom) startAttempt(t *testing.T) int {
	t.Helper()
	send(sr.m, sr.conns[0], "", protocol.StartDetection{})
	s := expectState(t, sr.conns[0])
	for _, c := range sr.conns[1:] {
		if got := expectState(t, c); !reflect.DeepEqual(got, s) {
			t.Fatal("start snapshots differ")
		}
	}
	if s.Seating.Detection.Status != protocol.DetectionDetecting {
		t.Fatalf("detection %+v, want detecting", s.Seating.Detection)
	}
	return s.Seating.Detection.AttemptID
}

// circle places the players (in seat order) evenly on a 0.8 m circle and
// returns exact distances between every pair.
func circle(seatOrder []string) map[string]map[string]float64 {
	n := len(seatOrder)
	d := map[string]map[string]float64{}
	for i, a := range seatOrder {
		d[a] = map[string]float64{}
		for j, b := range seatOrder {
			if i != j {
				d[a][b] = 2 * 0.8 * math.Sin(math.Pi*math.Abs(float64(i-j))/float64(n))
			}
		}
	}
	return d
}

func report(attempt int, from string, dist map[string]map[string]float64) protocol.RangingReport {
	r := protocol.RangingReport{AttemptID: attempt, Supported: true}
	for peer, m := range dist[from] {
		r.Measurements = append(r.Measurements, protocol.Measurement{PeerID: peer, DistanceMeters: m, SampleCount: 10})
	}
	return r
}

func TestSeatingReadyIsDisplayOnly(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	alice, bob, carol := sr.conns[0], sr.conns[1], sr.conns[2]

	send(sr.m, bob, "", protocol.SeatingReady{})
	s := expectState(t, alice)
	expectState(t, bob)
	expectState(t, carol)
	if !reflect.DeepEqual(s.Seating.ReadyPlayerIDs, []string{sr.ids[1]}) {
		t.Errorf("readyPlayerIds %v", s.Seating.ReadyPlayerIDs)
	}

	send(sr.m, bob, "", protocol.SeatingReady{}) // repeat: no-op, no broadcast
	expectNothing(t, alice)
	expectNothing(t, bob)

	send(sr.m, alice, "", protocol.SeatingReady{})
	send(sr.m, carol, "", protocol.SeatingReady{})
	for _, c := range sr.conns {
		c.take()
	}
	// Everyone ready doesn't start anything.
	if pendingDetection(sr.m) != 0 {
		t.Error("all-ready started a detection attempt")
	}

	// Detect seats works whether or not everyone is ready (checked here
	// with everyone ready, and below with nobody ready).
	if id := sr.startAttempt(t); id != 1 {
		t.Errorf("first attemptId %d", id)
	}
	other := startSeating(t, "Dan", "Erin")
	other.startAttempt(t)
}

func TestTokenRelay(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	alice, bob, carol := sr.conns[0], sr.conns[1], sr.conns[2]
	id := sr.startAttempt(t)

	send(sr.m, alice, "t1", protocol.ClientNiToken{AttemptID: id, ToPlayerID: sr.ids[1], Token: "AAEC"})
	msg := only(t, bob)
	tok, ok := msg.Payload.(protocol.ServerNiToken)
	if !ok || tok.FromPlayerID != sr.ids[0] || tok.AttemptID != id || tok.Token != "AAEC" {
		t.Fatalf("Bob got %+v", msg.Payload)
	}
	expectNothing(t, alice)
	expectNothing(t, carol)

	send(sr.m, alice, "t2", protocol.ClientNiToken{AttemptID: id + 1, ToPlayerID: sr.ids[1], Token: "AAEC"})
	expectError(t, alice, protocol.CodeStaleAttempt, "t2")
	send(sr.m, alice, "t3", protocol.ClientNiToken{AttemptID: id, ToPlayerID: "nobody", Token: "AAEC"})
	expectError(t, alice, protocol.CodeUnknownPlayer, "t3")
	send(sr.m, alice, "t4", protocol.ClientNiToken{AttemptID: id, ToPlayerID: sr.ids[0], Token: "AAEC"})
	expectError(t, alice, protocol.CodeUnknownPlayer, "t4") // to self
	expectNothing(t, bob)
}

func TestTokenBeforeAnyAttemptIsStale(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob")
	send(sr.m, sr.conns[0], "t", protocol.ClientNiToken{AttemptID: 0, ToPlayerID: sr.ids[1], Token: "AAEC"})
	expectError(t, sr.conns[0], protocol.CodeStaleAttempt, "t")
}

func TestEarlyCompletionSolvesSimulatedGeometry(t *testing.T) {
	names := []string{"Alice", "Bob", "Carol", "Dan", "Erin"}
	sr := startSeating(t, names...)
	// The real seats are a shuffle of join order.
	truth := append([]string(nil), sr.ids...)
	rand.New(rand.NewPCG(7, 7)).Shuffle(len(truth), func(i, j int) { truth[i], truth[j] = truth[j], truth[i] })
	dist := circle(truth)
	id := sr.startAttempt(t)

	for i, c := range sr.conns {
		send(sr.m, c, "", report(id, sr.ids[i], dist))
		if i < len(sr.conns)-1 {
			expectNothing(t, sr.conns[0]) // no broadcast until everyone reported
		}
	}
	s := expectState(t, sr.conns[0])
	for _, c := range sr.conns[1:] {
		expectState(t, c)
	}
	d := s.Seating.Detection
	if d.Status != protocol.DetectionComplete || d.AttemptID != id || d.MissingPairs == nil || *d.MissingPairs != 0 {
		t.Fatalf("detection %+v", d)
	}
	if !seating.EquivalentCycles(s.Seating.Order, truth) {
		t.Errorf("order %v, want equivalent to %v", s.Seating.Order, truth)
	}
	if pendingDetection(sr.m) != 0 {
		t.Error("timeout not cancelled after early completion")
	}
}

func TestTimeoutWithPartialReports(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol", "Dan", "Erin")
	dist := circle(sr.ids)
	id := sr.startAttempt(t)

	// 3 of 5 report, each measuring everyone: Alice, Bob and Dan. Carol and
	// Erin don't, and they aren't neighbours (a missing pair is imputed as
	// far apart, so the solver avoids seating an unmeasured pair together).
	for _, i := range []int{0, 1, 3} {
		send(sr.m, sr.conns[i], "", report(id, sr.ids[i], dist))
	}
	for _, c := range sr.conns {
		expectNothing(t, c)
	}
	if n := timeoutDetection(t, sr.m); n != 1 {
		t.Fatalf("fired %d timeouts", n)
	}
	s := expectState(t, sr.conns[0])
	d := s.Seating.Detection
	// Only Carol–Erin has no measurement in either direction.
	if d.Status != protocol.DetectionComplete || d.MissingPairs == nil || *d.MissingPairs != 1 {
		t.Fatalf("detection %+v", d)
	}
	if !seating.EquivalentCycles(s.Seating.Order, sr.ids) {
		t.Errorf("order %v", s.Seating.Order)
	}
}

func TestTimeoutWithOneReportFails(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	dist := circle(sr.ids)
	id := sr.startAttempt(t)
	send(sr.m, sr.conns[1], "", report(id, sr.ids[1], dist))
	timeoutDetection(t, sr.m)
	s := expectState(t, sr.conns[0])
	d := s.Seating.Detection
	if d.Status != protocol.DetectionFailed || d.FailureReason != protocol.FailureInsufficientData || d.MissingPairs != nil {
		t.Fatalf("detection %+v", d)
	}
	if !reflect.DeepEqual(s.Seating.Order, sr.order) {
		t.Errorf("order changed on failure: %v → %v", sr.order, s.Seating.Order)
	}
}

func TestAllUnsupportedFails(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	id := sr.startAttempt(t)
	for _, c := range sr.conns {
		send(sr.m, c, "", protocol.RangingReport{AttemptID: id, Supported: false, Measurements: []protocol.Measurement{}})
	}
	s := expectState(t, sr.conns[0]) // everyone reported → completes early
	if d := s.Seating.Detection; d.Status != protocol.DetectionFailed || d.FailureReason != protocol.FailureInsufficientData {
		t.Fatalf("detection %+v", d)
	}
}

func TestStartDetectionErrors(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob")
	send(sr.m, sr.conns[1], "n", protocol.StartDetection{})
	expectError(t, sr.conns[1], protocol.CodeNotHost, "n")

	sr.startAttempt(t)
	send(sr.m, sr.conns[0], "d", protocol.StartDetection{})
	expectError(t, sr.conns[0], protocol.CodeDetectionInProgress, "d")

	// In the lobby, detection commands are invalid_phase.
	m := newTestManager(t, defaultTestConfig)
	_, conns := setupRoom(t, m, "Alice", "Bob")
	send(m, conns[0], "l", protocol.StartDetection{})
	expectError(t, conns[0], protocol.CodeInvalidPhase, "l")
	send(m, conns[1], "r", protocol.SeatingReady{})
	expectError(t, conns[1], protocol.CodeInvalidPhase, "r")
}

func TestRedetectWithSameDistancesKeepsEverySlot(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol", "Dan", "Erin", "Fay")
	truth := []string{sr.ids[3], sr.ids[0], sr.ids[5], sr.ids[1], sr.ids[4], sr.ids[2]}
	dist := circle(truth)

	runAttempt := func() []string {
		id := sr.startAttempt(t)
		for i, c := range sr.conns {
			send(sr.m, c, "", report(id, sr.ids[i], dist))
		}
		s := expectState(t, sr.conns[0])
		for _, c := range sr.conns[1:] {
			c.take()
		}
		if s.Seating.Detection.Status != protocol.DetectionComplete {
			t.Fatalf("detection %+v", s.Seating.Detection)
		}
		return s.Seating.Order
	}
	first := runAttempt()
	second := runAttempt()
	if !reflect.DeepEqual(first, second) {
		t.Errorf("re-detect moved players: %v → %v", first, second)
	}
}

func TestDisconnectMidAttemptCompletesWithoutThem(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	dist := circle(sr.ids)
	id := sr.startAttempt(t)
	send(sr.m, sr.conns[0], "", report(id, sr.ids[0], dist))
	send(sr.m, sr.conns[1], "", report(id, sr.ids[1], dist))

	// Carol, the last expected reporter, drops: the attempt completes now.
	sr.m.OnDisconnect(sr.conns[2])
	msgs := sr.conns[0].take()
	if len(msgs) != 2 {
		t.Fatalf("Alice got %d messages, want the drop snapshot and the result", len(msgs))
	}
	s := msgs[1].Payload.(protocol.RoomStateMessage).Room
	if d := s.Seating.Detection; d.Status != protocol.DetectionComplete || d.AttemptID != id {
		t.Fatalf("detection %+v", d)
	}
	if pendingDetection(sr.m) != 0 {
		t.Error("timeout still pending")
	}
}

func TestReportsAfterADropAreRejectedAndTimeoutFinishes(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol", "Dan")
	dist := circle(sr.ids)
	id := sr.startAttempt(t)
	send(sr.m, sr.conns[0], "", report(id, sr.ids[0], dist))

	sr.m.OnDisconnect(sr.conns[3]) // Dan drops: the game is paused
	for _, c := range sr.conns[:3] {
		c.take()
	}
	send(sr.m, sr.conns[1], "late", report(id, sr.ids[1], dist))
	expectError(t, sr.conns[1], protocol.CodeInvalidPhase, "late")

	timeoutDetection(t, sr.m)
	s := expectState(t, sr.conns[0])
	if d := s.Seating.Detection; d.Status != protocol.DetectionFailed || d.FailureReason != protocol.FailureInsufficientData {
		t.Fatalf("detection %+v (only Alice's report counted)", d)
	}
}

func TestReportRules(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	id := sr.startAttempt(t)
	alice, bob := sr.conns[0], sr.conns[1]

	send(sr.m, alice, "s", protocol.RangingReport{AttemptID: id + 1, Supported: true})
	expectError(t, alice, protocol.CodeStaleAttempt, "s")

	// Unusable entries are dropped: unknown peer, self, 0 m, > 20 m, no samples.
	send(sr.m, alice, "", protocol.RangingReport{AttemptID: id, Supported: true, Measurements: []protocol.Measurement{
		{PeerID: "ghost", DistanceMeters: 1, SampleCount: 5},
		{PeerID: sr.ids[0], DistanceMeters: 1, SampleCount: 5},
		{PeerID: sr.ids[1], DistanceMeters: 0, SampleCount: 5},
		{PeerID: sr.ids[1], DistanceMeters: 20.5, SampleCount: 5},
		{PeerID: sr.ids[2], DistanceMeters: 1, SampleCount: 0},
	}})
	expectNothing(t, alice)
	// A second report from Alice doesn't replace the first.
	send(sr.m, alice, "", report(id, sr.ids[0], circle(sr.ids)))
	expectNothing(t, alice)
	send(sr.m, bob, "", report(id, sr.ids[1], circle(sr.ids)))
	send(sr.m, sr.conns[2], "", report(id, sr.ids[2], circle(sr.ids)))
	s := expectState(t, alice)
	if d := s.Seating.Detection; d.Status != protocol.DetectionComplete || *d.MissingPairs != 0 {
		// Alice's report had no usable data, but Bob's and Carol's cover all pairs.
		t.Fatalf("detection %+v", d)
	}

	// A late report for the finished attempt is ignored silently.
	bob.take() // the completion snapshot
	send(sr.m, bob, "late", report(id, sr.ids[1], circle(sr.ids)))
	expectNothing(t, bob)
}

func TestIntegrationOversizeTokenIsInvalidMessage(t *testing.T) {
	_, url := startWSServer(t, defaultTestConfig)
	a := dialClient(t, url)
	a.send(protocol.TypeNiToken, "big", protocol.ClientNiToken{
		AttemptID: 1, ToPlayerID: "x", Token: strings.Repeat("AAAA", protocol.MaxTokenBytes/3+2),
	})
	if code := a.errorCode(); code != protocol.CodeInvalidMessage {
		t.Errorf("oversize token: %s, want invalid_message", code)
	}
}

func TestFinishedAttemptListsAcceptedReports(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	a, b, c := sr.ids[0], sr.ids[1], sr.ids[2]
	id := sr.startAttempt(t)

	// Alice measures Carol then Bob (out of order), plus junk the server
	// rejects: herself, an unknown peer, a zero distance, a duplicate.
	send(sr.m, sr.conns[0], "", protocol.RangingReport{AttemptID: id, Supported: true, Measurements: []protocol.Measurement{
		{PeerID: c, DistanceMeters: 2.5, SampleCount: 7},
		{PeerID: b, DistanceMeters: 1.5, SampleCount: 9},
		{PeerID: a, DistanceMeters: 1, SampleCount: 1},
		{PeerID: "nobody", DistanceMeters: 1, SampleCount: 1},
		{PeerID: b, DistanceMeters: 0, SampleCount: 3},
		{PeerID: c, DistanceMeters: 9, SampleCount: 3},
	}})
	send(sr.m, sr.conns[1], "", protocol.RangingReport{AttemptID: id, Supported: true, Measurements: []protocol.Measurement{
		{PeerID: a, DistanceMeters: 1.4, SampleCount: 8},
	}})
	// Carol can't range.
	send(sr.m, sr.conns[2], "", protocol.RangingReport{AttemptID: id, Supported: false, Measurements: []protocol.Measurement{}})

	s := expectState(t, sr.conns[0])
	want := []protocol.DetectionReport{
		{PlayerID: a, Supported: true, Measurements: []protocol.Measurement{
			{PeerID: b, DistanceMeters: 1.5, SampleCount: 9},
			{PeerID: c, DistanceMeters: 2.5, SampleCount: 7},
		}},
		{PlayerID: b, Supported: true, Measurements: []protocol.Measurement{
			{PeerID: a, DistanceMeters: 1.4, SampleCount: 8},
		}},
		{PlayerID: c, Supported: false, Measurements: []protocol.Measurement{}},
	}
	// Sorted by player ID (and measurements by peer ID), whatever the join order.
	sort.Slice(want, func(i, j int) bool { return want[i].PlayerID < want[j].PlayerID })
	for _, r := range want {
		ms := r.Measurements
		sort.Slice(ms, func(i, j int) bool { return ms[i].PeerID < ms[j].PeerID })
	}
	if got := s.Seating.Detection.Reports; !reflect.DeepEqual(got, want) {
		t.Fatalf("reports\n got: %+v\nwant: %+v", got, want)
	}

	// A new attempt clears them.
	send(sr.m, sr.conns[0], "", protocol.StartDetection{})
	if d := expectState(t, sr.conns[0]).Seating.Detection; d.Status != protocol.DetectionDetecting || d.Reports != nil {
		t.Fatalf("detection %+v, want detecting with no reports", d)
	}
}

func TestFailedAttemptListsReports(t *testing.T) {
	sr := startSeating(t, "Alice", "Bob", "Carol")
	id := sr.startAttempt(t)
	send(sr.m, sr.conns[1], "", protocol.RangingReport{AttemptID: id, Supported: false, Measurements: []protocol.Measurement{}})
	timeoutDetection(t, sr.m)
	d := expectState(t, sr.conns[0]).Seating.Detection
	if d.Status != protocol.DetectionFailed {
		t.Fatalf("detection %+v", d)
	}
	want := []protocol.DetectionReport{{PlayerID: sr.ids[1], Supported: false, Measurements: []protocol.Measurement{}}}
	if !reflect.DeepEqual(d.Reports, want) {
		t.Fatalf("reports %+v, want %+v", d.Reports, want)
	}
}
