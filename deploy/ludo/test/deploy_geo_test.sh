#!/usr/bin/env bash
# Tests the geo recreate and the re-exec after reset specified for
# deploy/ludo/deploy.sh (order 739, run 194, "Dispatch decisions" items A and
# B). This test is written from that contract, not from whatever deploy.sh
# happens to do -- it is expected to fail against a deploy.sh that has
# neither change yet and to pass once both have been added.
#
# Usage:
#   bash deploy/ludo/test/deploy_geo_test.sh [path/to/deploy.sh]
#
# With no argument it tests the deploy.sh one directory up from this script.
# Runs correctly from any working directory.
#
# How it works: each case gets its own throwaway sandbox (mktemp -d) laid
# out like a $LUDO_ROOT (staging/.env, repo/.git, repo/deploy/ludo), with a
# sandbox bin/ prepended to PATH holding stand-ins for git, docker and curl.
# Unlike the guard test, the stand-ins let a deploy run all the way through:
# git fetch, rev-parse and reset succeed (the short sha is abc1234), docker
# build and compose succeed and log their argv, the health curl answers 200
# with a body whose version is that sha, and the country table download
# either serves a valid gzip or fails, per case. Nothing touches the network,
# docker, a git remote or ssh.
#
# The script under test is copied to repo/deploy/ludo/deploy.sh inside each
# sandbox and run from there, because the re-exec contract is about the file
# the running deploy was started from. The path argument therefore only
# selects which text is copied; it is never run in place.
#
# Case 5 proves the new text ran by a marker: the stand-in "git reset"
# replaces the sandbox copy (write to a temp file, then rename, as git does)
# with the tested deploy.sh plus one appended line that records a run in
# $SANDBOX/marker. The marker is a file write rather than an output line so
# the final output line stays the "sha=" line.
#
# This deliberately does not use "set -e": most of what follows is
# intentional conditional checking of case outcomes. "set -u" stays on to
# catch typos in variable names.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_SH_ARG="${1:-$SCRIPT_DIR/../deploy.sh}"

if [[ ! -f "$DEPLOY_SH_ARG" ]]; then
  printf 'deploy_geo_test.sh: no such file: %s\n' "$DEPLOY_SH_ARG" >&2
  exit 2
fi
DEPLOY_SH="$(cd "$(dirname "$DEPLOY_SH_ARG")" && pwd)/$(basename "$DEPLOY_SH_ARG")"

ORIG_PATH="$PATH"
SANDBOX_SHA="abc1234"
REEXEC_LINE="deploy.sh changed by reset, re-running"

PASS_COUNT=0
FAIL_COUNT=0

DEPLOY_OUTPUT=""
DEPLOY_EXIT=0

SANDBOXES=()
CURRENT_SANDBOX=""
FIXTURES=""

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

  # Logs argv and succeeds. "--short" prints the sandbox sha. A "reset"
  # argument, when the sandbox file "reset_with" exists, replaces the
  # sandbox copy of deploy.sh with that file's content (temp file, then
  # rename, so the old file is left intact for a process still reading it).
  cat > "$sandbox/bin/git" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SANDBOX/git.log"
for arg in "$@"; do
  if [[ "$arg" == "--short" ]]; then
    printf '%s\n' "abc1234"
  fi
  if [[ "$arg" == "reset" && -f "$SANDBOX/reset_with" ]]; then
    target="$SANDBOX/repo/deploy/ludo/deploy.sh"
    cp "$SANDBOX/reset_with" "$target.tmp"
    mv -f "$target.tmp" "$target"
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

  # The country table download serves $SANDBOX/geo_serve when that file
  # exists and otherwise fails like curl --fail on a 404. A call carrying -w
  # is the readiness poll and answers 200; any other call is a body read and
  # prints a health body whose version is the sandbox sha.
  cat > "$sandbox/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SANDBOX/curl.log"
