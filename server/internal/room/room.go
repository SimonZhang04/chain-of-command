package room

import (
	"fmt"
	"strings"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/ws"
)

// Room is one game room. All fields below the marker are owned by the
// room's goroutine (run) and may only be touched inside a command.
type Room struct {
	code    string
	manager *Manager
	cfg     Config
	cmds    chan func()
	done    chan struct{} // closed when the actor exits

	// ---- actor-owned state ----
	version int
	phase   string
	hostID  string
	players []*player // join order
	closed  bool
}

type player struct {
	id           string
	username     string
	sessionToken string // reserved for reconnect (M3)
	conn         ws.Conn
	connected    bool
}

// newRoom builds a lobby with host as its only player, at version 1. The
// actor is not started yet.
func newRoom(m *Manager, code string, hostConn ws.Conn, hostName string) *Room {
	host := &player{
		id:           newPlayerID(),
		username:     hostName,
		sessionToken: newSessionToken(),
		conn:         hostConn,
		connected:    true,
	}
	return &Room{
		code:    code,
		manager: m,
		cfg:     m.cfg,
		cmds:    make(chan func()),
		done:    make(chan struct{}),
		version: 1,
		phase:   protocol.PhaseLobby,
		hostID:  host.id,
		players: []*player{host},
	}
}

// run is the actor loop.
func (r *Room) run() {
	defer close(r.done)
	for !r.closed {
		(<-r.cmds)()
	}
}

// call runs fn on the room's goroutine and waits for it to finish. It
// returns false, without running fn, if the room has already been
// destroyed.
func (r *Room) call(fn func()) bool {
	finished := make(chan struct{})
	select {
	case r.cmds <- func() { defer close(finished); fn() }:
	case <-r.done:
		return false
	}
	<-finished
	return true
}

// ---- Commands. Everything below runs on the room's goroutine. ----

func (r *Room) handleJoin(conn ws.Conn, requestID, username string) {
	if r.phase != protocol.PhaseLobby {
		sendError(conn, protocol.CodeGameInProgress, "The game has already started.", requestID)
		return
	}
	if len(r.players) >= r.cfg.MaxPlayers {
		sendError(conn, protocol.CodeRoomFull, "The room is full.", requestID)
		return
	}
	for _, p := range r.players {
		if strings.EqualFold(p.username, username) {
			sendError(conn, protocol.CodeUsernameTaken, fmt.Sprintf("Username %q is already taken in this room.", username), requestID)
			return
		}
	}
	p := &player{
		id:           newPlayerID(),
		username:     username,
		sessionToken: newSessionToken(),
		conn:         conn,
		connected:    true,
	}
	r.players = append(r.players, p)
	r.version++
	r.manager.attach(conn, r)
	conn.Send(r.joinedMessage(p))
	r.broadcast(p)
}

func (r *Room) handleLeave(conn ws.Conn) {
	p := r.playerByConn(conn)
	if p == nil {
		return
	}
	r.removePlayer(p)
	r.manager.detach(conn, r)
	if len(r.players) == 0 {
		r.destroy()
		return
	}
	if p.id == r.hostID {
		// Host migration: the earliest-joined remaining player becomes
		// host. Nothing is saved for the leaver; they may join again as a
		// new player.
		r.hostID = r.players[0].id
	}
	r.version++
	r.broadcast(nil)
}

// handleCommand handles every room command other than create, join and
// leave.
func (r *Room) handleCommand(conn ws.Conn, msg protocol.Message) {
	if r.playerByConn(conn) == nil {
		sendError(conn, protocol.CodeNotInRoom, "You are not in a room.", msg.RequestID)
		return
	}
	// start_game and the seating commands arrive in #6, #8 and #9.
	sendError(conn, protocol.CodeInvalidPhase, "not implemented", msg.RequestID)
}

// close sends room_closed{reason} to every connected player except skip,
// detaches everyone and destroys the room.
func (r *Room) close(reason string, skip *player) {
	msg := protocol.Message{Payload: protocol.RoomClosed{Reason: reason}}
	for _, p := range r.players {
		if p != skip && p.connected {
			p.conn.Send(msg)
		}
	}
	r.destroy()
}

// destroy detaches every player, unregisters the room and stops the actor.
func (r *Room) destroy() {
	for _, p := range r.players {
		r.manager.detach(p.conn, r)
	}
	r.manager.removeRoom(r)
	r.closed = true
}

func (r *Room) removePlayer(target *player) {
	kept := r.players[:0]
	for _, p := range r.players {
		if p != target {
			kept = append(kept, p)
		}
	}
	r.players = kept
}

func (r *Room) playerByConn(conn ws.Conn) *player {
	for _, p := range r.players {
		if p.conn.ID() == conn.ID() {
			return p
		}
	}
	return nil
}

// broadcast sends room_state to every connected player except skip.
func (r *Room) broadcast(skip *player) {
	msg := protocol.Message{Payload: protocol.RoomStateMessage{Room: r.snapshot()}}
	for _, p := range r.players {
		if p != skip && p.connected {
			p.conn.Send(msg)
		}
	}
}

func (r *Room) joinedMessage(p *player) protocol.Message {
	return protocol.Message{Payload: protocol.RoomJoined{
		PlayerID:     p.id,
		SessionToken: p.sessionToken,
		Room:         r.snapshot(),
	}}
}

func (r *Room) snapshot() protocol.RoomState {
	players := make([]protocol.PlayerInfo, len(r.players))
	for i, p := range r.players {
		players[i] = protocol.PlayerInfo{
			ID:        p.id,
			Username:  p.username,
			IsHost:    p.id == r.hostID,
			Connected: p.connected,
		}
	}
	return protocol.RoomState{
		Code:         r.code,
		Version:      r.version,
		Phase:        r.phase,
		HostPlayerID: r.hostID,
		MinPlayers:   r.cfg.MinPlayers,
		MaxPlayers:   r.cfg.MaxPlayers,
		Players:      players,
	}
}
