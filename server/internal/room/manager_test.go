package room

import (
	"reflect"
	"strings"
	"sync"
	"testing"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

// TestErrorPaths covers every create/join/room-command error and the check
// order of PROTOCOL.md §5. Each case starts from a room "KXQT"-like lobby
// hosted by Alice with Bob joined (MaxPlayers 3 unless the case says so).
func TestErrorPaths(t *testing.T) {
	invalidNames := map[string]string{
		"empty":            "",
		"whitespace-only":  "   \t ",
		"17 chars":         strings.Repeat("a", 17),
		"disallowed chars": "Al!ce",
	}

	type env struct {
		m      *Manager
		code   string
		host   *fakeConn
		member *fakeConn
	}
	type testCase struct {
		name     string
		max      int
		conn     func(e env) *fakeConn // sender; default: a fresh connection
		payload  func(e env) protocol.Payload
		wantCode string
	}
	cases := []testCase{
		{name: "create: unsupported version 0", payload: func(env) protocol.Payload {
			return protocol.CreateRoom{ProtocolVersion: 0, Username: "Zed"}
		}, wantCode: protocol.CodeUnsupportedProtocolVersion},
		{name: "create: unsupported version 2", payload: func(env) protocol.Payload {
			return protocol.CreateRoom{ProtocolVersion: 2, Username: "Zed"}
		}, wantCode: protocol.CodeUnsupportedProtocolVersion},
		{name: "join: unsupported version", payload: func(e env) protocol.Payload {
			return protocol.JoinRoom{ProtocolVersion: 2, RoomCode: e.code, Username: "Zed"}
		}, wantCode: protocol.CodeUnsupportedProtocolVersion},
		{name: "join: room_not_found (unknown code)", payload: func(e env) protocol.Payload {
			code := "ZZZZ"
			if e.code == code {
				code = "YYYY"
			}
			return joinReq(code, "Zed")
		}, wantCode: protocol.CodeRoomNotFound},
		{name: "join: room_not_found (wrong length)", payload: func(env) protocol.Payload {
			return joinReq("ABC", "Zed")
		}, wantCode: protocol.CodeRoomNotFound},
		{name: "join: room_not_found (I/O not in alphabet)", payload: func(env) protocol.Payload {
			return joinReq("ABCI", "Zed")
		}, wantCode: protocol.CodeRoomNotFound},
		{name: "join: room_full", max: 2, payload: func(e env) protocol.Payload {
			return joinReq(e.code, "Zed")
		}, wantCode: protocol.CodeRoomFull},
		{name: "join: username_taken (same case)", payload: func(e env) protocol.Payload {
			return joinReq(e.code, "Bob")
		}, wantCode: protocol.CodeUsernameTaken},
		{name: "join: username_taken (lowercase)", payload: func(e env) protocol.Payload {
			return joinReq(e.code, "alice")
		}, wantCode: protocol.CodeUsernameTaken},
		{name: "join: username_taken (uppercase, padded)", payload: func(e env) protocol.Payload {
			return joinReq(e.code, "  BOB ")
		}, wantCode: protocol.CodeUsernameTaken},
		{name: "create: already_in_room (host)", conn: func(e env) *fakeConn { return e.host },
			payload: func(env) protocol.Payload { return createReq("Zed") }, wantCode: protocol.CodeAlreadyInRoom},
		{name: "join: already_in_room (member)", conn: func(e env) *fakeConn { return e.member },
			payload: func(e env) protocol.Payload { return joinReq(e.code, "Zed") }, wantCode: protocol.CodeAlreadyInRoom},
		{name: "not_in_room: start_game", payload: func(env) protocol.Payload { return protocol.StartGame{} },
			wantCode: protocol.CodeNotInRoom},
		{name: "not_in_room: seating_ready", payload: func(env) protocol.Payload { return protocol.SeatingReady{} },
			wantCode: protocol.CodeNotInRoom},
		{name: "not_in_room: swap_seats", payload: func(env) protocol.Payload { return protocol.SwapSeats{PlayerIDA: "a", PlayerIDB: "b"} },
			wantCode: protocol.CodeNotInRoom},

		// Check order (§5).
		{name: "order: already_in_room before unsupported version", conn: func(e env) *fakeConn { return e.member },
			payload:  func(env) protocol.Payload { return protocol.CreateRoom{ProtocolVersion: 9, Username: ""} },
			wantCode: protocol.CodeAlreadyInRoom},
		{name: "order: unsupported version before invalid username", payload: func(env) protocol.Payload {
			return protocol.JoinRoom{ProtocolVersion: 9, RoomCode: "????", Username: ""}
		}, wantCode: protocol.CodeUnsupportedProtocolVersion},
		{name: "order: invalid username before room_not_found", payload: func(env) protocol.Payload {
			return joinReq("????", "")
		}, wantCode: protocol.CodeInvalidUsername},
		{name: "order: room_full before username_taken", max: 2, payload: func(e env) protocol.Payload {
			return joinReq(e.code, "BOB")
		}, wantCode: protocol.CodeRoomFull},
	}
	for label, name := range invalidNames {
		cases = append(cases,
			testCase{name: "create: invalid_username " + label, payload: func(env) protocol.Payload {
				return createReq(name)
			}, wantCode: protocol.CodeInvalidUsername},
			testCase{name: "join: invalid_username " + label, payload: func(e env) protocol.Payload {
				return joinReq(e.code, name)
			}, wantCode: protocol.CodeInvalidUsername},
		)
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cfg := Config{MinPlayers: 2, MaxPlayers: 3}
			if tc.max != 0 {
				cfg.MaxPlayers = tc.max
			}
			m := newTestManager(t, cfg)
			code, conns := setupRoom(t, m, "Alice", "Bob")
			e := env{m: m, code: code, host: conns[0], member: conns[1]}
			sender := newFakeConn()
			if tc.conn != nil {
				sender = tc.conn(e)
			}
			send(m, sender, "req-1", tc.payload(e))
			expectError(t, sender, tc.wantCode, "req-1")

			// Failures change nothing: no broadcast, same room count.
			for _, c := range conns {
				if c != sender {
					expectNothing(t, c)
				}
			}
			if n := m.roomCount(); n != 1 {
				t.Errorf("roomCount = %d, want 1", n)
			}
		})
	}
}

