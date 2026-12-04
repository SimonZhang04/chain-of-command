package room

import (
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"math/big"
	"strings"
)

// MaxUsernameLength is the longest allowed username, after trimming.
const MaxUsernameLength = 16

// CodeAlphabet is the room-code alphabet: no I or O (PROTOCOL.md §6).
const CodeAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ"

// CodeLength is the number of characters in a room code.
const CodeLength = 4

// ValidateUsername applies PROTOCOL.md §6 (rules 1 and 2) and returns the
// trimmed username to store. Uniqueness (rule 3) is checked by the room.
func ValidateUsername(raw string) (string, error) {
	name := strings.TrimSpace(raw) // Unicode whitespace
	if name == "" {
		return "", errors.New("Username must not be empty.")
	}
	for _, r := range name {
		if !isUsernameChar(r) {
			return "", errors.New("Username may only contain letters, digits, spaces, '_' and '-'.")
		}
	}
	// Every allowed character is one byte, so len counts characters.
	if len(name) > MaxUsernameLength {
		return "", fmt.Errorf("Username must be at most %d characters.", MaxUsernameLength)
	}
	return name, nil
}

func isUsernameChar(r rune) bool {
	return (r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') ||
		r == ' ' || r == '_' || r == '-'
}

// NormalizeCode upper-cases a client-supplied room code. ok is false when
// the code can't name any room (wrong length or characters), which the
// protocol reports as room_not_found.
func NormalizeCode(raw string) (code string, ok bool) {
	code = strings.ToUpper(raw)
	if len(code) != CodeLength {
		return "", false
	}
	for _, r := range code {
		if !strings.ContainsRune(CodeAlphabet, r) {
			return "", false
		}
	}
	return code, true
}

// randomCode returns CodeLength characters drawn uniformly from
// CodeAlphabet using crypto/rand.
func randomCode() string {
	var b strings.Builder
	n := big.NewInt(int64(len(CodeAlphabet)))
	for range CodeLength {
		i, err := rand.Int(rand.Reader, n)
		if err != nil {
			panic(err) // crypto/rand never fails on supported platforms
		}
		b.WriteByte(CodeAlphabet[i.Int64()])
	}
	return b.String()
}

// newPlayerID returns a lowercase UUIDv4 string.
func newPlayerID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40 // version 4
	b[8] = (b[8] & 0x3f) | 0x80 // RFC 4122 variant
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

// newSessionToken returns 32 random bytes, base64url without padding.
// Reserved for reconnect (Milestone 3) and unused in M1.
func newSessionToken() string {
	var b [32]byte
	_, _ = rand.Read(b[:])
	return base64.RawURLEncoding.EncodeToString(b[:])
}
