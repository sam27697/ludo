# The headless four-client simulator

`packages/ludo_server/tool/simulator.dart` drives four independent WebSocket
clients through a complete Ludo game against a real, separately running
server process, over the wire protocol of `docs/PROTOCOL.md`, and exits `0`
only if every selected scenario reached the state the protocol says it must.

It speaks the wire directly. Nothing in `tool/sim/` imports
`test/support/wire_harness.dart` or anything else under `test/`, and nothing
in it decides legality, rolls a die, or advances a turn -- exactly the
restriction `docs/PROTOCOL.md` section 10 puts on a real client. It works
unchanged against a local `ws://127.0.0.1:<port>` and against a remote
`wss://` host, because it is the same client either way.

## Running it

```
export PATH=/path/to/dart-sdk/bin:$PATH
cd packages/ludo_server
PORT=8123 dart run bin/server.dart &
dart run tool/simulator.dart --target ws://127.0.0.1:8123 --scenario all
```

Flags:

| Flag | Default | Meaning |
|---|---|---|
| `--target` | required | Base WebSocket URL of a running server, `ws://` or `wss://`. Nothing is appended to it. |
| `--scenario` | `all` | `all`, `full-game`, `reconnect`, `double-drop`, or `rematch`. `rematch` is valid but never runs as part of `all`; select it on its own. |
| `--timeout-seconds` | 180 | Bounds the whole run, not one frame. |
| `--players` | 4 | Seats to play with, 2 to 4. |
| `--fetch-record` | off | After each scenario's game ends, also fetch and check the stored verification record. See "The verify_url and record checks" below. |
| `--client-build` | none | `N`, 1 to 9 decimal digits. Sends `ludo-client-build: N` (PROTOCOL.md section 27) on every socket the run opens, reconnects and rematch included. Without it no header is sent. A server with `MIN_CLIENT_BUILD` set, production since 2026-11-17, answers a socket without a build, or with one below the minimum, `UPDATE_REQUIRED`, so a run against it needs `--client-build` at or above the minimum. `tool/record_real_games.dart` takes the same flag. |

Exit code `0` means every selected scenario passed. Any other exit code means
at least one failed; nothing else signals the verdict. Output is one line per
scenario -- `PASS <name> <detail>` or `FAIL <name> <reason>` -- followed by
`simulator: N passed, M failed`.

## What each scenario proves

### `full-game`

Client A creates a room for `--players` seats and gets back the room code and
the chain commitment. Clients B, C and D join by that code, exactly the way a
friend with a shared link would. The host sets its own client seed (exercising
the `origin: "player"` path of `docs/PROTOCOL.md` section 11.2); the rest are
left for the server to assign at `start_game` (`origin: "server"`). A starts
the game, and all four play to a natural winner: every seat always sends a
legal move chosen from the `legal` list the server itself sent in that turn's
`rolled` frame, never one the simulator decided was legal on its own. Passes
only if the game ends in a `game_over` frame every one of the four sockets
received, naming the same winner, and every `rolled` frame observed along the
way satisfies the fairness assertion below.

### `reconnect`

The same game, but partway through -- after at least one roll has already
been played and verified -- one non-host client's socket is closed hard (the
raw connection, never a `leave_room` message). That client reconnects with a
fresh socket, sends `resume` with its stored `code` and `seat_token`
(`docs/PROTOCOL.md` section 8), receives the full room snapshot, and the
snapshot names the same seat as connected. The game then continues to a
winner with that seat back in play. Fails, rather than passing vacuously, if
the game reaches `game_over` before the reconnect trigger ever fires.

### `double-drop`

The same game, but two non-host clients drop at the same moment: both sockets
are closed before either reconnect begins, and both reconnects are then
raced concurrently, not run one after the other. Requires at least three
players (host plus two others to drop); with fewer it fails cleanly naming
the shortfall rather than dropping the same seat twice. Otherwise identical
in what it proves to `reconnect`.

### `rematch`

Not part of `all`, and not selectable alongside another scenario on the same
invocation: `--scenario rematch` runs it alone. Plays a full game to a
natural winner, sends `rematch` from every seat in ascending order so
`docs/PROTOCOL.md` section 16.4's "everyone accepted" auto-start fires with
no further `start_game`, plays a second full game to a natural winner in the
same room, and fails unless the two games used distinct `game_id` and
`chain_commit` values. Behind `--fetch-record`, also fetches and checks both
games' stored records, exactly as `full-game` does for its one game; off by
default for the same local-server-vs-production-host reason given below.

