package config

import (
	"log/slog"
	"strings"
	"testing"
	"time"
)

func env(m map[string]string) LookupFunc {
	return func(k string) (string, bool) {
		v, ok := m[k]
		return v, ok
	}
}

func TestLoadDefaults(t *testing.T) {
	cfg, err := Load(env(nil))
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	want := Config{
		Port:             8080,
		MinPlayers:       2,
		MaxPlayers:       10,
		DetectionWindow:  2 * time.Second,
		DetectionTimeout: 5 * time.Second,
		ReconnectGrace:   2 * time.Minute,
		LogLevel:         slog.LevelInfo,
		AppleAppIDs:      "9SLN3MCR92.com.chainofcommand.game",
	}
	if cfg != want {
		t.Errorf("defaults = %+v, want %+v", cfg, want)
	}
	if cfg != Default() {
		t.Errorf("Load(empty) = %+v, Default() = %+v", cfg, Default())
	}
}

func TestLoadOverrides(t *testing.T) {
	tests := []struct {
		name  string
		env   map[string]string
		check func(t *testing.T, c Config)
	}{
		{"port", map[string]string{"PORT": "9090"}, func(t *testing.T, c Config) {
			if c.Port != 9090 {
				t.Errorf("Port = %d", c.Port)
			}
		}},
		{"players", map[string]string{"MIN_PLAYERS": "4", "MAX_PLAYERS": "16"}, func(t *testing.T, c Config) {
			if c.MinPlayers != 4 || c.MaxPlayers != 16 {
				t.Errorf("Min/Max = %d/%d", c.MinPlayers, c.MaxPlayers)
			}
		}},
		{"min equals max", map[string]string{"MIN_PLAYERS": "5", "MAX_PLAYERS": "5"}, func(t *testing.T, c Config) {
			if c.MinPlayers != 5 || c.MaxPlayers != 5 {
				t.Errorf("Min/Max = %d/%d", c.MinPlayers, c.MaxPlayers)
			}
		}},
		{"detection", map[string]string{"DETECTION_WINDOW_MS": "2500", "DETECTION_TIMEOUT_MS": "7000"}, func(t *testing.T, c Config) {
			if c.DetectionWindow != 2500*time.Millisecond || c.DetectionTimeout != 7*time.Second {
				t.Errorf("window/timeout = %v/%v", c.DetectionWindow, c.DetectionTimeout)
			}
		}},
		{"reconnect grace", map[string]string{"RECONNECT_GRACE_MS": "30000"}, func(t *testing.T, c Config) {
			if c.ReconnectGrace != 30*time.Second {
				t.Errorf("ReconnectGrace = %v", c.ReconnectGrace)
			}
		}},
		{"log level debug", map[string]string{"LOG_LEVEL": "debug"}, func(t *testing.T, c Config) {
			if c.LogLevel != slog.LevelDebug {
				t.Errorf("LogLevel = %v", c.LogLevel)
			}
		}},
		{"log level warn uppercase", map[string]string{"LOG_LEVEL": "WARN"}, func(t *testing.T, c Config) {
			if c.LogLevel != slog.LevelWarn {
				t.Errorf("LogLevel = %v", c.LogLevel)
			}
		}},
		{"log level error", map[string]string{"LOG_LEVEL": "error"}, func(t *testing.T, c Config) {
			if c.LogLevel != slog.LevelError {
				t.Errorf("LogLevel = %v", c.LogLevel)
			}
		}},
		{"whitespace trimmed", map[string]string{"PORT": " 9000 "}, func(t *testing.T, c Config) {
			if c.Port != 9000 {
				t.Errorf("Port = %d", c.Port)
			}
		}},
		{"app links", map[string]string{
			"APPLE_APP_IDS":    " 9SLN3MCR92.com.chainofcommand.game, ABCDE12345.com.example.dev ,",
			"APP_DOWNLOAD_URL": "https://testflight.apple.com/join/abc",
		}, func(t *testing.T, c Config) {
			ids := c.AppleAppIDList()
			if len(ids) != 2 || ids[0] != "9SLN3MCR92.com.chainofcommand.game" || ids[1] != "ABCDE12345.com.example.dev" {
				t.Errorf("AppleAppIDList = %q", ids)
			}
			if c.AppDownloadURL != "https://testflight.apple.com/join/abc" {
				t.Errorf("AppDownloadURL = %q", c.AppDownloadURL)
			}
		}},
		{"empty uses default", map[string]string{"PORT": "", "LOG_LEVEL": ""}, func(t *testing.T, c Config) {
			if c.Port != 8080 || c.LogLevel != slog.LevelInfo {
				t.Errorf("Port/LogLevel = %d/%v", c.Port, c.LogLevel)
			}
		}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			cfg, err := Load(env(tt.env))
			if err != nil {
				t.Fatalf("Load: %v", err)
			}
			tt.check(t, cfg)
		})
	}
}

