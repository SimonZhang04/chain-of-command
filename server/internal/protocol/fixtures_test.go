package protocol

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

var fixturesDir = filepath.Join("..", "..", "..", "protocol", "fixtures")

// TestFixturesRoundTrip implements protocol/README.md: every fixture decodes
// into its typed message, re-encodes, and compares semantically. A fixture
// whose type has no Go model fails here.
func TestFixturesRoundTrip(t *testing.T) {
	files, err := filepath.Glob(filepath.Join(fixturesDir, "*.json"))
	if err != nil {
		t.Fatal(err)
	}
	if len(files) == 0 {
		t.Fatalf("no fixtures found in %s", fixturesDir)
	}
	for _, path := range files {
		name := filepath.Base(path)
		t.Run(name, func(t *testing.T) {
			direction, typ, variant := parseFixtureName(t, name)
			data, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}

			var msg Message
			switch direction {
			case "client":
				msg, err = Decode(data)
			case "server":
				msg, err = DecodeServer(data)
			default:
				t.Fatalf("unknown direction %q", direction)
			}
			if err != nil {
				t.Fatalf("decode: %v", err)
			}
			if msg.Type() != typ {
				t.Fatalf("decoded type = %q, want %q", msg.Type(), typ)
			}
			if k := reflect.TypeOf(msg.Payload).Kind(); k != reflect.Struct {
				t.Fatalf("payload is a %v, want a struct value", k)
			}

			encoded, err := Encode(msg)
			if err != nil {
				t.Fatalf("encode: %v", err)
			}
			var want, got any
			mustUnmarshal(t, data, &want)
			mustUnmarshal(t, encoded, &got)

			if strings.HasPrefix(variant, "unknown_") {
				if !isSubset(got, want) {
					t.Errorf("re-encoded output is not a subset of the fixture\n got: %s\nwant ⊇: %s", encoded, data)
				}
			} else if !reflect.DeepEqual(got, want) {
				t.Errorf("round trip mismatch\n got: %s\nwant: %s", encoded, data)
			}
		})
	}
}

func TestUnknownPhaseFixturePreservesPhase(t *testing.T) {
	data, err := os.ReadFile(filepath.Join(fixturesDir, "server.room_state.unknown_phase.json"))
	if err != nil {
		t.Fatal(err)
	}
	msg, err := DecodeServer(data)
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	rs, ok := msg.Payload.(RoomStateMessage)
	if !ok {
		t.Fatalf("payload = %T, want RoomStateMessage", msg.Payload)
	}
	if rs.Room.Phase != "role_reveal" {
		t.Errorf("phase = %q, want role_reveal", rs.Room.Phase)
	}
}

// parseFixtureName splits <direction>.<type>[.<variant>].json.
func parseFixtureName(t *testing.T, name string) (direction, typ, variant string) {
	t.Helper()
	parts := strings.Split(strings.TrimSuffix(name, ".json"), ".")
	if len(parts) < 2 || len(parts) > 3 {
		t.Fatalf("fixture name %q does not match <direction>.<type>[.<variant>].json", name)
	}
	direction, typ = parts[0], parts[1]
	if len(parts) == 3 {
		variant = parts[2]
	}
	return direction, typ, variant
}

func mustUnmarshal(t *testing.T, data []byte, v any) {
	t.Helper()
	if err := json.Unmarshal(data, v); err != nil {
		t.Fatalf("unmarshal %s: %v", data, err)
	}
}

// isSubset reports whether every key/value in got equals the value at the
// same path in want. want may have extra object keys. Arrays must have the
// same length.
func isSubset(got, want any) bool {
	switch g := got.(type) {
	case map[string]any:
		w, ok := want.(map[string]any)
		if !ok {
			return false
		}
		for k, gv := range g {
			wv, ok := w[k]
			if !ok || !isSubset(gv, wv) {
				return false
			}
		}
		return true
	case []any:
		w, ok := want.([]any)
		if !ok || len(w) != len(g) {
			return false
		}
		for i := range g {
			if !isSubset(g[i], w[i]) {
				return false
			}
		}
		return true
	default:
		return reflect.DeepEqual(got, want)
	}
}