## The fairness assertion

For every `rolled` frame observed on the driving socket in every scenario,
`tool/sim/fairness.dart` checks, using `package:fair_dice`'s own
`verifyReveal` and `drawDie` -- never a reimplementation of either:

1. the frame carries an integer `k` that is exactly one more than the
   previous verified `k` (`docs/PROTOCOL.md` section 12.1);
2. the frame carries a `reveal` that is 64 lowercase hex characters and
   satisfies `SHA-256(reveal) == ` the previous roll's `reveal`, or
   `chain_commit` for the first roll (`docs/FAIRNESS.md` section 2.1);
3. the frame's `value` equals `drawDie(reveal, game_id, client_seeds, k, 0)`
   computed from that same reveal, the `game_id` and the frozen
   `client_seeds` string the server itself published in `game_started`
   (`docs/FAIRNESS.md` section 2.3, `docs/PROTOCOL.md` section 11.2's "Ludo
   always uses die index `d = 0`").

A game that reaches a winner but whose rolls do not verify is a `FAIL`. The
reason line names the exact `k` that broke and which of the three checks
failed -- for example the reported `value`, the reveal that did not chain, or
the `k` that skipped -- so a failure is reproducible without re-running
anything with logging turned up.

`chain_commit` is also checked for stability: every `room` snapshot the
simulator receives for a room, including a `resume` reply after a reconnect,
must carry the same `chain_commit` the room started with. `docs/PROTOCOL.md`
section 11.2 forbids it changing for a given `chain_index`, and a change
would be a forged roll.

## The verify_url and record checks

Order 217. `docs/VERIFY.md` sections 1.1, 3 and 4 and the `game_over` row of
`docs/PROTOCOL.md` say a finished game hands every player a `verify_url` and
the server stores a record of the game at `<verify_url>.json`. Two checks
cover that.

### Always on, every scenario that reaches `game_over`

For every scenario the simulator checks, on the `game_over` frame each
socket in the room receives:

1. `verify_url` is present and a string.
2. It ends with `/v/<game_id>`, where `<game_id>` is the `game_id` this
   game's `game_started` carried.
3. Every socket in the room receives the same `verify_url` as the driving
   observer.

Any of the three failing is a scenario `FAIL`, folded into that scenario's
usual reason line the same way a fairness breach or an unexpected frame is
-- there is no separate flag for this and no way to turn it off. A run
without `--fetch-record` still exercises it on every game that reaches
`game_over`; the only thing `--fetch-record` adds is fetching the record
itself.

### `--fetch-record`

Off by default: a locally started server hands out `verify_url` values built
from the default production base (`docs/VERIFY.md` section 8,
`https://provefair.app/v/`), and fetching those from a local run would check
the wrong machine, not this one. Point a local server's own
`LUDO_VERIFY_BASE_URL` at itself (for example
`http://127.0.0.1:<port>/v/`) before turning this on against it.

With the flag, after each scenario's game ends, the simulator fetches, with
`dart:io`'s `HttpClient`:

- `GET <verify_url>.json`: status `200`, `content-type` starting with
  `application/json`, a body that parses to a JSON object whose key set is
  exactly the ten keys of `docs/VERIFY.md` section 1.1 (`format`, `game_id`,
  `chain_commit`, `chain_index`, `chain_length`, `client_seeds`, `seeds`,
  `rolls`, `winner`, `finished_at`). `format` must be `1`; `game_id`,
  `chain_commit` and `client_seeds` must equal what the simulator itself saw
  on the wire for this game; `winner` must equal `game_over`'s winner.
  `rolls` must have one entry per `rolled` frame the simulator verified, in
  the same order, each entry's `k`, `seat`, `reveal` and `die` equal to that
  frame's `k`, `seat`, `reveal` and `value`. The first mismatch is the `FAIL`
  line, naming the `k` and both values.
  Under ruleset 2026-11 the key set is those ten plus `ruleset`, `releases`, `placings` and `retired`; under 2026-12 it also has `declined`, `lapsed` and `grants` (`docs/VERIFY.md` section 1.1), and the record's `ruleset` must equal the `rules.ruleset` of the room frame the run saw (absent means 2026-10).
- `GET <verify_url>` (the HTML page): status `200`, `content-type` starting
  with `text/html`.

A scenario that fetched and matched the record says so in its success line,
for example:

```
PASS full-game winner=seat 2, 286 rolls verified against chain_commit=4b871c47..., 4/4 clients confirmed game_over, record fetched and matched 286 rolls
```

so a run log shows whether the record was checked at all, not just whether
the scenario otherwise passed.

## Reading a failure line

Every `FAIL` line says what was expected, what happened, and (where the
protocol pins an order) the scenario or `k` needed to see it again:

- `expected a "<type>" frame (<step>) but got "<other type>": <payload>` --
  the server sent something other than what that step of the handshake or
  turn loop requires. If the unexpected frame was itself an `error`, its
  code and message are folded into the line instead of the raw payload.
- `server refused the client build (UPDATE_REQUIRED, min_build <n>): pass
  --client-build N ...` -- the server runs with `MIN_CLIENT_BUILD` and the
  first socket sent no build or one below `<n>`; see `--client-build` above.
  The same sentence ends `(UPDATE_REQUIRED, close code 4005): pass
  --client-build N` when the socket closed with code 4005 and no refusal frame
  was read. The first socket of a run waits up to one second for the server's
  first words before it writes: a write that crosses a refusal on the wire
  can end the connection with close code 1002 and the frame undelivered.
- `k=<n>: ...` -- a fairness check failed at roll number `n`; see above for
  the three things that check.
- `game_over.verify_url="<url>" does not end with "/v/<game_id>" ...` --
  the always-on `verify_url` shape check failed; see "The verify_url and
  record checks" above.
- `[<socket-label>] received game_over with verify_url="<url>" but the
  driving observer saw verify_url="<other url>" for the same game` -- two
  sockets in the same room got different `verify_url` values on their own
  `game_over` frame.
- `k=<n>: the record at <url> has <field>=<value>, the wire had <field>=
  <other value>` (`--fetch-record` only) -- the stored record disagrees
  with what the simulator itself verified on the wire for roll `n`; see
  "The verify_url and record checks" above.
- `<socket-label> expected another frame within <duration> and none
  arrived` -- a frame that step needed never showed up. The label names
  which socket (`host`, `guest-2`, `seat-1-reconnect-1`, ...) stalled.
- `the game reached game_over ... before the reconnect trigger ever fired`
  / `... before the double-drop trigger ever fired` -- the drop this
  scenario exists to test never happened, because the game finished first.
  This is a `FAIL`, not a vacuous pass: a reconnect scenario that never
  reconnected proved nothing.
- `did not finish within the overall --timeout-seconds N budget` -- the
  whole run, not one frame, exceeded its budget; raise `--timeout-seconds`
  or investigate why a game is taking this long.

## Notes for whoever runs this next

- Room creation is rate-limited to 5 per hour per IP
  (`docs/PROTOCOL.md` section 7), and every scenario creates exactly one
  room. A single `--scenario all` run uses 3 of that budget. Running the
  simulator repeatedly against the same server from the same machine within
  an hour will eventually hit `RATE_LIMITED` on `create_room` -- that is the
  server's rate limit doing its job, not a simulator defect.
- The simulator paces its own sends: a socket that is about to send twice
  within 50ms of its own previous send waits out the difference first. This
  exists because `docs/RULES.md` rule 10 grants an extra roll on a capture
  with no cap on how many can chain, and an automated player with no human
  reaction time between them can otherwise trip the connection's own
  `docs/PROTOCOL.md` section 7 limit of 30 messages per second -- a real
  client never approaches that ceiling. It only ever delays a socket that is
  genuinely sending back-to-back; an ordinary turn, with a real round trip
  to wait out in between, never notices it.
- A full four-player game with every seat always taking the first legal move
  the server offers is not a fast or a smart game -- it commonly runs to
  several hundred rolls. That is a property of the simulator's move
  selection, not of the protocol or the engine, and it is why the default
  `--timeout-seconds` is 180 rather than something tighter.

## Re-recording the real-game fixture

`packages/ludo_client/integration_test/fixtures/real_games.json` holds complete
games played over the wire against a real server process, so the
client's end cards and captures can be built from frames a server produced
rather than frames typed by hand. `packages/ludo_server/tool/record_real_games.dart`
writes it; the file is never edited by hand.

Start a server on a free port (`ss -ltn` first), with the verify URL base the
deployed host uses, a throwaway verify directory and the commit as version:

```
export PATH=/path/to/dart-sdk/bin:$PATH
cd packages/ludo_server
PORT=8096 LUDO_VERIFY_BASE_URL=https://ludo.provefair.app/v/ \
  LUDO_VERIFY_DIR=$(mktemp -d /tmp/ludo-verify.XXXXXX) \
  LUDO_VERSION=$(git rev-parse --short HEAD) dart run bin/server.dart &
dart run tool/record_real_games.dart --target ws://127.0.0.1:8096/ws
```

`LUDO_VERIFY_BASE_URL` must end in `/v/`; a value without the path is the right
host with the wrong `verify_url` shape. Stop the server by its PID afterwards.
The tool reads the stored record from the local server, never from the host
named in `verify_url`.

| Flag | Default | Meaning |
|---|---|---|
| `--target` | required | `ws://` or `wss://` URL of the running server. |
| `--choice-seed` | 1 | Seed of the move choices. The faces are the server's, so the same seed against a fresh server gives a different game. |
| `--max-games` | 5 | Give up after this many games: exit 2 and a line naming what is not covered, nothing written. More than 5 is refused with exit 64. |
| `--players` | 2 | Seats in the room: 2, 3 or 4. Three or four play each game with one socket per seat, the others joining by code in turn onto seats `[0, 1, 2]` or `[0, 1, 2, 3]`, and keep one game instead of the four-game cover: the shortest (fewest frames in seat 0's view) complete game with at least one capture, named `three_seats_N` or `four_seats_N`. Every seat's view is recorded and compared with seat 0's, push for push. |
| `--host-name`, `--guest-name` | `Priya`, `Karim` | Display names of seat 0 and seat 2, two players only. |
| `--names` | `Priya,Karim,Lina,Tariq` | Display names by seat, three or four players only, as many as players. |
| `--host-seed` | yes | `no` leaves the host's seed to the server as well. An app that replays such a game as any seat holds the seed its own fairness check expects (`docs/FAIRNESS.md` section 2.5), which a capture of a `fair` end card needs. |
| `--append-to` | none | Read this fixture and write it to `--out` with the newly kept game(s) after its existing ones. The top-level fields and the bytes of every existing game stay as they were (the line that closes the last old game gains a comma). Each added game carries `"recorded": {"server_version", "recorded_at", "choice_seed"}` for this run. A name already in the file is counted on from, so `four_seats_2` follows `four_seats_1`. |
| `--out` | the fixture path | Where to write. Use a path under `/tmp` for a trial run. |
| `--timeout-seconds` | 3000 | Bound on the whole run. |

Every game is played in a new room on new sockets, one per seat: the host
creates it, the others join by code, the host sets a seed and starts the game.
There is no rematch, so each kept game's views begin at the socket's first
frame, as a fresh client's would, and every socket is closed once seat 0's
`game_log` is fetched. `create_room` allows five per hour per address (`docs/PROTOCOL.md`
section 7; the sixth answers `RATE_LIMITED`), so a run plays at most five games.
If five games do not cover everything the tool exits `2` and names what is
missing; run it again against a fresh server process, which starts with a clean
limiter. Do not vary the address or work around the limiter.

With two players it keeps at most four games: the ones that together cover a win for each seat,
a capture by each seat on a non-entry square, a `three_sixes` and a
`no_legal_move` pass, and a roll that leaves a dead face in a queue of two or
more, fewest games first and shortest first. It stops as soon as all are
covered. It exits `1` on any protocol error or disagreement (the two seats saw
different pushes, the `game_log` differs from what seat 0 received, the stored
record's roll or six counts differ from the frames) and says which game and seed.

To add a real four-player game to the existing fixture (a fresh server process,
since this takes one of the five rooms), then regenerate the wrapper:

```
dart run tool/record_real_games.dart --target ws://127.0.0.1:8096/ws \
  --players 4 \
  --append-to ../ludo_client/integration_test/fixtures/real_games.json \
  --out ../ludo_client/integration_test/fixtures/real_games.json
dart run tool/wrap_real_games_fixture.dart
```
