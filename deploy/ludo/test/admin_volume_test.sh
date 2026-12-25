#!/usr/bin/env bash
# Tests the persistent admin-panel directory specified in order 781: the
# Dockerfile creates /data/admin owned by the server user, and the compose
# file points LUDO_ADMIN_DIR at it, mounts a named volume there and declares
# that volume. Written from the order, not from the files it checks.
# Order X308d adds the profile photo directory: /data/photos, created the
# same way, with LUDO_PHOTO_DIR and the named volume photo-data.
# PROTOCOL section 54 adds /data/metrics, LUDO_METRICS_DIR and metrics-data.
#
# Usage:
#   bash deploy/ludo/test/admin_volume_test.sh [repo-root]
#
# With no argument the repo root is three levels above this script's
# directory (deploy/ludo/test -> repo root). No docker, no network: both
# files are read as text. The compose file is parsed by indentation, so a
# commented-out line or a key under the wrong parent does not pass.
#
# Prints one line per broken rule, then "admin_volume_test: PASS" (exit 0)
# or "admin_volume_test: FAIL" (exit 1).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_ARG="${1:-$SCRIPT_DIR/../../..}"

if [[ ! -d "$ROOT_ARG" ]]; then
  printf 'admin_volume_test: no such directory: %s\n' "$ROOT_ARG" >&2
  exit 2
fi
ROOT="$(cd "$ROOT_ARG" && pwd)"
DOCKERFILE="$ROOT/packages/ludo_server/Dockerfile"
COMPOSE="$ROOT/deploy/ludo/docker-compose.yml"

FAILURES=()
fail() { FAILURES+=("$1"); }

