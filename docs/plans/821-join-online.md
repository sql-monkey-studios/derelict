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
  --net-idle-exit 300 --net-restart-when-done`. An empty `RAID_TOKEN` refuses to start.
- `--net-idle-exit <s>` (new, debug only): quit with code 0 after `<s>` with nobody connected, at start and after the
  last player leaves. It counts links, as `--net-exit-when-empty` does.
- `--net-restart-when-done` (new, debug switch): with nobody connected, once somebody has played and every run of this
  raid has ended (or the clock is out), quit with code 75 after 1 s. `raid.sh` starts a fresh raid on 75; any other exit
  stops the machine. A held (disconnected) avatar still in the raid keeps the raid.
- **Hard limits** (also in `docs/design.md`): one raid process at most 1 hour (`timeout`); the machine at most 4 hours
  from boot, whatever happens. A crash or a hang therefore stops it.

## Game

- `scripts/meta/playtest_join.gd` (new): the remembered name and code (`user://playtest.cfg`, never the profile), the
  messages, the config (`playtest = true`, host `derelict-raid.fly.dev` resolved to IPv4, port 24600, `dev_login` name,
  `token` code).
- `scripts/meta/playtest_screen.gd` + `scenes/playtest_join.tscn` (new): asks name and code the first time (and again
  after a wrong code), then "Starting the server..." while it POSTs the gate every 3 s until `started` and probes UDP
  until the server answers; then hands the config to the net scene through `NetLaunch.pending`. Gives up after 90 s:
  "The server will not start." Back returns to single player. The gate requester and the probe are test seams.
- `NetRaid` client: a release build sends the debug login and token **only** for a `playtest` config (set in-game, never
  by a command line in a release build). The server alone decides; a release server still refuses debug logins.
- Versions: the gate reports the server's release version; when both the game and the server have one and they differ,
  say so before connecting. The protocol check at the hello stays.
- Failures land on the login-failed screen with a titled reason ("Wrong join code", "Different versions", "Could not
  join", "Connection lost") and, for a playtest join, a **Join again** button. Never a bare "Login failed".
- Result screen (playtest): **Join again** beside Continue. The server may be starting a fresh raid, so the join flow
  waits 2 s before it probes.
- Esc menu: **Join online** when not already online; disabled during a live single-player raid with the line "Finish your
  raid to join online" (leaving a raid counts as a death, which would change the single-player save). The title screen
  gets the same button, so a first launch (which starts in a raid) can join without playing first.
- Online Esc menu: **Back to single player** (`leave_to_menu`).
- Going online writes nothing to the single-player profile.

## Release

`release.yml` gets a `server` job after the itch push: `flyctl deploy` of `tools/raidserver/` with the tag's version as
a build argument, using the repo secret `FLY_API_TOKEN` (an app-scoped deploy token; job warns and passes when unset).
`auto-release.yml` also releases on `tools/raidserver/**`. A deploy while people play restarts the raid.

## One-time setup (done by the builder, not by players)

Volume `raid_data` 1 GB in `iad` (about $0.15 a month, under the approved $2); remove the stopped spare machines (no
volume, no data); secrets `GATE_FLY_TOKEN` (Fly) and `FLY_API_TOKEN` (GitHub Actions). `RAID_TOKEN` stays as it is.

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
| V9 | Release client can log in; command line still cannot | headless test on the credential functions |
| V10 | Live: join starts the stopped machine, a client gets in, progress survives a stop, machine stops after 5 idle minutes, wrong code and a scan leave it stopped | deploy from the branch; recorded in `test-results/821-live/` |

Invalidators: any change under `scripts/net/`, `tools/raidserver/`, the join scripts.
