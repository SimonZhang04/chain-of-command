// Command bots fills a room with scripted players for manual testing (#10).
//
//	go run ./cmd/bots --create --count 3 --start-after 2s
//	go run ./cmd/bots --room KXQT --count 4
//
// See server/README.md, "Bots".
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"github.com/SimonZhang04/chain-of-command/server/internal/bot"
	"github.com/SimonZhang04/chain-of-command/server/internal/simgeo"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "bots:", err)
		os.Exit(1)
	}
}

func run() error {
	var (
		url         = flag.String("url", "ws://localhost:8080/ws", "server WebSocket URL")
		roomCode    = flag.String("room", "", "join this room code")
		create      = flag.Bool("create", false, "bot 1 hosts a new room and prints its code")
		count       = flag.Int("count", 4, "number of bots")
		namePrefix  = flag.String("name-prefix", "Bot", "bot names are <prefix>1..<prefix>N")
		noise       = flag.Float64("noise", simgeo.DefaultSigma, "distance noise σ in metres")
		unsupported = flag.Int("unsupported", 0, "the first K bots report supported:false")
		leaveAfter  = flag.Duration("leave-after", 0, "leave the room after this long (0 = stay)")
		startAfter  = flag.Duration("start-after", 0, "with --create: host sends start_game after this long")
		detectAfter = flag.Duration("detect-after", bot.DefaultDetectAfter, "with --create: longest the host waits for everyone to be ready before start_detection")
		seed        = flag.Uint64("seed", uint64(time.Now().UnixNano()), "noise seed")
		verbose     = flag.Bool("v", false, "debug logging")
	)
	flag.Parse()
	switch {
	case *create == (*roomCode != ""):
		return errors.New("use exactly one of --create or --room CODE")
	case *count < 1:
		return errors.New("--count must be at least 1")
	case *startAfter > 0 && !*create:
		return errors.New("--start-after needs --create")
	}

	level := slog.LevelInfo
	if *verbose {
		level = slog.LevelDebug
	}
	logger := slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: level}))

	// SIGINT/SIGTERM: every bot leaves its room, then the program exits.
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	cfg := func(i int) bot.Config {
		return bot.Config{
			URL: *url, Name: fmt.Sprintf("%s%d", *namePrefix, i+1), Noise: *noise,
			Unsupported: i < *unsupported, Seed: *seed + uint64(i), LeaveAfter: *leaveAfter,
			Logger: logger,
		}
	}

	var wg sync.WaitGroup
	errs := make(chan error, *count)
	start := func(c bot.Config) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := bot.Run(ctx, c); err != nil && !errors.Is(err, bot.ErrRoomClosed) {
				errs <- err
			}
		}()
	}

	code := *roomCode
	first := 0
	if *create {
		joined := make(chan string, 1)
		host := cfg(0)
		host.Create = true
		host.StartAfter = *startAfter
		host.DetectAfter = *detectAfter
		host.OnJoined = func(c string) { joined <- c }
		start(host)
		select {
		case code = <-joined:
			fmt.Println(code) // stdout: just the code, for scripts
		case err := <-errs:
			return err
		case <-ctx.Done():
			wg.Wait()
			return nil
		}
		first = 1
	}
	for i := first; i < *count; i++ {
		c := cfg(i)
		c.RoomCode = code
		start(c)
	}

	wg.Wait()
	close(errs)
	var all []error
	for err := range errs {
		all = append(all, err)
	}
	return errors.Join(all...)
}
