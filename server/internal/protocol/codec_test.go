package protocol

import (
	"encoding/base64"
	"errors"
	"strings"
	"testing"
)

func TestDecodeErrors(t *testing.T) {
	bigToken := base64.StdEncoding.EncodeToString(make([]byte, MaxTokenBytes+1))

	tests := []struct {
		name          string
		data          string
		wantRequestID string
	}{
		{"garbage", `not json`, ""},
		{"truncated", `{"type":"leave_room","payload":{}`, ""},
		{"array", `[1,2]`, ""},
		{"string", `"hello"`, ""},
		{"empty", ``, ""},
		{"invalid utf8", "{\"type\":\"leave_room\",\"payload\":{},\"x\":\"\xff\"}", ""},
		{"missing type", `{"requestId":"r1","payload":{}}`, "r1"},
		{"type not string", `{"type":7,"requestId":"r1","payload":{}}`, "r1"},
		{"unknown type", `{"type":"dance","requestId":"r1","payload":{}}`, "r1"},
		{"server type from client", `{"type":"room_state","requestId":"r1","payload":{}}`, "r1"},
		{"missing payload", `{"type":"leave_room","requestId":"r1"}`, "r1"},
		{"null payload", `{"type":"leave_room","requestId":"r1","payload":null}`, "r1"},
		{"payload not object", `{"type":"leave_room","requestId":"r1","payload":[]}`, "r1"},
		{"requestId not string", `{"type":"leave_room","requestId":5,"payload":{}}`, ""},
		{"requestId empty", `{"type":"leave_room","requestId":"","payload":{}}`, ""},
		{"requestId too long", `{"type":"leave_room","requestId":"` + strings.Repeat("a", 65) + `","payload":{}}`, ""},
		{"missing username", `{"type":"create_room","requestId":"r1","payload":{"protocolVersion":1}}`, "r1"},
		{"null username", `{"type":"create_room","requestId":"r1","payload":{"protocolVersion":1,"username":null}}`, "r1"},
		{"ill-typed version", `{"type":"create_room","requestId":"r1","payload":{"protocolVersion":"1","username":"A"}}`, "r1"},
		{"fractional version", `{"type":"create_room","requestId":"r1","payload":{"protocolVersion":1.5,"username":"A"}}`, "r1"},
		{"join missing code", `{"type":"join_room","requestId":"r1","payload":{"protocolVersion":1,"username":"A"}}`, "r1"},
		{"measurements null", `{"type":"ranging_report","requestId":"r1","payload":{"attemptId":1,"supported":true,"measurements":null}}`, "r1"},
		{"measurement missing peer", `{"type":"ranging_report","requestId":"r1","payload":{"attemptId":1,"supported":true,"measurements":[{"distanceMeters":1,"sampleCount":1}]}}`, "r1"},
		{"measurements not array", `{"type":"ranging_report","requestId":"r1","payload":{"attemptId":1,"supported":true,"measurements":{}}}`, "r1"},
		{"empty token", `{"type":"ni_token","requestId":"r1","payload":{"attemptId":1,"toPlayerId":"p","token":""}}`, "r1"},
		{"token not base64", `{"type":"ni_token","requestId":"r1","payload":{"attemptId":1,"toPlayerId":"p","token":"!!!!"}}`, "r1"},
		{"token unpadded", `{"type":"ni_token","requestId":"r1","payload":{"attemptId":1,"toPlayerId":"p","token":"YWI"}}`, "r1"},
		{"token oversize", `{"type":"ni_token","requestId":"r1","payload":{"attemptId":1,"toPlayerId":"p","token":"` + bigToken + `"}}`, "r1"},
		{"swap missing b", `{"type":"swap_seats","requestId":"r1","payload":{"playerIdA":"a"}}`, "r1"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := Decode([]byte(tt.data))
			var de *DecodeError
			if !errors.As(err, &de) {
				t.Fatalf("err = %v, want *DecodeError", err)
			}
			if de.RequestID != tt.wantRequestID {
				t.Errorf("RequestID = %q, want %q", de.RequestID, tt.wantRequestID)
			}
			if de.Reason == "" {
				t.Error("empty Reason")
			}
		})
	}
}

