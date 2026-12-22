#!/usr/bin/env bash
# Drives the LUDO_DIAG release build on a running emulator the way a tester
# would, from outside the app: `uiautomator dump` to read the semantics tree
# Flutter publishes, `input tap/text/keyevent` to act on it. Controls are found
# by the labels in lib/l10n/app_<locale>.arb (the same strings the app shows),
# never by coordinates.
#
# Usage: diag_drive.sh            (from anywhere; paths come from the environment)
#
# Environment:
#   DIAG_APK    path of the APK to install (required)
#   DIAG_OUT    output directory (default ./diag-out)
#   GAME_SECS   longest the game step plays, per locale (default 360)
#   LOCALES     space separated, first one is the app's start locale (default "en ar")
#
# Writes into DIAG_OUT:
#   drive-steps.txt       one line per step: <UTC time> <locale> <step> OK|FAIL <reason>
#   emulator-logcat.txt   LudoDiag, DiagDrive, flutter, AndroidRuntime:E, ActivityManager:W
#   logcat-all.txt        the unfiltered main, system and crash buffers
#   NN-<locale>-<step>.png  one screenshot per step (more for steps that have several frames)
#   rec-<locale>-<NN>.mp4  screen recording of the game, in segments of up to 180 s
#   rec-index.txt         device start time of each segment, and any recorder failure
#   ui-NN-<locale>-<step>.xml  the last UI dump of a step that failed
#
# Each step also writes "<locale> <step> start|OK|FAIL" to logcat under the tag
# DiagDrive, so the log lines up with drive-steps.txt.
#
# Exit status: nonzero only when the APK is missing or does not install, or the
# app never reaches home. A step that cannot find its control writes FAIL and
# the driver goes on.
#
# The steps run in this order: home, game, background, sound, chat,
# kill-rejoin, leave, profile. background, sound, chat and kill-rejoin need a
# game in progress, so they run from inside the game loop at fixed roll counts
# (4, 7, 10 and 13) rather than after it; their lines in drive-steps.txt come
# out between the game step's start marker and its result line. leave runs once
# after the loop, only when no game over was seen.
#
# The app has no setting for its server: lib/src/server_config.dart pins
# kDefaultServerUrl. The build therefore talks to that server, whatever the
# workflow calls it.

set -u

PKG="app.fayad.ludo"
ACT="$PKG/.MainActivity"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARB_DIR="$HERE/../lib/l10n"
OUT="${DIAG_OUT:-diag-out}"
APK="${DIAG_APK:-}"
GAME_SECS="${GAME_SECS:-360}"
LOCALES="${LOCALES:-en ar}"
PLAYER_NAME="Diag"

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
STEPS="$OUT/drive-steps.txt"
UI="$OUT/ui-current.xml"
: > "$STEPS"

LOCALE=""
SHOTN=0
FF=""
FX=""
FY=""
FT=""
MISSING=""
LC_PID=""
LCALL_PID=""
REC_PID=""
REC_STOP="$OUT/.rec-stop"
REC_INDEX="$OUT/rec-index.txt"
: > "$REC_INDEX"

# Every adb call is bound: a wedged emulator must cost a step, not the job.
a() { timeout -k 5 60 adb "$@"; }

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Python source for the label lookup and the UI tree search. Kept in
# variables so this stays one file; run with -I so nothing in the current
# directory is imported.
read -r -d '' PYLBL <<'PY'
import json, re, sys
arb_dir, locale, key = sys.argv[1], sys.argv[2], sys.argv[3]
fill = sys.argv[4] if len(sys.argv) > 4 else None
text = None
for loc in (locale, "en"):
    try:
        with open("%s/app_%s.arb" % (arb_dir, loc), encoding="utf-8") as fh:
            data = json.load(fh)
    except OSError:
        continue
    if key in data:
        text = data[key]
        break
if text is None:
    sys.exit(1)
if fill is not None:
    print(re.sub(r"\{[^{}]*\}", fill, text).strip())
else:
    # A plural or select block is not literal text: cut the label before it.
    text = re.split(r"\{\s*\w+\s*,\s*(?:plural|select)\s*,", text)[0]
    # A label with placeholders is matched on its longest literal piece.
    print(max(re.split(r"\{[^{}]*\}", text), key=len).strip())
PY

read -r -d '' PYUI <<'PY'
import re, sys
import xml.etree.ElementTree as ET
mode, path = sys.argv[1], sys.argv[2]
pats = [p for p in (sys.argv[3] if len(sys.argv) > 3 else "").split("\n") if p]
flags = set((sys.argv[4] if len(sys.argv) > 4 else "").split())
try:
    root = ET.parse(path).getroot()
