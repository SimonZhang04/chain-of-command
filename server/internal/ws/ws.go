// Package ws is the WebSocket transport: the GET /ws endpoint, one read loop
// and one write goroutine per connection, keep-alive pings, and decoding of
// the protocol envelope. Upper layers (room logic) see only the Conn and
// Handler interfaces, so they can be unit-tested with fake connections.
package ws

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/gin-gonic/gin"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

// Path is the WebSocket endpoint.
const Path = "/ws"

// Defaults from docs/architecture.md §3.
const (
	DefaultReadLimit    = 64 << 10
	DefaultSendBuffer   = 32
	DefaultPingInterval = 20 * time.Second
	DefaultWriteTimeout = 10 * time.Second
)

// Conn is one client connection as seen by upper layers.
type Conn interface {
	// ID is unique among this server's connections.
	ID() string
	// Send queues msg for delivery and never blocks. If the connection's
	// outbound buffer is full, the connection is closed with a
	// policy-violation status instead. Sends after Close are dropped.
	Send(msg protocol.Message)
	// Close flushes messages already queued by Send, then closes the
	// connection with a normal-closure status and reason. It never blocks.
	Close(reason string)
}

// Handler receives decoded messages. Both methods are called from the
// connection's read goroutine: calls for one connection are sequential,
// calls for different connections are concurrent.
type Handler interface {
	// OnMessage is called for every valid client message.
	OnMessage(conn Conn, msg protocol.Message)
	// OnDisconnect is called exactly once per connection, after its last
	// OnMessage, however the connection ended.
	OnDisconnect(conn Conn)
}

// StubHandler answers every message with error{invalid_phase, "not
// implemented"}. It is a placeholder until room logic (#5) exists.
type StubHandler struct{}

// OnMessage implements Handler.
func (StubHandler) OnMessage(conn Conn, msg protocol.Message) {
	conn.Send(protocol.NewError(protocol.CodeInvalidPhase, "not implemented", msg.RequestID))
}

// OnDisconnect implements Handler.
func (StubHandler) OnDisconnect(Conn) {}

// Options tunes a Server. Zero fields use the defaults above.
type Options struct {
	ReadLimit    int64
	SendBuffer   int
	PingInterval time.Duration
	WriteTimeout time.Duration
	Logger       *slog.Logger
}

func (o Options) withDefaults() Options {
	if o.ReadLimit <= 0 {
		o.ReadLimit = DefaultReadLimit
	}
	if o.SendBuffer <= 0 {
		o.SendBuffer = DefaultSendBuffer
	}
	if o.PingInterval <= 0 {
		o.PingInterval = DefaultPingInterval
	}
	if o.WriteTimeout <= 0 {
		o.WriteTimeout = DefaultWriteTimeout
	}
	if o.Logger == nil {
		o.Logger = slog.Default()
	}
	return o
}

// Server accepts WebSocket connections and feeds them to a Handler.
type Server struct {
	handler Handler
	opts    Options

	mu     sync.Mutex
	conns  map[*conn]struct{}
	closed bool
	wg     sync.WaitGroup // one per live connection
}

// NewServer returns a Server delivering messages to h.
func NewServer(h Handler, opts Options) *Server {
	return &Server{handler: h, opts: opts.withDefaults(), conns: make(map[*conn]struct{})}
}

// Register adds GET /ws to r.
func (s *Server) Register(r gin.IRoutes) {
	r.GET(Path, s.Handle)
}

// Handle is the Gin handler for GET /ws.
func (s *Server) Handle(c *gin.Context) {
	s.ServeHTTP(c.Writer, c.Request)
}

// ServeHTTP upgrades the request and serves the connection until it ends.
func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		http.Error(w, "server shutting down", http.StatusServiceUnavailable)
		return
	}
	s.wg.Add(1)
	s.mu.Unlock()
	defer s.wg.Done()

	// Native iOS clients send no browser Origin, so any origin is allowed.
	wsc, err := websocket.Accept(w, r, &websocket.AcceptOptions{InsecureSkipVerify: true})
	if err != nil {
		s.opts.Logger.Debug("websocket accept failed", slog.String("error", err.Error()))
		return // Accept has already written the HTTP error.
	}
	wsc.SetReadLimit(s.opts.ReadLimit)

	c := &conn{
		id:      newConnID(),
		ws:      wsc,
		send:    make(chan []byte, s.opts.SendBuffer),
		closing: make(chan struct{}),
		logger:  s.opts.Logger,
	}
	// Cancelling ctx aborts any blocked read or write and drops the
	// socket without a close handshake.
	ctx, cancel := context.WithCancel(context.Background())
	c.abort = cancel
	s.add(c)
	defer s.remove(c)
	s.opts.Logger.Debug("websocket connected", slog.String("conn", c.id))

	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		defer cancel()
		c.writeLoop(ctx, s.opts.WriteTimeout)
	}()
	go func() {
		defer wg.Done()
		c.pingLoop(ctx, s.opts.PingInterval, s.opts.WriteTimeout)
	}()

	s.readLoop(ctx, c)
	cancel()
	wg.Wait()
	_ = wsc.CloseNow()
	s.handler.OnDisconnect(c)
	s.opts.Logger.Debug("websocket disconnected", slog.String("conn", c.id))
}

