# Release: from a push to something you can upload to Play

This is for whoever is holding the upload keystore and doing the Play
Console work. It assumes no prior context on this repository's release
setup.

## The two kinds of release build

Every push to this repository builds the Android app in release mode, in
the `client` job of `.github/workflows/verify.yml`. Whether that build is
something you can actually give to Play depends entirely on whether four
secrets are configured on the repository (see below). If they are not, the
job still builds and tests the app in release mode -- so a broken release
build is still caught on every push, including pushes from a fork with no
access to secrets -- but it signs with the Flutter template's debug key and
uploads nothing. Play rejects a debug-signed bundle, and a debug-signed
bundle is never put where anyone could find it and try anyway.

When the four secrets are configured, the job:

1. writes the keystore and `android/key.properties` from the secrets, inside
   that run only,
2. builds the release bundle, which now signs with the real upload key,
3. checks the built bundle's signer certificate against
   `LUDO_UPLOAD_CERT_SHA256`, and fails the job if it does not match,
4. uploads the bundle as a workflow artifact named
   `ludo-release-appbundle`, kept for 14 days.

Nothing written in step 1 survives past the run. GitHub Actions runners are
discarded after the job finishes.

## The version code

Every bundle the `client` job builds is stamped with an Android version
code computed as `git rev-list --count HEAD` -- the number of commits
reachable from the commit being built, not the `+3` in
`packages/ludo_client/pubspec.yaml`. That line stays fixed for local
builds; CI always overrides it with `--build-number=<commit count>`.

This only works because the checkout step above it fetches full history
(`fetch-depth: 0`); a shallow clone would under-count and produce a lower
version code than a previous build already used.

Before building, the job checks the computed number against a floor kept
in the workflow itself (`LUDO_UPLOAD_VERSION_CODE_FLOOR` in the "enforce
version code floor" step), currently 3 -- the highest version code ever
built for upload. If the computed number is not strictly greater than the
floor, the job fails rather than build a bundle Play would reject as a
duplicate or a downgrade. Raise that number in the workflow only after a
version code higher than it has genuinely been uploaded to Play; it is not
a value to bump to make a failing build pass.

The computed number is printed on its own line in the "compute version
code from commit count" step's log, so the version code a given run built
can be read from the Actions run afterward without downloading the bundle.

## Generating the upload keystore

The keystore is a PKCS12 file, generated with `openssl`, not a JKS file
generated with `keytool`. Run this on a machine you trust, not in this
repository, and never commit anything it produces:

    openssl req -x509 -newkey rsa:4096 -sha256 -days 10000 \
      -keyout /tmp/upload-key.pem \
      -out /tmp/upload-cert.pem \
      -subj "/CN=Ludo Upload Key" \
      -nodes

    openssl pkcs12 -export \
      -inkey /tmp/upload-key.pem \
      -in /tmp/upload-cert.pem \
      -out upload-keystore.p12 \
      -name upload \
      -passout pass:CHOOSE_A_STORE_PASSWORD

The `-name upload` value is the key alias, and it must be exactly `upload`,
lower case: the workflow's `write release signing material` step writes
`keyAlias=upload` into `key.properties` itself and does not read the alias
from a secret. A key alias is a lookup name inside the keystore file, not a
password, and it is not confidential, so it does not belong in GitHub's
secret store -- if it were, GitHub would redact the literal word "upload"
everywhere it appears in a workflow log, including in step names, which is
exactly what an earlier version of this workflow did before that got fixed.
If the keystore is regenerated with a different `-name`, either use `upload`
again or update the hard-coded value in `.github/workflows/verify.yml`. This
project uses a single password for both the store and the key, so
`storePassword` and `keyPassword` can be the same value, but they do not
have to be.

Delete `/tmp/upload-key.pem` and `/tmp/upload-cert.pem` once
`upload-keystore.p12` exists, or move them somewhere with the same handling
as the keystore itself. Keep `upload-keystore.p12` somewhere durable and
offline -- if it is lost and this app is not enrolled in Play App Signing,
the app can never be updated again under this `applicationId`. If it is
enrolled in Play App Signing (this project's stated choice, see
`docs/STACK.md`), Google can reset the upload key on request with proof of
ownership, but that is a slow process you do not want to need.

## Getting the certificate fingerprint

    keytool -printcert -jarfile upload-keystore.p12

does not work directly on the raw `.p12` -- `-jarfile` wants a signed jar or
bundle, not a keystore. To print the certificate fingerprint of the key
inside the keystore itself, use:

    keytool -list -v -keystore upload-keystore.p12 -storetype PKCS12 \
      -storepass CHOOSE_A_STORE_PASSWORD -alias upload

and read the `SHA256:` line under "Certificate fingerprints". It prints as
upper-case hex with colons, for example:

    AB:CD:12:34:...

That exact string, unmodified, is `LUDO_UPLOAD_CERT_SHA256`.

## The secrets

Set these on the repository (Settings, Secrets and variables, Actions).
Every name is exact; the workflow will not find them under any other name.

| Secret | Value |
|---|---|
| `LUDO_UPLOAD_KEYSTORE_B64` | `base64 -w0 upload-keystore.p12`, the whole output |
| `LUDO_UPLOAD_STORE_PASSWORD` | the store password chosen above |
| `LUDO_UPLOAD_KEY_PASSWORD` | the key password chosen above |
| `LUDO_UPLOAD_CERT_SHA256` | the `SHA256:` fingerprint printed above, upper-case hex with colons |

The key alias is not on this list. It is not a secret, it is hard-coded as
`upload` in the workflow, and if a `LUDO_UPLOAD_KEY_ALIAS` repository secret
exists from an earlier setup it should be deleted -- it is unused and its
value, the word "upload", would otherwise be redacted out of every log line
that happens to contain it.

`LUDO_UPLOAD_KEYSTORE_B64` is the only one of the four that is not a
password. It is the keystore file itself, base64-encoded so it survives
being stored as a single-line secret. On the machine holding
`upload-keystore.p12`:

    base64 -w0 upload-keystore.p12

and paste the output as the secret value. `-w0` matters: without it some
`base64` implementations wrap the output at 76 characters, and a
newline-wrapped value pasted into the GitHub secret box is still valid
base64 either way, but keeping it on one line avoids any doubt.

## Downloading the artifact from an Actions run

Once the secrets are set and a build has run:

1. open the repository's Actions tab,
2. open the `verify` workflow run for the commit you want,
3. open the `client` job,
4. under the run summary, the artifact `ludo-release-appbundle` is listed;
   download it as a zip and unzip it to get the `.aab`.

If the artifact is not there, either the four secrets are not all set, or
the certificate fingerprint check failed and the job stopped before
uploading. Both cases are visible in the job log: the "write release
signing material" step says outright whether the secrets are configured,
and the "verify the release bundle is signed with the expected upload
certificate" step says outright why it failed if it did.

## The one thing that will bite later: assetlinks.json

When this app eventually serves `assetlinks.json` for Android App Links,
the fingerprint that file needs is the **app signing key** fingerprint from
the Play Console's App integrity page (App signing, App signing key
certificate), not `LUDO_UPLOAD_CERT_SHA256` and not any fingerprint printed
from `upload-keystore.p12`.