func TestCreateRoom(t *testing.T) {
	m := newTestManager(t, Config{MinPlayers: 3, MaxPlayers: 7})
	c := newFakeConn()
	send(m, c, "r1", createReq("  Alice "))
	j := expectJoined(t, c)

	if !uuidV4.MatchString(j.PlayerID) {
		t.Errorf("playerId %q is not a UUIDv4", j.PlayerID)
	}
	if j.SessionToken == "" {
		t.Error("empty sessionToken")
	}
	want := protocol.RoomState{
		Code:         j.Room.Code,
		Version:      1,
		Phase:        protocol.PhaseLobby,
		HostPlayerID: j.PlayerID,
		MinPlayers:   3,
		MaxPlayers:   7,
		Players:      []protocol.PlayerInfo{{ID: j.PlayerID, Username: "Alice", IsHost: true, Connected: true}},
	}
	if !reflect.DeepEqual(j.Room, want) {
		t.Errorf("room = %+v\nwant %+v", j.Room, want)
	}
	if _, ok := NormalizeCode(j.Room.Code); !ok || j.Room.Code != strings.ToUpper(j.Room.Code) {
		t.Errorf("room code %q is not 4 uppercase alphabet characters", j.Room.Code)
	}
}

func TestJoinRoom(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	code, conns := setupRoom(t, m, "Alice")
	alice := conns[0]

	bob := newFakeConn()
	send(m, bob, "", joinReq(strings.ToLower(code), "Bob"))
	j := expectJoined(t, bob)
	if j.Room.Code != code || j.Room.Version != 2 {
		t.Errorf("joined code %q version %d, want %q 2", j.Room.Code, j.Room.Version, code)
	}
	if got := usernames(j.Room); !reflect.DeepEqual(got, []string{"Alice", "Bob"}) {
		t.Errorf("players = %v", got)
	}
	if j.Room.Players[1].ID != j.PlayerID || j.Room.Players[1].IsHost || !j.Room.Players[1].Connected {
		t.Errorf("joiner entry = %+v", j.Room.Players[1])
	}
	// Everyone else gets room_state with the same snapshot.
	if s := expectState(t, alice); !reflect.DeepEqual(s, j.Room) {
		t.Errorf("host snapshot %+v differs from joiner's %+v", s, j.Room)
	}
}

