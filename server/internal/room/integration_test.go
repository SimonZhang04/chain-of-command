package room

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/ws"
)

// wsClient is a real WebSocket client speaking the protocol.
type wsClient struct {
	t *testing.T
	c *websocket.Conn
}

func startWSServer(t *testing.T, cfg Config) (*Manager, string) {
	t.Helper()
	m := NewManager(cfg, testLogger)
	srv := ws.NewServer(m, ws.Options{Logger: testLogger})
	hs := httptest.NewServer(srv)
	t.Cleanup(func() {
		m.Shutdown()
		_ = srv.Shutdown(context.Background())
		hs.Close()
	})
	return m, "ws" + strings.TrimPrefix(hs.URL, "http") + ws.Path
}

func dialClient(t *testing.T, url string) *wsClient {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	c, _, err := websocket.Dial(ctx, url, nil)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	t.Cleanup(func() { _ = c.CloseNow() })
	return &wsClient{t: t, c: c}
}

func (w *wsClient) send(typ, requestID string, payload any) {
	w.t.Helper()
	p, _ := json.Marshal(payload)
	data, _ := json.Marshal(protocol.Envelope{Type: typ, RequestID: requestID, Payload: p})
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := w.c.Write(ctx, websocket.MessageText, data); err != nil {
		w.t.Fatalf("write: %v", err)
	}
}

func (w *wsClient) read() protocol.Payload {
	w.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, data, err := w.c.Read(ctx)
	if err != nil {
		w.t.Fatalf("read: %v", err)
	}
	msg, err := protocol.DecodeServer(data)
	if err != nil {
		w.t.Fatalf("decode %s: %v", data, err)
	}
	return msg.Payload
}

func (w *wsClient) joined() protocol.RoomJoined {
	w.t.Helper()
	p := w.read()
	j, ok := p.(protocol.RoomJoined)
	if !ok {
		w.t.Fatalf("got %T %+v, want room_joined", p, p)
	}
	return j
}

func (w *wsClient) state() protocol.RoomState {
	w.t.Helper()
	p := w.read()
	s, ok := p.(protocol.RoomStateMessage)
	if !ok {
		w.t.Fatalf("got %T %+v, want room_state", p, p)
	}
	return s.Room
}

func (w *wsClient) errorCode() string {
	w.t.Helper()
	p := w.read()
	e, ok := p.(protocol.Error)
	if !ok {
		w.t.Fatalf("got %T %+v, want error", p, p)
	}
	return e.Code
}

func TestIntegrationCreateJoinLeave(t *testing.T) {
	m, url := startWSServer(t, defaultTestConfig)
	a, b, c := dialClient(t, url), dialClient(t, url), dialClient(t, url)

	a.send(protocol.TypeCreateRoom, "a1", createReq("Alice"))
	ja := a.joined()
	code := ja.Room.Code

	b.send(protocol.TypeJoinRoom, "b1", joinReq(strings.ToLower(code), "Bob"))
	jb := b.joined()
	a2 := a.state()

	c.send(protocol.TypeJoinRoom, "c1", joinReq(code, "Carol"))
	jc := c.joined()
	a3, b3 := a.state(), b.state()

	// Identical snapshots per version, join order, strictly increasing.
	if !reflect.DeepEqual(a2, jb.Room) || !reflect.DeepEqual(a3, jc.Room) || !reflect.DeepEqual(b3, jc.Room) {
		t.Fatal("clients saw different snapshots for the same version")
	}
	versions := []int{ja.Room.Version, jb.Room.Version, jc.Room.Version}
	if !reflect.DeepEqual(versions, []int{1, 2, 3}) {
		t.Errorf("versions = %v, want strictly increasing 1,2,3", versions)
	}
	if got := usernames(jc.Room); !reflect.DeepEqual(got, []string{"Alice", "Bob", "Carol"}) {
		t.Errorf("players = %v, want join order", got)
	}
	ids := []string{ja.PlayerID, jb.PlayerID, jc.PlayerID}
	for i, p := range jc.Room.Players {
		if p.ID != ids[i] {
			t.Errorf("players[%d].id = %s, want %s", i, p.ID, ids[i])
		}
	}

	// B leaves: A and C get the update, B gets nothing (its next message
	// is the reply to a later request).
	b.send(protocol.TypeLeaveRoom, "", struct{}{})
	a4, c4 := a.state(), c.state()
	if !reflect.DeepEqual(a4, c4) || a4.Version != 4 || !reflect.DeepEqual(usernames(a4), []string{"Alice", "Carol"}) {
		t.Errorf("after B left: %+v / %+v", a4, c4)
	}
	b.send(protocol.TypeStartGame, "b2", struct{}{})
	if code := b.errorCode(); code != protocol.CodeNotInRoom {
		t.Errorf("B after leaving got %s, want not_in_room", code)
	}

	// A (host) leaves: C becomes host and the room stays open.
	a.send(protocol.TypeLeaveRoom, "", struct{}{})
	c5 := c.state()
	if c5.Version != 5 || !reflect.DeepEqual(usernames(c5), []string{"Carol"}) {
		t.Fatalf("after host left: version %d players %v", c5.Version, usernames(c5))
	}
	if len(c5.Players) != 1 || !c5.Players[0].IsHost || c5.HostPlayerID != jc.PlayerID {
		t.Errorf("C is not host after A left: %+v", c5)
	}

	// The code still resolves: A joins again as a new, non-host player.
	a.send(protocol.TypeJoinRoom, "a2", joinReq(code, "Alice"))
	ja2 := a.joined()
	if ja2.PlayerID == ja.PlayerID || ja2.Room.HostPlayerID != jc.PlayerID {
		t.Errorf("rejoin: id %s (old %s), host %s", ja2.PlayerID, ja.PlayerID, ja2.Room.HostPlayerID)
	}
	if got := usernames(ja2.Room); !reflect.DeepEqual(got, []string{"Carol", "Alice"}) {
		t.Errorf("rejoin players %v", got)
	}
	c.state()

	// When everyone leaves, the room is destroyed and the code is gone.
	a.send(protocol.TypeLeaveRoom, "", struct{}{})
	c.state()
	c.send(protocol.TypeLeaveRoom, "", struct{}{})
	c.send(protocol.TypeStartGame, "c4", struct{}{}) // replied to only after the leave is processed
	if code := c.errorCode(); code != protocol.CodeNotInRoom {
		t.Errorf("C after leaving got %s, want not_in_room", code)
	}
	b.send(protocol.TypeJoinRoom, "b3", joinReq(code, "Bob"))
	if code := b.errorCode(); code != protocol.CodeRoomNotFound {
		t.Errorf("join empty room: %s, want room_not_found", code)
	}
	if n := m.roomCount(); n != 0 {
		t.Errorf("roomCount = %d, want 0", n)
	}
}

