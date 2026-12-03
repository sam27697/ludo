#!/usr/bin/env bash
# Tests the live-room deploy guard specified for deploy/ludo/deploy.sh
# (order 221 / order 220, run 64). This test is written from that spec, not
# from whatever deploy.sh happens to do -- it is expected to fail against a
# deploy.sh that has no guard yet and to pass once the guard described below
# has been added.
#
# Usage:
#   bash deploy/ludo/test/deploy_guard_test.sh [path/to/deploy.sh]
#
# With no argument it tests the deploy.sh one directory up from this script.
# Runs correctly from any working directory.
#
# How it works: each case gets its own throwaway sandbox (mktemp -d) laid
# out like a $LUDO_ROOT (staging/.env, production/.env, repo/.git), with a
# sandbox bin/ prepended to PATH holding stand-ins for git, docker and curl.
# The stand-ins never touch anything real: they log their argv and return a
# scripted result. "git fetch" (deploy.sh's first git command) always exits
# 1 in the stand-in, so a case that gets past the guard stops right there --
# a non-empty git log is the proof the guard let it through; an empty git
# and docker log is the proof the guard refused before running anything.
#
# This deliberately does not use "set -e": most of what follows is
# intentional conditional checking of case outcomes, and a set -e script
# that runs many independent assertions is more trouble than it is worth.
# "set -u" stays on to catch typos in variable names.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_SH_ARG="${1:-$SCRIPT_DIR/../deploy.sh}"

if [[ ! -f "$DEPLOY_SH_ARG" ]]; then
  printf 'deploy_guard_test.sh: no such file: %s\n' "$DEPLOY_SH_ARG" >&2
  exit 2
fi
DEPLOY_SH="$(cd "$(dirname "$DEPLOY_SH_ARG")" && pwd)/$(basename "$DEPLOY_SH_ARG")"

ORIG_PATH="$PATH"
TOLERANCE_SECONDS=3

PASS_COUNT=0
FAIL_COUNT=0

DEPLOY_OUTPUT=""
DEPLOY_EXIT=0
DEPLOY_ELAPSED_S=0

SANDBOXES=()
CURRENT_SANDBOX=""

cleanup() {
  local d
  for d in "${SANDBOXES[@]:-}"; do
    [[ -n "$d" && -d "$d" ]] && rm -rf -- "$d"
  done
}
trap cleanup EXIT

# ---- sandbox and stub plumbing -------------------------------------------

