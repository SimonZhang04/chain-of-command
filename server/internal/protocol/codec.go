package protocol

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"reflect"
	"strings"
	"unicode/utf8"
)

// MaxRequestIDLength is the longest allowed envelope requestId (§2).
const MaxRequestIDLength = 64

// MaxTokenBytes is the largest allowed decoded ni_token token (§7.7).
const MaxTokenBytes = 4096

// DecodeError reports a message that is structurally invalid: not JSON, not
// an object, an unknown type, or a missing, ill-typed or malformed field.
// The server answers it with error{invalid_message}.
type DecodeError struct {
	// RequestID is the envelope's requestId if it could be parsed, so the
	// error reply can echo it. Empty otherwise.
	RequestID string
	// Reason is a human-readable description, suitable for error.message.
	Reason string
}

func (e *DecodeError) Error() string { return e.Reason }

// Decode parses one client → server message and returns it with a typed
// payload (a value, not a pointer: e.g. CreateRoom). Any failure is a
// *DecodeError.
func Decode(data []byte) (Message, error) {
	return decode(data, clientPayloads)
}

// DecodeServer parses one server → client message. The server itself never
// needs it. It exists for tests and bot clients, and because ni_token has a
// different payload in each direction.
func DecodeServer(data []byte) (Message, error) {
	return decode(data, serverPayloads)
}

// Encode serialises msg as an envelope. Nil slices in the payload are sent
// as [] because every array in the protocol is required.
func Encode(msg Message) ([]byte, error) {
	if msg.Payload == nil {
		return nil, errors.New("protocol: encode: nil payload")
	}
	payload, err := json.Marshal(msg.Payload)
	if err != nil {
		return nil, fmt.Errorf("protocol: encode %s: %w", msg.Type(), err)
	}
	return json.Marshal(Envelope{
		Type:      msg.Type(),
		RequestID: msg.RequestID,
		Payload:   payload,
	})
}

// rawEnvelope mirrors Envelope but keeps requestId raw, so a non-string
// requestId is reported instead of aborting the whole parse.
type rawEnvelope struct {
	Type      json.RawMessage `json:"type"`
	RequestID json.RawMessage `json:"requestId"`
	Payload   json.RawMessage `json:"payload"`
}

func decode(data []byte, registry map[string]func() Payload) (Message, error) {
	if !utf8.Valid(data) {
		return Message{}, &DecodeError{Reason: "Message is not valid UTF-8."}
	}
	if !isJSONObject(data) {
		return Message{}, &DecodeError{Reason: "Message is not a JSON object."}
	}
	var env rawEnvelope
	if err := json.Unmarshal(data, &env); err != nil {
		return Message{}, &DecodeError{Reason: "Message is not valid JSON."}
	}

	// requestId first, so later errors can echo it.
	var requestID string
	if !isNull(env.RequestID) {
		if err := json.Unmarshal(env.RequestID, &requestID); err != nil {
			return Message{}, &DecodeError{Reason: "requestId must be a string."}
		}
		if n := utf8.RuneCountInString(requestID); n < 1 || n > MaxRequestIDLength {
			return Message{}, &DecodeError{Reason: fmt.Sprintf("requestId must be 1-%d characters.", MaxRequestIDLength)}
		}
	}
	fail := func(format string, args ...any) (Message, error) {
		return Message{}, &DecodeError{RequestID: requestID, Reason: fmt.Sprintf(format, args...)}
	}

	var typ string
	if isNull(env.Type) {
		return fail("Missing field \"type\".")
	}
	if err := json.Unmarshal(env.Type, &typ); err != nil {
		return fail("Field \"type\" must be a string.")
	}
	newPayload, ok := registry[typ]
	if !ok {
		return fail("Unknown message type %q.", typ)
	}
	if isNull(env.Payload) {
		return fail("Missing field \"payload\".")
	}

	ptr := newPayload()
	if err := checkRequired(env.Payload, reflect.TypeOf(ptr).Elem(), "payload"); err != nil {
		return fail("%s", err.Error())
	}
	if err := json.Unmarshal(env.Payload, ptr); err != nil {
		return fail("Invalid %s payload: %s", typ, typeErrorText(err))
	}
	if v, ok := ptr.(interface{ validate() error }); ok {
		if err := v.validate(); err != nil {
			return fail("%s", err.Error())
		}
	}
	payload := reflect.ValueOf(ptr).Elem().Interface().(Payload)
	return Message{RequestID: requestID, Payload: payload}, nil
}

