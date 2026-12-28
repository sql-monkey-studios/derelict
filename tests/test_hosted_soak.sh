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
if ! python3 -c '' >/dev/null 2>&1; then
	echo "SKIP: no python3 here"
	exit 0
fi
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

[ -d .godot ] || "$real_godot" --headless --path . --import --quit >"$tmp/import.log" 2>&1

soak port0 --host 127.0.0.1 --port 0
status0=$?
soak port65536 --host 127.0.0.1 --port 65536
status1=$?
[ "$status0" = 2 ] && [ "$status1" = 2 ] && grep -q -- "--port" "$tmp/port0.out" && grep -q -- "--port" "$tmp/port65536.out"
check $? "a port outside 1-65535 is a usage error" "$tmp/port65536.out"
bash tools/raidserver/hosted_soak.sh --help >"$tmp/help.out" 2>&1
grep -q -- "--net-mob-ignore-peers" "$tmp/help.out"
check $? "the usage text says the server needs --net-mob-ignore-peers" "$tmp/help.out"

# --- scripted clients: what a client prints and when its snapshots stop, by scenario -------------------------------
cat >"$tmp/fake" <<'FAKE'
#!/usr/bin/env bash
case " $* " in
*" --import "*)
	sleep "${FAKE_IMPORT_SEC:-0}"
	exit "${FAKE_IMPORT_STATUS:-0}"
	;;
esac
printf 'argv: %s\n' "$*"
name="" report=""
while [ $# -gt 0 ]; do
	case $1 in
	--dev-login) name=$2 ;;
	--net-report) report=$2 ;;
	esac
	shift
done
count=${name##*-}
slot=${name%-*}
slot=${slot##*-}
connect() { echo "NET: connected to the server"; }
join() { # seed
	connect
	echo "NET: joined as peer $slot seed $1"
}
result() { echo "NET: my result $1, extract -, killer -"; }
beat() { # seconds of snapshots
	local end=$((SECONDS + $1)) # by the clock: the sleeps run long on a busy machine
	while [ "$SECONDS" -le "$end" ]; do
		echo tick >>"$report"
		sleep 0.2
	done
}
lose() {
	echo "NET: disconnected"
	exit 0
}
healthy() {
	join "${1:-7}"
	beat 60
}
case $FAKE:$slot:$count in
kialost:1:1) join 7; beat 1; result "KILLED IN ACTION"; beat 1; lose ;;
kiasilent:1:1) join 7; result "KILLED IN ACTION"; beat 1; exec sleep 60 ;;
kiastays:1:1) join 7; result "KILLED IN ACTION"; beat 60 ;;
extracted:1:1) join 7; result "EXTRACTED"; exec sleep 60 ;;
raidend:1:1) join 7; result "KILLED IN ACTION"; beat 4; lose ;;
raidend:2:1) join 7; beat 2; result "MISSING IN ACTION"; beat 2; lose ;;
raidend:*) healthy 8 ;;
nomap:1:1) connect; lose ;;
nomaphang:1:*) connect; exec sleep 60 ;;
refused:1:1) connect; echo "NET: login failed: The raid is over."; exit 0 ;;
gap:1:1) join 7; beat 1; sleep 6; beat 60 ;;
slowgate:1:1) join 7; beat 3; result "MISSING IN ACTION"; lose ;;
*) healthy ;;
esac
FAKE
chmod +x "$tmp/fake"
# A gate that answers "started" only after 6 s: the script's one loop is blocked that long at each poke.
mkdir -p "$tmp/slowbin"
cat >"$tmp/slowbin/curl" <<'FAKE'
#!/usr/bin/env bash
cat >/dev/null
sleep 6
printf '{"status": "started"}\n200'
FAKE
chmod +x "$tmp/slowbin/curl"

fake() { # scenario, name, options...
	local scenario=$1 name=$2
	shift 2
	FAKE=$scenario RAID_TOKEN=$code GODOT="$tmp/fake" bash "${SOAK_SCRIPT:-tools/raidserver/hosted_soak.sh}" \
		--log-dir "$tmp/$name" --host 127.0.0.1 --clients 2 --seconds 8 --stall 3 --min-raids 1 --min-connected 0 "$@" \
		>"$tmp/$name.out" 2>&1
	echo $? >"$tmp/$name.status"
}
ended() { # name, exit status
	[ "$(cat "$tmp/$1.status")" = "$2" ]
}
# A checkout with no .godot yet, so the script imports first.
mkdir -p "$tmp/repo/tools/raidserver"
cp tools/raidserver/hosted_soak.sh "$tmp/repo/tools/raidserver/"

