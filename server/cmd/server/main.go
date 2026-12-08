// Command server runs the Chain of Command game server.
package main

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"strconv"
	"syscall"

	"github.com/SimonZhang04/chain-of-command/server/internal/config"
	"github.com/SimonZhang04/chain-of-command/server/internal/httpserver"
	"github.com/SimonZhang04/chain-of-command/server/internal/joinlink"
	"github.com/SimonZhang04/chain-of-command/server/internal/logging"
	"github.com/SimonZhang04/chain-of-command/server/internal/openrooms"
	"github.com/SimonZhang04/chain-of-command/server/internal/room"
	"github.com/SimonZhang04/chain-of-command/server/internal/ws"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "server:", err)
		os.Exit(1)
	}
}

func run() error {
	cfg, err := config.Load(os.LookupEnv)
	if err != nil {
		return err
	}
	logger := logging.New(os.Stdout, cfg.LogLevel)
	slog.SetDefault(logger)
	logger.Info("config loaded",
		slog.Int("port", cfg.Port),
		slog.Int("min_players", cfg.MinPlayers),
		slog.Int("max_players", cfg.MaxPlayers),
		slog.Int64("detection_window_ms", cfg.DetectionWindow.Milliseconds()),
		slog.Int64("detection_timeout_ms", cfg.DetectionTimeout.Milliseconds()),
		slog.Int64("reconnect_grace_ms", cfg.ReconnectGrace.Milliseconds()),
		slog.String("log_level", cfg.LogLevel.String()),
		slog.Any("apple_app_ids", cfg.AppleAppIDList()),
		slog.Bool("app_download_url_set", cfg.AppDownloadURL != ""),
	)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	ln, err := net.Listen("tcp", net.JoinHostPort("", strconv.Itoa(cfg.Port)))
	if err != nil {
		return err
	}
	router := httpserver.NewRouter(logger, cfg.LogLevel == slog.LevelDebug)
	rooms := room.NewManager(room.Config{
		MinPlayers:       cfg.MinPlayers,
		MaxPlayers:       cfg.MaxPlayers,
		DetectionWindow:  cfg.DetectionWindow,
		DetectionTimeout: cfg.DetectionTimeout,
		ReconnectGrace:   cfg.ReconnectGrace,
	}, logger)
	wsServer := ws.NewServer(rooms, ws.Options{Logger: logger})
	wsServer.Register(router)
	joinlink.Register(router, joinlink.Options{AppIDs: cfg.AppleAppIDList(), DownloadURL: cfg.AppDownloadURL})
	openrooms.Register(router, rooms)

	err = httpserver.Serve(ctx, ln, router, logger)

	// http.Server.Shutdown doesn't track hijacked (WebSocket) connections,
	// so close them separately once the listener has stopped: first tell
	// every player room_closed{server_shutdown}, then flush and close the
	// sockets.
	rooms.Shutdown()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), httpserver.ShutdownTimeout)
	defer cancel()
	if wsErr := wsServer.Shutdown(shutdownCtx); wsErr != nil && err == nil {
		err = wsErr
	}
	return err
}