# ---- Dockerfile ------------------------------------------------------------
# Logical instruction lines (backslash continuations joined, comments and
# blanks dropped), each printed as "<first physical line number><TAB><text>".
dockerfile_lines() {
  awk '
    { sub(/\r$/, "") }
    cont == 0 && ($0 ~ /^[[:space:]]*#/ || $0 ~ /^[[:space:]]*$/) { next }
    cont == 1 && $0 ~ /^[[:space:]]*#/ { next }
    {
      if (cont == 0) { start = NR; buf = "" }
      line = $0
      if (line ~ /\\[[:space:]]*$/) {
        sub(/\\[[:space:]]*$/, "", line)
        buf = buf line " "
        cont = 1
        next
      }
      buf = buf line
      cont = 0
      printf "%d\t%s\n", start, buf
    }
    END { if (cont == 1) printf "%d\t%s\n", start, buf }
  ' "$1"
}

# check_dockerfile <dir>: one RUN line before the first USER creates <dir>
# with mkdir, chown 10001:10001 and chmod 0700.
check_dockerfile() {
  local dir="$1"
  if [[ ! -f "$DOCKERFILE" ]]; then
    fail "Dockerfile: missing file $DOCKERFILE"
    return
  fi
  local lines first_user="" create_line="" n text
  lines="$(dockerfile_lines "$DOCKERFILE")"

  while IFS=$'\t' read -r n text; do
    [[ -n "$n" ]] || continue
    if [[ -z "$first_user" && "$text" =~ ^[[:space:]]*USER[[:space:]] ]]; then
      first_user="$n"
    fi
  done <<< "$lines"

  local has_mkdir=0 has_chown=0 has_chmod=0 has_run=0 best_n=""
  local re_mkdir="mkdir([[:space:]]+-[A-Za-z]+)*[[:space:]]+(-[A-Za-z]+[[:space:]]+)*${dir}([[:space:]]|\$|;|&)"
  local re_chown="chown[[:space:]]+10001:10001[[:space:]]+${dir}([[:space:]]|\$|;|&)"
  local re_chmod="chmod[[:space:]]+0700[[:space:]]+${dir}([[:space:]]|\$|;|&)"
  local re_run='^[[:space:]]*RUN[[:space:]]'
  while IFS=$'\t' read -r n text; do
    [[ -n "$n" ]] || continue
    if [[ "$text" =~ $re_mkdir && "$text" =~ $re_chown && "$text" =~ $re_chmod && "$text" =~ $re_run ]]; then
      create_line="$n"
      break
    fi
    # Track partial matches only to name what is missing.
    if [[ "$text" == *"$dir"* && "$text" =~ $re_run ]]; then
      best_n="$n"
      [[ "$text" =~ $re_mkdir ]] && has_mkdir=1
      [[ "$text" =~ $re_chown ]] && has_chown=1
      [[ "$text" =~ $re_chmod ]] && has_chmod=1
    fi
  done <<< "$lines"

  if [[ -z "$create_line" ]]; then
    if [[ -z "$best_n" ]]; then
      fail "Dockerfile: no RUN line creates $dir (expected mkdir, chown 10001:10001 $dir and chmod 0700 $dir on one RUN line)"
    else
      local missing=""
      [[ "$has_mkdir" -eq 1 ]] || missing+=" mkdir"
      [[ "$has_chown" -eq 1 ]] || missing+=" chown-10001:10001"
      [[ "$has_chmod" -eq 1 ]] || missing+=" chmod-0700"
      fail "Dockerfile: RUN line $best_n mentions $dir but lacks:$missing"
    fi
    return
  fi
  if [[ -z "$first_user" ]]; then
    fail "Dockerfile: no USER line found, cannot show $dir is created before it"
  elif [[ "$create_line" -ge "$first_user" ]]; then
    fail "Dockerfile: $dir is created at line $create_line, not before the first USER line ($first_user)"
  fi
}

# ---- docker-compose.yml ----------------------------------------------------
# Flattens the YAML subset used here into "<path><TAB><value>" lines.
# Mapping keys give "a/b/c" with the inline value (possibly empty); sequence
# items give "a/b[]" with the item text. Comment-only lines are dropped, as
# are trailing " # ..." comments. Indentation decides the parent.
compose_paths() {
  awk '
    { sub(/\r$/, "") }
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    {
      match($0, /^ */); ind = RLENGTH
      txt = substr($0, ind + 1)
      sub(/[[:space:]]+#.*$/, "", txt)
      sub(/[[:space:]]+$/, "", txt)
      if (txt ~ /^- /) {
        while (depth > 0 && sind[depth] > ind) depth--
        item = substr(txt, 3)
        gsub(/^[[:space:]]+/, "", item)
        gsub(/^["\047]|["\047]$/, "", item)
        parent = (depth > 0) ? spath[depth] : ""
        printf "%s[]\t%s\n", parent, item
        next
      }
      if (match(txt, /^[^:]+:([[:space:]]|$)/) == 0) next
      key = txt
      sub(/:([[:space:]].*)?$/, "", key)
      gsub(/^["\047]|["\047]$/, "", key)
      val = txt
      sub(/^[^:]*:[[:space:]]*/, "", val)
      gsub(/^["\047]|["\047]$/, "", val)
      while (depth > 0 && sind[depth] >= ind) depth--
      path = (depth > 0) ? spath[depth] "/" key : key
      depth++
      sind[depth] = ind
      spath[depth] = path
      printf "%s\t%s\n", path, val
    }
  ' "$1"
}

check_compose() {
  if [[ ! -f "$COMPOSE" ]]; then
    fail "compose: missing file $COMPOSE"
    return
  fi
  local flat
  flat="$(compose_paths "$COMPOSE")"

  # Services whose environment/volumes we inspect.
  local services
  services="$(awk -F'\t' '$1 ~ /^services\/[^\/]+$/ { sub(/^services\//, "", $1); print $1 }' <<< "$flat")"
  if [[ -z "$services" ]]; then
    fail "compose: no service found under top-level services:"
    return
  fi

  local svc found_env=0 found_mount=0 ro_mount=0
  local -A mounts_seen=()
  local mount
  for svc in $services; do
    local env_val
    env_val="$(awk -F'\t' -v p="services/$svc/environment/LUDO_ADMIN_DIR" '$1 == p { print $2; exit }' <<< "$flat")"
    [[ "$env_val" == "/data/admin" ]] && found_env=1

    while IFS= read -r mount; do
      [[ -n "$mount" ]] || continue
      mounts_seen["$mount"]=1
      if [[ "$mount" == "admin-data:/data/admin" || "$mount" == "admin-data:/data/admin:rw" ]]; then
        found_mount=1
      elif [[ "$mount" == admin-data:/data/admin:* ]]; then
        ro_mount=1
      fi
    done < <(awk -F'\t' -v p="services/$svc/volumes[]" '$1 == p { print $2 }' <<< "$flat")
  done

  [[ "$found_env" -eq 1 ]] \
    || fail "compose: services/<svc>/environment has no 'LUDO_ADMIN_DIR: /data/admin' (a commented line or another parent does not count)"
  if [[ "$found_mount" -ne 1 ]]; then
    if [[ "$ro_mount" -eq 1 ]]; then
      fail "compose: the admin-data:/data/admin mount carries options other than rw (read-only would break writes)"
    else
      fail "compose: services/<svc>/volumes has no 'admin-data:/data/admin' entry"
    fi
  fi

  local top
  top="$(awk -F'\t' '$1 ~ /^volumes\/[^\/]+$/ { sub(/^volumes\//, "", $1); print $1 }' <<< "$flat")"
  grep -qx 'admin-data' <<< "$top" \
    || fail "compose: top-level volumes: has no 'admin-data:' key"

  # The other volumes must be there too (photo-data since order X308d).
  local pair vol path
  for pair in verify-data:/data/verify strike-data:/data/strikes account-data:/data/accounts photo-data:/data/photos metrics-data:/data/metrics; do
    vol="${pair%%:*}"
    path="${pair#*:}"
    grep -qx "$vol" <<< "$top" \
      || fail "compose: top-level volumes: lost the existing '$vol:' key"
    local ok=0 m
    for m in "${!mounts_seen[@]}"; do
      [[ "$m" == "$pair" || "$m" == "$pair":* ]] && ok=1
    done
    [[ "$ok" -eq 1 ]] \
      || fail "compose: service volumes: lost the existing '$pair' mount"
  done

  # The other env names must be there too (LUDO_PHOTO_DIR since X308d).
  local name want
  for pair in LUDO_VERIFY_DIR:/data/verify LUDO_STRIKE_DIR:/data/strikes LUDO_ACCOUNT_DIR:/data/accounts LUDO_PHOTO_DIR:/data/photos LUDO_METRICS_DIR:/data/metrics; do
    name="${pair%%:*}"
    want="${pair#*:}"
    local hit=0
    for svc in $services; do
      [[ "$(awk -F'\t' -v p="services/$svc/environment/$name" '$1 == p { print $2; exit }' <<< "$flat")" == "$want" ]] && hit=1
    done
    [[ "$hit" -eq 1 ]] || fail "compose: environment lost the existing '$name: $want'"
  done
}

check_dockerfile /data/admin
check_dockerfile /data/photos
check_dockerfile /data/metrics
check_compose

if [[ "${#FAILURES[@]}" -eq 0 ]]; then
  printf 'admin_volume_test: PASS\n'
  exit 0
fi
for f in "${FAILURES[@]}"; do
  printf 'FAIL %s (root: %s)\n' "$f" "$ROOT"
done
printf 'admin_volume_test: FAIL\n'
exit 1