geo_url=""
geo_out=""
prev=""
for arg in "$@"; do
  [[ "$arg" == https://download.db-ip.com/* ]] && geo_url="$arg"
  [[ "$prev" == "-o" ]] && geo_out="$arg"
  prev="$arg"
done
if [[ -n "$geo_url" ]]; then
  if [[ -f "$SANDBOX/geo_serve" ]]; then
    cp "$SANDBOX/geo_serve" "$geo_out"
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
printf '{"status":"ok","version":"abc1234","rooms":0,"uptime_s":5}'
exit 0
STUB
  chmod +x "$sandbox/bin/curl"
}

# Creates a fresh sandbox able to run a whole deploy, with the tested
# deploy.sh copied into the checkout. Leaves its path in CURRENT_SANDBOX.
make_sandbox() {
  local sandbox
  sandbox="$(mktemp -d)"
  SANDBOXES+=("$sandbox")
  mkdir -p "$sandbox/staging" "$sandbox/repo/.git" "$sandbox/repo/deploy/ludo" "$sandbox/bin"
  : > "$sandbox/staging/.env"
  : > "$sandbox/repo/deploy/ludo/docker-compose.yml"
  : > "$sandbox/git.log"
  : > "$sandbox/docker.log"
  : > "$sandbox/curl.log"
  cp "$DEPLOY_SH" "$sandbox/repo/deploy/ludo/deploy.sh"
  write_stubs "$sandbox"
  CURRENT_SANDBOX="$sandbox"
}

# Runs the sandbox copy of deploy.sh under a timeout, with the given
# KEY=VALUE pairs exported first. Leaves the result in DEPLOY_OUTPUT
# (combined stdout and stderr) and DEPLOY_EXIT. LUDO_DEPLOY_REEXEC is
# cleared first so a caller's own environment cannot leak into a case.
run_deploy() {
  local sandbox="$1" timeout_s="$2"
  shift 2
  local out rc
  out="$(
    unset LUDO_DEPLOY_REEXEC
    export PATH="$sandbox/bin:$ORIG_PATH"
    export SANDBOX="$sandbox"
    export LUDO_ROOT="$sandbox"
    for kv in "$@"; do
      export "$kv"
    done
    cd "$sandbox" && timeout -k 5 "$timeout_s" bash "$sandbox/repo/deploy/ludo/deploy.sh" 2>&1
  )"
  rc=$?
  DEPLOY_OUTPUT="$out"
  DEPLOY_EXIT="$rc"
}

make_fixtures() {
  FIXTURES="$(mktemp -d)"
  SANDBOXES+=("$FIXTURES")
  awk 'BEGIN { for (i = 0; i < 100000; i++) printf "10.%d.%d.0,10.%d.%d.255,SY\n", int(i / 256) % 256, i % 256, int(i / 256) % 256, i % 256 }' \
    | gzip -n > "$FIXTURES/good.gz"
}

geo_file_of() { printf '%s/staging/geo/dbip-country-lite.csv.gz' "$1"; }

# ---- assertion helpers -----------------------------------------------------

output_has() {
  [[ "$DEPLOY_OUTPUT" == *"$1"* ]]
}

# Number of output lines that are exactly the given text.
count_exact_lines() {
  local target="$1" line n=0
  while IFS= read -r line; do
    [[ "$line" == "$target" ]] && n=$((n + 1))
  done <<< "$DEPLOY_OUTPUT"
  printf '%d' "$n"
}

last_output_line() {
  local line last=""
  while IFS= read -r line; do
    last="$line"
  done <<< "$DEPLOY_OUTPUT"
  printf '%s' "$last"
}

# Prints the docker.log lines that carry a compose "up" call.
up_lines() {
  local line
  while IFS= read -r line; do
    [[ " $line " == *" up "* ]] && printf '%s\n' "$line"
  done < "$1/docker.log"
}

count_build_calls() {
  local line n=0
  while IFS= read -r line; do
    [[ "$line" == "build "* ]] && n=$((n + 1))
  done < "$1/docker.log"
  printf '%d' "$n"
}

