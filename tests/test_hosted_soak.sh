#!/usr/bin/env bash
# tools/raidserver/hosted_soak.sh (#818) against a real local server: a clean run across raids, a server that goes silent
# or disconnects mid-raid, a wrong code, no server, SIGTERM, and the join code never being written down.
set -u
cd "$(dirname "$0")/.."
case "$(uname)" in
MINGW* | MSYS* | CYGWIN*)
	echo "SKIP: signals differ on Windows; the soak runs on macOS and Linux (CI runs this)"
	exit 0
	;;
esac
tmp=$(mktemp -d)
mkdir -p "$tmp/home/.local/share" "$tmp/home/AppData"
export HOME="$tmp/home" XDG_DATA_HOME="$tmp/home/.local/share" APPDATA="$tmp/home/AppData"
real_godot=$(command -v godot)
failed=0
server_loop=""
gate_pid=""

# Characters that need care in JSON, sed and globs: the script must treat the code as a plain string.
code='dummy"join\code.*[7]'

stop_server() {
	[ -n "$server_loop" ] || return 0
	kill "$server_loop" 2>/dev/null
	kill -KILL "$(cat "$tmp/server.pid")" 2>/dev/null
	wait "$server_loop" 2>/dev/null
	server_loop=""
}
trap 'stop_server; [ -n "$gate_pid" ] && kill "$gate_pid" 2>/dev/null; rm -rf "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check() { # condition result, message, [file to show on failure]
	if [ "$1" -ne 0 ]; then
		echo "FAIL: $2"
		[ -n "${3:-}" ] && sed 's/^/    /' "$3"
		failed=1
	else
		echo "ok: $2"
	fi
}
free_port() {
	python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM if sys.argv[1] == "udp" else socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])' "${1:-udp}"
}
serve() { # raid seconds, extra flags...
	local seconds=$1
	shift
	port=$(free_port)
	rm -f "$tmp/server.pid"
	(
		while :; do
			"$real_godot" --headless --path . -- --server --bind 127.0.0.1 --port "$port" --allow-dev-login \
				--net-token "$code" --net-restart-when-done --net-raid-duration "$seconds" "$@" &
			echo $! >"$tmp/server.pid"
			wait $!
			[ $? -eq 75 ] || break
		done
	) >>"$tmp/server.log" 2>&1 &
	server_loop=$!
	for _ in $(seq 100); do
		[ -s "$tmp/server.pid" ] && break
		sleep 0.1
	done
}
soak() { # name, options...
	local name=$1
	shift
	RAID_TOKEN=$code GODOT="$tmp/godot" bash tools/raidserver/hosted_soak.sh --log-dir "$tmp/$name" "$@" >"$tmp/$name.out" 2>&1
}
wait_for() { # pattern, file
	for _ in $(seq 200); do
		grep -q "$1" "$2" 2>/dev/null && return 0
		sleep 0.1
	done
	return 1
}

# Godot, printing its arguments first (the code among them), so a client log holds the code unless the script blanks it.
cat >"$tmp/godot" <<FAKE
#!/usr/bin/env bash
echo \$\$ >>"$tmp/client.pids"
printf 'argv: %s\n' "\$*"
exec "$real_godot" "\$@"
FAKE
chmod +x "$tmp/godot"

"$real_godot" --headless --path . --import --quit >"$tmp/import.log" 2>&1

# The real gate (tools/raidserver/gate.py) with a fake Fly API: the machine is stopped at first.
gate_port=$(free_port tcp)
RAID_TOKEN=$code python3 -I -B - tools/raidserver "$gate_port" >"$tmp/gate.log" 2>&1 <<'PY' &
import os, sys
sys.path.insert(0, sys.argv[1])
import gate
class Api:
    state = "stopped"
    def raid_machine(self):
        return ("m1", self.state)
    def start(self, machine_id):
        Api.state = "started"
handler = gate.make_handler(os.environ["RAID_TOKEN"], Api(), "", gate.WrongCodes())
gate.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), handler).serve_forever()
PY
gate_pid=$!

env -u RAID_TOKEN bash tools/raidserver/hosted_soak.sh --host 127.0.0.1 >"$tmp/usage.out" 2>&1
[ $? = 2 ] && grep -q "RAID_TOKEN is not set" "$tmp/usage.out"
check $? "no join code is a usage error" "$tmp/usage.out"
soak usage2 --host 127.0.0.1 --clients many
[ $? = 2 ]
check $? "a bad option is a usage error" "$tmp/usage2.out"

# --- a clean run across raids, through the gate -------------------------------------------------------------------
serve 8
# Short raids: the server restarts and the clients relaunch every few seconds, hence the low --min-connected.
soak clean --host localhost --port "$port" --gate "http://127.0.0.1:$gate_port/join" --clients 2 --seconds 20 \
	--min-connected 25
[ $? = 0 ] && grep -q "^Hosted soak: PASS" "$tmp/clean/summary.txt"
check $? "a clean run passes" "$tmp/clean.out"
grep -q "^Drops: 0" "$tmp/clean.out" && grep -qE "^Distinct raids \(by layout seed\): ([2-9]|[1-9][0-9])" "$tmp/clean.out" &&
	grep -q "MISSING IN ACTION: " "$tmp/clean.out"