// checkRequired walks raw alongside t and fails if any JSON field that is
// not tagged omitempty is missing or null. Unknown keys are ignored
// (PROTOCOL.md §3). Types are checked later by json.Unmarshal.
func checkRequired(raw json.RawMessage, t reflect.Type, path string) error {
	for t.Kind() == reflect.Pointer {
		t = t.Elem()
	}
	switch t.Kind() {
	case reflect.Struct:
		if !isJSONObject(raw) {
			return fmt.Errorf("Field %q must be an object.", path)
		}
		var obj map[string]json.RawMessage
		if err := json.Unmarshal(raw, &obj); err != nil {
			return fmt.Errorf("Field %q must be an object.", path)
		}
		for i := 0; i < t.NumField(); i++ {
			f := t.Field(i)
			name, opts, _ := strings.Cut(f.Tag.Get("json"), ",")
			if name == "" || name == "-" {
				continue
			}
			child := path + "." + name
			v, present := obj[name]
			if !present || isNull(v) {
				if strings.Contains(opts, "omitempty") {
					continue
				}
				return fmt.Errorf("Missing field %q.", child)
			}
			if err := checkRequired(v, f.Type, child); err != nil {
				return err
			}
		}
	case reflect.Slice:
		var items []json.RawMessage
		if err := json.Unmarshal(raw, &items); err != nil {
			return fmt.Errorf("Field %q must be an array.", path)
		}
		for i, item := range items {
			if err := checkRequired(item, t.Elem(), fmt.Sprintf("%s[%d]", path, i)); err != nil {
				return err
			}
		}
	}
	return nil
}

func typeErrorText(err error) string {
	var te *json.UnmarshalTypeError
	if errors.As(err, &te) && te.Field != "" {
		return fmt.Sprintf("field %q has the wrong type", te.Field)
	}
	return "wrong field type"
}

func isNull(raw json.RawMessage) bool {
	t := bytes.TrimSpace(raw)
	return len(t) == 0 || string(t) == "null"
}

func isJSONObject(raw []byte) bool {
	t := bytes.TrimSpace(raw)
	return len(t) > 0 && t[0] == '{'
}

// validate enforces the token format rules of §7.7.
func (p *ClientNiToken) validate() error {
	if p.Token == "" {
		return errors.New("ni_token token must not be empty.")
	}
	decoded, err := base64.StdEncoding.Strict().DecodeString(p.Token)
	if err != nil {
		return errors.New("ni_token token must be standard base64 with padding.")
	}
	if len(decoded) > MaxTokenBytes {
		return fmt.Errorf("ni_token token must be at most %d bytes once decoded.", MaxTokenBytes)
	}
	return nil
}

// MarshalJSON sends a nil Players slice as [] (it is required).
func (r RoomState) MarshalJSON() ([]byte, error) {
	type plain RoomState
	if r.Players == nil {
		r.Players = []PlayerInfo{}
	}
	return json.Marshal(plain(r))
}

// MarshalJSON sends nil Order/ReadyPlayerIDs slices as [] (both required).
func (s SeatingState) MarshalJSON() ([]byte, error) {
	type plain SeatingState
	if s.Order == nil {
		s.Order = []string{}
	}
	if s.ReadyPlayerIDs == nil {
		s.ReadyPlayerIDs = []string{}
	}
	return json.Marshal(plain(s))
}

// MarshalJSON sends a nil Measurements slice as [] (it is required).
func (r RangingReport) MarshalJSON() ([]byte, error) {
	type plain RangingReport
	if r.Measurements == nil {
		r.Measurements = []Measurement{}
	}
	return json.Marshal(plain(r))
}
