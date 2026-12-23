#!/usr/bin/env bash
# Flake hunt: repeat one headless test file N times (optionally under parallel load) and report the failure rate.
#   bash tests/flake_hunt.sh <test_name> [runs] [parallel_load]
#   e.g. bash tests/flake_hunt.sh durability 30 4
# Runs `godot --headless --path . -s tests/test_<name>.gd` `runs` times (default 20). With parallel_load > 1 it keeps
# that many copies in flight (a new one starts as each finishes) to simulate a loaded machine; `runs` is the total.
# Each run gets its own throwaway HOME (plus XDG_DATA_HOME / APPDATA), so `user://` (Godot's app_userdata dir) is private
# per run and parallel copies cannot collide on files like user://profile.json. Removed on exit. The import cache lives
# in the project's .godot/, not HOME, so the fresh HOME costs no re-import.
# Same failure rule as tests/run_all.sh: non-zero exit OR any "SCRIPT ERROR|Parse Error|FAIL:" line.
# Prints "<name>: <failed>/<runs> failed" plus the first distinct failure lines. For the first failed run whose output
# has no such line (a crash or silent non-zero exit) it also prints the last 15 lines of that run's output. Exit 0 only
# if every run passed, 1 if any failed, 2 on bad usage / unknown test. Import runs once up front. Portable bash (3.2).
# Not picked up by run_all.sh (its name has no test_ prefix).
# INT/TERM stops every in-flight godot child (and the import), removes the temp dir and exits 130/143.
# Test-only override: FLAKE_HUNT_GODOT=<path to an executable> replaces `godot` (run as one quoted word, must accept godot's args); see
# tests/test_flake_hunt_signals.sh.

cd "$(dirname "$0")/.." || exit 1

usage() { echo "usage: bash tests/flake_hunt.sh <test_name> [runs=20] [parallel_load=1]  (e.g. durability 30 4)" >&2; exit 2; }

name=$1
runs=${2:-20}
load=${3:-1}
[ -n "$name" ] || usage
case "$runs" in ''|*[!0-9]*) usage ;; esac
case "$load" in ''|*[!0-9]*) usage ;; esac
[ "$runs" -ge 1 ] && [ "$load" -ge 1 ] || usage
name=${name#test_}; name=${name%.gd}
case "$name" in */*|*..*|'') usage ;; esac
file="tests/test_$name.gd"
if [ ! -f "$file" ]; then echo "flake_hunt: no such test file: $file" >&2; usage; fi

godot_cmd=${FLAKE_HUNT_GODOT:-godot}

out=$(mktemp -d "${TMPDIR:-/tmp}/derelict-flake.XXXXXX") || exit 1
trap 'rm -rf "$out"' EXIT

import_pid=""
active=""
launching=0  # 1 between starting a background job and recording its pid (on_signal then also waits on $!)

# on_signal <exit-code>: TERM the import and every godot child (re-reading their pid files while the run subshells
# drain, so a godot spawned but not yet recorded is still caught), KILL survivors, then exit (EXIT trap removes $out).
# Never signals the process group: the caller's own processes may share it.
# Repeat INT/TERM are ignored while this runs (bounded, about 3 s): with the default action a second signal would kill
# bash at once and orphan every godot child.
on_signal() {
  trap '' INT TERM
  local p f tries=0 alive launch=""
  [ "$launching" = 1 ] && launch=$!  # only while a launch is unrecorded; a stale $! may be a reused pid
  [ -n "$import_pid" ] && kill -TERM "$import_pid" 2>/dev/null
  while :; do
    alive=""
    for f in "$out"/*.pid; do
      [ -f "$f" ] || continue
      p=$(cat "$f" 2>/dev/null)
      [ -n "$p" ] || continue
      if kill -0 "$p" 2>/dev/null; then kill -TERM "$p" 2>/dev/null; alive="$alive $p"; fi
    done
    for p in $active $import_pid $launch; do
      kill -0 "$p" 2>/dev/null && alive="$alive $p"
    done
    [ -z "$alive" ] && break
    tries=$((tries + 1))
    if [ "$tries" -gt 15 ]; then
      for p in $alive; do kill -KILL "$p" 2>/dev/null; done
      break
    fi
    sleep 0.2
  done
  exit "$1"
}
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

bad_pattern='SCRIPT ERROR|Parse Error|FAIL:'

launching=1
"$godot_cmd" --headless --path . --import --quit </dev/null >"$out/import.txt" 2>&1 &
import_pid=$!; launching=0
wait "$import_pid"
import_rc=$?
import_pid=""
if [ "$import_rc" -ne 0 ] || grep -qE "$bad_pattern" "$out/import.txt"; then
  echo "flake_hunt: import failed"; cat "$out/import.txt"; exit 1
fi

# run_one <index>: write the run's output, then its exit code to <index>.rc (via mv, so it appears complete)
run_one() {
  mkdir -p "$out/home/$1"
  HOME="$out/home/$1" XDG_DATA_HOME="$out/home/$1/.local/share" APPDATA="$out/home/$1/AppData" \
    "$godot_cmd" --headless --path . -s "$file" </dev/null >"$out/$1.txt" 2>&1 &
  echo $! >"$out/$1.pid"
  wait $!
  local rc=$?
  rm -f "$out/$1.pid"
  echo "$rc" >"$out/$1.rc.tmp" && mv "$out/$1.rc.tmp" "$out/$1.rc"
}

# Rolling pool: keep `load` runs in flight, starting a new one as each finishes. Completion is by pid (kill -0), so a
# run that dies before writing its .rc cannot hang the loop; the missing .rc is reported as an unknown exit code.
i=0
while [ "$i" -lt "$runs" ] || [ -n "$active" ]; do
  still=""
  count=0
  for pid in $active; do
    if kill -0 "$pid" 2>/dev/null; then still="$still $pid"; count=$((count + 1)); fi
  done
  active=$still
  while [ "$count" -lt "$load" ] && [ "$i" -lt "$runs" ]; do
    i=$((i + 1)); count=$((count + 1))
    launching=1
    run_one "$i" 2>/dev/null &
    active="$active $!"; launching=0; disown "$!"  # pid-tracked below; disown silences bash's "Killed" job lines
  done
  [ -n "$active" ] && sleep 0.2
done
wait

failed=0
first_tail=""
n=1
: >"$out/fails.txt"
while [ "$n" -le "$runs" ]; do
  rc=$(cat "$out/$n.rc" 2>/dev/null)
  [ -n "$rc" ] || rc=unknown
  if [ "$rc" != 0 ] || grep -qE "$bad_pattern" "$out/$n.txt"; then
    failed=$((failed + 1))
    matched=0
    grep -qE "$bad_pattern" "$out/$n.txt" && matched=1
    grep -E "$bad_pattern" "$out/$n.txt" >>"$out/fails.txt"
    [ "$rc" != 0 ] && echo "(exit code $rc)" >>"$out/fails.txt"
    # failed with no failure line in its output (crash, kill): remember the first one's output tail
    if [ -z "$first_tail" ] && [ "$matched" -eq 0 ]; then first_tail=$n; fi
  fi
  n=$((n + 1))
done

echo "$name: $failed/$runs failed"
if [ "$failed" -gt 0 ]; then
  echo "first distinct failures:"
  awk '!seen[$0]++' "$out/fails.txt" | head -10
  if [ -n "$first_tail" ]; then
    echo "last 15 lines of run $first_tail output (no failure line in it):"
    tail -n 15 "$out/$first_tail.txt"
  fi
  exit 1
fi
exit 0
