// Package openrooms serves POST /rooms/open, which the app's home screen
// uses to show only the recent rooms the player can still get into.
package openrooms

import (
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/SimonZhang04/chain-of-command/server/internal/room"
)

// Path is the endpoint's path.
const Path = "/rooms/open"

// MaxQueries caps how many rooms one request may ask about. The app keeps at
// most 5 recent rooms.
const MaxQueries = 20

// maxBodyBytes bounds the request body: MaxQueries entries with session
// tokens fit easily.
const maxBodyBytes = 8 << 10

// Checker answers which rooms are open (room.Manager).
type Checker interface {
	OpenRooms([]room.RoomQuery) []string
}

type request struct {
	Rooms []room.RoomQuery `json:"rooms"`
}

type response struct {
	Open []string `json:"open"`
}

// Register adds POST /rooms/open to r.
func Register(r gin.IRoutes, rooms Checker) {
	r.POST(Path, func(c *gin.Context) {
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBodyBytes)
		var req request
		if err := c.ShouldBindJSON(&req); err != nil || len(req.Rooms) > MaxQueries {
			c.JSON(http.StatusBadRequest, gin.H{"error": "bad_request"})
			return
		}
		c.JSON(http.StatusOK, response{Open: rooms.OpenRooms(req.Rooms)})
	})
}
