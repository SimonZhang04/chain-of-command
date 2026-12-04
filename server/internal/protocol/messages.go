package protocol

import "encoding/json"

// Message type strings, exactly as they appear in the envelope's "type".
// ni_token is used in both directions with different payloads.
const (
	// Client → server.
	TypeCreateRoom     = "create_room"
	TypeJoinRoom       = "join_room"
	TypeLeaveRoom      = "leave_room"
	TypeResumeSession  = "resume_session"
	TypeStartGame      = "start_game"
	TypeSeatingReady   = "seating_ready"
	TypeStartDetection = "start_detection"
	TypeNiToken        = "ni_token"
	TypeRangingReport  = "ranging_report"
	TypeSwapSeats      = "swap_seats"
	TypeMirrorSeating  = "mirror_seating"

	// Server → client.
	TypeRoomJoined = "room_joined"
	TypeRoomState  = "room_state"
	TypeRoomClosed = "room_closed"
	TypeError      = "error"
)

// Payload is the typed body of one message. Each payload type knows its
// envelope type string.
type Payload interface {
	MessageType() string
}

// Message is a decoded (or to-be-encoded) envelope with a typed payload.
type Message struct {
	// RequestID is the client-chosen envelope requestId, or "" when absent.
	// The server never sets it on outgoing messages (PROTOCOL.md §2).
	RequestID string
	Payload   Payload
}

// Type returns the envelope type of the message's payload.
func (m Message) Type() string {
	if m.Payload == nil {
		return ""
	}
	return m.Payload.MessageType()
}

// Envelope is the wire form of every message (PROTOCOL.md §2).
type Envelope struct {
	Type      string          `json:"type"`
	RequestID string          `json:"requestId,omitempty"`
	Payload   json.RawMessage `json:"payload"`
}

// ---- Client → server payloads (PROTOCOL.md §7) ----

// CreateRoom is create_room (§7.1).
type CreateRoom struct {
	ProtocolVersion int    `json:"protocolVersion"`
	Username        string `json:"username"`
}

// JoinRoom is join_room (§7.2).
type JoinRoom struct {
	ProtocolVersion int    `json:"protocolVersion"`
	RoomCode        string `json:"roomCode"`
	Username        string `json:"username"`
}

// LeaveRoom is leave_room (§7.3).
type LeaveRoom struct{}

// ResumeSession is resume_session (§7.11): reclaim a seat after the
// socket dropped, using the sessionToken from room_joined.
type ResumeSession struct {
	ProtocolVersion int    `json:"protocolVersion"`
	SessionToken    string `json:"sessionToken"`
}

// StartGame is start_game (§7.4).
type StartGame struct{}

// SeatingReady is seating_ready (§7.5).
type SeatingReady struct{}

// StartDetection is start_detection (§7.6).
type StartDetection struct{}

// ClientNiToken is ni_token sent by a client (§7.7).
type ClientNiToken struct {
	AttemptID  int    `json:"attemptId"`
	ToPlayerID string `json:"toPlayerId"`
	Token      string `json:"token"`
}

// RangingReport is ranging_report (§7.8).
type RangingReport struct {
	AttemptID    int           `json:"attemptId"`
	Supported    bool          `json:"supported"`
	Measurements []Measurement `json:"measurements"`
}

// SwapSeats is swap_seats (§7.9).
type SwapSeats struct {
	PlayerIDA string `json:"playerIdA"`
	PlayerIDB string `json:"playerIdB"`
}

// MirrorSeating is mirror_seating (§7.10).
type MirrorSeating struct{}

// ---- Server → client payloads (PROTOCOL.md §9) ----

// RoomJoined is room_joined (§9.1).
type RoomJoined struct {
	PlayerID     string    `json:"playerId"`
	SessionToken string    `json:"sessionToken"`
	Room         RoomState `json:"room"`
}

// RoomStateMessage is room_state (§9.2).
type RoomStateMessage struct {
	Room RoomState `json:"room"`
}

// RoomClosed is room_closed (§9.3).
type RoomClosed struct {
	Reason string `json:"reason"`
}

// ServerNiToken is ni_token forwarded by the server (§9.4).
type ServerNiToken struct {
	AttemptID    int    `json:"attemptId"`
	FromPlayerID string `json:"fromPlayerId"`
	Token        string `json:"token"`
}

// Error is error (§9.5). RequestID lives inside the payload, not in the
// error's own envelope.
type Error struct {
	Code      string `json:"code"`
	Message   string `json:"message"`
	RequestID string `json:"requestId,omitempty"`
}

func (CreateRoom) MessageType() string       { return TypeCreateRoom }
func (JoinRoom) MessageType() string         { return TypeJoinRoom }
func (LeaveRoom) MessageType() string        { return TypeLeaveRoom }
func (ResumeSession) MessageType() string    { return TypeResumeSession }
func (StartGame) MessageType() string        { return TypeStartGame }
func (SeatingReady) MessageType() string     { return TypeSeatingReady }
func (StartDetection) MessageType() string   { return TypeStartDetection }
func (ClientNiToken) MessageType() string    { return TypeNiToken }
func (RangingReport) MessageType() string    { return TypeRangingReport }
func (SwapSeats) MessageType() string        { return TypeSwapSeats }
func (MirrorSeating) MessageType() string    { return TypeMirrorSeating }
func (RoomJoined) MessageType() string       { return TypeRoomJoined }
func (RoomStateMessage) MessageType() string { return TypeRoomState }
func (RoomClosed) MessageType() string       { return TypeRoomClosed }
func (ServerNiToken) MessageType() string    { return TypeNiToken }
func (Error) MessageType() string            { return TypeError }

// clientPayloads maps each client → server type to a constructor for its
// payload. Decode uses it.
var clientPayloads = map[string]func() Payload{
	TypeCreateRoom:     func() Payload { return &CreateRoom{} },
	TypeJoinRoom:       func() Payload { return &JoinRoom{} },
	TypeLeaveRoom:      func() Payload { return &LeaveRoom{} },
	TypeResumeSession:  func() Payload { return &ResumeSession{} },
	TypeStartGame:      func() Payload { return &StartGame{} },
	TypeSeatingReady:   func() Payload { return &SeatingReady{} },
	TypeStartDetection: func() Payload { return &StartDetection{} },
	TypeNiToken:        func() Payload { return &ClientNiToken{} },
	TypeRangingReport:  func() Payload { return &RangingReport{} },
	TypeSwapSeats:      func() Payload { return &SwapSeats{} },
	TypeMirrorSeating:  func() Payload { return &MirrorSeating{} },
}

// serverPayloads maps each server → client type to a constructor for its
// payload. DecodeServer uses it.
var serverPayloads = map[string]func() Payload{
	TypeRoomJoined: func() Payload { return &RoomJoined{} },
	TypeRoomState:  func() Payload { return &RoomStateMessage{} },
	TypeRoomClosed: func() Payload { return &RoomClosed{} },
	TypeNiToken:    func() Payload { return &ServerNiToken{} },
	TypeError:      func() Payload { return &Error{} },
}
