# Protocol

Frozen 2026-08-18. **Amended 2026-08-28 for verifiable dice**; the amendment is
section 11, and every table below already carries it. This is master-written and
it is not a work order's to change. An implementation that cannot satisfy this
file reports that; it does not adjust the file.

Transport is a single WebSocket per client over TLS. Messages are JSON objects,
UTF-8, one message per frame. The stack that carries this is decided in
`docs/STACK.md` and does not change anything below.

## 1. Shape

Every message, both directions:

```json
{ "v": 1, "t": "<type>", "id": "<string>", "d": { } }
```

| Field | Meaning |
|---|---|
| `v` | protocol version, integer, currently `1`. A client sending an unknown `v` is closed with `PROTOCOL_VERSION`. |
| `t` | message type, from the tables below. Unknown type is `BAD_TYPE`. |
| `id` | client-generated message id for client to server, server-generated for server to client. Opaque, 8 to 64 characters, `[A-Za-z0-9_-]`. |
| `d` | payload object. Always present, possibly empty. |

A server reply that answers a specific client message carries `re`, the `id` it
answers. Unsolicited server pushes have no `re`.

Maximum frame size is 8192 bytes. A larger frame is not parsed: the connection
is closed with `TOO_LARGE`. This is checked before JSON parsing, on the byte
count, because the point is to not hand attacker-sized input to a parser.

## 2. Identity and the two secrets

There are exactly two secrets in this protocol and they are different things.

- **Room code.** Short, human-readable, dictatable over a phone call. It is the
  capability to *join* a room. 6 characters from the alphabet
  `ABCDEFGHJKLMNPQRSTUVWXYZ23456789` -- 32 symbols. `0`, `O`, `1` and `I` are
  all excluded. `L` is kept deliberately: with `1` gone there is nothing left
  for it to be confused with, and dropping it would leave 31 symbols.
  Generated from a CSPRNG, never sequential, never derived from a counter or a
  timestamp. That is 32^6, about 1.07e9 codes; combined with the rate limits in
  section 7 it is not enumerable.
- **Seat token.** Long, opaque, never shown to a human. It is the capability to
  *be* a particular player in a particular room. 32 bytes from a CSPRNG,
  base64url. Issued once when a seat is taken, and it is the only thing that
  reclaims that seat after a disconnect. A client stores it and does not log it.
  The server never accepts a seat claim on any other basis, and specifically not
  on an IP address, a device id or a display name.

Losing the seat token means losing the seat. That is the intended behaviour: a
seat is not reassignable by anything a third party can observe.

## 3. Room lifecycle

    LOBBY ----start----> PLAYING ----winner----> FINISHED ----> (reaped)
      |                     |                                      ^
      |                     +--- all seats gone, or nobody --------+
      |                     |    connected for 10 min              |
      +----- empty for 10 min, or 60 min total ---------------------+

- **LOBBY.** Created by the host. Accepts joins up to the configured player
  count. Only the host may start it, and only when **every configured seat is
  filled**. The host may change the player count while in LOBBY, down to no
  fewer than the seats currently occupied; doing so re-seats everyone onto the
  canonical seat set for the new count.
- **PLAYING.** No new seats. A disconnected seat stays in the game and its turns
  are played by the timer under rule 15 of `docs/RULES.md`.
- **FINISHED.** Terminal for that game. `leave_room` frees the seat, as in
  LOBBY (section 18). A `rematch` (section 16) takes the room
  back to LOBBY with a new chain; without one, the final state is served to anyone reconnecting, for
  10 minutes, then the room is reaped.
- A LOBBY is reaped 60 minutes after creation (or after the last accepted
  `rematch`, section 16.2 item 4) regardless, and after 10 minutes with no
  connected client.
- A PLAYING room is never reaped by that 60-minute total: a game being played
  is not cut short by the clock. It is reaped after 10 minutes with no
  connected client (the turn timer acting for absent seats is not a
  connection; a reconnect restarts the 10 minutes).
- A FINISHED room is reaped 10 minutes after the game ended (above).
- Any room that is not a LOBBY is reaped 6 hours after creation (or the last
  accepted `rematch`) regardless, so no room lives for ever. A four-seat
  game with two absent seats plays about five hours of timer turns, which is
  why the bound is not lower.
- A reaped room's code is not reissued for 24 hours.

## 4. Client to server

| `t` | `d` | Notes |
|---|---|---|
| `create_room` | `{ "name": string, "players": 2\|3\|4, "rules": RulesConfig? }` | Answered by `room`. Caller becomes host and takes the first seat. **`rules` is optional**; absent means the defaults below, and an explicit `null` is rejected. Section 13.4. |
| `join_room` | `{ "code": string, "name": string }` | Answered by `room` or an `error`. |
| `resume` | `{ "code": string, "seat_token": string }` | Answered by `room` with the full current state. Works in LOBBY, PLAYING and FINISHED. |
| `set_seed` | `{ "client_seed": string }` | Any seated player, **LOBBY only, once per seat**, after that seat has received a `room` frame carrying `chain_commit`. 1 to 64 characters of `[A-Za-z0-9_-]`. Answered by `seat_seed`, broadcast to the room. Section 11. |
| `start_game` | `{ }` | Host only. LOBBY only. Every configured seat filled. |
| `set_players` | `{ "players": 2\|3\|4 }` | Host only. LOBBY only. Not below current occupancy. Re-seats everyone onto the canonical set for the new count and answers with `room`. |
| `roll` | `{ }` | Only the seat whose turn it is, only when the turn is awaiting a roll. |
| `move` | `{ "token": 0..3 }` | Only the seat whose turn it is, only when a roll is pending a selection. |
| `leave_room` | `{ }` | Voluntary. In LOBBY and in FINISHED it frees the seat (section 18). In PLAYING it does not: the seat remains and is played by the timer. Answered on the leaving socket by the same `player_left` (LOBBY, FINISHED) or `presence` (PLAYING) frame the rest of the room receives, with `re` set. The leaver is told what everyone else was told, not a snapshot of a room it is no longer in. |
| `ping` | `{ }` | Answered by `pong`. |
| `rematch` | `{ }` | Any seated player. FINISHED (asks for a rematch) or a rematch LOBBY (accepts it). Answered by `room`. Section 16. |
| `game_log` | `{ }` | Any seated player, PLAYING or FINISHED. Answered by `game_log` on that socket only. Section 17. |
| `emote` | `{ "emote": string }` | Any seated player, PLAYING only. One of twelve preset ids, never text. Answered by the `emote` push, `re` set on the sender's copy. Section 25. |

`name` is a display name: 1 to 24 characters after trimming, no control
characters. It is held in memory for the life of the room and never persisted.

`RulesConfig` carries only the toggles the brief allows:

```json
{ "blocks": true, "capture_bonus": true, "turn_seconds": 45 }
```

**`blocks` is accepted and ignored since 2026-10-15** (Sam's ruling, rule 21
of `docs/RULES.md`): it must still be a bool if present, so the type check and
`BAD_FIELD` stay exactly as they are, but every room is created with blocks
off whatever the value, and every frame that carries `rules` says
`"blocks": false`. Clients up to v1.8.2 send it; later clients do not. Every
room also plays rule 11a (a token reaching home earns another roll); that is
not a toggle and is not on the wire.

Defaults are those values. `turn_seconds` accepts 15 to 120. Any other key is
rejected with `BAD_FIELD` rather than ignored, because silently dropping an
unknown rule toggle produces two clients that believe they are playing
different games.

## 5. Server to client

| `t` | `d` |
|---|---|
| `room` | the full room state, section 6. Sent on create, join, resume, and whenever a client needs resynchronising. |
| `seat_assigned` | `{ "seat": 0..3, "seat_token": string }`. Sent to one client immediately before the `room` that answers its `create_room`, `join_room` or `resume`, and again whenever `set_players` moves that client to a different seat. Section 15. |
| `player_joined` | `{ "seat": int, "name": string }` |
| `player_left` | `{ "seat": int, "host_seat": int }`. `host_seat` is the room's host after the seat was freed, -1 if no seat is left. Section 18. |
| `presence` | `{ "seat": int, "connected": bool }` |
| `seat_seed` | `{ "seat": int, "client_seed": string, "origin": "player"\|"server" }`. Broadcast when a seat's seed is fixed. The seed is not a secret. Section 11. |
| `game_started` | `{ "turn": int, "game_id": string, "client_seeds": string }`. **No `seed_commit`** -- the commitment is `chain_commit` and it was published at room creation. Section 11. **A standalone `turn` always follows it**, carrying the first segment's `deadline_ms`, which this frame does not carry. Section 13.1. |
| `rolled` | `{ "seat": int, "value": 1..6, "legal": [int], "deadline_ms": int, "k": int, "reveal": string }`. `legal` is the list of token indices this seat may move with this value. Empty means the turn is about to pass. `k` is the 1-based roll number within this game and `reveal` is `s[k]` as 64 lowercase hex characters; both ship in this same frame, never before it. Section 11. |
| `moved` | `{ "seat": int, "token": int, "from": int, "to": int, "captured": [{"seat":int,"token":int}], "extra_roll": bool }` |
| `turn_passed` | `{ "seat": int, "reason": "no_legal_move"\|"three_sixes" }` |
| `turn` | `{ "seat": int, "deadline_ms": int }` |
| `game_over` | `{ "winner": int, "verify_url": string }`. **No `seed`.** Nothing is withheld until the end any more: every roll's secret was already published in its own `rolled` frame, so a client can finish verifying before this frame arrives. `verify_url` is the permalink for later and for strangers; it is the empty string when the server could not store the record, and a client then shows no link. Section 11. |
| `error` | `{ "code": string, "message": string }`, with `re` set when it answers a specific message. |
| `pong` | `{ }` |
| `game_log` | `{ "game_id": string, "part": int, "parts": int, "frames": [ ... ] }`, one part of the answer to a `game_log` request, to that socket only. Section 17. |
| `emote` | `{ "seat": int, "emote": string }`. A preset quick message from that seat, to every socket in the room. No `seq`, not state. Section 25. |

`deadline_ms` is milliseconds remaining, not an absolute timestamp. Four phones
do not agree on the wall clock and the client must not be asked to reconcile
them.

**Every state-changing push carries `seq` in its `d`, in addition to the fields
listed above.** The table gives each message's own fields and does not repeat
`seq` on every row. Section 6 states that `seq` is mandatory on every
state-changing push and that sentence is the normative one: a client detects a
gap by comparing the `seq` of what arrives against its own, so a delta that
carries no `seq` is a delta the client cannot place, and one such message
desynchronises the client permanently.

Carrying `seq`: `room`, `player_joined`, `player_left`, `presence`, `seat_seed`,
`game_started`, `rolled`, `moved`, `turn_passed`, `turn`, `game_over`.

`seat_seed` is on that list and it matters. A seat's seed is part of the room
state a client renders -- the UI has to show which seats contributed entropy and
which are trusting the server -- so a client that missed one and does not know it
missed one would display a seat's provenance wrongly. That is the same class of
error as a missed `moved`.

Not carrying `seq`: `error` and `pong`, neither of which changes state, and
`seat_assigned`, which is not itself a state change and is always immediately
followed on the same socket by a `room` whose snapshot carries the `seq`.

The value is always read from the room's own counter at the moment the push is
built. It is never counted per connection: one counter per socket looks right in
every single-client test and is wrong the moment two clients share a room, which
is the only case `seq` exists for.

The deltas (`moved`, `rolled`, `turn_passed`) exist so the client can animate.
They are not the source of truth. A client that has missed anything sends
`resume` and takes the `room` snapshot. A client must be correct if it ignores
every delta and renders only snapshots; the deltas are an optimisation.

## 6. The room snapshot

```json
{
  "code": "K7M2QP",
  "state": "LOBBY|PLAYING|FINISHED",
  "host_seat": 0,
  "players": 4,
  "rules": { "blocks": true, "capture_bonus": true, "turn_seconds": 45 },
  "chain_commit": "4b871c47...",
  "chain_index": 0,
  "game_id": null,
  "client_seeds": null,
  "seats": [
    { "seat": 0, "name": "Sam", "connected": true, "tokens": [-1, 0, 14, 57],
      "client_seed": "alice-seed", "seed_origin": "player" }
  ],
  "turn": { "seat": 1, "phase": "await_roll|await_move|finished", "value": 6,
            "legal": [0, 2], "deadline_ms": 41200, "sixes": 1, "k": 12 },
  "winner": null,
  "seq": 118
}
```

- `tokens` is four `progress` integers, exactly as defined in section 1.2 of
  `docs/RULES.md`. There is no second coordinate anywhere in this protocol.
- `seq` increments on every state change. A client that receives a delta whose
  `seq` is not `its own seq + 1` has missed something and must `resume`. This is
  the entire desync detection mechanism and it is why `seq` is mandatory on
  every state-changing push.
- `value`, `legal` and `sixes` are absent when `phase` is `await_roll`.
- `turn.k` is **the number of rolls this game has made so far**: `0` from
  `game_started` until the first roll, and thereafter exactly the `k` of the
  most recent `rolled` frame. The next roll of the game carries `k + 1`. A
  client that reconnects mid-game therefore knows the last chain link that was
  revealed to the room, without replaying anything.

  > **Amended 2026-08-28, run 16, master's ruling.** The bullet shipped saying
  > `turn.k` is "the roll number the **next** roll will carry" *and* that it
  > "equals the `k` of the last `rolled` frame". Those are two different
  > integers one apart and both hands would have implemented a different one.
  > The last-roll reading wins on three counts: the section 6 example carries
  > `"k": 12` on a turn that has already rolled (`value` and `sixes` are
  > present), so 12 is that roll's own number; the same bullet's "`0` in LOBBY"
  > is only consistent with a count of rolls made, since a next-roll counter
  > would read `1` before the first roll; and what a reconnecting client needs
  > in order to check the chain is the last link that was published, not a
  > prediction of the next one. The "next roll" wording is struck.

- `turn.deadline_ms` is milliseconds remaining in the **current turn segment**,
  never an absolute time. A segment starts, and the full `rules.turn_seconds`
  is restored, on every one of these and nothing else: a seat's turn begins, a
  `rolled` frame leaves a legal move pending, and an extra roll is granted. It
  does **not** restart on a `moved` that ends the turn, because the next
  segment belongs to the next seat and starts with that seat's `turn` frame.
  The value is `max(0, turn_seconds * 1000 - elapsed)` measured on the server's
  injected clock, so it is computable in a snapshot whether or not anything is
  scheduled to fire at zero. A server that has not yet implemented expiry still
  reports an honest countdown; it simply lets it reach zero without acting.
- `chain_commit` and `chain_index` are present in every state, including LOBBY,
  because the commitment is published at room creation and is what a player
  checks their seed arrived *after*. `game_id` and `client_seeds` are `null` in
  LOBBY and non-null from `game_started` onward.
- `client_seed` and `seed_origin` are per seat and present in every state. A
  seat that has not set one in LOBBY has `client_seed: null` and
  `seed_origin: null`; both are fixed at `game_started`, at which point
  `seed_origin` is `"player"` or `"server"` and never null again.
- `verify_url` is present only when `state` is `FINISHED`: the same string the
  `game_over` of that game carried, `""` when the record could not be stored
  (section 11.2).
- **`seed_commit` is gone, and so is `game_over.seed`.** They were the one-seed
  scheme, which committed the server to a seed it had already chosen freely and
  let it grind for a sequence it liked, and which could not reveal anything
  until the game was over. Section 11 replaces both.

## 7. Errors

Every error is one of these codes. A code is never invented at a call site.

| Code | Meaning |
|---|---|
| `PROTOCOL_VERSION` | `v` is not supported. Connection closed. |
| `BAD_TYPE` | unknown `t`. |
| `BAD_FIELD` | a field is missing, the wrong type, out of range, or unknown. |
| `TOO_LARGE` | frame over 8192 bytes. Connection closed without parsing. |
| `RATE_LIMITED` | see the limits below. |
| `NO_SUCH_ROOM` | the code does not match a live room. Deliberately identical to the response for an expired room, so codes cannot be probed for existence. |
| `ROOM_FULL` | every seat is taken. |
| `ROOM_STARTED` | join attempted on a room that is not in LOBBY. |
| `NOT_HOST` | `start_game` from a non-host. |
| `NOT_ENOUGH_PLAYERS` | `start_game` with an empty seat still in the room, or `set_players` below the current occupancy. |
| `NOT_YOUR_TURN` | an action from a seat that is not on turn. |
| `WRONG_PHASE` | `roll` when a move is pending, or `move` when a roll is pending. |
| `ILLEGAL_MOVE` | the token is not in the `legal` list for the current roll. |
| `BAD_SEAT_TOKEN` | `resume` with a token that matches no seat in that room. |
| `SEED_ALREADY_SET` | a second `set_seed` from a seat that already has one. Section 11. |
| `GAME_OVER` | any action against a FINISHED room, except `rematch`, `resume`, `leave_room`, `game_log` and `ping`. |
| `INTERNAL` | a bug. Logged with the room code and the sequence number. |
| `UPDATE_REQUIRED` | the app that opened this socket is older than the server accepts. Sent once, unsolicited, then the connection is closed. Section 27. |

Every inbound message is validated in this order and rejected at the first
failure, before any state is touched: size, JSON parse, `v`, `t`, `id` shape,
rate limit, room exists, seat authorised, phase correct, payload fields, rule
legality. Reject, never repair.

**"Before any state is touched" outranks the ordering**, and the two pull
against each other for the messages that carry a room code. For `join_room` and
`resume` the room-exists and seat-authorised steps are not separate checks the
server can run early: they are performed by the registry call, and that same
call is the mutation. Validating the payload after it would mean seating a
player and then rejecting the message that seated them. So for those two, the
whole payload is validated first, and the ladder position of "room exists" is
satisfied by the registry call being the first thing that touches state.

For `start_game`, `set_players`, `leave_room`, `roll` and `move`, which carry no
room code and no seat token, the connection's own stored identity is the room
and seat, so checking it costs nothing and touches nothing. **The identity check
runs before payload validation for those five**, exactly as the ladder reads: a
socket that is in no room gets `BAD_SEAT_TOKEN` for any of them, whatever its
payload looks like.

One field is exempt in every direction. A `code` or `seat_token` whose JSON type
is wrong -- not a string at all -- is `BAD_FIELD` immediately, because no lookup
can be attempted with it. A `code` that is a string but malformed is **not**
pre-validated: it goes to the registry as received, so a malformed code and a
well-formed code for a room that does not exist both come back `NO_SUCH_ROOM`.
A client fuzzing the code space must not be able to tell "badly shaped" from
"shaped fine but nobody is home".

`re` on an outbound frame is only ever an `id` that passed the `id` shape check.
When a message is rejected at or before that step there is no usable `id`, and
the error frame carries no `re`. The server never echoes an unvalidated string
back into a field the envelope rules constrain.

Rate limits, per connection unless stated:

- `create_room`: 5 per hour per IP, and 3 per hour per device. Only an
  attempt the limiter admits counts toward the 5; a `create_room` answered
  `RATE_LIMITED` does not. A host who keeps tapping Create while limited must
  not push their own wait further out. An admitted attempt still counts if a
  later step of the ladder rejects it (`BAD_FIELD`, say), because the rate
  limit runs before payload validation. The per-device half is not
  implemented: nothing in this protocol identifies a device.
- `join_room` and `resume`: 20 per minute per IP. A wrong code counts. This is
  what makes the 32^6 code space unenumerable rather than merely large.
- `game_log`: 2 per minute per connection, then `RATE_LIMITED` (section 17).
- any message: 30 per second, then `RATE_LIMITED`, then close at 60.

"IP" is the immediate TCP peer address, unless that peer is listed in the
server's `TRUSTED_PROXIES`, in which case it is the leftmost address in the
`X-Forwarded-For` header (the peer address when that header is absent or
empty). A header from a peer not in the list is never read. Deployed, every
connection reaches the process from the Docker network gateway, so with an
empty list every player in the world shares one bucket: measured on
2026-09-26, five rooms created from one address made a sixth, from a
different address, answer `RATE_LIMITED`. The reverse proxy in front of
both hostnames replaces any `X-Forwarded-For` a client sends (measured the
same night: five distinct forged values did not buy a sixth room), which is
what makes trusting the gateway safe. `deploy/ludo/README.md` has the values.

### 7.1 Close codes

Four errors close the connection. Until now this document said "connection
closed" without saying with what code, and that gap produced a live defect: the
server was written with the RFC 6455 codes 1008 and 1009, which are correct on
the wire and are rejected by the Dart `web_socket` package underneath
`web_socket_channel`. `checkCloseCode` there permits only **1000 or the range
3000 to 4999**. The rejection surfaces as an asynchronous error on the sink,
which no caller sees, so the socket is simply never closed and the client is
left holding an open connection the server has stopped answering. A player on a
phone waits on that socket forever rather than reconnecting.

The close code is therefore part of the protocol and is pinned here. The
4000-4999 range is reserved by RFC 6455 for application use, which is what these
are, and it is inside what the library accepts:

| Close code | Sent when | Error frame that precedes it |
|---|---|---|
| `4001` | frame over 8192 bytes | `TOO_LARGE` |
| `4002` | unsupported `v` | `PROTOCOL_VERSION` |
| `4003` | the 60-per-second ceiling | `RATE_LIMITED` |
| `4004` | this seat was taken over by a newer socket | `BAD_SEAT_TOKEN` |
| `4005` | the app's build is below the server's minimum (section 27) | `UPDATE_REQUIRED` |

Rules that go with them:

- The error frame is sent **before** the close, always, so a client that reads
  the reason does not have to infer it from the code alone.
- A close that fails must be **observable**. Awaiting the sink's close future is
  not enough on its own, because the failure above arrives as an unhandled
  asynchronous error rather than as a rejected future the caller is holding. A
  server that believes it closed a connection it did not close is worse than one
  that never tried.
- No other code is used. A close for any other reason is a defect, not a new
  code invented at the call site.

## 8. Reconnection

The seat survives the socket. This is a feature, not a recovery path, and it is
tested in the simulator gate with one client killed and with two killed at once.

1. On taking a seat the client receives `seat_assigned` and stores `code` and
   `seat_token` in device storage that survives a process kill.
2. On any disconnect the server marks the seat not connected and pushes
   `presence` to the others. The seat stays in the game. Its turns are played by
   the timer under rule 15 of `docs/RULES.md`.
3. On reconnect the client opens a socket and sends `resume` with `code` and
   `seat_token`. It does not send `join_room`; joining is for new players and
   would be rejected with `ROOM_STARTED`.
4. The server answers with `seat_assigned` and then the full `room` snapshot
   (section 15). The client takes its seat from that `seat_assigned`, never from
   the one it stored, and stores it again. The client discards its
   local state entirely and renders the snapshot. It does not attempt to
   reconcile, replay or animate the gap. The **other** sockets are told the seat
   is back with a `presence` carrying `connected: true`, but only when the
   resume actually flipped the seat; a takeover of a seat that was already
   connected (rule 6 below) broadcasts nothing. Section 13.2.
5. If the game ended while the client was away, the snapshot has `state`
   `FINISHED` and a `winner`, and that is how the player learns the result.
6. A second socket presenting a valid `seat_token` for a seat that is already
   connected takes over the seat and the older socket is closed with
   `BAD_SEAT_TOKEN`. Last writer wins, because the common cause is the same
   person's phone reconnecting before the server noticed the old socket died.

## 9. Deep links

`https://<domain>/r/<CODE>` is the shareable link and the room code is the last
path segment, uppercase. It is a verified Android App Link, so it opens the app
rather than a browser.

Without the app installed it must degrade honestly: the URL serves a small page
that says what the game is, links to Play, and shows the code in copyable text
so it can be pasted after install. The page carries no tracker, no analytics and
no third-party asset, because the Data safety declaration for this app says
nothing is collected and that has to stay true of the web page too.

The `assetlinks.json` served from `https://<domain>/.well-known/assetlinks.json`
carries the SHA-256 of the **app signing key**, which with Play App Signing is
the key Google holds, not the upload key. Putting the upload key fingerprint
there is the standard way this fails, and it fails silently: links simply open
in the browser.

## 10. What the client may not do

The client never rolls a die, never decides legality, never advances a turn,
never computes a capture and never reports a result. It sends an intention and
renders what comes back.

It may compute the `legal` set locally to grey out tokens before the server
answers, and it may animate optimistically. It must correct itself to the
server's message without argument when the two differ, and it must never
suppress or delay a server message because it disagrees with it.

## 11. Verifiable dice -- the 2026-08-28 amendment

`docs/FAIRNESS.md` is the scheme and its test vectors. This section is the wire
form of it, and where the two disagree about a field name or a frame, **this
file wins for the wire and FAIRNESS.md wins for the cryptography**.

### 11.1 What the ordering has to prove

The whole security argument is an ordering, and it must be provable from a
transcript a client kept, not promised in a document:

    chain_commit published   ->   player seeds arrive   ->   play
    (room creation)               (LOBBY, set_seed)          (rolled frames)

The server commits to all 4096 future secrets before it has seen a single
player seed, so it cannot grind a chain to suit the seeds; the players' seeds
land afterwards, so the server cannot choose them; and each `s[k]` is published
in the same frame as the roll it produced, so no player can predict a roll and
no player can influence one.

A client verifying offline needs nothing but the frames it already received.
That is the point of putting `reveal` in `rolled` rather than behind a link.

### 11.2 Frame-by-frame

**`room`** carries `chain_commit` (64 lowercase hex characters, `s[0]`) and
`chain_index` (integer, `0` for the first chain of the room) from the moment the
room exists. Both are in the LOBBY snapshot. A client that joins later gets the
same values, and it MUST NOT accept a `chain_commit` that changes for a given
`chain_index` within one room; that is a forged roll and the client shows it as
one.

**`set_seed`** (client to server), **LOBBY only, once per seat.** The rejection
ladder, in order, so an implementation does not invent one:

| Situation | Code |
|---|---|
| the room does not exist, or no longer does | `NO_SUCH_ROOM` |
| room exists but is not in LOBBY | `WRONG_PHASE` |
| socket holds no seat | `BAD_SEAT_TOKEN` |
| `client_seed` absent, not a string, empty, over 64 characters, or containing anything outside `[A-Za-z0-9_-]` | `BAD_FIELD` |
| this seat already has a seed | `SEED_ALREADY_SET` |

`WRONG_PHASE` precedes the seat check here, unlike the five messages in section
7 whose identity check runs first, because a `set_seed` arriving after
`start_game` is a client racing the host rather than a client in no room, and
telling it "wrong phase" is the accurate answer. Say it, do not repair it.

> **The `NO_SUCH_ROOM` row was added 2026-08-28, run 15, master's ruling.** The
> table shipped without it and the implementer, correctly, refused to invent an
> answer: it reported the gap and folded a vanished room into `WRONG_PHASE`
> because a room that does not exist is certainly not a room in LOBBY. That
> reasoning is sound and the ruling still goes the other way, for two reasons.
>
> The first is consistency. A reaped room already answers `NO_SUCH_ROOM` on all
> four of the other entry points, and the registry has a test pinning exactly
> that. One message answering differently about the same fact is the kind of
> inconsistency that gets "fixed" later by someone who does not know which of
> the two was deliberate.
>
> The second is what the client does next, which is the part that matters at
> 2am. `WRONG_PHASE` tells a client the game moved on without it, and the
> reasonable response is to wait for the `game_started` it must have missed.
> That push is never coming, because there is no room. `NO_SUCH_ROOM` tells it
> the truth: go back to the join screen. Two error codes that differ only in
> which wrong thing the client then does are not interchangeable.
>
> There is no existence leak either way. A socket that reaches this rung is
> holding a seat token for that room, so it already knows the room existed.

**`seat_seed`** (server to client) is broadcast to the whole room when a seat's
seed is fixed: `{ "seat": int, "client_seed": string, "origin":
"player"|"server" }`, plus `seq`. Fixed happens twice: on an accepted
`set_seed`, and at `start_game` for every seat that sent none, which gets the
16-byte hex seed FAIRNESS.md section 2.5 works out from `chain_commit`, with
`origin: "server"`.

**The UI must show a `"server"` seat as not having contributed entropy.** It is
still fully auditable; it is a seat that chose to trust the server, and a player
is entitled to see which of their friends did that.

> **This frame is named `seat_seed`, not `seed_set` as `docs/FAIRNESS.md`
> section 4 calls it. Deliberate, master's decision, 2026-08-28.** `set_seed`
> and `seed_set` differ only by a transposition, they travel in opposite
> directions, and both would appear as adjacent cases in the same `switch` on
> `t`. A typo between them would not fail to compile and would not fail a
> casual test. Nothing about the cryptography changes. `seat_seed` also reads
> correctly, because the frame is about a seat.

**`game_started`** gains `game_id` (16 lowercase hex characters,
worked out from `chain_commit` as FAIRNESS.md section 2.5 says, the key of the verification permalink and **not** the room code,
which is reissued after 24 hours) and `client_seeds` (the frozen combined
string: seats in ascending index, `seat:seed`, joined by `|`, for example
`0:alice-seed|2:bob-seed`). It **drops `seed_commit`**. `chain_commit` is not
repeated here; it was in `room` and it has not changed.

`client_seeds` is frozen at this instant and is a literal string on the wire
rather than something the client reassembles from the `seat_seed` frames it
happened to receive. It is an input to every HMAC, so a client that rebuilt it
with a different separator, a different ordering, or a seat it missed would
compute every face wrong and conclude the server cheated. Ship the exact bytes.

**`rolled`** gains `k` and `reveal`. `k` is 1-based within the game and
increments by exactly one per roll. `reveal` is `s[k]`, 64 lowercase hex
characters. The client verifies `SHA-256(reveal) == ` the previous reveal, and
the first one against `chain_commit`.

**There is no `die` field**, though FAIRNESS.md section 4 lists one. `rolled`
already carries `value`, which is the face. Two fields that must always agree is
a desync waiting to be written, and the one that already exists is the one every
other part of this protocol reads. **`value` is the die.**

For the HMAC of FAIRNESS.md section 2.3, **Ludo always uses die index `d = 0`**,
so the message is `"<game_id>|<client_seeds>|<k>|0"`. Backgammon will ask for
`d = 0` and `d = 1` off the same reveal; that is backgammon's protocol, not
this one, and the shared `packages/fair_dice` already takes `d` as a parameter.

**`game_over`** drops `seed` and gains `verify_url`, the absolute
`https://provefair.app/v/<game_id>`. It is a convenience for a stranger and for
later. **A client must never need it to verify**; everything required was in the
frames. If the server could not store the record of the finished game, `verify_url`
is the empty string, a client then shows no link, and the game ends exactly as it
otherwise would: a link to a record that is not there is worse than no link. The
reconnect snapshot carries the same value.
The snapshot's `verify_url` key exists in `FINISHED` only, never in `LOBBY` or `PLAYING`.

### 11.3 What the server must not do

- Never send `reveal` for a roll before that roll's result. One early reveal
  destroys the scheme for every roll after it, because the chain runs backwards.
- Never reuse a chain across games. A new `game_id` gets a new chain and a new
  `chain_commit`, published in `room` before the game starts.
- If a game exceeds `N = 4096` rolls, start a second chain, increment
  `chain_index`, and publish the new `chain_commit`. The 40-game golden corpus
  tops out at 945 intentions so this never happens in practice, but a silent
  wrap is indistinguishable from a forgery and must be impossible rather than
  unlikely.
- Never choose a `game_id` or the seed of a seat that sent none. Both follow from
  `chain_commit` (FAIRNESS.md section 2.5).
- Never accept a `set_seed` after `start_game`, and never let a seat's seed
  change once fixed. The seed is an input to every face of the game.

### 11.4 What this obsoletes

`seed_commit`, `game_over.seed`, and the engine's per-game seed as a source of
dice. The engine already stopped drawing faces on run 11 -- `RollIntention`
carries the face and the engine validates `1..6` -- so the server is now the only
thing that decides a face, which is exactly where a verifiable scheme needs it.

## 12. The turn loop, frame by frame

Master-written 2026-08-28, run 16, for order 008 and its blind test half. Every
statement here is normative. Where this section and section 5's table describe
the same frame, section 5 gives the fields and this section gives the ordering.

### 12.1 `roll`

The rejection ladder, in order, first failure wins, nothing is touched before a
rejection:

| Situation | Code |
|---|---|
| the room does not exist, or no longer does | `NO_SUCH_ROOM` |
| the socket holds no seat in that room | `BAD_SEAT_TOKEN` |
| the room is FINISHED | `GAME_OVER` |
| the room is in LOBBY | `WRONG_PHASE` |
| the sender is not the seat on turn | `NOT_YOUR_TURN` |
| the turn is awaiting a move, not a roll | `WRONG_PHASE` |

`NOT_YOUR_TURN` precedes the phase check, and that ordering is deliberate: a
player who is not on turn learns only that, and is not told which phase the
seat on turn happens to be in. It is not a secret worth defending, but two
implementations that order these differently produce two different error codes
for the same wire input, and a conformance test cannot pin both.

On acceptance the server, in this order:

1. increments the game's roll counter to `k = turn.k + 1`;
2. takes `reveal = chain.reveal(k)`, 64 lowercase hex;
3. takes `value = drawDie(reveal, game_id, client_seeds, k, 0)`, which is
   `packages/fair_dice`'s function and is not reimplemented here;
4. applies `RollIntention(seat, value)` to the engine;
5. broadcasts one `rolled` carrying `seat`, `value`, the engine's `legal`,
   `deadline_ms`, `k`, `reveal` and `seq`.

**The chain link is read once and published in that same frame.** There is no
path on which `reveal` is computed and the frame is not sent, and no path on
which `k` advances without a `rolled`. A `roll` rejected by the ladder above
advances nothing: the counter, the chain and the engine are all untouched, so a
client may retry a rejected `roll` and receive the same `k` it would have had.