func TestDecodeAccepts(t *testing.T) {
	maxToken := base64.StdEncoding.EncodeToString(make([]byte, MaxTokenBytes))
	tests := []struct {
		name string
		data string
		want Message
	}{
		{
			"unknown fields ignored",
			`{"type":"create_room","requestId":"r1","payload":{"protocolVersion":1,"username":"A","color":"red"},"extra":true}`,
			Message{RequestID: "r1", Payload: CreateRoom{ProtocolVersion: 1, Username: "A"}},
		},
		{
			"null requestId treated as absent",
			`{"type":"leave_room","requestId":null,"payload":{}}`,
			Message{Payload: LeaveRoom{}},
		},
		{
			"max size token",
			`{"type":"ni_token","payload":{"attemptId":1,"toPlayerId":"p","token":"` + maxToken + `"}}`,
			Message{Payload: ClientNiToken{AttemptID: 1, ToPlayerID: "p", Token: maxToken}},
		},
		{
			"64 char requestId",
			`{"type":"start_game","requestId":"` + strings.Repeat("x", 64) + `","payload":{}}`,
			Message{RequestID: strings.Repeat("x", 64), Payload: StartGame{}},
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := Decode([]byte(tt.data))
			if err != nil {
				t.Fatalf("Decode: %v", err)
			}
			if got.RequestID != tt.want.RequestID || got.Payload != tt.want.Payload {
				t.Errorf("got %+v, want %+v", got, tt.want)
			}
		})
	}
}

func TestEncode(t *testing.T) {
	tests := []struct {
		name string
		msg  Message
		want string
	}{
		{"empty payload is {}", Message{Payload: LeaveRoom{}}, `{"type":"leave_room","payload":{}}`},
		{
			"error carries requestId in payload only",
			NewError(CodeInvalidPhase, "nope", "r9"),
			`{"type":"error","payload":{"code":"invalid_phase","message":"nope","requestId":"r9"}}`,
		},
		{
			"error without requestId",
			NewError(CodeInvalidMessage, "bad", ""),
			`{"type":"error","payload":{"code":"invalid_message","message":"bad"}}`,
		},
		{
			"nil slices become []",
			Message{Payload: RoomStateMessage{Room: RoomState{Code: "ABCD", Version: 1, Phase: PhaseSeating, Seating: &SeatingState{}}}},
			`{"type":"room_state","payload":{"room":{"code":"ABCD","version":1,"phase":"seating","hostPlayerId":"","minPlayers":0,"maxPlayers":0,"players":[],"seating":{"order":[],"readyPlayerIds":[],"detection":{"status":"","attemptId":0,"windowMs":0}}}}}`,
		},
		{
			"missingPairs 0 is sent",
			Message{Payload: RoomStateMessage{Room: RoomState{Seating: &SeatingState{Detection: DetectionState{Status: DetectionComplete, MissingPairs: new(0)}}}}},
			`{"type":"room_state","payload":{"room":{"code":"","version":0,"phase":"","hostPlayerId":"","minPlayers":0,"maxPlayers":0,"players":[],"seating":{"order":[],"readyPlayerIds":[],"detection":{"status":"complete","attemptId":0,"windowMs":0,"missingPairs":0}}}}}`,
		},
		{
			"nil measurements become []",
			Message{Payload: RangingReport{AttemptID: 1}},
			`{"type":"ranging_report","payload":{"attemptId":1,"supported":false,"measurements":[]}}`,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := Encode(tt.msg)
			if err != nil {
				t.Fatal(err)
			}
			if string(got) != tt.want {
				t.Errorf("got  %s\nwant %s", got, tt.want)
			}
		})
	}
}

func TestEncodeNilPayload(t *testing.T) {
	if _, err := Encode(Message{}); err == nil {
		t.Error("Encode(nil payload) succeeded")
	}
}

func TestProtocolVersion(t *testing.T) {
	if ProtocolVersion != 1 {
		t.Errorf("ProtocolVersion = %d, want 1", ProtocolVersion)
	}
}