func TestCodeCollisionIsRetried(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	seq := []string{"AAAA", "AAAA", "AAAA", "BBBB"}
	m.newCode = func() string {
		c := seq[0]
		seq = seq[1:]
		return c
	}
	a, b := newFakeConn(), newFakeConn()
	send(m, a, "", createReq("A"))
	send(m, b, "", createReq("B"))
	if got := expectJoined(t, a).Room.Code; got != "AAAA" {
		t.Errorf("first code %q", got)
	}
	if got := expectJoined(t, b).Room.Code; got != "BBBB" {
		t.Errorf("second code %q, want BBBB after collisions", got)
	}
}

func TestNonHostLeaveAndDisconnect(t *testing.T) {
	for _, viaDisconnect := range []bool{false, true} {
		name := "leave_room"
		if viaDisconnect {
			name = "disconnect"
		}
		t.Run(name, func(t *testing.T) {
			m := newTestManager(t, defaultTestConfig)
			_, conns := setupRoom(t, m, "Alice", "Bob", "Carol")
			alice, bob, carol := conns[0], conns[1], conns[2]

			if viaDisconnect {
				m.OnDisconnect(bob)
			} else {
				send(m, bob, "", protocol.LeaveRoom{})
			}
			expectNothing(t, bob) // the leaver receives nothing
			sa, sc := expectState(t, alice), expectState(t, carol)
			if !reflect.DeepEqual(sa, sc) {
				t.Error("snapshots differ")
			}
			if sa.Version != 4 || !reflect.DeepEqual(usernames(sa), []string{"Alice", "Carol"}) {
				t.Errorf("after leave: version %d players %v", sa.Version, usernames(sa))
			}
			if !viaDisconnect {
				// Bob is detached and can join again on the same socket.
				send(m, bob, "", joinReq(sa.Code, "Bob"))
				if j := expectJoined(t, bob); j.Room.Version != 5 {
					t.Errorf("rejoin version %d", j.Room.Version)
				}
			}
		})
	}
}

func TestHostLeaveMigratesHost(t *testing.T) {
	for _, viaDisconnect := range []bool{false, true} {
		name := "leave_room"
		if viaDisconnect {
			name = "disconnect"
		}
		t.Run(name, func(t *testing.T) {
			m := newTestManager(t, defaultTestConfig)
			code, conns := setupRoom(t, m, "Alice", "Bob", "Carol")
			alice, bob, carol := conns[0], conns[1], conns[2]

			if viaDisconnect {
				m.OnDisconnect(alice)
			} else {
				send(m, alice, "", protocol.LeaveRoom{})
			}
			expectNothing(t, alice) // the leaver receives nothing

			// Bob (earliest remaining joiner) is host; nobody gets room_closed.
			sb, sc := expectState(t, bob), expectState(t, carol)
			if !reflect.DeepEqual(sb, sc) {
				t.Fatal("snapshots differ")
			}
			if sb.Version != 4 || !reflect.DeepEqual(usernames(sb), []string{"Bob", "Carol"}) {
				t.Errorf("after host left: version %d players %v", sb.Version, usernames(sb))
			}
			assertHost(t, sb, "Bob")
			if n := m.roomCount(); n != 1 {
				t.Errorf("roomCount = %d, want 1", n)
			}

			// Host passes again in join order when the new host leaves.
			send(m, bob, "", protocol.LeaveRoom{})
			expectNothing(t, bob)
			s := expectState(t, carol)
			if s.Version != 5 || !reflect.DeepEqual(usernames(s), []string{"Carol"}) {
				t.Errorf("after second host left: version %d players %v", s.Version, usernames(s))
			}
			assertHost(t, s, "Carol")

			if !viaDisconnect {
				// Nothing is saved for the old host: Alice joins again on the
				// same socket as a new, non-host player at the end.
				send(m, alice, "", joinReq(code, "Alice"))
				j := expectJoined(t, alice)
				if !reflect.DeepEqual(usernames(j.Room), []string{"Carol", "Alice"}) {
					t.Errorf("rejoin players %v", usernames(j.Room))
				}
				assertHost(t, j.Room, "Carol")
				assertHost(t, expectState(t, carol), "Carol")
			}
		})
	}
}

