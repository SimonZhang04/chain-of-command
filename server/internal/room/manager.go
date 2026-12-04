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
}

// Manager implements ws.Handler. Its mutex protects only its own maps,
// never room state, and is never held while waiting on a room.
type Manager struct {
	cfg    Config
	logger *slog.Logger
	// newCode generates candidate room codes. Replaced in tests.
	newCode func() string

	mu       sync.Mutex
	rooms    map[string]*Room // by code
	members  map[string]*Room // by connection ID
	shutdown bool
}

var _ ws.Handler = (*Manager)(nil)

// NewManager returns an empty Manager.
func NewManager(cfg Config, logger *slog.Logger) *Manager {
	if logger == nil {
		logger = slog.Default()
	}
	return &Manager{
		cfg:     cfg,
		logger:  logger,
		newCode: randomCode,
		rooms:   make(map[string]*Room),
		members: make(map[string]*Room),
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
	default:
		r := m.roomOf(conn)
		if r == nil || !r.call(func() { r.handleCommand(conn, msg) }) {
			sendError(conn, protocol.CodeNotInRoom, "You are not in a room.", msg.RequestID)
		}
	}
}

// OnDisconnect implements ws.Handler. A disconnect has the same effect as
// leave_room (PROTOCOL.md §7.3).
func (m *Manager) OnDisconnect(conn ws.Conn) {
	m.leave(conn)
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
