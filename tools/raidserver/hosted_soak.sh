#!/usr/bin/env bash
# The hosted soak check (#818, design.md "Join online"): headless debug clients stay on a Derelict server for a set wall
# time, and the run says whether any of them was dropped. bash 3.2 (macOS) and later.
#
#   RAID_TOKEN=<join code> bash tools/raidserver/hosted_soak.sh [options]
#
# The join code comes only from RAID_TOKEN. This script writes it nowhere: it goes to curl on stdin, and client output is
# held in a private temporary directory and copied to the log directory with the code blanked. Godot takes it as
# --net-token, so it is in the clients' process arguments while they run.
#
# One client is one raid: it stays connected until the server ends the raid (or drops it), then a fresh one with a new
# dev name takes its place. A drop is a joined client that loses the server, exits, or gets no snapshot for --stall
# seconds. After its own result a client is no longer counted as connected, and it is a drop only while the raid goes on
# (another client of the same raid has no result): a KIA client still gets snapshots; an extracted one gets none, so
# only its disconnect or exit counts; MIA ends the raid for all. A client that connects and never gets the map (raid
# info) fails the run. Raids are told apart by the layout seed the server sends on joining (a new server process rolls a
# new one; a server started with --seed would count as one raid).
# Exit: 0 PASS, 1 FAIL, 2 usage.
set +x # the join code must not reach a trace
set -u

usage() {
	cat <<'EOF'
Usage: RAID_TOKEN=<join code> bash tools/raidserver/hosted_soak.sh [options]
  --host H            server (SOAK_HOST, derelict-raid.fly.dev); resolved to IPv4
  --port N            UDP port (SOAK_PORT, 24600)
  --clients N         clients (SOAK_CLIENTS, 3)
  --seconds S         how long, from the first join (SOAK_SECONDS, 2700)
  --log-dir D         logs and summary.txt (SOAK_LOG_DIR, a new directory under TMPDIR)
  --gate URL|none     the gate that starts the machine (SOAK_GATE_URL; https://derelict-raid.fly.dev/join for the
                      default host, none otherwise)
  --min-raids N       distinct raids needed to pass (SOAK_MIN_RAIDS, 2)
  --min-connected P   percent of the time each client must be in a raid (SOAK_MIN_CONNECTED, 90)
  --stall S           no snapshot for this long is a drop (SOAK_STALL_SEC, 20)
  --join-grace S      joins failing this long fail the run (SOAK_JOIN_GRACE, 120)
GODOT names the Godot executable (godot); it must be a debug build.
The server must be started with --net-mob-ignore-peers for the run (idle clients die in seconds without it, and the
run fails on their time in a raid), and restored afterwards: docs/design.md, "Join online", has both commands.
EOF
}
bad_usage() {
	echo "hosted_soak: $1" >&2
	usage >&2
	exit 2
}

HOSTED=derelict-raid.fly.dev
host=${SOAK_HOST:-$HOSTED}
port=${SOAK_PORT:-24600}
clients=${SOAK_CLIENTS:-3}
seconds=${SOAK_SECONDS:-2700}
log_dir=${SOAK_LOG_DIR:-}
gate=${SOAK_GATE_URL:-}
min_raids=${SOAK_MIN_RAIDS:-2}
min_connected=${SOAK_MIN_CONNECTED:-90}
stall=${SOAK_STALL_SEC:-20}
join_grace=${SOAK_JOIN_GRACE:-120}
godot=${GODOT:-godot}
JOIN_WAIT_SEC=45  # a client that has neither joined nor exited by then is killed
SETTLE_SEC=5      # at the end, a client silent this long is watched until it speaks or counts as stalled
ORPHAN_SEC=120    # past the deadline and the stall wait, a client whose script was killed quits by itself

