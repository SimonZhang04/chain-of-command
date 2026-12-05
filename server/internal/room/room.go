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
	players []*player         // join order
	seating *seatingState     // nil in lobby
	attempt *detectionAttempt // running seat-detection attempt, if any (detection.go)
	closed  bool
}

type player struct {
	id           string
	username     string
	sessionToken string // resume_session key (§7.11); revoked on leave_room
	conn         ws.Conn
	connected    bool

	// Reconnect grace (§7.3). While graceStop != nil the player's socket
	// dropped and the grace timer is running. graceGen invalidates timers
	// that fire after the player resumed or dropped again.
	graceStop func() bool
	graceGen  int
}

// inGrace reports whether the player dropped and their grace period is
// still running.
func (p *player) inGrace() bool { return !p.connected && p.graceStop != nil }

// stopGrace cancels a pending grace timer, if any.
func (p *player) stopGrace() {
	if p.graceStop != nil {
		p.graceStop()
		p.graceStop = nil
	}
	p.graceGen++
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
	r.manager.registerSession(p.sessionToken, r)
	conn.Send(r.joinedMessage(p))
	r.broadcast(p)
}

// handleLeave is an explicit leave_room: immediate, and the session can't be
// resumed (§7.3). A dropped socket goes through handleDisconnect instead.
func (r *Room) handleLeave(conn ws.Conn) {
	p := r.playerByConn(conn)
	if p == nil {
		return
	}
	r.manager.detach(conn, r)
	r.revokeSession(p)
	if r.phase == PhaseLobby {
		r.removePlayer(p)
	} else {
		// After the game starts everyone, the host included, keeps their
		// seat. The game is paused while they are away (§7.3). The host
		// never changes once the game has started.
		p.connected = false
	}
	if r.reapIfEmpty() {
		return
	}
	if r.phase == PhaseLobby && p.id == r.hostID {
		r.migrateHost()
	}
	r.version++
	r.broadcast(nil)
	r.detectionPlayerGone(p)
}

// handleDisconnect is a dropped socket: the player keeps their seat, marked
// connected: false, and can come back with resume_session. In the lobby the
// seat is released when the grace period expires (§7.3).
func (r *Room) handleDisconnect(conn ws.Conn) {
	p := r.playerByConn(conn)
	if p == nil {
		return
	}
	r.manager.detach(conn, r)
	p.connected = false
	p.stopGrace()
	gen := p.graceGen
	p.graceStop = r.manager.afterFunc(r.cfg.ReconnectGrace, func() {
		r.call(func() { r.expireGrace(p, gen) })
	})
	r.manager.logger.Info("player disconnected", "room", r.code, "player", p.id)
	r.version++
	r.broadcast(nil)
	// A dropped player no longer counts as an expected reporter, so they
	// don't hold up early completion (§8). Their game is paused now, so later
	// reports are rejected; the attempt then ends on its timeout.
	r.detectionPlayerGone(p)
}

// handleResume gives a player their seat back on a new socket (§7.11).
func (r *Room) handleResume(conn ws.Conn, requestID, token string) {
	p := r.playerByToken(token)
	if p == nil {
		sendError(conn, protocol.CodeSessionNotFound, sessionNotFoundMessage, requestID)
		return
	}
	if p.connected {
		// The server hasn't noticed the old socket drop yet. The new socket
		// takes over the seat; the old one is no longer this player's.
		r.manager.detach(p.conn, r)
	}
	p.stopGrace()
	p.conn = conn
	p.connected = true
	r.manager.attach(conn, r)
	r.manager.logger.Info("player resumed", "room", r.code, "player", p.id)
	r.version++
	conn.Send(r.joinedMessage(p))
	r.broadcast(p)
}

