// Package bot is a scripted game client (#10). Bots are ordinary clients:
// they create or join a room, mark themselves ready in seating, relay
// NearbyInteraction tokens, and report simulated distances using the shared
// geometry rule (internal/simgeo), so one developer with one simulator can
// run a full lobby → seating → detection flow. The host bot can also start
// the game and seat detection.
//
// All of a bot's state is owned by its Run loop: server messages, timers and
// cancellation all arrive on channels into one select.
package bot

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"log/slog"
	"slices"
	"strings"
	"time"

	"github.com/coder/websocket"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/simgeo"
)

// Config describes one bot.
type Config struct {
	// URL is the server's WebSocket endpoint.
	URL string
	// Name is the bot's username (1–16 characters of [A-Za-z0-9 _-]).
	Name string
	// Create makes this bot host a new room; otherwise it joins RoomCode.
	Create   bool
	RoomCode string
	// Noise is σ in metres for simulated distances.
	Noise float64
	// Unsupported makes the bot report supported:false (no UWB).
	Unsupported bool
	// Seed seeds the bot's simulated noise.
	Seed uint64

	// Host-only automation (Create must be set):
	// StartAfter sends start_game this long after the room is created
	// (0 = never, unless StartWhen says so).
	StartAfter time.Duration
	// StartWhen, if set, sends start_game as soon as it returns true for a
	// lobby snapshot (tests use it to wait for N players).
	StartWhen func(protocol.RoomState) bool
	// DetectAfter is the longest the host waits, after entering seating, for
	// every connected player to be ready before sending start_detection.
	// Zero means DefaultDetectAfter.
	DetectAfter time.Duration

	// LeaveAfter sends leave_room and stops after this long (0 = never).
	LeaveAfter time.Duration

	// OnJoined, if set, is called with the room code once the bot is in.
	OnJoined func(code string)
	// OnState, if set, is called with every room snapshot the bot applies.
	OnState func(protocol.RoomState)
	// Logger receives the bot's compact log lines. Defaults to slog.Default().
	Logger *slog.Logger
}

// DefaultDetectAfter is used when Config.DetectAfter is zero.
const DefaultDetectAfter = 2 * time.Second

// ErrRoomClosed is returned by Run when the server closes the room.
var ErrRoomClosed = errors.New("bot: room closed")

// Run connects and plays until ctx is cancelled (it then leaves the room),
// LeaveAfter elapses, or the room closes. It returns nil on a clean stop.
func Run(ctx context.Context, cfg Config) error {
	if cfg.DetectAfter <= 0 {
		cfg.DetectAfter = DefaultDetectAfter
	}
	if cfg.Logger == nil {
		cfg.Logger = slog.Default()
	}
	b := &bot{cfg: cfg, log: cfg.Logger.With(slog.String("bot", cfg.Name)), sampler: simgeo.NewSampler(cfg.Seed, cfg.Noise)}
	return b.run(ctx)
}

type bot struct {
	cfg     Config
	log     *slog.Logger
	sampler *simgeo.Sampler
	conn    *websocket.Conn

	playerID       string
	room           *protocol.RoomState
	sentReady      bool
	sentStart      bool
	sentDetect     bool
	handledAttempt int // last detecting attemptId handled
}