while [ $# -gt 0 ]; do
	case $1 in
	-h | --help)
		usage
		exit 0
		;;
	--host | --port | --clients | --seconds | --log-dir | --gate | --min-raids | --min-connected | --stall | --join-grace)
		[ $# -ge 2 ] || bad_usage "$1 needs a value"
		case $1 in
		--host) host=$2 ;;
		--port) port=$2 ;;
		--clients) clients=$2 ;;
		--seconds) seconds=$2 ;;
		--log-dir) log_dir=$2 ;;
		--gate) gate=$2 ;;
		--min-raids) min_raids=$2 ;;
		--min-connected) min_connected=$2 ;;
		--stall) stall=$2 ;;
		--join-grace) join_grace=$2 ;;
		esac
		shift 2
		;;
	*) bad_usage "unknown argument (not shown, in case it is the join code)" ;;
	esac
done
for v in port clients seconds min_raids min_connected stall join_grace; do
	case ${!v} in '' | *[!0-9]* | ??????????*) bad_usage "--$(echo "$v" | tr _ -) needs a whole number" ;; esac
	printf -v "$v" '%d' "$((10#${!v}))" # base 10: a leading zero would make it octal in the arithmetic below
done
[ "$port" -ge 1 ] && [ "$port" -le 65535 ] || bad_usage "--port needs a number 1-65535"
[ "$clients" -ge 1 ] && [ "$seconds" -ge 1 ] && [ "$stall" -ge 1 ] || bad_usage "--clients, --seconds and --stall start at 1"
[ -n "${RAID_TOKEN:-}" ] || bad_usage "RAID_TOKEN is not set (the join code comes only from the environment)"
export RAID_TOKEN
command -v "$godot" >/dev/null 2>&1 || bad_usage "no Godot executable (set GODOT)"
[ -z "$gate" ] && [ "$host" = "$HOSTED" ] && gate=https://$HOSTED/join
[ "$gate" = none ] && gate=""

# Copies stdin to stdout with the join code blanked, as a literal string.
scrub() {
	LC_ALL=C awk 'BEGIN { c = ENVIRON["RAID_TOKEN"]; n = length(c) }
		{ line = $0; out = ""
		  while ((i = index(line, c)) > 0) { out = out substr(line, 1, i - 1) "[join code]"; line = substr(line, i + n) }
		  print out line; fflush() }'
}

# Fly UDP is IPv4 only, so the name is resolved here and the clients get the address.
resolve_ipv4() {
	case $1 in
	*[!0-9.]*) ;;
	*.*.*.*)
		echo "$1"
		return
		;;
	esac
	if command -v python3 >/dev/null 2>&1; then
		python3 -I -c 'import socket, sys; print(socket.getaddrinfo(sys.argv[1], None, socket.AF_INET)[0][4][0])' "$1" 2>/dev/null
	elif command -v getent >/dev/null 2>&1; then
		getent ahostsv4 "$1" | awk 'NR == 1 { print $1 }'
	else
		dscacheutil -q host -a name "$1" | awk '/^ip_address:/ { print $2; exit }'
	fi
}
ip=$(resolve_ipv4 "$host")
if [ -z "$ip" ]; then
	echo "hosted_soak: cannot resolve the host to an IPv4 address" | scrub >&2
	exit 1
fi

repo=$(cd "$(dirname "$0")/../.." && pwd)
[ -n "$log_dir" ] || log_dir=${TMPDIR:-/tmp}/derelict-soak-$(date -u +%Y%m%dT%H%M%SZ)-$$
mkdir -p "$log_dir" || exit 2
log_dir=$(cd "$log_dir" && pwd)
: >"$log_dir/events.log"
raw=$(mktemp -d) || exit 1 # mode 700: unscrubbed client output never enters the log directory

utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
say() { printf '%s %s\n' "$(utc)" "$1" | scrub | tee -a "$log_dir/events.log"; }

interrupted=""
trap 'interrupted=1' INT TERM HUP

