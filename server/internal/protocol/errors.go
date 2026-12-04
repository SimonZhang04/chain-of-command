package protocol

// Error codes (PROTOCOL.md §5). error.code is an open enum on the wire.
const (
	CodeInvalidMessage             = "invalid_message"
	CodeUnsupportedProtocolVersion = "unsupported_protocol_version"
	CodeInvalidUsername            = "invalid_username"
	CodeUsernameTaken              = "username_taken"
	CodeRoomNotFound               = "room_not_found"
	CodeRoomFull                   = "room_full"
	CodeGameInProgress             = "game_in_progress"
	CodeAlreadyInRoom              = "already_in_room"
	CodeNotInRoom                  = "not_in_room"
	CodeNotHost                    = "not_host"
	CodeNotEnoughPlayers           = "not_enough_players"
	CodeInvalidPhase               = "invalid_phase"
	CodeDetectionInProgress        = "detection_in_progress"
	CodeStaleAttempt               = "stale_attempt"
	CodeUnknownPlayer              = "unknown_player"
	CodeSessionNotFound            = "session_not_found"
)

// NewError builds an error message for the sender of a failed request.
// requestID is the failing request's envelope requestId ("" if none); it is
// echoed inside the payload, never in the error's own envelope.
func NewError(code, message, requestID string) Message {
	return Message{Payload: Error{Code: code, Message: message, RequestID: requestID}}
}