func (b *bot) run(ctx context.Context) error {
	dialCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	conn, _, err := websocket.Dial(dialCtx, b.cfg.URL, nil)
	cancel()
	if err != nil {
		return fmt.Errorf("bot %s: dial: %w", b.cfg.Name, err)
	}
	b.conn = conn
	defer conn.CloseNow()

	readCtx, stopRead := context.WithCancel(context.Background())
	defer stopRead()
	msgs := make(chan protocol.Message)
	readErr := make(chan error, 1)
	go func() {
		for {
			_, data, err := conn.Read(readCtx)
			if err != nil {
				readErr <- err
				return
			}
			msg, err := protocol.DecodeServer(data)
			if err != nil {
				b.log.Warn("undecodable message", slog.String("error", err.Error()))
				continue
			}
			select {
			case msgs <- msg:
			case <-readCtx.Done():
				return
			}
		}
	}()

	if b.cfg.Create {
		b.send(ctx, protocol.CreateRoom{ProtocolVersion: protocol.ProtocolVersion, Username: b.cfg.Name})
	} else {
		b.send(ctx, protocol.JoinRoom{ProtocolVersion: protocol.ProtocolVersion, RoomCode: b.cfg.RoomCode, Username: b.cfg.Name})
	}

	var (
		startTimer  <-chan time.Time
		detectTimer <-chan time.Time
		reportTimer <-chan time.Time
		leaveTimer  <-chan time.Time
		reportFor   int
	)
	if b.cfg.LeaveAfter > 0 {
		leaveTimer = time.After(b.cfg.LeaveAfter)
	}

	for {
		select {
		case <-ctx.Done():
			b.leave()
			return nil
		case <-leaveTimer:
			b.leave()
			return nil
		case err := <-readErr:
			if ctx.Err() != nil {
				return nil
			}
			return fmt.Errorf("bot %s: connection lost: %w", b.cfg.Name, err)
		case <-startTimer:
			startTimer = nil
			b.maybeStartGame(ctx, true)
		case <-detectTimer:
			detectTimer = nil
			b.maybeStartDetection(ctx, true)
		case <-reportTimer:
			reportTimer = nil
			b.sendReport(ctx, reportFor)
		case msg := <-msgs:
			switch p := msg.Payload.(type) {
			case protocol.RoomJoined:
				b.playerID = p.PlayerID
				b.apply(p.Room)
				b.log.Info("joined", slog.String("room", p.Room.Code), slog.String("player", p.PlayerID))
				if b.cfg.OnJoined != nil {
					b.cfg.OnJoined(p.Room.Code)
				}
				if b.cfg.Create && b.cfg.StartAfter > 0 {
					startTimer = time.After(b.cfg.StartAfter)
				}
			case protocol.RoomStateMessage:
				if b.room != nil && p.Room.Version <= b.room.Version {
					continue
				}
				b.apply(p.Room)
			case protocol.RoomClosed:
				b.log.Info("room closed", slog.String("reason", p.Reason))
				return ErrRoomClosed
			case protocol.ServerNiToken:
				// Bots don't range for real; the token only shows the relay works.
				b.log.Debug("token", slog.String("from", p.FromPlayerID), slog.Int("attempt", p.AttemptID))
				continue
			case protocol.Error:
				// invalid_phase (paused) and stale_attempt just mean "skip".
				b.log.Info("server error", slog.String("code", p.Code), slog.String("message", p.Message))
				continue
			default:
				continue
			}
			if b.room == nil {
				continue
			}
			// React to the snapshot.
			r := *b.room
			if r.Phase == protocol.PhaseLobby {
				b.maybeStartGame(ctx, false)
			}
			if r.Phase == protocol.PhaseSeating && r.Seating != nil {
				if !b.sentReady {
					b.sentReady = true
					b.send(ctx, protocol.SeatingReady{})
				}
				if b.cfg.Create && !b.sentDetect && detectTimer == nil {
					detectTimer = time.After(b.cfg.DetectAfter)
				}
				b.maybeStartDetection(ctx, false)
				d := r.Seating.Detection
				if d.Status == protocol.DetectionDetecting && d.AttemptID > b.handledAttempt {
					b.handledAttempt = d.AttemptID
					b.sendTokens(ctx, d.AttemptID)
					reportFor = d.AttemptID
					reportTimer = time.After(time.Duration(d.WindowMs) * time.Millisecond)
				}
			}
		}
	}
}

func (b *bot) apply(r protocol.RoomState) {
	b.room = &r
	b.log.Info("state", slog.String("summary", Summary(r)))
	if b.cfg.OnState != nil {
		b.cfg.OnState(r)
	}
}

func (b *bot) isHost() bool { return b.room != nil && b.room.HostPlayerID == b.playerID }

// maybeStartGame sends start_game once, from the host: when StartWhen says
// so, or when the StartAfter timer fired (timerFired).
func (b *bot) maybeStartGame(ctx context.Context, timerFired bool) {
	if !b.cfg.Create || b.sentStart || !b.isHost() || b.room.Phase != protocol.PhaseLobby {
		return
	}
	if timerFired || (b.cfg.StartWhen != nil && b.cfg.StartWhen(*b.room)) {
		b.sentStart = true
		b.send(ctx, protocol.StartGame{})
	}
}