# Per slot (1..clients).
slots=""
i=1
while [ "$i" -le "$clients" ]; do
	slots="$slots $i"
	pid[i]=""
	count[i]=0
	name[i]=""
	out[i]=""
	launched[i]=0
	next_launch[i]=0
	joined[i]=""   # $SECONDS at the join, "" while not in a raid
	connected_at[i]="" # $SECONDS when the transport connected, "" before
	seed_of[i]=""
	dropped_at[i]="" # $SECONDS of its last drop with no result, in the raid dropped_seed
	dropped_seed[i]=""
	max_gap[i]=0
	result[i]=""
	rep_size[i]=0  # the client's --net-report file: one line per snapshot reconciled, so its heartbeat
	rep_at[i]=0
	lost_at[i]=""  # $SECONDS when its last raid session ended, "" before its first
	outage[i]=0
	connected[i]=0
	i=$((i + 1))
done

cleanup() {
	trap '' INT TERM HUP
	local i p tries=0 alive
	for i in $slots; do
		[ -n "${pid[i]}" ] && kill -TERM "${pid[i]}" 2>/dev/null
	done
	while [ "$tries" -lt 30 ]; do
		alive=0
		for i in $slots; do
			[ -n "${pid[i]}" ] && kill -0 "${pid[i]}" 2>/dev/null && alive=1
		done
		[ "$alive" -eq 0 ] && break
		tries=$((tries + 1))
		sleep 0.1
	done
	for i in $slots; do
		p=${pid[i]}
		[ -n "$p" ] || continue
		kill -KILL "$p" 2>/dev/null
		wait "$p" 2>/dev/null
		archive "$i"
		pid[i]=""
	done
	rm -rf "$raw"
}
trap cleanup EXIT

sessions=0
joins=0
drops=0
drop_lines=""
failed=0
failed_reasons=""
outages=0
no_maps=0
seeds=""
results=""
win_start=""
deadline=0
abort=""
gate_ok_at=-100
gate_next=0
gate_last=""
server_version=""
run_id=s$(date +%s)$((RANDOM % 1000)) # dev names are fresh: a name plays a raid once

