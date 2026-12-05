// Package protocol defines the Go types for the WebSocket wire protocol in
// protocol/PROTOCOL.md: the message envelope, one payload struct per message,
// RoomState and its nested types, and error codes.
//
// JSON tags here MUST match PROTOCOL.md exactly. The fixture round-trip test
// in this package decodes every file in protocol/fixtures/ and fails if a
// message has no matching type or re-encodes differently.
package protocol

// ProtocolVersion is the protocol version this server speaks. create_room
// and join_room must carry exactly this value.
const ProtocolVersion = 1

// Room phases defined by protocol v1. Phase is an open enum on the wire, so
// RoomState.Phase is a plain string.
const (
	PhaseLobby   = "lobby"
	PhaseSeating = "seating"
)

// Detection statuses (DetectionState.Status). Open enum.
const (
	DetectionPending   = "pending"
	DetectionDetecting = "detecting"
	DetectionComplete  = "complete"
	DetectionFailed    = "failed"
)

// Detection failure reasons (DetectionState.FailureReason). Open enum.
const (
	FailureInsufficientData = "insufficient_data"
	FailureSolverError      = "solver_error"
)

// room_closed reasons (RoomClosed.Reason). Open enum.
const (
	ReasonHostLeft       = "host_left"
	ReasonServerShutdown = "server_shutdown"
)

// RoomState is the full room snapshot (PROTOCOL.md §4.1).
type RoomState struct {
	Code         string        `json:"code"`
	Version      int           `json:"version"`
	Phase        string        `json:"phase"`
	HostPlayerID string        `json:"hostPlayerId"`
	MinPlayers   int           `json:"minPlayers"`
	MaxPlayers   int           `json:"maxPlayers"`
	Players      []PlayerInfo  `json:"players"`
	Seating      *SeatingState `json:"seating,omitempty"`
}

// PlayerInfo is one player in RoomState.Players (§4.2).
type PlayerInfo struct {
	ID        string `json:"id"`
	Username  string `json:"username"`
	IsHost    bool   `json:"isHost"`
	Connected bool   `json:"connected"`
}

// SeatingState is present in phase seating and later (§4.3).
type SeatingState struct {
	Order          []string       `json:"order"`
	ReadyPlayerIDs []string       `json:"readyPlayerIds"`
	Detection      DetectionState `json:"detection"`
}

// DetectionState describes the current seat-detection attempt (§4.4).
type DetectionState struct {
	Status    string `json:"status"`
	AttemptID int    `json:"attemptId"`
	WindowMs  int    `json:"windowMs"`
	// MissingPairs is set only when Status is complete. A pointer, because
	// 0 is a meaningful value that must still be sent.
	MissingPairs  *int   `json:"missingPairs,omitempty"`
	FailureReason string `json:"failureReason,omitempty"`
	// Reports is set only when Status is complete or failed: what each
	// player reported for the attempt, sorted by player ID. Diagnostic only.
	Reports []DetectionReport `json:"reports,omitempty"`
}

// DetectionReport is one player's accepted ranging report (§4.4.1).
type DetectionReport struct {
	PlayerID  string `json:"playerId"`
	Supported bool   `json:"supported"`
	// Measurements is never nil, so it encodes as [] rather than null.
	Measurements []Measurement `json:"measurements"`
}

// Measurement is one measured peer in a ranging_report (§4.5).
type Measurement struct {
	PeerID         string  `json:"peerId"`
	DistanceMeters float64 `json:"distanceMeters"`
	SampleCount    int     `json:"sampleCount"`
}