If the engine reports the turn ended with no legal move, a `turn_passed` with
`reason: "no_legal_move"` follows the `rolled`, then a `turn` for the next
seat. If it ended on the third six, the same, with `reason: "three_sixes"`. In
both cases the `rolled` is still sent first and still carries its `reveal`: the
roll happened, and a roll that is not published is a hole in the chain.

### 12.2 `move`

The same ladder, with `WRONG_PHASE` when the turn is awaiting a roll rather
than a move, and `ILLEGAL_MOVE` when `token` is not in the current `legal`
list. `token` absent, not an integer, or outside `0..3` is `BAD_FIELD`, and it
is checked before legality, because a malformed field is not an illegal move.

On acceptance the server broadcasts one `moved` carrying `seat`, `token`,
`from`, `to`, `captured`, `extra_roll` and `seq`, built from the engine's own
events and from nothing else. `captured` is the list of `{seat, token}` the
engine reported captured by this move, in the order it reported them, and is an
empty list when there were none. `extra_roll` is true exactly when the engine
granted one, whether for a six or for a capture.

Then, in order, whichever apply:

- if the game is now won: `game_over` with `winner` and `verify_url`, and the
  room moves to FINISHED. No `turn` frame follows a `game_over`.
- else if the turn ended: `turn` for the seat that now holds it.
- else (an extra roll, or a move that left the same seat on turn): `turn` for
  the same seat, so every client's countdown restarts from one frame it can see
  rather than from a rule it has to infer.

### 12.3 What must be true of every one of these frames

- Every frame in this section carries `seq`, taken from the room's counter at
  the moment the frame is built, and the counter advances by exactly one per
  frame. Three frames from one `move` carry three consecutive `seq` values.
- Every frame is broadcast to **every connected socket in the room**, including
  the one that sent the message that caused it. The sender's copy carries `re`;
  the others do not. A sender that had to special-case its own action would be
  a second code path for the same state change, and the second path is the one
  that drifts.
- A `roll` or `move` from a disconnected-but-seated player is impossible by
  construction, since it arrives on a socket, but the seat being marked
  disconnected is not itself grounds for rejection: a socket that has resumed
  the seat is the seat.
- The engine is the only thing that decides legality, capture, extra rolls and
  the winner. The server decides the face, the ordering and the wire shape. No
  rule from `docs/RULES.md` is reimplemented in the server.

## 13. Four rulings, 2026-08-28

The four-client simulator (order 014) read this document, found four places
where it did not say enough to write a client against, reported them, and
invented around none of them. That was the correct behaviour and these are the
answers. Each ruling says whether the server already does this or whether the
code has to change.

### 13.1 A standalone `turn` follows `game_started`. Always.

**The spec contradicted itself and this resolves it.** Section 6 says a turn
segment starts, and `rules.turn_seconds` is restored, when "a seat's turn
begins", and that the next segment "starts with that seat's `turn` frame". The
first seat's turn begins at `game_started`, and `game_started` carries
`{ turn, game_id, client_seeds }` with **no `deadline_ms`**. So under the old
text the first turn of every game was the one segment in the game with no frame
announcing it, and the sentence deriving `deadline_ms` from the `turn` frame was
false for exactly that segment.

The order is therefore, on `start_game`:

    seat_seed (one per server-seeded seat, in seq order)
    game_started
    turn                              <- new, seat == game_started.turn

`turn` is the single uniform signal that a turn segment has begun, with no
exception at the start of the game. A client keeps one handler for "a turn
began" rather than two, and the one that fires once per game is not the one that
gets tested least and drifts.

`game_started.turn` is kept and is not redundant: it tells a client the game
began and who moves first, which it needs to render the board before it renders
a timer. The `turn` frame adds the deadline, which `game_started` has no
business carrying: `deadline_ms` is milliseconds remaining, computed at send
time, and `game_started` is built once and broadcast to every socket from one
shared map.

**The `turn` frame carries its own `seq`, one greater than `game_started`'s.**
Section 12.3 says every frame carries `seq` and that the counter advances by
exactly one per frame. The opening `turn` is not exempt and does not share
`game_started`'s value. The reason is the one 13.2 gives below for the opposite
case: a frame that repeats a `seq` the room has already used reads to a client
as a repeat rather than an advance, and makes a correct client resynchronise for
no reason. So `start_game` advances the room counter twice -- once for the game
starting, once for the opening turn segment -- and the frames go out in that
order, each carrying the value it advanced to.

The full order on an accepted `start_game`, with `seq` advancing by one at every
step:

    seat_seed (one per server-seeded seat, each at its own seq)
    game_started                      seq = n
    turn                              seq = n + 1, seat == game_started.turn

`deadline_ms` on that frame is measured from the segment the registry already
starts at `start_game`, not from send time of a later frame.

**The server does this. Implemented and proved.** `_handleStartGame` builds the
opening `turn` with `buildTurn(seat: room.game.currentSeat, deadlineMs:
ok.nextDeadlineMs, seq: ok.turnSeq)` and sends it to the whole room
(`packages/ludo_server/lib/src/connection.dart:505-518`), with `turnSeq` and
`nextDeadlineMs` computed by the registry rather than recomputed at send time
(`registry.dart:93-123`). Its blind conformance half is
`packages/ludo_server/test/turn_after_start_test.dart`, and
`dice_steering_test.dart` and `fairness_lobby_test.dart` both consume the frame
in their own sequences.

> **Corrected 2026-08-29, run 27.** This paragraph said "The server does not do
> this yet ... it needs its own order and its own blind test half" and kept
> saying it after orders 061 and 062 had delivered exactly that. A section that
> declares a defect the code no longer has is worse than one that says nothing:
> run 27 wrote it into a work order's frozen declaration as a live constraint,
> on this document's authority, before measuring the handler. Measure the code,
> then trust the prose.

### 13.2 `presence` broadcasts on `resume` only when the seat actually flipped

Section 8 said a disconnect pushes `presence` to the others and never said what
a reconnect pushes, which left the room able to learn that a seat went away and
never learn it came back.

The ruling: **`presence` with `connected: true` is broadcast to the other
sockets when, and only when, the resume actually changed the seat from not
connected to connected.** A resume that takes over a seat which was already
connected -- section 8 rule 6, the same person's phone reconnecting before the
server noticed the old socket died -- broadcasts nothing.

The reason is `seq`, and it is not a micro-optimisation. A takeover flips
nothing on the seat, so the room counter does not advance. Broadcasting anyway
would put a `seq` on the wire that the room has already used, which reads to a
client as a repeat rather than an advance and triggers a needless `resume`
against a socket that was merely flapping. A frame that makes correct clients
resynchronise for no reason is worse than no frame.

The resuming socket itself gets the full `room` snapshot with `re`, per section
8 step 4, and does not also get the `presence`. It is not news to itself.

**The server already does exactly this**, at `connection.dart`'s resume handler,
guarded on the registry's own reconnected flag. This section documents behaviour
that already exists and was never written down.

### 13.3 There is no such thing as two things happening at the same moment

The simulator's `double-drop` scenario asks what "two clients drop at the same
moment" means. At the protocol level it means nothing, and that is the ruling.

**Every state change in a room is serialised through that room's single `seq`
counter.** Two sockets closing microseconds apart are two closes, processed one
after the other, producing two `presence` frames at two consecutive `seq`
values. There is no combined frame, no ordering guarantee between the two beyond
that they are ordered, and no way for a client to tell a simultaneous drop from
two drops in quick succession. It does not need to.

"At the same moment" is therefore a **test-harness** definition, not a protocol
one, and it belongs in `docs/SIMULATOR.md` where it already is: both sockets are
closed before either reconnect begins, and the two reconnects are then raced
concurrently rather than run in sequence. That is what makes the scenario prove
more than running `reconnect` twice -- it exercises two seats mid-resume against
one room counter -- and it is a statement about the test, not about the wire.

A client may make no assumption about the relative order of two `presence`
frames for two different seats beyond their `seq`.

### 13.4 `rules` is optional on `create_room`; absent means the documented defaults

Section 4's table lists `create_room` as `{ name, players, rules }`, which reads
as three required fields, while the paragraph under `RulesConfig` says "Defaults
are those values", which only means something if the object can be left out.

The ruling, in full, because the middle case is the one that bites:

- **`rules` absent** -- accepted, and the room gets `blocks: false` (section 4,
  2026-10-15; it read `true` before),
  `capture_bonus: true`, `turn_seconds: 45`.
- **`rules` present with a subset of keys** -- accepted; the keys given are
  taken and the rest default individually.
- **`rules` present and explicitly `null`** -- **rejected** with `BAD_FIELD`. An
  explicit null is a client that thinks it is sending something, and it gets no
  exemption from the rule below.
- **`rules` carrying any key other than `blocks`, `capture_bonus`,
  `turn_seconds`** -- rejected with `BAD_FIELD`, never ignored. Section 4
  already says why: silently dropping an unknown rule toggle produces two
  clients that believe they are playing different games.

**The server already does exactly this**, in `connection.dart`'s rules parser.
This section makes the table agree with it.

## 14. Two rulings on the snapshot's `turn`, 2026-08-29

Both were found by reading `lib/src/snapshot.dart` against section 6 rather
than by reading section 6 alone, and both matter to the client decoder that is
about to be written: a decoder built strictly on section 6 as it stood would
reject the snapshot of a finished game, which is the exact snapshot a player who
was away when the game ended receives on `resume` under section 8 rule 5.

### 14.1 `turn.phase` has a third value, `finished`

Section 6's example carried `"await_roll|await_move"` and that list is
incomplete. `engine.GamePhase` has three members and `snapshot.dart:118-127`
maps all three onto the wire, so a room in state `FINISHED` serves a `turn`
object whose `phase` is the string `finished`.

That is the right behaviour and it is not being changed. The snapshot describes
the game as it stands, and a game that has ended is in a real phase, not in an
absent one. What was wrong is section 6's enumeration, which is now corrected in
place.

A `turn` carrying `phase: "finished"` follows the same field rules as
`await_roll`: `value`, `legal` and `sixes` are absent, because
`_turnSnapshot` adds them only under `await_move`. `deadline_ms` and `k` are
present, as they are in every phase.

**A client must accept all three values.** Rejecting `finished` costs a player
the one frame that tells them how the game they missed came out.

### 14.2 `turn` is null before `start_game`, and only there

`_turnSnapshot` returns null exactly when `room.game` is null, and `room.game`
is set at `start_game` and never cleared. So:

- **LOBBY** -- `turn` is `null`. There is no turn, and there is no honest
  integer to put in `seat`.
- **PLAYING** -- `turn` is an object, `phase` is `await_roll` or `await_move`.
- **FINISHED** -- `turn` is an object, `phase` is `finished`. It is **not**
  null. The losing readings here are equally plausible from section 6's text
  alone, which is why this is written down rather than left to two hands to
  guess at separately.

`winner` moves the other way and is the companion field: `null` in LOBBY and
PLAYING, an integer seat in FINISHED.

## 15. A seat number can change in the lobby, 2026-09-27

`set_players` re-seats everyone onto the canonical set for the new count
(section 3): `[0, 2]` for two players, `[0, 1, 2]` for three, `[0, 1, 2, 3]`
for four, filled in the order of the old seat numbers. Until this ruling a
client learned its seat exactly once, from `seat_assigned`, and nothing ever
told it the number had moved. The snapshot has no "you" field. So a host at
seat 0 with one friend at seat 1 of a four-seat room who shrinks the room to
two moves that friend to seat 2, and the friend's phone goes on believing it is
seat 1: it never sees its own turn, and a later `resume` restores the wrong
seat. It was unreachable only because no client offered `set_players`.

The ruling:

1. **After a successful `set_players`, every connected seat whose number
   changed receives `seat_assigned` with its new `seat` and its unchanged
   `seat_token`, before the `room` that carries the new seating.** For the
   host that is before the `room` reply; for everyone else, before the `room`
   broadcast. A seat whose number did not change receives no `seat_assigned`.
   A seat that is not connected receives nothing then and learns its seat on
   `resume` (rule 2).
2. **`resume` is answered with `seat_assigned`, then `room`**, on the resuming
   socket, always, whether or not the seat moved while it was away. This covers
   the seat that was disconnected during a re-seat and a stored seat number
   that is stale for any other reason. Section 8 rule 4 now says so.
3. **The seat token never changes.** Only the number does. The token is the
   identity; the number is where that identity sits at the table.
4. `seat_assigned` still carries no `seq` (section 5): it is not a state change
   on its own and is always followed on the same socket by a `room` whose
   snapshot carries the `seq`.
5. **A client treats every `seat_assigned` as the truth about its own seat**,
   at any point in the connection, and overwrites what it held, including the
   seat it passed to `resume`.

Implemented in PR #75 (`2e26b91`): rules 1 and 2 in the server's
`_handleSetPlayers` and `_handleResume`, rule 5 in the client's
`RoomConnection` and `RoomController`. The tests that hold them are
`packages/ludo_server/test/reseat_seat_assigned_test.dart` and
`packages/ludo_client/test/net/room_controller_reseat_test.dart`.

## 16. Rematch, 2026-10-01

The product owner's note of 2026-09-30: after a game, the same friends play
again with one tap (`bin/game-doctrine.md` P5, P6). Until now FINISHED was
terminal and a rematch meant a new room, a new code and a new invite. This
section reopens the same room for a new game. It reuses LOBBY, `set_seed`
and `start_game` as they are, so the fairness ordering of section 11.1 holds
for the second game exactly as for the first.

### 16.1 The message

`rematch` `{ }`, client to server, from any seated player. No payload field is
read; any key in `d` is `BAD_FIELD` like every other message.

Validation ladder, identity first as for the five messages in section 7:

| Situation | Code |
|---|---|
| socket holds no seat | `BAD_SEAT_TOKEN` |
| the room no longer exists (reaped) | `NO_SUCH_ROOM` |
| room in PLAYING | `WRONG_PHASE` |
| room in a LOBBY that is not a rematch lobby (`rematch` is null) | `WRONG_PHASE` |
| `d` carries any key | `BAD_FIELD` |

### 16.2 The first `rematch`: FINISHED to LOBBY

Accepted in FINISHED from any seat, connected or just resumed. In one step,
before anything is sent:

1. `state` becomes LOBBY. `game_id`, `client_seeds`, `turn` and `winner`
   become null. Every seat's `tokens` become `[-1, -1, -1, -1]` and its
   `client_seed` and `seed_origin` become null.
2. **A new chain.** `chain_index` increases by one and `chain_commit` is the
   commitment of a chain generated fresh from the CSPRNG for this game, never
   derived from any earlier chain of the room (section 11, "never reuse a
   chain across games"). The previous game's record stays at its own
   `/v/<game_id>` and is not touched.
3. `rematch` in the snapshot becomes `{ "by": <seat>, "ready": [<seat>] }`:
   the requester is ready.
4. The room's lifetime clock (section 3: the LOBBY's 60-minute total and
   the 6-hour bound on every other state) restarts from this moment. The
   LOBBY rules of section 3 apply from here (reaped after 10 minutes with no
   connected client).
5. `seq` advances by one and the `room` snapshot is broadcast to every
   connected seat; the requester's copy carries `re`.

`players`, `rules`, `host_seat`, every seat's number, name and
`seat_token` are unchanged.

### 16.3 Accepting: `rematch` in a rematch LOBBY

From a seat not yet in `rematch.ready`: the seat is added, `seq` advances,
`room` is broadcast (the sender's copy with `re`). From a seat already
ready: nothing changes, `seq` does not advance, and only the sender gets the
current `room` with `re`. A double tap is not an error.

A seat that does not want to play again sends `leave_room`, which in LOBBY
frees the seat as it always has (`player_left` broadcast). A seat that never
answers stays seated and not ready.

### 16.4 Starting the rematch

- **Everyone accepted.** When every seat occupied at the moment of an
  accepted `rematch` is in `rematch.ready`, at least two seats are occupied,
  and every one of them is connected, the
  server starts the game itself, exactly as an accepted `start_game` from
  the host would (sections 11.2 and 13.1, the same frame order and the same
  `seq` steps), immediately after broadcasting the `room` that recorded the
  last acceptance. Two friends: one tap each, no third tap.
- **Not everyone.** The host may send `start_game` once at least two seats
  are ready. On that `start_game`, before the normal start order: every
  occupied seat that is not ready is removed as if it had sent `leave_room`
  (one `player_left` each, ascending seat order, `seq` +1 each); `players`
  becomes the number of ready seats; the remaining seats are re-seated onto
  the canonical set for that count with section 15 rule 1 (`seat_assigned`
  to each seat whose number changed, then the `room`); then the start order
  runs. Fewer than two ready: `NOT_ENOUGH_PLAYERS`, nothing changes.
- `set_players` in a rematch LOBBY is `WRONG_PHASE`: the ready list decides
  the count.
- `rematch` becomes null again in the `room` and frames the start sends;
  from `game_started` on the room is an ordinary PLAYING room.

### 16.5 Seeds in a rematch LOBBY

`set_seed` is accepted once per seat **per `chain_index`**. A seat that set
a seed in the first game may set one again for the new chain;
`SEED_ALREADY_SET` applies only to a second seed within the same
`chain_index`. A client MUST check that the `chain_commit` it is shown for
the new `chain_index` arrived before it sent its seed, as in section 11.2.

### 16.6 The snapshot field

`rematch`: null, or `{ "by": 0..3, "ready": [int] }` with `ready` in
ascending seat order and always containing `by` unless `by` has since left.
Present in every state; non-null only in a rematch LOBBY. A client that
resumes into a rematch LOBBY sees it like any other field.

### 16.7 What the client does with it (informative)

The end card's Rematch button sends `rematch`. A `room` with state LOBBY and
a non-null `rematch` that does not list my seat is shown on the end card as
"<name of `by`> wants a rematch" with one tap that sends `rematch`; once my
seat is in `ready` the client shows the lobby. A FINISHED room with no
rematch after 10 minutes is reaped as before; the end card says so when the
`rematch` answer is `NO_SUCH_ROOM`.

### 16.8 Tests this section requires before it is implemented

Server: FINISHED to LOBBY field by field (16.2 items 1 to 5); `chain_commit`
differs and `chain_index` is +1; the old `/v/<game_id>` record unchanged;
accept, double accept (no `seq` change); auto-start when all ready and
connected, and no auto-start when one ready seat is disconnected; host start
with a non-ready seat (player_left, re-seat, `seat_assigned`); fewer than two
ready; `set_players` refused; `set_seed` again for the new chain and refused
twice within it; every row of 16.1; the 60-minute clock restarted.
Simulator: full-game, rematch, full-game, both records fetched and verified,
different `game_id` and `chain_commit`.

### 16.9 Rulings after the first implementation, 2026-10-01

Cases the text above left open, found by the first server
implementation. Each is a test before it is code.

1. **A seat removed by a host-forced start is gone, exactly as after
   `leave_room`.** If its socket is connected it receives the `player_left`
   that names its own seat, like every other connected seat, and nothing
   further from the room. Its `seat_token` no longer names a seat: any
   later frame on that socket that needs a seat, and any `resume` with that
   token, is `BAD_SEAT_TOKEN`.
2. **The host's `start_game` in a rematch LOBBY counts as the host's
   acceptance.** If the host is not in `rematch.ready`, it is added first,
   without a broadcast or a `seq` step of its own, and the count of ready
   seats is checked after that. The host is never removed by its own
   `start_game`.
3. **The re-seat step is sent only when it changes something.** If no seat
   was removed, there is no `player_left`, no `seat_assigned` and no extra
   `room`: the start order runs directly. If at least one seat was removed,
   the `room` that carries the new `players` and seating is sent with its
   own `seq` step even when no seat number changed (then no `seat_assigned`
   goes out).
4. **A rematch LOBBY takes `join_room` like any LOBBY.** A seat freed by
   `leave_room` can be taken by a new joiner by code (lowest free seat of the
   canonical set for `players`, section 3). The joiner is not ready; it
   accepts with `rematch` like anyone else. The auto-start set is the seats
   occupied when an accept arrives (16.4), so a seat that left never blocks
   it and a seat that joined is waited for. Auto-start is evaluated on an
   accepted `rematch`, and since 2026-11-07 also after a `resume` and a
   `leave_room` (rule 5); never on `join_room`.
5. **Auto-start is also evaluated after a `resume` and after a
   `leave_room` in a rematch LOBBY, 2026-11-07.** The condition is 16.4's,
   read fresh off the room at that instant: every occupied seat is in
   `rematch.ready`, at least two seats are occupied, and every one of them
   is connected.
   - After a `resume` into a rematch LOBBY, once the resume's own frames are
     out (`seat_assigned` and `room` to the resuming socket, the `presence`
     broadcast when the seat was away), if the condition holds the server
     starts the game with the mechanics of 16.4 "Everyone accepted".
   - After an accepted `leave_room` in a rematch LOBBY, once its
     `player_left` is sent and broadcast, the same. The leaving socket gets
     nothing after its `player_left` (section 4).
   - `join_room` is never evaluated: a joiner is not ready, so it cannot
     complete the condition.
   - A start triggered by a `resume` or a `leave_room` answers no request:
     every frame of it (`seat_seed`, `game_started`, `turn`) carries no
     `re`, on every socket, the resuming one included. Its `seq` steps are
     those of 16.4, continuing from the last frame before it.
   Why: a ready seat whose socket was away when the last acceptance landed,
   or a seat that was not ready and left, each left a room in which every
   seat was ready and connected and nothing could start. The client's end
   card offers the host's Start only while some seat is not ready, so the
   table was stuck until someone chose New table.

## 17. `game_log`: the current game's frames on request, 2026-10-10

Section 8 answers a `resume` with a snapshot and replays nothing, which is
right for playing on. It is not enough for the end card's numbers (doctrine
P6), which a client computes on the device from the game's own frames: a
socket that was down for one push has a hole, and an app that was killed
has no frames at all. This message lets a seated client ask for the frames
it may have missed. It adds nothing a seat has not already been sent.

1. **Request.** `game_log` `{ }`, with an `id`. Accepted from a seated
   socket when the room is PLAYING or FINISHED. In LOBBY (including a
   rematch LOBBY): `WRONG_PHASE`. From a socket that holds no seat in the
   room: the same error `roll` gets from such a socket. Validated in the
   section 7 order like any other message.
2. **Answer.** On the requesting socket only, one or more `game_log`
   frames `{ "game_id": string, "part": int, "parts": int, "frames":
   [ ... ] }`, each with `re` set to the request's `id`, sent back to back
   with `part` running 1 to `parts`. `game_id` is the current game's.
   Read in part order, the `frames` lists together are every push the
   room broadcast for the current game, from its `game_started` up to the
   moment of the answer, in ascending `seq`, each as an object
   `{ "t": string, "d": object }` holding exactly the type and the data a
   socket attached for the whole game received for that push (`seq`
   included, `re` never). Frames sent to one socket only (`seat_assigned`,
   errors, `pong`, a `room` that answers a request, another `game_log`) are
   not in it. **Every part, encoded as a whole frame, is at most 8192
   bytes** (section 1 holds in both directions, and the client refuses a
   larger frame). The server fills each part with as many whole log
   entries as fit, in order; an entry is never split across parts. A game
   whose log is empty is answered with one part and an empty list.
3. **No state change.** It carries no `seq` of its own, changes nothing in
   the room and is never broadcast.
4. **Rate.** At most 2 per minute per connection, then `RATE_LIMITED`
   (counted before the room checks, like the other per-message limits).
   One request is answered by all of its parts; the parts do not count
   against any limit. A long game is several hundred entries, so tens of
   parts.
5. **Lifetime.** The log belongs to the room's current game: a new
   `game_started` (a rematch) starts a new one, and it goes when the room
   goes.
6. **Nothing new is revealed.** Every frame in it has already been sent to
   every connected seat. Section 11.3 holds: no face before its roll, no
   chain reveal ahead of `turn.k`.
7. **Tests this section requires before it is implemented.** A seat that
   stayed connected for a whole game and records every push from
   `game_started` gets exactly the same list, frame for frame, from a
   `game_log` sent by another seat after `game_over`, reassembled from its
   parts; the same mid-game; every part at most 8192 bytes encoded and a
   long game spread over more than one part;
   `WRONG_PHASE` in LOBBY; an unseated socket refused; the third request
   in a minute `RATE_LIMITED`; after a rematch's `game_started` the log
   holds the new game only; the answer reaches the requester and no other
   socket.

## 18. Leaving a table, and who is host after, 2026-10-11

Found by the player-eye sweep of run 83: the server already handed the
host role on when the host left a LOBBY, but no frame said so, so every
other client kept the old `host_seat` and nobody saw Start. And a seat that
left a FINISHED room stayed in it, marked not connected, so a friend reading
the end card was offered a rematch with someone who had gone, and could
wait an hour for it. Doctrine P3 (the player never has to guess), P5, P6.

1. **Host hand-on.** When `leave_room` (or a host-forced start, section
   16.4) frees the host's seat, `host_seat` becomes the lowest seat still
   occupied, or -1 when none is. This was already the server's behaviour;
   it is now the rule.
2. **`player_left` carries `host_seat`.** Every `player_left`, whatever
   freed the seat, carries `host_seat`: the room's host after the seat was
   freed, changed or not. A client sets its `host_seat` from it. The field
   is additive: a client that does not read it behaves as before.
3. **`leave_room` in FINISHED frees the seat**, exactly as in LOBBY: the
   seat is removed from `seats`, rule 1 applies, `seq` advances by one and
   `player_left` is broadcast; the leaving socket gets the same frame with
   `re` and holds no seat afterwards (its `seat_token` is
   `BAD_SEAT_TOKEN` from then on, as after a LOBBY leave). The game's record
   at `/v/<game_id>` is not touched. A seat that drops its socket without
   `leave_room` is unchanged: `presence`, and it may `resume` while the room
   lasts.
4. **A rematch after a leave** follows section 16 with the seats that are
   left: the first `rematch` from any remaining seat opens the rematch
   LOBBY, the freed seat can be taken by code (section 16.9 rule 4), and
   the auto-start set is the seats occupied when an accept arrives.
5. **Nothing changes at reap.** A reaped room sends nothing (section 3); a
   client learns it from `NO_SUCH_ROOM` on its next request.
6. **Tests this section requires before it is implemented.** Server: host
   leaves a LOBBY of three, the `player_left` every remaining socket gets
   carries the new `host_seat` (the lowest remaining seat) and that seat's
   `start_game` is accepted once the room is full again; a non-host leaves,
   `host_seat` unchanged in the frame; the last seat leaves, -1; a seat
   leaves a FINISHED room, `player_left` to every remaining socket and the
   leaver (with `re`), the seat gone from the next `room`, the leaver's
   `resume` and `rematch` both `BAD_SEAT_TOKEN`, the `/v/` record
   unchanged; a FINISHED room of two where one leaves, the other's
   `rematch` opens a rematch LOBBY that a new joiner by code can fill and
   that starts when the joiner accepts; host-forced start removals each
   carry `host_seat` (unchanged, the host is never removed); a socket drop
   in FINISHED still sends `presence` and the seat stays.

## 19. Two rulings on section 7, 2026-10-12

The conformance suite (`packages/ludo_server/test/protocol_conformance_test.dart`)
walked section 7 end to end and found two places it was silent or not
followed.

### 19.1 A frame that does not parse

Bytes that are not valid UTF-8, text that is not JSON, and JSON whose top
level is not an object all fail the "JSON parse" step of the ladder. The
answer is `BAD_FIELD` with no `re` (the `id` shape step never ran), and the
connection stays open. A binary WebSocket frame is read exactly like a text
frame carrying the same bytes. The server never lets a decode failure end
the read loop without a reply.

### 19.2 `GAME_OVER` is checked before `ROOM_STARTED` and `WRONG_PHASE`

Section 7's table already says it: on a FINISHED room every action other
than `rematch`, `resume`, `leave_room`, `game_log` and `ping` is
`GAME_OVER`. That includes `start_game`, `set_players` and `set_seed`,
which answered `ROOM_STARTED` or `WRONG_PHASE` until this ruling.
`ROOM_STARTED` stays the answer for those three on a PLAYING room.

## 20. A replayed request id, 2026-10-12

Section 1 makes `id` opaque and section 7 never said what a second frame
with an `id` already used means. The conformance suite pinned the
behaviour as found; this section makes it the rule.

The server does not deduplicate `id`s and keeps no reply cache. Every
frame is evaluated on its own against the room as it stands when it
arrives, and its reply carries `re` equal to that frame's `id`, used
before or not. A resent `roll` or `move` is therefore a new intention,
not a retry of the old one.

This is safe because every intention is gated on the turn state: after an
accepted `roll` the seat is in `await_move` and a second `roll` is
`WRONG_PHASE`; after an accepted `move` the turn has passed (`NOT_YOUR_TURN`)
or a bonus roll is owed (`WRONG_PHASE` for a second `move`). The one case
where a resent `roll` is accepted is the case where this seat may roll
again anyway, and the face still comes from the chain.

A client must not resend an intention after a drop. It sends `resume`,
reads the snapshot (section 8), and acts on what it shows. The client in
this repository never resends one.

## 21. The roll queue on the wire, 2026-10-15

