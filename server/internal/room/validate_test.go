package room

import (
	"encoding/base64"
	"regexp"
	"strings"
	"testing"
)

func TestValidateUsername(t *testing.T) {
	tests := []struct {
		in, want string
		ok       bool
	}{
		{"Alice", "Alice", true},
		{"  Alice ", "Alice", true},
		{"\tBob\n", "Bob", true},
		{" Carol ", "Carol", true}, // Unicode whitespace is trimmed
		{"Bob Smith", "Bob Smith", true},
		{"a_b-C9", "a_b-C9", true},
		{strings.Repeat("x", 16), strings.Repeat("x", 16), true},
		{"  " + strings.Repeat("x", 16) + "  ", strings.Repeat("x", 16), true},
		{"", "", false},
		{"   ", "", false},
		{"\t\n", "", false},
		{strings.Repeat("x", 17), "", false},
		{"Al!ce", "", false},
		{"Ålice", "", false},
		{"Bob Smith", "", false}, // interior non-ASCII space
		{"a.b", "", false},
		{"😀", "", false},
	}
	for _, tt := range tests {
		got, err := ValidateUsername(tt.in)
		if (err == nil) != tt.ok || got != tt.want {
			t.Errorf("ValidateUsername(%q) = %q, %v; want %q, ok=%v", tt.in, got, err, tt.want, tt.ok)
		}
	}
}

func TestNormalizeCode(t *testing.T) {
	tests := []struct {
		in, want string
		ok       bool
	}{
		{"KXQT", "KXQT", true},
		{"kxqt", "KXQT", true},
		{"KxQt", "KXQT", true},
		{"KXQ", "", false},
		{"KXQTT", "", false},
		{"KXQI", "", false}, // I is not in the alphabet
		{"OXQT", "", false},
		{"KXQ1", "", false},
		{"", "", false},
	}
	for _, tt := range tests {
		got, ok := NormalizeCode(tt.in)
		if ok != tt.ok || got != tt.want {
			t.Errorf("NormalizeCode(%q) = %q, %v; want %q, %v", tt.in, got, ok, tt.want, tt.ok)
		}
	}
}

func TestRandomCodeAlphabet(t *testing.T) {
	seen := map[byte]bool{}
	for range 5000 {
		code := randomCode()
		if len(code) != CodeLength {
			t.Fatalf("code %q has length %d", code, len(code))
		}
		for i := 0; i < len(code); i++ {
			if !strings.ContainsRune(CodeAlphabet, rune(code[i])) {
				t.Fatalf("code %q has %q outside the alphabet", code, code[i])
			}
			seen[code[i]] = true
		}
	}
	if len(seen) != len(CodeAlphabet) {
		t.Errorf("only %d of %d letters appeared in 5000 codes", len(seen), len(CodeAlphabet))
	}
}

var uuidV4 = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`)

func TestNewPlayerID(t *testing.T) {
	seen := map[string]bool{}
	for range 1000 {
		id := newPlayerID()
		if !uuidV4.MatchString(id) {
			t.Fatalf("%q is not a lowercase UUIDv4", id)
		}
		if seen[id] {
			t.Fatalf("duplicate id %q", id)
		}
		seen[id] = true
	}
}

func TestNewSessionToken(t *testing.T) {
	tok := newSessionToken()
	if strings.ContainsAny(tok, "=+/") {
		t.Errorf("token %q is not unpadded base64url", tok)
	}
	b, err := base64.RawURLEncoding.DecodeString(tok)
	if err != nil || len(b) != 32 {
		t.Errorf("token %q decodes to %d bytes (%v), want 32", tok, len(b), err)
	}
}
