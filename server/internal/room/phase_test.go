package room

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

func TestStartGameRejections(t *testing.T) {
	t.Run("not_host", func(t *testing.T) {
		m := newTestManager(t, defaultTestConfig)
		_, conns := setupRoom(t, m, "Alice", "Bob")
		send(m, conns[1], "r1", protocol.StartGame{})
		expectError(t, conns[1], protocol.CodeNotHost, "r1")
		expectNothing(t, conns[0])
	})

	t.Run("invalid_phase (start twice)", func(t *testing.T) {
		m := newTestManager(t, defaultTestConfig)
		_, conns := setupRoom(t, m, "Alice", "Bob")
		send(m, conns[0], "r1", protocol.StartGame{})
		expectState(t, conns[0])
		expectState(t, conns[1])

		send(m, conns[0], "r2", protocol.StartGame{})
		expectError(t, conns[0], protocol.CodeInvalidPhase, "r2")
		expectNothing(t, conns[1])
	})

	t.Run("not_host before invalid_phase", func(t *testing.T) {
		m := newTestManager(t, defaultTestConfig)
		_, conns := setupRoom(t, m, "Alice", "Bob")
		send(m, conns[0], "", protocol.StartGame{})
		conns[0].take()
		conns[1].take()
		send(m, conns[1], "r", protocol.StartGame{})
		expectError(t, conns[1], protocol.CodeNotHost, "r")
	})

	t.Run("not_enough_players", func(t *testing.T) {
		cfg := defaultTestConfig
		cfg.MinPlayers = 3
		m := newTestManager(t, cfg)
		code, conns := setupRoom(t, m, "Alice", "Bob")
		send(m, conns[0], "r1", protocol.StartGame{})
		expectError(t, conns[0], protocol.CodeNotEnoughPlayers, "r1")
		expectNothing(t, conns[1])

		// A third player makes it startable.
		carol := newFakeConn()
		send(m, carol, "", joinReq(code, "Carol"))
		conns[0].take()
		send(m, conns[0], "r2", protocol.StartGame{})
		if s := expectState(t, conns[0]); s.Phase != "seating" {
			t.Errorf("phase %q after third player joined", s.Phase)
		}
	})
}

func TestStartGameEntersSeating(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	c0 := newFakeConn()
	send(m, c0, "", createReq("Alice"))
	host := expectJoined(t, c0)
	ids := []string{host.PlayerID}
	conns := []*fakeConn{c0}
	for _, name := range []string{"Bob", "Carol", "Dave"} {
		c := newFakeConn()
		send(m, c, "", joinReq(host.Room.Code, name))
		ids = append(ids, expectJoined(t, c).PlayerID)
		conns = append(conns, c)
	}
	for _, c := range conns {
		c.take()
	}

	send(m, c0, "r", protocol.StartGame{})

	var first protocol.RoomState
	for i, c := range conns {
		s := expectState(t, c) // exactly one snapshot each
		if i == 0 {
			first = s
		} else if !reflect.DeepEqual(s, first) {
			t.Errorf("player %d got a different snapshot", i)
		}
	}
	if first.Phase != "seating" || first.Version != 5 {
		t.Errorf("phase %q version %d, want seating 5", first.Phase, first.Version)
	}
	want := &protocol.SeatingState{
		Order:          ids,
		ReadyPlayerIDs: []string{},
		Detection:      protocol.DetectionState{Status: "pending", AttemptID: 0, WindowMs: 2000},
	}
	if !reflect.DeepEqual(first.Seating, want) {
		t.Errorf("seating = %+v\nwant %+v", first.Seating, want)
	}
	if first.Seating.Order[0] != first.HostPlayerID {
		t.Error("host is not at order[0]")
	}

	// On the wire: readyPlayerIds is [] (not null) and the optional
	// detection fields are absent.
	data, err := protocol.Encode(protocol.Message{Payload: protocol.RoomStateMessage{Room: first}})
	if err != nil {
		t.Fatal(err)
	}
	wire := string(data)
	if !strings.Contains(wire, `"readyPlayerIds":[]`) ||
		!strings.Contains(wire, `"detection":{"status":"pending","attemptId":0,"windowMs":2000}`) {
		t.Errorf("wire form: %s", wire)
	}
}