fake kialost kialost &
fake kiasilent kiasilent &
fake kiastays kiastays --min-connected 50 &
fake extracted extracted --seconds 09 --stall 03 &
fake raidend raidend --seconds 9 --min-raids 2 &
fake nomap nomap &
fake nomaphang nomaphang &
fake refused refused &
fake gap gap --stall 12 --seconds 11 &
PATH="$tmp/slowbin:$PATH" fake slowgate slowgate --gate http://gate.invalid/join --stall 15 --seconds 14 &
FAKE_IMPORT_SEC=4 SOAK_SCRIPT="$tmp/repo/tools/raidserver/hosted_soak.sh" fake ok slowimport --join-grace 3 &
FAKE_IMPORT_STATUS=1 SOAK_SCRIPT="$tmp/repo/tools/raidserver/hosted_soak.sh" fake ok badimport &
wait

ended kialost 1 && grep -q "^Drops: 1$" "$tmp/kialost.out" &&
	grep -q "DROP client 1 .*disconnected after its result (KILLED IN ACTION)" "$tmp/kialost.out"
check $? "a disconnect after a KIA, the raid still going, is a drop" "$tmp/kialost.out"
ended kiasilent 1 && grep -q "^Drops: 1$" "$tmp/kiasilent.out" &&
	grep -q "DROP client 1 .*stalled: no snapshot for 3 s after its result (KILLED IN ACTION)" "$tmp/kiasilent.out"
check $? "snapshots stopping after a KIA, the raid still going, is a drop" "$tmp/kiasilent.out"
ended kiastays 1 && grep -q "^Drops: 0$" "$tmp/kiastays.out" &&
	grep -qE "client 1 was in a raid [0-9]*% of the time, 50% needed" "$tmp/kiastays.out" &&
	! grep -q "client 2 was in a raid" "$tmp/kiastays.out"
check $? "the time after a client's own result is not counted as connected" "$tmp/kiastays.out"
ended extracted 0 && grep -q "^Drops: 0$" "$tmp/extracted.out"
check $? "an extracted client gets no snapshots and is not stalled" "$tmp/extracted.out"
grep -q "^Time asked: 9 s" "$tmp/extracted.out" && ! grep -q "value too great" "$tmp/extracted.out"
check $? "a number with a leading zero is read as base 10" "$tmp/extracted.out"
ended raidend 0 && grep -q "^Drops: 0$" "$tmp/raidend.out" && grep -q "^Distinct raids (by layout seed): 2$" "$tmp/raidend.out"
check $? "a raid ending and the server restarting is not a drop" "$tmp/raidend.out"
ended nomap 1 && grep -q "1 join(s) connected but never got the map" "$tmp/nomap.out"
check $? "a connection that ends before the map arrives fails the run" "$tmp/nomap.out"
ended nomaphang 1 && grep -q "1 join(s) connected but never got the map" "$tmp/nomaphang.out"
check $? "a client still waiting for the map at the end fails the run" "$tmp/nomaphang.out"
ended refused 0 && grep -q "^Failed joins (retried): 1$" "$tmp/refused.out"
check $? "a refused join is retried, not counted as a missing map" "$tmp/refused.out"
ended gap 0 && grep -qE "client 1: .*longest snapshot gap [5-9] s" "$tmp/gap.out" &&
	grep -qE "client 2: .*longest snapshot gap [0-3] s" "$tmp/gap.out"
check $? "the longest snapshot gap is reported per client" "$tmp/gap.out"
ended slowgate 0 && grep -qE "client 2: .*longest snapshot gap [0-2] s" "$tmp/slowgate.out"
check $? "time the script spent waiting on the gate is not reported as a snapshot gap" "$tmp/slowgate.out"
quit_after=$(sed -n 's/^argv: .*--net-quit-after \([0-9]*\).*/\1/p' "$tmp/gap/client1-1.log")
[ -n "$quit_after" ] && [ "$quit_after" -gt 11 ]
check $? "each client is told to quit on its own past the deadline" "$tmp/gap/client1-1.log"
ended slowimport 0 && grep -q "importing the project" "$tmp/slowimport.out"
check $? "the join grace starts after the import" "$tmp/slowimport.out"
ended badimport 1 && grep -q "the project import failed" "$tmp/badimport.out" &&
	grep -q "^Client sessions: 0$" "$tmp/badimport.out"
check $? "a failed import fails the run with no client started" "$tmp/badimport.out"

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
# Idle clients die within seconds unless mobs ignore them.
serve 8 --net-mob-ignore-peers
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
grep -q "^NET: connected to the server" "$tmp"/clean/client1-1.log
check $? "a client says it connected, before the map" "$tmp/clean/client1-1.log"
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
logs="clean gatewrong wrong killed voided nobody term kialost kiasilent kiastays extracted raidend nomap nomaphang
refused gap slowimport badimport"
found=0
for n in $logs; do
	grep -rqF -- "$code" "$tmp/$n" "$tmp/$n.out" && found=1
done
grep -qF -- "$code" "$tmp/usage.out" "$tmp/usage2.out" "$tmp/gate.log" && found=1
[ "$found" = 0 ]
check $? "the join code is in no output or log"

[ "$failed" = 0 ] && echo "hosted_soak.sh: all checks passed"
exit "$failed"
