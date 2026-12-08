package room

// RoomQuery asks whether one room can still be entered: by its code, and by
// the caller's session token for it, if it has one.
type RoomQuery struct {
	Code         string `json:"code"`
	SessionToken string `json:"sessionToken,omitempty"`
}

// OpenRooms returns the codes, among queries, of rooms the caller can still
// get into, in query order:
//   - the session token still resumes a seat in that room (any phase, a
//     paused game included), or
//   - the room is in its lobby and not full, so join_room works.
//
// Codes the caller doesn't already know can't be discovered this way: a
// query only ever answers about the code it names.
func (m *Manager) OpenRooms(queries []RoomQuery) []string {
	open := []string{}
	seen := map[string]bool{}
	for _, q := range queries {
		code, ok := NormalizeCode(q.Code)
		if !ok || seen[code] {
			continue
		}
		seen[code] = true
		m.mu.Lock()
		r := m.rooms[code]
		resumable := r != nil && q.SessionToken != "" && m.sessions[q.SessionToken] == r
		m.mu.Unlock()
		if r == nil {
			continue
		}
		joinable := false
		if !resumable && !r.call(func() {
			joinable = r.phase == PhaseLobby && len(r.players) < r.cfg.MaxPlayers
		}) {
			continue // destroyed meanwhile
		}
		if resumable || joinable {
			open = append(open, code)
		}
	}
	return open
}