func TestLoadValidation(t *testing.T) {
	tests := []struct {
		name    string
		env     map[string]string
		wantVar string // the error must name this variable
	}{
		{"port not a number", map[string]string{"PORT": "abc"}, "PORT"},
		{"app ID without team", map[string]string{"APPLE_APP_IDS": "com.chainofcommand.game"}, "APPLE_APP_IDS"},
		{"app ID bad team", map[string]string{"APPLE_APP_IDS": "9sln3mcr92.com.chainofcommand.game"}, "APPLE_APP_IDS"},
		{"download URL not https", map[string]string{"APP_DOWNLOAD_URL": "http://example.com"}, "APP_DOWNLOAD_URL"},
		{"port zero", map[string]string{"PORT": "0"}, "PORT"},
		{"port too large", map[string]string{"PORT": "65536"}, "PORT"},
		{"min players zero", map[string]string{"MIN_PLAYERS": "0"}, "MIN_PLAYERS"},
		{"min players negative", map[string]string{"MIN_PLAYERS": "-1"}, "MIN_PLAYERS"},
		{"min players not a number", map[string]string{"MIN_PLAYERS": "two"}, "MIN_PLAYERS"},
		{"min above max", map[string]string{"MIN_PLAYERS": "6", "MAX_PLAYERS": "5"}, "MIN_PLAYERS"},
		{"max players above limit", map[string]string{"MAX_PLAYERS": "17"}, "MAX_PLAYERS"},
		{"max players zero", map[string]string{"MAX_PLAYERS": "0"}, "MAX_PLAYERS"},
		{"max players not a number", map[string]string{"MAX_PLAYERS": "ten"}, "MAX_PLAYERS"},
		{"window zero", map[string]string{"DETECTION_WINDOW_MS": "0"}, "DETECTION_WINDOW_MS"},
		{"window not a number", map[string]string{"DETECTION_WINDOW_MS": "4s"}, "DETECTION_WINDOW_MS"},
		{"timeout equals window", map[string]string{"DETECTION_WINDOW_MS": "4000", "DETECTION_TIMEOUT_MS": "4000"}, "DETECTION_TIMEOUT_MS"},
		{"timeout below window", map[string]string{"DETECTION_TIMEOUT_MS": "1500"}, "DETECTION_TIMEOUT_MS"},
		{"timeout not a number", map[string]string{"DETECTION_TIMEOUT_MS": "soon"}, "DETECTION_TIMEOUT_MS"},
		{"reconnect grace zero", map[string]string{"RECONNECT_GRACE_MS": "0"}, "RECONNECT_GRACE_MS"},
		{"reconnect grace not a number", map[string]string{"RECONNECT_GRACE_MS": "2m"}, "RECONNECT_GRACE_MS"},
		{"log level unknown", map[string]string{"LOG_LEVEL": "verbose"}, "LOG_LEVEL"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := Load(env(tt.env))
			if err == nil {
				t.Fatal("Load succeeded, want error")
			}
			if !strings.Contains(err.Error(), tt.wantVar) {
				t.Errorf("error %q does not name %s", err, tt.wantVar)
			}
		})
	}
}

func TestLoadReportsEveryBadVariable(t *testing.T) {
	_, err := Load(env(map[string]string{"PORT": "abc", "LOG_LEVEL": "loud"}))
	if err == nil {
		t.Fatal("Load succeeded, want error")
	}
	for _, v := range []string{"PORT", "LOG_LEVEL"} {
		if !strings.Contains(err.Error(), v) {
			t.Errorf("error %q does not name %s", err, v)
		}
	}
}
