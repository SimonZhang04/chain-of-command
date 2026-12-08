package room

import (
	"reflect"
	"strings"
	"testing"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
)

func TestOpenRooms(t *testing.T) {
	m := newTestManager(t, Config{MinPlayers: 2, MaxPlayers: 3})
	lobby, _, lobbyTokens := setupRoomTokens(t, m, "Alice", "Bob")
	full, _ := setupRoom(t, m, "Cat", "Dan", "Eve")
	game, gameConns, gameTokens := setupRoomTokens(t, m, "Fay", "Gus")
	send(m, gameConns[0], "", protocol.StartGame{})

	got := m.OpenRooms([]RoomQuery{
		{Code: lobby}, // lobby with room: open
		{Code: full},  // full lobby, no seat: closed
		{Code: game},  // started, no seat: closed
		{Code: game, SessionToken: lobbyTokens[0]}, // duplicate code: ignored
		{Code: "ZZZZ"}, // no such room
		{Code: "bad!"}, // not a code
	})
	if want := []string{lobby}; !reflect.DeepEqual(got, want) {
		t.Fatalf("OpenRooms = %v, want %v", got, want)
	}

	// A seat that's still held opens a started game; a lower-case code works.
	got = m.OpenRooms([]RoomQuery{{Code: strings.ToLower(game), SessionToken: gameTokens[1]}, {Code: full, SessionToken: "nope"}})
	if want := []string{game}; !reflect.DeepEqual(got, want) {
		t.Fatalf("OpenRooms with a seat = %v, want %v", got, want)
	}
}