# POSTs the join code to the gate (which starts a stopped machine). True once it answered "started" just now.
poke_gate() {
	[ $((SECONDS - gate_ok_at)) -lt 3 ] && return 0
	[ "$SECONDS" -lt "$gate_next" ] && return 1
	local json reply status body state
	json=${RAID_TOKEN//\\/\\\\}
	json=${json//\"/\\\"}
	reply=$(printf '{"code": "%s"}' "$json" |
		curl -sS --max-time 8 -H 'Content-Type: application/json' --data @- -w '\n%{http_code}' "$gate" 2>/dev/null)
	status=${reply##*$'\n'}
	body=${reply%$'\n'*}
	gate_next=$((SECONDS + 3))
	state="HTTP $status"
	if [ "$status" = 200 ]; then
		server_version=$(printf '%s' "$body" | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p')
		case $body in
		*'"started"'*)
			state=started
			gate_ok_at=$SECONDS
			;;
		*) state=starting ;;
		esac
	elif [ "$status" = 403 ]; then
		abort="the gate refused the join code"
	elif [ "$status" = 429 ]; then
		gate_next=$((SECONDS + 60))
	fi
	[ "$state" != "$gate_last" ] && say "gate: $state"
	gate_last=$state
	[ "$state" = started ]
}

# Adds slot $1's time in a raid, up to now or the deadline.
credit() {
	local i=$1 to=$SECONDS
	[ "$to" -gt "$deadline" ] && to=$deadline
	[ "$to" -gt "${joined[i]}" ] && connected[i]=$((connected[i] + to - joined[i]))
}

launch() {
	local i=$1
	count[i]=$((count[i] + 1))
	sessions=$((sessions + 1))
	name[i]=$run_id-$i-${count[i]}
	out[i]=$raw/client$i-${count[i]}.log
	rm -f "$raw/report$i"
	"$godot" --headless --path "$repo" -- --connect "$ip" --port "$port" --dev-login "${name[i]}" \
		--net-token "$RAID_TOKEN" --net-report "$raw/report$i" --net-quit-after "$(quit_after)" \
		</dev/null >"${out[i]}" 2>&1 &
	pid[i]=$!
	launched[i]=$SECONDS
	next_launch[i]=$((SECONDS + 2))
	joined[i]=""
	connected_at[i]=""
	result[i]=""
}

# --net-quit-after for a client launched now: past the deadline (before the first join, past the latest it can be).
quit_after() {
	local left=$((seconds + join_grace))
	[ -n "$win_start" ] && left=$((deadline - SECONDS))
	echo $((left + stall + ORPHAN_SEC))
}

archive() {
	local f=${out[$1]}
	[ -f "$f" ] || return 0
	scrub <"$f" >"$log_dir/${f##*/}"
	rm -f "$f"
}

# The session's process is gone or must go: stop it, keep its scrubbed log.
close_session() {
	local i=$1
	if [ -n "${joined[i]}" ]; then
		[ -z "${result[i]}" ] && credit "$i" # with a result it was counted up to there
		lost_at[i]=$SECONDS
		joined[i]=""
	fi
	kill -KILL "${pid[i]}" 2>/dev/null
	wait "${pid[i]}" 2>/dev/null
	pid[i]=""
	archive "$i"
}

last_line() { grep -E 'NET:|ERROR' "${out[$1]}" | tail -n 1 | sed 's/^NET: //'; }

# True while the raid client $1 joined goes on: another client of it has no result yet, or was just dropped without one.
raid_goes_on() {
	local j
	for j in $slots; do
		[ "$j" -ne "$1" ] || continue
		if [ -n "${joined[j]}" ] && [ "${seed_of[j]}" = "${seed_of[$1]}" ] && ! grep -q '^NET: my result ' "${out[j]}"; then
			return 0
		fi
		if [ "${dropped_seed[j]}" = "${seed_of[$1]}" ] && [ $((SECONDS - dropped_at[j])) -le "$stall" ]; then
			return 0
		fi
	done
	return 1
}

# True when the server should be sending client $1 snapshots: in a raid with no result, or killed in one that goes on.
expects_snapshots() {
	[ -n "${joined[$1]}" ] || return 1
	case ${result[$1]} in
	'') return 0 ;;
	'KILLED IN ACTION') raid_goes_on "$1" ;;
	*) return 1 ;; # extracted: the server sends none; MIA: the clock is out for everyone
	esac
}

# True when the client connected, was not refused and has no map.
no_map() { [ -n "${connected_at[$1]}" ] && [ -z "${joined[$1]}" ] && ! grep -q '^NET: login failed' "${out[$1]}"; }

drop() {
	if [ -z "${result[$1]}" ]; then
		dropped_at[$1]=$SECONDS
		dropped_seed[$1]=${seed_of[$1]}
	fi
	drops=$((drops + 1))
	drop_lines="$drop_lines  $(utc) client $1 (${name[$1]}): $2
"
	say "DROP client $1 (${name[$1]}): $2"
}

failed_join() {
	local why=${2:-no output}
	if no_map "$1"; then
		no_maps=$((no_maps + 1))
		why="connected, no map: $why"
	fi
	failed=$((failed + 1))
	failed_reasons="$failed_reasons$why
"
	say "client $1 (${name[$1]}): join failed: $why"
}