pass_case() {
  printf 'PASS %s\n' "$1"
  PASS_COUNT=$((PASS_COUNT + 1))
}

fail_case() {
  local name="$1" why="$2"
  printf 'FAIL %s: %s\n' "$name" "$why"
  printf -- '--- deploy.sh output for %s (script %s) ---\n' "$name" "$DEPLOY_SH"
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

# Asserts every case shares: exit 0 and a last line that starts with "sha=".
common_checks() {
  local last
  [[ "$DEPLOY_EXIT" -eq 0 ]] || printf 'expected exit 0, got %s. ' "$DEPLOY_EXIT"
  last="$(last_output_line)"
  [[ "$last" == "sha="* ]] || printf "last output line is '%s', expected it to start with 'sha='. " "$last"
}

# Asserts the single compose up call for the new tag, in one of the two
# argv shapes the contract allows. Prints reasons on mismatch.
check_up_argv() {
  local sandbox="$1" want_recreate="$2" ups n line
  ups="$(up_lines "$sandbox")"
  n=0
  if [[ -n "$ups" ]]; then
    n="$(grep -c '' <<< "$ups")"
  fi
  if [[ "$n" -ne 1 ]]; then
    printf 'expected exactly one compose up call, saw %s (docker.log: %s). ' "$n" "$(tr '\n' '|' < "$sandbox/docker.log")"
    return
  fi
  line="$ups"
  if [[ "$want_recreate" == "yes" ]]; then
    [[ "$line" == *" up -d --remove-orphans --force-recreate" ]] \
      || printf "up argv should end with 'up -d --remove-orphans --force-recreate', got '%s'. " "$line"
  else
    [[ "$line" == *" up -d --remove-orphans" ]] \
      || printf "up argv should end with 'up -d --remove-orphans', got '%s'. " "$line"
    [[ "$line" != *"--force-recreate"* ]] \
      || printf "up argv must not contain --force-recreate, got '%s'. " "$line"
  fi
}

# ---- cases -----------------------------------------------------------------
# Numbers in names line up with the case list of order 739t.

# Case 1 (A): no table on disk, the fetch works -- "geo fetched" and the up
# call recreates the container.
case_01_geo_fetched_recreates() {
  local name="01_geo_fetched_recreates"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  cp "$FIXTURES/good.gz" "$sandbox/geo_serve"

  run_deploy "$sandbox" 30

  local why=""
  why+="$(common_checks)"
  output_has "geo fetched" || why+="missing 'geo fetched' in the output. "
  why+="$(check_up_argv "$sandbox" yes)"

  finish_case "$name" "$why"
}

# Case 2 (A): a fresh valid table is reused -- the up argv is exactly the
# one used before this order.
case_02_geo_reused_no_recreate() {
  local name="02_geo_reused_no_recreate"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"
  mkdir -p "$(dirname "$f")"
  cp "$FIXTURES/good.gz" "$f"
  touch -d '2 days ago' "$f"
  cp "$FIXTURES/good.gz" "$sandbox/geo_serve"

  run_deploy "$sandbox" 30

  local why=""
  why+="$(common_checks)"
  output_has "geo reused" || why+="missing 'geo reused' in the output. "
  ! output_has "geo fetched" || why+="fetched although a fresh table was present. "
  why+="$(check_up_argv "$sandbox" no)"

  finish_case "$name" "$why"
}

# Case 3 (A): no table and the fetch fails -- nothing to load, no recreate.
case_03_geo_none_no_recreate() {
  local name="03_geo_none_no_recreate"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"

  run_deploy "$sandbox" 30

  local why=""
  why+="$(common_checks)"
  output_has "geo none (fetch failed)" || why+="missing 'geo none (fetch failed)' in the output. "
  why+="$(check_up_argv "$sandbox" no)"

  finish_case "$name" "$why"
}

# Case 4 (A): a table 40 days old and the fetch fails -- the old file is
# kept, which is not a new table, so no recreate.
case_04_geo_kept_old_no_recreate() {
  local name="04_geo_kept_old_no_recreate"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX" f
  f="$(geo_file_of "$sandbox")"
  mkdir -p "$(dirname "$f")"
  cp "$FIXTURES/good.gz" "$f"
  touch -d '40 days ago' "$f"

  run_deploy "$sandbox" 30

  local why=""
  why+="$(common_checks)"
  output_has "geo kept old file (fetch failed)" || why+="missing 'geo kept old file (fetch failed)' in the output. "
  why+="$(check_up_argv "$sandbox" no)"

  finish_case "$name" "$why"
}

# Prepares the sandbox so that "git reset" installs the tested deploy.sh plus
# one appended marker line.
arm_changing_reset() {
  local sandbox="$1"
  {
    cat "$DEPLOY_SH"
    printf '\nprintf "ran\\n" >> "$SANDBOX/marker"\n'
  } > "$sandbox/reset_with"
}

# Case 5 (B): the reset changes deploy.sh -- the deploy says so once,
# re-runs the new text, and the new text's marker line is reached.
case_05_reexec_when_changed() {
  local name="05_reexec_when_changed"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  arm_changing_reset "$sandbox"

  run_deploy "$sandbox" 30

  local why="" n marker_n=0
  why+="$(common_checks)"
  n="$(count_exact_lines "$REEXEC_LINE")"
  [[ "$n" -eq 1 ]] || why+="expected the line '$REEXEC_LINE' exactly once, saw it $n times. "
  [[ -f "$sandbox/marker" ]] && marker_n="$(grep -c '' "$sandbox/marker")"
  [[ "$marker_n" -eq 1 ]] || why+="expected the appended marker line to run once in the re-run text, ran $marker_n times. "
  [[ "$(count_build_calls "$sandbox")" -eq 1 ]] \
    || why+="expected one docker build in total (the re-exec comes before the build), saw $(count_build_calls "$sandbox"). "

  finish_case "$name" "$why"
}

# Case 6 (B): the reset leaves deploy.sh byte for byte as it was -- no
# re-run.
case_06_no_reexec_when_identical() {
  local name="06_no_reexec_when_identical"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  cp "$DEPLOY_SH" "$sandbox/reset_with"

  run_deploy "$sandbox" 30

  local why=""
  why+="$(common_checks)"
  ! output_has "re-running" || why+="a line mentioning 're-running' appeared although deploy.sh did not change. "
  [[ "$(count_build_calls "$sandbox")" -eq 1 ]] \
    || why+="expected one docker build, saw $(count_build_calls "$sandbox"). "

  finish_case "$name" "$why"
}

# Case 7 (B): LUDO_DEPLOY_REEXEC=1 already set by the caller and a reset that
# changes deploy.sh -- never re-exec again, so no loop is possible.
case_07_no_reexec_when_flag_set() {
  local name="07_no_reexec_when_flag_set"
  make_sandbox
  local sandbox="$CURRENT_SANDBOX"
  arm_changing_reset "$sandbox"

  run_deploy "$sandbox" 30 "LUDO_DEPLOY_REEXEC=1"

  local why=""
  why+="$(common_checks)"
  ! output_has "re-running" || why+="a line mentioning 're-running' appeared although LUDO_DEPLOY_REEXEC=1 was set. "
  [[ "$(count_build_calls "$sandbox")" -eq 1 ]] \
    || why+="expected one docker build, saw $(count_build_calls "$sandbox"). "

  finish_case "$name" "$why"
}

main() {
  make_fixtures
  case_01_geo_fetched_recreates
  case_02_geo_reused_no_recreate
  case_03_geo_none_no_recreate
  case_04_geo_kept_old_no_recreate
  case_05_reexec_when_changed
  case_06_no_reexec_when_identical
  case_07_no_reexec_when_flag_set

  printf '%d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
  [[ "$FAIL_COUNT" -eq 0 ]]
}

main
