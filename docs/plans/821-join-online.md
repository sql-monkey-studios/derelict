# Join online from the Esc menu (#821): execution plan

Contract: ticket `sql-monkey-studios/derelict#821` (read with `gh issue view 821 -R sql-monkey-studios/derelict`).
Settled: tkneeland/derelict:D25 (Fly, on only while the devs play), tkneeland/derelict:D27 (the button and on/off).

## Shape

One Fly app (`derelict-raid`), one image built from this repo, two process groups:

| Group | Machine | Runs | Public port | Autostart |
|---|---|---|---|---|
| `raid` | one `performance-1x`, 2 GB, `iad`, volume `raid_data` (1 GB) at `/data` | Godot headless **debug** build (the editor binary), so debug logins work | UDP 24600 | no |
| `gate` | one `shared-cpu-1x`, 256 MB | `tools/raidserver/gate.py` (Python stdlib) | HTTPS 443 | yes; stops when idle |

Fly does not start a machine for a UDP packet (autostart is the proxy's, for TCP/HTTP), so the gate does it: a port
scan can only wake the gate (fractions of a cent), never the raid machine.

## Gate

- `POST /join`, JSON `{"code": "..."}`. Code compared with the `RAID_TOKEN` secret in constant time.
  Wrong code: 403 `{"error":"code"}`, and after 10 wrong tries in a minute from one address: 429.
- Right code: reads the app's machines (Fly Machines API), starts the `raid` one when it is stopped, answers 200
  `{"state":"starting"|"started","version":"<release>"}`. API failure: 503 `{"error":"start"}`.
  Two joins at once: both target the same one machine, so there is one server and one raid. A start refused because the
  machine is already starting or stopping is not an error: the answer is `starting` and the client asks again.
- Credential: a Fly **deploy token scoped to this app only**, stored as the app secret `GATE_FLY_TOKEN`
  (piped from `fly tokens create` into `fly secrets import`, never printed). `raid.sh` unsets it before Godot starts.
- Any other path or method: 404, and the raid machine is not touched.

## Raid machine

`tools/raidserver/raid.sh` is the machine's only process, with restart policy `never`, so the machine stops (and CPU and
RAM billing with it) when the script ends.

- `user://` is on the volume (`XDG_DATA_HOME=/data`), so `server_profiles/` survives stops and deploys.
- Server flags: `--server --bind fly-global-services --port 24600 --allow-dev-login --net-token $RAID_TOKEN
  --net-idle-exit 300 --net-restart-when-done --net-reconnect-window 3600 --net-stop-file <path>`. An empty `RAID_TOKEN` refuses to start.
- `--net-idle-exit <s>` (new, debug only): quit with code 0 after `<s>` with no **logged-in** player, at start and after
  the last one leaves. A connection that never passes the login does not count.
- `--net-restart-when-done` (new, debug switch): the existing end of a raid (`_check_raid_over` / `_end_process`: every
  run ended, wait 1 s, disconnect, quit) quits with code 75 instead of 0. `raid.sh` starts a fresh raid on 75; any
  other exit stops the machine.
- `--net-stop-file <path>` (new, debug only): when the file appears, the server **voids** the running raid: every
  unsettled player's profile is written back as it was when they joined (no death, no loot, raid mark cleared), everyone
  is disconnected, and it quits 0. `raid.sh` creates the file on SIGTERM (a deploy, `fly machine stop`) and when a limit
  is reached, and kills Godot only if it has not exited 10 s later (`kill_timeout` 20 s). So an update or a limit never
  costs a raider their gear. A crash still counts as a death, as today. A held avatar left behind when the machine idles
  out also counts as a death, as today.
- **Hard limits** (also in `docs/design.md` and a ticket comment): one raid at most 1 hour; the machine at most 4 hours
  from boot, whatever happens. A crash or a hang therefore stops it.

## Game

- `scripts/meta/playtest_join.gd` (new): the remembered name and code (`user://playtest.cfg`, never the profile), the
  messages, the config (`playtest = true`, host `derelict-raid.fly.dev` resolved to IPv4, port 24600, `dev_login` name,
  `token` code).
- `scripts/meta/playtest_screen.gd` + `scenes/playtest_join.tscn` (new): asks name and code the first time (and again
  after a wrong code), then "Starting the server..." while it POSTs the gate every 3 s until `started` and probes UDP
  until the server answers (it keeps asking the gate until the probe answers, so a machine that stopped in between is
  started again); then hands the config to the net scene through `NetLaunch.pending`. Gives up after 90 s:
  "The server will not start." Back returns to single player. The gate requester and the probe are test seams.
- `NetRaid` client: a release build sends the debug login and token **only** for a `playtest` config (set in-game, never
  by a command line in a release build). The server alone decides; a release server still refuses debug logins.
- Versions: the gate reports the server's release version; when both the game and the server have one and they differ,
  say so before connecting. The protocol check at the hello stays. In a playtest session every client `_refuse` (map
  mismatch, malformed data) goes to the failure screen as "Different versions" or the refusal, never `quit`; that is
  what covers a source checkout that differs from the server.
