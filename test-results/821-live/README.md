# Join online: live run against derelict-raid, 2026-12-24 (UTC)

The branch deployed to the Fly app `derelict-raid` (version stamp 0.1.17). Clients: the real "Join online" screen,
driven headless from a source checkout on macOS, and one exported macOS release build. The join code was read from the
running machine into a temporary file, never printed, and deleted afterwards. The test profiles (`hive_test_*`) were
removed from the volume and the raid machine left stopped.

`clients.txt` and `server-log.txt` hold the captured lines that were still there at the end. Fly keeps only a short log
buffer, so the earlier lines are quoted here as captured during the run.

| Check | Result | Evidence |
|---|---|---|
| Stops itself after 5 idle minutes | PASS | booted 05:48:58; `05:53:58 NET: no player logged in; exiting`, `05:53:59 raid: stopping the machine (server exit 0)`; Fly state `stopped` |
| Same after the last player leaves | PASS | `06:02:34` last player left, `06:07:34 NET: no player logged in; exiting`, state `stopped` |
| Wrong code, GET and a UDP packet never start it | PASS | three `403`, two `404`, one UDP packet and one ENet probe; 05:54:44 state still `raid=stopped` |
| Two joins at once on a stopped server | PASS | both `JOINED ... seed=554609721` at 05:54:52 and 05:54:53 (about 6 s from stopped) |
| Cold start, gate and raid both asleep | PASS | 06:08:08 to 06:08:20, 12 s |
| A stop mid-raid costs nothing | PASS | `05:55:08 Sending signal SIGTERM to main child process`, `raid: asking the server to stop`, `NET: raid voided; stopping`, exit 0; both profile files then `raid_in_progress: false`, credits 500 |
| Progress survives stop and update | PASS | credits edited to 1234 on the volume, machine stopped, redeployed (stayed `stopped`), next join: `credits=1234` |
| Same character after a disconnect, past 2 minutes | PASS | dropped 05:57:13, `05:59:49 NET: peer 1689960757 reattached to its avatar` |
| A release build can join | PASS | `release JOINED debug_build=false version=0.1.17` |
| Wrong code and lost connection say so | PASS | "Wrong join code / That join code is not right.", "Connection lost / The connection to the server was lost." |
| Join code in the Fly logs | PASS | 0 occurrences |

Not tried live: Windows, a raid ending and the next one starting (covered by `tests/test_net_server_flags.gd` and
`tests/test_raid_sh.sh`), the 1 h and 4 h limits (covered with short limits by `tests/test_raid_sh.sh`), and the release
workflow's server job, which first runs after merge.

A bug found by this run and fixed on the branch: Fly's edge gzips the gate's answer, which Godot's `HTTPRequest` read
as empty, so every join ended in "The server will not start" (`tests/test_playtest_join.gd` now checks that no
compression is offered).
