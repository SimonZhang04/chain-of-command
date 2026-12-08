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
| `APPLE_APP_IDS` | `9SLN3MCR92.com.chainofcommand.game` | Comma-separated `<TeamID>.<bundle ID>` values that invite links (`/join/CODE`) open, served in `/.well-known/apple-app-site-association`. Must match the iOS build's team and bundle ID. |
| `APP_DOWNLOAD_URL` | (unset) | Optional `https://` "Get the app" link on the invite page for people without the app, e.g. the TestFlight public link. |

With Docker Compose, set them in your shell or in a `.env` file next to
`docker-compose.yml` (git-ignored), for example `LOG_LEVEL=debug`.

Logs are JSON lines on stdout. Every request is logged except `GET /healthz`.

## Open rooms

`POST /rooms/open` (PROTOCOL.md §12.2) tells the app's home screen which of
its recent rooms it can still get into: the room exists and either the sent
session token still holds a seat, or it's a lobby with space. It only answers
about the codes sent.

```sh
curl -s localhost:8080/rooms/open -H 'Content-Type: application/json' \
  -d '{"rooms":[{"code":"KXQT"}]}'          # {"open":[...]}
```

## Invite links

The lobby's Share button sends `https://<server>/join/CODE`. On an iPhone with
the app, iOS opens the link in the app (a universal link), which fills in the
code on the Join sheet. iOS checks this against
`/.well-known/apple-app-site-association`, served from `APPLE_APP_IDS`;
Apple's CDN fetches and caches it, so a change can take a while to reach
phones. Otherwise the link opens a small page at `/join/CODE` with the code,
an **Open in app** button (`chainofcommand://join/CODE`, the app's URL scheme),
and the optional `APP_DOWNLOAD_URL` link. iOS only opens the app directly if
the installed app's `<team>.<bundle ID>` is in `APPLE_APP_IDS`. The page doesn't check whether the room
exists.

```sh
curl localhost:8080/.well-known/apple-app-site-association
curl localhost:8080/join/KXQT
```

## Bots

`cmd/bots` fills a room with scripted players, so one developer with one
simulator (or one phone) can run a full lobby → seating → detection flow.
Bots are ordinary clients:
- they mark themselves ready in seating and relay NearbyInteraction tokens;
- they report simulated distances using the shared geometry rule
  (`internal/simgeo`, `docs/architecture.md` §8), the same rule the iOS
  simulated ranging uses, so bots and simulated phones agree on one table.

They are not part of the Docker image.

**Recipe: simulator + 4 bots.** Start the server, host a game in the
Simulator, then fill the room with the code it shows:

```sh
cd server
go run ./cmd/server                              # terminal 1
go run ./cmd/bots --room KXQT --count 4          # terminal 2, with your code
```

Start the game and tap **Detect seats** on the Simulator. The bots report
distances to everyone, including the Simulator's player, and the circle
settles into sorted-player-ID order (up to rotation and mirror image).

**A room run entirely by bots** (no phone needed): bot 1 hosts, prints the
code on stdout, starts the game after 2 s, and starts detection once everyone
is ready:

```sh
go run ./cmd/bots --create --count 3 --start-after 2s
```

| Flag | Default | Meaning |
|---|---|---|
| `--url` | `ws://localhost:8080/ws` | Server WebSocket URL. |
| `--room CODE` / `--create` | — | Join an existing room, or have bot 1 host a new one (exactly one). |
| `--count N` | `4` | Number of bots. |
| `--name-prefix` | `Bot` | Bots are named `Bot1…BotN`. |
| `--noise σ` | `0.05` | Distance noise in metres. |
| `--unsupported K` | `0` | The first K bots report `supported: false` (no UWB). |
| `--leave-after d` | stay | Leave the room after `d` (e.g. `20s`). |
| `--start-after d` | never | With `--create`: the host sends `start_game` after `d`. |
| `--detect-after d` | `2s` | With `--create`: the longest the host waits for everyone to be ready before `start_detection`. |
| `--seed` | time | Noise seed, for repeatable runs. |
| `-v` | off | Debug logging. |

Logs go to stderr, one compact line per snapshot: phase, players (`*` host,
`-` disconnected), ready count, detection status and seating order by name.
Ctrl-C makes every bot leave its room. Server errors such as `invalid_phase`
(the game is paused) or `stale_attempt` are logged and skipped.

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
