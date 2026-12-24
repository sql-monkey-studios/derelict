#!/usr/bin/env bash
# tools/raidserver/raid.sh (#821) with a fake Godot and short limits: the next raid, a crash, the hard limits, SIGTERM.
set -u
cd "$(dirname "$0")/.."
case "$(uname)" in
MINGW* | MSYS* | CYGWIN*)
	echo "SKIP: signals differ on Windows; raid.sh runs on Linux (CI runs this)"
	exit 0
	;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failed=0

# The fake: each start appends a line, then behaves as the next word of $PLAN says.
cat >"$tmp/godot" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$LOG"
n=$(wc -l <"$LOG")
set -- $PLAN
[ "$n" -gt "$#" ] && n=$#
what=${!n}
stop=$(tail -n 1 "$LOG" | sed 's/.*--net-stop-file //')
[ -n "${GATE_FLY_TOKEN:-}" ] && echo leaked >>"$LOG.leak"
case "$what" in
hang) exec sleep 60 ;;
obey)
	while [ ! -e "$stop" ]; do sleep 0.2; done
	echo stopped-on-file >>"$LOG.stopped"
	exit 0
	;;
*) exit "$what" ;;
esac
FAKE
chmod +x "$tmp/godot"

run() { # name, plan, extra env...
	local name=$1 plan=$2
	shift 2
	env LOG="$tmp/$name" PLAN="$plan" GODOT="$tmp/godot" GAME_DIR="$tmp" XDG_DATA_HOME="$tmp" RAID_TOKEN=k \
		GATE_FLY_TOKEN=secret RAID_STOP_GRACE_SEC=2 "$@" bash tools/raidserver/raid.sh >"$tmp/$name.out" 2>&1
}
runs() { wc -l <"$tmp/$1" | tr -d ' '; }
check() { # condition result, message
	if [ "$1" -ne 0 ]; then
		echo "FAIL: $2"
		failed=1
	else
		echo "ok: $2"
	fi
}

run next "75 75 0"
check $? "exit 0 after the raids"
[ "$(runs next)" = 3 ]
check $? "a finished raid starts the next one; idle ends the loop"
grep -q -- "--net-idle-exit 300 --net-restart-when-done" "$tmp/next" &&
	grep -q -- "--allow-dev-login --net-token k" "$tmp/next" &&
	grep -q -- "--net-reconnect-window 3600" "$tmp/next"
check $? "the server flags"
[ ! -e "$tmp/next.leak" ]
check $? "the gate's credential does not reach the game"

run crash "1 0"
[ $? = 1 ] && [ "$(runs crash)" = 1 ]
check $? "a crash stops the machine"

start=$SECONDS
run hang "hang" RAID_MAX_SEC=2
[ $? != 0 ] && [ "$(runs hang)" = 1 ] && [ $((SECONDS - start)) -lt 20 ]
check $? "a hung raid is killed at the raid limit and the machine stops"

run limit "obey" RAID_MAX_SEC=2
[ $? = 0 ] && [ -e "$tmp/limit.stopped" ]
check $? "at the raid limit the server is asked to stop first"

cat >"$tmp/slow75" <<'FAKE'
#!/usr/bin/env bash
echo x >>"$LOG"
sleep 1
exit 75
FAKE
chmod +x "$tmp/slow75"
start=$SECONDS
run machine "75" MACHINE_MAX_SEC=4 GODOT="$tmp/slow75"
[ $? = 0 ] && [ $((SECONDS - start)) -lt 20 ]
check $? "raid after raid still ends at the machine limit"

env LOG="$tmp/term" PLAN=obey GODOT="$tmp/godot" GAME_DIR="$tmp" XDG_DATA_HOME="$tmp" RAID_TOKEN=k \
	bash tools/raidserver/raid.sh >"$tmp/term.out" 2>&1 &
pid=$!
for _ in $(seq 50); do
	[ -s "$tmp/term" ] && break
	sleep 0.2
done
kill -TERM "$pid"
wait "$pid"
[ $? = 0 ] && [ -e "$tmp/term.stopped" ] && [ "$(runs term)" = 1 ]
check $? "SIGTERM asks the server to stop, and no new raid starts"

env -u RAID_TOKEN LOG="$tmp/open" PLAN=0 GODOT="$tmp/godot" bash tools/raidserver/raid.sh >"$tmp/open.out" 2>&1
[ $? = 2 ] && [ ! -e "$tmp/open" ]
check $? "no join code, no server"

[ "$failed" = 0 ] && echo "raid.sh: all checks passed"
exit "$failed"
