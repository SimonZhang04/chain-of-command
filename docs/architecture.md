# Chain of Command: Architecture (Milestone 1)

This document is the shared reference for the server and iOS tracks. The wire
contract itself lives in [`protocol/PROTOCOL.md`](../protocol/PROTOCOL.md).
This document explains how the pieces fit together and why. Later milestones
(role distribution, phases, voting, swap detection, 2 m range checks) must
extend the design described here without breaking it.

Keywords **MUST**, **SHOULD** and **MAY** are used in the RFC 2119 sense.

---

## 1. Repository layout

```
/
├── server/              Go module (Gin HTTP + WebSocket). Authoritative game server.
│   ├── cmd/server/      Server entry point.
│   ├── cmd/bots/        Bot-client CLI used for testing (#10). Not shipped in the Docker image.
│   └── internal/        protocol, ws, room, seating, simgeo, bot, ...
├── ios/                 Xcode project `ChainOfCommand` (Swift / SwiftUI).
│   └── ChainOfCommand/  App sources: Models/Protocol, Networking, Ranging, Features/...
├── protocol/            The wire contract, shared by both tracks.
│   ├── PROTOCOL.md      Protocol v1 specification.
│   ├── README.md        How the test suites consume the fixtures.
│   └── fixtures/        One JSON file per message (and per room_state variant).
├── docs/                Architecture and design notes (this file).
└── docker-compose.yml   Runs the server locally (added in #2).
```

Each issue lists the paths it owns, so parallel work doesn't collide.
`protocol/**` changes only by deliberate, reviewed protocol changes. When it
changes, the Go and Swift fixture tests both have to pass again.

---

## 2. The server is authoritative

Every phone has its own view of the world: its own UWB distances, its own
clock, its own taps. If clients updated shared state independently, phones
would disagree about the seating order, the phase and who is host. So:

- **Clients send intents.** Examples: "start the game", "swap these two
  seats", "here are my measured distances". An intent is a request. The server
  validates it and may reject it with an `error`.
- **The server owns all shared state.** It applies valid intents, and after
  **every** state change it broadcasts a **full `room_state` snapshot** to
  every player in the room.
- **Snapshots carry a monotonically increasing `version`.** `version` starts at
  `1` when the room is created and increases by exactly one per state change.
  A client keeps the highest version it has seen for its current room and
  **MUST** discard any snapshot with a version ≤ that value.
- **Clients never mutate shared state locally.** The UI is a pure function of
  the latest snapshot plus purely local UI state (text fields, sheets,
  in-progress gestures, and **each phone's own rotation of the seating
  circle**, §6). The **only** exception is the host's in-progress drag of a
  player's dot (#18). The dot follows the finger locally, then the next
  snapshot decides where it ends up.
- Full snapshots, not diffs: rooms are small (≤ 16 players, a few KB), so the
  simplicity of "replace everything" is worth more than the bandwidth.
  Snapshots also make recovery from a dropped message trivial.

This also answers the "which device is ground truth" question in
`Milestones.md`: **no device is**. Every device reports raw measurements and the
server computes the single answer (see §6).

---

## 3. Transport

- One WebSocket per client at **`GET /ws`**, using text frames that carry
  UTF-8 JSON. Each frame holds exactly one message envelope.
- Envelope: `{"type": string, "requestId"?: string, "payload": object}`. See
  PROTOCOL.md §2.
- The socket's lifetime is independent of room membership. A client connects
  once, then creates or joins a room. If the room closes (for example, the host
  left) the client stays connected and may create or join another room on the
  same socket.
- Keep-alive: the server sends WebSocket pings every 20 s, and the iOS client
  also pings every 20 s. A dead connection counts as a disconnect (§9).
- Maximum frame size is 64 KB. Each connection has a bounded outbound buffer
  (about 32 messages). A client that stops reading is disconnected rather than
  allowed to block its room.
- No authentication in M1. `sessionToken` is issued on join but not used until
  reconnect support lands in Milestone 3.