func TestLobbySnapshotHasNoSeating(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	c := newFakeConn()
	send(m, c, "", createReq("Alice"))
	if s := expectJoined(t, c).Room; s.Seating != nil || s.Phase != "lobby" {
		t.Errorf("lobby snapshot: phase %q seating %+v", s.Phase, s.Seating)
	}
}

func TestTransitionTable(t *testing.T) {
	phases := []Phase{PhaseLobby, PhaseSeating, "role_reveal", "voting", ""}
	allowed := map[[2]Phase]bool{{PhaseLobby, PhaseSeating}: true}
	for _, from := range phases {
		for _, to := range phases {
			if got := CanTransition(from, to); got != allowed[[2]Phase{from, to}] {
				t.Errorf("CanTransition(%q, %q) = %v", from, to, got)
			}
		}
	}
	// Every table entry is covered by the expectation above.
	for from, tos := range transitions {
		for _, to := range tos {
			if !allowed[[2]Phase{from, to}] {
				t.Errorf("unexpected table entry %s → %s", from, to)
			}
		}
	}
}

func TestTransitionToRejectsInvalidMove(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	c := newFakeConn()
	send(m, c, "", createReq("Alice"))
	code := expectJoined(t, c).Room.Code

	m.mu.Lock()
	r := m.rooms[code]
	m.mu.Unlock()

	var errs []error
	var phase Phase
	var version int
	r.call(func() {
		errs = append(errs, r.transitionTo(PhaseLobby))    // lobby → lobby
		errs = append(errs, r.transitionTo("role_reveal")) // not in M1
		phase, version = r.phase, r.version
	})
	for i, err := range errs {
		if err == nil {
			t.Errorf("transition %d succeeded, want error", i)
		}
	}
	if phase != PhaseLobby || version != 1 {
		t.Errorf("state changed by rejected transitions: phase %s version %d", phase, version)
	}
	expectNothing(t, c)
}

// TestPhaseAssignedOnlyInTransitionTo enforces that Room.phase is written
// only by transitionTo: it parses this package's non-test sources and
// fails on any other assignment to a .phase field. (newRoom initialises
// it in a composite literal, which is not an assignment.)
func TestPhaseAssignedOnlyInTransitionTo(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	fset := token.NewFileSet()
	found := 0
	for _, name := range files {
		if strings.HasSuffix(name, "_test.go") {
			continue
		}
		f, err := parser.ParseFile(fset, name, nil, 0)
		if err != nil {
			t.Fatal(err)
		}
		for _, decl := range f.Decls {
			fn, ok := decl.(*ast.FuncDecl)
			if !ok || fn.Body == nil {
				continue
			}
			ast.Inspect(fn.Body, func(n ast.Node) bool {
				var lhs []ast.Expr
				switch s := n.(type) {
				case *ast.AssignStmt:
					lhs = s.Lhs
				case *ast.IncDecStmt:
					lhs = []ast.Expr{s.X}
				case *ast.UnaryExpr: // &r.phase would allow writes elsewhere
					if s.Op == token.AND {
						lhs = []ast.Expr{s.X}
					}
				}
				for _, e := range lhs {
					if sel, ok := e.(*ast.SelectorExpr); ok && sel.Sel.Name == "phase" {
						if fn.Name.Name != "transitionTo" {
							t.Errorf("%s: %s writes .phase; only transitionTo may change the phase",
								fset.Position(sel.Pos()), fn.Name.Name)
						} else {
							found++
						}
					}
				}
				return true
			})
		}
	}
	if found == 0 {
		t.Error("transitionTo no longer assigns .phase; update this test")
	}
}

func TestJoinAfterStartIsGameInProgress(t *testing.T) {
	cfg := defaultTestConfig
	cfg.MaxPlayers = 2
	m := newTestManager(t, cfg)
	code, conns := setupRoom(t, m, "Alice", "Bob")
	send(m, conns[0], "", protocol.StartGame{})
	conns[0].take()
	conns[1].take()

	// The room is also full, but game_in_progress comes first (§5).
	c := newFakeConn()
	send(m, c, "j", joinReq(code, "Carol"))
	expectError(t, c, protocol.CodeGameInProgress, "j")
	expectNothing(t, conns[0])
}