// assertHost checks that exactly the named player is host and that
// hostPlayerId agrees.
func assertHost(t *testing.T, rs protocol.RoomState, name string) {
	t.Helper()
	hosts := 0
	for _, p := range rs.Players {
		if p.IsHost {
			hosts++
			if p.Username != name || rs.HostPlayerID != p.ID {
				t.Errorf("host is %s (hostPlayerId %s, id %s), want %s", p.Username, rs.HostPlayerID, p.ID, name)
			}
		}
	}
	if hosts != 1 {
		t.Errorf("%d hosts, want exactly 1", hosts)
	}
}

func TestLastPlayerLeavingDestroysRoom(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns := setupRoom(t, m, "Alice")
	if n := m.roomCount(); n != 1 {
		t.Fatalf("roomCount = %d, want 1", n)
	}
	send(m, conns[0], "", protocol.LeaveRoom{})
	expectNothing(t, conns[0])
	if n := m.roomCount(); n != 0 {
		t.Errorf("roomCount = %d, want 0", n)
	}
	m.mu.Lock()
	members := len(m.members)
	m.mu.Unlock()
	if members != 0 {
		t.Errorf("%d connections still mapped to rooms", members)
	}
}

func TestLeaveWhenNotInRoomIsSilent(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	c := newFakeConn()
	send(m, c, "r", protocol.LeaveRoom{})
	m.OnDisconnect(c)
	expectNothing(t, c)
}

func TestVersionIncrementsOnEveryChange(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	code, conns := setupRoom(t, m, "Alice")
	alice := conns[0]
	want := 1
	for _, name := range []string{"B", "C", "D"} {
		c := newFakeConn()
		send(m, c, "", joinReq(code, name))
		want++
		if v := expectState(t, alice).Version; v != want {
			t.Fatalf("version %d, want %d", v, want)
		}
		send(m, c, "", protocol.LeaveRoom{})
		want++
		if v := expectState(t, alice).Version; v != want {
			t.Fatalf("version %d, want %d", v, want)
		}
	}
}

func TestShutdownClosesEveryRoom(t *testing.T) {
	m := NewManager(defaultTestConfig, testLogger)
	_, r1 := setupRoom(t, m, "Alice", "Bob")
	_, r2 := setupRoom(t, m, "Carol", "Dave", "Erin")
	m.Shutdown()
	for _, c := range append(r1, r2...) {
		expectClosed(t, c, protocol.ReasonServerShutdown)
	}
	if n := m.roomCount(); n != 0 {
		t.Errorf("roomCount = %d, want 0", n)
	}
	// Create after shutdown is ignored, so no room outlives the server.
	c := newFakeConn()
	send(m, c, "", createReq("Late"))
	expectNothing(t, c)
	if n := m.roomCount(); n != 0 {
		t.Errorf("roomCount after late create = %d, want 0", n)
	}
}

func TestConcurrentJoinsIntoLastSlot(t *testing.T) {
	const max = 10
	m := newTestManager(t, Config{MinPlayers: 2, MaxPlayers: max})
	names := []string{"Host"}
	for i := 1; i < max-1; i++ {
		names = append(names, "P"+string(rune('A'+i)))
	}
	code, _ := setupRoom(t, m, names...) // max-1 players

	joiners := make([]*fakeConn, 10)
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := range joiners {
		joiners[i] = newFakeConn()
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			<-start
			send(m, joiners[i], "j", joinReq(code, "Joiner"+string(rune('A'+i))))
		}(i)
	}
	close(start)
	wg.Wait()

	joined, full := 0, 0
	for _, c := range joiners {
		switch p := only(t, c).Payload.(type) {
		case protocol.RoomJoined:
			joined++
			if len(p.Room.Players) != max {
				t.Errorf("winner sees %d players, want %d", len(p.Room.Players), max)
			}
		case protocol.Error:
			if p.Code != protocol.CodeRoomFull {
				t.Errorf("loser got %s, want room_full", p.Code)
			}
			full++
		default:
			t.Errorf("unexpected %T", p)
		}
	}
	if joined != 1 || full != 9 {
		t.Errorf("joined=%d full=%d, want 1 and 9", joined, full)
	}
}

func TestRoomCommandsNotYetImplemented(t *testing.T) {
	m := newTestManager(t, defaultTestConfig)
	_, conns := setupRoom(t, m, "Alice", "Bob")
	send(m, conns[0], "r", protocol.SeatingReady{})
	expectError(t, conns[0], protocol.CodeInvalidPhase, "r")
	expectNothing(t, conns[1])
}