---

## 4. Server concurrency model: one actor per room

```
 WebSocket conns ──► ws read loops ──► room.Manager ──► Room actor (goroutine)
                                          │                │  owns ALL room state
                                          │                │  processes one command at a time
 timers (detection timeout) ──────────────┴──► same channel┘
 Room actor ──► conn.Send (non-blocking, per-connection write goroutine)
```

- Each room is an **actor**: a single goroutine that reads commands from a
  channel and processes them one at a time. **Nothing outside the room's
  goroutine reads or writes room state.**
- Inbound messages, disconnects and **timer expirations** all become commands
  on that channel. Timers never touch state directly: they post a command, and
  the actor checks whether it is still relevant (for example, by checking
  `attemptId`).
- Sending is non-blocking. Each connection has its own write goroutine and
  buffered queue (see #4).
- The `room.Manager` maps room codes to rooms and handles create and join
  routing. Its own map is protected separately and never holds room state.
- This makes concurrent joins race-free by construction. Of ten simultaneous
  joins to a room with one free slot, exactly one succeeds.

---

## 5. Phases

- `phase` is a **string enum** in `RoomState`.
- Milestone 1 defines only two phases: `lobby` → `seating`.
- Milestone 2 adds more phases (for example `role_reveal`, `passive_abilities`,
  `discussion`, `nominations`, `voting`, `swapping`), each with its own screen.
- **All transitions are validated in one place on the server.** A transition
  table plus a single `transitionTo(phase)` method on the room is the only code
  allowed to change `phase` (#6). It validates the move, runs the new phase's
  enter hook, bumps `version` and broadcasts.
- Every client message has a set of phases in which it is valid. In any other
  phase it is rejected with `invalid_phase`.
- **Clients MUST decode unknown phase values without crashing.** An unknown
  phase renders a neutral placeholder screen ("Waiting for the game…"). This
  lets an older app sit in a room run by a newer server without crashing.

### Extending the model (Milestone 2+)

New features fit in without changing the envelope:

1. Add the phase string(s) to the server's transition table, plus an enter
   hook that initialises any per-phase state.
2. Add optional per-phase sections to `RoomState`, as `seating` was added (for
   example `round`, `timer`, `nominations`). Older clients ignore unknown
   fields.
3. Add new message types. Older clients ignore unknown server message types,
   and the server rejects unknown client types with `invalid_message`.
4. Private information (such as a player's role, or teammate names for
   insurgents) **MUST NOT** go in the broadcast `RoomState`, because every
   player receives it. Use a per-recipient message instead (for example a
   future `your_role`) or a per-recipient section built when the snapshot is
   sent.
5. Bump `protocolVersion` only for **breaking** changes. Additive changes keep
   version 1.

### Adding a new phase

The state machine lives in `server/internal/room/phase.go`. To add a phase:

1. Add a `Phase` constant, for example `PhaseRoleReveal Phase = "role_reveal"`.
2. Add its edges to the `transitions` table. Only listed `from → to` pairs are
   allowed. `CanTransition` and `TestTransitionTable` read the table, so
   update the test's expected pairs as well.
3. If the phase has its own state, add an enter hook to `enterHooks` that
   initialises it (as `enterSeating` initialises `seating`), and add the
   matching optional section to the snapshot.
4. Change phase only by calling `r.transitionTo(phase)` from a command handler
   on the room's goroutine. It validates the move, runs the enter hook, bumps
   `version` and broadcasts. **Never assign `r.phase` directly.**
   `TestPhaseAssignedOnlyInTransitionTo` fails the build if any other
   function writes it.
5. Decide which commands are valid in the new phase, and have every other
   command reject it with `invalid_phase` (after `not_host` for host-only
   commands, see PROTOCOL.md §5).

---

## 6. Seating model

```json
"seating": {
  "order": ["host", "p1", "p2", "p3"],
  "readyPlayerIds": ["host", "p1", "p3"],
  "detection": { "status": "complete", "attemptId": 2, "windowMs": 4000, "missingPairs": 0 }
}
```

- **`order`** is an array of player IDs listed **clockwise** (as seen from
  above the table). **Each index is a seat slot**, a stable position around
  the table. **No player is pinned to an index, and the host's seat is not
  special**: the host is just one of the players. It contains every player in
  the room, including disconnected ones, who keep their seat.
- **Slots are stable across updates.** The first `order` (on `start_game`)
  assigns slots arbitrarily (join order). After that, the server keeps slots
  lined up with the previous `order`:
  - a swap exchanges exactly two entries and nobody else's index changes, the
    host included;
  - a re-detect is rotated and oriented to best match the expected order
    (§7, "Solving");
  - only Mirror moves everyone, because it deliberately flips the table.

  So on every phone, only the players who actually changed seats move on
  screen, including during live swaps in the UI.
- **Game adjacency depends only on `order`.** The neighbours of `order[i]` are
  `order[(i-1+n) % n]` (counter-clockwise neighbour) and `order[(i+1) % n]`
  (clockwise neighbour). Milestone 2 speaking order, swaps and "next player in
  direction X" all use `order` only.
- **`readyPlayerIds`** lists the players whose seating screen has appeared
  (`seating_ready`). The host's screen uses it to show a ready count (§7).

### Rotation is local to each phone

Each player can spin the circle on their own phone to line it up with how they
see the table. This rotation (`localRotation`, in degrees) is **purely local
UI state**: it is never sent to the server and never affects game logic.

A local rotation means "where **slot 0** is drawn". It is relative to the
slots, **not to any player** (not the host, and not the viewer). When a
snapshot changes `order` (re-detect, swap, mirror), the phone keeps its
`localRotation`. Slots are stable (above), so only players who changed slot
move on screen, and a player's rotation is never undone by an update. Tying
the rotation to a player would make the whole table spin on that player's
screen whenever they were swapped.

Recommended default (a UI choice for #16, not part of the protocol): when the
seating first appears, set `localRotation` once so the player's **own** seat is
drawn at the bottom (6 o'clock), like looking across the table from their
chair. For the player at index `k` of `n`, that is
`localRotation = 180 − k * 360 / n`. Don't recompute it on later updates.

### Slot-angle convention (normative)

With `n = order.length` and the phone's local rotation `R`:

```
angle(i) = R + i * 360 / n        (degrees, measured CLOCKWISE from 12 o'clock)
```

In screen coordinates (origin at top-left, y pointing **down**), with circle
centre `(cx, cy)` and drawing radius `ρ`:

```
θ = angle(i) in radians
x = cx + ρ * sin(θ)
y = cy - ρ * cos(θ)
```

Examples with `n = 4`, `R = 0`: the host (slot 0) is at the top, slot 1 on
the right, slot 2 at the bottom and slot 3 on the left. With `R = 90`, the
host moves to the right.

### Why distances fix the order only up to rotation and mirror image

Detection uses only **distances** between phones (§7). Two facts follow:

- **Rotation.** Distances don't say where the "start" of a circle is.
  `[A,B,C,D]` and `[B,C,D,A]` describe the same table. This is harmless:
  adjacency is identical, and the server rotates the result to line up with
  the previous slots.
- **Mirror image.** Reflecting every position across a line changes no
  distance at all, so a distance-only solver can't tell `[A,B,C,D]` (clockwise)
  from `[A,D,C,B]`. The neighbours are the same, but "clockwise" and
  "counter-clockwise" swap. That matters from Milestone 2 onward (speaking
  order), so the host gets a **Mirror** control (`mirror_seating`, #9/#18). It
  reverses the direction while keeping slot 0 (the host) fixed. Fixing a mirrored circle
  with swaps would take about n/2 drags; Mirror does it in one tap.

Direction data (azimuth) could in principle resolve the mirror, but it is
unreliable with phones lying flat and needs camera assistance on recent
iPhones, so M1 doesn't use it.

---

## 7. UWB detection approach

### Pairing and token relay

- NearbyInteraction ranges **pairwise**. Each phone creates **one `NISession`
  per peer**, and each session has its own `NIDiscoveryToken`.
- Tokens are exchanged **through the server** over the existing WebSocket
  (`ni_token`). There is no MultipeerConnectivity and no Bluetooth discovery:
  the server already knows every player and can address each token to exactly
  one recipient. A sends B the token of *A's session dedicated to B*. The
  server forwards it only to B, tagged `fromPlayerId: A`.
- Tokens are opaque to the server: base64 of the
  `NSKeyedArchiver`-serialised `NIDiscoveryToken`, capped at 4 KB.

### Measuring

- Each attempt has a fixed **window** (`windowMs`, in the snapshot). Each phone
  samples `NINearbyObject.distance` per peer during the window and reports the
  **median** per peer, together with the sample count (`ranging_report`). The
  median absorbs the occasional multipath outlier.
- A pair needs only **one** direction to be usable. If A measured B but B's
  report is missing (slow, crashed, timed out), A→B alone is enough.
- A device without UWB, or whose user denied Nearby Interaction permission,
  reports `supported: false`. NearbyInteraction needs a running session on
  **both** ends, so on real hardware nobody can measure that device either.
  All of its pairs are missing, its seat is a guess, and the host fixes it by
  dragging (`swap_seats`). Simulated backends and bots know the true geometry
  and *do* report distances to unsupported players. That is a simulation
  shortcut (#10 relies on it), not real-device behaviour.

### Concurrent session limit (open question, #28)

> **Status: unresolved. It must be measured on physical iPhones (#28) before
> any issue designs around it.** Until #28 closes, treat everything below as
> provisional.

Each phone needs one `NISession` per other player, so a full table
(`MAX_PLAYERS` up to 16) needs up to **15 concurrent sessions per phone**.
A pair produces distances only while **both** phones run that pair's session.

**Apple publishes no limit.** The `NIError.Code.activeSessionsLimitExceeded`
docs say only that the maximum "may vary across device type and platform".
The only measured numbers are third-party reports from 2021 (Apple Developer
Forums thread 692392):

| Device | iOS | Concurrent sessions per phone |
|---|---|---|
| iPhone 11 | — | 2 |
| iPhone 12 / 12 mini / 12 Pro | 14.8–15.0 | 3 (a 4th failed) |

**What the code does today (#15): no batching.**
- `NearbyInteractionRangingService` runs every peer's session as soon as its
  token arrives, for the whole window.
- If a phone exceeds its real limit, the extra sessions are invalidated with
  `activeSessionsLimitExceeded`. Those peers get no measurement, while every
  other peer is still measured.
- The server handles the gaps like any missing pair: one direction is enough,
  otherwise the pair is imputed (see "Solving" below).

So rooms larger than the real limit allows will detect seats from partial
data until #28 decides what to do.

**Questions #28 answers:**
1. What is the real limit on current iPhones? If it's ≥ 15, a full table
   works as-is.
2. If it's lower, would **batching** work? Under batching, every phone follows
   the same schedule, running a few sessions per time slot and pausing the
   rest. That needs answers to two more questions:
   - Do **paused** sessions count against the limit? If they do, batching
     can't work.
   - How quickly does a resumed session produce distances? That sets the
     minimum slot length.

A batching design (`RangingSchedule`: a round robin over the sorted roster,
grouped into slots of ≤ k sessions) was prototyped during #15 and removed
before merge. It's in the history of PR #25 (commit fe6b5a3) if #28 calls for
it.

**Deferred until #28 reports.** These are needed only if batching is. Do
**not** add them to #8, #17 or any other issue until #28 decides batching is
needed:
- **A "begin sampling" broadcast.** Phones currently start measuring when their
  tokens arrive, which can differ by hundreds of milliseconds, so their slots
  wouldn't line up. A server broadcast once all tokens are relayed would align
  them.
- **A window that scales with the slot count.** With batching, each pair gets
  only `windowMs ÷ slots`, so the fixed 2 s default thins out quickly (≈ 0.67 s
  per pair at 10 players). The window and the timeout would need to grow as
  `slots × slotMs`, with the server owning `k` and `slotMs`.
- **A participant list frozen at attempt start.** The schedule is derived from
  the roster, so every phone must pass the identical list to
  `prepare(peers:)`.

If #28 finds that current iPhones can run a full table's sessions at once,
batching is unnecessary and none of the above are needed.

### Solving (server)

1. **Symmetrise.** For each unordered pair {A, B}, take the mean of A→B and
   B→A if both exist, otherwise the one that exists. A pair with neither is a
   **missing pair** and is imputed as a large distance.
2. **Order.** Players around a table are in convex position. For points in
   convex position, the shortest closed tour through every point is exactly
   the order around the hull. With n ≤ 16 (the `MAX_PLAYERS` cap) the server solves this exactly
   (Held-Karp). Full specification: #7.
3. **Line up with the slots.** Indices are seat slots, and no player (the
   host included) is special. Of every rotation and both directions of the
   cycle, the server picks the one that best matches the **expected** order,
   so a re-detect that finds the expected seating doesn't move anyone on
   screen. The expected order is the previous `order` for a plain re-detect.
   When the server knows two players swapped seats (#9's `swap_seats`, or
   Milestone 2 swaps if the leader enters them), it is the previous order with
   that swap applied (`seating.Swap`). The result is then exactly the expected
   order, with only the two swapped players changing slot, and
   `MatchesPrevious` reports whether detection agrees. Matching the pre-swap
   order instead is ambiguous at 3–6 players: a swap can look like the mirror
   image of a different swap (or, at 4 players, of no swap at all). From 7
   players up it isn't. From 5 players up, every single swap changes the
   cycle, so detection can confirm the swap happened. Unknown swaps
   (players moving freely) are #44.

### Attempt lifecycle (server, #8)

- Entering `seating` creates `detection = {status: "pending", attemptId: 0}`
  and an empty `readyPlayerIds`.
- Each client sends `seating_ready` when its seating screen first appears.
  The server adds the player to `readyPlayerIds` and broadcasts. **Nothing
  starts automatically and there is no timer.** The host's screen shows how
  many connected players are ready (for example "4/5 ready").
- **The host starts every attempt**, the first and every re-detect, with a
  single **Detect seats** button (`start_detection`). It is allowed whenever no
  attempt is `detecting`, even if not everyone is ready, so one stuck phone
  can't block the game. Any player not yet on the seating screen simply
  contributes no data.
- An attempt ends **early** once every expected reporter has reported, or on
  `DETECTION_TIMEOUT_MS`. It then becomes `complete` (new `order`, plus
  `missingPairs`) or `failed` (`failureReason`, `order` unchanged).
- **Drops during an attempt** (PROTOCOL.md §8): a player who leaves or drops
  is removed from the expected reporters right away, which may complete the
  attempt. The game is then paused (§9), so the server rejects further
  tokens and reports until everyone is back, and the attempt finishes on its
  timeout with what it has. A player who resumes mid-attempt may report
  again, but doesn't rejoin the expected set.
- The attempt logic lives in `server/internal/room/detection.go`, separate from
  seating, so Milestone 2's swap phase can reuse it. Its timeout fires into
  the room actor through the same injectable timer as the reconnect grace
  period.
- Each attempt has a fresh `attemptId`. Any token or report tagged with an
  older attempt is rejected with `stale_attempt`, so slow phones can't mix data
  from different attempts.

### Server configuration (defaults)

| Variable | Default | Meaning |
|---|---|---|
| `MIN_PLAYERS` | `2` | Connected players required for `start_game`. |
| `MAX_PLAYERS` | `10` | Room capacity. At most 16, the largest the exact seating solver handles quickly. |
| `DETECTION_WINDOW_MS` | `2000` | Sampling window sent to clients as `windowMs`. |
| `DETECTION_TIMEOUT_MS` | `5000` | Hard deadline for an attempt, measured from its start. MUST exceed `windowMs` plus time for the token exchange. |
| `RECONNECT_GRACE_MS` | `120000` | How long a dropped player keeps their lobby seat, and how long a room with nobody connected survives (§9). |

These are starting values, to be tuned during the physical-device playtest
(#19). Clients MUST read `windowMs`, `minPlayers` and `maxPlayers` from the
snapshot rather than hard-coding them.

---

## 8. Simulated geometry rule (normative)

The iOS Simulator and CI have no UWB, so two components fake distances: the iOS
`SimulatedRangingService` (#15) and the Go bot CLI (`internal/simgeo`, #10).
Both MUST implement exactly this rule, so that a room mixing simulated phones
and bots produces one consistent geometry.

Inputs: the full set of player IDs in the room (including the local player),
a radius `r = 0.8` m, and a noise standard deviation `σ` (default `0.05` m).

1. **Sort** all player IDs in ascending order by **byte-wise comparison of
   their UTF-8 encodings**. Server IDs are lowercase ASCII UUIDv4 strings, so
   Go's `sort.Strings` and Swift's `sorted()` agree.
2. The player at sorted index `k` (0-based) of `n` sits at angle
   `φ_k = k * 360 / n` degrees, measured clockwise from 12 o'clock, on a circle
   of radius `r`. That is, position `(x, y) = (r·sin φ_k, r·cos φ_k)` in metres
   with y pointing toward 12 o'clock.
3. The **true distance** between sorted indices `i` and `j` is the Euclidean
   distance, which equals the chord length:
   `d(i, j) = 2 · r · sin(π · |i − j| / n)`.
4. Each **sample** is `max(0, d(i, j) + N(0, σ²))`: independent Gaussian noise
   per sample and per direction (A→B and B→A are noised separately).
5. A reported `distanceMeters` is the **median** of that reporter's samples for
   the peer. The iOS simulated backend takes about 10 samples per window. Bots
   MAY report a single sample (`sampleCount: 1`).
6. Implementations take a seed and MUST be deterministic for a given seed.
   Go and Swift are **not** required to produce identical random streams. Only
   the geometry and the noise distribution must match.

Worked examples with `σ = 0`, `r = 0.8`:

| n | \|i−j\| = 1 | \|i−j\| = 2 | \|i−j\| = 3 |
|---|---|---|---|
| 4 | 1.1314 m | 1.6000 m | — |
| 5 | 0.9405 m | 1.5217 m | — |
| 6 | 0.8000 m | 1.3856 m | 1.6000 m |

**Expected detection result:** `seating.order` equals the sorted-ID order up
to rotation and mirror image (the `EquivalentCycles` relation from #7).

A sample clamped to `0` will be dropped by the server's `(0, 20]` filter. With
`r = 0.8` and `σ = 0.05` this never happens in practice.

---

## 9. Disconnects and leaving (Milestone 1)

A **deliberate leave** (`leave_room`) and a **dropped socket** are different
(PROTOCOL.md §7.3). Phones drop their socket all the time: iOS closes it
within seconds of the app being backgrounded, for example while the host
switches to Messages to send the room code. So a drop keeps the player's
seat, and they come back with `resume_session` and their `sessionToken`
(§7.11).

| Situation | Lobby | Seating (and later) |
|---|---|---|
| Player sends `leave_room` | Removed from `players` (host passes to the earliest-joined remaining player), snapshot broadcast. Session revoked. | Stays in `players`/`seating.order` with `connected: false`, still host if host. **Game paused.** Session revoked, so the pause lasts until the room is destroyed. |
| Player's socket drops | Stays with `connected: false` (still host if host) for the grace period (`RECONNECT_GRACE_MS`, default 2 min). Then removed as for `leave_room`. | Stays with `connected: false`. **Game paused** until they resume. No time limit while the room exists. |
| Player resumes (`resume_session`) | Back to `connected: true` with the same `playerId`, snapshot broadcast. | Same; the pause ends once everyone is back. |
| Nobody connected | Room destroyed once every pending grace period has ended (immediately if none is pending). | Same. |
| Host starts the game | Disconnected lobby players are removed first. | — |
| Server shuts down | `room_closed{reason:"server_shutdown"}`, then sockets close. | Same. |

**Paused game.** Once the game has started, the game is paused whenever any
player is `connected: false`. Every device shows a waiting screen, derived
from the snapshot (there is no `paused` field), and the server rejects all
in-game commands with `invalid_phase` (`Room.paused()` in
`server/internal/room`). A returning player (`resume_session`) clears it. New
in-game commands must check `paused()` first.

**Grace timers** run inside the room actor: the timer only sends a command
into the room's channel, carrying a generation number so a stale timer (the
player already resumed or dropped again) does nothing. The timer is
injectable, so tests never sleep.

A player marked `connected: false` is not an expected detection reporter and
can't receive tokens. Other phones can't measure them either, since their app
isn't running.

Backgrounding: iOS suspends NearbyInteraction and the socket when the app goes
to the background. A backgrounded phone contributes no detection data, and its
dropped socket is treated as above. The client reconnects and resumes when it
returns to the foreground (#41). The policy for backgrounding during a game
(penalties, exploits) is a Milestone 3 decision.

---

## 10. Testing strategy

- **Shared fixtures are the contract test.** `protocol/fixtures/` holds one
  JSON file per message and per `room_state` variant. The Go tests (#4) and
  the Swift tests (#11) each decode **every** fixture into their typed models,
  re-encode it, and compare semantically. A fixture with no matching type
  fails the build. A spec change therefore breaks both sides until both are
  updated, and the two implementations can't drift apart. See
  [`protocol/README.md`](../protocol/README.md).
- **Hardware is abstracted.** All UWB access sits behind the iOS
  `RangingService` protocol, with a NearbyInteraction backend and a simulated
  backend (#15). `NISession` sits behind a small protocol so the
  NearbyInteraction logic can be unit-tested with fakes. Server timers use an
  injectable clock, so tests have no sleeps.
- **Bots fill rooms.** `go run ./cmd/bots` (#10) joins N fake players that send
  tokens and simulated reports using the §8 rule. One developer with one
  simulator can then run a full lobby → seating → detection flow. The
  server's end-to-end tests use the same `internal/bot` package.
- **Pure logic is unit-tested in isolation:** the seating solver (#7),
  rotation and drag hit-testing maths (#16/#18), and median aggregation (#15).
- **Physical devices** are needed only for final UWB verification and tuning
  (#19).

---

## 11. Known Milestone 1 limitations

- **Resume only within a server's lifetime.** A dropped player resumes with
  their `sessionToken` (§9), but sessions live in memory only: a server
  restart, or a killed app (the client keeps the token in memory), loses them.
- **No host migration once the game has started.** In the lobby the host passes
  to the next player in join order. After `start_game` the host never changes.
- **A deliberate `leave_room` pauses a started game indefinitely.** The leaver's
  session is revoked, so the game can't continue (§9). A *dropped* socket
  pauses only until the player resumes.
- **No saved state for leavers.** A player who leaves (or whose lobby grace
  period runs out) may join again only in the lobby, as a new player.
- **No kicking**, no spectators, no rejoining after the game starts
  (`game_in_progress`).
- **No server-side rate limiting.**
- **Distance-only detection.** Mirror ambiguity must be resolved by the host.
- **No persistence.** All state lives in memory and is lost on restart.
- **Unknown concurrent-session limit.** How many players can range at once on
  real iPhones is unmeasured (§7, #28). Rooms larger than the limit allows
  detect seats from partial data until #28 resolves it. By the old reports,
  that could start at 4–5 players.