func (s *Server) readLoop(ctx context.Context, c *conn) {
	for {
		typ, data, err := c.ws.Read(ctx)
		if err != nil {
			return
		}
		if typ != websocket.MessageText {
			c.Send(protocol.NewError(protocol.CodeInvalidMessage, "Binary frames are not supported.", ""))
			continue
		}
		msg, err := protocol.Decode(data)
		if err != nil {
			var de *protocol.DecodeError
			reason, requestID := "Invalid message.", ""
			if errors.As(err, &de) {
				reason, requestID = de.Reason, de.RequestID
			}
			c.Send(protocol.NewError(protocol.CodeInvalidMessage, reason, requestID))
			continue
		}
		s.handler.OnMessage(c, msg)
	}
}

func (s *Server) add(c *conn) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.conns[c] = struct{}{}
	if s.closed {
		c.closeWith(websocket.StatusGoingAway, "server shutdown")
	}
}

func (s *Server) remove(c *conn) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.conns, c)
}

// Shutdown stops accepting connections, closes every open connection with
// a going-away status (after flushing messages already queued), and waits
// for them to finish. If ctx expires first, the remaining connections are
// dropped without a close handshake.
func (s *Server) Shutdown(ctx context.Context) error {
	s.mu.Lock()
	s.closed = true
	conns := make([]*conn, 0, len(s.conns))
	for c := range s.conns {
		conns = append(conns, c)
	}
	s.mu.Unlock()

	for _, c := range conns {
		c.closeWith(websocket.StatusGoingAway, "server shutdown")
	}
	done := make(chan struct{})
	go func() {
		s.wg.Wait()
		close(done)
	}()
	select {
	case <-done:
		return nil
	case <-ctx.Done():
		for _, c := range conns {
			c.abort()
		}
		<-done
		return ctx.Err()
	}
}

// conn implements Conn.
type conn struct {
	id     string
	ws     *websocket.Conn
	send   chan []byte
	logger *slog.Logger
	abort  context.CancelFunc

	closeOnce   sync.Once
	closing     chan struct{} // closed once Close is requested
	closeCode   websocket.StatusCode
	closeReason string
}

func (c *conn) ID() string { return c.id }

func (c *conn) Send(msg protocol.Message) {
	data, err := protocol.Encode(msg)
	if err != nil {
		c.logger.Error("encode outgoing message", slog.String("conn", c.id), slog.String("error", err.Error()))
		return
	}
	select {
	case <-c.closing:
		return
	default:
	}
	select {
	case c.send <- data:
	default:
		c.logger.Warn("send buffer full, closing connection", slog.String("conn", c.id))
		c.closeWith(websocket.StatusPolicyViolation, "send buffer full")
	}
}

func (c *conn) Close(reason string) {
	c.closeWith(websocket.StatusNormalClosure, reason)
}

func (c *conn) closeWith(code websocket.StatusCode, reason string) {
	if len(reason) > 120 { // close reasons are limited to 125 bytes
		reason = reason[:120]
	}
	c.closeOnce.Do(func() {
		c.closeCode, c.closeReason = code, reason
		close(c.closing)
	})
}

// isClosing reports whether Close has been requested.
func (c *conn) isClosing() bool {
	select {
	case <-c.closing:
		return true
	default:
		return false
	}
}

// writeLoop is the only goroutine that writes data frames. It returns when
// a write fails, ctx ends, or a requested close has been performed.
func (c *conn) writeLoop(ctx context.Context, timeout time.Duration) {
	for {
		select {
		case <-ctx.Done():
			return
		case data := <-c.send:
			if err := c.write(ctx, data, timeout); err != nil {
				return
			}
		case <-c.closing:
			if c.closeCode == websocket.StatusPolicyViolation {
				// A slow client has stopped reading: abandon its backlog and
				// drop it at once. It would never answer a close handshake,
				// and Close would wait (about 5 s) for that answer.
				_ = c.ws.CloseNow()
				return
			}
			// Otherwise flush what was queued before Close, so e.g.
			// room_closed arrives first, then close politely.
			c.flush(ctx, timeout)
			_ = c.ws.Close(c.closeCode, c.closeReason)
			return
		}
	}
}

func (c *conn) flush(ctx context.Context, timeout time.Duration) {
	for {
		select {
		case data := <-c.send:
			if err := c.write(ctx, data, timeout); err != nil {
				return
			}
		default:
			return
		}
	}
}

func (c *conn) write(ctx context.Context, data []byte, timeout time.Duration) error {
	wctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	return c.ws.Write(wctx, websocket.MessageText, data)
}

// pingLoop pings every interval. A ping without a pong within timeout
// means the peer is dead, so the connection is dropped.
func (c *conn) pingLoop(ctx context.Context, interval, timeout time.Duration) {
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			pctx, cancel := context.WithTimeout(ctx, timeout)
			err := c.ws.Ping(pctx)
			cancel()
			if err != nil {
				if ctx.Err() == nil {
					c.logger.Debug("ping failed, dropping connection", slog.String("conn", c.id), slog.String("error", err.Error()))
					c.abort()
				}
				return
			}
		}
	}
}

func newConnID() string {
	var b [8]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}
