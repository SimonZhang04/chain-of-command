// Package room holds all room state. Each Room is an actor: one goroutine
// that processes commands one at a time and is the only code touching that
// room's state. The Manager maps room codes and connections to rooms and
// routes each incoming message to the right actor (docs/architecture.md §4).
package room

import (
	"log/slog"
	"sync"
	"time"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/ws"
)

// Config is the room settings taken from the server configuration.
type Config struct {
	// MinPlayers is how many connected players start_game needs.
	MinPlayers int
	// MaxPlayers is a room's capacity.
	MaxPlayers int
	// DetectionWindow is sent to clients as seating.detection.windowMs.
	DetectionWindow time.Duration
	// DetectionTimeout is the hard deadline for a detection attempt,
	// measured from its start (§8). Zero means DefaultDetectionTimeout.
	DetectionTimeout time.Duration
	// ReconnectGrace is how long a player whose socket dropped keeps their
	// lobby seat, and how long a room with nobody connected survives
	// (PROTOCOL.md §7.3). Zero means DefaultReconnectGrace.
	ReconnectGrace time.Duration
}

// DefaultReconnectGrace is used when Config.ReconnectGrace is zero.
const DefaultReconnectGrace = 2 * time.Minute

// DefaultDetectionTimeout is used when Config.DetectionTimeout is zero.
const DefaultDetectionTimeout = 5 * time.Second

// afterFunc runs f once after d unless the returned stop function is called
// first. f runs on its own goroutine, so it must hand work to a room actor
// (Room.call) rather than touch room state. Replaced in tests.
type afterFunc func(d time.Duration, f func()) (stop func() bool)

func realAfterFunc(d time.Duration, f func()) func() bool {
	return time.AfterFunc(d, f).Stop
}

// Manager implements ws.Handler. Its mutex protects only its own maps,
// never room state, and is never held while waiting on a room.
type Manager struct {
	cfg    Config
	logger *slog.Logger
	// newCode generates candidate room codes. Replaced in tests.
	newCode func() string
	// afterFunc schedules grace-period expiry. Replaced in tests.
	afterFunc afterFunc

	mu       sync.Mutex
	rooms    map[string]*Room // by code
	members  map[string]*Room // by connection ID
	sessions map[string]*Room // by resumable session token
	shutdown bool
}

var _ ws.Handler = (*Manager)(nil)

// NewManager returns an empty Manager.
func NewManager(cfg Config, logger *slog.Logger) *Manager {
	if logger == nil {
		logger = slog.Default()
	}
	if cfg.ReconnectGrace <= 0 {
		cfg.ReconnectGrace = DefaultReconnectGrace
	}
	if cfg.DetectionTimeout <= 0 {
		cfg.DetectionTimeout = DefaultDetectionTimeout
	}
	return &Manager{
		cfg:       cfg,
		logger:    logger,
		newCode:   randomCode,
		afterFunc: realAfterFunc,
		rooms:     make(map[string]*Room),
		members:   make(map[string]*Room),
		sessions:  make(map[string]*Room),
	}
}

// OnMessage implements ws.Handler. It handles the message completely
// (including waiting for the room actor) before returning, so the next
// message from the same connection sees its effect, e.g. on membership.
func (m *Manager) OnMessage(conn ws.Conn, msg protocol.Message) {
	switch p := msg.Payload.(type) {
	case protocol.CreateRoom:
		m.handleCreate(conn, msg.RequestID, p)
	case protocol.JoinRoom:
		m.handleJoin(conn, msg.RequestID, p)
	case protocol.LeaveRoom:
		m.leave(conn)
	case protocol.ResumeSession:
		m.handleResume(conn, msg.RequestID, p)
	default:
		r := m.roomOf(conn)
		if r == nil || !r.call(func() { r.handleCommand(conn, msg) }) {
			sendError(conn, protocol.CodeNotInRoom, "You are not in a room.", msg.RequestID)
		}
	}
}

// OnDisconnect implements ws.Handler. Unlike leave_room, a dropped socket
// keeps the player's seat for the reconnect grace period, so they can come
// back with resume_session (PROTOCOL.md §7.3).
func (m *Manager) OnDisconnect(conn ws.Conn) {
	r := m.roomOf(conn)
	if r == nil {
		return
	}
	r.call(func() { r.handleDisconnect(conn) })
}

func (m *Manager) leave(conn ws.Conn) {
	r := m.roomOf(conn)
	if r == nil {
		return // leaving is idempotent: no error
	}
	r.call(func() { r.handleLeave(conn) })
}