// maybeStartDetection sends start_detection once, from the host: when every
// connected player is ready, or when the DetectAfter timer fired.
func (b *bot) maybeStartDetection(ctx context.Context, timerFired bool) {
	if !b.cfg.Create || b.sentDetect || !b.isHost() || b.room.Seating == nil ||
		b.room.Seating.Detection.Status == protocol.DetectionDetecting {
		return
	}
	if timerFired || allReady(*b.room) {
		b.sentDetect = true
		b.send(ctx, protocol.StartDetection{})
	}
}

func allReady(r protocol.RoomState) bool {
	for _, p := range r.Players {
		if p.Connected && !slices.Contains(r.Seating.ReadyPlayerIDs, p.ID) {
			return false
		}
	}
	return true
}

// sendTokens sends a random opaque token to every other connected player.
func (b *bot) sendTokens(ctx context.Context, attempt int) {
	for _, p := range b.room.Players {
		if p.ID == b.playerID || !p.Connected {
			continue
		}
		raw := make([]byte, 64)
		_, _ = rand.Read(raw)
		b.send(ctx, protocol.ClientNiToken{AttemptID: attempt, ToPlayerID: p.ID, Token: base64.StdEncoding.EncodeToString(raw)})
	}
}

// sendReport sends simulated distances to every other player (bots and
// humans alike), from the shared geometry over all player IDs.
func (b *bot) sendReport(ctx context.Context, attempt int) {
	if b.room == nil || b.room.Seating == nil || b.room.Seating.Detection.AttemptID != attempt {
		return // a newer attempt started; its own report follows
	}
	rep := protocol.RangingReport{AttemptID: attempt, Supported: !b.cfg.Unsupported, Measurements: []protocol.Measurement{}}
	if !b.cfg.Unsupported {
		ids := make([]string, len(b.room.Players))
		for i, p := range b.room.Players {
			ids[i] = p.ID
		}
		for _, peer := range ids {
			if peer == b.playerID {
				continue
			}
			if d, ok := b.sampler.Sample(ids, b.playerID, peer); ok && d > 0 {
				rep.Measurements = append(rep.Measurements, protocol.Measurement{PeerID: peer, DistanceMeters: d, SampleCount: 1})
			}
		}
	}
	b.send(ctx, rep)
}

func (b *bot) leave() {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	b.send(ctx, protocol.LeaveRoom{})
	_ = b.conn.Close(websocket.StatusNormalClosure, "bye")
}

func (b *bot) send(ctx context.Context, p protocol.Payload) {
	data, err := protocol.Encode(protocol.Message{Payload: p})
	if err != nil {
		b.log.Error("encode", slog.String("error", err.Error()))
		return
	}
	if err := b.conn.Write(ctx, websocket.MessageText, data); err != nil {
		b.log.Debug("send failed", slog.String("type", p.MessageType()), slog.String("error", err.Error()))
	}
}

// Summary renders a snapshot compactly: phase, players (host *, gone -),
// detection status and seating order by username.
func Summary(r protocol.RoomState) string {
	names := make(map[string]string, len(r.Players))
	var players []string
	for _, p := range r.Players {
		names[p.ID] = p.Username
		mark := ""
		if p.ID == r.HostPlayerID {
			mark += "*"
		}
		if !p.Connected {
			mark += "-"
		}
		players = append(players, p.Username+mark)
	}
	s := fmt.Sprintf("room=%s v%d phase=%s players=[%s]", r.Code, r.Version, r.Phase, strings.Join(players, " "))
	if r.Seating != nil {
		d := r.Seating.Detection
		order := make([]string, len(r.Seating.Order))
		for i, id := range r.Seating.Order {
			order[i] = names[id]
		}
		s += fmt.Sprintf(" ready=%d detection=%s#%d", len(r.Seating.ReadyPlayerIDs), d.Status, d.AttemptID)
		if d.MissingPairs != nil {
			s += fmt.Sprintf(" missing=%d", *d.MissingPairs)
		}
		if d.FailureReason != "" {
			s += " reason=" + d.FailureReason
		}
		s += " order=[" + strings.Join(order, " ") + "]"
	}
	return s
}
