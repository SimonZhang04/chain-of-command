package ws

import (
	"context"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"go.uber.org/goleak"

	"github.com/SimonZhang04/chain-of-command/server/internal/httpserver"
	"github.com/SimonZhang04/chain-of-command/server/internal/logging"
	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

func TestMain(m *testing.M) {
	goleak.VerifyTestMain(m)
}

var testLogger = logging.New(io.Discard, slog.LevelInfo)

// recorder is a Handler that records calls.
type recorder struct {
	mu          sync.Mutex
	messages    []protocol.Message
	conns       map[string]Conn
	disconnects map[string]int
	onMessage   chan Conn
	onDisc      chan Conn
}

func newRecorder() *recorder {
	return &recorder{
		conns:       map[string]Conn{},
		disconnects: map[string]int{},
		onMessage:   make(chan Conn, 100),
		onDisc:      make(chan Conn, 100),
	}
}

func (r *recorder) OnMessage(c Conn, msg protocol.Message) {
	r.mu.Lock()
	r.messages = append(r.messages, msg)
	r.conns[c.ID()] = c
	r.mu.Unlock()
	r.onMessage <- c
}

func (r *recorder) OnDisconnect(c Conn) {
	r.mu.Lock()
	r.disconnects[c.ID()]++
	r.mu.Unlock()
	r.onDisc <- c
}

func (r *recorder) disconnectCount(id string) int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.disconnects[id]
}

// startServer serves srv through the real Gin router, as main does.
func startServer(t *testing.T, h Handler, opts Options) (*Server, string) {
	t.Helper()
	opts.Logger = testLogger
	srv := NewServer(h, opts)
	router := httpserver.NewRouter(testLogger, false)
	srv.Register(router)
	hs := httptest.NewServer(router)
	t.Cleanup(func() {
		_ = srv.Shutdown(context.Background())
		hs.Close()
	})
	return srv, "ws" + strings.TrimPrefix(hs.URL, "http") + Path
}

func dial(t *testing.T, url string) *websocket.Conn {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	c, resp, err := websocket.Dial(ctx, url, nil)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	if resp.Body != nil {
		resp.Body.Close()
	}
	c.SetReadLimit(1 << 20)
	t.Cleanup(func() { _ = c.CloseNow() })
	return c
}

func write(t *testing.T, c *websocket.Conn, typ websocket.MessageType, s string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := c.Write(ctx, typ, []byte(s)); err != nil {
		t.Fatalf("write: %v", err)
	}
}

func readMsg(t *testing.T, c *websocket.Conn) protocol.Message {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, data, err := c.Read(ctx)
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	msg, err := protocol.DecodeServer(data)
	if err != nil {
		t.Fatalf("decode %s: %v", data, err)
	}
	return msg
}

func expectError(t *testing.T, c *websocket.Conn, code, requestID string) {
	t.Helper()
	msg := readMsg(t, c)
	e, ok := msg.Payload.(protocol.Error)
	if !ok {
		t.Fatalf("got %T, want error", msg.Payload)
	}
	if e.Code != code || e.RequestID != requestID {
		t.Fatalf("got error{%s, requestId %q}, want {%s, %q}", e.Code, e.RequestID, code, requestID)
	}
	if msg.RequestID != "" {
		t.Errorf("error envelope has requestId %q, want none", msg.RequestID)
	}
}

func waitFor[T any](t *testing.T, ch <-chan T, what string) T {
	t.Helper()
	select {
	case v := <-ch:
		return v
	case <-time.After(5 * time.Second):
		t.Fatalf("timed out waiting for %s", what)
		panic("unreachable")
	}
}

func TestInvalidMessagesKeepConnectionOpen(t *testing.T) {
	rec := newRecorder()
	_, url := startServer(t, rec, Options{})
	c := dial(t, url)

	write(t, c, websocket.MessageText, "garbage")
	expectError(t, c, protocol.CodeInvalidMessage, "")

	write(t, c, websocket.MessageBinary, `{"type":"leave_room","payload":{}}`)
	expectError(t, c, protocol.CodeInvalidMessage, "")

	write(t, c, websocket.MessageText, `{"type":"dance","requestId":"r1","payload":{}}`)
	expectError(t, c, protocol.CodeInvalidMessage, "r1")

	write(t, c, websocket.MessageText, `{"type":"create_room","requestId":"r2","payload":{"protocolVersion":1}}`)
	expectError(t, c, protocol.CodeInvalidMessage, "r2")

	// Still usable: a valid message reaches the handler.
	write(t, c, websocket.MessageText, `{"type":"create_room","requestId":"r3","payload":{"protocolVersion":1,"username":"Alice"}}`)
	waitFor(t, rec.onMessage, "OnMessage")
	rec.mu.Lock()
	msgs := append([]protocol.Message(nil), rec.messages...)
	rec.mu.Unlock()
	if len(msgs) != 1 {
		t.Fatalf("handler got %d messages, want 1 (invalid ones must not reach it)", len(msgs))
	}
	want := protocol.CreateRoom{ProtocolVersion: 1, Username: "Alice"}
	if msgs[0].RequestID != "r3" || msgs[0].Payload != want {
		t.Errorf("handler got %+v", msgs[0])
	}
}