func TestNonHostLeavingAfterStartKeepsSeat(t *testing.T) {
	for _, viaDisconnect := range []bool{true, false} {
		name := "leave_room"
		if viaDisconnect {
			name = "disconnect"
		}
		t.Run(name, func(t *testing.T) {
			m := newTestManager(t, defaultTestConfig)
			_, conns := setupRoom(t, m, "Alice", "Bob", "Carol")
			alice, bob, carol := conns[0], conns[1], conns[2]
			send(m, alice, "", protocol.StartGame{})
			started := expectState(t, alice)
			bob.take()
			carol.take()

			if viaDisconnect {
				m.OnDisconnect(bob)
			} else {
				send(m, bob, "", protocol.LeaveRoom{})
			}
			expectNothing(t, bob)
			s := expectState(t, alice)
			if !reflect.DeepEqual(s, expectState(t, carol)) {
				t.Error("snapshots differ")
			}
			if s.Version != started.Version+1 {
				t.Errorf("version %d, want %d", s.Version, started.Version+1)
			}
			if len(s.Players) != 3 || s.Players[1].Username != "Bob" || s.Players[1].Connected {
				t.Errorf("players = %+v, want Bob kept with connected:false", s.Players)
			}
			if !reflect.DeepEqual(s.Seating.Order, started.Seating.Order) {
				t.Errorf("order changed: %v → %v", started.Seating.Order, s.Seating.Order)
			}

			// Disconnected players receive nothing more.
			m.OnDisconnect(carol)
			expectState(t, alice)
			expectNothing(t, bob)

			if !viaDisconnect {
				// Bob's socket is free to create a new room.
				send(m, bob, "", createReq("Bob"))
				expectJoined(t, bob)
			}
		})
	}
}

func TestHostLeavingAfterStartPausesGame(t *testing.T) {
	for _, viaDisconnect := range []bool{true, false} {
		name := "leave_room"
		if viaDisconnect {
			name = "disconnect"
		}
		t.Run(name, func(t *testing.T) {
			m := newTestManager(t, defaultTestConfig)
			code, conns := setupRoom(t, m, "Alice", "Bob", "Carol")
			alice, bob, carol := conns[0], conns[1], conns[2]
			send(m, alice, "", protocol.StartGame{})
			started := expectState(t, bob)
			alice.take()
			carol.take()

			if viaDisconnect {
				m.OnDisconnect(alice)
			} else {
				send(m, alice, "", protocol.LeaveRoom{})
			}
			expectNothing(t, alice)

			// No room_closed: the room stays, the host is unchanged and
			// marked disconnected, and the seating order is untouched.
			s := expectState(t, bob)
			if !reflect.DeepEqual(s, expectState(t, carol)) {
				t.Error("snapshots differ")
			}
			if s.HostPlayerID != started.HostPlayerID {
				t.Errorf("host changed: %s → %s", started.HostPlayerID, s.HostPlayerID)
			}
			if !s.Players[0].IsHost || s.Players[0].Connected || s.Players[0].Username != "Alice" {
				t.Errorf("players[0] = %+v, want Alice still host with connected:false", s.Players[0])
			}
			if !reflect.DeepEqual(s.Seating.Order, started.Seating.Order) || s.Seating.Order[0] != s.HostPlayerID {
				t.Errorf("order %v, want unchanged %v with host first", s.Seating.Order, started.Seating.Order)
			}
			if n := m.roomCount(); n != 1 {
				t.Errorf("roomCount = %d, want 1", n)
			}

			// join_room can't get back into a started game; only
			// resume_session can (resume_test.go).
			d := newFakeConn()
			send(m, d, "r", joinReq(code, "Alice"))
			expectError(t, d, protocol.CodeGameInProgress, "r")

			// With nobody connected, the room lives until the last grace
			// period runs out, then it is destroyed.
			m.OnDisconnect(bob)
			expectState(t, carol)
			m.OnDisconnect(carol)
			if n := m.roomCount(); n != 1 {
				t.Errorf("roomCount = %d during grace, want 1", n)
			}
			expireGrace(t, m)
			if n := m.roomCount(); n != 0 {
				t.Errorf("roomCount = %d after grace, want 0", n)
			}
		})
	}
}

