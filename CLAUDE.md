# Agent guide

Guide for coding agent sessions and subagents working in this repository. Read it
before changing anything. Keep it short: every subagent loads it.

## What this is

ProveFair Ludo: an online Ludo game for Android (Flutter) with an
authoritative Dart server and verifiable dice. Source-available, not open
source (see `LICENSE`). Never add code copied from elsewhere.

    packages/ludo_engine/   pure rules: no clock, network, randomness or I/O
    packages/fair_dice/     verifiable dice; test/vectors.json is the frozen oracle
    packages/ludo_server/   authoritative server (shelf + WebSocket)
    packages/ludo_client/   Flutter app, NOT in the root pub workspace
    bin/ludo-verify.sh      the verdict: exit 0 means every live gate passed
    docs/                   PROTOCOL, RULES, FAIRNESS, ENGINE_API, STACK, ...

## Non-negotiables

- **The server decides.** Dice, move legality, turn timing and game state live
  on the server. The client sends intentions and renders results.
- **Engine purity.** Nothing in `packages/ludo_engine/lib/` may touch clocks,
  randomness, I/O, sockets or global mutable state (`gate_purity` greps for it).
- **Golden hashes.** A changed golden-corpus hash is a defect until proven to
  be an intended rule change documented in `docs/RULES.md`.
- **Never edit `test/vectors.json` in fair_dice** to make a test pass.
- **Never modify `bin/ludo-verify.sh` in the same change it measures.** Harness
  changes are their own change, reviewed alone.
- **Every protocol change gets a new numbered section in `docs/PROTOCOL.md`**
  (latest is 48), with the date and order id. Error codes are listed there.
- **Every user-facing string goes in both** `packages/ludo_client/lib/l10n/app_en.arb`
  and `app_ar.arb`. Arabic layout is right-to-left; new screens must work with
  TalkBack.
- No secrets in commits (`gate_secrets`). Keystores and `key.properties` never.

## Toolchain

Dart 3.13.1 and Flutter 3.47.1, pinned to match CI. `bash .cursor/install.sh`
installs both (idempotent) and runs `dart pub get` at the root and
`flutter pub get` in `packages/ludo_client`.

## Checking work

Run the narrowest check first, the full harness before you push.

    bash bin/ludo-verify.sh                  # every gate
    bash bin/ludo-verify.sh static server    # named gates only

Gates: `specs secrets static client_static purity rules golden dice server
protocol simulator client_wire artifact deploy`. `artifact` needs a docker
daemon and reports "not implemented" without one; that is expected here.

Running as root (cloud containers do): 7 server tests that provoke write
failures with chmod fail on purpose, because root bypasses file permissions.
They live in `c684_short_codes_strikes`, `c720_account_routes`, `c720_review`,
`c770_account_routes` and `x91_game_record`. Compare against that baseline,
or run the suite as an unprivileged user; CI runs unprivileged and is green.

Per package:

    (cd packages/ludo_server && dart test test/<file>_test.dart)
    (cd packages/ludo_engine && dart test)
    (cd packages/fair_dice && dart test)
    (cd packages/ludo_client && flutter analyze && flutter test)
    dart format --output=none --set-exit-if-changed <paths>

The client CI job also runs each `integration_test/*_test.dart` file in its
own `flutter test -d flutter-tester <file>` process; a whole-directory run
does not work on this Flutter version.

## Conventions

- Work is organised as numbered orders (for example "Order 781", "X266").
  New test files are named after the order: `test/x266a2_admin_switches_test.dart`.
- Commit and PR titles are plain sentences about the user-visible effect
  ("Admin panel files get their own volume"). PR bodies follow
  `.github/pull_request_template.md`, including the Fairness impact section.
- State the test result in the PR body (file, case count, whole suite result).
- Commits are authored as the maintainer:
  `git config user.name "Mohamad Fayad"` and
  `git config user.email "154511461+sam27697@users.noreply.github.com"`.
  No Co-Authored-By or tool trailers, no model or vendor names, no em dashes,
  in commit messages or in added lines. CI's `authorship` job runs
  `uxprogram-kit/kit/tools/authorship_scan.py` and fails on any of them; run
  it before pushing: `python3 uxprogram-kit/kit/tools/authorship_scan.py --base origin/main --head HEAD`.
- One concern per PR. Server and client halves of a feature land separately,
  server first, each self-consistent.

## Parallel work with subagents

- Split by package boundary or by order. Engine, server and client changes
  can run in parallel only when the protocol contract between them is written
  in `docs/PROTOCOL.md` first; that section is the shared spec.
- Give each parallel implementer its own git worktree and branch. Two agents
  must never edit the same file in one round.
- Hand each agent: the order id, the PROTOCOL section or RULES numbers it
  implements, the exact files it owns, and the gate(s) that prove it done.
- An agent is done only when its named gates pass locally; the integrating
  session runs the full `bin/ludo-verify.sh` after merging the pieces.
- Anything that touches dice, commit/reveal, move legality or turn timing gets
  an independent review pass before it is called done.
