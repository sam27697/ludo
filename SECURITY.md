# Security policy

## Supported versions

Only the latest release of the Android app and the server build currently
deployed are supported. Fixes land on `main` and ship in the next release.

## Reporting a vulnerability

Please do not open a public issue, pull request or discussion for a security
problem.

Report it privately through GitHub instead:

1. Open the repository's **Security** tab.
2. Choose **Report a vulnerability**.
3. Describe the issue, the affected version, and the steps to reproduce it.

What to expect:

- An acknowledgement within 3 working days.
- An assessment and a planned fix date within 10 working days.
- Credit in the release notes once a fix ships, unless you ask to stay
  anonymous.

## Scope

In scope: the Android client, the game server, the room and join flow, dice
fairness (see `docs/FAIRNESS.md`), accounts, and anything that lets one player
see or change another player's game or data.

Out of scope: denial-of-service by flooding, social engineering, and issues in
third-party services that are not caused by this code.
