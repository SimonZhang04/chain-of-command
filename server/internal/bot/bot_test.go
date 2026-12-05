package bot

import (
	"context"
	"io"
	"log/slog"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"go.uber.org/goleak"

	"github.com/SimonZhang04/chain-of-command/server/internal/protocol"
	"github.com/SimonZhang04/chain-of-command/server/internal/room"
	"github.com/SimonZhang04/chain-of-command/server/internal/seating"
	"github.com/SimonZhang04/chain-of-command/server/internal/simgeo"
	"github.com/SimonZhang04/chain-of-command/server/internal/ws"
)

func TestMain(m *testing.M) {
	goleak.VerifyTestMain(m)
}

var quiet = slog.New(slog.NewTextHandler(io.Discard, nil))

// startServer runs the real server in-process with a short detection window.
func startServer(t *testing.T) string {
	t.Helper()
	m := room.NewManager(room.Config{
		MinPlayers: 2, MaxPlayers: 10,
		DetectionWindow: 200 * time.Millisecond, DetectionTimeout: 3 * time.Second,
	}, quiet)
	srv := ws.NewServer(m, ws.Options{Logger: quiet})
	hs := httptest.NewServer(srv)
	t.Cleanup(func() {
		m.Shutdown()
		_ = srv.Shutdown(context.Background())
		hs.Close()
	})
	return "ws" + strings.TrimPrefix(hs.URL, "http") + ws.Path
}

// runTable runs a host bot plus `others` bots and returns the host's view of
// the first finished detection attempt.
func runTable(t *testing.T, others, unsupported int) protocol.RoomState {
	t.Helper()
	url := startServer(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	total := others + 1
	done := make(chan protocol.RoomState, 1)
	codes := make(chan string, 1)
	var wg sync.WaitGroup
	run := func(cfg Config) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := Run(ctx, cfg); err != nil && ctx.Err() == nil {
				t.Errorf("%s: %v", cfg.Name, err)
			}
		}()
	}
	run(Config{
		URL: url, Name: "Host", Create: true, Noise: simgeo.DefaultSigma, Seed: 1, Logger: quiet,
		Unsupported: unsupported > 0,
		StartWhen:   func(r protocol.RoomState) bool { return len(r.Players) == total },
		OnJoined:    func(code string) { codes <- code },
		OnState: func(r protocol.RoomState) {
			if r.Seating != nil {
				s := r.Seating.Detection.Status
				if s == protocol.DetectionComplete || s == protocol.DetectionFailed {
					select {
					case done <- r:
					default:
					}
				}
			}
		},
	})
	var code string
	select {
	case code = <-codes:
	case <-time.After(5 * time.Second):
		t.Fatal("host never joined")
	}
	for i := range others {
		run(Config{
			URL: url, Name: "Bot" + string(rune('1'+i)), RoomCode: code, Noise: simgeo.DefaultSigma,
			Seed: uint64(i + 2), Logger: quiet, Unsupported: i+1 < unsupported,
		})
	}

	var final protocol.RoomState
	select {
	case final = <-done:
	case <-time.After(15 * time.Second):
		t.Fatal("detection never finished")
	}
	cancel()
	wg.Wait()
	return final
}

func playerIDs(r protocol.RoomState) []string {
	ids := make([]string, len(r.Players))
	for i, p := range r.Players {
		ids[i] = p.ID
	}
	return ids
}

func TestHostAndFourBotsDetectSeats(t *testing.T) {
	r := runTable(t, 4, 0)
	d := r.Seating.Detection
	if d.Status != protocol.DetectionComplete {
		t.Fatalf("detection %+v", d)
	}
	if len(r.Players) != 5 {
		t.Fatalf("%d players", len(r.Players))
	}
	// The shared geometry seats players in sorted-ID order.
	if !seating.EquivalentCycles(r.Seating.Order, simgeo.Sorted(playerIDs(r))) {
		t.Errorf("order %v, want equivalent to sorted IDs %v", r.Seating.Order, simgeo.Sorted(playerIDs(r)))
	}
}

func TestOneUnsupportedBotStillMeasuredByOthers(t *testing.T) {
	r := runTable(t, 4, 1) // the host reports supported:false
	d := r.Seating.Detection
	if d.Status != protocol.DetectionComplete || d.MissingPairs == nil || *d.MissingPairs != 0 {
		t.Fatalf("detection %+v: every pair should have at least one direction", d)
	}
	if !seating.EquivalentCycles(r.Seating.Order, simgeo.Sorted(playerIDs(r))) {
		t.Errorf("order %v", r.Seating.Order)
	}
}

func TestSummary(t *testing.T) {
	missing := 0
	r := protocol.RoomState{
		Code: "KXQT", Version: 7, Phase: protocol.PhaseSeating, HostPlayerID: "a",
		Players: []protocol.PlayerInfo{{ID: "a", Username: "Alice", Connected: true}, {ID: "b", Username: "Bob"}},
		Seating: &protocol.SeatingState{
			Order: []string{"b", "a"}, ReadyPlayerIDs: []string{"a"},
			Detection: protocol.DetectionState{Status: protocol.DetectionComplete, AttemptID: 2, MissingPairs: &missing},
		},
	}
	want := "room=KXQT v7 phase=seating players=[Alice* Bob-] ready=1 detection=complete#2 missing=0 order=[Bob Alice]"
	if got := Summary(r); got != want {
		t.Errorf("Summary =\n %s\nwant\n %s", got, want)
	}
}