watch_slot() {
	local i=$1 alive=1 rc seed kind size gap expected
	kill -0 "${pid[i]}" 2>/dev/null || alive=0 # read first: a process that has exited has written all it will
	if grep -qE '^NET: (token mismatch|login failed: The server refused the connection token)' "${out[i]}"; then
		abort="the server refused the join code"
		return
	fi
	if [ -z "${connected_at[i]}" ] && grep -q '^NET: connected to the server' "${out[i]}"; then
		connected_at[i]=$SECONDS
	fi
	if [ -z "${joined[i]}" ]; then
		seed=$(sed -n 's/^NET: joined as peer [0-9]* seed \([0-9][0-9]*\).*/\1/p' "${out[i]}" | head -n 1)
		if [ -n "$seed" ]; then
			if [ -z "$win_start" ]; then
				win_start=$SECONDS
				deadline=$((SECONDS + seconds))
			fi
			joins=$((joins + 1))
			seeds="$seeds$seed
"
			joined[i]=$SECONDS
			seed_of[i]=$seed
			rep_size[i]=0
			rep_at[i]=$SECONDS
			outage[i]=0
			say "client $i (${name[i]}): joined, raid seed $seed"
		fi
	fi
	if [ -n "${joined[i]}" ] && [ -z "${result[i]}" ]; then
		kind=$(sed -n 's/^NET: my result \([^,]*\), extract.*/\1/p' "${out[i]}" | head -n 1)
		if [ -n "$kind" ]; then
			result[i]=$kind
			credit "$i"
			results="$results$kind
"
			say "client $i (${name[i]}): result $kind"
		fi
	fi
	if [ "$alive" -eq 0 ]; then
		wait "${pid[i]}" 2>/dev/null
		rc=$?
		if [ -z "${joined[i]}" ]; then
			failed_join "$i" "$(last_line "$i")"
		elif [ -z "${result[i]}" ]; then
			if grep -q '^NET: disconnected' "${out[i]}"; then
				drop "$i" "disconnected"
			else
				drop "$i" "client exited $rc without a result: $(last_line "$i")"
			fi
		elif [ "${result[i]}" != 'MISSING IN ACTION' ] && raid_goes_on "$i"; then
			if grep -q '^NET: disconnected' "${out[i]}"; then
				drop "$i" "disconnected after its result (${result[i]})"
			else
				drop "$i" "client exited $rc after its result (${result[i]}): $(last_line "$i")"
			fi
		fi
		close_session "$i"
	elif [ -n "${joined[i]}" ]; then
		# Extracted is sent no snapshot, and after MIA the raid is over. A KIA client's report is followed even while its raid
		# does not go on, so that such a pause is never measured as a gap later.
		case ${result[i]} in '' | 'KILLED IN ACTION') ;; *) return ;; esac
		expected=0
		expects_snapshots "$i" && expected=1
		gap=$((SECONDS - rep_at[i]))
		size=0
		[ -f "$raw/report$i" ] && size=$(($(wc -c <"$raw/report$i")))
		if [ "$size" -ne "${rep_size[i]}" ]; then
			rep_size[i]=$size
			rep_at[i]=$SECONDS
		elif [ "$expected" -eq 1 ]; then
			# Measured only while the report stands still: a slow gate request holds this loop up, and a report that grew
			# meanwhile had no gap.
			[ "$gap" -gt "${max_gap[i]}" ] && max_gap[i]=$gap
			if [ "$gap" -ge "$stall" ]; then
				drop "$i" "stalled: no snapshot for $stall s${result[i]:+ after its result (${result[i]})}"
				close_session "$i"
			fi
		fi
	elif [ $((SECONDS - launched[i])) -ge "$JOIN_WAIT_SEC" ]; then
		failed_join "$i" "no join within $JOIN_WAIT_SEC s"
		close_session "$i"
	fi
}

start_utc=$(utc)
say "soak: $clients clients on $host ($ip) port $port for $seconds s; logs in $log_dir"
if [ ! -d "$repo/.godot" ]; then
	say "importing the project"
	"$godot" --headless --path "$repo" --import --quit </dev/null >"$raw/import.log" 2>&1
	rc=$?
	scrub <"$raw/import.log" >"$log_dir/import.log"
	[ "$rc" -eq 0 ] || abort="the project import failed (exit $rc, see import.log)"
fi
start=$SECONDS # the join grace counts from here, not from before an import

