package room

import (
	"reflect"
	"testing"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

// Reconnect grace and resume_session (PROTOCOL.md §7.3, §7.11).

func TestLobbyDropKeepsSeatAndResumes(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob", "Carol")
	alice, bob, carol := conns[0], conns[1], conns[2]

	m.OnDisconnect(bob)
	expectNothing(t, bob)
	s := expectState(t, alice)
	expectState(t, carol)
	if !reflect.DeepEqual(usernames(s), []string{"Alice", "Bob", "Carol"}) || s.Version != 4 {
		t.Fatalf("after drop: version %d players %v", s.Version, usernames(s))
	}
	bobInfo := playerNamed(t, s, "Bob")
	if bobInfo.Connected {
		t.Error("Bob should be connected: false while away")
	}
	if pendingGrace(m) != 1 {
		t.Errorf("pending grace timers = %d, want 1", pendingGrace(m))
	}

	bob2 := newFakeConn()
	send(m, bob2, "r1", resumeReq(tokens[1]))
	j := expectJoined(t, bob2)
	if j.PlayerID != bobInfo.ID || j.SessionToken != tokens[1] {
		t.Errorf("resumed as %s/%s, want same id %s and token", j.PlayerID, j.SessionToken, bobInfo.ID)
	}
	if j.Room.Version != 5 || !playerNamed(t, j.Room, "Bob").Connected {
		t.Errorf("resume snapshot: version %d, Bob %+v", j.Room.Version, playerNamed(t, j.Room, "Bob"))
	}
	if s := expectState(t, alice); !playerNamed(t, s, "Bob").Connected || s.Version != 5 {
		t.Errorf("others' snapshot after resume: %+v", s.Players)
	}
	expectState(t, carol)
	expectNothing(t, bob2) // no room_state on top of room_joined
	if pendingGrace(m) != 0 {
		t.Errorf("grace timer not cancelled on resume")
	}

	// The resumed socket is a full member: its commands and leave work.
	send(m, bob2, "", protocol.LeaveRoom{})
	if s := expectState(t, alice); !reflect.DeepEqual(usernames(s), []string{"Alice", "Carol"}) {
		t.Errorf("after resumed Bob left: %v", usernames(s))
	}
}

func TestLobbyGraceExpiryRemovesPlayerAndMigratesHost(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob", "Carol")
	alice, bob, carol := conns[0], conns[1], conns[2]

	m.OnDisconnect(alice)
	s := expectState(t, bob)
	expectState(t, carol)
	assertHost(t, s, "Alice") // still host during grace

	if n := expireGrace(t, m); n != 1 {
		t.Fatalf("fired %d timers, want 1", n)
	}
	s = expectState(t, bob)
	expectState(t, carol)
	if !reflect.DeepEqual(usernames(s), []string{"Bob", "Carol"}) || s.Version != 5 {
		t.Errorf("after expiry: version %d players %v", s.Version, usernames(s))
	}
	assertHost(t, s, "Bob")
	expectNothing(t, alice)

	late := newFakeConn()
	send(m, late, "r", resumeReq(tokens[0]))
	expectError(t, late, protocol.CodeSessionNotFound, "r")
}

func TestLoneHostDropKeepsRoomUntilGraceExpires(t *testing.T) {
	for _, resume := range []bool{true, false} {
		name := "expires"
		if resume {
			name = "resumes"
		}
		t.Run(name, func(t *testing.T) {
			m := newTestManager(t, defaultTestConfig)
			code, conns, tokens := setupRoomTokens(t, m, "Alice")

			m.OnDisconnect(conns[0])
			if n := m.roomCount(); n != 1 {
				t.Fatalf("roomCount = %d during grace, want 1", n)
			}
			if resume {
				back := newFakeConn()
				send(m, back, "", resumeReq(tokens[0]))
				j := expectJoined(t, back)
				if j.Room.Code != code || !j.Room.Players[0].Connected || j.Room.HostPlayerID != j.PlayerID {
					t.Errorf("resumed into %+v", j.Room)
				}
				if expireGrace(t, m) != 0 {
					t.Error("a timer was still pending after resume")
				}
				if n := m.roomCount(); n != 1 {
					t.Errorf("roomCount = %d, want 1", n)
				}
				return
			}
			expireGrace(t, m)
			if n := m.roomCount(); n != 0 {
				t.Errorf("roomCount = %d after expiry, want 0", n)
			}
			late := newFakeConn()
			send(m, late, "r", resumeReq(tokens[0]))
			expectError(t, late, protocol.CodeSessionNotFound, "r")
		})
	}
}

func TestInGameDropPausesAndResumeUnpauses(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob", "Carol")
	alice, carol := conns[0], conns[2]
	send(m, alice, "", protocol.StartGame{})
	for _, c := range conns {
		c.take()
	}

	m.OnDisconnect(conns[1]) // Bob
	expectState(t, alice)
	expectState(t, carol)
	send(m, alice, "p", protocol.StartDetection{})
	expectError(t, alice, protocol.CodeInvalidPhase, "p") // paused

	// Grace expiry doesn't remove anyone in a game: Bob can still resume.
	expireGrace(t, m)
	expectNothing(t, alice)

	bob2 := newFakeConn()
	send(m, bob2, "", resumeReq(tokens[1]))
	j := expectJoined(t, bob2)
	if j.Room.Phase != protocol.PhaseSeating || len(j.Room.Players) != 3 {
		t.Fatalf("resumed into %+v", j.Room)
	}
	for _, p := range j.Room.Players {
		if !p.Connected {
			t.Errorf("%s still disconnected", p.Username)
		}
	}
	expectState(t, alice)
	expectState(t, carol)

	// Not paused any more: the in-game command now reaches the command
	// handler (whose seating commands land in #8/#9) instead of the pause.
	send(m, alice, "p2", protocol.StartDetection{})
	msg := only(t, alice)
	if e, ok := msg.Payload.(protocol.Error); !ok || e.Message == pausedMessage {
		t.Errorf("after resume got %+v, want a non-pause response", msg.Payload)
	}
}

func TestExplicitLeaveCannotBeResumed(t *testing.T) {
	t.Run("lobby", func(t *testing.T) {
		m := newTestManager(t, defaultTestConfig)
		_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob")
		send(m, conns[1], "", protocol.LeaveRoom{})
		expectState(t, conns[0])
		c := newFakeConn()
		send(m, c, "r", resumeReq(tokens[1]))
		expectError(t, c, protocol.CodeSessionNotFound, "r")
	})
	t.Run("game", func(t *testing.T) {
		m := newTestManager(t, defaultTestConfig)
		_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob", "Carol")
		send(m, conns[0], "", protocol.StartGame{})
		for _, c := range conns {
			c.take()
		}
		send(m, conns[1], "", protocol.LeaveRoom{})
		s := expectState(t, conns[0])
		if playerNamed(t, s, "Bob").Connected {
			t.Error("Bob should stay seated with connected: false")
		}
		c := newFakeConn()
		send(m, c, "r", resumeReq(tokens[1]))
		expectError(t, c, protocol.CodeSessionNotFound, "r")
	})
}

func TestResumeTakesOverAStillAttachedSocket(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob")
	alice, oldBob := conns[0], conns[1]

	// The server hasn't noticed Bob's old socket drop yet.
	newBob := newFakeConn()
	send(m, newBob, "", resumeReq(tokens[1]))
	expectJoined(t, newBob)
	if s := expectState(t, alice); s.Version != 3 || !playerNamed(t, s, "Bob").Connected {
		t.Errorf("after takeover: %+v", s)
	}
	expectNothing(t, oldBob)

	// Room traffic now goes to the new socket only.
	send(m, alice, "", protocol.StartGame{})
	expectState(t, newBob)
	expectNothing(t, oldBob)
	alice.take()

	// The old socket's eventual disconnect changes nothing.
	m.OnDisconnect(oldBob)
	expectNothing(t, alice)
	expectNothing(t, newBob)
	if pendingGrace(m) != 0 {
		t.Error("old socket's disconnect started a grace timer")
	}
}

func TestStartGameDropsDisconnectedLobbyPlayers(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob", "Carol")
	alice, bob, carol := conns[0], conns[1], conns[2]
	m.OnDisconnect(carol)
	alice.take()
	bob.take()

	send(m, alice, "", protocol.StartGame{})
	s := expectState(t, bob)
	if s.Phase != protocol.PhaseSeating || !reflect.DeepEqual(usernames(s), []string{"Alice", "Bob"}) {
		t.Fatalf("started with %v in %s", usernames(s), s.Phase)
	}
	if len(s.Seating.Order) != 2 {
		t.Errorf("seating order %v", s.Seating.Order)
	}
	if pendingGrace(m) != 0 {
		t.Error("dropped player's grace timer still pending")
	}
	late := newFakeConn()
	send(m, late, "r", resumeReq(tokens[2]))
	expectError(t, late, protocol.CodeSessionNotFound, "r")
}

func TestResumeErrors(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns, tokens := setupRoomTokens(t, m, "Alice")

	c := newFakeConn()
	send(m, c, "r1", resumeReq("no-such-token"))
	expectError(t, c, protocol.CodeSessionNotFound, "r1")
	send(m, c, "r2", resumeReq(""))
	expectError(t, c, protocol.CodeSessionNotFound, "r2")

	send(m, c, "r3", protocol.ResumeSession{ProtocolVersion: 2, SessionToken: tokens[0]})
	expectError(t, c, protocol.CodeUnsupportedProtocolVersion, "r3")

	// A socket already in a room can't resume (even its own session).
	send(m, conns[0], "r4", resumeReq(tokens[0]))
	expectError(t, conns[0], protocol.CodeAlreadyInRoom, "r4")
}

func TestDropAgainRestartsGrace(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns, tokens := setupRoomTokens(t, m, "Alice", "Bob")
	alice := conns[0]

	m.OnDisconnect(conns[1])
	b2 := newFakeConn()
	send(m, b2, "", resumeReq(tokens[1]))
	expectJoined(t, b2)
	m.OnDisconnect(b2) // drops again
	alice.take()

	// Only the second drop's timer is live; firing it removes Bob once.
	if n := expireGrace(t, m); n != 1 {
		t.Fatalf("fired %d timers, want 1", n)
	}
	if s := expectState(t, alice); !reflect.DeepEqual(usernames(s), []string{"Alice"}) {
		t.Errorf("after expiry: %v", usernames(s))
	}
}