// Over a real socket: a dropped player keeps their seat (connected: false),
// and a new socket resumes it with the session token.
func TestIntegrationDisconnectKeepsSeatAndResumes(t *testing.T) {
	_, url := startWSServer(t, defaultTestConfig)
	a, b := dialClient(t, url), dialClient(t, url)
	a.send(protocol.TypeCreateRoom, "", createReq("Alice"))
	code := a.joined().Room.Code
	b.send(protocol.TypeJoinRoom, "", joinReq(code, "Bob"))
	bobJoined := b.joined()
	a.state()

	_ = b.c.Close(websocket.StatusNormalClosure, "bye")
	s := a.state()
	if !reflect.DeepEqual(usernames(s), []string{"Alice", "Bob"}) || s.Version != 3 || s.Players[1].Connected {
		t.Errorf("after disconnect: version %d players %+v", s.Version, s.Players)
	}

	b2 := dialClient(t, url)
	b2.send(protocol.TypeResumeSession, "", resumeReq(bobJoined.SessionToken))
	resumed := b2.joined()
	if resumed.PlayerID != bobJoined.PlayerID || resumed.SessionToken != bobJoined.SessionToken {
		t.Errorf("resumed as %s, want %s with the same token", resumed.PlayerID, bobJoined.PlayerID)
	}
	if s := a.state(); s.Version != 4 || !s.Players[1].Connected {
		t.Errorf("after resume: version %d players %+v", s.Version, s.Players)
	}
}

func TestIntegrationServerShutdown(t *testing.T) {
	m := NewManager(defaultTestConfig, testLogger)
	srv := ws.NewServer(m, ws.Options{Logger: testLogger})
	hs := httptest.NewServer(srv)
	defer hs.Close()
	url := "ws" + strings.TrimPrefix(hs.URL, "http") + ws.Path

	a, b := dialClient(t, url), dialClient(t, url)
	a.send(protocol.TypeCreateRoom, "", createReq("Alice"))
	code := a.joined().Room.Code
	b.send(protocol.TypeJoinRoom, "", joinReq(code, "Bob"))
	b.joined()
	a.state()

	// Same order as cmd/server: rooms first, then sockets.
	m.Shutdown()
	errc := make(chan error, 1)
	go func() { errc <- srv.Shutdown(context.Background()) }()
	for _, cl := range []*wsClient{a, b} {
		if p, ok := cl.read().(protocol.RoomClosed); !ok || p.Reason != protocol.ReasonServerShutdown {
			t.Errorf("got %+v, want room_closed{server_shutdown}", p)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		_, _, err := cl.c.Read(ctx)
		cancel()
		if websocket.CloseStatus(err) != websocket.StatusGoingAway {
			t.Errorf("close status %v, want going away", websocket.CloseStatus(err))
		}
	}
	if err := <-errc; err != nil {
		t.Errorf("ws Shutdown: %v", err)
	}
}
