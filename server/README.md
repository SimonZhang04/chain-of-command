# Chain of Command server

The authoritative game server: a Go module using Gin for HTTP. Clients
connect over a WebSocket at `/ws` (protocol types in `internal/protocol`,
transport in `internal/ws`). See
[`docs/architecture.md`](../docs/architecture.md) and
[`protocol/PROTOCOL.md`](../protocol/PROTOCOL.md).

## Running locally

Requires the Go version in [`go.mod`](go.mod).

```sh
cd server
go run ./cmd/server
curl localhost:8080/healthz      # {"status":"ok"}
```

Tests:

```sh
cd server
go vet ./...
go test -race ./...
```

## Running with Docker

From the repository root:

```sh
docker compose up --build
curl localhost:8080/healthz
```

The image is a static binary on `distroless/static`, running as a non-root
user. To build the image on its own: `docker build server/`.

## Configuration

All settings are environment variables. Unset or empty variables use the
default. An invalid value makes the server exit with a non-zero status and a
message naming the variable.

| Variable | Default | Rules |
|---|---|---|
| `PORT` | `8080` | 1–65535. Not passed through by `docker-compose.yml`, where the container always listens on 8080. Change the host side of the port mapping instead. |
| `MIN_PLAYERS` | `2` | ≥ 1 and ≤ `MAX_PLAYERS`. Connected players needed to start a game. |
| `MAX_PLAYERS` | `10` | 1–16 (the exact seating solver gets slow beyond 16). |
| `DETECTION_WINDOW_MS` | `2000` | > 0. Seat-detection sampling window sent to phones. |
| `DETECTION_TIMEOUT_MS` | `5000` | > `DETECTION_WINDOW_MS`. Hard deadline for a detection attempt. |
| `RECONNECT_GRACE_MS` | `120000` | > 0. How long a player whose socket dropped keeps their lobby seat (and how long a room with nobody connected survives) before the server gives up. They come back with `resume_session`. |
| `LOG_LEVEL` | `info` | `debug`, `info`, `warn` or `error`. `debug` also puts Gin in debug mode. |

With Docker Compose, set them in your shell or in a `.env` file next to
`docker-compose.yml` (git-ignored), for example `LOG_LEVEL=debug`.

Logs are JSON lines on stdout. Every request is logged except `GET /healthz`.

## Runbook: playtest over LAN

Use this when the phones and the laptop running the server are in the same
room.

1. Start the server: `go run ./cmd/server` or `docker compose up --build`.
2. Find the laptop's IP address on the local network:
   - macOS: `ipconfig getifaddr en0` (Wi-Fi). Try `en1` if that prints nothing.
3. Make sure every phone is on the **same Wi-Fi network** as the laptop.
   Guest networks and some university or office networks block
   device-to-device traffic. Use a phone hotspot or home router if phones
   can't connect.
4. In the iOS app, set the server URL to `ws://<laptop-ip>:8080/ws`.
5. The first time the server runs, macOS may ask whether to allow incoming
   network connections. Click **Allow**. If you clicked Deny, re-enable it in
   System Settings → Network → Firewall → Options.
6. Check from a phone's browser that `http://<laptop-ip>:8080/healthz` shows
   `{"status":"ok"}`.

## Runbook: Cloudflare Tunnel (homelab)

Use this to reach a server on a homelab machine from anywhere, with TLS.

1. On the homelab machine, run the server with Docker Compose so it is
   listening on `localhost:8080`.
2. Create a Cloudflare Tunnel (`cloudflared`) with a public hostname, for
   example `coc.example.com`, whose service is `http://localhost:8080`.
   Cloudflare Tunnels support WebSockets with no extra configuration.
3. Check `https://<hostname>/healthz` returns `{"status":"ok"}`.
4. In the iOS app, set the server URL to `wss://<hostname>/ws`. Note `wss`,
   because the tunnel terminates TLS.
5. Idle connections: Cloudflare closes WebSockets that carry no traffic for
   about 100 seconds. The server pings every connection every 20 seconds
   (added in #4), so game connections stay open through the tunnel.