write_stubs() {
  local sandbox="$1"

  # Appends full argv to the call log and exits 0, except for a "fetch"
  # argument, which is logged and then made to fail: deploy.sh's own
  # set -e then stops the script right there, so "reached git fetch" is
  # the sandbox's proof a case got past the guard.
  cat > "$sandbox/bin/git" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SANDBOX/git.log"
# With a sandbox file "full_run" the whole deploy is allowed to run, so the
# cases past the build step can be observed: fetch succeeds and the short sha
# is abc1234.
if [[ -f "$SANDBOX/full_run" ]]; then
  for arg in "$@"; do
    if [[ "$arg" == "--short" ]]; then
      printf 'abc1234\n'
    fi
  done
  exit 0
fi
for arg in "$@"; do
  if [[ "$arg" == "fetch" ]]; then
    exit 1
  fi
done
exit 0
STUB
  chmod +x "$sandbox/bin/git"

  cat > "$sandbox/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SANDBOX/docker.log"
exit 0
STUB
  chmod +x "$sandbox/bin/docker"

  # Logs argv. A call carrying -w is the existing readiness-poll call
  # (curl -s -o /dev/null -w '%{http_code}' ...) and always answers 200.
  # Any other call is the guard's own body fetch: it fails with exit 7 if
  # a sandbox file "curl_fail" is present, otherwise it prints the sandbox
  # file "health_body" verbatim.
  cat > "$sandbox/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SANDBOX/curl.log"
# The country table download: serves $SANDBOX/geo_src/YYYY-MM if present,
# otherwise fails like curl --fail on a 404 (exit 22). A sandbox file
# "geo_partial" makes it leave a half-written output file and exit 56.
geo_url=""
geo_out=""
prev=""
for arg in "$@"; do
  [[ "$arg" == https://download.db-ip.com/* ]] && geo_url="$arg"
  [[ "$prev" == "-o" ]] && geo_out="$arg"
  prev="$arg"
done
if [[ -n "$geo_url" ]]; then
  month="${geo_url##*dbip-country-lite-}"
  month="${month%.csv.gz}"
  if [[ -f "$SANDBOX/geo_partial" ]]; then
    printf 'half' > "$geo_out"
    exit 56
  fi
  if [[ -f "$SANDBOX/geo_src/$month" ]]; then
    cp "$SANDBOX/geo_src/$month" "$geo_out"
    exit 0
  fi
  exit 22
fi
for arg in "$@"; do
  if [[ "$arg" == "-w" ]]; then
    printf '200'
    exit 0
  fi
done
if [[ -f "$SANDBOX/curl_fail" ]]; then
  exit 7
fi
cat "$SANDBOX/health_body" 2>/dev/null
exit 0
STUB
  chmod +x "$sandbox/bin/curl"
}

# Creates a fresh sandbox, registers it for cleanup, and leaves its path in
# CURRENT_SANDBOX. Not itself run through command substitution, since a
# function that appended to SANDBOXES from inside a subshell would not be
# able to make that append visible to the caller.
make_sandbox() {
  local sandbox
  sandbox="$(mktemp -d)"
  SANDBOXES+=("$sandbox")
  mkdir -p "$sandbox/staging" "$sandbox/production" "$sandbox/repo/.git" "$sandbox/bin"
  : > "$sandbox/staging/.env"
  : > "$sandbox/production/.env"
  : > "$sandbox/git.log"
  : > "$sandbox/docker.log"
  : > "$sandbox/curl.log"
  write_stubs "$sandbox"
  CURRENT_SANDBOX="$sandbox"
}

# Runs deploy.sh against the given sandbox under a timeout, with the given
# KEY=VALUE pairs exported first. Leaves the result in DEPLOY_OUTPUT
# (combined stdout+stderr) and DEPLOY_EXIT. A value of the empty string
# (e.g. "LUDO_DEPLOY_WAIT_SECONDS=") exports the variable as empty, which is
# different from leaving it unset.
run_deploy() {
  local sandbox="$1" timeout_s="$2"
  shift 2
  local out rc
  out="$(
    export PATH="$sandbox/bin:$ORIG_PATH"
    export SANDBOX="$sandbox"
    export LUDO_ROOT="$sandbox"
    for kv in "$@"; do
      export "$kv"
    done
    cd "$sandbox" && timeout -k 5 "$timeout_s" bash "$DEPLOY_SH" 2>&1
  )"
  rc=$?
  DEPLOY_OUTPUT="$out"
  DEPLOY_EXIT="$rc"
}

timed_run_deploy() {
  local sandbox="$1" timeout_s="$2"
  shift 2
  local start end
  start="$(date +%s%N)"
  run_deploy "$sandbox" "$timeout_s" "$@"
  end="$(date +%s%N)"
  DEPLOY_ELAPSED_S=$(( (end - start) / 1000000000 ))
}

# ---- assertion helpers -----------------------------------------------------

output_has() {
  [[ "$DEPLOY_OUTPUT" == *"$1"* ]]
}

output_has_line_prefix() {
  local prefix="$1" line
  while IFS= read -r line; do
    [[ "$line" == "$prefix"* ]] && return 0
  done <<< "$DEPLOY_OUTPUT"
  return 1
}

output_has_exact_line() {
  local target="$1" line
  while IFS= read -r line; do
    [[ "$line" == "$target" ]] && return 0
  done <<< "$DEPLOY_OUTPUT"
  return 1
}

# Bash-regex extraction of the N in "live_rooms=N", used where a case needs
# to check the exact number read rather than just a substring (substring
# checks for "live_rooms=1" would wrongly also match "live_rooms=12").
extract_live_rooms_n() {
  local regex='live_rooms=([0-9]+)'
  if [[ "$DEPLOY_OUTPUT" =~ $regex ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

curl_log_has_substr() {
  local file="$1" needle="$2"
  [[ -f "$file" ]] || return 1
  grep -F -q -- "$needle" "$file"
}

curl_log_has_token() {
  local file="$1" token="$2" line tok
  [[ -f "$file" ]] || return 1
  while IFS= read -r line; do
    for tok in $line; do
      [[ "$tok" == "$token" ]] && return 0
    done
  done < "$file"
  return 1
}

reached_git_fetch() {
  local sandbox="$1"
  [[ -s "$sandbox/git.log" ]] && grep -q 'fetch' "$sandbox/git.log"
}

log_empty() {
  [[ ! -s "$1" ]]
}

pass_case() {
  printf 'PASS %s\n' "$1"
  PASS_COUNT=$((PASS_COUNT + 1))
}

fail_case() {
  local name="$1" why="$2"
  printf 'FAIL %s: %s\n' "$name" "$why"
  printf -- '--- deploy.sh output for %s ---\n' "$name"
  printf '%s\n' "$DEPLOY_OUTPUT"
  printf -- '--- end output ---\n'
  FAIL_COUNT=$((FAIL_COUNT + 1))
}

finish_case() {
  local name="$1" why="$2"
  if [[ -z "$why" ]]; then
    pass_case "$name"
  else
    fail_case "$name" "$why"
  fi
}

# ---- cases -----------------------------------------------------------------
# Numbers in names line up with the "Cases, at minimum" list in order 221/220.

# Case 1 (S5d): rooms > 0, no knobs -- refuse before touching git or docker.
case_01_refuse_no_knobs() {
  local name="01_refuse_no_knobs"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":2}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_line_prefix "deploy.sh: refusing: live_rooms=2" \
    || why+="no line starts with 'deploy.sh: refusing: live_rooms=2'. "
  output_has "nothing changed" || why+="missing 'nothing changed'. "
  output_has "LUDO_DEPLOY_WAIT_SECONDS" || why+="missing mention of LUDO_DEPLOY_WAIT_SECONDS. "
  output_has "LUDO_DEPLOY_FORCE=1" || why+="missing mention of LUDO_DEPLOY_FORCE=1. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "

  finish_case "$name" "$why"
}

# Case 2 (S5c): rooms > 0, LUDO_DEPLOY_FORCE=1 -- proceeds, names the force.
case_02_force_proceeds() {
  local name="02_force_proceeds"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":2}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_DEPLOY_FORCE=1"

  local why=""
  reached_git_fetch "$sandbox" || why+="did not reach git fetch (git.log: $(cat "$sandbox/git.log" 2>/dev/null)). "
  output_has "live_rooms=2 forced by LUDO_DEPLOY_FORCE=1" \
    || why+="missing 'live_rooms=2 forced by LUDO_DEPLOY_FORCE=1'. "

  finish_case "$name" "$why"
}

# Case 3 (S5b, S3, S6): rooms=0 -- proceeds with a plain live_rooms=0, and
# the guard's own curl call is well formed and hits the staging port.
case_03_rooms_zero_immediate() {
  local name="03_rooms_zero_immediate"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10

  local why=""
  reached_git_fetch "$sandbox" || why+="did not reach git fetch. "
  output_has "live_rooms=0" || why+="missing 'live_rooms=0'. "
  ! output_has "live_rooms=0 after waiting" \
    || why+="got the after-waiting message for an immediate read (no wait was ever set). "
  curl_log_has_token "$sandbox/curl.log" "-s" || why+="guard curl call is missing -s. "
  curl_log_has_substr "$sandbox/curl.log" "--max-time 5" || why+="guard curl call is missing --max-time 5. "
  curl_log_has_substr "$sandbox/curl.log" "127.0.0.1:8199/health" \
    || why+="guard curl call did not target 127.0.0.1:8199/health for staging. "
  ! curl_log_has_token "$sandbox/curl.log" "-o" || why+="guard curl call included -o. "
  ! curl_log_has_token "$sandbox/curl.log" "-w" || why+="guard curl call included -w. "

  finish_case "$name" "$why"
}

# Case 4 (S5a): curl exits non-zero -- treated as unknown, proceeds.
case_04_curl_fails_unknown() {
  local name="04_curl_fails_unknown"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  : > "$sandbox/curl_fail"

  timed_run_deploy "$sandbox" 10

  local why=""
  reached_git_fetch "$sandbox" || why+="did not reach git fetch. "
  output_has "live_rooms=unknown" || why+="missing 'live_rooms=unknown'. "

  finish_case "$name" "$why"
}

# Case 5 (S5a): body has no rooms field -- treated as unknown, proceeds.
case_05_body_no_rooms_unknown() {
  local name="05_body_no_rooms_unknown"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x"}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10

  local why=""
  reached_git_fetch "$sandbox" || why+="did not reach git fetch. "
  output_has "live_rooms=unknown" || why+="missing 'live_rooms=unknown'. "

  finish_case "$name" "$why"
}

# Case 6 (S5e, first branch): rooms=1 dropping to 0 partway through the
# wait window -- proceeds once it sees 0, well inside the window.
case_06_wait_then_zero() {
  local name="06_wait_then_zero"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":1}' > "$sandbox/health_body"

  ( sleep 2; printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body" ) &
  local bgpid=$!

  timed_run_deploy "$sandbox" 30 "LUDO_DEPLOY_WAIT_SECONDS=20" "LUDO_DEPLOY_POLL_SECONDS=1"

  wait "$bgpid" 2>/dev/null || true

  local why=""
  reached_git_fetch "$sandbox" || why+="did not reach git fetch. "
  output_has "live_rooms=0 after waiting" || why+="missing 'live_rooms=0 after waiting'. "
  if [[ "$DEPLOY_ELAPSED_S" -ge 20 ]]; then
    why+="took ${DEPLOY_ELAPSED_S}s, expected well under the 20s wait window once the count dropped to 0. "
  fi

  finish_case "$name" "$why"
}

# Case 7 (S5e, second branch): rooms=1 for the whole window -- refuses once
# LUDO_DEPLOY_WAIT_SECONDS elapses, within WAIT + POLL + tolerance.
case_07_wait_timeout_refuse() {
  local name="07_wait_timeout_refuse"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":1}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 20 "LUDO_DEPLOY_WAIT_SECONDS=3" "LUDO_DEPLOY_POLL_SECONDS=1"

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_line_prefix "deploy.sh: refusing: live_rooms=1 after waiting" \
    || why+="no line starts with 'deploy.sh: refusing: live_rooms=1 after waiting'. "
  output_has "nothing changed" || why+="missing 'nothing changed'. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "
  local max_allowed=$((3 + 1 + TOLERANCE_SECONDS))
  if [[ "$DEPLOY_ELAPSED_S" -gt "$max_allowed" ]]; then
    why+="took ${DEPLOY_ELAPSED_S}s, expected at most WAIT(3) + POLL(1) + ${TOLERANCE_SECONDS}s tolerance = ${max_allowed}s. "
  fi

  finish_case "$name" "$why"
}

# Case 8, first half (S4): LUDO_DEPLOY_WAIT_SECONDS=abc fails at once with
# the exact message, before any git or docker call.
case_08a_wait_seconds_invalid_abc() {
  local name="08a_wait_seconds_invalid_abc"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_DEPLOY_WAIT_SECONDS=abc"

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_exact_line "deploy.sh: LUDO_DEPLOY_WAIT_SECONDS must be a positive integer" \
    || why+="no output line is exactly 'deploy.sh: LUDO_DEPLOY_WAIT_SECONDS must be a positive integer'. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "

  finish_case "$name" "$why"
}

# Case 8, second half (S4): same for LUDO_DEPLOY_POLL_SECONDS=0 (zero is not
# positive).
case_08b_poll_seconds_invalid_zero() {
  local name="08b_poll_seconds_invalid_zero"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_DEPLOY_POLL_SECONDS=0"

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_exact_line "deploy.sh: LUDO_DEPLOY_POLL_SECONDS must be a positive integer" \
    || why+="no output line is exactly 'deploy.sh: LUDO_DEPLOY_POLL_SECONDS must be a positive integer'. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "

  finish_case "$name" "$why"
}

# Extra, implied by S4: a negative value is not a positive integer either.
case_08c_wait_seconds_invalid_negative() {
  local name="08c_wait_seconds_invalid_negative"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_DEPLOY_WAIT_SECONDS=-5"

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_exact_line "deploy.sh: LUDO_DEPLOY_WAIT_SECONDS must be a positive integer" \
    || why+="no output line is exactly 'deploy.sh: LUDO_DEPLOY_WAIT_SECONDS must be a positive integer'. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "

  finish_case "$name" "$why"
}

# Extra, implied by S4's parenthetical: an empty LUDO_DEPLOY_WAIT_SECONDS
# counts as unset, not as invalid input, so rooms > 0 with no force falls
# straight through to the plain no-wait refusal of case 1.
case_08d_wait_seconds_empty_counts_as_unset() {
  local name="08d_wait_seconds_empty_counts_as_unset"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":2}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_DEPLOY_WAIT_SECONDS="

  local why=""
  ! output_has "must be a positive integer" \
    || why+="an empty LUDO_DEPLOY_WAIT_SECONDS was treated as invalid input instead of unset. "
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit (rooms=2, no wait, no force), got 0. "
  output_has_line_prefix "deploy.sh: refusing: live_rooms=2" \
    || why+="missing the plain no-wait refusal line for live_rooms=2. "
  ! output_has "after waiting" \
    || why+="entered the waiting branch even though LUDO_DEPLOY_WAIT_SECONDS was empty. "
  log_empty "$sandbox/git.log" || why+="git.log not empty. "

  finish_case "$name" "$why"
}

# Case 8, third part (S4 amendment, master's decision run 64): a positive
# integer is ^[1-9][0-9]*$, so a leading zero is invalid input, not a smaller
# valid number. Fails at once with the exact S4 message, before any git or
# docker call.
case_08e_wait_seconds_invalid_leading_zero() {
  local name="08e_wait_seconds_invalid_leading_zero"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_DEPLOY_WAIT_SECONDS=08"

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_exact_line "deploy.sh: LUDO_DEPLOY_WAIT_SECONDS must be a positive integer" \
    || why+="no output line is exactly 'deploy.sh: LUDO_DEPLOY_WAIT_SECONDS must be a positive integer'. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "

  finish_case "$name" "$why"
}

# Case 8, fourth part (S4 amendment): same leading-zero rule for
# LUDO_DEPLOY_POLL_SECONDS.
case_08f_poll_seconds_invalid_leading_zero() {
  local name="08f_poll_seconds_invalid_leading_zero"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_DEPLOY_POLL_SECONDS=007"

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_exact_line "deploy.sh: LUDO_DEPLOY_POLL_SECONDS must be a positive integer" \
    || why+="no output line is exactly 'deploy.sh: LUDO_DEPLOY_POLL_SECONDS must be a positive integer'. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "

  finish_case "$name" "$why"
}

# Case 9 (S5, last line): force and wait both set -- force wins, no sleep.
case_09_force_wins_over_wait() {
  local name="09_force_wins_over_wait"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":3}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 15 "LUDO_DEPLOY_FORCE=1" "LUDO_DEPLOY_WAIT_SECONDS=20" "LUDO_DEPLOY_POLL_SECONDS=1"

  local why=""
  reached_git_fetch "$sandbox" || why+="did not reach git fetch. "
  output_has "live_rooms=3 forced by LUDO_DEPLOY_FORCE=1" \
    || why+="missing 'live_rooms=3 forced by LUDO_DEPLOY_FORCE=1'. "
  if [[ "$DEPLOY_ELAPSED_S" -ge 5 ]]; then
    why+="took ${DEPLOY_ELAPSED_S}s; force should proceed immediately without entering the wait loop. "
  fi

  finish_case "$name" "$why"
}

# Case 10 (S3, S6): production targets 8099, with -s and --max-time 5.
# (Case 3 above already checks the staging target is 8199.)
case_10_production_port_targeting() {
  local name="10_production_port_targeting"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":0}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10 "LUDO_ENVIRONMENT=production"

  local why=""
  reached_git_fetch "$sandbox" || why+="did not reach git fetch. "
  curl_log_has_substr "$sandbox/curl.log" "127.0.0.1:8099/health" \
    || why+="guard curl call did not target 127.0.0.1:8099/health for production. "
  curl_log_has_token "$sandbox/curl.log" "-s" || why+="guard curl call is missing -s. "
  curl_log_has_substr "$sandbox/curl.log" "--max-time 5" || why+="guard curl call is missing --max-time 5. "

  finish_case "$name" "$why"
}

# Case 11 (S3): a realistic body with other numeric fields around rooms --
# the extraction must not grab uptime_s or any other number instead.
case_11_realistic_body_extracts_correct_field() {
  local name="11_realistic_body_extracts_correct_field"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"a121418","uptime_s":30462,"rooms":12}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has_line_prefix "deploy.sh: refusing: live_rooms=12" \
    || why+="no line starts with 'deploy.sh: refusing: live_rooms=12'. "
  local n
  n="$(extract_live_rooms_n)" || n=""
  if [[ "$n" != "12" ]]; then
    why+="parsed live_rooms as '${n:-<none>}' instead of 12 (body also has uptime_s=30462 -- a naive parser can grab the wrong number). "
  fi

  finish_case "$name" "$why"
}

# Extra, implied by S2: the guard must sit after the existing checkout
# check, not before it -- a missing checkout still fails with the existing
# message, and the guard's curl never runs.
case_12_missing_checkout_before_guard() {
  local name="12_missing_checkout_before_guard"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  rm -rf "$sandbox/repo/.git"
  printf '{"status":"ok","version":"x","rooms":2}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 10

  local why=""
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit, got 0. "
  output_has "no checkout at" \
    || why+="missing the existing 'no checkout at' failure message -- the guard must not run before this check. "
  log_empty "$sandbox/curl.log" \
    || why+="curl.log not empty -- the guard ran its health check before the existing checkout check. "
  log_empty "$sandbox/git.log" || why+="git.log not empty: $(tr '\n' '|' < "$sandbox/git.log"). "
  log_empty "$sandbox/docker.log" || why+="docker.log not empty: $(tr '\n' '|' < "$sandbox/docker.log"). "

  finish_case "$name" "$why"
}

# Extra, implied by S4: LUDO_DEPLOY_POLL_SECONDS left unset (here, set to
# empty, which per S4 counts as unset) must fall back to the stated default
# of 30 seconds, not to something quicker to test. Slow by design: this is
# the only way to prove the 30 second number itself rather than assuming it.
case_13_default_poll_seconds_applied() {
  local name="13_default_poll_seconds_applied"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  printf '{"status":"ok","version":"x","rooms":1}' > "$sandbox/health_body"

  timed_run_deploy "$sandbox" 60 "LUDO_DEPLOY_WAIT_SECONDS=1" "LUDO_DEPLOY_POLL_SECONDS="

  local why=""
  ! output_has "must be a positive integer" \
    || why+="an empty LUDO_DEPLOY_POLL_SECONDS was treated as invalid input instead of unset. "
  [[ "$DEPLOY_EXIT" -ne 0 ]] || why+="expected non-zero exit (rooms stayed at 1 for the whole wait), got 0. "
  output_has_line_prefix "deploy.sh: refusing: live_rooms=1 after waiting" \
    || why+="missing the after-waiting refusal line. "
  if [[ "$DEPLOY_ELAPSED_S" -lt 25 ]]; then
    why+="took only ${DEPLOY_ELAPSED_S}s; with LUDO_DEPLOY_POLL_SECONDS unset the default poll interval is 30s, so a single poll cycle should take about that long. "
  fi
  if [[ "$DEPLOY_ELAPSED_S" -gt 45 ]]; then
    why+="took ${DEPLOY_ELAPSED_S}s, far more than WAIT(1) + default POLL(30) plus a generous tolerance. "
  fi

  finish_case "$name" "$why"
}


# ---- country table cases (docs/PROTOCOL.md section 39 item 7) -------------
# These run the whole deploy.sh against the stand-ins (sandbox file
# "full_run"), with the stub curl serving the table from $SANDBOX/geo_src.
# No case touches the network.

GEO_FIXTURES=""
GEO_THIS_MONTH="$(date -u +%Y-%m)"
GEO_LAST_MONTH="$(date -u -d "$(date -u +%Y-%m-01) -1 month" +%Y-%m)"

make_geo_fixtures() {
  GEO_FIXTURES="$(mktemp -d)"
  SANDBOXES+=("$GEO_FIXTURES")
  awk 'BEGIN { for (i = 0; i < 100000; i++) printf "10.%d.%d.0,10.%d.%d.255,SY\n", int(i / 256) % 256, i % 256, int(i / 256) % 256, i % 256 }' \
    | gzip -n > "$GEO_FIXTURES/good.gz"
  awk 'BEGIN { print "<html>not a table</html>"; for (i = 0; i < 100000; i++) printf "10.0.0.0,10.0.0.255,SY\n" }' \
    | gzip -n > "$GEO_FIXTURES/badfirst.gz"
  awk 'BEGIN { for (i = 0; i < 99999; i++) printf "10.0.0.0,10.0.0.255,SY\n" }' \
    | gzip -n > "$GEO_FIXTURES/short.gz"
  head -c 2000 "$GEO_FIXTURES/good.gz" > "$GEO_FIXTURES/truncated.gz"
}

# A sandbox set up to run the whole deploy.sh on the stand-ins.
make_full_sandbox() {
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  : > "$sandbox/full_run"
  mkdir -p "$sandbox/repo/deploy/ludo"
  : > "$sandbox/repo/deploy/ludo/docker-compose.yml"
  mkdir -p "$sandbox/geo_src"
  printf '{"status":"ok","version":"abc1234","rooms":0}' > "$sandbox/health_body"
}

geo_file_of() { printf '%s/staging/geo/dbip-country-lite.csv.gz' "$1"; }

geo_leftovers() {
  local d="$1/staging/geo" f
  [[ -d "$d" ]] || return 0
  for f in "$d"/.dbip-country-lite.*; do
    [[ -e "$f" ]] && printf '%s ' "$f"
  done
  return 0
}

geo_curl_calls() {
  local n=0 line
  while IFS= read -r line; do
    [[ "$line" == *download.db-ip.com* ]] && n=$((n + 1))
  done < "$1/curl.log"
  printf '%d' "$n"
}

case_14_geo_fresh_file_reused() {
  local name="14_geo_fresh_file_reused"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"
  mkdir -p "$(dirname "$f")"
  printf 'old' > "$f"
  touch -d '10 days ago' "$f"
  cp "$GEO_FIXTURES/good.gz" "$sandbox/geo_src/$GEO_THIS_MONTH"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="expected exit 0, got $DEPLOY_EXIT. "
  output_has "geo reused age_days=10" || why+="missing 'geo reused age_days=10'. "
  [[ "$(geo_curl_calls "$sandbox")" -eq 0 ]] || why+="fetched although the file was fresh. "
  [[ "$(cat "$f")" == "old" ]] || why+="the fresh file was replaced. "
  output_has "sha=abc1234 health=ok" || why+="the deploy did not finish healthy. "

  finish_case "$name" "$why"
}

case_15_geo_stale_file_replaced() {
  local name="15_geo_stale_file_replaced"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"
  mkdir -p "$(dirname "$f")"
  printf 'old' > "$f"
  touch -d '40 days ago' "$f"
  cp "$GEO_FIXTURES/good.gz" "$sandbox/geo_src/$GEO_THIS_MONTH"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="expected exit 0, got $DEPLOY_EXIT. "
  output_has "geo fetched $GEO_THIS_MONTH lines=100000" || why+="missing 'geo fetched $GEO_THIS_MONTH lines=100000'. "
  cmp -s "$f" "$GEO_FIXTURES/good.gz" || why+="the stale file was not replaced by the download. "
  curl_log_has_substr "$sandbox/curl.log" "--fail --silent --show-error --max-time 120" \
    || why+="download curl call lacks --fail --silent --show-error --max-time 120. "
  curl_log_has_substr "$sandbox/curl.log" "https://download.db-ip.com/free/dbip-country-lite-$GEO_THIS_MONTH.csv.gz" \
    || why+="download did not ask for this month's URL. "
  [[ -z "$(geo_leftovers "$sandbox")" ]] || why+="temp file left behind: $(geo_leftovers "$sandbox"). "
  [[ "$(stat -c %a "$f")" == "644" ]] || why+="file mode is $(stat -c %a "$f"), the container user could not read it. "

  finish_case "$name" "$why"
}

case_16_geo_no_file_directory_created() {
  local name="16_geo_no_file_directory_created"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"
  cp "$GEO_FIXTURES/good.gz" "$sandbox/geo_src/$GEO_THIS_MONTH"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="expected exit 0, got $DEPLOY_EXIT. "
  [[ -f "$f" ]] || why+="no table at $f. "
  output_has "geo fetched $GEO_THIS_MONTH lines=100000" || why+="missing the fetched line. "

  finish_case "$name" "$why"
}

case_17_geo_falls_back_to_last_month() {
  local name="17_geo_falls_back_to_last_month"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"
  cp "$GEO_FIXTURES/good.gz" "$sandbox/geo_src/$GEO_LAST_MONTH"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="expected exit 0, got $DEPLOY_EXIT. "
  output_has "geo fetched $GEO_LAST_MONTH lines=100000" || why+="missing 'geo fetched $GEO_LAST_MONTH lines=100000'. "
  [[ "$(geo_curl_calls "$sandbox")" -eq 2 ]] || why+="expected two download attempts, got $(geo_curl_calls "$sandbox"). "
  [[ -f "$f" ]] || why+="no table in place. "

  finish_case "$name" "$why"
}

case_18_geo_fetch_failure_keeps_old() {
  local name="18_geo_fetch_failure_keeps_old"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"
  mkdir -p "$(dirname "$f")"
  printf 'old' > "$f"
  touch -d '60 days ago' "$f"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="a failed fetch failed the deploy (exit $DEPLOY_EXIT). "
  output_has "geo kept old file (fetch failed)" || why+="missing 'geo kept old file (fetch failed)'. "
  [[ "$(cat "$f")" == "old" ]] || why+="the old file was not kept. "
  [[ -z "$(geo_leftovers "$sandbox")" ]] || why+="temp file left behind: $(geo_leftovers "$sandbox"). "
  output_has "sha=abc1234 health=ok" || why+="the deploy did not finish healthy. "

  finish_case "$name" "$why"
}

case_19_geo_fetch_failure_none_continues() {
  local name="19_geo_fetch_failure_none_continues"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="a failed fetch with no table failed the deploy (exit $DEPLOY_EXIT). "
  output_has "geo none (fetch failed)" || why+="missing 'geo none (fetch failed)'. "
  [[ ! -e "$f" ]] || why+="a table appeared from nowhere. "
  [[ -d "$sandbox/staging/geo" ]] || why+="the geo directory was not created, so the mount would be made by docker as root. "
  [[ -z "$(geo_leftovers "$sandbox")" ]] || why+="temp file left behind: $(geo_leftovers "$sandbox"). "
  output_has "sha=abc1234 health=ok" || why+="the deploy did not finish healthy. "

  finish_case "$name" "$why"
}

case_20_geo_partial_download_cleaned_up() {
  local name="20_geo_partial_download_cleaned_up"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX"
  : > "$sandbox/geo_partial"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="expected exit 0, got $DEPLOY_EXIT. "
  output_has "geo none (fetch failed)" || why+="missing 'geo none (fetch failed)'. "
  [[ -z "$(geo_leftovers "$sandbox")" ]] || why+="temp file left behind: $(geo_leftovers "$sandbox"). "

  finish_case "$name" "$why"
}

# One case per way a download can be wrong: the old file must survive, the
# temp file must go, and the deploy must still succeed.
geo_rejected_case() {
  local name="$1" fixture="$2" f
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX"
  f="$(geo_file_of "$sandbox")"
  mkdir -p "$(dirname "$f")"
  printf 'old' > "$f"
  touch -d '60 days ago' "$f"
  cp "$GEO_FIXTURES/$fixture" "$sandbox/geo_src/$GEO_THIS_MONTH"
  cp "$GEO_FIXTURES/$fixture" "$sandbox/geo_src/$GEO_LAST_MONTH"

  timed_run_deploy "$sandbox" 20

  local why=""
  [[ "$DEPLOY_EXIT" -eq 0 ]] || why+="expected exit 0, got $DEPLOY_EXIT. "
  output_has "geo kept old file (fetch failed)" || why+="missing 'geo kept old file (fetch failed)'. "
  ! output_has "geo fetched" || why+="a bad download was accepted. "
  [[ "$(cat "$f")" == "old" ]] || why+="the old file was replaced by a bad download. "
  [[ -z "$(geo_leftovers "$sandbox")" ]] || why+="temp file left behind: $(geo_leftovers "$sandbox"). "

  finish_case "$name" "$why"
}

case_21_geo_bad_first_line_rejected() { geo_rejected_case "21_geo_bad_first_line_rejected" badfirst.gz; }
case_22_geo_too_few_lines_rejected()  { geo_rejected_case "22_geo_too_few_lines_rejected" short.gz; }
case_23_geo_truncated_gzip_rejected() { geo_rejected_case "23_geo_truncated_gzip_rejected" truncated.gz; }

case_24_geo_runs_before_bring_up() {
  local name="24_geo_runs_before_bring_up"
  make_full_sandbox
  local sandbox="$CURRENT_SANDBOX" geo_line up_line
  timed_run_deploy "$sandbox" 20

  local why=""
  geo_line="$(grep -n '^geo ' <<< "$DEPLOY_OUTPUT" | head -n1 | cut -d: -f1)"
  up_line="$(grep -n '^bringing up ' <<< "$DEPLOY_OUTPUT" | head -n1 | cut -d: -f1)"
  [[ -n "$geo_line" && -n "$up_line" && "$geo_line" -lt "$up_line" ]] \
    || why+="the geo line (${geo_line:-none}) does not come before 'bringing up' (${up_line:-none}). "

  finish_case "$name" "$why"
}

main() {
  case_01_refuse_no_knobs
  case_02_force_proceeds
  case_03_rooms_zero_immediate
  case_04_curl_fails_unknown
  case_05_body_no_rooms_unknown
  case_06_wait_then_zero
  case_07_wait_timeout_refuse
  case_08a_wait_seconds_invalid_abc
  case_08b_poll_seconds_invalid_zero
  case_08c_wait_seconds_invalid_negative
  case_08d_wait_seconds_empty_counts_as_unset
  case_08e_wait_seconds_invalid_leading_zero
  case_08f_poll_seconds_invalid_leading_zero
  case_09_force_wins_over_wait
  case_10_production_port_targeting
  case_11_realistic_body_extracts_correct_field
  case_12_missing_checkout_before_guard
  case_13_default_poll_seconds_applied

  make_geo_fixtures
  case_14_geo_fresh_file_reused
  case_15_geo_stale_file_replaced
  case_16_geo_no_file_directory_created
  case_17_geo_falls_back_to_last_month
  case_18_geo_fetch_failure_keeps_old
  case_19_geo_fetch_failure_none_continues
  case_20_geo_partial_download_cleaned_up
  case_21_geo_bad_first_line_rejected
  case_22_geo_too_few_lines_rejected
  case_23_geo_truncated_gzip_rejected
  case_24_geo_runs_before_bring_up

  printf '%d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
  [[ "$FAIL_COUNT" -eq 0 ]]
}

main