Under Play App Signing, the key you hold and use in this repository only
signs the upload; Google re-signs the app for distribution with a separate
key it holds, and that second key is the one every installed copy of the
app is actually signed with on a user's device. `assetlinks.json` has to
match what is on the device, so it has to match the app signing key, not
the upload key.

Putting the upload key's fingerprint in `assetlinks.json` by mistake does
not produce an error anywhere. It fails silently: Android's Digital Asset
Links verification just does not match, so links that were supposed to
open directly in the app open in a browser instead, and nothing in any log
says why. If deep links stop opening the app, this mismatch is the first
thing to check.

Once the app signing key fingerprint exists (it does not yet: the app is
still a Draft and Google has not generated one), it goes into
`/srv/apps/ludo/.env` on the box, one line:
`LUDO_APP_SIGNING_SHA256=AA:BB:CC:...` (an actual value has 32 colon-separated
hex pairs; the one above is shortened to show the shape, not a value to
copy). There is one `.env` per environment, so it has to be added on both
staging and production separately, and each box needs a redeploy afterwards
for the new value to reach the running process. The value is accepted in
either case and with surrounding whitespace trimmed, so a hand-typed or
lower-cased paste still works. Until the value is present and shaped
correctly, `/.well-known/assetlinks.json` answers 404 with an empty body,
which means "not configured" and is deliberate; it must never be made to
answer `[]` instead, because an empty JSON array is itself a valid asset
links document and asserts, positively, that no application is associated
with this domain -- a different and stronger claim than "not configured
yet." This value is secret-adjacent and must never be committed to the
repository.

## Diagnostic log for device tests

Order X307. The app writes a diagnostic log to logcat under one tag,
`LudoDiag`, so a test run driven over adb can catch errors and misbehaviour
that never reach the screen. Every line has the same shape:

    <level> <area> <event> key=value key=value ...

`<level>` is one of `E` (error), `W` (warning), `I` (information) and `D`
(debug). A value with a space in it is in double quotes. No line ever holds a
player name, chat text, an account key, a seat token, a seed, the install id,
an email or an IP address; values are codes, counts, seat indexes and states,
and every value is scrubbed and cut to 120 characters.

Every build, release included, writes the `E` and `W` lines:

- `E flutter error`: an uncaught Flutter framework error (build, layout,
  paint), with its type, message and the first frame in the app's own code.
- `E async uncaught`: an uncaught error from a future or a stream.
- `E jvm uncaught`: an uncaught exception on the Android side, written just
  before Android's own crash report.
- `W ...`: a failure the app recovered from on its own, such as a share sheet
  that failed (the link was copied instead), a feedback call the device
  refused, a fair-check that could not run or did not match, or a malformed
  frame from the server that was dropped.

The `I` and `D` lines are written only by a build made with the verbose
switch. They cover the app going to the background and back, screen and
sheet changes, socket opens, closes and reconnect attempts with their error
codes, protocol error codes from the server, voice links (offer, answer,
connected, ICE restart, give-up, per seat index, never the SDP), the
microphone being taken by another app, music starting, pausing and ducking,
audio focus changes, and once a minute a count of frames slower than 32 ms.

Build the verbose app (release mode, so timing matches what players get):

    cd packages/ludo_client
    flutter build apk --release --dart-define=LUDO_DIAG=true
    adb install -r build/app/outputs/flutter-apk/app-release.apk

The release builds in `.github/workflows/verify.yml` pass no other
`--dart-define`; CI adds only `--build-number`, which a local test build does
not need. Without `android/key.properties` the APK is signed with the debug
key, which is fine for a device on your desk.

Capture while the test runs:

    adb logcat -c
    adb logcat -v threadtime -s LudoDiag:V flutter:V AndroidRuntime:E ActivityManager:W

`flutter:V` adds the engine's own console output, `AndroidRuntime:E` the
system's crash report and `ActivityManager:W` process deaths and ANRs. To
read the result, search for lines whose message starts with `E ` or `W `:
any `E` line is a bug to report with the lines just before it, and a `W`
line is worth a look when it repeats. A normal build of the app (no
`LUDO_DIAG`) still writes every `E` and `W` line, so the same capture
command works against what testers install from Play.