func (m *Manager) handleCreate(conn ws.Conn, requestID string, p protocol.CreateRoom) {
	if m.roomOf(conn) != nil {
		sendError(conn, protocol.CodeAlreadyInRoom, "You are already in a room.", requestID)
		return
	}
	if p.ProtocolVersion != protocol.ProtocolVersion {
		sendError(conn, protocol.CodeUnsupportedProtocolVersion, "Unsupported protocol version.", requestID)
		return
	}
	username, err := ValidateUsername(p.Username)
	if err != nil {
		sendError(conn, protocol.CodeInvalidUsername, err.Error(), requestID)
		return
	}

	m.mu.Lock()
	if m.shutdown {
		m.mu.Unlock()
		return // the socket is about to be closed
	}
	code := m.newCode()
	for m.rooms[code] != nil {
		code = m.newCode()
	}
	r := newRoom(m, code, conn, username)
	m.rooms[code] = r
	m.members[conn.ID()] = r
	m.sessions[r.players[0].sessionToken] = r
	m.mu.Unlock()

	// room_joined is built before the actor starts, so nothing else can
	// touch the state yet.
	joined := r.joinedMessage(r.players[0])
	go r.run()
	conn.Send(joined)
	m.logger.Info("room created", slog.String("room", code))
}

func (m *Manager) handleJoin(conn ws.Conn, requestID string, p protocol.JoinRoom) {
	if m.roomOf(conn) != nil {
		sendError(conn, protocol.CodeAlreadyInRoom, "You are already in a room.", requestID)
		return
	}
	if p.ProtocolVersion != protocol.ProtocolVersion {
		sendError(conn, protocol.CodeUnsupportedProtocolVersion, "Unsupported protocol version.", requestID)
		return
	}
	username, err := ValidateUsername(p.Username)
	if err != nil {
		sendError(conn, protocol.CodeInvalidUsername, err.Error(), requestID)
		return
	}
	var r *Room
	if code, ok := NormalizeCode(p.RoomCode); ok {
		m.mu.Lock()
		r = m.rooms[code]
		m.mu.Unlock()
	}
	if r == nil || !r.call(func() { r.handleJoin(conn, requestID, username) }) {
		sendError(conn, protocol.CodeRoomNotFound, "No room has that code.", requestID)
	}
}

func (m *Manager) handleResume(conn ws.Conn, requestID string, p protocol.ResumeSession) {
	if m.roomOf(conn) != nil {
		sendError(conn, protocol.CodeAlreadyInRoom, "You are already in a room.", requestID)
		return
	}
	if p.ProtocolVersion != protocol.ProtocolVersion {
		sendError(conn, protocol.CodeUnsupportedProtocolVersion, "Unsupported protocol version.", requestID)
		return
	}
	m.mu.Lock()
	r := m.sessions[p.SessionToken]
	m.mu.Unlock()
	if r == nil || !r.call(func() { r.handleResume(conn, requestID, p.SessionToken) }) {
		sendError(conn, protocol.CodeSessionNotFound, sessionNotFoundMessage, requestID)
	}
}

const sessionNotFoundMessage = "That session has expired or the room is gone."

// Shutdown sends room_closed{server_shutdown} to every player and destroys
// every room. Create and join requests are ignored from then on. The
// caller closes the sockets afterwards (ws.Server.Shutdown).
func (m *Manager) Shutdown() {
	m.mu.Lock()
	m.shutdown = true
	rooms := make([]*Room, 0, len(m.rooms))
	for _, r := range m.rooms {
		rooms = append(rooms, r)
	}
	m.mu.Unlock()

	for _, r := range rooms {
		r.call(func() { r.close(protocol.ReasonServerShutdown, nil) })
	}
}

// roomCount returns the number of live rooms.
func (m *Manager) roomCount() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.rooms)
}

func (m *Manager) roomOf(conn ws.Conn) *Room {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.members[conn.ID()]
}

// The methods below are called by room actors.

func (m *Manager) attach(conn ws.Conn, r *Room) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.members[conn.ID()] = r
}

func (m *Manager) detach(conn ws.Conn, r *Room) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.members[conn.ID()] == r {
		delete(m.members, conn.ID())
	}
}

func (m *Manager) registerSession(token string, r *Room) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.sessions[token] = r
}

func (m *Manager) unregisterSession(token string, r *Room) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.sessions[token] == r {
		delete(m.sessions, token)
	}
}

func (m *Manager) removeRoom(r *Room) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.rooms[r.code] == r {
		delete(m.rooms, r.code)
	}
	m.logger.Info("room destroyed", slog.String("room", r.code))
}

func sendError(conn ws.Conn, code, message, requestID string) {
	conn.Send(protocol.NewError(code, message, requestID))
}
