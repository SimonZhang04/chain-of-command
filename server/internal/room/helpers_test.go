package room

import (
	"fmt"
	"io"
	"log/slog"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"go.uber.org/goleak"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

func TestMain(m *testing.M) {
	goleak.VerifyTestMain(m)
}

var testLogger = slog.New(slog.NewTextHandler(io.Discard, nil))

var connSeq atomic.Int64

// fakeConn is an in-memory ws.Conn that records what it is sent.
type fakeConn struct {
	id     string
	mu     sync.Mutex
	msgs   []protocol.Message
	closed bool
}

func newFakeConn() *fakeConn {
	return &fakeConn{id: fmt.Sprintf("fake-%d", connSeq.Add(1))}
}

func (c *fakeConn) ID() string { return c.id }

func (c *fakeConn) Send(msg protocol.Message) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.msgs = append(c.msgs, msg)
}

func (c *fakeConn) Close(string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.closed = true
}

// take returns and clears the recorded messages.
func (c *fakeConn) take() []protocol.Message {
	c.mu.Lock()
	defer c.mu.Unlock()
	msgs := c.msgs
	c.msgs = nil
	return msgs
}

var defaultTestConfig = Config{MinPlayers: 2, MaxPlayers: 10, DetectionWindow: 2 * time.Second}

// newTestManager returns a Manager whose rooms are all destroyed when the
// test ends, so goleak sees no actor goroutines.
func newTestManager(t *testing.T, cfg Config) *Manager {
	t.Helper()
	m := NewManager(cfg, testLogger)
	t.Cleanup(m.Shutdown)
	return m
}

func send(m *Manager, c *fakeConn, requestID string, p protocol.Payload) {
	m.OnMessage(c, protocol.Message{RequestID: requestID, Payload: p})
}

func createReq(name string) protocol.CreateRoom {
	return protocol.CreateRoom{ProtocolVersion: protocol.ProtocolVersion, Username: name}
}

func joinReq(code, name string) protocol.JoinRoom {
	return protocol.JoinRoom{ProtocolVersion: protocol.ProtocolVersion, RoomCode: code, Username: name}
}

// only asserts c received exactly one message and returns it.
func only(t *testing.T, c *fakeConn) protocol.Message {
	t.Helper()
	msgs := c.take()
	if len(msgs) != 1 {
		t.Fatalf("%s received %d messages, want 1: %+v", c.id, len(msgs), msgs)
	}
	return msgs[0]
}

func expectNothing(t *testing.T, c *fakeConn) {
	t.Helper()
	if msgs := c.take(); len(msgs) != 0 {
		t.Fatalf("%s received %d messages, want none: %+v", c.id, len(msgs), msgs)
	}
}

func expectError(t *testing.T, c *fakeConn, code, requestID string) {
	t.Helper()
	msg := only(t, c)
	e, ok := msg.Payload.(protocol.Error)
	if !ok {
		t.Fatalf("got %T %+v, want error %s", msg.Payload, msg.Payload, code)
	}
	if e.Code != code || e.RequestID != requestID {
		t.Fatalf("got error{%s, %q, requestId %q}, want {%s, requestId %q}", e.Code, e.Message, e.RequestID, code, requestID)
	}
}

func expectJoined(t *testing.T, c *fakeConn) protocol.RoomJoined {
	t.Helper()
	msg := only(t, c)
	j, ok := msg.Payload.(protocol.RoomJoined)
	if !ok {
		t.Fatalf("got %T %+v, want room_joined", msg.Payload, msg.Payload)
	}
	return j
}

func expectState(t *testing.T, c *fakeConn) protocol.RoomState {
	t.Helper()
	msg := only(t, c)
	s, ok := msg.Payload.(protocol.RoomStateMessage)
	if !ok {
		t.Fatalf("got %T %+v, want room_state", msg.Payload, msg.Payload)
	}
	return s.Room
}

func expectClosed(t *testing.T, c *fakeConn, reason string) {
	t.Helper()
	msg := only(t, c)
	rc, ok := msg.Payload.(protocol.RoomClosed)
	if !ok || rc.Reason != reason {
		t.Fatalf("got %T %+v, want room_closed{%s}", msg.Payload, msg.Payload, reason)
	}
}

// setupRoom creates a room hosted by names[0] and joins the rest. It
// returns the room code and the connections, with their inboxes cleared.
func setupRoom(t *testing.T, m *Manager, names ...string) (string, []*fakeConn) {
	t.Helper()
	conns := make([]*fakeConn, len(names))
	conns[0] = newFakeConn()
	send(m, conns[0], "", createReq(names[0]))
	code := expectJoined(t, conns[0]).Room.Code
	for i, name := range names[1:] {
		c := newFakeConn()
		send(m, c, "", joinReq(code, name))
		expectJoined(t, c)
		conns[i+1] = c
	}
	for _, c := range conns {
		c.take()
	}
	return code, conns
}

func usernames(rs protocol.RoomState) []string {
	out := make([]string, len(rs.Players))
	for i, p := range rs.Players {
		out[i] = p.Username
	}
	return out
}
