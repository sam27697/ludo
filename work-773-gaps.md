# Order 773: leg A2 route tests against main (f2fbbbd59)

Test file: `packages/ludo_server/test/c770_account_routes_test.dart`, copied from
`origin/order-770-x91-a2` (c8990839c). It compiled and booted against main unchanged. The only edit:
I deleted two `import` lines (`package:ludo_server/src/account_store.dart show FriendAdd` and
`package:ludo_server/src/points.dart`), because `dart analyze` flagged both as unnecessary_import on
main (the barrel file now exports what they gave); acceptance 4 requires a clean analyze. 44.4.1 was added to `docs/PROTOCOL.md` unchanged
(28 lines, before `### 44.5`).

Command: `cd packages/ludo_server && flock /tmp/ludo-suite.lock dart test test/c770_account_routes_test.dart -r expanded`

Last line: `00:29 +77 -1: Some tests failed.`

## Failing tests (1)

| Test | Expected | Main answered | Clause | Class |
|---|---|---|---|---|
| `bearer (44.4.1.2) 401 NO_ACCOUNT: two spaces, on a GET and a POST route` | `Authorization: Bearer<space><space><valid key>` on `GET /account/profile` gives 401 `{"code":"NO_ACCOUNT"}` | `status 200, body "{"name":"Zq s1 Wx","friend_code":"85076Y38","level":1,"points":0,"next_level_points":50,"wins":0,"losses":0,"games":0,"history":[]}"` (first failing request, GET /account/profile; the later requests of the test were not reached) | 44.4.1.2: "exactly one space"; 44.4 and 44.1 only say `authorization: Bearer <account_key>` and that the scheme is case-insensitive | B |

Class reason: 44.4 does not say how many spaces separate scheme and key, so main breaks only the
44.4.1 detail. Source for the decision: `packages/ludo_server/lib/src/wire_server.dart:128`,
`RegExp(r'^[Bb][Ee][Aa][Rr][Ee][Rr] +(\S+)$')` (` +` accepts any number of spaces; the header is
also `trim()`med at line 1094, so leading and trailing whitespace is accepted too). Not changed.

Test passes on main for the other 77, including the three other malformed-bearer shapes, 42 and
44 character keys, the case-insensitive scheme, order of checks, the 429 window, 413/400, friends
limits and log content.

Not a class A or C item: none found.

## Rest of the server suite (acceptance 3)

`c770` moved out of the directory for both runs, `flock /tmp/ludo-suite.lock dart test -r expanded` in `packages/ludo_server`:

- before my change: `08:00 +3339 ~3: All tests passed!`
- after my change: `07:55 +3339 ~3: All tests passed!`

(The directory run with c770 included is red by the one test above, so it cannot be the baseline.)

## Gates

- `dart format --output=none --set-exit-if-changed` on the test file: exit 0.
- `dart analyze packages/ludo_server`: `No issues found!`