// expireGrace runs when a dropped player's grace period ends. In the lobby
// they lose their seat (with host migration). In a game they keep it and
// can still resume while the room exists.
func (r *Room) expireGrace(p *player, gen int) {
	if p.connected || p.graceGen != gen || !r.hasPlayer(p) {
		return // resumed, dropped again, or already gone
	}
	p.graceStop = nil
	changed := false
	if r.phase == PhaseLobby {
		r.revokeSession(p)
		r.removePlayer(p)
		if p.id == r.hostID {
			r.migrateHost()
		}
		changed = true
		r.manager.logger.Info("player expired", "room", r.code, "player", p.id)
	}
	if r.reapIfEmpty() {
		return
	}
	if changed {
		r.version++
		r.broadcast(nil)
	}
}

// reapIfEmpty destroys the room if nobody is connected and nobody is still
// within their grace period. It reports whether the room was destroyed.
func (r *Room) reapIfEmpty() bool {
	if r.connectedCount() > 0 {
		return false
	}
	for _, p := range r.players {
		if p.inGrace() {
			return false
		}
	}
	r.destroy()
	return true
}

// revokeSession makes the player's session impossible to resume.
func (r *Room) revokeSession(p *player) {
	r.manager.unregisterSession(p.sessionToken, r)
	p.sessionToken = ""
}

// migrateHost makes the earliest-joined remaining player host (lobby only).
func (r *Room) migrateHost() {
	if len(r.players) > 0 {
		r.hostID = r.players[0].id
	}
}

// handleCommand handles every room command other than create, join and
// leave.
func (r *Room) handleCommand(conn ws.Conn, msg protocol.Message) {
	p := r.playerByConn(conn)
	if p == nil {
		sendError(conn, protocol.CodeNotInRoom, "You are not in a room.", msg.RequestID)
		return
	}
	switch m := msg.Payload.(type) {
	case protocol.StartGame:
		r.handleStartGame(p, msg.RequestID)
	case protocol.SeatingReady:
		r.handleSeatingReady(p, msg.RequestID)
	case protocol.StartDetection:
		r.handleStartDetection(p, msg.RequestID)
	case protocol.ClientNiToken:
		r.handleNiToken(p, msg.RequestID, m)
	case protocol.RangingReport:
		r.handleRangingReport(p, msg.RequestID, m)
	case protocol.SwapSeats:
		r.handleSwapSeats(p, msg.RequestID, m)
	case protocol.MirrorSeating:
		r.handleMirrorSeating(p, msg.RequestID)
	default:
		// Every client → server message type is handled above or by the
		// Manager (create, join, leave, resume).
		sendError(conn, protocol.CodeInvalidMessage, "Unsupported message type.", msg.RequestID)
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
	// Lobby players who dropped and haven't resumed yet don't come along:
	// the game shouldn't start already paused (§7.4).
	for _, q := range append([]*player(nil), r.players...) {
		if !q.connected {
			q.stopGrace()
			r.revokeSession(q)
			r.removePlayer(q)
		}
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
// rejected with invalid_phase (PROTOCOL.md §7.3). The pause ends when every
// player is back (resume_session); a player who explicitly left can't come
// back, so their leaving pauses the game until the room is destroyed.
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

// destroy detaches every player, revokes their sessions, cancels grace and
// detection timers, unregisters the room and stops the actor.
func (r *Room) destroy() {
	r.stopDetection()
	for _, p := range r.players {
		r.manager.detach(p.conn, r)
		r.revokeSession(p)
		p.stopGrace()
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

// playerByID returns the player with this ID, if they're in the room.
func (r *Room) playerByID(id string) *player {
	for _, p := range r.players {
		if p.id == id {
			return p
		}
	}
	return nil
}

// playerByToken returns the player with this (non-revoked) session token.
func (r *Room) playerByToken(token string) *player {
	if token == "" {
		return nil
	}
	for _, p := range r.players {
		if p.sessionToken == token {
			return p
		}
	}
	return nil
}

func (r *Room) hasPlayer(target *player) bool {
	for _, p := range r.players {
		if p == target {
			return true
		}
	}
	return false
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