func TestStubHandlerRepliesNotImplemented(t *testing.T) {
	_, url := startServer(t, StubHandler{}, Options{})
	c := dial(t, url)
	write(t, c, websocket.MessageText, `{"type":"start_game","requestId":"r7","payload":{}}`)
	msg := readMsg(t, c)
	e, ok := msg.Payload.(protocol.Error)
	if !ok || e.Code != protocol.CodeInvalidPhase || e.Message != "not implemented" || e.RequestID != "r7" {
		t.Errorf("got %+v, want error{invalid_phase, not implemented, r7}", msg.Payload)
	}
}

func TestClientCloseCallsOnDisconnectOnce(t *testing.T) {
	rec := newRecorder()
	srv, url := startServer(t, rec, Options{})
	c := dial(t, url)
	write(t, c, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
	conn := waitFor(t, rec.onMessage, "OnMessage")

	if err := c.Close(websocket.StatusNormalClosure, "bye"); err != nil {
		t.Fatalf("client close: %v", err)
	}
	got := waitFor(t, rec.onDisc, "OnDisconnect")
	if got.ID() != conn.ID() {
		t.Errorf("OnDisconnect for %s, want %s", got.ID(), conn.ID())
	}
	// Shutdown waits for every connection goroutine, so any second
	// OnDisconnect would have happened by now.
	if err := srv.Shutdown(context.Background()); err != nil {
		t.Fatal(err)
	}
	if n := rec.disconnectCount(conn.ID()); n != 1 {
		t.Errorf("OnDisconnect called %d times, want 1", n)
	}
	// Sending to a closed connection is a silent no-op.
	conn.Send(protocol.NewError(protocol.CodeInvalidPhase, "late", ""))
	conn.Close("again")
}

func TestServerSendAndClose(t *testing.T) {
	rec := newRecorder()
	_, url := startServer(t, rec, Options{})
	c := dial(t, url)
	write(t, c, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
	conn := waitFor(t, rec.onMessage, "OnMessage")

	conn.Send(protocol.Message{Payload: protocol.RoomClosed{Reason: protocol.ReasonHostLeft}})
	conn.Close("done")

	msg := readMsg(t, c)
	if rc, ok := msg.Payload.(protocol.RoomClosed); !ok || rc.Reason != protocol.ReasonHostLeft {
		t.Fatalf("got %+v, want room_closed{host_left}", msg.Payload)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, _, err := c.Read(ctx)
	if websocket.CloseStatus(err) != websocket.StatusNormalClosure {
		t.Errorf("close status = %v (%v), want normal closure", websocket.CloseStatus(err), err)
	}
	waitFor(t, rec.onDisc, "OnDisconnect")
}

// A client dropped for a full send buffer has stopped reading, so it will
// never answer a close handshake. The server must not wait for one (the
// library would wait about 5 s). Regression test for the flake in
// TestSlowClientDoesNotBlockOthers: when the write loop was idle at the
// moment of closing, the disconnect landed right at its 5 s limit.
func TestSlowClientIsDroppedWithoutWaitingForCloseHandshake(t *testing.T) {
	rec := newRecorder()
	_, url := startServer(t, rec, Options{WriteTimeout: 500 * time.Millisecond})

	slow := dial(t, url) // never reads after this point
	write(t, slow, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
	slowConn := waitFor(t, rec.onMessage, "slow OnMessage").(*conn)

	start := time.Now()
	slowConn.closeWith(websocket.StatusPolicyViolation, "send buffer full")
	waitFor(t, rec.onDisc, "slow OnDisconnect")
	if d := time.Since(start); d > 2*time.Second {
		t.Errorf("dropping a non-reading client took %v; it should not wait for a close handshake", d)
	}
}

func TestSlowClientDoesNotBlockOthers(t *testing.T) {
	rec := newRecorder()
	_, url := startServer(t, rec, Options{SendBuffer: 4, WriteTimeout: 500 * time.Millisecond})

	slow := dial(t, url) // never reads after this point
	write(t, slow, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
	slowConn := waitFor(t, rec.onMessage, "slow OnMessage").(*conn)

	fast := dial(t, url)
	write(t, fast, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
	fastConn := waitFor(t, rec.onMessage, "fast OnMessage")

	big := protocol.NewError(protocol.CodeInvalidPhase, strings.Repeat("x", 60<<10), "")
	small := protocol.NewError(protocol.CodeInvalidPhase, "hello", "")

	// Flood the slow client until its kernel buffers and send queue fill
	// up. Every Send must return immediately, and the fast client must
	// keep receiving in between.
	start := time.Now()
	for i := 0; i < 2000 && !slowConn.isClosing(); i++ {
		slowConn.Send(big)
	}
	if d := time.Since(start); d > 3*time.Second {
		t.Errorf("Sends to a non-reading client took %v; Send must not block", d)
	}
	if !slowConn.isClosing() {
		t.Fatal("slow connection was never closed for a full send buffer")
	}
	if slowConn.closeCode != websocket.StatusPolicyViolation {
		t.Errorf("close code = %v, want policy violation", slowConn.closeCode)
	}

	for i := 0; i < 10; i++ {
		fastConn.Send(small)
		if e, ok := readMsg(t, fast).Payload.(protocol.Error); !ok || e.Message != "hello" {
			t.Fatalf("fast client got %+v", e)
		}
	}

	// The slow connection is torn down (after its pending write times out).
	got := waitFor(t, rec.onDisc, "slow OnDisconnect")
	if got.ID() != slowConn.ID() {
		t.Errorf("disconnected %s, want slow %s", got.ID(), slowConn.ID())
	}
}

func TestPingTimeoutDropsDeadClient(t *testing.T) {
	rec := newRecorder()
	_, url := startServer(t, rec, Options{PingInterval: 50 * time.Millisecond, WriteTimeout: 200 * time.Millisecond})
	c := dial(t, url)
	write(t, c, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
	waitFor(t, rec.onMessage, "OnMessage")
	// The client never reads, so it never answers pings.
	waitFor(t, rec.onDisc, "OnDisconnect after unanswered ping")
}

func TestPingsKeepLiveClientConnected(t *testing.T) {
	rec := newRecorder()
	_, url := startServer(t, rec, Options{PingInterval: 20 * time.Millisecond, WriteTimeout: 500 * time.Millisecond})
	c := dial(t, url)
	// A reading client answers pings automatically.
	ctx, cancel := context.WithCancel(context.Background())
	readDone := make(chan struct{})
	go func() {
		defer close(readDone)
		for {
			if _, _, err := c.Read(ctx); err != nil {
				return
			}
		}
	}()
	select {
	case <-rec.onDisc:
		t.Fatal("live client was disconnected")
	case <-time.After(300 * time.Millisecond):
	}
	cancel()
	<-readDone
}

func TestReadLimit(t *testing.T) {
	rec := newRecorder()
	_, url := startServer(t, rec, Options{})
	c := dial(t, url)
	huge := `{"type":"leave_room","payload":{"pad":"` + strings.Repeat("x", DefaultReadLimit) + `"}}`
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = c.Write(ctx, websocket.MessageText, []byte(huge))
	_, _, err := c.Read(ctx)
	if websocket.CloseStatus(err) != websocket.StatusMessageTooBig {
		t.Errorf("close status = %v (%v), want message too big", websocket.CloseStatus(err), err)
	}
	waitFor(t, rec.onDisc, "OnDisconnect")
}

func TestShutdownClosesAllConnections(t *testing.T) {
	rec := newRecorder()
	srv, url := startServer(t, rec, Options{})
	clients := []*websocket.Conn{dial(t, url), dial(t, url), dial(t, url)}
	for _, c := range clients {
		write(t, c, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
		conn := waitFor(t, rec.onMessage, "OnMessage")
		// Queued before shutdown, so it must be delivered before the close.
		conn.Send(protocol.Message{Payload: protocol.RoomClosed{Reason: protocol.ReasonServerShutdown}})
	}

	errc := make(chan error, 1)
	go func() { errc <- srv.Shutdown(context.Background()) }()

	for _, c := range clients {
		msg := readMsg(t, c)
		if _, ok := msg.Payload.(protocol.RoomClosed); !ok {
			t.Errorf("got %T, want room_closed before close", msg.Payload)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		_, _, err := c.Read(ctx)
		cancel()
		if websocket.CloseStatus(err) != websocket.StatusGoingAway {
			t.Errorf("close status = %v (%v), want going away", websocket.CloseStatus(err), err)
		}
	}
	if err := waitFor(t, errc, "Shutdown"); err != nil {
		t.Errorf("Shutdown: %v", err)
	}
	for range clients {
		waitFor(t, rec.onDisc, "OnDisconnect")
	}

	// New connections are refused.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, resp, err := websocket.Dial(ctx, url, nil)
	if err == nil {
		t.Fatal("dial after shutdown succeeded")
	}
	if resp == nil || resp.StatusCode != http.StatusServiceUnavailable {
		t.Errorf("dial after shutdown: resp %v, want 503", resp)
	}
	if resp != nil && resp.Body != nil {
		resp.Body.Close()
	}
}

func TestShutdownDeadlineDropsConnections(t *testing.T) {
	rec := newRecorder()
	srv, url := startServer(t, rec, Options{})
	c := dial(t, url) // never reads, so the close handshake can't finish
	write(t, c, websocket.MessageText, `{"type":"leave_room","payload":{}}`)
	waitFor(t, rec.onMessage, "OnMessage")

	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	start := time.Now()
	_ = srv.Shutdown(ctx)
	if d := time.Since(start); d > 3*time.Second {
		t.Errorf("Shutdown took %v after its deadline", d)
	}
	waitFor(t, rec.onDisc, "OnDisconnect")
}
