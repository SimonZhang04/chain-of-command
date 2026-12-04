# protocol/

The wire contract shared by the Go server and the iOS app.

- [`PROTOCOL.md`](PROTOCOL.md) is the normative specification of protocol version 1.
- [`fixtures/`](fixtures/) holds canonical example messages that **both** test suites decode.
- The background and reasoning are in [`docs/architecture.md`](../docs/architecture.md).

## Fixture naming

```
<direction>.<type>[.<variant>].json
```

- `direction` is `client` (client → server) or `server` (server → client).
- `type` is the envelope `type`, exactly as it appears on the wire (`snake_case`,
  so it may contain underscores but never dots).
- `variant` is optional and distinguishes several examples of one type, for
  example `server.room_state.seating_failed.json` or
  `client.ranging_report.unsupported.json`.

A test can therefore derive the expected type from the filename: everything
between the first dot and the second dot (or `.json`).

Every file is a complete envelope (`type`, optional `requestId`, `payload`),
pretty-printed with 2-space indentation.

## How the test suites use the fixtures

Both suites MUST do the following for **every** `*.json` file in `fixtures/`:

1. **Enumerate** the directory and don't keep a hard-coded list. A new fixture
   is picked up automatically.
2. **Decode** the file as the type implied by its filename:
   - Go (`server/internal/protocol`, #4): decode into the typed message for
     `type`.
   - Swift (`ios/ChainCore` tests, #11): `client.*` → `ClientMessage` and
     `server.*` → `ServerMessage`. The result MUST NOT be the `.unknown` case.

   If no typed model exists for the type, the test **fails**. Adding a message
   to the spec without implementing it breaks both builds.
3. **Re-encode** the decoded value and compare it **semantically** with the
   original file. Parse both as generic JSON (`map[string]any` /
   `JSONSerialization`) and compare. Key order and whitespace don't matter.
   Numbers compare by value, so `0` equals `0.0`.
   - **Exact match** is required for every fixture except the forward-compat
     ones below.
   - **Forward-compat fixtures**, whose filename variant starts with
     `unknown_` (currently only `server.room_state.unknown_phase.json`),
     deliberately contain fields that no v1 model knows about. Re-encoding
     drops them, so compare them as a **subset**: every key/value in the
     re-encoded output MUST equal the fixture's value at the same path. The
     fixture may have extra keys.
4. Extra assertions that belong with specific fixtures:
   - `server.room_state.unknown_phase.json` decodes with `phase` preserved as
     the raw string `"role_reveal"` (Swift: `.unknown("role_reveal")`), and
     its unknown fields (`roundNumber`, `timer`, `players[0].avatarColor`)
     don't cause errors.

How each suite locates the directory:

- **Go:** a path relative to the test file, for example
  `filepath.Join("..", "..", "..", "protocol", "fixtures")` from
  `server/internal/protocol`.
- **Swift:** also a path relative to the test file. The `ChainCore` tests
  (`ios/ChainCore/Tests/ChainCoreTests`) resolve the repository root from
  `#filePath` (`RepoPaths`) and read `protocol/fixtures` directly, so no
  bundling or app build is involved.

## Consistency of the example data

All `room_state` and `room_joined` fixtures describe one imaginary room,
`KXQT`, with the same four players:

| Username | Player ID | Sorted index (simulated geometry) |
|---|---|---|
| Alice (host) | `3f2b8c1e-9a4d-4e7b-8c21-5d6f7a8b9c0d` | 1 |
| Bob | `7a1c2d3e-4f50-4a6b-9c7d-8e9f0a1b2c3d` | 2 |
| Carol | `b4e5f6a7-b8c9-4d0e-8f1a-2b3c4d5e6f70` | 3 |
| Dave | `0c9d8e7f-6a5b-4c3d-a2b1-f0e9d8c7b6a5` | 0 |

In each fixture, `seating.order` is a permutation of `players[].id` that starts
with the host, `seating.readyPlayerIds` contains only room members with no
duplicates, exactly one player has `isHost: true`, and that player's ID equals
`hostPlayerId`.

## Changing the protocol

1. Update `PROTOCOL.md` (and `docs/architecture.md` if the design changes).
2. Add or update fixtures. Every new message type or new `room_state` shape
   needs a fixture.
3. Update the Go and Swift models together. Both fixture tests must pass
   before merging.
4. Breaking changes bump `protocolVersion`. Additive changes don't (see
   PROTOCOL.md §3).

Quick validity check: `for f in protocol/fixtures/*.json; do jq -e . "$f" >/dev/null || echo "invalid: $f"; done`