- One predicate decides whether the debug login and token are sent (debug build, or a `playtest` config); both sends use
  it.
- Failures land on the login-failed screen with a titled reason ("Wrong join code", "Different versions", "Could not
  join", "Connection lost") and, for a playtest join, a **Join again** button. Never a bare "Login failed".
- A player who already had a run while others are still in the raid is told "Your team is still in the raid. Join
  again when it ends." The gate's 429 says "Too many wrong codes. Wait a minute."
- Result screen (playtest): **Join again** beside Continue. The server may be starting a fresh raid, so the join flow
  waits 2 s before it probes.
- Esc menu: **Join online** when not already online; disabled during a live single-player raid with the line "Finish your
  raid to join online" (leaving a raid counts as a death, which would change the single-player save). The title screen
  gets the same button, so a first launch (which starts in a raid) can join without playing first.
- Online Esc menu: **Back to single player** (`leave_to_menu`), with a line that the avatar stays in the raid.
- Leaving single player for online first does what quitting does (the space map saves ship and fuel); after that,
  going online writes nothing to the single-player profile.

## Release

`release.yml` gets a `server` job after the itch push: `flyctl deploy . --config tools/raidserver/fly.toml --ha=false`
(build context the whole repo, `tools/raidserver/Dockerfile` with its `.dockerignore`, the Godot import run at build),
with the tag's version as a build argument and the repo secret `FLY_API_TOKEN` (an app-scoped deploy token). The job
**fails** when the secret is missing or the deploy fails, since players would then see "Different versions"; recovery is
re-running the job. A stopped raid machine stays stopped. A running one is stopped with the raid voided (above).
`auto-release.yml` also releases on `tools/raidserver/**`.

## One-time setup (done by the builder, not by players)

Volume `raid_data` 1 GB in `iad` (about $0.15 a month, under the approved $2); remove the stopped spare machines (no
volume, no data); secrets `GATE_FLY_TOKEN` (Fly) and `FLY_API_TOKEN` (GitHub Actions). `RAID_TOKEN` stays as it is.

## Costs and limits of the design

- Gate: billed only while awake; scanned without pause it would cost at most about $2 a month. Volume $0.15 a month.
- The name is the identity (`dev_<name>`): anyone with the join code can play as any name, and code and name travel
  unencrypted over UDP. Acceptable for a dev playtest; Steam logins (#83) replace it. Recorded in `docs/design.md`.
- PR #830 (open) edits `net_raid.gd` and `net_server.gd`: merge `main` and rerun the server tests if it merges first.

## Verification map

| # | Done when | Proof |
|---|---|---|
| V1 | Single player as today at start | full suite `bash tests/run_all.sh` |
| V2 | Esc menu "Join online"; disabled in a live raid; title screen button | headless test |
| V3 | Name and code asked once, remembered | headless test (file round-trip, screen pre-filled) |
| V4 | "Starting the server...", each message, give-up | headless test with a fake gate |
| V5 | Join again after result and lost connection; back to single player; reattach | headless tests; reattach is #363's |
| V6 | Single-player save unchanged | headless test: profile file bytes before and after a playtest session |
| V7 | Idle exit, restart when done | headless server tests |
| V8 | Gate: wrong code never starts; right code starts; twice at once; API failure; rate limit | `tests/test_raid_gate.sh` (Python unittest, fake Machines API) |
| V9 | Release client can log in; command line still cannot | an exported **release** build (macOS here) joins a token-protected server; Windows is not tried |
| V11 | raid.sh: fresh raid on 75, stops on crash and hang, both limits, stop file on SIGTERM | `tests/test_raid_sh.sh` (fake Godot, short limits) |
| V12 | A voided raid costs nothing: stop file mid-raid, profile as at join | headless server test |
| V13 | Every refusal in a playtest session lands on a screen (map mismatch) | headless test |
| V10 | Live: join starts the stopped machine, a client gets in, progress survives a stop, machine stops after 5 idle minutes (Fly reports `stopped`, which is not billed for CPU or RAM), wrong code and a scan leave it stopped, two joins at once reach one server. The release job itself first runs after merge | deploy from the branch; recorded in `test-results/821-live/` |

Invalidators: any change under `scripts/net/`, `tools/raidserver/`, the join scripts.

## Closeout (2026-12-24)

PR: https://github.com/sql-monkey-studios/derelict/pull/832. Delivered as planned: D1 server (orchestrator), D2 game (one
Sonnet worker), then fixes from two review passes and the live run. Every V row passed (`test-results/821-live/`,
`test-results/suite/`) except: Windows not tried (V9 on macOS only), and the release workflow's server job first runs
after merge.

Deviations from the plan: the playtest server keeps a dropped player's avatar for the whole raid
(`--net-reconnect-window`, the ticket asks for it); the server counts wrong join codes per address; the next raid is
not started once everyone who played has gone; the game asks the gate without compression (Fly's edge gzip left
`HTTPRequest` with an empty answer). Reviewers ran on Sonnet (the hive uses the cheapest model that can do the job).