check $? "two raids told apart, their results counted, no drop" "$tmp/clean.out"
grep -q "gate: starting" "$tmp/clean.out" && grep -q "gate: started" "$tmp/clean.out"
check $? "the gate is asked until it says started" "$tmp/clean.out"
grep -qF -- "--net-token [join code]" "$tmp"/clean/client1-1.log
check $? "a client log that held the code has it blanked" "$tmp/clean/client1-1.log"
! grep -qE "SCRIPT ERROR|Parse Error" "$tmp"/clean/client*.log
check $? "the clients ran without script errors" "$tmp/clean/client1-1.log"

# --- wrong codes --------------------------------------------------------------------------------------------------
RAID_TOKEN=not-the-code GODOT="$tmp/godot" bash tools/raidserver/hosted_soak.sh --log-dir "$tmp/gatewrong" \
	--host 127.0.0.1 --port "$port" --gate "http://127.0.0.1:$gate_port/join" >"$tmp/gatewrong.out" 2>&1
[ $? = 1 ] && grep -q "the gate refused the join code" "$tmp/gatewrong.out" && grep -q "^Client sessions: 0" "$tmp/gatewrong.out"
check $? "a code the gate refuses fails at once, with no client started" "$tmp/gatewrong.out"
RAID_TOKEN=not-the-code GODOT="$tmp/godot" bash tools/raidserver/hosted_soak.sh --log-dir "$tmp/wrong" \
	--host 127.0.0.1 --port "$port" --clients 1 >"$tmp/wrong.out" 2>&1
[ $? = 1 ] && grep -q "the server refused the join code" "$tmp/wrong.out" && grep -q "^Client sessions: 1" "$tmp/wrong.out"
check $? "a code the server refuses fails without retrying" "$tmp/wrong.out"
stop_server

# --- the server goes silent mid-raid ------------------------------------------------------------------------------
serve 120
soak killed --host 127.0.0.1 --port "$port" --clients 2 --seconds 16 --stall 5 --min-raids 1 &
pid=$!
wait_for "client 1 .*joined" "$tmp/killed/events.log" && wait_for "client 2 .*joined" "$tmp/killed/events.log"
sleep 2
stop_server
wait "$pid"
[ $? = 1 ] && grep -q "^Drops: 2" "$tmp/killed.out" && grep -qE "client 1 \(.*\): (stalled|disconnected)" "$tmp/killed.out"
check $? "killing the server mid-raid is reported as drops and exits 1" "$tmp/killed.out"

# --- the server disconnects mid-raid (a voided raid) --------------------------------------------------------------
serve 120 --net-stop-file "$tmp/stop"
soak voided --host 127.0.0.1 --port "$port" --clients 1 --seconds 7 --min-raids 1 &
pid=$!
wait_for "joined" "$tmp/voided/events.log"
sleep 1
: >"$tmp/stop"
wait "$pid"
[ $? = 1 ] && grep -q "^Drops: 1" "$tmp/voided.out" && grep -qE "client 1 \(.*\): disconnected" "$tmp/voided.out"
check $? "a disconnect with no result first is a drop" "$tmp/voided.out"
stop_server

# --- no server ----------------------------------------------------------------------------------------------------
port=$(free_port)
soak nobody --host 127.0.0.1 --port "$port" --clients 1 --join-grace 3
[ $? = 1 ] && grep -q "no client joined within 3 s" "$tmp/nobody.out"
check $? "nobody joining fails the run" "$tmp/nobody.out"

: >"$tmp/client.pids"
# Not through soak(): $! must be the script itself, to signal it.
RAID_TOKEN=$code GODOT="$tmp/godot" bash tools/raidserver/hosted_soak.sh --log-dir "$tmp/term" --host 127.0.0.1 \
	--port "$port" --clients 2 >"$tmp/term.out" 2>&1 &
pid=$!
for _ in $(seq 100); do
	[ "$(wc -l <"$tmp/client.pids")" -ge 2 ] && break
	sleep 0.1
done
kill -TERM "$pid"
wait "$pid"
status=$?
left=0
while read -r p; do
	kill -0 "$p" 2>/dev/null && left=1
done <"$tmp/client.pids"
[ "$status" = 1 ] && [ "$left" = 0 ] && grep -q "interrupted" "$tmp/term.out"
check $? "SIGTERM stops every client and fails the run" "$tmp/term.out"

# --- the join code is written nowhere -----------------------------------------------------------------------------
logs="clean gatewrong wrong killed voided nobody term"
found=0
for n in $logs; do
	grep -rqF -- "$code" "$tmp/$n" "$tmp/$n.out" && found=1
done
grep -qF -- "$code" "$tmp/usage.out" "$tmp/usage2.out" "$tmp/gate.log" && found=1
[ "$found" = 0 ]
check $? "the join code is in no output or log"

[ "$failed" = 0 ] && echo "hosted_soak.sh: all checks passed"
exit "$failed"