**Status: built and live.** Server and client shipped in `c2f64ef`
(PR #110, client v1.10.0, 2026-10-15); every room on both hosts plays
it.

`docs/RULES.md` section 3.2a and `docs/ENGINE_API.md` section 10 are the
rule. Every room plays it; it is not a toggle on the wire, like rule 11a.
`v` stays 1: every change below is an added field or an optional one, and a
client up to v1.8.2 that ignores them still plays a legal, if clumsier,
game (it always spends the default face).

### 21.1 Fields

- `turn` gains `queue: [int]`, the unspent faces in roll order, present in
  `await_roll` and `await_move` (in `await_roll` it may be non-empty: a
  bonus roll owed mid-turn). In `await_move` it also gains
  `legal_by_face: [{"face": int, "tokens": [int]}]`, in first-queued order,
  only faces with a legal token. `value` is `defaultFace` and `legal` its
  tokens, exactly as before for an old client.
- `rolled` gains `queue` and, when the phase after it is `await_move`,
  `legal_by_face`. After a 6 that owes another roll, `legal` is `[]` and a
  `turn` for the same seat in `await_roll` follows (as after an extra roll).
- `move` gains optional `face` (int). Absent: the server spends
  `defaultFace`. Present and not an integer 1..6: `BAD_FIELD`, checked with
  `token`. Not in the queue, or `token` not legal for it: `ILLEGAL_MOVE`.
- `moved` gains `face`, the face spent. `extra_roll` is true exactly when a
  roll is owed after it (a capture or a home arrival; never a spent 6).
- After a `moved` that leaves faces to spend: a `turn` for the same seat in
  `await_move` with the new `queue` and `legal_by_face`. After one that
  leaves only dead faces: `turn_passed` `no_legal_move`, then `turn` for the
  next seat.

### 21.2 Timing

The segment restarts (section 6, `deadline_ms`) on every frame that leaves
the same seat to act: a `rolled` 6 that owes another roll, a `rolled` that
leaves a move pending, a `moved` that owes a roll or leaves faces. On expiry
the timer takes one step (rule 15q), and the step's frames restart the
segment as above. The verify record is unchanged: rolls are still drawn one
per `k`, in order, whoever spends them later.

### 21.3 Rulings of 2026-10-15 (run 91)

21.1 named the fields; these fix where they travel and in what order.

1. **The pushed `turn` frame** gains `phase` (`"await_roll"` or
   `"await_move"`) and `queue` on every frame. In `await_move` it also
   carries `value` (`defaultFace`), `legal` (that face's tokens, ascending)
   and `legal_by_face`. A client that ignores them sees the frame it always
   saw.
2. **The snapshot's `turn` object** gains `queue` in `await_roll` and
   `await_move`, and `legal_by_face` in `await_move`. Its `value` in
   `await_move` is `defaultFace` (the engine's `roll` is always null under
   the queue). In `finished` it carries `queue: []` and no
   `legal_by_face`.
3. **`rolled`**: `queue` is the queue after the roll, `[]` when the roll
   voided or passed the turn. `legal` is the engine's `Rolled.legal`
   (ENGINE_API.md 10.3): the default face's tokens when a move is pending,
   otherwise `[]`.
4. **Frame order for each step**, replacing section 12 for queue rooms:

   | Step | Frames |
   |---|---|
   | roll, a 6 owing another roll | `rolled`, `turn` (same seat, `await_roll`) |
   | roll, a move pending | `rolled` |
   | roll, turn voided or passed | `rolled`, `turn_passed`, `turn` (next seat) |
   | move, a roll owed | `moved` (`extra_roll: true`), `turn` (same seat, `await_roll`) |
   | move, faces left that can move | `moved`, `turn` (same seat, `await_move`) |
   | move, queue empty | `moved`, `turn` (next seat) |
   | move, only dead faces left | `moved`, `turn_passed` `no_legal_move`, `turn` (next seat) |
   | move that wins | `moved`, `game_over` |

   The timer's step (rule 15q) publishes exactly the frames of the same
   step taken by a player.
5. **Every room** is created with the engine's `rollQueue: true`, next to
   `blocks: false` and `homeBonus: true`. Nothing on the wire turns it off.
6. **Old clients (up to v1.9.0).** They read a same-seat `turn` in
   `await_move` as "roll now"; their roll is refused with `WRONG_PHASE` and
   the timer spends the default face. So the queue server goes to
   production only with a client release that reads these fields. Staging
   may run it earlier.

## 22. A step the turn timer takes says so, 2026-10-22

Section 21.3 rule 4 has the timer's step publish exactly the frames of the
same step taken by a player. That left a client unable to tell a player
who looked away that the game played for them. One field is added; rule 4
holds for every other field and for the frame order.

1. **`by`.** `rolled` and `moved` gain an optional field `"by": "timer"`.
   It is present exactly on the frames a turn expiry produces (rules 15,
   15q and 16a) and absent, the key not present at all, on every frame a
   client's `roll` or `move` produced. `"timer"` is its only value; a
   client treats any other value as absent.
2. **Nothing else changes.** `turn_passed`, `turn` and `game_over` carry no
   `by`, whoever caused them. Snapshots (`room` and the answer to
   `resume`) carry no `by`. The verify record is unchanged.
3. **`game_log`.** Section 17 serves each push's data as it was broadcast,
   so a timer step's entry carries `by` and a client step's does not.
4. **Old clients** ignore the field and see the frames they always saw.

## 23. Timer steps survive a resume, 2026-10-23

Section 22 tells a connected client that the timer played. A phone that
was off the socket when it happened (the app in the background, the
process killed, the signal lost) comes back through `resume` into a
snapshot, and section 22 rule 2 keeps `by` out of snapshots. The usual
reason the timer plays a seat is that its player is away, so the snapshot
carries a count.

1. **`timer_steps`.** Every seat object of every snapshot (section 6:
   `room`, and the answer to `resume`) gains `timer_steps`, an integer,
   always present, never negative.
2. **What it counts.** In PLAYING and FINISHED it is the number of
   `rolled` and `moved` frames carrying `by: "timer"` for that seat since
   the later of (a) the `game_started` of the current game and (b) that
   seat's own most recent accepted `roll` or `move`. Each such frame adds
   one when it is published. A timer roll that leaves no legal move adds
   one; the `turn_passed` after it adds nothing. An expiry the server
   declines to act on adds nothing.
3. **What resets it.** An accepted `roll` or `move` sent by the seat's
   own client sets it to 0. `game_started` sets every seat to 0, in the
   first game and in every rematch. A rejected request changes nothing.
   In LOBBY, a rematch LOBBY included, it is 0 for every seat. In
   FINISHED it keeps the value it had at `game_over`.
4. **Nothing else changes.** No frame other than a snapshot carries the
   field. `rolled`, `moved`, `game_log` entries and the verify record are
   byte-identical to section 22. The engine and the golden corpus do not
   hold it: it is room state, not game state.
5. **Old clients** ignore the field.
6. **The client (informative).** On a PLAYING snapshot whose own seat
   has `timer_steps > 0`, the client shows the section 22 notice for its
   own seat; on one with `timer_steps == 0` it drops that notice; when
   the field is absent (an older server) it changes nothing. No notice for
   another seat comes from a snapshot.

## 24. A dead link is noticed, 2026-10-23

Section 8 says the server marks a seat not connected "on any disconnect".
Until now neither end ever probed the socket, so a disconnect was
noticed only when TCP gave up. A phone that walks out of Wi-Fi, switches
to mobile data or loses signal in a lift leaves a half-open socket: its
own screen shows a live table and an enabled die, and the rest of the
room sees it connected, for as long as the operating system takes to time
the connection out (minutes). This section bounds that.

1. **Both ends ping.** The server and the client each send a WebSocket
   ping control frame (RFC 6455 section 5.5.2) every **10 seconds** on
   every open socket, and answer every ping with a pong, which every
   conforming WebSocket implementation already does. These are control
   frames: they are not protocol messages, carry no `v`, `t` or `seq`,
   and do not count toward the section 7 rate limit. The `ping`/`pong`
   messages of sections 4 and 5 are unchanged and unrelated.
2. **A missed pong closes the socket.** A ping not answered by a pong
   within 10 seconds means the peer is gone, and that end closes the
   socket. The peer is presumed unreachable, so no error frame precedes
   this close, and its code is **1001** (going away), the code the
   WebSocket libraries on both ends use for exactly this. It is the one
   exception to section 7.1's "no other code is used": 7.1 governs closes
   for cause, and this is a close for absence.
3. **The bound.** A link that goes dead is closed by each end that is
   still running within 20 seconds (one interval to the next ping, one to
   miss its pong). On the server that close is a disconnect under section
   8 rule 2: the seat is marked not connected and `presence` is pushed to
   the others. On the client it is a lost connection like any other: it
   resumes under section 8 rule 3.
4. **Connecting is bounded too.** A client's attempt to open a socket
   (TCP, TLS and the HTTP upgrade together) that has not completed within
   **10 seconds** is abandoned and counts as a failed attempt; the
   client's retry schedule carries on from there. Without it, a retry
   made while the network is down can wait minutes on one attempt and
   miss the network coming back.
5. **What does not change.** No message, field, error or close code
   other than the 1001 above. A live socket whose peer answers pings
   behaves exactly as before; a seat is never marked not connected while
   its pongs arrive.

## 25. Quick messages, 2026-10-28

Players asked for a way to tease and cheer each other during a game. The
answer is a fixed set of preset lines, sent as ids. There is no free text
on this wire and there will not be: free text needs moderation and is user
content, and nothing in this protocol stores or forwards anything a
player typed except a display name.

1. **Request.** `emote` `{ "emote": string }`, with an `id`. The value is
   one of exactly these twelve ids: `hi`, `good_luck`, `your_move`,
   `nice`, `lucky`, `oops`, `ha_ha`, `revenge`, `coming`, `back_home`,
   `no_way`, `good_game`. The client owns the words in each language; the
   server knows only the ids. An id outside the set, a value that is not a
   string, a missing `emote` key or any other key in `d` is `BAD_FIELD`.
2. **Who and when.** Any seated socket, PLAYING only, whether or not it
   is that seat's turn. Validated in the section 7 order: the blanket
   per-message limit, then no identity on the socket `BAD_SEAT_TOKEN`,
   room gone `NO_SUCH_ROOM`, a seat token that is not in the room
   `BAD_SEAT_TOKEN`, FINISHED `GAME_OVER` (section 19.2 holds), LOBBY
   `WRONG_PHASE`, then the payload (rule 1), then the cadence (rule 3).
3. **Cadence.** Kept per seat, by seat token, in the room, so a resume or
   a second socket does not reset it. An `emote` is admitted only when at
   least 3000 ms have passed since that seat's last admitted `emote` and
   fewer than 10 were admitted from that seat in the 60 000 ms before it.
   Otherwise `RATE_LIMITED`, and the connection stays open. A rejected
   `emote` does not count toward either bound. This bound is a rule of
   the table rather than a flood guard, which is why it runs last, after
   the seat is known; the flood guard is the blanket limit of section 7
   and it still runs first. The server's clock decides, never the
   client's.
4. **Answer.** An admitted `emote` is sent as the push `emote`
   `{ "seat": int, "emote": string }`, `seat` being the sender's seat and
   `emote` the id as received. The sender's socket gets it with `re` set
   to the request's `id`; that copy is the acknowledgement. Every other
   socket attached to the room gets the same `t` and `d` with no `re`.
5. **Not state.** `emote` carries no `seq`, changes nothing in the room
   and is not in the snapshot. A socket that was not attached when it was
   sent never receives it; nothing replays it on `resume`. It is not in
   the `game_log` answer (section 17 rule 2 reads "every push the room
   broadcast for the current game" except `emote`), and it is not in the
   verify record.
6. **Old clients** receive a frame type they do not know and ignore it,
   as section 5's deltas already allow.
7. **What does not change.** Every other message, field, error, close
   code and limit. The section 5 table gains one row on each side and the
   section 7 `GAME_OVER` exception list does not gain `emote`.
8. **Tests this section requires before it is implemented.** In a
   two-seat PLAYING room: an `emote` from seat 1 reaches seat 1 with `re`
   and seat 0 without `re`, both with `{seat: 1, emote: id}` and no `seq`;
   an `emote` sent when it is not the sender's turn is admitted; every
   one of the twelve ids is admitted (advancing the clock between them);
   `BAD_FIELD` for an unknown id, a number, a missing key and an extra
   key; `WRONG_PHASE` in LOBBY; `GAME_OVER` after `game_over`;
   `BAD_SEAT_TOKEN` from a socket with no seat; a second `emote` 2999 ms
   after the first `RATE_LIMITED` and one at 3000 ms admitted; an
   eleventh within 60 000 ms `RATE_LIMITED` even with 3000 ms gaps, and
   admitted again once the oldest of the ten is 60 000 ms old; a rejected
   one does not count (a reject at 1000 ms does not delay the admit at
   3000 ms); the cadence survives a `resume` of that seat on a new
   socket; the connection stays open after `RATE_LIMITED`; the
   `game_log` answer holds no `emote` entry after several were sent; the
   room's `seq` is the same before and after an admitted `emote`.
9. **Amended 2026-10-28 (contract C-485): every state admits `emote`.**
   LOBBY (a rematch LOBBY and a first-game LOBBY alike), PLAYING and
   FINISHED. In the rule 2 ladder the FINISHED `GAME_OVER` and the LOBBY
   `WRONG_PHASE` steps are struck for `emote` and nothing takes their
   place; every other step, rule 1, the cadence of rule 3 (keyed by seat
   token, so it carries over `game_over`, a rematch and `game_started`
   unchanged), rule 4 and rule 5 hold as written. Section 19.2 is
   untouched for every other message. Rule 8's `WRONG_PHASE` and
   `GAME_OVER` cases are replaced by C-485 D3's.

## 26. A seat away for a whole turn plays on 10 seconds, 2026-10-28

Sam's ruling of 2026-10-28, `docs/RULES.md` rule 16c. Until now a table
with one phone gone waited up to 90 seconds (45 for the roll, 45 for the
move) on every one of that seat's turns for as long as the game lasted.

1. **`away` is room state on the server.** Every seat of a PLAYING room
   is either away or not. `game_started` makes every seat not away, in
   the first game and in every rematch. It means nothing in LOBBY or
   FINISHED.
2. **Becoming away.** When a seat's turn begins (the `turn` frame that
   names it after a frame that named another seat, or the opening `turn`
   of a game), the server notes whether the seat is connected. When that
   turn ends (the next `turn` frame names another seat), the seat becomes
   away exactly when it was not connected as the turn began and no
   `resume` reconnected it before the turn ended. A seat on turn alone
   (an extra roll, a six, faces left) is still in the same turn.
3. **The budget.** Every segment (section 6, `deadline_ms`) that starts
   for an away seat has a budget of **10 000 ms**; every other segment
   keeps `rules.turn_seconds * 1000`. The 10 seconds is fixed, is not a
   field of `rules`, and is the same in every room. `deadline_ms` in
   every frame and snapshot is computed against the budget of the
   segment it describes: `max(0, budget - elapsed)`. Rules 15, 15q and 16a
   act on an expired 10 second segment exactly as on a 45 second one, and
   the frames they publish (section 21.3 rule 4, section 22's `by`) are
   unchanged.
4. **The snapshot.** The `turn` object gains `segment_ms`, the budget of
   the segment `deadline_ms` counts down, an integer, present exactly
   when `deadline_ms` is. Seats carry no `away` field. Old clients ignore
   `segment_ms`.
5. **Coming back.** A `resume` that reconnects an away seat (it flips the
   seat from not connected to connected) makes it not away, at once. If
   that seat is on turn and the running segment has a 10 000 ms budget,
   the segment restarts with the full `rules.turn_seconds * 1000` and the
   room pushes a `turn` frame for that seat, in its current phase, with
   the restarted `deadline_ms`, after the `presence` frame, with the next
   `seq`. That `turn` goes to every other socket in the room, like the
   `presence`; the resuming socket gets neither, because its own `room`
   answer is built after both and carries the restarted segment and the
   later `seq`. A resume that reconnects a seat whose running segment is
   already a full one changes nothing about the segment and pushes no
   `turn`. A takeover (section 8 rule 6) flips nothing and changes
   nothing here.
6. **A seat that drops while away** is simply away again after its next
   whole turn under rule 2; a reconnect always clears it.
7. **What does not change.** The engine, the golden corpus, the dice
   chain, the verify record and `timer_steps` (section 23). No new
   message type, error or close code. A seat that left the table
   (section 18) stays seated and disconnected in PLAYING, so rule 2
   applies to it as to any seat that dropped.
8. **Tests this section requires before it is implemented.** On an
   injected clock, in a two-seat and a three-seat PLAYING room:
   - a seat that disconnects while another seat is on turn gets its next
     turn on 45 000 ms segments (roll and move), the timer plays it, and
     its turn after that starts with `deadline_ms` 10 000 and expires at
     10 000 ms, not before (9 999 ms: no action) and not later;
   - while away, a move segment after a timer roll is 10 000 ms too, and
     so is the segment after a six or an extra roll for that seat;
   - a seat that disconnects in the middle of its own turn gets the rest
     of that turn and the whole of its next turn at 45 000 ms, and only
     then 10 000 ms;
   - a seat that reconnects at any point during the turn that would have
     made it away (even if it drops again before the turn ends) is not
     away after it;
   - a seat that is connected and never acts keeps 45 000 ms on every
     turn (rule 16b unchanged);
   - the other seats' segments are 45 000 ms throughout;
   - a `resume` of an away seat between its turns clears it: its next
     turn is 45 000 ms, and no `turn` frame is pushed on the resume;
   - a `resume` of an away seat on turn with a 10 000 ms segment running
     (say 4 000 ms elapsed): the other socket receives `presence`
     (connected true) then `turn` for that seat, same phase, with
     `deadline_ms` 45 000 and consecutive `seq`; the resumer's `room`
     answer has `turn.deadline_ms` 45 000, `turn.segment_ms` 45 000 and
     the `seq` of that `turn`; the segment then expires at 45 000 ms
     after the resume, not at 6 000;
   - a `resume` of a seat on turn whose running segment is 45 000 ms
     (its first away turn) pushes `presence` only and leaves the
     deadline counting down from where it was;
   - the snapshot of a room whose current seat is away shows
     `turn.segment_ms` 10 000 and `turn.deadline_ms` 10 000 minus the
     elapsed time; a present seat's shows 45 000;
   - a rematch starts with no seat away, including one that was away
     when the previous game ended;
   - a two-seat game with one seat dropped before its first turn
     reaches `game_over` on the timer with every one of that seat's
     segments after its first turn at 10 000 ms.

## 27. An app too old for the server, 2026-11-13

Until now nothing on the wire said which build of the app opened a socket,
so the server had no way to turn away an app older than a change it
depends on, and the player of that app would meet a table that misbehaved
or a socket that failed for no reason they could see. Once testers have a
build installed, a build without this section can never be told to
update, so it ships before the closed test's clock starts.

1. **The header.** On the WebSocket upgrade request (the HTTP `GET` that
   carries `Upgrade: websocket`), the Android app sends one header:

       Ludo-Client-Build: <decimal integer>

   The value is the app's Android `versionCode`, the integer Google Play
   orders builds by (`verify.yml` sets it to the commit count). The app
   omits the header when it cannot read its own build or reads a value
   below 1. Apps before this section send nothing. It is not part of any
   frame, so a server that predates this section ignores it, and no
   payload changes: section 4's "unknown key is `BAD_FIELD`" is untouched.

2. **Reading it.** The server reads the header once per upgrade, case
   insensitively as HTTP requires. The build is the header's value when it
   is 1 to 9 ASCII digits (`[0-9]{1,9}`, leading zeros allowed, surrounding
   whitespace trimmed) and its integer value is at least 1; anything else,
   including an absent header, an empty value, a sign, a decimal point, ten
   or more digits, or several comma-joined values, is build `0`.

3. **The minimum.** The server's environment carries `MIN_CLIENT_BUILD`, a
   non-negative decimal integer. Absent or empty means `0`. `0` turns the
   check off: no socket is ever refused under this section. A value that
   is present and not `[0-9]{1,9}` after trimming stops the server at
   start with a line on stderr naming the variable, before the port
   opens; a misconfigured minimum must fail the deploy's health check, not
   silently refuse every player or none.

3a. **Raising the minimum without a restart (2026-12-16).** When the server's
   environment carries `MIN_CLIENT_BUILD_FILE`, the path of a file, the server
   reads that file at start and every 30 seconds. The file holds one number in
   the shape rule 3 gives (surrounding whitespace and a trailing newline
   allowed). The minimum in force is the larger of `MIN_CLIENT_BUILD` and the
   file's number; the file can raise the minimum, never lower it below the
   environment's. A missing or empty file means the environment's value alone.
   A file that cannot be read or holds anything else changes nothing: the
   minimum already in force stays, and one line
   `floor file unusable, keeping min_build=<N>: <reason>` is logged. Each change
   of the minimum is logged as `floor min_build=<N>`. A raised minimum applies
   to sockets accepted from then on and to `GET /app-floor` (section 40) at
   once; sockets already open are not touched. In the deployed container the
   file is `/floor/min_client_build`, mounted read-only from the environment's
   own `floor/` directory beside its `.env`. Write it by replacing it (write a
   temporary file in the same directory, then rename), never in place.
   The same directory carries `latest_client_build` (section 40 rule 8), the
   newest live build, which feeds only the home screen's soft notice.

4. **Refusing.** When the minimum is above `0` and the build is below it,
   the server completes the upgrade, sends exactly one frame,

       { "v": 1, "t": "error", "id": "<server id>",
         "d": { "code": "UPDATE_REQUIRED", "message": "<text>", "min_build": <minimum> } }

   with no `re`, and then closes the socket with close code `4005`
   (section 7.1). The frame is sent before any inbound frame is read. Any
   frame the client sends on that socket is never processed: it creates no
   room, joins and resumes nothing, and counts against no rate limit. The
   refusal is logged as one line,
   `room=- type=- id=- seat=- outcome=UPDATE_REQUIRED build=<build>`.

5. **Every socket says its build.** Every upgrade the server accepts, refused
   or not, is logged as one line `connect build=<build>` before anything
   else happens on it. The build is not personal data; it is how the
   operator knows which builds are still out there before raising the
   minimum. No address, code or name goes on that line.

6. **What the app does.** An unsolicited `error` with code
   `UPDATE_REQUIRED` means this build cannot play on this server. The app
   does not reconnect, automatically or on a retry tap, on that
   controller. It replaces whatever the player was looking at (home after
   create or join, the lobby, the game, the end card) with one screen that
   says the app needs updating and offers one primary action that opens
   the app's Google Play page (`market://details?id=app.fayad.ludo`,
   falling back to `https://play.google.com/store/apps/details?id=app.fayad.ludo`
   when the Play Store app cannot open it), and one quiet action back to
   the home screen. The `market:` page is opened in the Play Store app
   itself (package `com.android.vending`), never through the system's
   chooser: another store on the phone also answers `market:` and does not
   carry the game. `min_build` is not shown to the player.

7. **Raising the minimum is an operator act, and a careful one.** It is a
   line in `/srv/apps/ludo/<env>/.env` and a redeploy. It refuses
   `resume` too, so a game in progress on an older build ends for that
   player: raise it only when the `connect build=` lines show no live
   table on an older build, or when the old build is broken anyway. The
   CI device workflows (`device-smoke.yml`, `screenshots.yml`,
   `device-matrix.yml`) build without `--build-number` and so carry the
   pubspec's build number; a minimum above it on production turns
   device-smoke red until those builds pass a real one.

8. **What does not change.** Every frame, payload, error ordering of
   section 7 and every existing close code. `/health` does not report the
   minimum (it reports no configuration value).

9. **Tests this section requires before it is implemented.**
   - the header parse table of rule 2, each row (absent, empty, `"0"`,
     `"1"`, `"0007"`, `" 42 "`, `"999999999"`, `"1000000000"`, `"-5"`,
     `"4.2"`, `"12,13"`, `"abc"`) to its build;
   - `MIN_CLIENT_BUILD` parse: absent, empty, `"0"`, `"560"` accepted,
     `"abc"`, `"-1"`, `"5.5"` refused;
   - minimum `0`: a socket with no header creates a room as today;
   - minimum `N`: a socket at build `N` and one at `N+1` play as today;
     a socket at `N-1` and one with no header receive exactly one frame,
     the `UPDATE_REQUIRED` error with `min_build` `N` and no `re`, then
     close code `4005`; a `create_room` sent on that socket creates no room
     and gets no answer;
   - the app: the header is sent with the build it read and omitted when
     the build is unknown; on `UPDATE_REQUIRED` the update screen shows in
     English and Arabic from every screen named in rule 6, its primary
     action asks to open the `market:` page then the `https` page when the
     first fails, and no reconnect follows.

## 28. The ruleset of 2026-11-15: the yard release, places played out, an absent seat removed

Sam's notes of 2026-11-15 (X191, X189, X204 in `work/ludo/EXPERIENCE.md` of the ops workspace):
`docs/RULES.md` rules 9r-15r and 33p-39p, `docs/ENGINE_API.md` sections 11 and 12. This section is
how they reach the wire. Nothing in it applies to a room created under the old ruleset.

1. **The switch.** The server environment carries `RULESET`, `2026-10` (absent or empty means
   this) or `2026-11`; any other value stops the server at start with a line on stderr naming the
   variable, as section 27 rule 3. A room takes the server's ruleset when `create_room` is
   answered and keeps it for its life, rematches included. Under `2026-11` the engine config of
   every game in the room has `yardRelease` and `playOut` on (with `rollQueue` and `homeBonus`, as
   today). The snapshot's `rules` gains `"ruleset": "2026-11"`; under `2026-10` the key is absent.
   **Operations:** `RULESET=2026-11` is set in the same `.env` change that raises
   `MIN_CLIENT_BUILD` (section 27) to the first app build that implements this section. A client
   that does not read this section is never seated in a `2026-11` room.

2. **The yard release on the wire.** Under `2026-11`:
   - The `rolled` frame of the roll that grants a release (rule 11r) carries `"release": true`,
     `legal` = the releasable tokens, `queue` as section 21.1 (it holds the drawn face), and no
     `legal_by_face`. On a lapse (rule 14r) it carries `"release": true` and `legal: []`, followed
     by `turn_passed` `no_legal_move` and `turn` for the next seat, as any pass. Every other
     `rolled` frame omits `release`.
   - While a release is owed, the snapshot's `turn` (phase `await_move`) carries `"release": true`,
     `legal` = the releasable tokens, `queue`, no `value`, no `legal_by_face`. Every seat object in
     the snapshot carries `drought`, an integer 0..9 (rule 9r), under `2026-11` only.
   - `move` while a release is owed: `face` must be absent; present with any integer value (0, 9
     and -1 included) is `ILLEGAL_MOVE`; present and not an integer is `BAD_FIELD`, as for any
     move (ruling of 2026-11-16, run 152: the release check comes before the face range check).
     A token that is not releasable is `ILLEGAL_MOVE`. A valid one spends the release.
   - The `moved` frame of a release: `from: -1`, `to: 0`, `captured: []`, `extra_roll: false`,
     `"release": true`, no `face`. Then a `turn` for the same seat in `await_move` when the queued
     face has a legal move, otherwise `turn_passed` `no_legal_move` and `turn` for the next seat.
   - The timer (rule 15r): on expiry with a release owed, the server spends it on the lowest
     releasable token; the `moved` frame carries `by` as section 22.
   - The segment restarts on the releasing `rolled` exactly as on a `rolled` that leaves a move
     pending (section 21.2), and on the release `moved` when it leaves faces.
   - **The verify record** (docs/VERIFY.md section 1.1) gains `"ruleset": "2026-11"` and
     `"releases": [k, ...]`, the roll numbers `k` whose roll granted a release (lapses included),
     ascending; both keys absent under `2026-10`. The fair draw of roll `k` is unchanged and still
     verifies on its own. The page shows, next to each such roll, one line: en "No 6 for 10 rolls
     with every piece at home: one piece comes out (rule 11r)", ar «ما طلع 6 بعشر رميات وكل
     القطع بالبيت: بتطلع قطعة وحدة (القاعدة 11r)».

3. **Places on the wire.** Under `2026-11`:
   - `seat_finished` `{ "seat": int, "place": int }` (with `seq`) is broadcast after the `moved`
     that brings a seat's fourth token home **when the game goes on**; it is followed by `turn` for
     the next playing seat. When that move ends the game, no `seat_finished` is sent: `game_over`
     carries the outcome.
   - `game_over` gains `placings` (seats in place order, the last seat standing included) and
     `retired` (seats in retirement order). `winner` is `placings[0]`. Under `2026-10` both keys are
     absent.
   - The snapshot gains `placings` and `retired` (lists of seats, possibly empty) under `2026-11`.
   - A finished seat stays seated, keeps its socket, receives every frame and is never `turn.seat`.
     Its `roll` and `move` are `NOT_YOUR_TURN`. Its `leave_room` in PLAYING is answered as today
     (section 4: `presence`), and nothing in the game changes.
   - The verify record gains `placings` and `retired` under `2026-11`.

4. **Retiring a seat.** Under `2026-11`, the server applies the engine's `RetireIntention` for a
   playing seat (in `seats`, not in `placings`, not in `retired`) in three cases, each broadcast as
   `seat_retired` `{ "seat": int, "reason": "left"|"absent"|"kicked", "host_seat": int }` (with
   `seq`), followed by what the engine's events say: nothing more, or `turn` for the next playing
   seat (the retired seat was to act), or `game_over` (one playing seat left; it takes the next
   place).
   - **left:** `leave_room` from a playing seat in PLAYING. The leaver's socket gets the same
     `seat_retired` with `re`. This replaces section 4's "the seat remains and is played by the
     timer" for `2026-11` rooms.
   - **absent:** a playing seat whose socket has been down for **120 000 ms** without a break (from
     the moment its `presence` `connected: false` was broadcast; a `resume` that reconnects it ends
     the count; a later drop starts a new one). The check runs with the turn timer sweep (1 s), so
     the retire lands within 121 s. Section 26's 10 s away budget still applies until then.
   - **kicked:** the new client message `kick` `{ "seat": int }`, host only, PLAYING only. The
     target must be a playing seat whose socket is down at that moment. Errors, in this order:
     `NOT_HOST`; state not PLAYING: `WRONG_PHASE` (a lobby kick is a later section, X202); `seat`
     not an int 0..3: `BAD_FIELD`; not a playing seat: `ILLEGAL_MOVE`; its socket is up:
     `NOT_ABSENT` (a new error code). Answered on the host's socket by the broadcast `seat_retired`
     with `re`.
   - A retired seat stays in `seats` (its name is still shown) with its tokens as the engine left
     them (in the yard, or home), `connected` as it is. It may `resume` and watch; it never acts. A
     finished seat is never retired.
   - **The host.** When the retired seat was the host, `host_seat` becomes the lowest seat that is
     still playing, else the lowest seat still connected, else -1; `seat_retired` carries the value
     after the change (changed or not), as `player_left` does (section 18).
   - **At the end.** When `game_over` is sent, every retired seat is freed: one `player_left` per
     retired seat, in retirement order, each with its own `seq`, after `game_over`. A rematch then
     follows section 16 with the seats that are left.
   - Neither `absent` nor `kicked` is ever a strike against anyone (X203, later).

5. **Rate and size.** `kick` counts against the same per-socket message limit as every message.

6. **Tests this section requires before it is implemented** (server, real sockets, fake clock):
   the switch (absent, `2026-10`, `2026-11`, a bad value stops the server); a `2026-11` room's
   snapshot `rules.ruleset`, seats' `drought`, `placings`, `retired`; ten non-6 rolls with every
   token in the yard give `rolled` `release: true` with the releasable `legal`, a `move` with a
   `face` is `ILLEGAL_MOVE`, without one it gives `moved` `release: true` then the right `turn`;
   the lapse; the timer spends a release; the verify record's `releases`; a three-seat game where
   one seat finishes (`seat_finished` then `turn` for the next playing seat), play goes on, the
   finished seat's `roll` is `NOT_YOUR_TURN`, the game ends with `game_over` `placings` of three
   and no second `seat_finished`; a two-seat game ends exactly as under `2026-10` plus `placings`;
   `leave_room` from a playing seat retires it (`reason: left`, `re` to the leaver), with three
   seats play goes on, with two the other wins; an absent seat retired at 120 s and not at
   119.999 s, a resume at 119 s resets the count; `kick` accepted on a dropped seat and each error
   in the stated order; host retired hands `host_seat` on; retired seats freed after `game_over`
   with one `player_left` each; a `2026-10` room on a `2026-11` server is impossible (the ruleset
   is taken at create) and a `2026-10` server is byte-identical to today on the existing suites.

## 29. The next seat waits for the last move to land, 2026-11-16

Sam's note of 2026-11-15 (X192): the turn passes only after the mover's piece has landed (a
captured piece's flight home included), plus about half a second. Server truth stays instant: every
frame goes out when it does today. What changes is when the next seat's clock starts, and when the
next seat's die can be tapped. `bin/game-doctrine.md` 2.4 is the rule this applies: a fixed grace in
the server's turn timer, decided here once, never a client that lags behind the truth. **Under
`2026-11` only** (section 28 rule 1); a `2026-10` room is byte-identical to today.

1. **When a grace applies.** Exactly on a `turn` frame for a seat other than the seat that acted
   last (the turn passed), in a `2026-11` room. Never on a same-seat `turn` (an extra roll, a six
   owed, a queued face), never on the first `turn` after `game_started`.

2. **How long.** `grace_ms` is computed by the server from the frames it sends in the same step,
   before that `turn`:
   - `travel` = for the last `moved` frame of the step, `140 * steps`, plus `360` when its
     `captured` is not empty; `steps` is `to - from` when `from >= 0` and `1` when `from == -1`.
     With no `moved` frame in the step, `travel` = 0.
   - `hold` = `1500` when the step sent `turn_passed` (either reason), otherwise `500`.
   - `grace_ms = travel + hold`. Examples: a 4-square move that passes the turn, 1060; a 6-square
     move that captures, 1700; a roll with no legal move, 1500; a 2-square move that leaves only
     dead faces (`moved`, `turn_passed`, `turn`), 1780; a retire (`seat_retired` then `turn`),
     500; a timer-played move, as any move.
   The constants are the client's `kTokenStepDuration` (140), `kCaptureFlightDuration` (360), the
   no-move hold (1500) and Sam's half second (500). They live in one server file, named once.

3. **On the wire.** That `turn` frame gains `"grace_ms": int` (> 0). Its `deadline_ms` is the full
   segment budget (section 26: 45 000, or 10 000 for an away seat), and the countdown it describes
   starts **after** the grace: the segment expires at `grace_ms + budget` from the frame. While the
   grace runs, the snapshot's `turn` carries `grace_ms` = the grace left (> 0) and `deadline_ms` =
   the full budget; once it has run out, `grace_ms` is absent and `deadline_ms` counts down as
   section 6 says, from the grace's end. A `turn` frame without a grace omits the key. Old clients
   ignore it (they are never seated in a `2026-11` room anyway, section 28 rule 1).

4. **A roll during the grace** is accepted as at any other time: the grace protects the next seat's
   clock, it does not refuse the seat. Its `rolled` starts the next segment as today and ends the
   grace. The client gate (rule 5) is what keeps an honest player from rolling into a moving piece.
   The turn timer sweep never acts on a segment whose grace has not run out.

5. **The client.** On a `turn` frame that passes the turn, the new seat's die stays as it is (not
   pulsing, not tappable for the seat on turn, the countdown ring full and still) until the gate
   opens, then everything that marks the start of a turn happens at that moment: the die pulse,
   `your_turn` (haptic and sound) for my seat, the countdown starting. The gate opens at the
   earlier of (a) the board's move queue empty and every capture flight landed and the no-move hold
   over, plus 500 ms, and (b) `grace_ms` after the frame arrived. Reduced motion shortens (a)
   through its own shorter steps and never removes the 500 ms. A tap on my die before the gate
   opens sends nothing and gives the invalid-tap feedback a disabled die already gives. A resume
   inside a grace opens the gate after the snapshot's `grace_ms`.

6. **Tests this section requires before it is implemented.** Server, real sockets, fake clock:
   each example of rule 2 gives that `grace_ms` on the `turn` frame; no `grace_ms` on a same-seat
   `turn`, on the first `turn`, or in a `2026-10` room (and a `2026-10` room's frames unchanged);
   the timer does not expire a segment at `budget` after the frame and does at `grace_ms + budget`
   (and an away seat's 10 s segment the same way); a snapshot taken 400 ms into a 1060 ms grace
   shows `grace_ms` 660 and the full `deadline_ms`, one taken after the grace shows no `grace_ms`
   and a counting `deadline_ms`; a roll at 200 ms into the grace is accepted and its `rolled`
   restarts the segment. Client, fake transport: after a 6-square capture that passes the turn to
   my seat, my die is not tappable and `your_turn` has not fired until the flight lands plus
   500 ms, then it fires once and a tap sends one `roll`; the gate never opens later than
   `grace_ms`; reduced motion; a resume with `grace_ms` in the snapshot; the opponent's die pulse
   follows the same gate; en and ar.

7. **Rulings of 2026-11-16 (run 152), from the tests' questions.**
   - "The seat that acted last" in rule 1 means the seat whose turn just ended, whether it acted or
     was retired: a retire of the seat on turn gives the next seat a grace (rule 2: 500).
   - A retire of a seat not on turn sends no `turn`, and a grace already running is untouched.
   - Every `game_started` counts, a rematch's included: its first `turn` has no grace.
   - `seat_finished` between `moved` and `turn` changes neither `travel` nor `hold`.
   - `turn_passed` `three_sixes` with no `moved` in the step: `grace_ms` = 1500.
   - The grace has run out at exactly `grace_ms` after the frame (the key is then absent, never 0);
     the segment expires at exactly `grace_ms + budget`, as section 26 counts 10 000 and not 9 999.
   - Section 26 rule 5 inside a grace (an away seat on turn resumes while its grace runs): the
     pushed `turn` carries `grace_ms` = the grace left, and the restarted full segment counts from
     the grace's end. Outside a grace, rule 5 is unchanged.

## 30. The ruleset of 2026-12: the shared release, 2026-11-19

Sam's ruling of 2026-11-19 (X211): `docs/RULES.md` rules 16s-20s,
`docs/ENGINE_API.md` section 13. Nothing here applies to a room created under
an older ruleset.

1. **The switch.** `RULESET` accepts `2026-12` besides `2026-10` and `2026-11`
   (section 28 rule 1; any other value still stops the server at start). A
   `2026-12` room plays everything `2026-11` does (section 28, section 29) and
   the engine config also has `sharedRelease` on. The snapshot's `rules.ruleset`
   is `"2026-12"`. **Operations:** `RULESET=2026-12` is set in the same `.env`
   change that raises `MIN_CLIENT_BUILD` (section 27) to the first build that
   implements this section.
2. **The offer.** The `rolled` frame of the roll that brings the drought to 10
   carries `"release": true` and `"offer": true` when a token can be released:
   `legal` = the releasable tokens, `queue` (the drawn face), no `legal_by_face`.
   A lapse carries `"release": true` and `legal: []` with no `offer`, followed by
   `turn_passed` `no_legal_move` and `turn` for the next seat. While an offer is
   pending the snapshot's `turn` carries `"release": true` and `"offer": true`
   as section 28 rule 2 describes, `await_move`.
3. **Taking it** is `move` without `face` on a releasable token, as section 28
   rule 2. The `moved` frame is as there. It is then followed by
   `sixes_granted` `{ "seats": [int, ...], "seq": int }` (the other playing seats,
   ascending; omitted when none), then `turn_passed` `{ "reason": "released" }`
   and `turn` for the next seat. The queued drawn face is not offered again.
4. **Declining** is the new client message `decline_release` `{}`. Errors in
   this order: the same checks and order as `roll` (section 7: unknown room, not seated, `GAME_OVER`, `ROOM_STARTED`), then `NOT_YOUR_TURN`;
   no offer pending (including every ruleset below `2026-12`): `WRONG_PHASE`.
   Answered by the broadcast `release_declined` `{ "seat": int, "seq": int }`
   (the declining socket also gets `re`), then `turn_passed` `no_legal_move` and
   `turn` for the next seat.
5. **Banked sixes.** The `turn` frame of a seat that has banked sixes, in
   `await_roll`, carries `"banked": n` (n >= 1) and `queue` holding n sixes
   (plus whatever else the queue holds); every seat object in the snapshot
   carries `banked`, an integer 0..3, under `2026-12` only: the sixes granted and
   **not yet queued**, so it is 0 for a seat whose turn has begun (the sixes are
   then in `queue`) and it moves to the queue, never twice. The snapshot's `turn`
   object carries no `banked`; after a resume a queue of sixes in `await_roll`
   before the seat's first roll is the banked six. As in rule 11q the seat rolls
   first, then spends: `move` in `await_roll` is `WRONG_PHASE` as ever. A banked
   six is spent with `move` and `face: 6` like any queued 6, is never a `rolled`
   frame, and has no `k`.
6. **The timer.** On expiry of an offer the server takes the release on the
   lowest releasable token (`moved` carries `by` as section 22). The segment
   restarts on the offering `rolled` and on a `turn` that follows as ever.
7. **The verify record** (docs/VERIFY.md section 1.1) gains, under `2026-12`
   only: `"ruleset": "2026-12"`, `"releases": [k, ...]` (every roll that raised
   an offer or a lapse), `"declined": [k, ...]` (the offers declined; the
   timer never declines), `"lapsed": [k, ...]` (the releases that were a lapse) and `"grants": [{ "k": int, "seats": [int, ...] }, ...]`
   (for a taken release, the roll number and the seats granted a six). The fair
   draw of each roll `k` is unchanged and verifies alone. The page shows, next
   to each such roll, one line: en "No 6 for 10 rolls with every piece at home:
   one piece comes out and the turn ends. Everyone else gets a six." / "... the
   player kept the piece in the yard." (declined), ar «ما طلع 6 بعشر رميات
   وكل القطع بالبيت: بتطلع قطعة ويخلص دوره، وكل واحد تاني بياخد 6.» / «... فضّل
   يبقي القطع بالبيت.».
   A roll in `releases` whose offer found no piece to release (a lapse) gets, in
   the same place, en "No 6 for 10 rolls with every piece at home, but no piece
   could come out: the turn passes." / ar «ما طلع 6 بعشر رميات وكل القطع بالبيت،
   بس ما قدرت تطلع ولا قطعة: الدور بيعدّي.». An offer that ends unanswered
   because its seat left, was retired or was kicked has no line.
8. **Tests this section requires** (server, real sockets, fake clock): the
   switch (`2026-12` accepted, a `2026-11` room unaffected); ten non-6 rolls give
   `rolled` `offer: true`; `move` takes it and the order of frames is `moved`,
   `sixes_granted`, `turn_passed` `released`, `turn` with `banked: 1` for each
   other seat; the taking seat does not roll again; `decline_release` gives
   `release_declined` then the pass, the drought is 9 so the next non-6 offers
   again; `decline_release` is `WRONG_PHASE` with no offer and `NOT_YOUR_TURN` out
   of turn; the timer takes the offer; the lapse banks nothing; three seats:
   both others are granted and a finished seat is not; the banked six sits in the
   next turn's queue and spends on a release; the verify record's three keys.

## 31. Room link ids, guest approval and the lobby kick, 2026-11-20

Contract for X202, stage A. Short codes (X197), the strike ladder (X203) and
the flag (X200) are a later stage and nothing here depends on them. Needs
`MIN_CLIENT_BUILD` raised on release: the link format changes.

1. **The link id.** Every room gets one `link_id` at creation: the creation
   time in whole seconds since the epoch in base 36 lowercase, a `-`, then six
   random characters of `[a-z0-9]` from the CSPRNG (example `t5k2q9a-x7m3pd`).
   The time part makes it unique for the life of the server's process
   history, the random part makes it unguessable. It is never reused and is
   never derived from the room code; the code never appears in a link. The
   server keeps a map link id to room for as long as the room lives.
   Room links are `https://<host>/r/<link_id>`. The snapshot (section 6)
   gains `link_id` (string) and `guest_approval` (bool), and each seat gains
   `via`: `"host"` for the creating seat, `"link"` or `"code"` for the others,
   `"approved"` for a seat a knock was accepted for. A seat keeps its `via`
   across a resume and a rematch.
2. **`join_room` takes one of two keys.** `d` is `{ "name": string,
   "code": string }` (a typed code, as today) or `{ "name": string, "link":
   string }` (a tapped link). Both or neither is `BAD_FIELD`. `install`
   (optional, 16 to 64 characters of `[A-Za-z0-9_-]`, a random id the app
   makes on first launch and keeps) may ride on either shape; a wrong shape is
   `BAD_FIELD`. An unknown `link` is `NO_SUCH_ROOM`, identical for a finished
   or reaped room and for garbage, so link ids cannot be probed. A `link`
   join seats at once whatever `guest_approval` says, exactly as a code join
   does today.
3. **A typed code with approval on knocks.** When `guest_approval` is true, a
   `join_room` by `code` that would otherwise succeed (room in LOBBY, a free
   seat) does not seat the caller. It is answered by `knock_pending`
   `{ "knock_id": string, "expires_ms": 60000 }` on that socket (no `seq`), and
   the room's host socket gets `knock` `{ "knock_id", "name", "expires_ms" }`
   with `seq`. Every other seated socket gets the same `seq` through a
   `room` snapshot as ever; the snapshot gains `knocks`: `[{ "knock_id",
   "name", "expires_ms" }]` (the open ones, empty when none), shown to the
   host only (other seats see `[]`). `NO_SUCH_ROOM`, `ROOM_STARTED` and
   `ROOM_FULL` come before a knock is made. Limits: one open knock per
   socket (a second `join_room` from it is `RATE_LIMITED`), at most 3 open
   knocks per room (a fourth is `TOO_MANY_KNOCKS`). `install` is required on
   a knock only in that a socket without one can still knock but cannot be
   barred (item 7).
4. **`answer_knock`** `{ "knock_id": string, "accept": bool }`, host only,
   LOBBY only. Unknown or already closed id: `NO_SUCH_KNOCK`. Accept seats the
   knocker on the lowest free seat (`via: "approved"`): that socket gets
   `seat_assigned` then `room`, everyone else `player_joined`. If no seat is
   free any more the knock closes `full` and the knocker gets `ROOM_FULL`.
   Reject closes it `rejected`. 60 seconds without an answer closes it
   `timeout` on the server clock. Every close sends `knock_closed`
   `{ "knock_id", "outcome": "accepted"|"rejected"|"timeout"|"full"|
   "withdrawn"|"switched_off" }` with `seq` to the host and `knock_failed`
   `{ "knock_id", "outcome" }` (no `seq`) to the knocker, which then holds no
   seat. `withdrawn` is the knocker's socket closing or sending `leave_room`.
   A rejected or timed-out knocker, identified by `install` when present and
   otherwise by IP, cannot knock that room again: `KNOCK_REFUSED`. The bar
   lives in the room's memory and ends with the room.
5. **`set_guest_approval`** `{ "enabled": bool }`, host only, any state of a
   live room. Default false at creation and unchanged by a rematch. Answered
   by `room`, broadcast with `seq`. Switching it off while knocks are open
   seats them in the order they arrived, up to the free seats (`via:
   "approved"`, outcome `accepted`); the rest close `switched_off` and the
   knocker gets `ROOM_FULL`. Switching it on leaves seated players seated.
6. **The lobby kick.** `kick` `{ "seat": int }` from the host in LOBBY (it
   was `WRONG_PHASE` before): the host's own seat is `ILLEGAL_MOVE`, an empty
   seat `ILLEGAL_MOVE`, a non-host caller `NOT_HOST`. The kicked seat is freed
   as by `leave_room`; the room gets `player_left`; the kicked socket gets
   `kicked` `{ }` (no `seq`) and holds no seat afterwards, its seat token dead
   (`resume` answers `BAD_SEAT_TOKEN`). Section 28's PLAYING kick is unchanged.
7. **Bars.** A kicked seat, identified by its `install` when it sent one
   (otherwise by IP), cannot take a seat in that room again by `link` or
   `code`: `join_room` answers `KICKED`. A knock refused or timed out bars only
   the typed-code path (item 4). The set holds a SHA-256 of the `install`
   string or the IP, in the room's memory only; it is never written to a log,
   a file or a frame, and ends with the room. Neither a lobby kick nor a
   refusal is a strike for anything (X203 is later).
8. **New errors:** `TOO_MANY_KNOCKS`, `NO_SUCH_KNOCK`, `KNOCK_REFUSED`,
   `KICKED`. They are added to the table in section 7.
9. **Web.** `GET /r/<id>`: a live `link_id` serves the invite page as today
   (the page carries the link id, not a code). Anything else, a finished room,
   a reaped room, a former code, garbage, serves the existing "this game has
   ended" page with the same status as an unknown code serves today, and
   never a room. `assetlinks.json` and the App Link host are unchanged. The
   old `/r/<CODE>` is no longer a room link: a six-character code there is
   an unknown id.
10. **Tests this section requires** (server, real sockets, fake clock): link
    id shape and uniqueness over 2000 creations; link join seats with approval
    on and off; code join seats at once with approval off (`via: "code"`) and
    knocks with it on; unknown, finished and reaped link = `NO_SUCH_ROOM`;
    both keys or neither = `BAD_FIELD`; accept, reject, timeout at 59.999 and
    60 s, `full`, `withdrawn`, `switched_off` in arrival order, 4th knock =
    `TOO_MANY_KNOCKS`, second knock from one socket = `RATE_LIMITED`;
    `answer_knock` by a non-host = `NOT_HOST`, in PLAYING = `WRONG_PHASE`;
    rejected installer and rejected IP-only knocker both `KNOCK_REFUSED` but
    both may still use the link; lobby kick frees the seat, kicked socket gets
    `kicked`, old token `BAD_SEAT_TOKEN`, rejoin by link and by code =
    `KICKED`, a second player on the kicked IP with a different `install` is
    NOT barred; host kicking self `ILLEGAL_MOVE`; the snapshot's `knocks` is
    empty for a non-host; a rematch keeps `guest_approval`, `link_id` and each
    `via`; the `/r/<id>` routes; a resume of a seat after its knock was
    accepted.
11. **Rulings of 2026-11-20 (master, from the test hand's questions).**
    (a) Knocks are expired by the same one-second sweep as turn timers
    (`runTurnExpiryOnce`), on the injected clock. (b) A `link` join to a
    FINISHED room, reaped or not, is `NO_SUCH_ROOM`; to a PLAYING room it is
    `ROOM_STARTED` as a code join is. The web page for a FINISHED room's id is
    the ended page. (c) The ended page: an id of the link shape
    (`[0-9a-z]{4,10}-[0-9a-z]{6}`) that is not live (ended, expired, or never
    created) answers 200 with the ended-game page ("This game is no longer
    open" / "Ask your friend for a new link.", and in Arabic
    «هاللعبة ما عادت مفتوحة» / «اطلب من صاحبك رابط جديد.»), keeping the Play
    Store button and home link and never echoing the id; anything not of that
    shape answers 404 with the cut-off invite page ("This invite link looks
    cut off") as before.
    (d) An accepted knocker gets `seat_assigned` and `room` and no
    `knock_failed`; every other close sends it. (e) A knock stays open until it is answered, withdrawn or times out, even
    if the last seat fills meanwhile (accepting it then closes it `full`).
    `start_game` closes every knock still open, outcome `full`. (e2) The lobby
    kick is not a ruleset matter: it works on every ruleset; only the PLAYING
    kick of section 28 stays gated by ruleset. (e3) The `kick` payload ladder in
    LOBBY is: NOT_HOST, then `seat` an int 0..3 and no other key (`BAD_FIELD`),
    then `ILLEGAL_MOVE` for the host's own or an empty seat.
    (f) Two rooms created in the same
    second never share a `link_id`: the server redraws the random part on a
    collision with a live id. (g) `expires_ms` in the snapshot's `knocks` is the
    time remaining, 1..60000.
12. **Rulings of 2026-11-20, second review.** (a) A socket holding an open knock
    that sends `create_room` or `resume` closes that knock `withdrawn` first
    (host gets `knock_closed`, with `seq`), so an accept can never re-home a
    socket that has moved on. (b) When a room is reaped with knocks open, each
    knocker gets `knock_failed` outcome `timeout` and its pending state is
    cleared; nobody is barred. (c) `publishKnockEvents` for one event failing
    must not stop the events after it. (d) Issued link ids are remembered only
    as long as they could collide: ids whose time part is older than 2 seconds
    are dropped from the issued set (the live map still holds live ones).
    Open work, not in this contract: the invite page still calls the link id a
    room code (order 683).

## 32. Short room codes and the strike ladder, 2026-11-22

Contract for X197 and X203, server side. It changes section 2's room code
and section 7's limits; section 31 stands except where item 9 below says
otherwise. Needs `MIN_CLIENT_BUILD` raised on release: an older app cannot
type a code shorter than six characters.

1. **The code alphabet.** 33 symbols, `0123456789ABCDEFGHJKMNPQRSTUVWXYZ`:
   the digits and the letters without `I`, `L` and `O`. A code is a numeral in
   that alphabet, most significant symbol first, with no leading `0` except
   the one-symbol code `0` itself. So the codes in order are `0` .. `Z` (33
   codes), then `10` .. `ZZ`, then `100` and so on.
2. **The lowest free code.** `create_room` gets the lowest code in that order
   that no live room holds and that is not resting (item 3). The first 33 rooms
   alive at one time get one symbol each. This replaces section 2's random
   draw: the code is a label a person can say, and the link (section 31) is
   the capability that cannot be guessed.
3. **Rest.** A code is freed when its room is reaped and rests 10 minutes on
   the server clock before it can be handed out again. This replaces the
   24-hour quarantine. Link ids are still never reused, so an old link never
   reaches a new room whatever happens to the code.
4. **Folding.** The server folds every `code` it receives before the lookup:
   surrounding whitespace dropped, letters upper-cased, `O` read as `0`, `I`
   and `L` read as `1`. A code that is then not 1 to 6 symbols of the alphabet
   still goes to the lookup and still answers `NO_SUCH_ROOM` (section 7: shape
   is never told apart from absence). `room` and `seat_assigned` frames carry
   the code in its canonical form.
5. **The typed-code limit.** Every `join_room` that carries `code` counts
   against a second per-IP window: 20 per 10 minutes. The 21st answers
   `RATE_LIMITED` and is not counted. This sits after payload validation and
   before the ban check (item 8). A `link` join and a `resume` do not count
   here. Section 7's 20 per minute for `join_room` and `resume` stays as it is.
6. **`install` on `create_room` and on a code join.** `create_room` takes the
   optional `install` with section 31 item 2's shape. A `join_room` by `code`
   now requires it: missing is `BAD_FIELD`. A `link` join keeps it optional.
7. **Strikes.** A strike is recorded against the `install` of the person
   struck, at the moment of one of exactly two events:
   (a) the host answers a knock with `accept: false`;
   (b) the host's lobby kick (section 31 item 6) removes a seat whose `via` is
   `"code"` or `"approved"`.
   Nothing else is a strike: a knock that times out, is withdrawn, closes
   `full` or `switched_off`; a kick of a `"link"` seat; section 28's PLAYING
   kick; the absent-seat removal. Each strike records the striking host's key:
   the keyed hash (item 11) of the host's `install` when its `create_room`
   carried one, else of the host's IP.
8. **The ladder.** A device record holds a `level` (0 to 4), the strikes since
   the record's `counted_from`, and `ban_until`. The count is the number of
   DISTINCT host keys among the strikes at or after `counted_from`; two strikes
   from one host inside one step count once. At level 0, `counted_from` is now
   minus 30 days (old strikes age out). A ban fires when the count reaches:
   level 0: 6 -> 24 hours, level becomes 1;
   level 1: 3 -> 7 days, level 2;
   level 2: 3 -> 30 days, level 3;
   level 3: 5 -> 730 days, level 4;
   level 4: 5 -> 730 days, stays 4.
   When a ban fires: `ban_until` = now + its length, `counted_from` = now, the
   strike list is emptied. A record above level 0 whose last strike (or last
   ban start, when no strike follows it) is more than 365 days old drops to
   level 0 with no strikes. A level-0 record with no strike inside 30 days is
   deleted.
9. **What a ban does.** It stops typed codes and nothing else. While the
   device's `ban_until` is ahead of the server clock, or while the IP is
   blocked (item 10), every `join_room` by `code` from it answers
   `CODE_BANNED`, whether the room exists or not, whether approval is on or
   off, and before the lookup. `link` joins, `resume`, `create_room` and play
   are untouched. Section 31's in-room bars are unchanged and separate.
10. **The IP block.** When a ban fires, the IP of the struck socket gets a
    block of the same length capped at 24 hours. The IP is held, as a keyed
    hash, only while its block runs, then deleted.
11. **Keys and storage.** Every install and IP held by this section is held as
    HMAC-SHA256 under `LUDO_STRIKE_SALT` (an `.env` secret, at least 32
    characters), lower-case hex. Nothing else about the person is kept: no
    name, no room, no code. The store is the file `strikes.json` in
    `LUDO_STRIKE_DIR`, loaded at start and rewritten whole (temporary file,
    then rename) after every change. `LUDO_STRIKE_DIR` set without a valid
    salt: the server refuses to start and says which variable is wrong. An
    existing file that does not parse is renamed `strikes.json.bad-<epoch ms>`,
    logged at error level, and the server starts with an empty store. Neither
    variable set (tests, a laptop): an in-memory store with a random salt per
    process. A hash, an IP or an install never appears in a log line or a
    frame; the log says `strike`, `ban` with the level and length only.
    Housekeeping (item 8's ageing, item 10's deletes) rides the existing
    one-second sweep on the injected clock.
12. **Telling the person.** `CODE_BANNED` is a new error. Its frame carries,
    besides `code` and `message`, `ban`: `{ "scope": "device"|"network",
    "until_ms": int (epoch ms), "level": int, "next_ms": int }`. `scope` is
    `"device"` when the device's own ban is the reason (it wins when both
    apply), `"network"` for an IP block alone. `level` is the device's level
    (0 for a network-only block). `next_ms` is the length of the ban the
    device's next step would give (level 1 -> 7 days, 2 -> 30 days, 3 and 4 ->
    730 days; 0 for a network-only block). When a strike makes a ban fire, the
    struck socket's `knock_failed` (outcome `rejected`) or `kicked` frame
    carries the same `ban` object, so the warning is shown at once, not only
    at the next try. Neither frame carries `ban` otherwise.
13. **Web and privacy.** The invite page and the ended page show the code in
    canonical form where they show one. The privacy page gains, in both
    languages it already serves: a random app install id is sent to the game
    server; it is kept, only as a keyed hash, when a host rejects or removes a
    player who joined by typed code, together with the time and a keyed hash
    standing for that host, to stop people who keep entering strangers' rooms;
    such a record is deleted 30 days after the last strike, or 12 months after
    the last ban; an IP address is kept, as a keyed hash, only for the length
    of a block, at most 24 hours.
14. **Tests this section requires** (server, real sockets, fake clock, temp
    directories): the code order `0`..`Z`, `10` after the 33rd live room, the
    lowest free after a middle room is reaped AND its rest ends (not before);
    folding (`o`, ` 0 `, `i`, `l`, lower case) reaches the room; malformed and
    absent both `NO_SUCH_ROOM`; the 21st typed code in 10 minutes from one IP
    `RATE_LIMITED`, the next window admitted, link joins not counted; code join
    without `install` `BAD_FIELD`; each strike source and each non-strike event
    of item 7; the ladder at every step with distinct and repeated hosts (5
    distinct = no ban, 6th = 24 h; then 3 = 7 days; 3 = 30 days; 5 = 730 days;
    level 4 again 730 days); level-0 ageing at 30 days; the 365-day reset;
    `CODE_BANNED` with each `ban` field, before the lookup, approval on and off;
    a banned device still joins by link and still creates; the IP block hits a
    second install on the same IP, ends at 24 hours even for a 7-day device ban,
    and the hash is gone after it; `ban` on the `knock_failed` and `kicked`
    frame that fired a ban and absent otherwise; the store survives a restart
    (new registry over the same directory), a corrupt file is renamed and the
    server starts, a set dir without a salt refuses to start; no hash, IP or
    install in captured log output; the simulator's `--scenario all` passes
    locally.
15. **Rulings of 2026-11-23 (master, from the pre-review).** (a) Distinct hosts are
    counted by the host's IP, not by its `install`: each strike records the keyed
    hash of the host's IP, and item 8's count is the number of distinct host IP
    keys. A strike whose host IP equals the struck socket's IP is not recorded.
    An install string is free to invent; six rooms from six places is not. (b) A
    record keeps one strike per host IP key (the latest), at most 16 strikes; the
    store keeps at most 100000 records and drops the oldest level-0 record first.
    (c) The 365-day reset runs from the later of the last strike and the end of
    the last ban (`ban_until`), never from the ban's start. (d) Folding touches
    ASCII only: any other character stays as typed (and the lookup answers
    `NO_SUCH_ROOM`). (e) Any failure to read, create or write in
    `LUDO_STRIKE_DIR` at start exits 64 with one line naming the path; a salt
    with whitespace is refused like a short one; the temporary file name is
    unique per write.

## 33. Open rooms, the waiting line, join routes and the host's kick, 2026-11-24

Contract for Sam's notes of 2026-11-24 (X221, X224, X229, X204 as amended). Sections 28, 31 and 32
stand except where an item below says otherwise. Needs `MIN_CLIENT_BUILD` raised on release.

1. **An open room.** `create_room` takes the optional `open` (bool; absent means false; not a bool is
   `BAD_FIELD`). The snapshot gains `open` (bool) on every room. An open room is one the server may
   seat strangers in from the waiting line (item 3). Nothing else about it differs: its code and its
   link work as on any room, and `guest_approval` still governs typed codes only. `open` is fixed at
   creation and is unchanged by a rematch; the only thing that clears it is a computer seat
   (section 34).
2. **Matchable.** A room is matchable when all of these hold: `open` is true; the state is LOBBY
   (a rematch LOBBY counts); it has a free seat; it holds no computer seat; the host seat's socket is
   connected. Matchable rooms are ordered by creation time, oldest first.
3. **`find_game`** `{ "name": string, "install": string }`. `name` as section 4. `install` is
   required, with section 31 item 2's shape; missing or malformed is `BAD_FIELD`. The socket must
   hold no seat (`ALREADY_SEATED`, a new error, when it does); an open knock from it is closed
   `withdrawn` first, as `create_room` does (section 31 item 12a). It counts against the per-IP
   `join_room` limit of section 7 (20 per minute, `RATE_LIMITED`) and never against the typed-code
   window of section 32 item 5. A ban (section 32 item 9) does not touch it.
   - When a matchable room exists that does not bar this device (item 7), the caller is seated in
     the first such room at once, on its lowest free seat, `via: "public"`: the caller gets
     `seat_assigned` then `room` (with `re`), the room gets `player_joined`, exactly as a link join.
   - Otherwise the caller joins the waiting line and is answered by `queued`
     `{ "ticket": string, "position": int }` with `re`, no `seq`. `ticket` is 22 characters of
     base64url from the CSPRNG. `position` is 1 for the head of the line.
4. **The line.** One line per server, first come first served. Whenever a room becomes matchable or
   a matchable room gains a free seat (a create, a leave, a kick, a `set_players` raise, a host
   reconnect), and after every `find_game` and every line change, the server seats waiting tickets
   from the head while a matchable room that does not bar the ticket exists. A ticket barred from
   every matchable room stays where it is and does not hold up those behind it. The seated socket
   gets `seat_assigned` then `room`, neither with `re`. Every ticket whose position changed gets a
   fresh `queued` (same ticket, new `position`, no `re`).
   - **Two strangers and no room.** When the line holds two or more attached tickets and no
     matchable room exists for the head, the server creates a room for the head ticket: `players` 4,
     `open` true, default rules, the head as host (`via: "host"`). The head gets `seat_assigned` then
     `room`; the seating pass then runs again, which seats the next tickets in it. That room is
     created by the same code path as `create_room` (its code, link id, chain and rate rules), except
     that it does not count against the per-IP room creation limit.
   - **A dropped socket.** A ticket whose socket closes stays in the line, detached, for 30 000 ms on
     the server clock. A detached ticket is never seated and never counted for the two-strangers
     rule; those behind it are served past it. `find_game` carrying `"ticket": string` (with `name`
     and `install` as above) from a new socket re-attaches that ticket in its old place when it is
     still held and its `install` matches; an unknown, expired or mismatched ticket is treated as a
     fresh `find_game` (a new ticket at the tail). After 30 000 ms detached the ticket is dropped.
     Expiry rides the one-second sweep on the injected clock.
   - **Leaving the line.** `cancel_find` `{ }` drops the caller's ticket and is answered by
     `find_cancelled` `{ }` with `re` (also when the caller held none). `create_room`, `join_room`,
     `resume`, `play_computer` and a second `find_game` from a queued socket drop its ticket first.
   - A queued socket holds no seat: `roll`, `move` and every in-room message from it answer as from
     any seatless socket.
5. **The route a seat came by.** `via` (section 31 item 1) gains `"public"`, for a seat given from
   the line or by the first branch of item 3, and `"bot"` (section 34). A seat keeps its `via`
   across a resume and a rematch.
6. **Strikes, replacing section 32 item 7.** A strike is recorded only when the room's `open` is
   false at that moment and one of these happens:
   (a) the host answers a knock with `accept: false`;
   (b) the host's `kick`, in LOBBY or in PLAYING (item 8), removes a seat whose `via` is `"code"` or
   `"approved"`.
   Nothing else is a strike, and in particular: anything at all in a room whose `open` is true; a
   kick of a `"public"`, `"link"` or `"bot"` seat anywhere; a timed out, withdrawn, `full` or
   `switched_off` knock; the absent-seat removal; a `leave_room`. Section 32 items 8 to 12 and 15
   are unchanged. (A room that was open and lost the flag to a computer seat is not open.)
7. **Bars.** Section 31 item 7 stands and covers the new route: a device barred from a room (its
   `install` hash, else its IP hash) is never seated in that room from the line. A kick in PLAYING
   (item 8) adds the same bar as a lobby kick.
8. **The host's kick in PLAYING, replacing section 28 item 4's `kicked` case.** `kick`
   `{ "seat": int }` from the host in PLAYING removes any playing seat, connected or not. The
   ladder: `NOT_HOST`; `seat` an int 0..3 and no other key (`BAD_FIELD`); the host's own seat, an
   empty seat, a finished seat or a retired seat `ILLEGAL_MOVE`. `NOT_ABSENT` is no longer sent.
   Under `2026-10` the PLAYING kick stays `BAD_TYPE` as today (`kick` is an unknown type there,
   section 31 item 11 (e2)). On acceptance: the room gets
   `seat_retired` `{ "seat", "reason": "kicked", "host_seat" }` (with `re` on the host's copy) and
   what section 28 item 4 says follows a retire; the kicked seat's socket, when it has one, first
   gets that `seat_retired`, then `kicked` `{ }` (no `seq`; with `ban` when item 6 fired a ban,
   section 32 item 12) and holds no seat afterwards. The seat's token is dead from that moment:
   `resume` answers `BAD_SEAT_TOKEN`. The seat stays in `seats` as any retired seat does until
   `game_over` frees it. A computer seat can be kicked the same way.
9. **Tests this section requires** (server, real sockets, fake clock): `open` absent, true, false
   and a non-bool; the snapshot's `open`; a rematch keeps it; `find_game` seats at once in the
   oldest matchable room and skips a friends-only room, a PLAYING room, a full room, a room whose
   host socket is down and a room with a computer seat; `via: "public"` on that seat and after its
   resume; `find_game` without `install` and with a seated socket; the line in order over three
   tickets (the head and the second detached, the third attached at `position` 3) and one new open
   room: the third is seated past the two detached tickets, which keep their places; `queued` re-sent
   on every position change (a detached ticket ahead expiring, a cancel) and not otherwise. At rest
   the line never holds two ATTACHED tickets: two attached strangers are always a room (item 4); the two-strangers
   room (host is the head, `players` 4, `open` true, the second ticket seated in it, a third and a
   fourth too, a fifth stays queued until a seat frees); a single ticket alone creates nothing;
   `cancel_find` with and without a ticket; a detached ticket is passed over, re-attached by
   `ticket` inside 30 000 ms into its old place, treated as new at 30 000 ms, and with a wrong
   `install`; a queued socket that sends `create_room` leaves the line; a device kicked from an
   open room is not seated in it again from the line but is seated in the next one; the per-IP
   limit; item 6 as a table (each of the two strike events in a friends-only room strikes; the same
   two in an open room do not; a `"public"` seat kicked by six hosts on six IPs is not banned; a
   `"code"` seat refused in six friends-only rooms by six host IPs gets the 24-hour ban); the
   PLAYING kick of a connected seat, of a dropped seat, of the host itself, of a finished seat, by
   a non-host, under `2026-10`; the kicked socket's frames in order, its dead token, its bar by link,
   by code and from the line; the game going on with three seats and ending with two; the
   simulator's `--scenario all` still passes.

## 34. Computer seats, 2026-11-24

Contract for X222 and X225. A computer seat is a seat the server plays. It never has a socket.

1. **In the snapshot.** A computer seat's object carries `"bot": int` (1..6, which of six fixed
   characters it is), `via: "bot"`, `connected: true`, and `name`, the character's English name:
   1 `Zuzu`, 2 `Nono`, 3 `Kiko`, 4 `Bobo`, 5 `Tutu`, 6 `Mimi`. A human seat has no `bot` key. The
   characters in one room are distinct, drawn without replacement from the server's non-secret
   random source. A computer seat's `player_joined` carries `bot` too. Its seed is set by the
   server at once (`seat_seed`, `origin: "server"`). A room that holds a computer seat has
   `open: false` and is never matchable (section 33 item 2).
2. **`play_computer`** `{ "name": string, "players": 2|4, "install": string?, "client_seed":
   string?, "await_seed": bool? }`. `await_seed` as section 45. `name` as section 4, `install` as section 31 item 2, `client_seed` as `set_seed`.
   Any other `players`, or a wrong shape, is `BAD_FIELD`. The socket must hold no seat
   (`ALREADY_SEATED`); a ticket or an open knock is dropped first. It counts against the room
   creation limit as `create_room` does. The server creates a room as `create_room` would
   (`open: false`, default rules), seats the caller as host, applies `client_seed` to the host seat
   when given (otherwise the host's seed is the server's, as an unset seed is at any start), fills
   every other seat with a computer seat, and starts the game. The caller gets, in order:
   `seat_assigned`, `room` (with `re`; LOBBY, every seat filled), every `seat_seed`, then
   `game_started` and the first `turn` as section 13.1.
3. **`fill_computer`** `{ }`, host only (`NOT_HOST`), LOBBY only (`WRONG_PHASE`), any payload key
   `BAD_FIELD`. Refused with `WRONG_PHASE` unless the room's `open` is true, it has a free seat, and
   60 000 ms have passed on the server clock since the room was created or last returned to LOBBY
   by a rematch. On acceptance, in this order: `open` becomes false; every open knock closes
   `full`; each free seat, lowest first, gets a computer seat (`player_joined` with `bot`, then its
   `seat_seed`); then the game starts as `start_game` does. The host's copy of the first frame
   carries `re`. The host's snapshot of an open LOBBY with a free seat carries `fill_ms`: the
   milliseconds left until `fill_computer` is allowed, 0 once it is. Every other snapshot omits the
   key.
4. **How a computer seat plays.** Its frames are exactly a player's: `rolled`, `moved` and the rest
   of section 21.3 item 4, with no `by` key (section 22 marks the timer, and this is not the
   timer). The server acts for it once per decision: a roll when a roll is owed, a release when one
   is owed (the lowest releasable token), otherwise a move chosen by item 5. Each action waits a
   pace: a whole number of milliseconds drawn uniformly from 800..1600 by the room's non-secret
   random source, counted from the later of the frame that left this seat to act and the end of a
   grace (section 29). The pace is driven by a sweep of at most 100 ms on the injected clock, so a
   fake clock moves it exactly. The turn timer never acts for a computer seat and section 26 never
   applies to it. Computer seats act only while at least one human seat's socket is connected to
   the room; with none connected they wait, and the pace restarts from the reconnect. A computer
   seat sends no emote and sets nothing.
5. **The choice.** The same ranking the app's hint uses (`recommendMove`, order 648 D2 to D7: least
   expected loss over all the seat's pieces, then most gain, then first in wire order), computed on
   the server from the engine state. Where the hint would name nothing (one choice only), the
   computer plays that one choice. The ranking reads the board and the legal list and nothing else:
   never the chain, a seed or a face not yet rolled.
6. **Leaving, kicks, rematch, records.** A computer seat is never retired as absent. The host may
   kick one (section 33 item 8); it is never a strike. When a game ends, computer seats stay
   seated. A `rematch` from any human seat is accepted by every computer seat at once (the frames
   of a seat that sent `rematch` itself, in seat order, after the human's), and a room whose human
   seats have all accepted starts as section 16 says. A room with no human seat left (every human
   left or was freed) is reaped at once. The verify record's seat entries carry `"bot": int` for
   computer seats and the page shows "computer" / «كومبيوتر» beside those names.
7. **Tests this section requires** (server, real sockets, fake clock, a seeded random source):
   `play_computer` with 2 and with 4 (frame order, `bot` ids distinct, names, `via`, seeds, the
   client seed applied, `open` false), with 3, without `players`, from a seated socket, from a
   queued socket (ticket dropped); a computer room is never matchable and a code join to it is
   `ROOM_STARTED`; `fill_computer` at 59 999 ms (`WRONG_PHASE`) and at 60 000 ms, by a non-host, in
   a friends-only room, in a full room, in PLAYING; `fill_ms` in the host's snapshot counting down
   and absent for a guest; the frames of a fill with one and with three free seats, knocks closed
   `full`, the room no longer matchable; a computer seat's roll lands no earlier than 800 ms and no
   later than 1700 ms after its `turn` (grace included when there is one), its move the same after
   its `rolled`; no `by` on its frames; the turn timer never fires for it at 45 s; it spends a
   release; it plays a full 2-seat game against a scripted human to `game_over` under the fake
   clock, and a 4-seat game of one human and three computers; it waits while no human socket is
   connected and resumes after; the choice against five fixed positions (it captures when it can,
   it leaves the yard on a six, it does not walk a piece off a safe square into reach when another
   move exists, it takes the only move when there is one, equal moves fall to wire order); kick of
   a computer seat in PLAYING; rematch after a computer game restarts with one message from the
   human; the room is reaped when the human leaves; the verify record's `bot`; the simulator's
   `--scenario all` still passes.

## 35. The roll rides the turn frame, 2026-11-24

Contract for X230 and X228 (Sam, 2026-11-24): a player's die shows its face the moment it is
tapped, with no wait for the network, and no face ever reaches any device before that player's
own turn to roll.

1. **`pre`.** Whenever the server sends a `turn` frame in phase `await_roll`, the copy that goes to
   the socket of the seat on turn carries `"pre"`: the `d` of the `rolled` frame the server would
   broadcast if that seat's `roll` arrived now, without `seq`, `reveal`, `deadline_ms` and `by`
   (so: `seat`, `value`, `legal`, `k`, `queue`, and `offer`, `legal_by_face` or `release` when that
   frame would carry them). Every other socket's copy has no `pre`. The snapshot's `turn` object carries
   the same `pre` for the seat on turn's own socket in `await_roll`, and for nobody else. A
   computer seat gets none. `pre` is computed from the same chain link and the same engine call the
   roll itself uses, without advancing the roll counter and without publishing the link.
2. **Nothing else moves.** The `roll` message, its ladder (section 12.1), the `rolled` broadcast
   with its `reveal`, the frame order of section 21.3 item 4, the timer and the verify record are
   all unchanged. The `rolled` that follows always equals the `pre` that was sent, field for field.
   A client that ignores `pre` plays exactly as before.
3. **A roll that was shown is always published.** When a seat that was sent a `pre` stops being the
   seat to roll before its roll is taken (it leaves, is kicked or is retired as absent), the server
   first takes that roll as the timer would (`rolled` with `by: "timer"`, then the frames of the
   step), and only then applies the retire. So the next seat's roll is a new link that no device
   has seen. The same holds at a turn timer expiry, which already takes the roll.
4. **Never ahead.** At any moment the only unpublished face on any device is the one owed by the
   seat on turn, on that seat's own socket. After a six that owes another roll, and after a move
   that owes a roll, the next `pre` rides the same-seat `turn` frame that already follows.
5. **The client.** On a tap of my die with a `pre` in hand: the die tumbles for its usual minimum
   and lands on `pre.value`; the legal marks of `pre` show when it lands; `roll` is sent at the
   tap. The `rolled` frame, when it arrives, changes nothing on screen (a mismatch is a resync). A
   token tapped before `rolled` arrives sends `move` right after `roll` on the same socket; the
   server takes them in order. Without a `pre` (an old server, a resume race) the die waits for
   `rolled` as it does today.
7. **Rulings of 2026-11-24 (run 169).** (a) "Was sent a `pre`" in item 3 means the last `pre`
   handed to a socket of that seat for that roll; a seat on turn whose socket was down for the
   whole of its turn was never sent one and is retired with no roll taken. (b) `pre` is added at
   the per-socket send, to a copy; the map given to the broadcast, the game log and the answer to
   `game_log` never hold it. (c) The frames of a roll forced by a host's kick carry the kick's `re`
   on the host's copies, as every frame a request causes does. (d) When another seat's retire ends
   the game while the roller holds a `pre`, that face is never published: there is no next roll.
   (e) When another seat is retired while the roller holds a `pre`, no new `turn` frame is sent;
   the `rolled` that follows is the truth, and a client that finds it differs from its `pre`
   resyncs (item 5). (f) The socket of the seat that leaves or is kicked is not sent the frames
   of its forced roll: it gets its `seat_retired` (and `kicked`), whose `seq` is past the frames it
   was not sent. A client treats `seat_retired` for its own seat and `kicked` as final whatever
   the gap. (g) When the forced roll is a six, the same-seat `turn` that follows carries no `pre`
   and the retire discards the roll it owed.
6. **Tests this section requires** (server, real sockets, fake clock): `pre` on the roller's `turn`
   and on no other socket's copy of the same frame, at the first turn, after a passed turn, after a
   six, after a capture bonus; `pre` equals the following `rolled` minus the four keys, over a whole
   scripted game; the roller's snapshot carries it and an opponent's snapshot of the same instant
   does not; `k` is not advanced by sending `pre` (two snapshots give the same `pre`); a leave, a
   kick and an absent retire of a seat holding a `pre` publish `rolled` `by: "timer"` first and the
   next seat's `pre` has `k + 1`; a computer seat's turn carries no `pre`; a client that never
   reads `pre` plays a full game. No frame sent to any socket other than the roller's contains the
   face before the `rolled` (assert over every captured frame of a full game). Client, fake
   transport: tap with `pre` shows the face and the legal marks with no `rolled` delivered, sends
   one `roll`; a token tap then sends `move`; the late `rolled` repaints nothing; a `rolled` that
   differs from `pre` triggers one resync; no `pre`, today's behaviour; en and ar.

## 36. Optional Google sign-in and account deletion, 2026-11-25

Sam's order X223, with his decision of 2026-11-25 00:20. Playing never needs an account and nothing
in sections 1-35 changes: no frame, no field, no error code of the game socket is added. Sign-in is
three plain HTTPS routes on the same host, next to `/health` and `/privacy`, plus one web page.

### 36.1 What is kept, and what never is

1. **Kept, per account:** a keyed hash of the Google subject id (the `sub` claim), the display name
   (the `name` claim, trimmed, at most 40 characters, the same limit section 4 puts on `name`), and
   the time the account was first created and last signed in (milliseconds since the epoch).
2. **Never kept, logged or sent anywhere:** the email address, the raw `sub`, the ID token itself,
   the picture URL, the locale. The server reads the email claim nowhere: it decodes the payload into
   a map and takes `sub`, `name`, `iss`, `aud`, `exp` and `iat` from it, and nothing else from that
   map reaches a variable, a log line, an error message, a file or a response. A token that fails
   any check is not echoed in a log line or a response, in whole or in part.
3. **The hash:** `HMAC-SHA256(key = LUDO_ACCOUNT_SALT as UTF-8 bytes, message = "google:" + sub)`,
   lowercase hex, 64 characters. It is the account's file name and its only id. Nothing on the wire
   carries it.

### 36.2 Configuration

| Variable | Meaning |
|---|---|
| `LUDO_GOOGLE_CLIENT_ID` | The OAuth **Web** client id from Sam's Google Cloud project. It is the only accepted `aud`. Absent or empty = sign-in is off. |
| `LUDO_ACCOUNT_DIR` | Directory holding one JSON file per account. Created if missing, mode 0700. |
| `LUDO_ACCOUNT_SALT` | The HMAC key of 36.1.3, at least 32 characters. A secret: `.env` only, never in the repo or a log. |
| `LUDO_GOOGLE_CERTS_URL` | Where 36.3.1 fetches keys. Absent or empty = Google's URL. Any other value must be `https://`, or `http://` to `127.0.0.1` or `localhost` (for the process tests of 36.7); anything else stops the server at start. |

Sign-in off is a normal state, not an error: the server starts and plays as today. When
`LUDO_GOOGLE_CLIENT_ID` is set and `LUDO_ACCOUNT_DIR` is empty or `LUDO_ACCOUNT_SALT` is shorter than
32 characters, the server stops at start with one stderr line naming the variable (not its value),
before the port opens, as section 27 item 3 does.

### 36.3 Verifying a Google ID token

A token is a JWT (three base64url parts). It is accepted only when every one of these holds, checked
in this order, and the first failure decides the answer (`BAD_TOKEN` for all of them):

1. The whole token is at most 4096 bytes and has exactly three non-empty parts.
2. The header is a JSON object with `alg` exactly `RS256` and a string `kid`.
3. `kid` names a key in Google's key set (36.3.1), and the RSASSA-PKCS1-v1_5 SHA-256 signature over
   `<header>.<payload>` (the ASCII bytes as received) verifies with that key.
4. The payload is a JSON object; `iss` is `accounts.google.com` or `https://accounts.google.com`.
5. `aud` equals `LUDO_GOOGLE_CLIENT_ID` (a string; a list `aud` is refused).
6. `exp` is a number greater than now minus 60 seconds; `iat` is a number less than now plus 60
   seconds. Now comes from the server's `Clock`.
7. `sub` is a string of 1 to 255 characters.

`name` is optional: absent, not a string, or empty after trimming gives the display name `""`, and the
client then keeps the name the player typed.

#### 36.3.1 Google's keys

Fetched from `https://www.googleapis.com/oauth2/v3/certs` (a JWK set: `kty` `RSA`, `kid`, `n`, `e`).
Kept in memory for the `max-age` of the response's `Cache-Control` (1 hour if absent or unreadable,
never more than 24 hours). A token whose `kid` is not in the cached set triggers one refetch, at most
one per 60 seconds for the whole process. A fetch that fails or times out (5 seconds) leaves the
cached set in place; with no set at all the answer is `SIGN_IN_UNAVAILABLE`. The fetcher is injected,
so tests use their own key pair and never touch the network.

### 36.4 The routes

Every route answers JSON (`content-type: application/json; charset=utf-8`) except the page in 36.5.
Request bodies over 8192 bytes are refused with 413 `TOO_LARGE` before they are parsed. Errors are
`{ "code": <string> }` with the status below, and nothing else.

| Route | Request | 200 answer |
|---|---|---|
| `GET /auth/config` | none | `{ "google_client_id": <string or null> }` (null when sign-in is off) |
| `POST /auth/google` | `{ "id_token": string }` | `{ "name": string }`: the account is created, or its name and last-sign-in time are updated |
| `POST /account/delete` (JSON) | `{ "id_token": string }` | `{ "deleted": bool }`: true when a file was removed, false when there was none |

| Status | `code` | When |
|---|---|---|
| 400 | `BAD_REQUEST` | body not a JSON object, `id_token` missing or not a string, an unknown key |
| 401 | `BAD_TOKEN` | any check of 36.3 fails |
| 413 | `TOO_LARGE` | body over 8192 bytes |
| 429 | `RATE_LIMITED` | more than 10 requests to the two POST routes (36.4 and 36.5 counted together) from one client IP (section 7's IP, trusted proxies honoured) in 60 seconds |
| 503 | `SIGN_IN_OFF` | sign-in is off (36.2) |
| 503 | `SIGN_IN_UNAVAILABLE` | no Google key set could be obtained |
| 500 | `STORE_FAILED` | the account file could not be written or removed; the log line names the operation and the error class, never the hash, the name or the token |

The account file is written whole to a temporary file in the same directory and renamed over the old
one, mode 0600: `{ "name": string, "created_ms": int, "last_ms": int }`. Nothing else is in it.

### 36.5 The web deletion page, `/account/delete`

Play requires a web route to ask for deletion. `GET /account/delete` (and the trailing-slash form)
serves one page, English and Arabic as the other pages choose their language, RTL for Arabic, in the
look of the privacy page. It says: what an account holds (36.1.1, in plain words), that deleting it
removes that at once and cannot be undone, that game records at `/v/<id>` hold no account and are
removed after 90 days anyway, how to delete inside the app, and the support address
(`PRIVACY_CONTACT_EMAIL`) for anyone who cannot sign in.

When sign-in is on, the page also shows Google's own sign-in button (Google Identity Services,
`https://accounts.google.com/gsi/client`, redirect mode, `data-login_uri` = this page's absolute URL
on the request's host). Google then POSTs a form to `/account/delete` with `credential` (an ID token)
and `g_csrf_token`, and sets a cookie of the same name. That form POST is accepted only when the cookie
and the field are present and equal; the token is verified by 36.3 and the account deleted. The answer
is a page in the same style: "Your account is deleted." or "There was no account for this Google
account." or the matching error in words. Only this page widens its Content-Security-Policy, and only
by the GIS origins Google documents for the button (`script-src`, `frame-src`, `connect-src`,
`style-src` on `https://accounts.google.com/gsi/`). When sign-in is off the page shows no button and
loads no script.

### 36.6 The client (informative, the order holds the design)

The app asks `GET /auth/config` on the HTTPS origin of its server. Null, an error or no answer: no
sign-in control anywhere, and nothing else changes. Otherwise home shows an optional Google sign-in.
The app asks Google for an ID token with the configured id as the server client id, sends it to
`POST /auth/google`, and on 200 uses the returned name as the player's name (an empty name leaves the
typed one). It keeps on the device only "signed in" and that name; it keeps no token. Deleting asks
Google for a fresh token and sends it to `POST /account/delete`, then signs out on the device.
Signing out is local and touches nothing on the server.

### 36.7 Tests this section requires before it is implemented

Server, with a test RSA key pair and an injected key fetcher and clock: each check of 36.3 refused on
its own (bad part count, oversize, `alg` `none` and `HS256`, unknown `kid`, flipped signature byte,
wrong `iss`, list `aud`, wrong `aud`, expired past the 60 s skew, `iat` in the future, missing `sub`);
a good token creates the file with exactly the three keys and the 64-hex name; a second sign-in keeps
`created_ms` and moves `last_ms`; delete removes it and a second delete answers `deleted: false`; the
key set is refetched once for an unknown `kid` and not again within 60 s; `max-age` honoured; sign-in
off answers `SIGN_IN_OFF` and config null; the start-time refusals of 36.2; 413, 429, 400 cases; the
form POST without the cookie, with a mismatched cookie, and with a good one; the page with sign-in off
loads no script. **The email test:** a real server process, its stdout and stderr captured, a token
whose `email` claim is a unique address and whose `sub` is a unique string; sign in, sign in again,
send three bad tokens carrying the same claims, delete; then neither string appears in the captured
output, in any file under the account directory at any point (read after each step), or in any
response body.

## 37. A lobby that waits too long closes, 2026-11-27 (X240)

1. **The rule.** A room in LOBBY is closed once 10 minutes have passed since `Room.lifetimeStartedAt`
   (its creation, or the last accepted rematch), whether or not a seat is connected. This replaces the
   60 minutes of section 3 as amended by C-451 for LOBBY only. The idle rule (no connected seat for 10
   minutes, any state), the PLAYING and FINISHED rules and the 6 hour ceiling are unchanged. A room
   that has left LOBBY (the host started the game) is never closed by this rule.
2. **The close frame.** At the housekeeping sweep that removes such a room, every socket still
   attached to it receives one push `room_closed` `{ "reason": "lobby_timeout" }` (no `seq`, no `re`),
   after which the socket is detached from the room and holds no seat (its seat token is dead, like
   `kicked`). The socket is not closed. A room removed by the idle rule has no connected seat, so
   nobody is told. Order: the frame is sent before the code goes to rest (section 32 item 3), and
   the code rests as for any reaped room.
3. **Old clients.** `room_closed` is a type an old client does not know and must ignore, with no
   effect on its state. Its next request or reconnect for the code answers `NO_SUCH_ROOM`, the path a
   reaped room already takes. A client that knows the frame (X241, later) shows a room-closed notice.
4. **`GET /health`** keeps `rooms` (the total) and gains four aggregate integers, never a code or a
   name: `rooms_lobby`, `rooms_playing`, `rooms_finished`, and `oldest_lobby_s` (whole seconds since
   `lifetimeStartedAt` of the oldest LOBBY room, 0 when there is none).
5. **Tests this section requires.** Fake clock: a LOBBY with a connected host and guest is alive at
   9:59 and gone at 10:00; the two sockets each get exactly one `room_closed` with that reason and
   nothing after; a rematch lobby gets its own 10 minutes from the accepted rematch; a PLAYING room
   older than 10 minutes with connected seats is not closed; a request for the closed code answers
   `NO_SUCH_ROOM`; the idle rule still reaps without sending the frame; `/health` counts per phase and
   the oldest age on a mixed set of rooms; a client that ignores the frame keeps working (the Dart
   client's frame handler leaves state untouched for a `room_closed` it does not know).

## 38. Lobby warning and "ask the host to start", 2026-11-27 (X241)

All of this is additive. The protocol version stays; old clients ignore the two new push types
(section 37 item 3 already says an unknown push type changes nothing) and never send `ask_start`.

1. **`lobby_closing` push.** A room in LOBBY that is still in LOBBY 8 minutes after
   `Room.lifetimeStartedAt` (two minutes before the section 37 close) sends one push
   `lobby_closing` `{ "closes_in_s": int }` to every socket attached to it, no `seq`, no `re`.
   `closes_in_s` is the whole seconds left to the section 37 deadline at the moment of sending
   (120 at most, never negative). Sent once per lifetime: a rematch lobby resets the flag together
   with `lifetimeStartedAt`. A socket that attaches after the push (resume, reconnect) gets the same
   frame once, right after its `room` snapshot, while the room is past the 8 minute mark and still
   in LOBBY, with the then-current `closes_in_s`. It rides the housekeeping sweep (one pass a minute, on the
   injected clock), so the push lands between 8:00 and 9:00 and `closes_in_s` is computed at the moment
   of sending (between 60 and 120 whenever the sweep is on time). A room that left LOBBY, or was reaped, sends nothing.
2. **`ask_start` request.** `{ }` (no other key, else `BAD_FIELD`), answered with `re`.
   Ladder: socket holds no seat `NO_SUCH_ROOM`; room not in LOBBY `ROOM_STARTED`; caller is the host
   `BAD_FIELD`; fewer than 2 occupied seats `NOT_ENOUGH_PLAYERS`; caller inside its cooldown
   `RATE_LIMITED`, with `retry_after_s` (whole seconds, at least 1) in the error data when the
   existing RATE_LIMITED reply shape carries data, otherwise added to this reply only.
3. **Acceptance.** The cooldown is **60 seconds per seat** on the injected clock, tracked in the room
   (not per socket, so a reconnect does not reset it), and it starts when a request is accepted. An
   accepted request is answered `ask_start_ok` `{ "delivered": bool, "next_in_s": 60 }` with `re`.
   `delivered` is true when the host seat has a connected socket, false when it does not (the
   request still counts and the cooldown still starts). When delivered, the host's socket gets one
   push `start_asked` `{ "seat": int, "name": string }` (the asker's seat and display name, no
   `seq`, no `re`). Nothing is sent to other guests. The cooldown state is dropped with the room and
   on a rematch.
4. **No push notification outside the app.** A host whose socket is down gets nothing until they
   reopen the app; there is no store of missed asks and no third-party push service, which is hard
   rule 3 of the mission (a push SDK is a Data safety clause and needs Sam's written approval).
   Whether to ask him for that is a separate card, not part of this section.
5. **Client behaviour (spec for the order, not wire).** Host, on `lobby_closing`: a persistent banner
   in the lobby with a live countdown from `closes_in_s`, a "Start now" path as today, and "Make a
   new room"; on `start_asked`: a transient notice naming the asker, plus the `your_turn` haptic id
   and sound (the doctrine's soft tick and chime), no other pattern. Guest, on `lobby_closing`: the
   same banner and "Join another room"; always in the lobby: "Join another room" (leaves the seat,
   opens the open-rooms line of section 33) and "Ask the host to start", disabled with the seconds
   remaining inside the cooldown, shown only while at least 2 seats are occupied. On `room_closed`
   (section 37): a calm "This room closed because nobody started it" screen with one primary action,
   "Make a new room", and a secondary "Join another room"; never a raw error. Strings in English
   and Arabic, the Arabic in Modern Standard (the 11-27 decision).
6. **Tests this section requires** (server, real sockets, fake clock): `lobby_closing` at 8:00 to
   every attached socket with `closes_in_s` 120, not at 7:59, once only across several sweeps, with a
   late joiner getting it once after `room`, absent for a PLAYING room, and reset by a rematch;
   `ask_start` from a guest delivers `start_asked` to the host and answers `ask_start_ok`
   `delivered: true`; a second ask at 59 s answers `RATE_LIMITED` with `retry_after_s`, at 60 s is
   accepted; the cooldown survives the guest's reconnect and is per seat (a second guest is not
   limited by the first); host socket down gives `delivered: false` and still starts the cooldown;
   the ladder (no seat, PLAYING room, host asking, a lone host, an extra key); no frame reaches other
   guests. Client: banner and countdown, the two lobby buttons, the cooldown label, the host notice
   with the fake haptic asserting `your_turn`, the room-closed screen, in both locales and under RTL.

## 39. The player's country, 2026-12-03 (X227)

Sam's order X200 as restated in X227: a small flag on each player, taken from the connection, so a
host can tell a friend from a stranger. The server resolves a country from the client IP of
section 7 with an offline table; the IP itself never reaches another client, a log line or the
snapshot. Additive only: an older client ignores the new key, so `MIN_CLIENT_BUILD` is not raised
for this section.

1. **The table.** DB-IP "IP to Country Lite" (CC BY 4.0), the CSV form, gzipped or plain:
   one row per range, `start,end,CC`, IPv4 and IPv6 rows in one file, `start` and `end`
   inclusive. A row's code is two ASCII letters in either case and is kept upper case (`dd` loads as
   `DD`); a row whose code is anything else (`USA`, `D1`, empty) is malformed. The server loads it once at start from the path in the environment variable
   `GEO_DB_PATH` (a name ending `.gz` is gunzipped on load). Unset, empty, missing or unreadable
   means no table: the server starts and runs normally and every lookup gives null. A malformed
   row is skipped, never fatal; a file in which no row parses is the same as no table. Loading
   writes one log line, `geo rows=<n> ms=<load time>`, or `geo rows=0 reason=<short reason>`.
2. **A lookup.** `lookup(ip)` returns the row's two-letter code, upper case, when the address falls
   inside a row's range, else null. Null also for: `ZZ` (DB-IP's reserved/unknown code), a code
   that is not two ASCII letters, an address that does not parse, `unknown`. An IPv4-mapped IPv6
   address (`::ffff:a.b.c.d`) is looked up as the IPv4 address `a.b.c.d`. A lookup is a binary
   search over sorted ranges: no allocation per call beyond parsing the address, no I/O.
3. **When it is taken.** A seat's country is resolved once, from the IP of the socket that takes the
   seat, at the moment it takes it (`create_room`, `join_room` by link or code, `find_game`,
   `play_computer` for the human seat, an approved knock), and is then fixed like `via`
   (section 31 item 1): kept across `resume`, a reseat by `set_players` and a rematch, even when the
   resuming socket comes from another network. A knock's country is resolved from the knocking
   socket when the knock opens; an approved knock's seat carries the knock's country, not the
   host's. A computer seat's country is null.
4. **On the wire.** Every seat object in the `room` snapshot gains `country`: a string of two upper
   case ASCII letters, or null. The key is always present on every seat, human or computer, in
   every state. `player_joined` gains `country` with the same value. The `knock` push to the host
   and each entry of the snapshot's knock list (`knockPayload`) gain `country` with the knocker's
   value. Nothing else changes, and no frame anywhere carries the IP.
5. **Health.** `GET /health` gains `geo_rows` (int, 0 when no table is loaded), so a deploy check
   can tell a server without its table from one with it. Nothing else in the health body changes.
6. **Privacy page.** `/privacy` and its Arabic twin gain, after "What the server records
   automatically", a section "Your country flag." / its Arabic equivalent in Modern Standard
   Arabic, saying: the server looks up the approximate country of the connecting IP address in an
   offline table on our own server, no outside service is asked; only the two-letter country code
   is kept, with the seat, for as long as the room exists, and it is shown as a small flag to the
   players in the same room; the IP address is not shown to anyone or kept for this; the lookup can
   be wrong (a VPN or a mobile network may show another country) and an unknown country shows no
   flag. And the attribution DB-IP's licence requires, as a link: "IP geolocation by DB-IP"
   (`https://db-ip.com`), in both languages (the link text stays in English in the Arabic page).
7. **Deploy.** The table is fetched by `deploy/ludo/deploy.sh` on the server, never committed (it is
   20+ MB unpacked and changes monthly): kept at `<env root>/geo/dbip-country-lite.csv.gz`, mounted
   read-only into the container at `/geo`, with `GEO_DB_PATH=/geo/dbip-country-lite.csv.gz`. A file
   younger than 35 days is reused; otherwise the current month's file is fetched from
   `https://download.db-ip.com/free/dbip-country-lite-YYYY-MM.csv.gz`, falling back to last month's,
   checked (gzip integrity, first line has the `start,end,CC` shape, at least 100000 lines) and moved
   into place atomically. A failed fetch keeps the old file, or with none deploys without a table;
   it never fails the deploy.
8. **Client (spec for the client order, not wire).** A small flag on each seat's avatar in the
   lobby, in play and on the end card, and beside the name in the host's knock bar; drawn from the
   code (regional-indicator emoji or a bundled set, the client order decides), never fetched from a
   network. Null shows nothing at all, never a placeholder or a "?" flag. The flag is decoration
   next to the name and never the only way to tell two seats apart.
9. **Tests this section requires.** Unit, on a small fixture table: IPv4 and IPv6 hits on the first,
   last and a middle address of a range; the address one past a range's end; a gap between ranges;
   `ZZ`; a lower-case or three-letter code; a malformed row skipped while the rows around it load;
   an empty and a missing file; `.gz` and plain files giving the same answers; `::ffff:` mapping;
   `unknown` and garbage input. Wire, through a trusted proxy and `X-Forwarded-For`: host and joiner
   from two countries each see both codes on both seats; an unknown address gives `country: null`
   with the key present; a resume from another country keeps the first code; `player_joined`
   carries it; a knock from one country shows that code in the `knock` push and the knock list and
   the approved seat keeps it; a computer seat has `country: null`; no frame of a whole game contains
   the IP string; `/health` reports `geo_rows`; the privacy page in both languages carries the new
   section and the DB-IP link.

## 40. The update floor on the home screen, 2026-12-04 (X247)

Sam's note X247: when a release is mandatory, the player should learn it on the home screen,
with a link to the store, and should not be able to create or join a game until the app is
updated. Section 27 already refuses an old build, but only after it opens a socket, so the
player meets the refusal in the middle of creating or joining. This section tells the app the
floor before it tries. Section 27 stays the authority and the backstop: nothing here changes
what the socket does.

1. **The route.** `GET /app-floor` (and `HEAD /app-floor`) answers `200` with
   `content-type: application/json`, `cache-control: no-store` and the body

       {"min_build":<N>,"latest_build":<L>}

   where `<N>` is the `MIN_CLIENT_BUILD` the server is running with
   (section 27 rule 3), `0` when the check is off, and `<L>` (since 2026-12-18) is the newest
   build live on the store as rule 8 gives it, never below `<N>`. A client reads the keys it
   knows and ignores the rest, so a build that knows only `min_build` behaves as before. `HEAD` carries the same status and headers
   and no body. Any other method is `405` with `allow: GET, HEAD`. The path is exact (no
   trailing-slash form, no query handling: a query string is ignored). Like `/health`, it is
   matched before the WebSocket upgrade path, so a request carrying upgrade headers still gets
   the HTTP answer. The value is not sensitive: it is the build number of a public release.
   Section 27 rule 8 ("`/health` does not report the minimum") still holds; this is a
   separate route, not a health field.

2. **When the app asks.** The home screen asks once when it is first shown and again every
   time the app comes back to the foreground (`AppLifecycleState.resumed`), against the HTTPS
   origin of the game server (`accountOrigin()` in `server_config.dart`) with a 5 second
   timeout. At most one request is in flight; a resume while one is in flight starts none.

3. **Reading the answer.** The floor is `min_build` when the status is `200` and the body is
   a JSON object whose `min_build` is an integer `>= 0`. Anything else (another status, a
   timeout, no network, a body that is not that shape) gives no floor, and a request that gives
   no floor changes nothing the screen already shows: a known floor stays known, an unknown one
   stays unknown. A floor that was never learned blocks nothing; section 27 refuses at the
   socket if it must.

4. **Below the floor.** The app is below the floor when the floor is above `0` and either its
   own build (section 27 rule 1, `server_config.clientBuild`) is unknown or the build is lower
   than the floor. That is the same test the server applies, so the banner shows exactly when
   the socket would be refused.

5. **What the player sees while below.** At the top of the home screen, before any other
   content and in view without scrolling at 360x640 in both locales, an update banner
   (key `home-update-banner`) with a title, one line of body and one primary action
   (key `home-update-banner-button`) that opens the store exactly as section 27 rule 6 does
   (`market:` in the Play Store app first, the `https` listing when that fails). Creating a room
   (`create-room-button`), opening the join sheet (`join-game-button`) and rejoining a saved seat
   (`home-rejoin-button`) are visibly disabled and do nothing when tapped. A room link that
   arrives while below (cold start or warm) opens no socket; the banner stays. The saved seat
   record is kept, as section 27 rule 6 keeps it, so the same seat can be rejoined after the
   update. The banner is a live region for TalkBack and is announced once when it appears.

6. **Leaving the state.** A later answer that puts the app at or above the floor (the floor
   lowered, or `0`) removes the banner and enables the controls at once. Updating the app
   restarts it, so the new build asks afresh.

7. **What does not change.** Every frame and close code, section 27's refusal and its update
   screen, and `/health`. The floor is raised after the mandatory build is live on the
   production track of Google Play, never before, or the banner would send players to a store
   page that has no update for them. Since 2026-12-16 it is raised by writing the floor file of
   section 27 rule 3a, with no restart; editing `MIN_CLIENT_BUILD` in `.env` and redeploying
   still works and sets the lowest the floor can be.

8. **The newest live build, 2026-12-18.** Sam, on the decision card of 2026-12-18: the home
   screen should also say when a newer version exists, not only when one is required. When the
   server's environment carries `LATEST_CLIENT_BUILD_FILE`, the path of a file, the server reads
   it at start and every 30 seconds by the same rules as the floor file of section 27 rule 3a
   (one number, missing or empty means none, an unusable file keeps the value already in force
   and logs `latest_build file unusable, keeping latest_build=<N>: <reason>` once, each change
   logged as `latest_build=<N>`). `latest_build` on the route is the larger of that number and
   the floor. In the deployed container the file is `/floor/latest_client_build`, in the same
   `floor/` directory as the floor file. The release lane writes it when a build is live on the
   production track of Google Play and the public store page serves it, and never lowers it.
   It changes no socket and refuses nobody.

9. **The soft notice.** The app reads `latest_build` when it is an integer `>= 0`; when it is
   absent or anything else, the latest is taken to be the floor. When the app is not below the
   floor (rule 4), its own build is known, and that build is lower than the latest, the home
   screen shows a soft banner (key `home-soft-update-banner`) in the place and look of rule 5's
   banner, with the same store action (key `home-soft-update-banner-button`) and a close button
   (key `home-soft-update-banner-close`). Creating, joining and rejoining stay enabled. Closing
   it stores the latest build it was shown for, on the device, and it is not shown again until
   a higher `latest_build` is announced. Below the floor, rule 5's banner alone is shown. The
   soft banner is a live region and is announced once when it appears. When several notices
   apply the home screen speaks in this order (order 783, after section 48): the required banner
   of rule 5, then the maintenance banner of section 48, then the soft banner, then the
   announcement. The soft banner takes the banner slot only when neither of the first two is
   shown, and while it is shown the announcement card waits, so the notices never stack past
   one soft banner and Create and Join stay in view.

## 41. Five more quick messages, 2026-12-05 (X248)

Section 25 rule 1 fixed twelve preset ids. This section adds five, in Syrian street speech, and
changes nothing else about the quick messages.

1. **The set.** `emote` accepts the twelve ids of section 25 rule 1 and these five, appended in
   this order: `race_me`, `sparrow`, `sakhnoo`, `qalo`, `whose_are_you`. The set is now seventeen.
   No id is retired: ids are permanent (section 25), and the server keeps no count of which
   lines are used, so there is nothing to retire by. The sheet shows all seventeen in this order,
   the five new ones last.
2. **Words.** The client owns them, the server never sees them:

   | id | ar | en |
   |---|---|---|
   | `race_me` | سبقيني لاحقك | Catch me if you can |
   | `sparrow` | عصفوور | Little bird! |
   | `sakhnoo` | سخنووو | Sakhnooo |
   | `qalo` | قلو لاطيلك - قلو صاحيلك | Tell him I'm after him |
   | `whose_are_you` | تبع مين انت ياعمي | Whose side are you on? |

3. **Old clients.** A client that does not know an id ignores the push (section 25 rule 6). The
   next mandatory release raises the floor (X209) so the five reach everyone; until then an old
   build simply shows nothing for them.
4. **Unchanged.** Cadence (rule 3 of section 25), the answer shape, the states that admit an
   `emote`, `BAD_FIELD` for any id outside the seventeen, the verify record, the snapshot.
5. **Tests this section requires.** Every one of the seventeen ids is admitted (clock advanced
   between them); an eighteenth value, an upper-cased new id and an empty string are `BAD_FIELD`;
   the client's `kQuickChatIds` equals the server's `emoteIds` in content and the sheet order is
   as rule 1; `quickChatLine` gives the rule 2 text for all seventeen in both locales and null
   for anything else; the sheet shows seventeen chips and the mute row, both locales, at 360x640
   without overflow at text scale 2.0 (it scrolls); a push with an id outside the set is ignored
   by the game screen without an exception.

## 42. Typed chat, the filter and the mute ladder, 2026-12-05 (X249)

Sam's order X249. Section 25 said there would be no free text on this wire; this section is the
one exception and it is bounded: a typed line is relayed to the room and forgotten. Server side
only here; the client sheet is the next order. Needs `MIN_CLIENT_BUILD` raised on release only when
the client ships (an old client ignores the new push, section 5).

1. **Request.** `say` `{ "text": string }` with an `id`. `text` is trimmed, runs of whitespace
   collapse to one space, and the result must be 1 to 80 Unicode code points with no control
   character (U+0000-U+001F, U+007F-U+009F), no bidi override or isolate (U+202A-U+202E,
   U+2066-U+2069) and no zero-width character (U+200B-U+200D, U+2060, U+FEFF). Anything else, a
   non-string, a missing key or any other key in `d` is `BAD_FIELD`. The relayed text is the
   collapsed text, not the raw one.
2. **Who and when.** Every state that admits `emote` (section 25 rule 9: LOBBY, PLAYING,
   FINISHED), in the section 25 rule 2 ladder with the payload step (rule 1 here) followed by
   rules 3 to 5 here, in this order: the install check, the mute check, the cadence, the filter.
3. **The install.** The seat's `install` is the one it joined or created with (section 31 item 2).
   A seat that has none gets `CHAT_UNAVAILABLE` (new error, connection stays open). The ladder is
   kept per install, not per seat, so leaving and rejoining or a new room does not clear it. Signed-in
   accounts (section 36) are not on the wire, so "the account" in X249 means the install.
4. **Mute check.** While the install's `chat_off` is true, or `mute_until` is ahead of the server
   clock, the answer is `CHAT_MUTED`, with `d` carrying `{ "state": "muted" | "off", "until": int | null }`
   (`until` = epoch ms the mute ends, null when off). The text is not examined, nothing is counted.
5. **Cadence.** One admitted `say` per seat token per 60 000 ms, measured from the last ADMITTED
   one (a `CHAT_BLOCKED` or `RATE_LIMITED` line does not move the clock). Too soon is `RATE_LIMITED`
   (as emote, section 25 rule 3; the client reads the wait from `d.retry_ms`, which `RATE_LIMITED` gains
   for `say` only: ms until admit). Sits before the filter so a flood does not run the filter.
6. **The filter.** `containsBlocked(text)` in `packages/ludo_server/lib/src/chat_filter.dart`, a pure
   function with no I/O. It covers English, Arabic script in every dialect (Syrian, Lebanese,
   Egyptian, Gulf, Maghrebi, Iraqi, MSA) and Arabic written in Latin letters with digits ("3arsa",
   "kos omak", "ibn sharmouta"). Normalisation before matching: lower-case; strip Arabic diacritics
   (U+064B-U+065F, U+0670) and tatweel (U+0640); fold alef forms (أ إ آ ٱ) to ا, ى to ي, ة to ه, ؤ to
   و, ئ to ي; Arabic-Indic and Persian digits to ASCII; collapse any run of 3 or more of one letter
   to 2 and then also test with runs collapsed to 1; map leetspeak and arabizi digits for the Latin
   pass only (0 o, 1 i, 3 e and ع, 4 a, 5 kh, 7 h and ح, 8 gh, 9 q and ق, @ a, $ s, ! i); remove
   separators (space . _ - * , ' and zero-width) between single letters so "f u c k" and "ك.س.ا.م.ك"
   are caught. Matching: a list of whole words and a list of stems; a stem matches inside a word
   only when it is at least 4 letters; a word-list entry matches only as a whole word after
   normalisation, so ordinary words that contain a short bad string ("class", "assume", "Scunthorpe",
   «كسوة», «عرض») pass. The lists live in `chat_filter_words.dart` as plain `const` sets, one entry
   per line, grouped by language, so they can be extended without touching logic. Sam's wording rule:
   nothing here is ever shown to a player, the list is not on the wire and not in the client.
7. **Blocked.** A blocked line is NOT relayed, to no one, and answers the sender `CHAT_BLOCKED` with
   `d` `{ "state": "warned" | "muted" | "off", "until": int | null }`. Nothing about which word is
   returned or logged. A blocked line does not count as admitted for the cadence (rule 5).
8. **The ladder.** Per install record `{ level 0..5, mute_until, last_block }`, counted in blocked lines:
   block 1 (level 0 to 1) is `warned` and mutes nothing; block 2 mutes 10 minutes; block 3 mutes 1 hour;
   block 4 mutes 24 hours; block 5 sets `chat_off` for good (state `off`, `until` null). A record with
   level 1 to 4 whose `last_block` is older than 30 days drops one level; a record at 5 (off) drops
   to 0 only after 365 days. Muted and off never touch `emote` (section 25), joining, or play.
9. **Answer.** An admitted `say` is pushed as `say` `{ "seat": int, "text": string }`, to the sender with
   `re` and to every other attached socket without. Not state, same as rule 5 of section 25: no `seq`,
   not in the snapshot, not in `game_log`, not in the verify record, not replayed on `resume`.
10. **Nothing is kept or logged.** The text is never written to disk, a log line, an error message or
    the metrics, in whole or in part, including the blocked text. The log line for a blocked line is
    `chat_block` with level only. The ladder lives in the file `chat.json` in `LUDO_STRIKE_DIR` with
    the same load/rewrite rules as item 11 of section 32, installs held as HMAC-SHA256 under
    `LUDO_STRIKE_SALT` with the message prefix `chat:` (so the two stores never share a key), a
    record cap of 100 000, and no name, room or text. `LUDO_STRIKE_DIR` unset = the ladder is in
    memory only (tests, dev). Time is the injected `Clock`.
11. **Not here.** Reporting a player and hiding one player's lines are client-side (next order). No
    new field on any existing frame, no change to the verify record.
12. **Tests this section requires** (written by the tester from this text, not from the code):
    rule 1 every `BAD_FIELD` case (empty after trim, 81 code points, 80 admitted, an emoji counted
    as one code point, RLO char, ZWSP, newline, number, extra key) and the collapse of inner spaces;
    states LOBBY, PLAYING, FINISHED each admit; no install gives `CHAT_UNAVAILABLE`; cadence 59 999 ms
    `RATE_LIMITED` with `retry_ms` 1, 60 000 admitted, a blocked line does not delay the next clean one;
    the ladder through all five blocks with the exact `state`/`until` of each, `CHAT_MUTED` while muted
    and no counting then, unmute at the exact ms, drop-one-level after 30 days, off for good and still
    off after 364 days, 0 after 365; the ladder survives a new seat token, a new room and a server
    restart (file reloaded); `chat.json` holds no text and no raw install; the hash differs from the
    section 32 hash of the same install; the log capture of a whole session with a blocked line
    contains neither the text nor the install; `emote` still works while muted; the push shape and
    `re`, no `seq`, absent from `game_log`. Filter: a table of at least 60 must-block lines across
    English, each Arabic dialect, arabizi, spaced letters, leetspeak and stretched letters, and at
    least 60 must-pass lines including the Scunthorpe set, ordinary Arabic and English sentences and
    the game's own quick messages in both languages, so the filter cannot be satisfied by blocking
    everything.

## 43. One room per install, a longer keepalive, a close that is logged, 2026-12-05 (Sam's note of 21:26)

Sam lost players mid-game three times in a day and the production log could not say why: a
`disconnect` line carries no close code, and nothing joins two sockets of one device. This section
makes the cause readable next time, removes the two sockets-per-device case, and gives a dropped
phone longer to come back.

1. **Keepalive.** `defaultKeepaliveInterval` goes from 10 s to 20 s. A socket that answers no ping is
   dropped between 20 and 40 s after its last pong (was 10 to 20 s). The 10 s turn clock of a
   disconnected seat (section 8 and the turn rule) is unchanged: Sam's decision of 2026-10-28.
2. **The close is logged.** The `disconnect` and `disconnect_room_gone` log lines gain
   ` by=<server|peer|lost> close=<code|none> age_s=<whole seconds since accept>`. `server` = this
   process closed it (the 4001-4005 codes, a takeover); `peer` = a close frame arrived (code from the
   frame, `none` when it carried none); `lost` = the stream ended with no close frame (ping timeout,
   reset). No text, no IP, no install, no token on the line.
3. **One live seat per install.** A seat records the `install` of the socket that took it (already
   held as a keyed hash, section 32 item 11). While an install holds a seat in a room that is LOBBY
   or PLAYING, any of `create_room`, `join_room` (by `code` or by `link`), `find_game` and
   `play_computer` that carries that same `install` is refused with `ALREADY_IN_ROOM`
   `{ "room": "<CODE>" }`, the code of the room it is still in. A FINISHED room, a retired seat
   (left, kicked) and a reaped room do not count. A `join_room` to the room it is already in is also
   refused this way, so the client resumes with its seat token instead. `resume` is never refused by
   this rule and never counts against it. The check runs after the per-IP rate limit and before the
   payload checks, so a refused request neither creates anything nor counts a typed-code attempt or
   a strike. A request with no `install` (create_room and a link join may omit it) is not checked.
   The connection stays open and the player's live socket is never touched by the refused request.
4. **Error shape.** `ALREADY_IN_ROOM` is a new error code, in the table of section 2 and in the
   client's known set. It is not retryable by repeating the same request.
5. **Client, resume.** On `ALREADY_IN_ROOM` the client, when its stored seat record names that same
   room code, resumes it at once with that seat token (one tap or none: no menu). When it holds no
   such record it shows the home line "You are already in a game" and nothing else: the old
   seat ends by itself when its game finishes or its room is reaped. No new screen.
6. **Client, staying connected.** The automatic reconnect ladder keeps the first five steps
   (1, 2, 4, 8, 15 s) and then repeats 15 s up to a total of 3 minutes from the drop, so a tunnel or a
   lift does not end the seat. `onAppResumed` still restarts the ladder at once. While a ladder is
   running the game screen shows the existing reconnecting state with the attempt in sight; when it
   ends without success the existing connection-lost card with Reconnect stays. A refusal that is
   not retryable (`NO_SUCH_ROOM`, `BAD_TOKEN` and the like) stops the ladder and clears the stored
   seat record so home does not offer a dead game.
7. **Client, home.** `home-rejoin-button` shows whenever a seat record is under 60 minutes old and
   its room has not been reported finished or gone, in a game that was lost to a dropped socket
   as much as one left by back. Its tap sends `resume` and restores the same seat.
8. **Tests this section requires** (written by the tester from this text): item 1 the constant;
   item 2 each of the three `by=` values, the close code of a 4004 takeover and of a client close
   1000, no install or token on the line; item 3 for each of the four requests: refused while the
   install holds a LOBBY seat and a PLAYING seat in another room, refused for the same room, admitted
   after `leave_room`, after the room finished, after a kick, after the room was reaped, admitted
   with a different install, admitted with no install, `resume` of the held seat still works, the
   held room's socket stays up and the refused request creates no room and no ticket and no strike
   and does not advance the typed-code counter; item 5 the home line and the silent resume; item 6 a
   fake clock walks the ladder (fifteen attempts, the last at 180 s, none after), and a non-retryable refusal
   stops it and clears the record; item 7 the button shows after a socket drop mid-game, not after a
   finished game, not after a 60-minute-old record, and its tap resumes the same seat.

## 44. Profile, friends, game history and points, 2026-12-06 (X91)

Sam's note X91: «بيقدر يضيف صديق مسجل دخول أيضا .. وبيتسجل سجل الالعاب السابقة ومرات الفوز والخسارة
ومستوى اللاعب حيث ان كل فوز بيعطيه نقاط بحسب مستواه». Builds on section 36. Guest play is unchanged:
nothing in this section is required to create, join or play a room, and a guest never sees an error
from it.

The work is three legs, each its own order: **(A)** the store, the points formula and the HTTPS routes
of 44.1-44.5 (no socket change); **(B)** the game socket attaches an account to a seat and records the
result at `game_over` (44.6); **(C)** the client profile screen, friend add and the end-card line
(44.7). Leg A ships alone without changing anything a player sees.

### 44.1 The account key

`POST /auth/google` (36.4) gains one field in its 200 answer: `{ "name": string, "account_key":
string }`. `account_key` is 32 bytes from the server's CSPRNG, base64url without padding (43
characters), new on every successful call. The server keeps only `SHA-256(account_key)` as lowercase
hex, as the file `LUDO_ACCOUNT_DIR/keys/<that hex>` whose whole content is the account hash (36.1.3).
An account holds at most 5 keys: the sixth sign-in removes the oldest key file (by the order kept in
the account file, 44.2). The client stores the key in its secure storage and sends it as
`authorization: Bearer <account_key>` on the routes of 44.4. The ID token is never stored and never
sent again after sign-in. `POST /account/delete` removes the account file, every key file, the friend
code file of 44.3 and every friend link that points at the account (44.3.3).

A request with a missing, malformed or unknown key answers 401 `NO_ACCOUNT`. A key is not tied to an
IP or a device; it dies only by the sixth sign-in or the deletion.

### 44.2 The account file, version 2

```
{ "v": 2, "name": string, "created_ms": int, "last_ms": int,
  "keys": [ <sha256 hex>, ... ],           // oldest first, at most 5
  "friend_code": string,                   // 44.3
  "friends": [ <account hash>, ... ],      // at most 200, in the order they were added
  "points": int, "wins": int, "losses": int, "games": int,
  "history": [ <entry>, ... ] }            // newest first, at most 100
```

A history entry: `{ "at_ms": int, "seats": int, "won": bool, "place_points": int, "verify_url":
string, "opponents": [ { "name": string, "friend": bool } ] }`. `opponents` lists every other seat in
seat order, a computer seat with the name the game showed and `friend` false. No room code, no IP, no
country, no device id.

This supersedes the last sentence of 36.4 ("Nothing else is in it") and the one-file-per-account
layout of 36.2: the account directory now also holds the subdirectories `keys/` and `codes/`, and a
directory listing of accounts skips them and `.tmp-*`.

A version 1 file (36.4: only `name`, `created_ms`, `last_ms`) is read as version 2 with empty lists,
zero counters and a friend code assigned on first read, and is written back as version 2 on the next
write. Writes are whole-file, temporary file plus rename, mode 0600, as 36.4 says.

### 44.3 Friends

1. **The friend code** is 8 characters from the room-code alphabet (section 3), from the CSPRNG,
   assigned once at account creation (or first read of a v1 file) and never changed. The file
   `LUDO_ACCOUNT_DIR/codes/<CODE>` holds the account hash. A collision draws again.
2. **Adding** is one way and needs no acceptance: A adds B, B appears in A's list. B is not told and
   A is not added to B's list. Sam's word is "يضيف صديق": add, not request. Both must be signed
   in. Adding oneself is `BAD_FRIEND`; adding a friend already in the list answers 200 and changes
   nothing; a 201st friend is `FRIENDS_FULL`.
3. **Removing** takes B out of A's list only. Deleting account B removes B from every list that holds
   it; the server keeps, in B's file, nothing about who added B, so the deletion walks the account
   directory. Expected size is hundreds of files; a full walk is acceptable.
4. **From a finished game** (leg B): `game_over` carries, for each signed-in seat other than the
   receiver's own, a `friend_ref`: an opaque one-use string (base64url of 16 CSPRNG bytes) valid for
   24 hours and only for the account of the socket it was sent to. Adding by ref is the same as adding
   by code. A ref never reveals the friend code or the hash.

### 44.4 Routes (leg A)

All under the same rules as 36.4 (JSON, 8192-byte cap, the shared 429 counter now covers every POST
route of 36 and 44, `SIGN_IN_OFF` when sign-in is off, `STORE_FAILED` on I/O, log lines never carry
a key, a hash, a code or a name).

| Route | Request | 200 answer |
|---|---|---|
| `GET /account/profile` | bearer | `{ "name", "friend_code", "level", "points", "next_level_points", "wins", "losses", "games", "history": [entry, ...] }` (history newest first, at most 100; `verify_url` as stored) |
| `GET /account/friends` | bearer | `{ "friends": [ { "id": string, "name": string, "level": int } ] }` in the order added; `id` is the first 16 hex characters of HMAC-SHA256(salt, "friend:" + viewer hash + ":" + friend hash), stable per viewer, useless to anyone else |
| `POST /account/friends/add` | bearer, `{ "code": string }` or `{ "ref": string }` | `{ "friend": { "id", "name", "level" } }` |
| `POST /account/friends/remove` | bearer, `{ "id": string }` | `{ "removed": bool }` |

| Status | `code` | When |
|---|---|---|
| 401 | `NO_ACCOUNT` | 44.1 |
| 404 | `NO_SUCH_FRIEND` | a code or ref that names no account, an expired or used ref, a ref for another account |
| 400 | `BAD_FRIEND` | adding oneself; both or neither of `code` and `ref`; a code not 8 characters of the alphabet (case-insensitive, upper-cased before lookup) |
| 409 | `FRIENDS_FULL` | a 201st friend |

Checks run in this order: the method (405 for any other), for a POST the shared 429 window, then
`SIGN_IN_OFF`, then the key (401), and only then the body (413 over the cap; 400 `BAD_REQUEST` for a
body that is not a JSON object, has a key the route does not name, or a `code`, `ref` or `id` that is
not a string). The GET routes are not counted by the 429 window. The bearer scheme is matched without
regard to case. Adding a friend already in the list answers 200 and changes nothing. A ref is spent
only by an add that answers 200; removing an id that matches no friend answers `{ "removed": false }`.

### 44.4.1 Leg A2 details, 2026-12-13

What 44.4 leaves open, fixed here for the routes and their tests.

1. **Order of checks** on every 44 route: method (405 with `allow: GET` or `allow: POST`), then for
   POST the shared 429 counter, then `SIGN_IN_OFF`, then the bearer (401 `NO_ACCOUNT`), then for
   POST the body (413 `TOO_LARGE`, then 400), then the route itself. A GET route is not counted by
   the 429 counter.
2. **The bearer** is the header `authorization: Bearer <account_key>`, scheme matched without regard
   to case, then one or more spaces (RFC 6750 2.1, `"Bearer" 1*SP b64token`; ruled in order 773
   to follow the server as built), a key of 43 base64url characters. Anything else, an unknown key, or a
   key whose account file no longer exists is 401 `NO_ACCOUNT`.
3. **Bodies** follow 36.4: not a JSON object, an unknown key, or a field of the wrong type is 400
   `BAD_REQUEST`. `add` takes exactly one of `code` and `ref` (both strings); both or neither is 400
   `BAD_FRIEND`, as is a code that is not 8 characters of the room-code alphabet after upper-casing.
   `remove` takes exactly `id` (string).
4. **Refs before leg B.** No `friend_ref` is issued until leg B, so in leg A every `ref` string
   answers 404 `NO_SUCH_FRIEND`.
5. **The friend id** uses `LUDO_ACCOUNT_SALT` (the salt of 36.1.3) as the HMAC key, UTF-8 bytes of
   the salt and of the message `friend:<viewer hash>:<friend hash>`, lowercase hex, first 16
   characters. `remove` with an id that matches no friend of the viewer answers 200
   `{ "removed": false }`.
6. **Adding** a friend already in the list answers 200 with that friend, and the list is unchanged.
   A friend whose account file is gone is left out of `GET /account/friends`.
7. **`POST /auth/google`** answers exactly `{ "name", "account_key" }`; the key is issued after the
   account is written. A failure to write the key file is 500 `STORE_FAILED` and no key is
   answered.
8. **Log lines** carry the route name and the outcome only.

### 44.5 Points and level (the formula)

Points never go down. A loss gives 0 and is still counted. This is P6: the loser's numbers only grow.

- **Level** from total points `P`: `level = floor(sqrt(P / 50)) + 1`. So 0-49 is level 1, 50-199 is
  2, 200-449 is 3, 450-799 is 4. `next_level_points` = `50 * level * level` (the total at which the
  next level starts).
- **A win** gives `place_points = 10 * H + 2 * (level - 1)`, where `H` is the number of HUMAN
  opponents in that game (seats minus one minus computer seats) and `level` is the winner's level
  before the win. "بحسب مستواه": the higher the level, the more a win is worth, by a small step so a
  new player is not left behind.
- **A game with no human opponent** (only computer seats) gives 0 points to anyone and is recorded in
  history with `place_points` 0; `wins`/`losses` count it. This keeps points from being farmed against
  the computer.
- **A game with no roll** (no die was rolled in it before `game_over`) gives 0 points to anyone and is
  recorded in history with `place_points` 0; `wins`, `losses` and `games` count it. A rematch counts its
  own rolls only.
- **A loss** gives `place_points` 0. Every signed-in seat that was in the game at `game_over` gets one
  entry: the winner `won` true, everyone else `won` false.
- **One account, one seat**: when a second seat in the same room presents the same account (leg B),
  that seat plays as a guest and records nothing.
- The formula is a pure function `pointsForWin(int humanOpponents, int levelBefore)` and
  `levelFor(int points)` in `packages/ludo_server/lib/src/points.dart`, so legs B and C and the tests
  share one definition.

### 44.6 The socket (leg B)

1. **Where the key goes.** `create_room`, `join_room`, `resume`, `play_computer` and `find_game` take an
   optional `account_key` (the string from 44.1). `play_computer` and `find_game` are the section 34
   and 33 ways to create and to join, so a computer game and a public game are recorded too. A
   `join_room` that becomes a knock keeps the key until the knock is accepted; a `find_game` that is
   queued keeps it until the line seats the socket.
2. **A key that does not count.** A key that is not a string, is unknown, or names an account that
   already holds another seat of the room (44.5: one account, one seat) is ignored: the seat plays as a
   guest and nothing is answered differently. While sign-in is off (36.4) every key is ignored.
3. **Resume.** A `resume` sets the seat's account from what it carries: a good key attaches its account,
   no key or an unknown key leaves the seat a guest from then on. A player who signs out mid-game is
   not recorded.
4. **Who is recorded.** At `game_over`, after the verify record is stored, every seat still playing
   (not retired, 28 rule 4) whose account is known gets one history entry (44.2) at the head of its
   list: `at_ms` from the server clock, `seats` the room's seat count, `won`, `place_points` (44.5, with
   H the other seats that are not computer seats, retired ones included), `verify_url` (`""` when the
   record was not stored), and `opponents`: every other seat in seat order, retired ones included, each
   `{ "name", "friend" }` where `friend` says the opponent's account is in the recorder's own list.
   `games` and `wins` or `losses` move by one. A retired seat is not recorded. Guests and computer seats
   have no account and nothing is written for them.
5. **Friend refs.** The copy of that `game_over` sent to a recorded seat's own socket carries
   `friend_refs: [ { "seat": int, "ref": string } ]`, one per other recorded seat, in seat order (44.3.4:
   good for 24 hours, once, and only for the receiving account). The key is absent when the list would be
   empty; every other copy of `game_over` is exactly as before. `game_over` carries no points: the client
   reads them from `history[0]` of `GET /account/profile`.
6. **Failure.** A store failure for one account is logged (`account_record outcome=store_failed` with
   counts only) and skips that account. It never delays or changes `game_over`, and the refs are still
   sent. No log line carries a key, a hash, a friend code, a name, a room code next to an account, or an
   IP.

### 44.7 The client (leg C, summary)

A profile screen reached from the round Google icon of order 751 when signed in: name, level with a
progress ring to `next_level_points`, wins and losses, the friend code with one-tap share (P5), the
friend list, and the last games each with its verify link (P7). The end card gains, for a signed-in
player, "+N points" in gold for a win, and the loser's line stays warm (P6). Both locales, RTL.

### 44.8 Data safety

Game history linked to a signed-in account is new collected data: "App activity: other actions"
(the game results) and "User IDs" are now collected, linked to the user, not shared, deletable through
`/account/delete`. The privacy page (section 36's) gains one paragraph naming them. Leg B must not be
released to testers until Sam has updated the Data safety form; leg A changes nothing a player can
reach and may ship first.

## 45. A computer game starts on its player's seed, 2026-12-10

`play_computer` (section 34 item 2) answers with the room and starts the game in one go, so its player
cannot read `chain_commit` before sending a seed. This section adds the order every other room has:
commitment first, seed second, play third.

1. **`await_seed`**, an optional bool in `play_computer`. `false` is as if it were absent. Not a bool, or
   `true` beside a `client_seed`, is `BAD_FIELD`.
2. **With `true`** the server makes and fills the room as section 34 item 2 says and does not start it. The
   caller gets `seat_assigned`, then `room` with `re`, in LOBBY with every seat filled and no seed on any
   seat. Nothing else follows until item 3.
3. **The host's `set_seed`** (section 11.2) starts the game. Every socket in the room gets the host's
   `seat_seed` (`re` on the host's copy), then, none with `re`, the `seat_seed` of every other seat,
   `game_started` and the first `turn`, each one `seq` step after the last.
4. **`start_game`** from the host still starts the room, with the host's seed the one FAIRNESS.md section
   2.5 gives. A waiting room is an ordinary LOBBY in every other way: it is reaped, closed and resumed as
   one, and a resumed host whose seat has no seed may still send one.
5. **`client_seed` in `play_computer` still works**, for apps that predate this section. Its seed was sent
   before the room's chain was shown, so the game's record is format 1 (VERIFY.md section 1.1).
6. **Order of release.** A server that predates this section answers `BAD_FIELD` to the new key, so the
   server ships before the app that sends it.

## 46. In-room voice: consent, mute, signalling relay, 2026-12-13 (X250)

Sam's order X250: optional in-room voice over WebRTC P2P mesh (audio only), with the game server
relaying signalling over the existing WebSocket and enforcing per-listener consent. Media never
touches the game server. Additive only: an older client ignores unknown pushes and is never asked
to consent to voice.

### 46.1 Feature flag and minimum client build

1. **Flag.** Server environment variable `VOICE_ENABLED`. Absent, empty, `0` or `false`
   (case-insensitive after trimming) means voice is off (the default until the client ships). `1`
   or `true` turns voice on. Any other non-empty value stops the server at start with a line on
   stderr naming `VOICE_ENABLED`, before the port opens, as section 27 item 3 does.
2. **Minimum voice build.** `client_build.dart` defines `kVoiceMinBuild`, the lowest Android
   `versionCode` (section 27) that supports voice. A socket whose `Ludo-Client-Build` header
   parses below `kVoiceMinBuild` (including `0`, absent or unreadable) is treated as voice-incapable
   (rule 7 below). Since 2026-12-16 it is `668`: builds 662 and 664 shipped the
   microphone without the `ACCESS_NETWORK_STATE` permission WebRTC needs, and crash the moment a
   voice connection starts, so the server keeps voice away from them.
3. **Eligibility.** Every `voice_*` message type is recognised in `knownMessageTypes` whether the
   flag is on or off. Voice is refused with `VOICE_UNAVAILABLE` (connection stays open) when:
   - `VOICE_ENABLED` is off;
   - the calling seat has no `install` (same check as section 42 item 3);
   - the calling socket's client build is below `kVoiceMinBuild`;
   - the room has fewer than 2 occupied human seats (a solo room with computer seats, or a lobby
     with only one human so far).

### 46.2 Messages and fields

All frames use the section 1 envelope (`v`, `t`, `id`, `d`, optional `re`). Voice frames carry no
`seq`, are not part of the `room` snapshot, are not recorded in `game_log` (section 17) and do not
appear in the verify record.

| `t` | Direction | `d` (exact keys, types and bounds) |
|---|---|---|
| `voice_talk` | client to server | `{ }` (empty object; any key is `BAD_FIELD`). |
| `voice_ask` | server push | `{ "from": int }` (`0..3`, speaker seat). No `re`. |
| `voice_answer` | client to server | `{ "from": int, "accept": bool }`. `from` is `0..3`, not self, an occupied human seat in the room. |
| `voice_mute` | client to server | `{ "seat": int, "on": bool }`. `seat` is `0..3`, not self, an occupied human seat in the room. |
| `voice_sig` | client to server | `{ "to": int, "kind": "offer"\|"answer"\|"ice", "payload": string }`. `to` is `0..3`, not self, an occupied human seat. `payload` is 1 to 4096 UTF-8 bytes. |
| `voice_sig` | server push | `{ "from": int, "to": int, "kind": "offer"\|"answer"\|"ice", "payload": string }`. Sent to `to`'s socket only. No `re`. |
| `voice_state` | server push | `{ "pairs": [ { "from": int, "to": int, "state": "none"\|"asked"\|"accepted"\|"declined" } ], "mic_on": [ int ], "unavailable": [ int ] }`. |
| `voice_mic` | client to server | `{ "on": bool }`. Only this key; any other key is `BAD_FIELD`. |
| `voice_report` | client to server | `{ "seat": int }`. `seat` is `0..3`, not self, an occupied human seat in the room. |
| `voice_ice` | client to server | `{ }` (empty object; any key is `BAD_FIELD`). Asks for relay credentials (46.6). |
| `voice_ice` | server reply | `{ "urls": [ string ], "username": string, "credential": string, "ttl": int }`, with `re` set to the request `id`, sent to the requester only. Short-lived TURN REST credentials minted per request (46.6). |

**`voice_state` layout.**
- `pairs`: ordered pairs `(from, to)` of distinct occupied human seats whose client builds are at
  least `kVoiceMinBuild`, sorted by `(from, to)` ascending. Computer seats and seats in
  `unavailable` never appear in `pairs`.
- `mic_on`: occupied human seat numbers whose `mic_on` is `true`, sorted ascending.
- `unavailable`: occupied human seat numbers whose client build is below `kVoiceMinBuild`, sorted
  ascending. Computer seats never appear in `unavailable`.
- **Replies (`re`).** An accepted `voice_talk`, `voice_answer`, `voice_mute` or `voice_mic` sends
  `voice_state` to the requester with `re` set to the request `id`, and pushes `voice_state` with
  no `re` to every other connected voice-capable human seat in the room. An accepted `voice_report`
  sends `voice_state` with `re` to the reporter, and pushes `voice_state` with no `re` to every
  other connected voice-capable human seat when rule 8 closes the speaker's voice. An admitted
  `voice_sig` pushes `voice_sig` (no `re`) to `to`'s socket and sends no reply to the sender. On
  `resume`, when voice is enabled and the room has at least 2 human seats, the server pushes one
  `voice_state` (no `re`) to the resuming voice-capable socket after its `room` snapshot. At
  the start of every game, under the same two conditions, it pushes one `voice_state` (no `re`)
  to every connected voice-capable human seat after the opening `turn`. The app shows its mic
  button only once it holds a `voice_state`, so without this push a player who never reconnects
  never sees it.

### 46.3 Error codes and validation ladder

Two new error codes are added to section 7 (neither closes the connection):

| Code | Meaning |
|---|---|
| `VOICE_UNAVAILABLE` | `VOICE_ENABLED` is off, the seat has no `install`, the socket build is below `kVoiceMinBuild`, or the room has fewer than 2 human seats. For `voice_ice` only, also when the server holds no usable `VOICE_TURN_SECRET` (46.6 item 1). |
| `VOICE_NOT_CONSENTED` | `voice_sig` attempted for a pair that is not accepted in the required media direction or is muted by the listener. Dropped; nothing reaches the peer. |

Validation order for every client-to-server `voice_*` message (LOBBY, PLAYING and FINISHED are all
admitted; section 19.2 does not apply):

1. Envelope checks and blanket per-connection rate limit (section 7).
2. `VOICE_ENABLED` off gives `VOICE_UNAVAILABLE`.
3. Socket holds no seat gives `BAD_SEAT_TOKEN`; room gone gives `NO_SUCH_ROOM`; seat token not in
   room or dead gives `BAD_SEAT_TOKEN`.
4. Caller has no `install`, caller build is below `kVoiceMinBuild`, or room has fewer than 2
   occupied human seats gives `VOICE_UNAVAILABLE`. For `voice_ice`, a server without a usable
   `VOICE_TURN_SECRET` also gives `VOICE_UNAVAILABLE` here.
5. Payload field names, types, bounds and target seat checks (46.2) give `BAD_FIELD`.
6. Per-message rate or repeat limits (rule 5) give `RATE_LIMITED`.
7. Consent and mute checks (rules 1 and 2) give `VOICE_NOT_CONSENTED`.

### 46.4 The nine rules (normative)

Per room, the server holds: a consent map keyed by `(speaker seatToken, listener seatToken)` with
states `none`, `asked`, `accepted` and `declined`; a boolean `mic_on` per seat token (default
`false`); and a set `muted_by` per listener seat token holding speaker seat tokens that listener
has muted. Computer seats are never entered into any of these structures.

1. **Direction-checked relay (`voice_sig`).** `voice_sig` from seat A to seat B is relayed only
   when consent is `accepted` and unmuted for the media direction of `kind`:
   - `offer`: requires `(speaker = A, listener = B)` accepted and B has not muted A;
   - `answer`: requires `(speaker = B, listener = A)` accepted and A has not muted B (the answer
     rides the accepted pair in the opposite direction);
   - `ice`: requires `(speaker = A, listener = B)` accepted and unmuted by B, OR
     `(speaker = B, listener = A)` accepted and unmuted by A.
   Anything else is dropped with `VOICE_NOT_CONSENTED` to A and nothing sent to B. A declined or
   muted pair gets no relay at all, so no candidate (and no IP address) ever reaches the speaker.
2. **A listener can never be made to receive.** No `offer` (and no `ice` on a one-way pair) is ever
   relayed to a seat that has muted the speaker (`voice_mute` with `on: true`), declined, or never
   answered (`none` or `asked`). When a listener has already muted speaker S before S sends
   `voice_talk`, S's `voice_talk` does not send `voice_ask` to that listener.
3. **Immediate consent changes and mute privacy.**
   - `voice_mute { "seat": S, "on": true }` adds S to the caller's muted set; `on: false` removes
     S. Muting takes effect on the very next `voice_sig` and pushes `voice_state` to both sides at
     once so the speaker's client closes any open stream. The wire `voice_state` never exposes a
     `"muted"` state: while listener L has muted speaker S, an underlying `accepted` pair `(S, L)`
     is reported as `"asked"` (waiting) in `voice_state`, so a mute cannot be told apart from
     waiting. Unmuting restores the underlying state (`accepted` if previously accepted) and pushes
     `voice_state` to both sides.
   - `voice_answer { "from": S, "accept": true }` moves `(S, L)` to `accepted` (including from
     `declined`, when a listener changes their mind later) and pushes `voice_state` to both sides.
     `accept: false` moves `(S, L)` to `declined` and pushes `voice_state` to both sides.
4. **Own mic only, cleared on disconnect grace, rejoin and room end.** Only a seat itself changes
   its own `mic_on`, via `voice_mic { "on": bool }`. The server clears a seat's `mic_on` to `false`
   and pushes `voice_state` to connected voice-capable seats when:
   - the seat's socket has been disconnected for **10 000 ms** or more on the server's injected
     `Clock` (checked on the one-second sweep);
   - the seat rejoins through `resume` (`mic_on` is always `false` in the `voice_state` sent on
     rejoin, even within the grace);
   - the game ends (`game_over`, entering `FINISHED`) or the seat leaves or is removed.
5. **Sizes and rates.**
   - One `voice_sig` `payload` is at most **4096 UTF-8 bytes** (and at least 1 byte); outside that
     range is `BAD_FIELD` (frames over 8192 bytes remain `TOO_LARGE` per section 1).
   - At most **60** admitted `voice_sig` messages per seat token per **10 000 ms** sliding window
     on the injected `Clock`. The 61st inside 10 000 ms answers `RATE_LIMITED` (not counted against
     the window, connection stays open).
   - `voice_talk` is accepted at most **once per room per seat token**. A second `voice_talk` from
     the same seat in the same room answers `RATE_LIMITED` and sends no `voice_ask`.
6. **Zero storage and payload-free logs.** The server stores no SDP, no ICE candidate and no audio,
   on disk or in logs. A log line for `voice_sig` may carry the room code, message type, sender
   seat, target seat and verdict, and never carries `payload` in whole or in part (neither on relay
   nor on any error). Error frames never echo `payload`.
7. **Old client builds are unavailable.** A human seat whose socket build (section 27) is below
   `kVoiceMinBuild` is listed in `voice_state.unavailable`, is never sent `voice_ask`, is never
   placed in `pairs`, and never blocks `voice_talk` or relay with voice-capable seats in the same
   room.
8. **Report without recording.** `voice_report { "seat": S }` writes one structured log line to the
   server log containing the room code, reporter seat, speaker seat and server clock time only
   (`voice_report room=<CODE> reporter=<seat> speaker=<seat> at_ms=<epoch ms>`), never a display
   name, install, IP or payload. One report alone changes no pair. A repeated report by the same
   reporter against the same speaker in the same game does not count as a second listener. When
   **two different listeners** report the same speaker S in one game, every pair `(S, L)` in the
   room is set to `declined`, S's `mic_on` is cleared to `false`, and `voice_state` is pushed to
   the room. No strike is added to `StrikeStore`, no mute is added to `ChatStore`, and there is no
   ladder across games or rooms: the per-game report set resets at `game_started` of a new game.
9. **Room end, rematch and new joiners.** Consent pairs and mute sets are keyed by seat token, so
   they survive `game_over`, `FINISHED`, a rematch LOBBY, any re-seat and the rematch game for the
   same seats. When a seat leaves and a new person joins that seat (new seat token), every pair
   involving the new seat starts at `none`. When the room is reaped, all voice state is dropped
   with it.

### 46.5 Tests this section requires before it is implemented

Wire tests (`packages/ludo_server/test/c765_voice_consent_wire_test.dart`), real `WireServer`,
real sockets, `FakeClock`, ping barriers, no sleeps: flag off returns `VOICE_UNAVAILABLE` for
every `voice_*` type; solo room (one human plus computer seats) and seat with no install return
`VOICE_UNAVAILABLE`; `BAD_FIELD` for every malformed payload across all `voice_*` types (missing
key, extra key, wrong type, self, unoccupied seat, computer seat, out of range, bad `kind`, empty
and >4096-byte `payload`); two, three and four human seats; a mixed room with computer seats
(never asked, never in `pairs`, `mic_on` or `unavailable`); every one of rules 1 through 9,
including ping-barrier proof that non-consented, declined and muted offers never reach the listener
socket, zone print capture proving no log line contains `voice_sig` payload text, old client build
handling under `kVoiceMinBuild`, two-distinct-listener report cutoff versus single and duplicate
report, and rematch persistence plus fresh `none` state for a new joiner. `voice_ice` is tested
separately in order 768 (46.6).

### 46.6 Relay credentials (`voice_ice`), 2026-12-13 (order 768)

Media between two phones behind carrier NAT needs a TURN relay. The relay is coturn on the game
host (`deploy/coturn/`), checking credentials with `use-auth-secret`, the TURN REST scheme. The
game server and coturn share one secret; the game server mints credentials from it, coturn checks
them, and neither ever sends the secret over the wire.

1. **Configuration.** Read once at start, only when `VOICE_ENABLED` is on:
   - `VOICE_TURN_SECRET`: the shared secret, at least **32** characters and no whitespace. The same
     value is coturn's `static-auth-secret`. Absent, empty, shorter than 32 or holding whitespace
     does not stop the server: it writes one line to stderr naming `VOICE_TURN_SECRET` (never the
     value), and every `voice_ice` then answers `VOICE_UNAVAILABLE`. The other `voice_*` messages
     are unaffected.
   - `VOICE_TURN_HOST`: the relay's DNS name, default `turn.ludo.provefair.app`. A value that is
     not a plain DNS name (no scheme, port, path or spaces) is handled like a bad secret, the line
     naming `VOICE_TURN_HOST`.
   With `VOICE_ENABLED` off neither variable is read and no line is written.
2. **Opaque seat id.** The first `voice_ice` from a seat token in a room draws a fresh opaque id:
   16 random bytes as unpadded base64url (22 characters), from a random source of its own, never the
   dice CSPRNG. It is kept with the room's voice state for that seat token and dropped when the room
   is reaped, so later requests from the same seat carry the same id and a new seat token gets a new
   one. It is not the seat token, not the install and not derived from either.
3. **Reply.** For an eligible seat (46.3 steps 1 to 4), an empty `d` and a request inside the rate
   limit, the server replies to the requester only with `voice_ice` and `re`:
   - `urls`: exactly `["turn:<host>:3478?transport=udp", "turn:<host>:3478?transport=tcp",
     "stun:<host>:3478"]`;
   - `username`: `"<expiry>:<opaque id>"`, where `<expiry>` is the server's injected `Clock` now in
     whole Unix seconds plus `ttl`;
   - `credential`: standard base64 (with padding) of HMAC-SHA1 over the UTF-8 `username`, keyed by
     the UTF-8 secret;
   - `ttl`: **600** (seconds).
   Every request mints anew; nothing is cached or stored beyond the opaque id and the rate window.
4. **Logs.** One line per request in the usual form (`room=<CODE> type=voice_ice id=<id>
   seat=<n> outcome=<ok|code>`). No log line, error frame or start-up line ever carries the secret,
   a `username`, the opaque id or a `credential`.
5. **Rate.** At most **6** admitted `voice_ice` per seat token per **60 000 ms** sliding window on
   the injected `Clock`. The 7th inside the window answers `RATE_LIMITED` (connection stays open)
   and is not counted against the window.
6. **Order of checks.** 46.3 steps 1 to 4, then a missing or unusable secret (`VOICE_UNAVAILABLE`),
   then any key in `d` (`BAD_FIELD`), then the rate (`RATE_LIMITED`).

Tests: `packages/ludo_server/test/c768_voice_ice_test.dart`: real `WireServer`, real sockets,
`FakeClock`: the credential checked against an HMAC computed in the test and against a fixed vector
computed outside Dart; expiry equal to now plus `ttl`; the opaque id distinct per seat, stable per
seat and never the seat token or install; zone print capture proving no log line carries the
secret, a username, an opaque id or a credential; `VOICE_UNAVAILABLE` with the flag off, the
secret missing or short, a solo room, a one-human lobby, an old build and no install; `BAD_FIELD`
for any key; the rate window; and the real `bin/server.dart` writing exactly one line naming
`VOICE_TURN_SECRET`, never its value, and still starting.

## 47. The admin panel, phase A: sign-in, live view, health, two live settings, 2026-12-18 (X266)

Sam's order X266 (2026-12-17). Design: an admin signed in with an allowed Google account sees
the server's live state and changes two settings without a redeploy. Plain HTTP under `/admin`
on the game host, server-rendered HTML in the style of section 44's deletion page. Nothing on
the game socket changes; no client build is involved. Later phases (maintenance mode, the
announcement, chat / matching / computer seat switches, day and week counts, player tools)
are their own sections.

### 47.1 Fairness: what no admin route may do

1. No admin route reads or shows an unrevealed seed, a pending roll or a seat token; sets,
   skips, repeats or replays a roll; moves a token; ends a game; or changes a result. The
   settings in 47.5 are the only things an admin write may change, and neither touches a
   running game's dice or moves.
2. `admin.dart` exports `adminRoutes`, the complete list of `(method, path)` pairs the panel
   answers. A test asserts the list is exactly the one in 47.3 and that no path contains
   `seed`, `roll`, `dice`, `move`, `result`, `winner` or `score`.

### 47.2 Who is an admin

1. Environment `LUDO_ADMIN_SUBS`: a comma separated list of account hashes, each the
   64-hex-character `AccountStore.hashOf(sub)` value of section 44 (HMAC with
   `LUDO_ACCOUNT_SALT`). Whitespace around entries is ignored; an entry that is not 64
   lowercase hex characters stops the server at start with one stderr line naming
   `LUDO_ADMIN_SUBS` (never its value), before the port opens.
2. Environment `LUDO_ADMIN_DIR`: the directory holding `settings.json` and `audit.jsonl`.
3. The panel is **on** only when sign-in is on (section 36), `LUDO_ADMIN_SUBS` holds at least
   one hash and `LUDO_ADMIN_DIR` is set. When it is off, every `/admin` path, the sign-in page
   included, answers exactly what an unknown path answers (the site's 404 page).
4. Membership of any group or any field in an account document never makes an admin. Only the
   environment list does.

### 47.3 Routes

| Method | Path | Session needed | Answer |
|---|---|---|---|
| GET | `/admin/login` | no | 200, the sign-in page: Google's button in redirect mode posting to `/admin/login` |
| POST | `/admin/login` | no | Google's form (`credential`, `g_csrf_token` field equal to the cookie). Allowed hash: 200, the session cookie, and a page that moves on to `/admin` with `<meta http-equiv="refresh" content="0;url=/admin">` plus a plain link (a 303 would not carry a `SameSite=Strict` cookie after Google's cross-site post). Anything else: the 404 page |
| GET | `/admin` | yes | 200, the live page (47.4) |
| GET | `/admin/settings` | yes | 200, the settings page (47.5) |
| POST | `/admin/settings` | yes, fresh | 303 to `/admin/settings` after a change; 400 page on a bad form |
| GET | `/admin/audit` | yes | 200, the last 200 audit lines, newest first |
| POST | `/admin/logout` | yes | 303 to `/admin/login`, session dropped, cookie cleared |

1. Without a valid session, every path in the table but `/admin/login`, and every other path
   starting `/admin/`, answers the 404 page, byte for byte what `/no-such-page` answers, with
   the same status and content type. A wrong method on a session path with a session is 405.
2. Every `/admin` response carries `X-Robots-Tag: noindex, nofollow`,
   `Cache-Control: no-store` and `Referrer-Policy: no-referrer`. `robots.txt` gains
   `Disallow: /admin` under `User-Agent: *`.
3. The pages are English only. They take no JavaScript except Google's sign-in script on
   `/admin/login`.

### 47.4 Sessions and writes

1. A session is 32 random bytes from the server's secure random, base64url without padding,
   kept in memory only (a restart signs the admin out). Cookie `ludo_admin=<id>; Path=/admin;
   HttpOnly; Secure; SameSite=Strict; Max-Age=43200`. A session lives 12 hours from sign-in.
2. Each session carries a write token (16 random bytes, base64url). Every POST except
   `/admin/login` must carry a form field `t` equal to it, else 403 page, nothing changed.
3. **Fresh**: a write is accepted only within 10 minutes of the session's Google sign-in. A
   stale session that posts a write gets 303 to `/admin/login` and nothing changes; reading
   pages stays allowed for the 12 hours.
4. Sign-in attempts are logged as one line `admin_login result=<ok|refused|bad_token|unavailable|form_refused>`.
   A refused attempt with a valid token also logs `hash=<first 12 hex>` so the owner can find
   their own hash to add to the list. No line carries a sub, a name, an email, a token or a
   session id.

### 47.5 The live page and the settings

1. **Live** (`GET /admin`): rooms by state (lobby, playing, finished) from the registry,
   sockets open now, seats held by the computer now, voice sessions in progress now (rooms
   with voice active), tickets in the matching line, the server `version`, uptime, sign-in on
   or off, the geo table row count, and the update floor: the environment value, the floor
   file value, the admin value and the one applied.
2. **Settings** (`/admin/settings`), persisted to `LUDO_ADMIN_DIR/settings.json`, written
   whole to a temporary file and renamed. Read once at start.
   - `voice`: `on` or `off`. At start, a missing key takes `VOICE_ENABLED`. Off means every
     new `voice_*` request is refused `VOICE_UNAVAILABLE` exactly as with the flag off
     (section 46.1); turning it on needs the TURN secret already configured, else the form is
     refused with a line saying why. A running voice session is not torn down by the switch;
     its next signalling message is refused.
   - `min_build`: an integer from 0 to 100000. The floor applied is the largest of
     `MIN_CLIENT_BUILD`, the floor file (section 27 rule 3a) and this value. The page says
     the admin value cannot lower the floor below the other two.
3. An unknown form key, a missing `t`, or a value outside its shape is a 400 page and nothing
   changes. A settings file that cannot be parsed at start is set aside as
   `settings.json.bad-<epoch>`, one line logged, and the server starts on defaults.
4. **Audit**: every accepted write appends one JSON line to `LUDO_ADMIN_DIR/audit.jsonl`:
   `{"at": ISO-8601 UTC, "admin": first 12 hex of the hash, "key": ..., "before": ...,
   "after": ...}`, one line per changed key, flushed before the 303. Sign-in and sign-out
   append `{"at", "admin", "event": "login" | "logout"}`. The file is only appended to.
   If the append fails, the change is rolled back and the page says so (500).

## 48. The admin panel, phase A part 2: maintenance, the announcement, three switches, 2026-12-19 (X266)

Sam's order X266 (2026-12-17), continued from section 47. Five more live settings on
`/admin/settings`, and one public route that tells the app about them before it opens a socket.
Section 47 stands; everything in 47.1 (fairness), 47.3 (routes), 47.4 (sessions, the write token,
the fresh window) and 47.5 items 2 to 4 (file, bad form, audit) applies to these settings too.
`adminRoutes` is unchanged: no new path under `/admin`.

### 48.1 The settings

Each is a key of `settings.json` and a field of the settings form. A key missing from the file
takes the default. A value of the wrong shape in the file sets the file aside as 47.5 item 3 says.

| Key | Values | Default |
|---|---|---|
| `chat` | `on`, `off` | `on` |
| `matching` | `on`, `off` | `on` |
| `computer` | `on`, `off` | `on` |
| `maintenance` | `on`, `off` | `off` |
| `announce_en`, `announce_ar`, `announce_from`, `announce_until` | the announcement, 48.2 | none |

1. **`chat` off.** Every `say` (section 42) is answered `CHAT_UNAVAILABLE` (the existing code)
   right after the payload step of section 42 rule 1 and before the install check. Nothing is
   counted, filtered, stored or relayed, and the mute ladder does not move. Quick messages
   (`emote`, section 25) are not touched.
2. **`matching` off.** A `find_game` (section 33) that does not carry `ticket` is answered
   `MATCHING_UNAVAILABLE` (new error, connection stays open) right after its payload checks and
   before every other check (`ALREADY_SEATED`, the rate limit). Nothing is counted. A
   `find_game` carrying `ticket` (a re-attach) is not touched. Tickets already in the line stay
   and are seated by section 33 item 4 as before, the two-strangers room included.
3. **`computer` off.** `play_computer` and `fill_computer` (section 34) are answered
   `COMPUTER_UNAVAILABLE` (new error, connection stays open) right after their payload checks and
   before every other check. Nothing is counted. Rooms that already hold computer seats play on.
4. **`maintenance` on.** These are answered `MAINTENANCE` (new error, connection stays open) right
   after their payload checks and before every other check, the switches of items 2 and 3
   included: `create_room`, `play_computer`, `fill_computer`, `start_game`, `rematch`, and a
   `find_game` without `ticket`. Nothing is counted. The two-strangers room of section 33 item 4
   is not created while it is on; tickets in the line are still seated into rooms that already
   exist. Everything else is unchanged: a game in progress plays to its end, `join_room` and
   link joins into a lobby that exists still work, `resume` always works. Maintenance never
   closes a room and never touches a running game.
5. **Payload checks** in items 1 to 4 means every check that answers `BAD_FIELD` from the payload
   alone (keys, types, shapes, and values such as `players` outside 2 or 4 for `play_computer`). A
   malformed message gets `BAD_FIELD` whatever the switches say. **A ticket** in items 2 and 4
   means one the line still holds for that `install` (a real re-attach). A `find_game` naming an
   unknown, expired or mismatched ticket is a fresh `find_game` (section 33) and meets the
   switches as one without a ticket.
6. **Precedence.** For one message, `MAINTENANCE` is checked before `MATCHING_UNAVAILABLE` and
   `COMPUTER_UNAVAILABLE`.
7. The switches act on the next message after the write. A switch changes nothing already
   running: a ticket, a room, a game, a voice session (as 47.5 item 2).

New rows for the error table of section 7:

| Code | Meaning |
|---|---|
| `MAINTENANCE` | the server is draining for maintenance; no new game may begin. Section 48. |
| `MATCHING_UNAVAILABLE` | matching strangers is switched off. Section 48. |
| `COMPUTER_UNAVAILABLE` | computer seats are switched off. Section 48. |

An app built before this section shows its generic error for the three new codes. The app that
knows them (a later client order) learns the switches in advance from 48.3 and words each one.

### 48.2 The announcement

1. **Fields.** `announce_en` and `announce_ar`: the text in each language. `announce_from` and
   `announce_until`: when it shows.
2. **Text.** Trimmed of surrounding whitespace, then 1 to 280 characters (UTF-16 code units),
   with the character bans of section 42 rule 1 (no control character, no bidi override or
   isolate, no zero-width character). A line break is a control character and is refused.
3. **Times.** In the form: empty, or `YYYY-MM-DDTHH:MM` read as UTC (the value an HTML
   `datetime-local` input sends). In `settings.json`: an integer of epoch milliseconds, or the key
   absent. When both are set, `announce_from` must be before `announce_until`.
4. **All or nothing.** A form that carries any of the four fields must carry all four, else 400
   and nothing changes. All four empty clears the announcement (the four keys leave
   `settings.json`). Otherwise both texts must be valid (an announcement in one language only is
   refused: Arabic is a first-class language here), and the times as item 3. In the file, a text
   without its partner, or times without texts, sets the file aside.
5. **Showing.** The announcement is showing when it is set and `announce_from` (if set) is at or
   before the server clock and `announce_until` (if set) is after it.
6. **Audit.** One line per changed key, as 47.5 item 4, the four keys each on their own line.
   `before`/`after` carry the stored value (text, epoch ms, or null).

### 48.3 The notice route

`GET /app-notice` (and `HEAD /app-notice`) answers `200` with
`content-type: application/json`, `cache-control: no-store` and a JSON object with exactly these
five keys:

    {"maintenance":false,"chat":true,"matching":true,"computer":true,"announcement":null}

`maintenance`, `chat`, `matching`, `computer` are booleans: `true` when the setting is `on`.
`announcement` is `null` unless it is showing (48.2 item 5); then it is an object with exactly
`en` (string), `ar` (string) and `until` (epoch ms integer, or null when there is no end).
`HEAD` carries the same status and headers and no body. Any other method is `405` with
`allow: GET, HEAD`. The path is exact, a query string is ignored, and it is matched before the
WebSocket upgrade path, as `/app-floor` is (section 40 rule 1). The route answers whether the
panel is on or off; with the panel off every value is its default. Nothing in it is private.

### 48.4 The panel pages

1. The live page's `<dl>` gains five rows, after the eleven of section 47, in this order and
   markup: `<dt>Chat</dt><dd>on|off</dd>`, `<dt>Matching</dt><dd>on|off</dd>`,
   `<dt>Computer play</dt><dd>on|off</dd>`, `<dt>Maintenance</dt><dd>on|off</dd>`,
   `<dt>Announcement</dt><dd>none|waiting|showing|ended</dd>` (`waiting`: set, its
   `announce_from` is still ahead; `ended`: set, its `announce_until` has passed).
2. The settings page has a control for each new key, prefilled with the current value: a choice
   of on and off for the four switches, two text inputs and two `datetime-local` inputs for the
   announcement (times shown in UTC, the page says so). It says, next to maintenance, what it
   does in one line: no new game begins, games in progress finish.

### 48.5 What does not change

Every existing frame, field, close code and route. `/app-floor` keeps its single key. `/health`
gains nothing. No setting here can see or change a seed, a roll, a move or a result.

## 49. Typed chat waits 25 seconds, not 60, 2026-12-20

Players found a minute between typed lines too long in a live game. This section amends section 42
rule 5 only.

1. **The cadence.** One admitted `say` per seat token per 25 000 ms, measured from the last ADMITTED
   one, in place of 60 000 ms. Everything else in section 42 rule 5 holds as written: a
   `CHAT_BLOCKED` or `RATE_LIMITED` line does not move the clock, too soon is `RATE_LIMITED` with
   `d.retry_ms` (ms until admit), and the check sits before the filter.
2. **Old and new together.** An app built before this section keeps its own 60 s rest on the device
   clock and so sends no sooner than it did; the server admits it. An app built after it rests 25 s;
   against a server that still waits 60 s it is answered `RATE_LIMITED` with `retry_ms` and rests for
   that, as rule 5 already provides. No version check is needed. The server ships first.
3. **What does not change.** Quick messages (`emote`, section 25 rule 3: 3 000 ms apart, at most 10 in
   60 000 ms), the 80 code point limit, the filter, the mute ladder, the `chat` setting of section
   48, and every other frame, field and error.
4. **Tests this section requires.** A second line 24 999 ms after the last admitted one is
   `RATE_LIMITED` with `retry_ms` 1; one at 25 000 ms is admitted; a line at +1 000 ms carries
   `retry_ms` 24 000. On the client: after an admit the send button rests about 25 s with a live
   countdown and is ready after it.

## 50. Admin quick messages per audience, and player suggestions, 2026-12-21 (X305)

Sam's order X305, server half. An admin adds quick messages of their own on top of the seventeen
built-in ids (sections 25 and 41), chooses who sees each one, can switch a built-in line off, and
reads the lines players suggest. The built-in ids, their words (owned by the client) and every old
client keep working unchanged. The client half is its own order and implements against this text.

### 50.1 Fairness

1. Everything in this section is words on a chip. No route, frame or file here reads or changes a
   seed, a roll, a move, turn timing, a room's phase or a result; section 47.1 holds whole. A quick
   message, custom or built-in, changes no room state, carries no `seq` and is not in the snapshot,
   the `game_log` answer or the verify record (section 25 rule 5).
2. `adminRoutes` gains the ten rows of 50.9, after the seven of 47.3. No path contains `seed`,
   `roll`, `dice`, `move`, `result`, `winner` or `score` (47.1 item 2 still holds and is tested).

### 50.2 A custom quick message

1. **Id.** `c_` and 8 characters of `a-z0-9`, drawn from the server's secure random when the
   message is added. The prefix keeps every custom id apart from every built-in id. A custom
   message is never deleted, only disabled, so an id is never reused for a different line; a new
   draw that meets an existing id draws again.
2. **English and Arabic text.** Both are required. Arabic is a first-class language here, so a
   line in one language only is refused.
3. **Text rule.** Trimmed, runs of whitespace collapsed to one space, then 1 to 40 Unicode code
   points, with the character bans of section 42 rule 1 checked on the raw text (a line break is
   refused, not folded), and not refused by the chat filter of section 42 rule 6. Forty code
   points keeps a line to the size of a chip.
4. **Sound.** Optional: none, or one of the seventeen clip ids the app already ships for the
   built-in lines: `qc_hi`, `qc_good_luck`, `qc_your_move`, `qc_nice`, `qc_lucky`, `qc_oops`,
   `qc_ha_ha`, `qc_revenge`, `qc_coming`, `qc_back_home`, `qc_no_way`, `qc_good_game`,
   `qc_race_me`, `qc_sparrow`, `qc_sakhnoo`, `qc_qalo`, `qc_whose_are_you`. The `fb_*` clips are
   not offered: they are game cues (your turn, a capture, a win) that players, TalkBack users
   above all, rely on, and a chat line must not sound like one. A client that does not have a
   named clip plays nothing.
5. **Audience.** One of `all`, `signed_in` or `group:<name>`.
   - `all`: every seat.
   - `signed_in`: every seat whose socket presented a known `account_key` (section 44.6), so a
     seat with an account. There are no subscriptions in the product yet; this is their stand in
     and the value a later subscription order replaces or narrows. While sign-in is off nobody is
     signed in.
   - `group:<name>`: the seats whose account hash is in that group (50.3). A guest is never in a
     group.
6. **Enabled.** `on` or `off`. Only an enabled message is shown or admitted.
7. **Limits.** At most 1000 custom messages exist, enabled or not, and at most 40 are enabled at
   once. The catalog frame (50.4) is therefore at most about 10 KB.
8. **Editing.** An admin may change the texts, the sound, the audience and the enabled flag of an
   existing id. The id and the time it was added never change. Every push of a custom line carries
   its current words (50.6 item 3), so an edit reaches every receiver at once.

### 50.3 Groups

1. A group is a name of 1 to 32 characters of `a-z`, `0-9`, `_` and `-`, and a list of account
   hashes, each the 64 lowercase hex characters of `AccountStore.hashOf(sub)` (section 44, the
   form of `LUDO_ADMIN_SUBS`).
2. At most 50 groups, at most 1000 members each. A group may be empty.
3. A group that is the audience of any custom message, enabled or not, cannot be deleted; the
   admin changes those messages first. So no stored message ever names a group that does not
   exist.
4. Being in a group never makes anyone an admin (section 47.2 item 4 holds).

### 50.4 The catalog on the wire

1. **Request.** `quick_catalog` `{ }` with an `id`. Any socket may send it, seated or not; any key
   in `d` is `BAD_FIELD`. It is checked by the blanket per-message limit of section 7 and nothing
   else. The answer is the push of item 2 with `re` set to the request's `id`. From then on the
   socket is **subscribed** until it closes.
2. **The view.** `quick_catalog`
   `{ "v": 1, "messages": [ { "id": string, "en": string, "ar": string, "sound": string|null } ],
   "off": [ string ] }`. `messages` holds every enabled custom message whose audience contains
   the seat this socket holds, in the order the admin added them. A socket with no seat is
   treated as a guest: it sees only `all` messages. `off` lists the built-in ids switched off
   (50.5), in the sheet order of section 41 rule 1. The audience itself and the groups are never
   sent. `v` is this frame's own shape version: a client that reads a `v` it does not know keeps
   only the built-in lines.
3. **A client's starting point.** Until it has a view, a client shows the built-in lines only, all
   on. A client that never sends `quick_catalog` (every build before this section) never receives
   the frame.
4. **Pushes.** A subscribed socket is sent the view again, without `re`, whenever it differs from
   the last view that socket was sent: after an admin write to the catalog (messages, groups or
   built-in switches), and right after the `room` that seats the socket (`create_room`,
   `join_room`, `resume`, `play_computer`, `find_game` seated at once, an accepted knock, the
   waiting line). A socket that leaves its room keeps its last view until the next of those; it
   holds no seat and so cannot send an `emote` anyway. A client asks once per socket, after it
   opens; the pushes keep it current.
5. **Not state.** `quick_catalog` carries no `seq`, changes nothing in the room, is not in the
   snapshot or the `game_log` answer and is not replayed on `resume` (the pushes of item 4 cover a
   resume).

### 50.5 Built-in lines switched off

An admin may switch any of the seventeen built-in ids off, for everyone at once; there is no
per-audience switch for them. An `emote` naming a switched-off id is refused (50.6 item 2). A client
that knows the view hides those chips. An older client still shows them and gets
`EMOTE_UNAVAILABLE`, which it shows as its generic error; that is the cost of switching a line off
while old builds are in use, and the panel says so.

### 50.6 `emote` with a custom id

Section 25 as amended by rule 9 and section 41 holds, with these changes.

1. **Payload.** `emote` `{ "emote": string }` accepts a built-in id (section 41 rule 1) or a string
   of the custom id shape `^c_[a-z0-9]{8}$`. Anything else, a non-string, a missing key or any other
   key is still `BAD_FIELD`. A string of the custom shape is never `BAD_FIELD` for being unknown: a
   catalog can change between a client's view and its send, which is a race, not a malformed
   message.
2. **Available.** Right after the payload step and before the cadence: a built-in id switched off,
   or a custom id that does not exist, is disabled, or whose audience does not contain the
   sender's seat (judged by the seat's account at that moment) is `EMOTE_UNAVAILABLE` (new error,
   connection stays open). Like every refusal before it, it counts toward neither cadence bound.
3. **Answer.** A built-in id is pushed exactly as before, `{ "seat", "emote" }`. A custom id is
   pushed as `{ "seat": int, "emote": string, "custom": { "en": string, "ar": string, "sound":
   string|null } }`, to the sender with `re` and to every other socket of the room without it,
   with the words and sound current at that moment. **Every receiver gets the words**, whether or
   not the line is in its own view: a player outside a line's audience still sees what was said
   to them, and a line edited or disabled after it was sent still renders. Audience decides who
   may send a line, not who may read it.
4. **Cadence** (section 25 rule 3): unchanged, one budget for built-in and custom lines together.
5. **Old clients.** An app built before this section receives an `emote` whose id it does not know
   and ignores it (section 25 rule 6, section 41 item 3); the `custom` key is new and ignored with
   it.

### 50.7 Storage and audit

1. **The catalog** is the file `LUDO_ADMIN_DIR/quick.json`, written whole to a temporary file and
   renamed, read once at start: `{ "v": 1, "messages": [ { "id", "en", "ar", "sound", "enabled",
   "audience", "created_ms" } ], "groups": { name: [ hash, ... ] }, "builtins_off": [ id, ... ] }`.
   A file that breaks any rule of 50.2, 50.3 or 50.5 is set aside as `quick.json.bad-<epoch>`, one
   line `admin_quick result=bad_file` is logged, and the server starts with an empty catalog and
   every built-in on (as 47.5 item 3 does for the settings).
2. **The panel off** (section 47.2 item 3): the catalog is empty, every built-in is on, nothing is
   read or written, and every suggestion is `SUGGEST_UNAVAILABLE`.
3. **Audit.** Every accepted write appends to `audit.jsonl` (47.5 item 4) one line per changed
   thing, `{ "at", "admin", "key", "before", "after" }`:
   - a custom message: `key` `quick:<id>`, `before` null when added, else the stored entry of item
     1 before the write, `after` the stored entry after it;
   - a built-in switch: `key` `quick_builtin:<id>`, `before`/`after` `on` or `off`;
   - a group: `key` `group:<name>`, `before` null when created else `{ "count": int }`, `after`
     null when deleted else `{ "count": int, "added": [12 hex], "removed": [12 hex] }` (first 12
     hex characters of each hash, as the trail names admins);
   - a suggestion: `key` `suggestion:<sid>`, `before` `pending`, `after` `accepted` or `dismissed`.
4. **Order of a write.** The catalog file, then the suggestion mark when there is one, then the
   audit lines, and only then the live catalog, which is what pushes the change (50.4 item 4). If
   any step fails, the earlier ones are undone, the page says so (500) and no socket is pushed
   anything.

### 50.8 Player suggestions

1. **Request.** `suggest_quick` `{ "text": string }` with an `id`.
2. **Ladder**, after the blanket limit: no identity on the socket `BAD_SEAT_TOKEN`, room gone
   `NO_SUCH_ROOM`, a seat token not in the room `BAD_SEAT_TOKEN` (so only a seated socket may
   suggest, in any room state); then the payload: exactly the key `text`, a string, trimmed with
   whitespace runs collapsed, 1 to 40 code points, with the character bans of section 42 rule 1,
   else `BAD_FIELD`; then **availability**: the panel off, or the `chat` setting of section 48.1
   off, is `SUGGEST_UNAVAILABLE` (new error; a server that stores nothing takes nothing, and the
   switch that stops typed text stops this typed text too); then **the mute**: a seat whose install
   is under a section 42 mute or chat-off gets `CHAT_MUTED` with the same `d` as section 42 rule 4;
   then **the count** of item 4; then **the filter**: text refused by section 42 rule 6 is
   `SUGGEST_REFUSED` (new error). A refused suggestion does not move the section 42 mute ladder.
3. **Answer.** `suggest_quick` `{ }` with `re`, to the sender only. Nothing is broadcast.
4. **The count.** At most 3 suggestions per 24 hours (rolling), counted separately per socket, per
   account (when the seat has one) and per install (when the seat has one); all that apply must
   have room. Every request that reaches this step and has room counts, whether the filter then
   takes it or not, so the filter cannot be probed for free. Over the count, or with 500
   suggestions already pending, the answer is `SUGGEST_LIMIT` (new error) with `d.retry_ms`: the
   milliseconds until the oldest counted request leaves the window, or null when the pending list
   is full. The per-account count is rebuilt from the file at start; the other two are kept in
   memory only.
5. **What is kept.** One line appended to `LUDO_ADMIN_DIR/suggestions.jsonl`:
   `{ "id": "s_" + 10 of a-z0-9, "at": epoch ms, "text": string, "account": 12 hex | null }`, where
   `account` is the first 12 hex characters of the seat's account hash. No name, install, IP,
   room, seat or country is written. Accepting or dismissing appends
   `{ "id", "at", "status": "accepted" | "dismissed" }` (and `"pending"` when an undone write puts it
   back); the file is only appended to. The text never reaches a log line. A failure to append is
   `SUGGEST_UNAVAILABLE`, logged with the error type only.
6. **Old clients** never send `suggest_quick`.

### 50.9 The panel pages

Routes added to the 47.3 table. Section 47.3 items 1 to 3 and 47.4 (session, write token `t`,
the 10 minute fresh window, 404 without a session, 405 for a wrong method) apply to each.

| Method | Path | Answer |
|---|---|---|
| GET | `/admin/quick` | the custom messages (id, both texts, sound, audience, enabled) and a form of the seventeen built-in switches |
| GET | `/admin/quick/new` | the add form; `?from=<sid>` of a pending suggestion prefills its text into the Arabic field when it holds an Arabic letter, else the English field, and carries `from` |
| POST | `/admin/quick/new` | fields `t`, `en`, `ar`, `audience`, optional `sound` (empty for none), `enabled` (`on` by default), `from`; 303 to `/admin/quick` |
| GET | `/admin/quick/edit` | `?id=<custom id>`, the edit form; an unknown id is a 400 page |
| POST | `/admin/quick/edit` | fields `t`, `id`, `en`, `ar`, `audience`, optional `sound`, `enabled` (kept when absent); 303 to `/admin/quick`; nothing changed is a 303 with no write |
| POST | `/admin/quick/builtins` | `t` and any of the seventeen ids as `on`/`off`; 303 to `/admin/quick` |
| GET | `/admin/groups` | every group with its members in a textarea, what uses it, and a new group form |
| POST | `/admin/groups` | `t`, `name`, `members` (hashes separated by whitespace or commas; replaces the list; creates the group when new), or `t`, `name`, `drop=yes` to delete; 303 to `/admin/groups` |
| GET | `/admin/suggestions` | pending suggestions, newest first, at most 200: time (UTC), text, signed in or guest, a Use link to `/admin/quick/new?from=<sid>` and a Dismiss button |
| POST | `/admin/suggestions` | `t`, `dismiss=<sid>` of a pending suggestion; 303 to `/admin/suggestions` |

1. An unknown form key, a missing required field, or a value outside its rule is a 400 page and
   nothing changes. The Arabic text field has `dir="rtl"` and `lang="ar"`; a suggestion's text is
   shown with `dir="auto"`. Every value reaching markup is escaped.
2. A `from` that is not a pending suggestion when the form is saved adds the message and marks
   nothing.
3. Every page's navigation gains links to Quick messages, Groups and Suggestions.

### 50.10 Errors

New rows for the error table of section 7. Every one leaves the connection open.

| Code | Meaning |
|---|---|
| `EMOTE_UNAVAILABLE` | an `emote` naming a built-in line switched off, or a custom id that is unknown, disabled or not for the sender's audience. Section 50.6. |
| `SUGGEST_UNAVAILABLE` | suggestions are not taken: the panel is off, typed chat is switched off, or the store failed. Section 50.8. |
| `SUGGEST_LIMIT` | the sender's 3 suggestions per 24 hours are spent (`d.retry_ms`), or 500 are pending (`d.retry_ms` null). Section 50.8. |
| `SUGGEST_REFUSED` | the chat filter refused the suggested text. Section 50.8. |

The section 5 tables gain: client to server `quick_catalog` `{ }` and `suggest_quick`
`{ "text": string }`; server to client `quick_catalog` (50.4 item 2) and `suggest_quick` `{ }`, and
`emote` gains the optional `custom` object (50.6 item 3).

### 50.11 What does not change

The seventeen built-in ids, their words and sounds (client owned), the section 25 cadence, the
states that admit an `emote`, typed chat (`say`), the verify record, the snapshot, `game_log`,
`/app-notice`, every existing route, frame, field and error, and the settings of 47 and 48.

## 51. Profile photo and the weekly league, 2026-12-21 (X308)

Sam's order X308, server half. A signed-in player can set a small profile photo, and every
signed-in player who finishes a game this week is ranked in a weekly league of players of a similar
level. Guests are unchanged: they have no account, so a guest keeps any photo on the device (the
client's job) and is in no league. The client half is its own order and implements against this
text.

### 51.0 Fairness

Nothing in this section reads or changes a seed, a roll, a move, turn timing, a room's phase or a
result. The league reads only the points section 44.5 already awards, after `game_over`, through the
same `recordGame` call; it awards nothing of its own and gives no reward that touches play. The game
socket and every game frame are unchanged: seats do not carry photos (decision 51.7 item 3).

### 51.1 The photo

1. **On or off.** Photos are on only when sign-in is on (section 36.2) and `LUDO_PHOTO_DIR` names a
   directory. The server creates it if missing, sets it to mode 0700 and probes it with a write at
   start; a directory that cannot be used stops the server before the port opens, the stderr line
   naming `LUDO_ACCOUNT_DIR or LUDO_PHOTO_DIR`, never a value. The start log prints `photos: on` or
   `photos: off`.
2. **The id** is 16 bytes from the CSPRNG as 32 lowercase hex characters, new on every upload. The
   account file keeps it in the field `photo`. The file is `LUDO_PHOTO_DIR/<id>.webp`, mode 0600,
   written whole to a temporary file and renamed. No name, hash or account appears in the file name.
3. **`PUT /account/photo`**: bearer (44.4.1 item 2), header `content-type: image/webp` exactly
   (case and surrounding spaces ignored), the body is the WebP bytes, at most 65536. The server checks
   the bytes (51.2), writes the new file, points the account at it, then deletes the previous file.
   If writing the account fails, the new file is removed and the old photo stays. Answer 200
   `{ "photo": "<id>" }`.
4. **Limits.** Uploads count against the shared per-IP window of 36.4 (10 writes per 60 seconds over
   every POST, PUT and DELETE account route) and, separately, 6 upload attempts per account per
   rolling hour, accepted or refused. Either is 429 `RATE_LIMITED`. The per-account count is kept in
   memory only.
5. **`DELETE /account/photo`**: bearer, no body. Clears `photo` and deletes the file. Answer 200
   `{ "removed": bool }` (false when there was no photo).
6. **Where the id is shown.** `GET /account/profile` gains `"photo": "<id>"`, and each entry of
   `GET /account/friends` and of the 44.4 `friend` answer gains `"photo": "<id>"`, both only when a
   photo is set: an account with no photo answers exactly the 44.4 key sets, so old clients see
   nothing new. The league rows (51.3) carry it the same way.
7. **Account deletion** (36.4, 36.5 and the 44.1 web page) deletes the photo file in the same call
   that deletes the account file.
8. **Order of checks** on `/account/photo`: the method (`PUT` or `DELETE`, else 405 with
   `allow: PUT, DELETE`), the per-IP 429 window, `SIGN_IN_OFF`, `PHOTO_OFF`, the bearer (401
   `NO_ACCOUNT`); then for PUT the per-account 429, the content type (400 `BAD_PHOTO`), the size (413
   `TOO_LARGE`, the declared length checked first and reading stopped at the cap), the WebP check
   (400 `BAD_PHOTO`). A store failure is 500 `STORE_FAILED`. Log lines carry the route and the outcome
   (for a refused photo, the check's reason word) and never a key, a hash, a name or a photo id.

### 51.2 What a photo must be

The server never decodes the picture. It reads only the container and the header bytes that carry
the size, bounds-checked, and refuses everything else with 400 `BAD_PHOTO`:

1. `RIFF`, a little-endian size equal to the byte count minus 8, `WEBP`; then chunks (four letters,
   a little-endian length, the data, a pad byte after an odd length) that end exactly at the end.
2. Only these layouts: one `VP8 ` chunk; one `VP8L` chunk; `VP8X` then one `VP8 ` or `VP8L`; `VP8X`
   then `ALPH` then `VP8 ` with the VP8X alpha flag set. Nothing else, in particular no `ANIM`/`ANMF`
   or animation flag (no animated photos) and no `EXIF`, `XMP ` or `ICCP` chunk or flag (an EXIF
   block can carry a location; the client strips metadata when it encodes). VP8X reserved bits and
   bytes must be zero and its length exactly 10.
3. `VP8 `: a key frame (frame tag bit 0 is 0), version 0 to 3, show-frame bit set, first partition
   length within the chunk, start code `9d 01 2a`, 14-bit width and height not zero. `VP8L`: signature
   `0x2f`, version bits 0. With VP8X, its canvas must equal the image's width and height.
4. Each side 64 to 512 pixels, and the longer side at most 5/4 of the shorter (the client sends a
   square crop; a little slack is allowed for encoders).

### 51.3 The weekly league

1. **The week** is the ISO week in UTC: Monday 00:00:00.000 UTC to the next Monday, keyed
   `YYYY-Www` with the ISO week-numbering year (`2026-W53` runs from 2026-12-28; 2027-01-04 is
   `2027-W01`). A game counts in the week its `at_ms` (44.6 item 4, the server clock) falls in.
   Nothing runs at the turn of the week: totals are kept under their week key and a new key starts
   from zero.
2. **What is kept.** `recordGame` (44.6) adds to the account file, beside the 44.2 fields: `week`
   (key), `week_points` (the sum of the `place_points` of this week's games), `week_games`,
   `week_ms` (the `at_ms` of the last game that added points, or of the first game of the week while
   it has none) and `week_league` (51.3 item 3, fixed at the first game of the week from the level
   before that game). When a game opens a new week and the stored week is the week right before it,
   the stored values move to `prev_week`, `prev_points`, `prev_games`, `prev_ms`, `prev_league`;
   otherwise the `prev_*` values are cleared. Points, wins, losses, levels and history are exactly
   as section 44 computes them.
3. **Leagues** are bands of level, the simplest model that is fair without hidden grouping: league 1
   is levels 1 and 2, league 2 levels 3 and 4, league 3 levels 5 and 6, league 4 levels 7 to 9,
   league 5 level 10 and up. A player's league for a week is fixed at their first game of the week,
   so a table never loses a player mid-week when they level up. There is no promotion or relegation
   step: the league follows the level, which only rises. The client shows a move between leagues by
   comparing `last_week.league` with `league`.
4. **Who is in a table.** Every signed-in account with at least one recorded game in the week, in
   its league for that week, a loss-only week included (0 points).
5. **Ranking.** Most `week_points` first; equal points, the smaller `week_ms` first (who got there
   first); still equal, the account hash in byte order. Ranks are 1, 2, 3, ... with no shared rank.
6. **`GET /account/league`**: bearer. Same ladder as the 44.4 GET routes (405 with `allow: GET`,
   `SIGN_IN_OFF`, 401 `NO_ACCOUNT`; not counted by the 429 window). Answer 200:

   ```
   { "week": "2026-W52", "ends_ms": int, "seconds_left": int,
     "league": int,            // the caller's league this week, or the league of their level
     "players": int,           // accounts in that table
     "rows": [ { "rank": int, "name": string, "level": int, "points": int,
                 "photo"?: string, "me"?: true } ],   // best first, at most 30
     "me": { "rank": int, "points": int } | null,       // null: no game this week yet
     "last_week": { "week": string, "league": int, "rank": int, "players": int,
                    "points": int } | null }            // null: no game last week
   ```

   `name` is the account's name as profiles and friend lists already show it; `level` is the
   current level; `points` are week points; `photo` and `me` appear only when true. `ends_ms` is the
   next Monday 00:00 UTC and `seconds_left` the whole seconds to it from the server clock.
   `last_week` is the final standing of the week before the current one, kept until that week is
   two weeks old.
7. **Cost.** Tables are built by reading every account file (the same walk 44.3 item 3 accepts) and
   reused for 60 seconds, so a new result can take up to a minute to show; the build happens again
   at once when the week key changes and after a deletion through the server or the panel.

### 51.4 Moderation

1. `adminRoutes` gains, after the 50.9 rows: `GET /admin/photos` (a form with one field, `photo`,
   the 32 characters of the photo's address) and `POST /admin/photos` (`t`, `photo`). Session, write
   token, fresh window and unknown-field rules are those of 47.3, 47.4 and 50.9. The navigation
   gains Photos. No path names a game secret.
2. A `photo` that is not 32 hex characters (case-insensitive) is 400. Otherwise the audit line
   `{ "key": "photo:<id>", "before": "present", "after": "removed" }` is appended first; when it
   cannot be, nothing is removed (500). Then every account holding that id is cleared and the file
   deleted, and the page says whether anything was there. Photos off answers 400.

### 51.5 Privacy

The privacy page (both languages, date 2026-12-21) gains one paragraph under the game record: the
server keeps one small photo if set, shows it beside the name to other players and deletes it on
removal or account deletion; and it keeps this week's and last week's points so the players of the
weekly league see name, level, photo and weekly points. A player who adds you now sees the photo
too. Under "What you type" it gains the sentence on quick message suggestions (50.8 item 5): the
text, the time and, when signed in, the first 12 characters of the coded account number; no name,
IP address or room. Data safety: "Photos" (user-provided, optional, linked, not shared, deletable)
is new collected data; Sam updates the Play form before the client half ships.

### 51.6 Files and old clients

The `photo`, `week*` and `prev_*` fields are written only when they hold something (a set photo, a
recorded week), so an account that uses neither keeps exactly the 44.2 key set, and
`AccountStore.read` returns the file as stored. A file written before this section needs no
migration: a missing field reads as its default. Old clients never call the new routes and see no
new key while no photo is set. `LUDO_PHOTO_DIR` is a new, optional environment variable; the deploy
files do not set it yet, so photos stay off in production until a deploy change mounts a volume for
it.

### 51.7 Decisions

1. Upload over HTTP `PUT`, raw bytes, not JSON or multipart: smallest body, no base64 growth, no
   parser. Reason: the client already holds a compressed WebP.
2. Header-only validation with a strict whitelist of chunk layouts, metadata refused rather than
   stripped: the server never rewrites a user's bytes and never runs an image decoder.
3. Seats in a game do not carry the photo: game frames stay as they are and a guest seat could not
   have one anyway. A later order can add it.
4. Leagues by level band, not by rolling groups of 30: membership is stable and explainable, and no
   group assignment has to be stored. If a band grows large, a later order can split it.
5. Tie-break by who reached the points first, then by hash: deterministic and does not reward
   grinding losses.
6. Long cache on photos (`cache-control: public, max-age=31536000, immutable`): the id changes on
   every upload. A removed photo may still show from a cache that already holds it.

### 51.8 The photo address

`GET /photo/<id>.webp` and `HEAD`: 200 with the stored bytes, `content-type: image/webp`,
`cache-control: public, max-age=31536000, immutable`, `x-content-type-options: nosniff`,
`content-security-policy: default-src 'none'; sandbox`. Any other method under `/photo/` is 405
with `allow: GET, HEAD`. Anything that is not exactly `/photo/` + 32 lowercase hex + `.webp`, an
unknown id, photos off or sign-in off is 404 with an empty body and `cache-control: no-store`; the id
is matched before any path is built, so no other file can be named. No auth: an id is unguessable,
and a photo is shown to other players by design.

### 51.9 Errors

New HTTP `code` values, beside those of 36.4 and 44.4:

| Status | `code` | When |
|---|---|---|
| 503 | `PHOTO_OFF` | `PUT` or `DELETE /account/photo` while photos are off (51.1 item 1) |
| 400 | `BAD_PHOTO` | the content type is not `image/webp`, or the bytes fail 51.2 |

Reused: 413 `TOO_LARGE` (over 65536 bytes), 429 `RATE_LIMITED` (51.1 item 4), 401 `NO_ACCOUNT`, 503
`SIGN_IN_OFF`, 500 `STORE_FAILED`.

### 51.10 What does not change

The game socket, every game frame, the snapshot, the verify record, how points, levels, wins and
losses are computed (44.5), the friend rules, every existing route and its key sets while no photo
is set, and guests.

## 52. The room link page offers no code, 2026-12-23 (X311, order 789)

The page a friend without the app sees at `/r/<id>` showed the link id as a "Room code" with a copy
button and told them to type it in the app. A link id (section 31) is not a room code (section 32),
and the app's join field takes at most six symbols, so it refused what the page had offered. This
section amends the second paragraph of section 9.

1. **The page.** It shows no code and has no copy button. The link id is only in the URL behind the
   "Open in ProveFair Ludo" button, never in the heading, the `<title>` or any other text. A friend
   without the app is told to install it and open the same link again. The button, the Google Play
   link and the closed-test steps stay.
2. **`/r/room.js` is gone.** The page has no script. A cached old page asking for it gets the 404 any
   malformed id gets. The page's `content-security-policy` is unchanged.
3. **What does not change.** The room code, how it is typed or given by voice, the not-found page for
   a cut-off link, the link id, every other route, and every frame and error.

## 53. Player rules, report and hide, photo rules, 2026-12-23 (X312, order 793)

Section 51 shows the names and photos of strangers in the weekly league and of friends in the
profile. This section adds the rules page and records what the app does so a player can report or
hide one. No game frame, account route or key set changes, and neither does the league ranking.

1. **The page.** `GET` and `HEAD` of `/rules` and `/rules/`, not redirected. Status, headers
   (`content-security-policy`, `vary: accept-language`, `cache-control`, `nosniff`,
   `referrer-policy`, the `Link` canonical and alternates of `/rules`), the 405 for any other method
   and the language choice are those of `/privacy`, through the same handler. No script. English
   or Arabic (rtl), with the `lang-switch` link. Section ids: `names`, `chat`, `voice`, `photos`,
   `report`, `action`, `contact`; `contact` is left out without `PRIVACY_CONTACT_EMAIL`. It links to
   `/privacy`, `/privacy` links to it in both languages, and `privacyLastUpdated` and
   `rulesLastUpdated` are 2026-12-23. It is not in the sitemap or `infoPagePaths`.
2. **What it may claim.** Reports from the chat and player buttons open a mail to us, we read them,
   we remove photos that break the rules (51.4), hiding a player works on that phone only, and voice
   is not recorded. A voice report sends no mail: it is the log line and the two-listener cutoff of
   46 rule 8. Typed chat is filtered as in section 42. No response time is promised and no action is
   named that the server cannot carry out.
3. **Player sheet (app).** A league row that is not the player's own, or a friend row in the profile
   (not its remove button), opens a sheet with the photo, name, level, **Report** and **Hide this
   player**. Report opens a mail with the real name, the photo id or "no photo", where the player was
   seen (league or friends) and the UTC time. If the mail app does not open, the sheet says so.
4. **Hide (app).** Stored on the device only, keyed on the photo id when there is one, else on the
   name. A hidden row shows "Hidden player" with initials and no photo; its sheet offers "Show
   again" and still reports. A new photo by the same player is not covered. Nothing is sent to the
   server.
5. **Photo rules (app).** Signed in only: before the first upload a short screen states who sees the
   photo and what is not allowed, and links to `/rules`. The picker opens only after "I agree", which
   is stored on the device. A guest's photo never leaves the phone and skips the screen.

## 54. The server's own counts, 2026-12-25

Answers five questions a week: how many people play, whether new players come back, how many games
are finished, whether a room made for friends becomes a game, and how often connections drop. No
frame, route or key set changes and the app is not touched: the server counts what it already sees.
Nothing is sent to any other company.

1. **Switch.** `LUDO_METRICS_SALT` empty or unset is counting off, and nothing of this section is
   kept. Set, it must be at least 32 characters with no whitespace, and `LUDO_METRICS_DIR` must be
   set and writable; otherwise the server stops at start naming the variable. The start log prints
   `counts: on` or `counts: off`.
2. **Events.** Each adds to a daily total. `mode` is `friends`, `open` or `computer`, fixed when the
   room is made: an open room filled with computer seats stays `open`.

   | Event | With | When |
   |---|---|---|
   | `room_created` | `mode`, `seats` | a room is made, by a player or by the waiting line |
   | `player_joined` | `via` (`link`, `code`, `public`) | a seat after the host's is taken; an accepted knock is `code` |
   | `game_started` | `mode`, `humans`, `computers`, `rematch` | every game, first or rematch |
   | `game_finished` | `mode`, minutes, rolls | a move won the game |
   | `game_abandoned` | `mode`, `reason`, minutes, rolls | `absence`: the others left; `idle`: the room was removed while playing; `restart`: item 3 |
   | `lobby_expired` | `mode`, `humans`, `rematch` | a lobby was removed without a game |
   | `connection_lost`, `connection_resumed` | `mode`; for a loss, `by` | during a game only. `network` is a socket that ended by an unanswered ping, a reset or with no close frame; `app` is one the app closed |

3. **Stopping.** On SIGTERM each game being played is counted `game_abandoned` with `restart`, the
   store is written, and the sockets the server then closes are not counted. A crash loses at most
   the last minute.
4. **Coming back.** When a game starts, each human seat's install id is held as HMAC-SHA256 under
   the salt with its first day and the days it played on. A day is a day in UTC+3; a week runs
   Tuesday to Monday. `weekly.json` carries one row a week: `players`, `new_players`, how many of the
   new ones played again on day 1, on day 7 and on any day from 1 to 7, friend rooms made and played,
   games by mode, and connections lost and resumed. `full_week` is false for a week still running or
   one counting began inside of; `back_final` is true once day 7 has passed for all its new players.
   Everybody is new in the first week, and so is a player who returns after item 5's delete.
5. **Kept for.** A device entry is deleted 60 days after its last game, a day's totals after 90
   days, a week's row after 104 weeks.
6. **Never kept.** A name, account, room code, IP address, country, chat or voice. The salt is its
   own, so an entry cannot be matched to a strike record (section 32) or an account (section 36).
   No hash reaches a log line, a frame or `weekly.json`.
7. **Privacy page and Data safety.** `/privacy` in both languages gains "Counting games", the
   advertising heading says "no third-party analytics", and `privacyLastUpdated` is 2026-12-25. On
   Google Play this is "Device or other IDs" and "App activity: other actions", purpose Analytics,
   collected, not shared, deleted automatically. The page must be live and Sam must have updated the
   form before the salt is set in production.

## 55. The ads switch, 2026-12-29 (X330a)

The admin panel gains a fifth switch, `ads`, and `GET /app-notice` gains one key that tells the app
whether it may show ads and under which limits. The switch is off by default. No game frame, roll,
move, timer, point or league value reads it: ads are outside fairness.

1. **The switch.** `settings.json` takes `"ads": "on"` or `"ads": "off"`, like the four switches of
   48.1; absent is off. Any other value sets the file aside as 48.1 does. The settings form takes
   `ads=on` or `ads=off`; any other value is `400` and changes nothing. A change writes one audit
   line with `key` `ads` and `before`/`after` `on` or `off`. With the panel off the switch is off.
2. **The notice key.** `/app-notice` (48.3) carries a sixth key, `ads`. It is `null` while the
   switch is off. On, it is an object with exactly four whole numbers:

       {"grace_games":2,"every_games":3,"gap_seconds":300,"daily":6}

   `grace_games` is how many finished games after install show no ad; `every_games` is at most one
   ad per that many finished games; `gap_seconds` is the least time between two ads; `daily` is the
   most ads in one local day. They are server constants, changed by a deploy, not by the panel.
3. **Old apps.** Apps built before this section ignore unknown keys (48.3), so the new key changes
   nothing for them.
4. **The panel pages.** The live page gains `<dt>Ads</dt><dd>on|off</dd>` after Maintenance and
   before Announcement. The settings page gains an on and off choice named `ads`, with one line
   saying it shows one full-screen ad after some finished games, never during a game.
5. **What an app must do.** Treat a missing key, a `null`, an unreadable notice or any value outside
   this shape as ads off. Show an ad only when no room socket is open and no matching ticket is
   waiting, so an ad never meets a running turn or voice chat.

## 56. The app-ads.txt file, 2026-12-29 (X330b)

AdMob checks that ads in an app are sold by the app's own publisher account by reading
`/app-ads.txt` on the developer website named on the Google Play listing. The server serves it.

1. **The route.** `GET /app-ads.txt` answers `200`, `content-type: text/plain; charset=utf-8`,
   `cache-control: public, max-age=86400`, and exactly one line:

       google.com, pub-XXXXXXXXXXXXXXXX, DIRECT, f08c47fec0942fa0

   with the configured publisher id; `f08c47fec0942fa0` is Google's certification authority id.
   `HEAD` has the same status and headers and no body; any other method is `405` with
   `allow: GET, HEAD`. With no publisher id configured the route is the site's ordinary `404`.
2. **The variable.** `ADMOB_PUBLISHER_ID` holds the id. Unset or empty is no id. Any value that is
   not `pub-` followed by 16 digits stops the server before the port opens, exit 64, naming the
   variable. The id is public: it is printed in the file itself.

## 57. Countries the store does not reach, 2026-12-29 (X321)

Google Play is not offered in every country. A player there who is below the update floor
cannot update, so the forced update would lock them out for good.

1. **The list.** `LUDO_FLOOR_EXEMPT_COUNTRIES` is a comma-separated list of two-letter
   country codes, for example `SY` or `SY,CU`. Spaces around a code are trimmed and a code
   is accepted in either case. Absent or empty means no country is exempt. An empty item
   between commas is ignored. Any other item that is not exactly two ASCII letters stops
   the server at start with a line on stderr naming the variable, before the port opens.
2. **Which floor applies.** A request whose client address resolves (section 39, the same
   address the rate limits use) to a listed country gets the environment's
   `MIN_CLIENT_BUILD` as its floor. The floor file (section 27 rule 3a) and the admin value
   (section 47.5) do not apply to it. Every other request, and every address whose country
   is unknown, gets the floor as before.
3. **The environment floor stays binding everywhere.** It is the lowest build the wire can
   serve. A change to the wire that an older app cannot handle raises `MIN_CLIENT_BUILD`,
   not only the floor file.
4. **Sockets.** Section 27 rule 4 applies with the floor of rule 2. `min_build` in the
   `UPDATE_REQUIRED` error is the floor that was applied.
5. **`GET /app-floor`.** For a listed country `min_build` and `latest_build` are both the
   environment's `MIN_CLIENT_BUILD`, so the home screen shows neither the update banner
   nor the soft notice above it.
6. **What is logged.** The refusal line of section 27 rule 4 gains the country:
   `room=- type=- id=- seat=- outcome=UPDATE_REQUIRED build=<build> country=<CC>`, with
   `country=-` when unknown. A socket that is admitted only because of this section (its
   build is below the floor everyone else gets) logs one line
   `room=- type=- id=- seat=- outcome=floor_exempt build=<build> country=<CC>`. No address,
   code or name goes on either line.
7. **Privacy page.** The country section says, in both languages, that the country code is
   also used to decide whether an update is required where the store is not available, and
   is written without the address to the server's technical log when an app is out of date.

## 58. Names that break the rules, 2026-12-31 (X314, order 801)

The rules page says which names are not allowed. Typed chat is filtered (section 42), names were
not. A name that breaks the rules is now shown to nobody. It never stops the player from playing:
the seat is taken as usual, under a neutral name. No frame, route, key or error changes.

1. **The neutral name** is `Player`, one word in every language.
2. **When a name is replaced.** `shownName(name, blocked)` in `lib/src/display_names.dart`, a pure
   function with no I/O, answers `Player` when the name matches the admin's list (rule 4) or when
   `containsBlocked` (section 42 rule 6) is true for it, and otherwise the name unchanged. The empty
   name of section 36 stays empty.
3. **Real family names.** Some family names read like a blocked word. Before `containsBlocked` runs,
   whole words of the name that are on a short allowed list are taken out, compared without letter
   case and without the digits at the end of the word (`Zoubi99` is read as `Zoubi`), and only the
   rest is tested. The list: `Zoubi`, `Zoubie`, `Zoubbi`, `Zubi`, `Zubie`, `Zubbi`, `Zoobi`,
   `Zoobie`, `Zobi`, `Zobie`, `Zobbi`, `Alzoubi`, `Zibi`, `Cumming`, `زامل`, `الزامل`. It is a
   `const` set in the same file. The admin's list is checked first and on the whole name, so an
   allowed word can still be blocked there. `Dick`, `Khara`, `Kos` and `Tiz` are names somewhere
   too, and stay replaced: most players here read them as the insult.
4. **The admin's list.** A new key of `settings.json` and field of the settings form,
   `blocked_names`: at most 100 names of 1 to 40 characters, default none. In the form it is one
   text area, one name per line; lines are trimmed and empty lines dropped, an empty field clears
   the list. In the file it is a list of strings. Two names are the same when they are equal after
   dropping every invisible format character (Unicode category Cf, the zero-width ones among them),
   trimming, turning every run of whitespace into one space and lower-casing; the first spelling is
   kept. Characters are counted as in section 4, and names are counted after repeats are dropped. Too
   many names or a name too long is the 400 page and nothing changes. A form without the field
   leaves the list alone. A wrong shape in the file, or one past these limits, sets the file aside
   (47.5 item 3). The audit line has the key `blocked_names` with the two lists as `before` and
   `after`; the server log line carries only the two counts, never a name.
5. **Seats.** The name in `create_room`, `join_room`, `find_game` and `play_computer` is checked as
   section 4 says and then replaced by rule 2, once, when the player takes a seat, knocks or
   enters the line. Whatever reads the seat afterwards (snapshot, pushes, history of the other
   player) has the shown name. A change of the admin's list acts on the next such message; a seat
   already taken keeps its name until the room ends.
6. **Accounts.** The account file keeps the name Google gave, so taking a name off the list brings
   it back. Every answer that carries an account name applies rule 2 when it is built:
   `POST /auth/google`, `GET /account/profile` (the name and the `name` of every opponent in
   `history`), `GET /account/friends`, `POST /account/friends/add`, and the rows of
   `GET /account/league`. A league table is reused for up to 60 seconds, so a change may take that
   long to show there.
7. **The rules page** (section 53), under Names, says in both languages that a name that breaks
   the rules is shown as `Player`. `rulesLastUpdated` is 2026-12-31.
8. **Hate names and staff names (order 806).** `shownName` also answers `Player` for the names
   below, on every server and with an empty admin's list. They are `const` sets in
   `display_names.dart`; the chat filter does not change. The name is first folded as in section 42
   item 6, so letter case, accents, look-alike letters, hamza forms and invisible characters make
   no difference. Digits at the end of a word do not count (`Hitler88`), and a word is read once as
   written and once with digits as letters (`Adm1n`).
   - **A whole word anywhere in the name:** `hitler`, `hitlar`, `nazi`, `nazis`, `neonazi`, `daesh`,
     `daech`, `admin`, `admins`, `administrator`, `moderator`, `هتلر`, `نازي`, `النازي`, `داعش`,
     `داعشي`, `الداعشي`, `ادمن`, `الادمن`, `ادمين`, `الادمين`. The same words also match when they
     are all the letters of the name, written apart (`A d m i n`, `Neo-Nazi`).
   - **Anywhere in the letters of the name, spaces and signs dropped:** `provefair`, `ludorng`.
   - **Only as the whole name, spaces and signs dropped:** `support`, `supportteam`, `staff`,
     `system`, `ludosupport`, `ludostaff`, `ludoteam`, `ludoofficial`, `الدعم`, `الدعم الفني`,
     `فريق الدعم`, `الادارة`, `ادارة اللعبة`.
   `Isis`, `Osama`, `Saddam`, `Nazia`, `Nazih`, `مشرف` and `المشرف` are people's names and stay.
   `Nazi` is a given name in some places and is replaced all the same, for the reason given in
   rule 3.

## 59. The rules are accepted once, 2026-12-31 (X314, order 802)

App only: no frame, route, key or error changes. Other players see a name and a typed message, so
the player accepts the rules (section 53) before the first of either leaves the phone.

1. **One answer per device.** The preference `player_rules_agreed` (bool) covers names and typed
   messages. The photo answer (section 53 item 5) stays its own. A read that fails counts as not
   accepted. A write that fails does not stop the player: the answer holds until the app closes and
   is asked for again next time.
2. **The name dialog.** While not accepted, the dialog shows the rules line and a link to `/rules`
   under the field, and its button reads "Agree and save", or "Agree and play" when a play button
   opened it. That press is the acceptance: no extra tap. An empty name is refused as before and
   accepts nothing; Cancel accepts nothing. Once accepted, the dialog is as it was. On a 360x640 phone at
   normal text size the whole line and the link are in sight above the keyboard.
3. **The chat sheet.** While not accepted, the typed part shows the rules line, the link and "I
   agree" in place of the field, the send button and the counter. The quick messages stay usable. "I
   agree" puts the field there, focused. A player whose typing is off or muted sees that line only,
   as before.
4. **Never in the way.** It is part of the dialog and of the sheet, never a window over them. A turn
   that closes the sheet closes it too, and nothing is accepted. A player who already has a name is
   not asked on home, on a play button or on a link.
5. **A name taken from a Google account** is not typed and asks nothing. The first typed message or
   name change does.