while [ -z "$interrupted" ] && [ -z "$abort" ]; do
	for i in $slots; do
		[ -n "${pid[i]}" ] && watch_slot "$i"
	done
	[ -n "$abort" ] && break
	if [ -z "$win_start" ] && [ $((SECONDS - start)) -ge "$join_grace" ]; then
		abort="no client joined within $join_grace s"
		break
	fi
	if [ -n "$win_start" ] && [ "$SECONDS" -ge "$deadline" ]; then
		unsettled=0
		for i in $slots; do
			[ $((SECONDS - rep_at[i])) -ge "$SETTLE_SEC" ] && expects_snapshots "$i" && unsettled=1
		done
		[ "$unsettled" -eq 0 ] && break
	else
		for i in $slots; do
			if [ -z "${joined[i]}" ] && [ -n "${lost_at[i]}" ] && [ "${outage[i]}" -eq 0 ] &&
				[ $((SECONDS - lost_at[i])) -ge "$join_grace" ]; then
				outage[i]=1
				outages=$((outages + 1))
				say "client $i: could not join again for $join_grace s"
			fi
			if [ -z "${pid[i]}" ] && [ "$SECONDS" -ge "${next_launch[i]}" ] && [ -z "$interrupted" ] && [ -z "$abort" ]; then
				if [ -z "$gate" ] || poke_gate; then
					launch "$i"
				fi
			fi
		done
	fi
	sleep 0.5 &
	wait $! # a signal interrupts wait, not a foreground sleep
done

trap '' INT TERM HUP
for i in $slots; do
	[ -n "${pid[i]}" ] && kill -TERM "${pid[i]}" 2>/dev/null
done
for i in $slots; do
	[ -n "${pid[i]}" ] || continue
	# Still waiting for the map at the end: long enough to count, not one that only just connected.
	if no_map "$i" && [ $((SECONDS - connected_at[i])) -ge "$SETTLE_SEC" ]; then
		failed_join "$i" "still waiting at the end"
	fi
	close_session "$i"
done

raids=$(printf '%s' "$seeds" | sort -u | grep -c .)
reasons=""
why() { reasons="$reasons  $1
"; }
[ -n "$interrupted" ] && why "interrupted before the time was up"
[ -n "$abort" ] && why "$abort"
[ "$drops" -gt 0 ] && why "$drops drop(s)"
[ "$raids" -lt "$min_raids" ] && why "$raids distinct raid(s), $min_raids needed"
[ "$no_maps" -gt 0 ] && why "$no_maps join(s) connected but never got the map"
[ "$outages" -gt 0 ] && why "$outages time(s) a client could not join again for $join_grace s"
coverage=""
for i in $slots; do
	pct=$((connected[i] * 100 / seconds))
	coverage="$coverage  client $i: ${connected[i]} s ($pct%), longest snapshot gap ${max_gap[i]} s
"
	if [ -z "$interrupted$abort" ] && [ "$pct" -lt "$min_connected" ]; then
		why "client $i was in a raid $pct% of the time, $min_connected% needed"
	fi
done
verdict=PASS
status=0
if [ -n "$reasons" ]; then
	verdict=FAIL
	status=1
fi

{
	echo "Hosted soak: $verdict"
	[ -n "$reasons" ] && printf 'Why:\n%s' "$reasons"
	echo "Server: $host ($ip) port $port, gate ${gate:-none}${server_version:+, version $server_version}"
	echo "Start (UTC): $start_utc"
	echo "End (UTC): $(utc)"
	echo "Time asked: $seconds s from the first join, $clients clients"
	echo "Client sessions: $sessions"
	echo "Joins: $joins"
	echo "Distinct raids (by layout seed): $raids"
	printf '%s' "$seeds" | sort | uniq -c | awk '{ printf "  seed %s: %s joins\n", $2, $1 }'
	echo "Results:"
	printf '%s' "$results" | sort | uniq -c | awk '{ n = $1; $1 = ""; printf " %s: %d\n", $0, n }'
	echo "Drops: $drops"
	printf '%s' "$drop_lines"
	echo "Failed joins (retried): $failed"
	printf '%s' "$failed_reasons" | sort | uniq -c | awk '{ n = $1; $1 = ""; printf " %s: %d\n", $0, n }'
	echo "In a raid:"
	printf '%s' "$coverage"
	echo "Logs: $log_dir"
} | scrub | tee "$log_dir/summary.txt"
exit "$status"