func TestPausedGameRejectsInGameCommands(t *testing.T) {
	cmds := []protocol.Payload{
		protocol.StartDetection{},
		protocol.MirrorSeating{},
		protocol.SwapSeats{PlayerIDA: "a", PlayerIDB: "b"},
	}
	for _, leaver := range []string{"host", "non-host"} {
		t.Run(leaver, func(t *testing.T) {
			m := newTestManager(t, defaultTestConfig)
			_, conns := setupRoom(t, m, "Alice", "Bob", "Carol")
			alice, bob, carol := conns[0], conns[1], conns[2]
			send(m, alice, "", protocol.StartGame{})
			for _, c := range conns {
				c.take()
			}

			// Not paused yet: the seating commands are still unimplemented
			// (#8, #9), not paused.
			send(m, alice, "r0", protocol.MirrorSeating{})
			if e := expectErrorMsg(t, alice, "r0"); e.Message == pausedMessage {
				t.Errorf("paused before anyone left")
			}

			stayer := alice
			if leaver == "host" {
				m.OnDisconnect(alice)
				stayer = bob
				bob.take()
			} else {
				m.OnDisconnect(bob)
				alice.take()
			}
			carol.take()

			for i, cmd := range cmds {
				for _, c := range []*fakeConn{stayer, carol} {
					rid := fmt.Sprintf("r%d", i+1)
					send(m, c, rid, cmd)
					e := expectErrorMsg(t, c, rid)
					if e.Code != protocol.CodeInvalidPhase || e.Message != pausedMessage {
						t.Errorf("%T: got %s %q, want invalid_phase %q", cmd, e.Code, e.Message, pausedMessage)
					}
				}
			}
		})
	}
}

// expectErrorMsg returns the single error message c received.
func expectErrorMsg(t *testing.T, c *fakeConn, requestID string) protocol.Error {
	t.Helper()
	msg := only(t, c)
	e, ok := msg.Payload.(protocol.Error)
	if !ok {
		t.Fatalf("got %T, want error", msg.Payload)
	}
	if e.RequestID != requestID {
		t.Errorf("requestId %q, want %q", e.RequestID, requestID)
	}
	return e
}

func TestIntegrationStartGame(t *testing.T) {
	_, url := startWSServer(t, defaultTestConfig)
	a, b := dialClient(t, url), dialClient(t, url)
	a.send(protocol.TypeCreateRoom, "", createReq("Alice"))
	ja := a.joined()
	b.send(protocol.TypeJoinRoom, "", joinReq(ja.Room.Code, "Bob"))
	jb := b.joined()
	a.state()

	b.send(protocol.TypeStartGame, "b1", struct{}{})
	if code := b.errorCode(); code != protocol.CodeNotHost {
		t.Errorf("non-host start: %s", code)
	}
	a.send(protocol.TypeStartGame, "a1", struct{}{})
	sa, sb := a.state(), b.state()
	if !reflect.DeepEqual(sa, sb) || sa.Phase != "seating" || sa.Version != 3 {
		t.Fatalf("after start: %+v / %+v", sa, sb)
	}
	if !reflect.DeepEqual(sa.Seating.Order, []string{ja.PlayerID, jb.PlayerID}) {
		t.Errorf("order %v", sa.Seating.Order)
	}
}

func TestMigratedHostCanStartGame(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns := setupRoom(t, m, "Alice", "Bob", "Carol")
	alice, bob, carol := conns[0], conns[1], conns[2]

	send(m, alice, "", protocol.LeaveRoom{})
	assertHost(t, expectState(t, bob), "Bob")
	carol.take()

	// The old host's socket is no longer in the room.
	send(m, alice, "r0", protocol.StartGame{})
	expectError(t, alice, protocol.CodeNotInRoom, "r0")
	// Only the new host may start.
	send(m, carol, "r1", protocol.StartGame{})
	expectError(t, carol, protocol.CodeNotHost, "r1")

	send(m, bob, "", protocol.StartGame{})
	s := expectState(t, bob)
	expectState(t, carol)
	if s.Phase != string(PhaseSeating) || s.Seating == nil {
		t.Fatalf("phase %q seating %v, want seating", s.Phase, s.Seating)
	}
	if s.Seating.Order[0] != s.HostPlayerID {
		t.Errorf("order[0] = %s, want new host %s", s.Seating.Order[0], s.HostPlayerID)
	}
	assertHost(t, s, "Bob")
}
