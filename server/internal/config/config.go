// Package config loads and validates the server's configuration from
// environment variables. See server/README.md for the full list.
package config

import (
	"errors"
	"fmt"
	"log/slog"
	"strconv"
	"strings"
	"time"
)

// Environment variable names.
const (
	EnvPort               = "PORT"
	EnvMinPlayers         = "MIN_PLAYERS"
	EnvMaxPlayers         = "MAX_PLAYERS"
	EnvDetectionWindowMS  = "DETECTION_WINDOW_MS"
	EnvDetectionTimeoutMS = "DETECTION_TIMEOUT_MS"
	EnvReconnectGraceMS   = "RECONNECT_GRACE_MS"
	EnvLogLevel           = "LOG_LEVEL"
)

// MaxPlayersLimit is the largest allowed MAX_PLAYERS. The seating solver
// (#7) is exact (Held-Karp), and its cost doubles with every extra player:
// 16 players solve in a few milliseconds, but around 20 the solve takes
// roughly a second and hundreds of MB, so 16 is the cap.
const MaxPlayersLimit = 16

// Config is the validated server configuration.
type Config struct {
	// Port is the TCP port the HTTP/WebSocket server listens on.
	Port int
	// MinPlayers is how many connected players the host needs to start a game.
	MinPlayers int
	// MaxPlayers is a room's capacity. At most MaxPlayersLimit.
	MaxPlayers int
	// DetectionWindow is how long each phone measures UWB distances during
	// one seat-detection attempt. Sent to phones as detection.windowMs.
	DetectionWindow time.Duration
	// DetectionTimeout is the server's hard deadline for a detection
	// attempt, measured from its start. When it fires, the server solves
	// the seating from whatever reports have arrived. Must exceed
	// DetectionWindow, leaving time for phones to exchange tokens.
	DetectionTimeout time.Duration
	// ReconnectGrace is how long a player whose socket dropped keeps their
	// seat in the lobby (and how long a room with nobody connected lives)
	// before the server gives up on them. They resume with resume_session.
	ReconnectGrace time.Duration
	// LogLevel is the minimum level written to the logs.
	LogLevel slog.Level
}

// Default returns the configuration used when no variables are set.
func Default() Config {
	return Config{
		Port:             8080,
		MinPlayers:       2,
		MaxPlayers:       10,
		DetectionWindow:  2000 * time.Millisecond,
		DetectionTimeout: 5000 * time.Millisecond,
		ReconnectGrace:   120 * time.Second,
		LogLevel:         slog.LevelInfo,
	}
}

// LookupFunc looks up an environment variable. os.LookupEnv satisfies it.
type LookupFunc func(key string) (string, bool)

// Load reads the configuration through lookup, applying defaults for unset
// or empty variables. It returns an error naming every invalid variable.
func Load(lookup LookupFunc) (Config, error) {
	cfg := Default()
	var errs []error

	readInt := func(key string, dst *int) {
		raw, ok := lookup(key)
		raw = strings.TrimSpace(raw)
		if !ok || raw == "" {
			return
		}
		v, err := strconv.Atoi(raw)
		if err != nil {
			errs = append(errs, fmt.Errorf("%s=%q: must be an integer", key, raw))
			return
		}
		*dst = v
	}

	windowMS := int(cfg.DetectionWindow / time.Millisecond)
	timeoutMS := int(cfg.DetectionTimeout / time.Millisecond)
	graceMS := int(cfg.ReconnectGrace / time.Millisecond)

	readInt(EnvPort, &cfg.Port)
	readInt(EnvMinPlayers, &cfg.MinPlayers)
	readInt(EnvMaxPlayers, &cfg.MaxPlayers)
	readInt(EnvDetectionWindowMS, &windowMS)
	readInt(EnvDetectionTimeoutMS, &timeoutMS)
	readInt(EnvReconnectGraceMS, &graceMS)

	if raw, ok := lookup(EnvLogLevel); ok && strings.TrimSpace(raw) != "" {
		level, err := parseLogLevel(strings.TrimSpace(raw))
		if err != nil {
			errs = append(errs, fmt.Errorf("%s=%q: %w", EnvLogLevel, raw, err))
		} else {
			cfg.LogLevel = level
		}
	}

	// Range validation runs only on values that parsed, so each bad
	// variable is reported once.
	if len(errs) == 0 {
		if cfg.Port < 1 || cfg.Port > 65535 {
			errs = append(errs, fmt.Errorf("%s=%d: must be between 1 and 65535", EnvPort, cfg.Port))
		}
		if cfg.MaxPlayers < 1 || cfg.MaxPlayers > MaxPlayersLimit {
			errs = append(errs, fmt.Errorf("%s=%d: must be between 1 and %d", EnvMaxPlayers, cfg.MaxPlayers, MaxPlayersLimit))
		}
		if cfg.MinPlayers < 1 {
			errs = append(errs, fmt.Errorf("%s=%d: must be at least 1", EnvMinPlayers, cfg.MinPlayers))
		} else if cfg.MinPlayers > cfg.MaxPlayers {
			errs = append(errs, fmt.Errorf("%s=%d: must not exceed %s (%d)", EnvMinPlayers, cfg.MinPlayers, EnvMaxPlayers, cfg.MaxPlayers))
		}
		if windowMS < 1 {
			errs = append(errs, fmt.Errorf("%s=%d: must be positive", EnvDetectionWindowMS, windowMS))
		}
		if timeoutMS <= windowMS {
			errs = append(errs, fmt.Errorf("%s=%d: must be greater than %s (%d)", EnvDetectionTimeoutMS, timeoutMS, EnvDetectionWindowMS, windowMS))
		}
		if graceMS < 1 {
			errs = append(errs, fmt.Errorf("%s=%d: must be positive", EnvReconnectGraceMS, graceMS))
		}
	}

	if len(errs) > 0 {
		return Config{}, fmt.Errorf("invalid configuration: %w", errors.Join(errs...))
	}
	cfg.DetectionWindow = time.Duration(windowMS) * time.Millisecond
	cfg.DetectionTimeout = time.Duration(timeoutMS) * time.Millisecond
	cfg.ReconnectGrace = time.Duration(graceMS) * time.Millisecond
	return cfg, nil
}

func parseLogLevel(s string) (slog.Level, error) {
	switch strings.ToLower(s) {
	case "debug":
		return slog.LevelDebug, nil
	case "info":
		return slog.LevelInfo, nil
	case "warn":
		return slog.LevelWarn, nil
	case "error":
		return slog.LevelError, nil
	}
	return 0, errors.New("must be one of debug, info, warn, error")
}
