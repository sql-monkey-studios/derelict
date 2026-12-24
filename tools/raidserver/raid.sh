#!/usr/bin/env bash
# The playtest raid machine's only process (#821, design.md "Join online"). The machine stops, and its billing with it,
# when this script ends. It runs one raid after another while the server asks for the next one (exit 75), and ends on
# anything else: nobody connected for RAID_IDLE_SEC, a crash, or a hard limit.
#   RAID_MAX_SEC      one raid process at most (1 hour)
#   MACHINE_MAX_SEC   the machine at most, from boot (4 hours)
# At a limit, or on SIGTERM (a deploy, `fly machine stop`), a stop file asks the server to void the running raid, so no
# raider loses gear; it is killed only if it has not exited RAID_STOP_GRACE_SEC later.
set -u

if [ -z "${RAID_TOKEN:-}" ]; then
	echo "raid: RAID_TOKEN is not set; refusing to start an open server" >&2
	exit 2
fi
unset GATE_FLY_TOKEN # the game never needs the gate's credential

GODOT=${GODOT:-godot}
GAME_DIR=${GAME_DIR:-/game}
RAID_MAX_SEC=${RAID_MAX_SEC:-3600}
MACHINE_MAX_SEC=${MACHINE_MAX_SEC:-14400}
RAID_IDLE_SEC=${RAID_IDLE_SEC:-300}
RAID_STOP_GRACE_SEC=${RAID_STOP_GRACE_SEC:-10}
RAID_BIND=${RAID_BIND:-fly-global-services}
RAID_PORT=${RAID_PORT:-24600}
export XDG_DATA_HOME=${XDG_DATA_HOME:-/data} # user:// (the players' profiles) on the volume
NEXT_RAID=75

work=$(mktemp -d)
stop_file="$work/stop"
stopping=0
trap 'stopping=1' TERM INT
boot=$SECONDS

code=0
while [ "$stopping" -eq 0 ]; do
	rm -f "$stop_file"
	started=$SECONDS
	"$GODOT" --headless --path "$GAME_DIR" -- --server --bind "$RAID_BIND" --port "$RAID_PORT" --allow-dev-login \
		--net-token "$RAID_TOKEN" --net-idle-exit "$RAID_IDLE_SEC" --net-restart-when-done \
		--net-reconnect-window "$RAID_MAX_SEC" --net-stop-file "$stop_file" &
	pid=$!
	asked=""
	while kill -0 "$pid" 2>/dev/null; do
		if [ "$stopping" -eq 1 ] || [ $((SECONDS - started)) -ge "$RAID_MAX_SEC" ] ||
			[ $((SECONDS - boot)) -ge "$MACHINE_MAX_SEC" ]; then
			if [ -z "$asked" ]; then
				echo "raid: asking the server to stop"
				: >"$stop_file"
				asked=$SECONDS
			elif [ $((SECONDS - asked)) -ge "$RAID_STOP_GRACE_SEC" ]; then
				echo "raid: the server did not stop; killing it"
				kill -KILL "$pid" 2>/dev/null
			fi
		fi
		sleep 1 &
		wait $!
	done
	wait "$pid"
	code=$?
	if [ "$code" -ne "$NEXT_RAID" ] || [ -n "$asked" ] || [ $((SECONDS - boot)) -ge "$MACHINE_MAX_SEC" ]; then
		break
	fi
	echo "raid: starting the next raid"
done
rm -rf "$work"
echo "raid: stopping the machine (server exit $code)"
[ "$code" -eq "$NEXT_RAID" ] && code=0
exit "$code"
