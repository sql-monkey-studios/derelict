#!/usr/bin/env bash
# Tests tests/flake_hunt.sh signal handling and normal completion, using a stand-in for godot (FLAKE_HUNT_GODOT).
# Never runs real Godot. Prints "PASS: <case>" / "FAIL: <case> (<detail>)"; exit 1 if any case failed.
#   bash tests/test_flake_hunt_signals.sh

cd "$(dirname "$0")/.." || exit 1
repo=$(pwd)

# flake_hunt needs a real tests/test_<name>.gd to exist (the stand-in never runs it), so use the first one found
first_gd=$(ls tests/test_*.gd 2>/dev/null | head -1)
[ -n "$first_gd" ] || { echo "setup error: no tests/test_*.gd found; flake_hunt needs one to exist"; exit 1; }
test_name=${first_gd#tests/test_}; test_name=${test_name%.gd}

work=$(mktemp -d "${TMPDIR:-/tmp}/derelict-fhsig.XXXXXX") || exit 1
mkdir -p "$work/tmp"
pids_file="$work/pids"
: >"$pids_file"

cleanup() {
  local p
  for p in $(cat "$pids_file" 2>/dev/null); do kill -KILL "$p" 2>/dev/null; done
  rm -rf "$work"
}
trap cleanup EXIT

cat >"$work/standin.sh" <<'SH'
#!/usr/bin/env bash
for a in "$@"; do [ "$a" = "--import" ] && exit 0; done
mode=$(cat "$STANDIN_DIR/mode")
case "$mode" in
  sleep) echo $$ >>"$STANDIN_DIR/pids"; exec sleep 30 ;;
  # ignores TERM (only KILL stops it); a loop rather than `sleep 30` so KILLing $$ leaves no orphaned sleep behind
  sleep-noterm) trap '' TERM; echo $$ >>"$STANDIN_DIR/pids"; while :; do sleep 0.2; done ;;
  pass) echo "stand-in ok"; exit 0 ;;
  fail) echo "FAIL: stand-in failure"; exit 0 ;;
esac
SH
chmod +x "$work/standin.sh"

status=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1 ($2)"; status=1; }

# hunt <args...>: run flake_hunt with the stand-in, capture output to $work/out.txt, set $rc
hunt() {
  STANDIN_DIR="$work" FLAKE_HUNT_GODOT="$work/standin.sh" TMPDIR="$work/tmp" \
    bash "$repo/tests/flake_hunt.sh" "$test_name" "$@" >"$work/out.txt" 2>&1
  rc=$?
}

# signal_case <label> <expected-rc> <stand-in mode> <how>: start a hunt of 3 stand-ins, signal it, check cleanup.
# how: INT | TERM (one signal to the pid), INT2 (two INTs to the process group), TERM2 (two TERMs to the pid)
signal_case() {
  local label=$1 want=$2 mode=$3 how=$4 i=0 n p alive
  echo "$mode" >"$work/mode"
  : >"$pids_file"
  # job control on so the background hunt is not started with SIGINT ignored (bash cannot trap a signal ignored on
  # entry) and so it gets its own process group (needed to signal the group)
  set -m
  STANDIN_DIR="$work" FLAKE_HUNT_GODOT="$work/standin.sh" TMPDIR="$work/tmp" \
    bash "$repo/tests/flake_hunt.sh" "$test_name" 6 3 >"$work/sig_out.txt" 2>&1 &
  local hpid=$!
  set +m
  while [ "$i" -lt 150 ]; do
    n=$(wc -l <"$pids_file" | tr -d ' ')
    [ "$n" -ge 3 ] && break
    sleep 0.1; i=$((i + 1))
  done
  if [ "$n" -lt 3 ]; then
    # TERM first so flake_hunt's own cleanup runs; KILL only as a fallback
    kill -TERM "$hpid" 2>/dev/null; wait "$hpid" 2>/dev/null; kill -KILL "$hpid" 2>/dev/null
    fail "$label" "only $n stand-ins started"; return
  fi
  case "$how" in
    INT) kill -INT "$hpid" ;;
    TERM) kill -TERM "$hpid" ;;
    INT2) kill -INT -- -"$hpid"; sleep 0.3; kill -INT -- -"$hpid" 2>/dev/null ;;
    TERM2) kill -TERM "$hpid"; sleep 0.3; kill -TERM "$hpid" 2>/dev/null ;;
  esac
  wait "$hpid"; local got=$?
  [ "$got" -eq "$want" ] && pass "$label exits $want" || fail "$label exits $want" "got $got"
  i=0
  while [ "$i" -lt 20 ]; do
    alive=""
    for p in $(cat "$pids_file"); do kill -0 "$p" 2>/dev/null && alive="$alive $p"; done
    [ -z "$alive" ] && break
    sleep 0.1; i=$((i + 1))
  done
  [ -z "$alive" ] && pass "$label leaves no stand-in running" || fail "$label leaves no stand-in running" "alive:$alive"
  if ls -d "$work"/tmp/derelict-flake.* >/dev/null 2>&1; then
    fail "$label removes temp dir" "$(ls -d "$work"/tmp/derelict-flake.*)"
    rm -rf "$work"/tmp/derelict-flake.*
  else
    pass "$label removes temp dir"
  fi
}

# Probe: if SIGINT is ignored at entry (e.g. under `nohup ... &`), bash cannot trap it and the INT cases cannot work.
bash -c 'trap "exit 7" INT; kill -INT $$; sleep 1' >/dev/null 2>&1
if [ $? -eq 7 ]; then
  signal_case "INT mid-hunt" 130 sleep INT
  signal_case "double INT to process group, stand-ins ignore TERM" 130 sleep-noterm INT2
else
  echo "SKIP: INT cases (SIGINT ignored at entry)"
fi
signal_case "TERM mid-hunt" 143 sleep TERM
signal_case "double TERM, stand-ins ignore TERM" 143 sleep-noterm TERM2

echo pass >"$work/mode"
hunt 4 2
if [ "$rc" -eq 0 ] && [ "$(cat "$work/out.txt")" = "$test_name: 0/4 failed" ]; then pass "all-pass hunt"
else fail "all-pass hunt" "rc=$rc out=$(cat "$work/out.txt")"; fi

echo fail >"$work/mode"
hunt 3 1
if [ "$rc" -eq 1 ] && grep -qF "$test_name: 3/3 failed" "$work/out.txt" \
   && grep -qF "first distinct failures:" "$work/out.txt" && grep -qF "FAIL: stand-in failure" "$work/out.txt"; then
  pass "all-fail hunt"
else fail "all-fail hunt" "rc=$rc out=$(cat "$work/out.txt")"; fi

exit $status
