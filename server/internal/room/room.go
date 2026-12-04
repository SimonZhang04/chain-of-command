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
	phase   Phase // change ONLY via transitionTo (phase.go)
	hostID  string
	players []*player     // join order
	seating *seatingState // nil in lobby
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
		phase:   PhaseLobby,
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
	if r.phase != PhaseLobby {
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
	r.manager.detach(conn, r)
	if r.phase == PhaseLobby {
		r.removePlayer(p)
	} else {
		// After the game starts everyone, the host included, keeps their
		// seat and the game is paused until they are back (§7.3). The host
		// never changes once the game has started.
		p.connected = false
	}
	if r.connectedCount() == 0 {
		r.destroy()
		return
	}
	if r.phase == PhaseLobby && p.id == r.hostID {
		// Lobby host migration: the earliest-joined remaining player
		// becomes host. Nothing is saved for the leaver; they may join
		// again as a new player.
		r.hostID = r.players[0].id
	}
	r.version++
	r.broadcast(nil)
}

// handleCommand handles every room command other than create, join and
// leave.
func (r *Room) handleCommand(conn ws.Conn, msg protocol.Message) {
	p := r.playerByConn(conn)
	if p == nil {
		sendError(conn, protocol.CodeNotInRoom, "You are not in a room.", msg.RequestID)
		return
	}
	switch msg.Payload.(type) {
	case protocol.StartGame:
		r.handleStartGame(p, msg.RequestID)
	default:
		if r.paused() {
			sendError(conn, protocol.CodeInvalidPhase, pausedMessage, msg.RequestID)
			return
		}
		// The seating commands arrive in #8 and #9.
		sendError(conn, protocol.CodeInvalidPhase, "not implemented", msg.RequestID)
	}
}

func (r *Room) handleStartGame(p *player, requestID string) {
	if p.id != r.hostID {
		sendError(p.conn, protocol.CodeNotHost, "Only the host can start the game.", requestID)
		return
	}
	if r.phase != PhaseLobby {
		sendError(p.conn, protocol.CodeInvalidPhase, "The game has already started.", requestID)
		return
	}
	if r.connectedCount() < r.cfg.MinPlayers {
		sendError(p.conn, protocol.CodeNotEnoughPlayers,
			fmt.Sprintf("At least %d players are needed to start.", r.cfg.MinPlayers), requestID)
		return
	}
	if err := r.transitionTo(PhaseSeating); err != nil {
		// Unreachable: the phase was checked above.
		r.manager.logger.Error("start_game", "error", err.Error())
		sendError(p.conn, protocol.CodeInvalidPhase, "The game can't be started now.", requestID)
	}
}

// pausedMessage is the error text for in-game commands sent while the game
// is paused.
const pausedMessage = "The game is paused until every player is back."

// paused reports whether the game is paused: it has started and at least
// one player is disconnected. While paused, every in-game command is
// rejected with invalid_phase (PROTOCOL.md §7.3). This is temporary until
// mid-game reconnect exists; with no way back in, the pause lasts until the
// room is destroyed.
func (r *Room) paused() bool {
	if r.phase == PhaseLobby {
		return false
	}
	return r.connectedCount() < len(r.players)
}

func (r *Room) connectedCount() int {
	n := 0
	for _, p := range r.players {
		if p.connected {
			n++
		}
	}
	return n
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

// playerByConn returns the connected player using conn, if any. A player
// marked disconnected no longer owns their socket.
func (r *Room) playerByConn(conn ws.Conn) *player {
	for _, p := range r.players {
		if p.connected && p.conn.ID() == conn.ID() {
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
	rs := protocol.RoomState{
		Code:         r.code,
		Version:      r.version,
		Phase:        string(r.phase),
		HostPlayerID: r.hostID,
		MinPlayers:   r.cfg.MinPlayers,
		MaxPlayers:   r.cfg.MaxPlayers,
		Players:      players,
	}
	if r.seating != nil {
		rs.Seating = r.seating.snapshot()
	}
	return rs
}