except Exception:
    sys.exit(2)
box = re.compile(r"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]")
rows = []
seen = []
# The last scrollable node is the list on top: the one a sheet shows.
scrolls = []
screen = None
for node in root.iter("node"):
    m = box.match(node.get("bounds", ""))
    if m:
        v = tuple(int(x) for x in m.groups())
        if screen is None:
            screen = v
        if node.get("scrollable") == "true" and v[2] > v[0] and v[3] > v[1]:
            scrolls.append(v)
if mode == "swipe":
    if not scrolls:
        sys.exit(1)
    l, t, r, b = scrolls[-1]
    inset = (b - t) * 15 // 100
    print((l + r) // 2, b - inset, (l + r) // 2, t + inset)
    sys.exit(0)
if mode == "yard":
    # Drawn tokens carry the identifier cell-<col>-<row>. The yards are the
    # four 6 by 6 corners of the 15 by 15 board.
    count = [0, 0, 0, 0]
    exposed = False
    for node in root.iter("node"):
        m = re.search(r"(?:^|/)cell-(\d+)-(\d+)$", node.get("resource-id", ""))
        if not m:
            continue
        exposed = True
        col, row = int(m.group(1)), int(m.group(2))
        if (col < 6 or col > 8) and (row < 6 or row > 8):
            count[(1 if col > 8 else 0) + (2 if row > 8 else 0)] += 1
    if not exposed:
        sys.exit(1)
    print(",".join(str(c) for c in count))
    sys.exit(0)
for idx, node in enumerate(root.iter("node")):
    m = box.match(node.get("bounds", ""))
    if not m:
        continue
    l, t, r, b = (int(v) for v in m.groups())
    if r <= l or b <= t:
        continue
    strs = []
    for attr in ("text", "content-desc"):
        for line in (node.get(attr) or "").split("\n"):
            line = line.strip()
            if line:
                strs.append(line)
    if mode == "texts":
        for s in strs:
            if s not in seen:
                seen.append(s)
        continue
    if "enabled" in flags and node.get("enabled") != "true":
        continue
    if "notbutton" in flags and node.get("class", "").endswith("Button"):
        continue
    best = None
    for p in pats:
        for s in strs:
            if s == p:
                rank = 0
            elif s.startswith(p):
                rank = 1
            elif p in s:
                rank = 2
            else:
                continue
            if "exact" in flags and rank > 0:
                continue
            if "prefix" in flags and rank > 1:
                continue
            if best is None or rank < best[0]:
                best = (rank, s)
    if best:
        rows.append((best[0], idx, (l + r) // 2, (t + b) // 2, best[1]))
if mode == "texts":
    print(" | ".join(seen[:14]))
    sys.exit(0)
if not rows:
    sys.exit(1)
if mode == "all":
    for rank, idx, x, y, s in rows:
        print(x, y, s)
    sys.exit(0)
low = min(r[0] for r in rows)
pool = [r for r in rows if r[0] == low]
pick = pool[-1] if "last" in flags else pool[0]
if "onscreen" in flags:
    # Inside the screen, and inside the scrolling list when there is one.
    for area in [screen] + scrolls[-1:]:
        if not (area[0] <= pick[2] < area[2] and area[1] <= pick[3] < area[3]):
            sys.exit(1)
print(pick[2], pick[3], pick[4])
PY

# L <key> [fill]: the label for the current locale.
L() { python3 -I -c "$PYLBL" "$ARB_DIR" "$LOCALE" "$@"; }

# dump: refresh $UI from the device, three tries.
dump() {
  local i
  for i in 1 2 3; do
    if a shell uiautomator dump /sdcard/diag-ui.xml > /dev/null 2>&1 \
      && a exec-out cat /sdcard/diag-ui.xml > "$UI" 2> /dev/null \
      && [ -s "$UI" ]; then
      return 0
    fi
    sleep 1
  done
  : > "$UI"
  return 1
}

# patterns <key>...: newline separated labels for the keys, current locale.
patterns() {
  local k v out=""
  for k in "$@"; do
    v="$(L "$k")" || continue
    [ -n "$v" ] && out="$out$v"$'\n'
  done
  printf '%s' "$out"
}

# find_in_dump <key>...: search the current dump; sets FX FY FT. FF holds flags.
find_in_dump() {
  local pats out
  pats="$(patterns "$@")"
  [ -n "$pats" ] || return 1
  out="$(python3 -I -c "$PYUI" find "$UI" "$pats" "$FF")" || return 1
  FX="${out%% *}"
  out="${out#* }"
  FY="${out%% *}"
  FT="${out#* }"
  return 0
}

# present <key>...: dump, then look.
present() {
  dump || return 1
  find_in_dump "$@"
}

# wait_for <secs> <key>...: poll until one of the labels shows up.
wait_for() {
  local secs="$1" end
  shift
  end=$(($(date +%s) + secs))
  while [ "$(date +%s)" -lt "$end" ]; do
    if present "$@"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

tap_xy() { a shell input tap "$1" "$2" > /dev/null 2>&1; }

# tap_key <key>...: dump, find, tap. On a miss sets MISSING to what it looked for.
tap_key() {
  if present "$@"; then
    tap_xy "$FX" "$FY"
    return 0
  fi
  MISSING="$(patterns "$@" | tr '\n' '/' | sed 's#/$##')"
  return 1
}

shot() {
  local f
  SHOTN=$((SHOTN + 1))
  f="$(printf '%s/%02d-%s-%s.png' "$OUT" "$SHOTN" "$LOCALE" "$1")"
  a exec-out screencap -p > "$f" 2> /dev/null
  if [ ! -s "$f" ]; then
    rm -f "$f"
  fi
}

mark() { a shell log -t DiagDrive "$LOCALE $1" > /dev/null 2>&1; }

step_start() {
  mark "$1 start"
  echo "$(now) $LOCALE $1 start"
}

# rec <step> OK|FAIL <reason>: the line, the marker, and on FAIL the last dump.
rec() {
  echo "$(now) $LOCALE $1 $2 $3" >> "$STEPS"
  echo "$(now) $LOCALE $1 $2 $3"
  mark "$1 $2"
  if [ "$2" = "FAIL" ] && [ -s "$UI" ]; then
    cp "$UI" "$(printf '%s/ui-%02d-%s-%s.xml' "$OUT" "$SHOTN" "$LOCALE" "$1")" 2> /dev/null
  fi
}

seen_now() {
  dump > /dev/null 2>&1
  python3 -I -c "$PYUI" texts "$UI" "" ""
}

back() { a shell input keyevent KEYCODE_BACK > /dev/null 2>&1; }

app_alive() {
  local p
  p="$(a shell pidof "$PKG" 2> /dev/null | tr -d '\r')"
  [ -n "$p" ]
}

on_home() { present homeComputerButton; }

on_game() { present gameLeaveButton gameRollButton; }

# to_home: from wherever the app is, back to the home screen. Leaves a game
# through the app's own leave sheet.
to_home() {
  local i
  for i in 1 2 3 4; do
    if on_home; then
      return 0
    fi
    if present gameLeaveConfirmStay; then
      FF="last exact"
      find_in_dump gameLeaveButton && tap_xy "$FX" "$FY"
      FF=""
      sleep 2
      continue
    fi
    if FF="exact" present gameLeaveButton; then
      tap_xy "$FX" "$FY"
      sleep 2
      continue
    fi
    back
    sleep 2
  done
  on_home
}

launch() {
  a shell am start -W -n "$ACT" > /dev/null 2>&1
  sleep 3
}

# ---- logcat -----------------------------------------------------------

start_logcat() {
  a logcat -c
  adb logcat -v threadtime -s LudoDiag:V DiagDrive:V flutter:V AndroidRuntime:E ActivityManager:W \
    > "$OUT/emulator-logcat.txt" 2>&1 &
  LC_PID=$!
  adb logcat -b main,system,crash -v threadtime > "$OUT/logcat-all.txt" 2>&1 &
  LCALL_PID=$!
}

stop_logcat() {
  sleep 2
  [ -n "$LC_PID" ] && kill "$LC_PID" 2> /dev/null
  [ -n "$LCALL_PID" ] && kill "$LCALL_PID" 2> /dev/null
  wait "$LC_PID" "$LCALL_PID" 2> /dev/null
  LC_PID=""
  LCALL_PID=""
}

# ---- screen recording -------------------------------------------------

rec_note() { echo "$LOCALE $1" >> "$REC_INDEX"; }

# rec_loop: back to back screenrecord segments until $REC_STOP appears. Runs in
# the background. A failure is a line in rec-index.txt, never a failed run;
# three short segments in a row end the recording.
rec_loop() {
  local n=0 bad=0 child="" rc t0 nn remote file
  trap '[ -n "$child" ] && kill "$child" 2> /dev/null; exit 0' TERM
  while [ ! -e "$REC_STOP" ]; do
    n=$((n + 1))
    nn="$(printf '%02d' "$n")"
    remote="/sdcard/diag-rec-$LOCALE-$nn.mp4"
    file="$OUT/rec-$LOCALE-$nn.mp4"
    rec_note "$nn start $(a shell date -u +%Y-%m-%dT%H:%M:%SZ 2> /dev/null | tr -d '\r')"
    t0=$(date +%s)
    timeout -k 5 200 adb shell screenrecord --time-limit 180 --size 540x960 \
      --bit-rate 1500000 "$remote" > /dev/null 2>&1 &
    child=$!
    wait "$child"
    rc=$?
    child=""
    if [ ! -e "$REC_STOP" ] && { [ "$rc" -ne 0 ] || [ $(($(date +%s) - t0)) -lt 5 ]; }; then
      bad=$((bad + 1))
      rec_note "$nn FAIL screenrecord ended rc=$rc after $(($(date +%s) - t0)) s"
    else
      bad=0
    fi
    if a pull "$remote" "$file" > /dev/null 2>&1 && [ -s "$file" ]; then
      a shell rm -f "$remote" > /dev/null 2>&1
    else
      rm -f "$file"
      rec_note "$nn FAIL pull of $remote"
    fi
    if [ "$bad" -ge 3 ]; then
      rec_note "$nn FAIL recording given up after $bad failures in a row"
      break
    fi
    if [ "$bad" -gt 0 ]; then
      sleep 2
    fi
  done
}

rec_start() {
  rm -f "$REC_STOP"
  rec_loop &
  REC_PID=$!
}

# rec_stop: SIGINT the recorder on the device so the mp4 is finalised, then
# wait for the pull. Asked again each second: a segment may be just starting.
rec_stop() {
  local i
  [ -n "$REC_PID" ] || return 0
  : > "$REC_STOP"
  for i in $(seq 1 30); do
    kill -0 "$REC_PID" 2> /dev/null || break
    a shell pkill -INT screenrecord > /dev/null 2>&1
    sleep 1
  done
  if kill -0 "$REC_PID" 2> /dev/null; then
    rec_note "FAIL recorder did not stop in 30 tries, killed"
    kill "$REC_PID" 2> /dev/null
  fi
  wait "$REC_PID" 2> /dev/null
  REC_PID=""
  rm -f "$REC_STOP"
}

finish() {
  local diag marks
  rec_stop
  if [ -n "$LC_PID" ]; then
    stop_logcat
    diag="$(grep -c 'LudoDiag' "$OUT/emulator-logcat.txt" 2> /dev/null || true)"
    marks="$(grep -c 'DiagDrive' "$OUT/emulator-logcat.txt" 2> /dev/null || true)"
    echo "# LudoDiag lines: ${diag:-0}, DiagDrive markers: ${marks:-0}" >> "$STEPS"
  fi
  rm -f "$UI"
}
trap finish EXIT

# ---- steps ------------------------------------------------------------

# step_home: launch, reach home, start a game against the computer:
# computer button, the name dialog the first time, the two player tile.
step_home() {
  local typed=0 i
  step_start home
  if ! wait_for 90 homeComputerButton; then
    rec home FAIL "home never showed; looked for $(patterns homeComputerButton); saw: $(seen_now)"
    return 1
  fi
  shot home
  if ! tap_key homeComputerButton; then
    rec home FAIL "no control $MISSING"
    return 1
  fi
  for i in 1 2 3 4 5 6 7 8; do
    sleep 1
    dump || continue
    if find_in_dump vsComputerTwoLabel; then
      break
    fi
    if [ "$typed" -eq 0 ] && find_in_dump homeNameFieldLabel; then
      tap_xy "$FX" "$FY"
      sleep 1
      a shell input text "$PLAYER_NAME" > /dev/null 2>&1
      sleep 1
      a shell input keyevent KEYCODE_ENTER > /dev/null 2>&1
      typed=1
    fi
  done
  if ! wait_for 15 vsComputerTwoLabel; then
    shot home-no-count
    rec home FAIL "player count tile not found, looked for $(patterns vsComputerTwoLabel); saw: $(seen_now)"
    return 1
  fi
  tap_xy "$FX" "$FY"
  if ! wait_for 60 gameRollButton gameLeaveButton; then
    shot home-no-game
    rec home FAIL "game screen did not appear; looked for $(patterns gameRollButton gameLeaveButton); saw: $(seen_now)"
    return 1
  fi
  shot home-game
  if [ "$typed" -eq 1 ]; then
    rec home OK "taps: computer button, name entry, 2 player tile"
  else
    rec home OK "taps: computer button, 2 player tile"
  fi
  return 0
}

step_background() {
  step_start background
  if ! on_game; then
    shot background-nogame
    rec background FAIL "no game on screen before leaving the app; saw: $(seen_now)"
    return
  fi
  a shell input keyevent KEYCODE_HOME > /dev/null 2>&1
  sleep 10
  shot background-home
  a shell am start -n "$ACT" > /dev/null 2>&1
  sleep 4
  shot background-back
  if ! app_alive; then
    rec background FAIL "process $PKG is gone after 10 s in the background"
  elif on_game; then
    rec background OK "home key, 10 s, am start; game on screen again"
  else
    rec background FAIL "back from the background but no game control; saw: $(seen_now)"
  fi
}

# flip <key>: tap a sound menu row twice (off, on).
flip() {
  if tap_key "$1"; then
    sleep 1
    tap_key "$1" || return 1
    sleep 1
    return 0
  fi
  return 1
}

step_sound() {
  local k bad=""
  step_start sound
  if ! tap_key soundToggleLabel; then
    shot sound-none
    rec sound FAIL "no control $MISSING; saw: $(seen_now)"
    return
  fi
  if ! wait_for 8 soundMenuMuteAll soundMenuUnmuteAll; then
    shot sound-closed
    rec sound FAIL "menu did not open, looked for $(patterns soundMenuMuteAll soundMenuUnmuteAll)"
    return
  fi
  shot sound-open
  for k in soundMenuMusic soundMenuEffects soundMenuVibration; do
    if ! flip "$k"; then
      bad="$bad $k($(patterns "$k" | tr '\n' ' '))"
    fi
  done
  if tap_key soundMenuMuteAll; then
    sleep 1
    shot sound-muted
    tap_key soundMenuUnmuteAll || bad="$bad soundMenuUnmuteAll"
    sleep 1
  else
    bad="$bad soundMenuMuteAll"
  fi
  back
  sleep 1
  if present soundMenuMuteAll soundMenuUnmuteAll; then
    bad="$bad menu-still-open"
    back
  fi
  shot sound-closed
  if [ -z "$bad" ]; then
    rec sound OK "music, effects, vibration off and on, mute all and back, closed"
  else
    rec sound FAIL "not found or not working:$bad"
  fi
}

# sheet_open: the chat sheet's own title is in a fresh dump. The chat button
# carries the same words and the table's last-messages line repeats the sent
# line, so the title counts only exact and on a node that is not a button.
sheet_open() {
  local rc
  FF="exact notbutton"
  present chatSheetTitle
  rc=$?
  FF=""
  return "$rc"
}

# wait_sheet <secs>: poll until the chat sheet is open.
wait_sheet() {
  local end
  end=$(($(date +%s) + $1))
  while [ "$(date +%s)" -lt "$end" ]; do
    if sheet_open; then
      return 0
    fi
    sleep 1
  done
  return 1
}

step_chat() {
  step_start chat
  if ! tap_key chatButtonTooltip; then
    shot chat-none
    rec chat FAIL "no control $MISSING; saw: $(seen_now)"
    return
  fi
  if ! wait_sheet 8; then
    shot chat-closed
    rec chat FAIL "sheet did not open, looked for the title $(patterns chatSheetTitle); saw: $(seen_now)"
    return
  fi
  shot chat-sheet
  FF="exact"
  if ! find_in_dump chatHi; then
    FF=""
    rec chat FAIL "sheet open but no first line $(patterns chatHi); saw: $(seen_now)"
    back
    return
  fi
  FF=""
  tap_xy "$FX" "$FY"
  sleep 2
  shot chat-sent
  # The first line closes the sheet. Open it again for the suggestion chip.
  # The button may still be cooling down after the send: one more tap.
  if ! sheet_open; then
    tap_key chatButtonTooltip
    if ! wait_sheet 10; then
      tap_key chatButtonTooltip
      if ! wait_sheet 10; then
        shot chat-noreopen
        rec chat FAIL "line sent but the sheet did not reopen after two taps, looked for the title $(patterns chatSheetTitle); saw: $(seen_now)"
        return
      fi
    fi
  fi
  # The chip is the last child of a scrolling list: swipe until it is on screen.
  local swipes=0 found=0 pts x1 y1 x2 y2
  while :; do
    FF="onscreen"
    if present quickSuggestChip; then
      found=1
    fi
    FF=""
    if [ "$found" -eq 1 ] || [ "$swipes" -ge 5 ]; then
      break
    fi
    pts="$(python3 -I -c "$PYUI" swipe "$UI")" || break
    read -r x1 y1 x2 y2 <<< "$pts"
    a shell input swipe "$x1" "$y1" "$x2" "$y2" 300 > /dev/null 2>&1
    swipes=$((swipes + 1))
    sleep 1
  done
  if [ "$found" -eq 1 ]; then
    tap_xy "$FX" "$FY"
  else
    shot chat-nosuggest
    rec chat FAIL "line sent but no control $(patterns quickSuggestChip) on screen after $swipes swipes; saw: $(seen_now)"
    back
    return
  fi
  if wait_for 8 quickSuggestTitle; then
    shot chat-suggest
    back
    sleep 1
    present quickSuggestTitle && back
    sheet_open && back
    rec chat OK "first line sent, suggest form opened and left without sending"
  else
    shot chat-suggest-missing
    rec chat FAIL "line sent, suggest chip tapped but no $(patterns quickSuggestTitle); saw: $(seen_now)"
    back
  fi
}

step_kill_rejoin() {
  local started end home_seen=0 tapped=0 how
  step_start kill-rejoin
  if ! on_game; then
    shot kill-nogame
    rec kill-rejoin FAIL "no game on screen before the kill; saw: $(seen_now)"
    return
  fi
  a shell am force-stop "$PKG" > /dev/null 2>&1
  sleep 3
  if app_alive; then
    rec kill-rejoin FAIL "process $PKG still running 3 s after am force-stop"
    return
  fi
  started=$(date +%s)
  end=$((started + 90))
  a shell am start -n "$ACT" > /dev/null 2>&1
  while [ "$(date +%s)" -lt "$end" ]; do
    if present gameLeaveButton gameRollButton; then
      if [ "$tapped" -eq 1 ]; then how="home button tapped"; else how="resumed by itself"; fi
      shot kill-rejoined
      rec kill-rejoin OK "force-stop, am start; $how; game control after $(($(date +%s) - started)) s"
      return
    fi
    # Two dumps in a row: home may show the button while the app is resuming.
    if [ "$tapped" -eq 0 ] && find_in_dump homeRejoinButton; then
      home_seen=$((home_seen + 1))
      if [ "$home_seen" -ge 2 ]; then
        shot kill-home
        tap_xy "$FX" "$FY"
        tapped=1
      fi
    else
      home_seen=0
    fi
    sleep 1
  done
  shot kill-rejoin-fail
  if [ "$tapped" -eq 1 ]; then how="home button tapped"; else how="no resume, no home button tapped"; fi
  rec kill-rejoin FAIL "no game control 90 s after am start ($how); saw: $(seen_now)"
}

# step_leave: leaving is final, so home must not offer the game back.
step_leave() {
  step_start leave
  if ! tap_key gameLeaveButton; then
    shot leave-none
    rec leave FAIL "no control $MISSING; saw: $(seen_now)"
    return
  fi
  if ! wait_for 8 gameLeaveConfirmTitle; then
    shot leave-noconfirm
    rec leave FAIL "no leave confirm, looked for $(patterns gameLeaveConfirmTitle); saw: $(seen_now)"
    return
  fi
  shot leave-confirm
  FF="last exact"
  if present gameLeaveButton; then
    tap_xy "$FX" "$FY"
  fi
  FF=""
  if ! wait_for 20 homeComputerButton; then
    shot leave-nohome
    rec leave FAIL "did not reach home within 20 s of leaving; saw: $(seen_now)"
    return
  fi
  sleep 2
  shot leave-home
  if ! dump; then
    rec leave FAIL "reached home but no UI dump to check for $(patterns homeRejoinButton)"
  elif find_in_dump homeRejoinButton; then
    rec leave FAIL "home still offers $FT after leaving"
  else
    rec leave OK "left, home shows no rejoin button"
  fi
}

step_profile() {
  step_start profile
  if ! to_home; then
    shot profile-nohome
    rec profile FAIL "could not get back to home; saw: $(seen_now)"
    return
  fi
  if ! tap_key profileOpenLabel; then
    shot profile-none
    rec profile FAIL "no control $MISSING (home shows it only while signed in; this run is not signed in); saw: $(seen_now)"
    return
  fi
  if ! wait_for 15 profileTitle; then
    shot profile-closed
    rec profile FAIL "profile did not open, looked for $(patterns profileTitle); saw: $(seen_now)"
    return
  fi
  sleep 2
  shot profile-level
  if ! tap_key leagueOpen; then
    rec profile FAIL "profile opened but no control $MISSING; saw: $(seen_now)"
    back
    return
  fi
  if wait_for 15 leagueTitle; then
    sleep 2
    shot profile-league
    rec profile OK "profile frame and weekly league shown"
  else
    shot profile-league-missing
    rec profile FAIL "league did not open, looked for $(patterns leagueTitle); saw: $(seen_now)"
  fi
  back
  sleep 1
  back
}

# seen_in_dump <patterns>: is one of these labels in the current dump.
seen_in_dump() {
  [ -n "$1" ] && python3 -I -c "$PYUI" find "$UI" "$1" "" > /dev/null
}

# sticker <kind>: a screenshot and a logcat marker for a sticker on screen.
sticker() {
  shot "sticker-$1"
  mark "sticker $1"
}

# play_game: tap a legal token (board.dart exposes one as an enabled button,
# the others stay in the tree with enabled="false"), preferring the one carrying
# the suggested move hint; else the die when its node is enabled; else wait,
# until the game ends or GAME_SECS pass. Runs the mid-game steps at roll
# counts 4, 7, 10 and 13, and leaves the game at the end if it is not over.
# Every pass looks for the capture and stuck stickers and for a change in the
# yards. A dump takes seconds, so a short sticker can fall between two passes.
play_game() {
  local rolls=0 end started capt=0 ended=0 lost=0 line pick h1 h2 n
  local done_bg=0 done_snd=0 done_chat=0 done_kill=0 tokpats k d
  local n_mock=0 n_sad=0 n_stuck=0 p_mock p_sad p_stuck p_capt yard="" yard_prev="" yard_changes=0
  local ar_digits=(١ ٢ ٣ ٤)
  step_start game
  rec_start
  p_mock="$(patterns captureStickerMockLabel)"
  p_sad="$(patterns captureStickerSadLabel)"
  p_stuck="$(patterns stuckHomeLabel)"
  p_capt="$(patterns gameRollAgainCapture)"
  started=$(date +%s)
  end=$((started + GAME_SECS))
  h1="$(L hintTokenSuffix)"
  h2="$(L hintTokenFaceSuffix)"
  tokpats=""
  for n in 1 2 3 4; do
    for d in "$n" "${ar_digits[$((n - 1))]}"; do
      k="$(L gameTokenButton "$d")" && tokpats="$tokpats$k"$'\n'
    done
  done
  while [ "$(date +%s)" -lt "$end" ]; do
    if ! dump; then
      sleep 2
      continue
    fi
    if seen_in_dump "$p_mock"; then n_mock=$((n_mock + 1)); sticker mock; fi
    if seen_in_dump "$p_sad"; then n_sad=$((n_sad + 1)); sticker sad; fi
    if seen_in_dump "$p_stuck"; then n_stuck=$((n_stuck + 1)); sticker stuck; fi
    if seen_in_dump "$p_capt"; then capt=1; sticker capture-banner; fi
    if yard="$(python3 -I -c "$PYUI" yard "$UI")"; then
      if [ -n "$yard_prev" ] && [ "$yard" != "$yard_prev" ]; then
        yard_changes=$((yard_changes + 1))
        mark "yard-change $yard_prev to $yard"
      fi
      yard_prev="$yard"
    fi
    if find_in_dump gameOverYouWin gameOverEnded gameOverPlayerWins; then
      ended=1
      shot game-over
      break
    fi
    if python3 -I -c "$PYUI" find "$UI" "$tokpats" "prefix enabled" > /dev/null; then
      line="$(python3 -I -c "$PYUI" all "$UI" "$tokpats" "prefix enabled" | grep -F -e "$h1" -e "$h2" | head -n 1)"
      if [ -z "$line" ]; then
        line="$(python3 -I -c "$PYUI" all "$UI" "$tokpats" "prefix enabled" | head -n 1)"
      fi
      pick="${line%% *}"
      tap_xy "$pick" "$(printf '%s' "$line" | cut -d' ' -f2)"
      lost=0
      sleep 2
      continue
    fi
    FF="exact enabled"
    if find_in_dump gameRollButton; then
      FF=""
      tap_xy "$FX" "$FY"
      rolls=$((rolls + 1))
      lost=0
      sleep 2
      if [ "$rolls" -eq 4 ] && [ "$done_bg" -eq 0 ]; then done_bg=1; step_background; fi
      if [ "$rolls" -eq 7 ] && [ "$done_snd" -eq 0 ]; then done_snd=1; step_sound; fi
      if [ "$rolls" -eq 10 ] && [ "$done_chat" -eq 0 ]; then done_chat=1; step_chat; fi
      if [ "$rolls" -eq 13 ] && [ "$done_kill" -eq 0 ]; then done_kill=1; step_kill_rejoin; fi
      continue
    fi
    FF=""
    if find_in_dump gameLeaveButton gameRollButton; then
      lost=0
    else
      lost=$((lost + 1))
      if [ "$lost" -ge 20 ]; then
        break
      fi
    fi
    sleep 2
  done
  FF=""
  [ "$ended" -eq 0 ] && shot game-end
  local secs=$(($(date +%s) - started)) cl
  cl="$(grep -ci 'LudoDiag.*captur' "$OUT/emulator-logcat.txt" 2> /dev/null || true)"
  local info="rolls=$rolls capture_banner_seen=$([ "$capt" -eq 1 ] && echo yes || echo no) capture_log_lines=${cl:-0} game_over_seen=$([ "$ended" -eq 1 ] && echo yes || echo no) secs=$secs stickers_mock=$n_mock stickers_sad=$n_sad stickers_stuck=$n_stuck"
  if [ -n "$yard_prev" ]; then
    info="$info yard_changes=$yard_changes"
  else
    info="$info yard_changes=not-exposed-by-dump"
  fi
  if [ "$lost" -ge 20 ]; then
    info="$info (stopped: no game control on screen for 40 s, saw: $(seen_now))"
  fi
  if [ "$rolls" -gt 0 ]; then
    rec game OK "$info"
  else
    rec game FAIL "$info"
  fi
  # A game that ended early still owes the steps that need one.
  [ "$done_bg" -eq 0 ] && step_background
  [ "$done_snd" -eq 0 ] && step_sound
  [ "$done_chat" -eq 0 ] && step_chat
  [ "$done_kill" -eq 0 ] && step_kill_rejoin
  if [ "$ended" -eq 0 ] && ! present gameOverYouWin gameOverEnded gameOverPlayerWins; then
    step_leave
  fi
  rec_stop
  return 0
}

run_steps() {
  if step_home; then
    play_game
  else
    # Nothing to play: the steps that need a game still record why they cannot run.
    step_background
    step_sound
    step_chat
    step_kill_rejoin
  fi
  step_profile
}

# ---- main -------------------------------------------------------------

if [ -z "$APK" ] || [ ! -s "$APK" ]; then
  echo "diag_drive: DIAG_APK is not set or the file is missing: '$APK'" >&2
  exit 1
fi

a wait-for-device
for _ in $(seq 1 60); do
  if [ "$(a shell getprop sys.boot_completed 2> /dev/null | tr -d '\r')" = "1" ]; then
    break
  fi
  sleep 2
done

a uninstall "$PKG" > /dev/null 2>&1
if ! timeout -k 5 240 adb install -r "$APK"; then
  echo "diag_drive: adb install failed for $APK" >&2
  exit 1
fi
a shell pm grant "$PKG" android.permission.RECORD_AUDIO > /dev/null 2>&1
a shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS > /dev/null 2>&1

start_logcat

first=1
for target in $LOCALES; do
  if [ "$first" -eq 1 ]; then
    first=0
    LOCALE="$target"
    launch
    if ! wait_for 90 homeComputerButton; then
      shot home-never
      rec home FAIL "app never reached home, looked for $(patterns homeComputerButton); saw: $(seen_now)"
      exit 1
    fi
  else
    # The app's own language switch, the control on home. Proved by the new
    # locale's computer button showing up, not by the tap.
    step_start locale-switch
    if ! to_home; then
      rec locale-switch FAIL "could not get to home; saw: $(seen_now)"
      continue
    fi
    if ! tap_key homeLocaleToggleLabel; then
      rec locale-switch FAIL "no control $MISSING"
      continue
    fi
    prev="$LOCALE"
    LOCALE="$target"
    if ! wait_for 15 homeComputerButton; then
      rec locale-switch FAIL "tapped the toggle but home does not show $(patterns homeComputerButton); saw: $(seen_now)"
      LOCALE="$prev"
      continue
    fi
    shot locale-switch
    rec locale-switch OK "from $prev to $target through the home toggle"
  fi
  run_steps
done

exit 0
