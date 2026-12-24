# Technical plan: #81 Online (shared raids, then the shared space map)

Status: **APPROVED rev 6** (rev 6: 2026-12-22, ticket #781; approved by a member, 2026-12-23, #799). Rev 6 builds in the
owner's answers (§5) and the code that merged since rev 5; §12 lists both.

Work package: `sql-monkey-studios/derelict#81` (epic; `high`, `needs-plan`). Planning base: `main` @ eb3e9a1, code
re-read there on 2026-12-22 (Godot 4.6.2). Depends on #36, the multiplayer server: all its code is merged, but it
stays open for two human playtests, which wait on #772 (the owner could not reach the dev server). Planning does not
wait on that; building does (§11).

## 1. Intent and relationship to the contract

The fixed contract is issue #81; it is not restated. Its scope lines map to this plan as follows:

| #81 scope line | This plan |
|---|---|
| About 6 players each; join one with room and at least 8 min left, otherwise a new one starts | L1-L7, children C1-C3, C5. The owner set the limit at 8 players, busiest raid first (D16). "A new one starts" holds up to what one server can run (`--max-instances`, 4); past it the request is refused `busy` (#768, still open: §5) |
| Late joiners land in a picked-over map with stirred-up mobs | L8, L13, child C4 (D17, D19) |
| Sectors become shared once the server lands | Child epic C6 under #81, a later stage planned on its own after C5 (D15); not designed here |
| Related: #36 multiplayer | Builds on #36's dedicated server; reopens none of N1-N15 |

Owner records this plan builds on (`docs/grill-decisions.md`): **Q16** own servers, US-East only for EA, autoscaling
fleet later; **Q20/Q36** at most 8 players per raid, typically ~6, late joiners fill slots; **Q21** no matchmaking
(sector depth is the difficulty band); **Q23** disconnect: the body stays, 2-minute reconnect, otherwise dead at raid
end; **Q37** normal raids 20 min, boss 30 min; **Q38** sectors are one shared world each with interest management.
design.md "Raids on planets" holds the #81 wording.

## 2. Epic exit criteria (HG1 approves them)

- **X1 Allocation by the server.** A player who asks to raid a derelict is placed by the server, never by the client,
  in a running instance of that derelict that has room, has at least 8 minutes left (plus a 32 s allowance for
  connecting, L3) and that the player has not already raided; when none has, a new instance starts and the player
  joins it (up to the server's limit, L3).
- **X2 Late joiners.** A late joiner enters the live world as the earlier players left it (looted containers, bodies,
  opened or broken doors, mobs where they are and in whatever state they are), with the server's remaining clock, and
  meets stirred-up mobs under L13.
- **X3 One run per player across the host.** A player id has at most one seat, live run or open server profile across
  every instance the director runs; an instance in director mode admits only a player the director seated there, or
  the owner of an avatar it is already holding (a reconnect). This holds by construction (L4-L7); an ungranted join is
  detected and logged as an error, which contains but cannot undo a double open, so it is never relied on. No client
  message can pick an instance, a port, a seed, or bypass the room, the 8-minute or the already-raided rule.
- **X4 Lifecycle.** The director launches instances and reaps them when they exit. A crashed instance, a lost link or a
  restarted director never lets a player id hold two runs or two open profiles; players in an instance that crashed or
  ended without saving are settled by the existing profile crash guard (`Profile.resolve_abandoned_raid`: a death).
- **X5 Unchanged paths.** `--server`/`--connect` without a director, the debug "Join dev server"/F7 path (HG2 of #36),
  and offline single-player behave exactly as today, with one deliberate fix (L9: a lost connection no longer traps a
  player on the stash-full step); the full suite passes; `docs/design.md` records every decision.
- **X6 Shared space map.** Child epic C6 is closed (D15).
- **X7 Shipped rules survive.** The 2-minute reconnect (#363) and the stash-full step (#689) work for a player the
  director placed: neither the session lock nor the settled-peer drop breaks them.
- **Out of the epic:** renting and setting up the real server (its own follow-up ticket F1, §11: it needs the owner's
  account, money and working Steam logins); a multi-host or autoscaling fleet and regions (D20, Q16); parties joining
  together (Q15); an online hub or stash (#72, see R7); matchmaking by skill (Q21 says none); spectating.

## 3. Current state (planning read, `main` @ eb3e9a1)

- **One raid per process.** `NetRaid.start_server` builds one level (seed from `--seed` or `randi()`, avoiding the
  rooms in `ProfileStore.known_last_rooms()`), mobs, crates, doors, events and the `Raid` rules, and the clock starts
  at server start, not at the first join (design.md "Raid clock"). When every run has ended (or the clock ran out with
  no run) the server prints `NET: raid finished`; a real `--server` then disconnects every peer after
  `RESULT_GRACE_SEC` (1 s) and quits with exit 0 (`net_raid.gd:1485-1500`). `Raid.is_finished()` is "at least one run
  and every run over" (`raid.gd:322`), and `Raid.step` returns early once it holds, so the clock stops
  (`raid.gd:353`): today a raid whose last current run ends is over at once, even with most of its clock left.
- **Late join already works inside one process.** `_on_peer_packet` (`net_raid.gd:480-585`) admits a hello while
  `rules.time_left > 0`; `raid_info`'s seventh field carries the remaining clock, and a joiner is told of a running
  blackout and the supply beacon (`_send_blackout_state`, `_send_beacon_state`). A late joiner already shares the live
  world (containers, bodies, doors and mobs are server state). Refusals exist for `in_use`, `played` (one run per player
  per raid, `_had_run`) and `raid_over`.
- **Reconnect exists (#363).** A peer that drops mid-raid leaves its avatar *held* (`Peer.disconnected`, `remote`
  false, profile open). The same validated player id logging in within `RECONNECT_WINDOW_SEC` (120 s, server ticks)
  gets it back through `_reattachable` / `_reattach`, which run before the `played` check and open no profile. After
  the window the avatar stays until it is killed or the clock ends (KIA). A held avatar holds no player's place, so
  today a full server can keep its owner out (design.md "Disconnect").
- **A settled peer keeps its profile open, and may need it.** `_settle` (`net_raid.gd:1352-1393`) removes a peer and
  calls `profiles.close` only when it is already disconnected; once `in_raid` is false `NetServer.receive_intent`
  applies and saves its profile intents (`net_server.gd:1123-1145`). An extract that does not fit the stash sets
  `Profile.overflow_pending` (#689); the result screen then shows the stash-full step, whose keep / discard / leave
  choices are profile intents to the server, and Continue stays disabled until the server's push says nothing is
  pending (`raid_summary.gd` `sync_reconcile`, `continue_now`). A connection that closes first leaves the overflow
  behind at the next profile open (`resolve_abandoned_raid` calls `settle_overflow`).
- **Existing defect that this plan must not spread.** A server disconnect while the result screen is up leaves the
  client on that screen (`_server_disconnected`, `net_raid.gd:828-834`). If the stash-full step is showing,
  `send_intent` then does nothing and Continue never enables: the player is stuck. It can happen on `main` today: the
  last player out has `RESULT_GRACE_SEC` (1 s) before the server disconnects them.
- **Leaving a raid ends the net session.** Continue (`leave_to_menu`), `_login_failed` and `_fail_to_title` all set
  `NetLaunch.net_disabled = true` (`net_raid.gd:893, 919, 992`), after which `NetLaunch.current()` parses no flags
  (`net_launch.gd:179-180`).
- **Every avatar spawns at `level.player_spawn`** (`NetRaid._spawn_avatar`).
- **Capacity.** `NetRaid.MAX_PEERS := 8` was the ENet connection cap; since #836 it caps logged-in players, checked at
  the hello (ENet has 64 slots). That alone does not cap live avatars at 8 (a held one holds no player's place), and a
  settled peer that is still connected holds a player's place with no run.
- **A placeholder join rule exists.** `RaidInstances` (`scripts/meta/raid_instances.gd`, #551) holds `CAPACITY := 6`,
  `MIN_JOIN_SECONDS := 480`, `can_join` and `pick` (the first joinable). Only `tests/test_raid_instances.gd` uses it,
  and its header says the choice among instances is not decided. D16 decides both: 8, busiest first.
- **The session lock is per process.** `in_use` checks only this process's `server.peers`; `_had_run` is per process.
  `ProfileStore` reads and writes `user://server_profiles/<id>.json`, shared by every server process on a host, and its
  cache is per process. **Hazard for #81:** two instances on one host could each open the same player id. The second
  `open` sees the first's raid-started mark and runs `resolve_abandoned_raid` (a death: loadout cleared, so it gets the
  loaner kit), while the first still holds the profile in memory and still saves it (at settle, or on a profile intent
  after settle); whichever saves last wins. That is a duplication and loss path (planning.md: single owner per item).
  X3 and L4 close it.
- **Processes (probed 2026-12-22, §8).** `OS.create_process` children are tracked: `OS.is_process_running(pid)` and
  `OS.get_process_exit_code(pid)` work for them. `OS.is_process_running` is **false** for a live process the caller
  did not start (seen on Windows and on macOS), so a restarted director cannot use it on instances launched by its
  predecessor. `OS.create_process` has no environment parameter; children inherit the parent's environment. On macOS a
  child does not inherit the parent's sockets, outlives a killed parent, and sees its link to it close at once.
- **Mobs calm down.** `Mob.hear` puts a patrolling mob in ALERT for `HEARD_TIME` (4 s); then it patrols again. So
  today a late joiner meets mobs displaced by earlier fights, not mobs that stay stirred up (L13). `hear` is called by
  gunfire for kinds with a `_gunfire_range` (scavenger, stalker, vent moth; the base gunner is deaf to it), and by
  footsteps, doors, grenades, melee and the captain. Mobs open doors on patrol too (`_open_door_ahead`), with no
  player near. Every kind that spots by sight reads `notice_range` only through `Mob._notice_px` and `_notice_px_for`;
  the stalker hunts by sound alone, never calms and never reads it. Brute, captain, scavenger and spitter also walk on
  the base `_patrol`.
- **The overworld is local.** `SpaceMap.dock()` on a derelict places and saves the ship (`persist()`), sets
  `ShipState.raid_from_space` and `raid_dock`, calls `Profile.get_current().begin_raid()` (which may issue a scav kit)
  and loads `main.tscn` (offline raid). The derelict docks are `derelict_a` and `derelict_b` (`Sector.docks()`). The
  debug dev path (`NetLaunch.dev_join`, stash button and F7) joins `127.0.0.1:24600` directly.
- **Launch.** `NetLaunch.Mode { OFFLINE, SERVER, CLIENT }`; debug hooks are read only when `OS.is_debug_build()`. No
  `--online`, `--director*` or `--net-dock` flag exists yet.
- **Steam.** `SteamTicket.fetch()` needs GodotSteam, which is not bundled, so a release client cannot log in to any
  server yet; the server side runs with a stubbed validator in tests.
- Reject codes travel as `NetAuth.encode_reject(code)` (at most 31 bytes); `NetAuth.message_for` falls back to "The
  server refused the login." for an unknown code, so new codes need no protocol bump (`PROTOCOL_VERSION` is 19).
- `tests/run_all.sh` runs every `tests/test_*.gd` and `tests/test_*.sh`, one at a time by default (`-j N` runs N files
  at once), each with a private temp `HOME`, so `user://` is private per file. `test_net_full_raid_processes.gd`
  (three Godot children under a private `HOME`) is already part of every suite run.
- No `GLOSSARY.md` or `docs/adr/`; design.md "Networking" holds the network terms.

## 4. Decisions (proposed; written to design.md "Networking" by the child that builds each)

New terms (added to the Networking "Terms" line by C1): **raid instance** (one dedicated server process running one
raid of one derelict), **director** (the server process that places players in instances and launches and reaps them),
**seat** (the director's short-lived grant of one slot in one instance to one player id), **session lock** (the
director's record that a player id has a request being placed, a seat, a live run or an open server profile; at most
one per id), **held run** (a run whose player dropped; its avatar stands in the raid, #363), **played set** (the
player ids that have had a run in an instance), **orphan end** (an instance that lost its director link for too long
quitting without saving), **starting instance** (launched, not yet `ready`; it takes reservations), **reservation** (a
room slot the director holds on a starting instance for a waiting request), **retire** (the director asking an idle
instance to finish normally to free a capacity slot), **idle instance** (linked, no live run, no open profile, no seat
or reservation), **unlinked server** (a `--server` started without `--director-link`, as every server is today;
distinct from `NetRaid.standalone`, which means "a real process, not the in-process test harness").

- **L1 Process model.** One raid per process stays (N8). A new server launch mode in the same binary, `--director
  [--port N] [--bind IP] [--public-host H] [--instance-ports A-B] [--max-instances K]` (headless), runs the director.
  It launches `--server` children on the same host through an `InstanceLauncher` interface; `LocalProcessLauncher`
  uses `OS.create_process` with the real executable and `--headless`, plus `--path <project dir>`
  (`ProjectSettings.globalize_path("res://")`) when the director runs from the editor binary rather than an export,
  `--log-file <director dir>/logs/instance_<n>.log`, then `--server`, a free port from the range, `--bind` equal to
  the director's `--bind`, `--director-link <port> --instance-id <n> --instance-pool <derelict id> --instance-min-left
  <s>` (the director's `MIN_TIME_LEFT`, L12). The director's own data directory is `user://director` (registry, link
  secret, instance logs). Instance ids never repeat on a host: the next id is the larger of the registry's and one
  past the highest `instance_<n>.log` in `logs/`, so a new instance never reuses an adopted instance's log file. A
  cloud fleet launcher replaces the local one later (D20: one server for now). Defaults *(default)*: director port
  24590, director bind `127.0.0.1` (the `--director` mode has its own defaults; `NetLaunch.parse` records whether
  `--port` and `--bind` were given, since its shared defaults are 24600 and `*`), instance ports 24601-24640,
  `--max-instances` 4 (RAM), and at most `DIRECTOR_MAX_PEERS` = 64 connections at the front door (ENet refuses more;
  the client shows "Could not connect to the server.").
  - *Log lines* (exact strings; tests and HG2 read them). Director: `NET: director listening on <bind>:<port>`, `NET:
    instance <n> launched pid <pid> port <port> pool <pool>`, `NET: instance <n> linked`, `NET: instance <n>
    re-linked`, `NET: instance <n> dropped`, `NET: instance <n> exited code <c>` (`OS.get_process_exit_code`), `NET:
    assigned <player_id> to instance <n>`, `NET: returned <player_id> to instance <n>` (a reconnect, L4), `NET:
    refused <player_id|-> <code>`. Instance: `NET: director link up`, `NET: director link lost`, `NET: director link
    re-linked`, `NET: player <player_id> joined` (L4), and the orphan lines (L7).
  - *Startup checks.* The director builds no level, so it cannot know a raid's length before the instance says so
    (`Raid.duration_for` needs the built level); until then it assumes the shorter cap, `ASSUMED_RAID_SEC` =
    `Raid.NORMAL_DURATION` (1200 s), or `--director-raid-duration`. It refuses to start (exit 1, message naming the
    values) when that is below `MIN_TIME_LEFT + SEAT_TTL + STATUS_SLACK + READY_TIMEOUT`, because a fresh instance
    could then never be seated (with the defaults: 480 + 30 + 2 + 20 = 532 s, against 1200 s). It also takes a host
    lock: a `TCPServer` bound on `127.0.0.1:HOST_LOCK_PORT` (24589), held for its lifetime; a second director on the
    same host fails to bind and refuses to start, because two directors would share `user://server_profiles` outside
    each other's locks. The OS frees the port when the process ends, so the lock is never stale. Tests pass a random
    port with the debug hook `--director-host-lock-port`.
- **L2 Pools.** Instances are pooled by derelict id (the `Sector` dock id the player docked at). A request names a
  derelict id the director knows; anything else is refused `unknown_derelict`. A new instance gets a fresh layout seed
  (the server's own roll; the director never passes `--seed` outside debug tests).
- **L3 Allocation rule (#81, D16, Q20/Q36).** The pure rule lives in the existing `RaidInstances` (`CAPACITY` becomes
  8; `can_join` and `pick` take the fields below and the time threshold, `MIN_JOIN_SECONDS` unless the director passes
  L3's larger one; `pick` returns the busiest); `InstanceDirector` calls it and holds the state. An instance is
  eligible for a request when all hold: it is in the request's pool; it is either *starting* (launched, `ready` not
  yet received) or linked (L6) and `ready`; it is accepting (not finishing, not retiring, not in an adoption hold);
  the requesting player id is **not in its played set** (L4); `live + seats < ROOM_CAP`, where `live` is its
  unfinished runs including held ones and `seats` counts seats and reservations; `connected + held + max(waiting,
  seats) < NetRaid.MAX_PEERS`, where `connected` is its admitted ENet peers (live or settled), `waiting` its peers
  whose Steam check is pending (#836: not those that have said no hello, which take no player's place; usually the
  seated players themselves, so they are not added to their seats), and `held` its held runs still inside the reconnect
  window (so neither a lingering settled peer nor a new joiner can take the player's place a seated or a returning
  player needs); and its remaining
  clock is at least `MIN_TIME_LEFT + SEAT_TTL + STATUS_SLACK` (480 + 30 + 2 = 512 s) at the moment of seating, so a
  joiner who uses the whole seat time still enters with at least 8 minutes left even on a status report up to 1 s old.
  Two short miscounts are accepted: a held player who is logging in again counts in both `held` and `waiting`, so a
  free place can be skipped for up to 12 s; and an unseated peer that is still logging in can hide behind an unused
  seat, so in a full raid a seated player's connect can fail once and they dock again. On `joined` the director moves
  the player from `seats` to `live` and `connected` at once, before the next `status`. A starting instance's `live`
  and `connected` are 0 and its time left is `ASSUMED_RAID_SEC` (L1); from `ready` on the instance's own clock counts.
  Among eligible instances the director picks the most occupied (`live + seats`; fill first), then the most time left,
  then the oldest.
  - *Request lifetime.* Every request has a deadline of `REQUEST_DEADLINE` = 60 s from its arrival (login validation,
    retires, a launch and the seat ack all count); at the deadline it is refused `busy`. If the client's connection
    closes while its request waits, the director cancels it: a reservation is dropped, a pending retire for it is kept
    (the slot is still useful), and a seat already sent is unseated under L5's rules. The client's "Finding a raid"
    screen waits up to 75 s, longer than the deadline, so it always receives the director's answer.
  - *Reservations (concurrent requests).* A request placed on a starting instance gets a reservation and waits (the
    client stays on "Finding a raid"). When `ready` arrives, the director sends `seat` for each reservation (its time
    to live starts then) and answers each request as its `seated` ack arrives (L5). So N requests for one pool that
    arrive while its first instance starts cause one launch, up to `ROOM_CAP` of them. If `ready` does not arrive
    within `READY_TIMEOUT` = 20 s of the launch, every waiting request gets `busy`, the director kills that child (an
    own child that never received a seat, so it holds no player and no profile; L7) and frees its slot when it is
    reaped. If the child exits before `ready` (its port was taken, say), its waiting requests are placed again at
    once, on another port; after `LAUNCH_TRIES` = 2 such exits in a row for a request it gets `busy`.
  - *Capacity.* None eligible and the host below `--max-instances`: launch a new instance in that pool and place the
    request on it as a reservation. None eligible at `--max-instances`: if some instance is idle (linked, no live run,
    no open profile, no seat or reservation), the director retires the idle instance with the least time left (L12
    `retire`), and from that moment counts the freed slot as a *starting* instance of the request's pool: this request
    and later ones for that pool take reservations on it (up to `ROOM_CAP`), so they cause no second retire and no
    false `busy`. It launches once the retired instance has finished (its link closes after `finished`, or its process
    exits); a retire that does not finish within 10 s, or a `retire_refused`, moves the reservations to the next idle
    instance or ends them in `busy`. Only when no instance is idle is the request refused `busy` ("All raid servers
    are busy. Try again shortly."), in the one function `_refuse_full` (#768, §5). So `busy` means the server is
    running its full number of raids, counted over every derelict, each holding a player, an open profile or a seat,
    and none at this derelict can take the player.
  - `ROOM_CAP` = `RaidInstances.CAPACITY` = 8 (D16). Every generated map has the captain's lair today, so every online
    raid lasts 30 minutes (`BOSS_DURATION`) and takes new players during its first ~21.5 minutes; a 20-minute raid
    would take them for ~11.5.
- **L4 Session lock and played sets (X3).** The director keeps `player_id -> (requested | seat | run | open,
  instance)`. The lock is taken in the state `requested` **the moment login validation yields the player id, before
  any allocation**, and stays with the request through every wait (a launch, a retire, a re-placement after
  `seat_refused`); it then follows the seat, the run and the open profile. So a second request by that id, for any
  derelict and on any connection, is refused (`try_again`) while the first is still waiting, and at most one seat is
  ever sent for an id. A refusal, the deadline or a cancel ends a `requested` lock at once; once a seat was sent, L5
  decides. From `seated` on the lock is held until the instance reports `released {player_id}`, which it sends only
  after it has removed that peer and called `profiles.close(player_id)`, so the instance can no longer save that
  profile. `settled` alone never releases a lock. The lock also ends when the director forgets the whole instance
  (L7). A request for a locked player id is refused, except a reconnect (below): `in_raid` when the lock is a run, and
  `try_again` ("The server is still clearing your last request. Try again in a moment.") when it is `requested`, a
  seat (held or unseating) or an open profile, all of which clear by themselves.
  - *Settled peers.* In director mode the instance drops a settled peer that is still connected `RESULT_GRACE_SEC`
    after its RESULT went out (the client stays on its result screen: `_server_disconnected`), so `released` normally
    follows `settled` within about 1.3 s. A settled peer whose profile has `overflow_pending` (#689) is not dropped
    yet: it keeps its connection for its keep / discard / leave intents until nothing is pending, then
    `RESULT_GRACE_SEC` more, and at most `RECONCILE_MAX_SEC` = 180 s after its RESULT (the client shows that limit,
    L9). At that limit it is dropped with the flag still saved, so what did not fit is left behind at the next open,
    exactly as a quit mid-step is today. Its lock holds and its connection counts (`connected`) all that time. A
    client that leaves or drops earlier closes its profile as today, then `released`. An unlinked `--server` keeps
    today's behaviour.
  - *Reconnect (#363, X7).* The instance sends `held {player_id, window_left}` when a peer drops mid-raid
    (`window_left`: seconds left of its `RECONNECT_WINDOW_SEC`; the director counts them down on its own clock) and
    `reattached {player_id}` when it comes back. A request for the **same derelict** by an id whose lock is a held run
    on a linked instance, with window left, is answered `assigned` with that instance's host and port: no seat, no new
    lock, no room check (its connection slot is kept, L3). Any other request by that id is refused `in_raid` ("You are
    still in another raid. Dock at that derelict to go back in, or wait for it to end."): another derelict, a passed
    window, a lost link, or a drop the instance has not noticed yet (a crashed client, until ENet times out). So a
    player whose window has passed can start no online raid until that avatar is killed or its raid's clock ends; Q23
    keeps the body in the raid, and its open profile keeps the lock.
  - *Admission.* The director adds each `joined` player id to that instance's played set and never seats that id there
    again; the instance's own `played` refusal stays as defence in depth. `_on_peer_packet` keeps its order: the login
    check, `in_use`, then the held avatar's own rules (`_reattachable`, `_reattach`), which need no seat because the
    run, its open profile and its lock are already this instance's, and which work while the link is lost but not once
    the save gate is latched (L7); then `played`, `raid_over` and the reissued-id check. Only then, for a first join
    and **before** `profiles.open` (so a refused hello never resolves or saves a profile), an instance started by the
    director admits a hello only when its link is up and it holds an unexpired seat for that id (else `no_seat`); it
    consumes the seat, logs `NET: player <player_id> joined` (a dev id or a Steam id; both are server-side identifiers
    on the operator's own host, already used as profile file names), and reports `joined`. A `joined` the director did
    not grant (no seat of its own for that id in that instance) is an invariant breach that the design rules out (seat
    check before open, L5 expiry, L7 refused re-links); if one arrives anyway it is logged as `NET: ERROR ungranted
    join`, the director locks the id to that instance when the id is free, and otherwise sends `kick {player_id}`, on
    which the instance disconnects that peer (Q23: its avatar stays until its result) and the id's lock then names
    both instances and is freed only when the last of them has reported `released` or been forgotten (L7). This only
    detects and contains the breach: by then the second instance has already opened and saved the profile, so it is
    not a repair and no AC relies on it for X3. An instance also refuses `full` when its live runs are already
    `ROOM_CAP`. An unlinked `--server` admits exactly as today.
- **L5 Seats.** The director sends `seat {player_id, ttl}`; the instance stores it and acks `seated {player_id}`; only
  then does the director reply `assigned` to the client, so the client's hello can never arrive before the seat.
  - *Life.* `SEAT_TTL` = 30 s: enough for a connect (up to 10 s) and a slow Steam check (up to 12 s), because the seat
    is checked after the login. The instance counts it on its own monotonic clock from when it read the seat, and
    refuses a hello at or after its end. No rule here reads the wall clock.
  - *The director's hold.* It keeps the lock and the slot for `SEAT_HOLD` = `SEAT_TTL + 2 x LINK_TIMEOUT + 1 s` (37 s)
    from when it *sent* the seat, and a `joined` in that time counts as granted. The two extra timeouts cover an
    instance that stalls before reading the seat and again between the seat check and `joined`: each stall is under
    `LINK_TIMEOUT`, or the director has declared a link loss, and then L7 keeps all of that instance's locks, seats
    included.
  - *No ack within 2 s:* the director refuses the request `busy` and sends `unseat`, but keeps the slot and the lock
    (state *unseating*) until the instance acks `unseated {player_id}`, or reports `joined` (the lock becomes a run),
    or `SEAT_HOLD` ends, or L7 releases it.
  - *Refused seats.* An instance refuses a `seat` (`seat_refused {player_id}`) when it is finishing, retiring or has
    sent `finished`, or when its clock is below `--instance-min-left` plus the seat's `ttl`; the request goes back to
    `requested` and is placed again (another instance or a launch).
  - *Order in a director frame.* Drain every link socket first, then run timers (seat holds, link losses, windows),
    then take front-door requests. So after a stall of the director itself, a `joined` or `status` already in a buffer
    is seen before any lock is released or link declared lost.
- **L6 Instance link.** The director listens on `127.0.0.1` only (link port = director port + 1). The link secret is
  32 random bytes (`Crypto.generate_random_bytes`), hex-encoded, created once in `<director dir>/link_secret` and read
  from there on every later start, so it survives a director restart. At start the director calls
  `OS.set_environment("DERELICT_LINK_SECRET", ...)` before its first `OS.create_process` (which has no environment
  parameter; children inherit it). The secret is never on a command line, in a log line, in a registry entry or in any
  client-facing message. Messages are length-prefixed JSON over TCP (`StreamPeerTCP`/`TCPServer`), each at most 4 KB
  except the `hello`, which may be up to 64 KB (its `played[]` grows over a raid; 64 KB holds well over a thousand
  32-character ids), versioned by `DirectorLink.VERSION`. Instance to director: `hello {seq, id, secret, version,
  port, pool, ready, status fields, played[], live[], open[], held[{player_id, window_left}], seats[{player_id,
  ttl_left}]}` (the first message, within 5 s, or the link is closed; `open` is every id whose profile it holds open
  without a live run; `ready` and the status fields let a new director seat players in an adopted instance), `ready`,
  `status {seq, time_left, live, held, connected, waiting, accepting}` once a second and on every change, `seated
  {player_id}`, `seat_refused {player_id}`, `unseated {player_id}`, `joined {player_id}`, `held {player_id,
  window_left}`, `reattached {player_id}`, `settled {player_id}`, `released {player_id}`, `retire_refused`,
  `finished`. Director to instance: `welcome {seq}` (the answer to an accepted `hello`, echoing its `seq`; `hello` and
  `status` share one counter), `ping {seq}` in answer to every `status` (`seq`: the newest status it has read), `seat
  {player_id, ttl}`, `unseat {player_id}`, `kick {player_id}`, `retire`.
  - *Link loss, defined.* *While linked* (from `welcome` on) the instance declares the link lost on a TCP close or
    when its *orphan age* reaches `LINK_TIMEOUT` = 3 s. Before `welcome` it is not linked, and an attempt ends only on
    a TCP close or after 5 s without `welcome`; the 3 s rule does not apply, since after a long gap the age is already
    past it. The director declares it lost on a TCP close or when it *last heard* from the instance more than 3 s ago.
    **Last heard** has one meaning everywhere in this plan: the director's own monotonic time (`Time.get_ticks_msec`)
    when it read the newest accepted `hello` or `status`, so accepting a `hello` always renews it. The side that
    declares a loss closes its socket.
  - *Events around a re-link.* From the moment it has sent a `hello`, the instance sends every later event on that
    socket in order, without waiting for `welcome`; the director applies them after the `hello`. An event from before
    the `hello` needs no resend: the `hello` carries the state it led to.
  - *Orphan age*, on the instance's own monotonic clock (`Time.get_ticks_msec`) = now minus the time it **sent** the
    newest `hello` or `status` whose `seq` a `welcome` or `ping` has echoed; before the first echo it counts from the
    process start. So a `welcome` brings the age down to the time since that `hello` was sent, and the link holds
    however long the gap was. The director cannot have read a message before it was sent, so an instance's orphan age
    is never smaller than the time since the director last heard from it. Three things follow with no assumption about
    clocks agreeing: a wall-clock change on the host does nothing; pings, or a `welcome`, left in a socket buffer echo
    old numbers and cannot make a resumed instance look freshly linked; and the gate below always latches at least
    `END_MARGIN` before the director releases that instance's locks (L7).
  - *Save gate state* (L7): open while linked; **shut from the moment the instance declares a loss** and kept shut,
    whatever is read afterwards, until the instance reads a `welcome` that leaves its orphan age under `LINK_TIMEOUT`
    (a staler one is a failed attempt); latched shut for good once the orphan age reaches `ORPHAN_SEC`, linked or not.
    A connection closed before `welcome` is only a failed attempt, whatever the reason (the instance cannot tell a
    refusal from a director that died); after a real refusal the age limit has latched the gate already, or does
    before any lock is freed. A new instance starts with the gate shut.
  - An instance whose link is lost refuses every first join (`no_seat`; a reconnect still works, L4), keeps running
    its raid, and retries the link every 2 s; on reconnect it sends a fresh `hello`, and the director rebuilds that
    instance's locks (live, held, open and seat ids) and played set from it and answers `welcome`, unless it has
    dropped that instance (L7), in which case the hello is refused and closed. An id that the hello names but that the
    director has locked to another instance is handled as an ungranted join (L4).
- **L7 Link loss, director restart and crashes (X4).** No decision relies on `OS.is_process_running` for a process the
  director did not start, and the director never kills by a pid read from disk. It kills only its own children, in two
  cases: one that never became `ready` (L3), which never received a seat, and one that is hung (below).
  - *Own children.* An instance launched by this director run is reaped when `OS.is_process_running(pid)` turns false:
    its seats and locks are released and its exit code logged. A player whose run was unsettled is settled by the
    profile crash guard on the next login (a death), exactly as after a single-server crash today.
  - *Orphan end.* An instance whose orphan age (L6) reaches `ORPHAN_SEC` = 60 s prints
    `NET: director link lost for 60 s; ending without saving`, prints `NET: exiting with code 3` and quits with exit
    code 3. Its unsettled runs keep their raid-started mark on disk, so the crash guard settles each as a death on the
    next login.
  - *Save gate (hard guard).* In director mode every server `Profile` the instance opens carries a `save_gate` (a
    `Callable`, not serialized; `Profile.save()` returns false without writing when the gate says no, next to its
    existing `read_only` check). The gate follows L6's state: shut from a declared loss until `welcome`, and latched
    shut for good when the orphan age reaches `ORPHAN_SEC`; it also checks the orphan age itself on every call, so a
    stalled instance that resumes is refused by its very first save attempt even before its link code has run. A save
    refused while the gate is shut but not latched is **deferred, not dropped**: the profile is marked dirty, its
    peer's `profiles.close` and `released` are held back (the profile stays in the hello's `open[]`, so the director
    keeps its lock), and every dirty profile is saved right after `welcome`. A run that ends while the gate is shut is
    settled in memory as usual (an extracted avatar leaves the world), but its RESULT event and `settled` go out only
    once its profile is saved, so no player is ever told EXTRACTED for a result that did not save; if the gate latches
    instead, the client sees the lost connection, not a result. At the latch the instance also sets `read_only` on
    every cached profile and makes its `ProfileStore` refuse further `open` calls; dirty profiles are then never
    saved, and the crash guard settles those runs as deaths on the next login. So no save can happen after the
    director could have released a lock, whatever runs first in the frame (packets, the raid tick, a settle,
    `pay_smuggler`, a profile intent, a stash-full choice). Unlinked servers have no gate.
  - *Director side of a lost link.* A link that closes after the instance sent `finished` counts as the instance's
    exit (its locks are released at once; an own child is still reaped by pid). Any other loss: the director keeps
    that instance's locks until it re-links, until the process exits (own children), or until `ORPHAN_SEC +
    END_MARGIN` (`END_MARGIN` = 10 s) after it last heard from the instance (L6), by which time the instance's
    save gate has been latched for at least `END_MARGIN` (L6, orphan age). When the director releases an instance's
    locks this way it **drops** that instance: its registry entry is removed, its slot and port are freed, and any
    later re-link hello from it is refused and closed, so its own orphan end follows (and its save gate is already
    latched). An **own child** still running at that time is hung (it missed its own orphan end): the director kills
    it (`OS.kill`, safe because the pid is its own child's), and only the reap releases its locks, slot and port. So
    one hung process cannot hold a slot for good.
  - *Registry.* The director writes `<director dir>/instances.json` (the next instance id; per instance: id, port,
    pool, launch time, and the pid for the log only). It writes the entry **before** `OS.create_process` (so a
    director crash between the two cannot leave an unregistered child), updates it with the pid after, and rewrites
    the file on every re-link, reap, drop and adoption-window close. Each write goes to a `.tmp` file, is flushed and
    then renamed, as `Profile.save()` does, and a start with no main file but a readable `.tmp` uses that. A first
    start writes an empty registry **before** it creates `link_secret`, so a restart before any launch finds both and
    serves at once.
  - *Director restart.* A director that starts with a non-empty registry holds an adoption window of `ADOPT_SEC =
    ORPHAN_SEC + END_MARGIN` from its start and refuses every request `busy` until each registered instance has
    re-linked or the window has closed; only a reconnect (L4) to an instance that has already re-linked is answered
    during it, since that lock is known and the player's own 2 minutes are running. **It fails closed:** when the
    registry cannot be read, or is missing while `link_secret` exists, it logs `NET: registry unreadable; waiting <n>
    s` and holds the full window with no early end, because instances it does not know may still be running and
    saving. Only a first start (neither file) skips the window. A re-link `hello` with the right secret from a
    registered id with a matching port and pool restores that instance: its live, held, open and seat ids re-lock, its
    played ids refill its played set. A restored seat is held for `ttl_left + 2 x LINK_TIMEOUT + 1 s` from reading the
    hello, the same margin as `SEAT_HOLD` (L5). When the window closes, every registered instance that did not re-link
    is dropped and its port freed (it has ended itself by then). A link hello from an id that is not registered, or
    was dropped, is refused and closed; that instance then reaches its orphan end.
  - *Dead-empty and idle instances.* Handled through the instance itself (L12): with no live run, no open profile and
    no seat, once its clock is below `MIN_TIME_LEFT` it finishes and exits 0; an idle instance the director needs the
    slot of is asked to `retire`. The director never kills a `ready` instance that still answers.
- **L8 Late joiners (#81 line 2).** A late joiner joins the live world as is: nothing is reset or refilled for them.
  They spawn at `level.player_spawn` like everyone (D19). Players can fight each other (N15), so an ambush at the one
  entrance is possible; the owner accepted that until playtests show it, and HG2 watches for it. Stirred-up mobs
  follow L13.
- **L9 Client join path.** A new real launch flag `--online <host> [--port N]` (release builds too, like `--connect`)
  marks an online session (`NetLaunch.online`); it is distinct from the server mode `--director`. Its `mode` stays
  `OFFLINE`, so Boot routes to the title path as today. In an online session, docking at a derelict on the space map
  does not start an offline raid and does not call the local `Profile.begin_raid()`: it opens a "Finding a raid"
  screen that connects to the director, sends a join request (`DirectorProtocol` hello: protocol version, a login
  credential, the derelict id), and on `assigned [host, port]` (a new raid or a reconnect; the client cannot tell and
  need not) hands the client config to `NetRaid` through `NetLaunch.pending` (the #269 hand-off) and connects as
  today. Esc (pad B) on that screen closes the connection, which cancels the request (L3), and returns to the space
  map. A refusal shows `NetAuth.message_for(code)` on the existing `LoginFailed` screen, titled "Could not join a
  raid" for a director refusal that is not about the login (today's title is always "Login failed"); a failed connect
  to the instance shows "Could not connect to the server." as today (`_connection_failed`). The result screen's
  Continue returns to the title route, as today (no online overworld yet). The online session outlives that return:
  `NetLaunch.online` (host, port, the debug login and the client debug hooks) is a static set once from the flags at
  boot and is not cleared by `net_disabled` (which keeps meaning "do not auto-start a raid from the launch flags"), so
  after Continue, a refusal or a failed connect, the next dock asks the director again and never starts an offline
  raid or calls the local `begin_raid()`. With `--online`, a port not given explicitly is the director port 24590
  (`NetLaunch.parse` records whether `--port` was given, since its shared default is 24600); `--online` together with
  `--connect`, `--server` or `--director` is a parse error, handled by Boot's existing rule (`Boot.net_decision`,
  `boot.gd:27-30`, #197): with `--server` or `--director` present the mode is a server mode, so the process exits
  non-zero (a misconfigured server is loud); with `--connect` it starts single-player instead. `--net-dock` (L11) is
  handled by Boot before it touches the local profile (no `Profile.get_current()`, no `resolve_abandoned_raid()`), so
  headless test clients sharing `user://profile_headless.json` never write it. An online dock keeps
  `SpaceMap.persist()`: the ship, its fuel and its place are local overworld state, and skipping the save would hand
  the fuel back and move the ship when the player returns. It writes nothing else: no `begin_raid()` (so no scav kit
  or cooldown), no raid-started mark, and it leaves `ShipState.raid_from_space` and `raid_dock` unset (only the
  offline raid reads them).
  - *Stash-full step on a lost connection (#689).* When the server disconnects while the result screen's stash-full
    step is showing, the client closes that step, enables Continue and shows "Connection closed: what did not fit was
    left behind." (`RaidSummary.end_reconcile`, called from `_server_disconnected`). This also fixes the same trap on
    an unlinked server (§3). In an online session the step's heading also says "Choose within 3 minutes"
    (`RECONCILE_MAX_SEC`, L4).
  - *Reply.* The director's reply carries only host and port: never another player, an instance id, a seed or a count.
  - The debug "Join dev server"/F7 path is unchanged. Without `--online`, docking stays offline.
- **L10 Director login and reply host.** The director validates the credential with the same `NetAuth` rules and
  validator as the raid server (Steam ticket, or a dev login only in debug builds with `--allow-dev-login`), derives the
  player id the same way, and takes one request per connection (then disconnects; a connection silent for 5 s or
  sending a malformed or oversized request is refused `bad_hello`). The instance validates its own hello's credential
  again (L4), so a forged director reply cannot get anyone in. The client fetches a fresh Steam ticket
  (`SteamTicket.fetch()`) for each of the two connections rather than reusing one. The reply's host is `--public-host`
  when given, else the director's `--bind`; a director started with a wildcard bind (`0.0.0.0`, `::` or `*`) and no
  `--public-host` refuses to start with a message naming `--public-host`. The director's `--bind` (default
  `127.0.0.1`) is what every instance binds.
- **L11 Debug hooks** (read only when `OS.is_debug_build()`): director `--director-min-left <s>` (overrides
  `MIN_TIME_LEFT`), `--director-raid-duration <s>` (passed to every instance as `--net-raid-duration`),
  `--director-seat-ttl <s>`, `--director-orphan-sec <s>` (passed to every instance; overrides `ORPHAN_SEC`, and with
  it `ADOPT_SEC`), `--director-dir <path>` (the director's data directory, for tests) and `--director-host-lock-port
  <p>` (L1); the existing `--allow-dev-login` and `--net-mob-ignore-peers` are passed through to instances. Client
  `--net-dock <derelict id>` asks the director for that derelict at boot instead of flying (needs `--online`). No hook
  seats, moves or settles a player.
- **L12 Open instances (late joiners need a live raid).** Today a raid ends when its last current run ends (§3). In
  director mode (`--director-link`) an instance stays open instead: `Raid` gets a `keep_open` switch (off by default,
  so offline raids and unlinked servers are unchanged) under which `is_finished()` no longer stops the clock;
  `NetRaid` decides the end. A director-mode instance finishes (`NET: raid finished`, `finished` on the link, exit 0)
  only when it has no live run, no open profile and no unexpired seat, and either its clock is below
  `--instance-min-left` (the director's `MIN_TIME_LEFT`, so it could never be seated again) or the clock ran out. It
  never finishes while it holds an unexpired seat, so a seated joiner always finds the raid running: seating needs at
  least 512 s left and a seat lives 30 s. An empty instance with 480 s or more left therefore lives on, with its world
  as the last player left it, and takes the next joiner of its pool (design.md "Raid end and process exit" records
  this for director mode). On `retire`, an instance that is idle at that moment (no live run, no open profile, no
  seat) finishes through this same path (`finished`, `NET: raid finished`, exit 0) and refuses every later `seat`; one
  that is not idle (a seat or a join raced the retire) answers `retire_refused` and carries on. Retiring closes no
  profile early and kills nothing. A player on the stash-full step holds an open profile, so an instance whose clock
  has run out can stay up to `RECONCILE_MAX_SEC` longer for them. An unlinked `--server` keeps today's rule.
  `--instance-min-left` is a real flag read only with `--director-link`.
- **L13 Stay on edge (D17).** Online raids only: `Mob.stir_enabled` is off by default and `NetRaid._on_mobs_child`
  turns it on for every mob as it enters the server's Mobs node (the captain's vent crawlers and the surge's too).
  Offline raids never turn it on, so single-player is unchanged (X5).
  - *Trigger.* `Mob.stir()` marks a living mob on edge **for the rest of the raid** when it hears a gunshot (kinds
    that hear gunfire), a door a player used, a grenade or the captain; takes any damage; or gets into a fight.
    Footsteps and melee noise never count.
  - *Where it is called:* at the loud-sound call sites, never inside any `hear` (footsteps reach `hear` too):
    `Mob._on_candidate_shot`; `Door.toggle` and `Door.break_open` when `by` is not a `Mob` (§5); `Grenade.explode`;
    the captain's call to its vent crawlers (`captain.gd:352`). For damage, `Mob.take_damage` (every override but the
    stalker's calls `super`). For a fight, `Mob._enter_fight` (every override but the vent moth's calls `super`) and,
    for the vent moth, the start of its swoop (`vent_moth.gd:221`), whatever woke it. The stalker overrides `stir()`
    to do nothing (§5).
  - *Effect.* `STIR_NOTICE_MULT` 1.25 on the notice range of every kind that spots by sight, applied where the range
    is read (`_notice_px`, `_notice_px_for`), so it multiplies with the flashlight rule and never edits the exported
    `notice_range`. `STIR_PATROL_MULT` 1.5 on patrol speed for the gunner and the crawler (swarms included) only,
    applied in `_patrol` through a per-kind method that returns 1.0 for brute, captain, scavenger, spitter, stalker
    and vent moth. A mob on edge still calms from ALERT to PATROL after `HEARD_TIME`; it is quicker to notice, not
    permanently alert.
  - Nothing is sent to clients: positions already show it. Both numbers are constants, easy to tune after HG2.
- **Deployment rule** (design.md "Networking"): never run an unlinked `--server` (the dev server or the F7 target) on a
  host that runs a director, because both use `user://server_profiles` and the unlinked server is outside the
  director's lock. Two directors on one host are prevented by the host lock (L1).
- Records with no new decision, written by the child that builds them: Q20/Q36 (cap 8, late joiners fill slots), Q21
  (no matchmaking), Q16 (own servers; one host now).

## 5. Owner answers

The nine questions of rev 5 are settled except one. "Settled" ids are the hive's decision records.

| Rev 5 | Question | Answer | Built in |
|---|---|---|---|
| H1 | Where the shared space map lives | One online epic with raids and the map, "everything" (#762, D15) | §1, X6, C6 |
| H2 | Players per raid | Up to 8, filling the busiest raid first (#763, D16) | L3, C1 |
| H3 | Stirred-up mobs | Yes: enemies stay on edge once set off, online raids only (#764, D17) | L13, C4 |
| H4 | Where a late joiner appears | The same entrance as everyone; a second one only if playtests show ambushing (#765, D19) | L8, C4 |
| H5 | One server or a fleet | One server to start with, US East (#766, D20) | L1, F1 (§11) |
| H6 | Raid pools | One pool of raids per derelict (#767, decided by the hive; it matches the owner's "what physical raid location the player goes to", D21) | L2 |
| H7 | What a player gets when the server is full | **Open (#768).** Default built: the "busy, try again" message | L3 |
| H8 | How players are placed | A director process places them (#769, decided by the hive) | L1, L6, L9 |
| H9 | Epic order | Plan online raids now (#770, D18) | this plan |

**If #768 is answered differently.** "Allow more than 4 raids" changes only the `--max-instances` default (and F1's
memory size): no redesign. "Add a waiting line" changes L3's refusal at the limit, the request deadline and the
"Finding a raid" screen: if it comes before C1 is dispatched, L3, C1 and C3 are revised and red-teamed again; if
later, it is a new ticket after C3. C1 keeps the refusal in one place (`InstanceDirector._refuse_full`) so either
answer has one point of change. Nothing else in this plan waits on #768.

**Details this plan adds to the owner's answers** (HG1's approval covers them; each is one line to change):
- A door opened or broken by a *mob* does not put other mobs on edge, only a door used by a player: patrolling mobs open
  doors all raid long, so otherwise mobs near doors would be on edge before anyone arrived (L13).
- The stalker is outside the stay-on-edge rule: it hunts by sound, never spots by sight and never calms down (L13).
- A player whose connection drops goes back to their raid by docking at the same derelict within 2 minutes. After that
  they cannot start another online raid until their abandoned body is killed or that raid's clock ends, up to 30
  minutes (Q23, L4).
- A player whose stash is full after an extract has 3 minutes to choose what to keep; then what is left is lost, as
  when they quit on that screen today (L4). Without a limit, one idle player could hold a raid slot on the server for
  good.
- If the director process is down for a full minute, every running raid ends and everyone in it loses what they
  carried, as if they had died (L7). A shorter outage costs nothing. F1 sets the server up to restart it at once. The
  one difference from a normal death: the pouch goes back to how it was at the last save, so an item put in it during
  that raid is lost too.
- Any server crash, or that one-minute rule, can leave an item in two places: a player hands a pouch item to someone
  who extracts with it, then the server dies before the first player is saved. A single server can do this today. It
  is not fixed here; F2 is the ticket for it (R3).
- A raid takes new players until 8 minutes and 32 seconds are left, not 8:00 exactly: the extra 32 s is the time a
  player may take to connect, so nobody enters with under 8 minutes (L3).

## 5b. Child work packages, order and dependencies

Every child is `high`, `Part of #81`, updates `docs/design.md` in the same PR, and runs the DoD in §8. C2, C3 and C4
all edit `scripts/net/net_raid.gd`, so they run strictly one at a time (as #36's network slices did). C1 touches no
networking file.

| Child | Files it edits or adds | Shares a file with |
|---|---|---|
| C1 | `scripts/meta/raid_instances.gd` and `tests/test_raid_instances.gd` (8 players, busiest first), new `scripts/net/director/{instance_director,instance_launcher,local_process_launcher,director_registry}.gd`, new `tests/test_director.gd`, `docs/design.md` | none |
| C2 | new `scripts/net/director/director_link.gd`, `scripts/net/net_raid.gd` (admission, link, reports incl. `held` / `reattached`, settled-peer drop with the stash-full wait, kick, open-instance end rule, orphan end), `scripts/raid/raid.gd` (`keep_open` switch only, L12), `scripts/meta/profile.gd` (`save_gate` only; no save-format change), `scripts/net/profile_store.gd` (refuse `open` after the orphan end), `scripts/net/net_launch.gd` (`--director-link`, `--instance-id`, `--instance-pool`, `--instance-min-left`, `--director-orphan-sec`), `scripts/net/net_auth.gd` (codes), `scripts/net/director/instance_director.gd` (connected to the real link) and `local_process_launcher.gd` (link flags, log file, secret), new `tests/test_director_link.gd`, `docs/design.md` | C1 (launcher), C3 (`net_raid.gd`, `net_launch.gd`, `net_auth.gd`), C4 (`net_raid.gd`) |
| C3 | new `scripts/net/director/{director_server,director_protocol,director_client}.gd`, `scripts/net/director/instance_director.gd` (front door, L11 overrides) and `local_process_launcher.gd` (passing `--allow-dev-login`, `--net-mob-ignore-peers`, `--net-raid-duration` and `--director-orphan-sec` to instances), new `scenes/finding_raid.tscn` + `scripts/net/finding_raid.gd`, `scripts/net/net_launch.gd` (`--director` server mode, `--online` client mode, L11 hooks incl. `--net-dock`), `scripts/meta/boot.gd` (director mode route), `scripts/overworld/space_map.gd` (online dock), `scripts/net/net_auth.gd` (messages: `busy`, `in_raid`, `try_again`, `unknown_derelict`), `scripts/net/net_raid.gd` (pending hand-off; the online session kept through `net_disabled`; `_server_disconnected`), `scripts/raid/raid_summary.gd` (`end_reconcile` and the online heading in `sync_reconcile`), `scripts/meta/login_failed.gd` (title only, L9), new `tests/test_director_join.gd`, `docs/design.md` | C2, C4 |
| C4 | `scripts/mob/mob.gd` (L13), `scripts/mob/{vent_moth,stalker,captain,brute,scavenger,spitter}.gd` (L13's per-kind lines only), `scripts/door.gd` and `scripts/weapons/grenade.gd` (`stir()` beside their `hear` calls), `scripts/raid/raid_run.gd` and `scripts/raid/raid.gd` (`add_run` only: the late joiner's elapsed time), `scripts/net/net_raid.gd` (turn L13 on in `_on_mobs_child`), new `tests/test_net_late_join.gd`, `tests/test_mob_stirred.gd`, `docs/design.md` | C2 (also `raid.gd`), C3 |
| C5 | new `tests/test_net_instances_processes.gd`, new `tests/test_net_director_restart_processes.gd`, `test-results/`, `docs/design.md` (epic exit for C1-C5) | none (runs last) |
| C6 | child epic "Shared space map" (D15): no plan here; its own `/atlas-plan` after C5 | not known yet |

Order: `C1 → C2 → C3 → C4 → C5`, never two at once; C6 follows C5 as its own epic. F1 (the rented server) also follows
C5 and is outside #81 (§11).

### C1 Instance director core (offline logic)
- **Scope:** L1-L5 and L7 as pure logic with injected time and launcher: the instance table, pools, played sets, the
  allocation rule (`RaidInstances` updated to D16), reconnect answers, seats with TTL and the `seated` ack, session
  locks from seat to `released`, launching and reaping through `InstanceLauncher`, starting instances and
  reservations, the ready timeout, retiring idle instances, link-loss lock holding and dropping, the registry (write
  before launch, persistent ids), the adoption window, and ungranted joins (`kick`). `LocalProcessLauncher` (real
  `OS.create_process`, port allocation from the range, `OS.is_process_running` and `OS.get_process_exit_code` on its
  own children only, `OS.kill` only on its own children). No network I/O yet: link and front door messages arrive as
  method calls.
- **AC (`tests/test_director.gd`, fake launcher and clock unless stated):**
  - C1.1 Allocation: a request with no instance launches one and seats the player after `ready` and `seated`; a second
    request for the same pool joins it; an instance at `live + seats` = 8 is skipped; an instance at `connected + held
    + max(waiting, seats)` = 8 is skipped (6 live and connected, 1 settled still connected, 1 held in its window); one
    with four seats whose players are all still `waiting` takes a fifth request; an instance under 480 s left is
    skipped and a new one launched; fill-first, then most-time-left, then oldest holds over three instances; pools
    never mix; `unknown_derelict`; an instance with 511 s left is skipped and one with 512 s is seated; a starting
    instance counts as `ASSUMED_RAID_SEC` and, after `ready`, by its reported clock; a `seat_refused` frees the lock
    and places the request elsewhere.
  - C1.1b Concurrent requests: five requests for one empty pool, all arriving before `ready`, cause exactly one
    launch; each holds a reservation; on `ready` each gets `seat`, and on each `seated` its `assigned`; a ninth
    concurrent request (after eight reservations) causes a second launch. With no `ready` within 20 s every waiting
    request gets `busy`, the fake launcher records one kill of that own child, and its slot frees on reap. A child
    that exits before `ready` has its requests placed again at once; after two such exits they get `busy`.
  - C1.1f One request per player: two requests by one id, on two connections, for the same derelict and for two
    different ones, while the first waits on (a) a launch, (b) a retire, (c) a re-placement after `seat_refused`: the
    second is refused `try_again` each time, and the fake link records exactly one `seat` for that id in the whole
    test. A refusal, the deadline and a cancel each free the id at once when no seat was sent.
  - C1.1c Capacity and retire: at `max_instances` with every instance holding a live run, `busy`; at `max_instances`
    with one idle instance, a request that no instance can take sends `retire` to the idle instance with the least
    time left, waits, and launches after its `finished` and link close; a `retire_refused` moves to the next idle
    instance or gives `busy`. A second request for the same pool while that retire is pending waits with the first:
    one retire, one launch, both in the same instance.
  - C1.1d Startup and request lifetime: a director whose raid length is below
    `MIN_TIME_LEFT + SEAT_TTL + STATUS_SLACK + READY_TIMEOUT` refuses to start; a second director object cannot take
    the host lock while the first holds it; a request still unanswered at `REQUEST_DEADLINE` gets `busy`; a request
    whose client disconnects while it holds a reservation releases it, and one whose seat was already sent is unseated
    (its lock held under L5's rules).
  - C1.1e Pure rule: `RaidInstances.CAPACITY` is 8; `pick` returns the busiest joinable instance, then the one with
    most time left, then the oldest; its other checks (8:00 exactly joins, 7:59 does not, -1 for none) still hold.
  - C1.2 Repeat raider: a player id that `joined` instance 1 and was `released` there asks again for the same
    pool: it is seated in another instance (a new launch when needed), never instance 1, even when instance 1 is the
    most occupied. At `max_instances` where every instance is idle and in that id's played set (a solo raider who died
    quickly four times), the request retires one and gets a new instance, never `busy` and never a seat in a played
    instance.
  - C1.2b Reconnect: an id whose lock is a held run asks for the same derelict with window left: `assigned` with that
    instance's address, no seat sent, no new instance, even when the instance is under 512 s, at 8 live, or not
    accepting; for another derelict, after the window, while the link is lost, or before any `held` arrived: `in_raid`;
    after `reattached` the run is live again and a second request gets `in_raid`.
  - C1.3 Locks: a locked id gets `try_again` while it holds a seat, `in_raid` during a live run, and `try_again` after
    `settled` until `released`; `released` frees it; an expired seat frees its slot and lock; a missing `seated` ack
    within 2 s gives the client `busy` but keeps the slot and lock (unseating) until `unseated`, `joined` (the lock
    becomes a run) or the end of `SEAT_HOLD`; an unused seat's lock is held for `SEAT_HOLD` (37 s) from sending and a
    `joined` arriving at 36 s still counts as granted; a `joined` already buffered when the clock jumps past
    `SEAT_HOLD` (a stalled director) is read first and keeps the lock, and no link with a buffered `status` is
    declared lost in that frame; a reaped own child frees every seat and lock it held; a link close after `finished`
    frees the instance's locks at once.
  - C1.3b Ungranted join: a `joined` for an id with no seat of this director in that instance locks the id there when
    it is free, and sends `kick` when the id is locked to another instance; the id then stays locked until both have
    sent `released`, or one has and the other was dropped or reaped.
  - C1.4 Link loss and restart: after a link loss the instance's locks hold until it re-links (restored from its
    hello's live, held, open and seat ids) or `ORPHAN_SEC + END_MARGIN` passes after the director last heard from it
    (L6: `hello` or `status`); a loss is declared on a close or 3 s after last heard; a `hello` accepted 55 s after
    the last `status`, with no `status` after it, is not a loss at once, and its locks hold until 70 s after that
    `hello`, not after the old `status`; once released, the instance is dropped (slot and port freed, registry entry
    removed) and its later re-link hello is refused; a director built on a registry naming two instances refuses every
    request `busy` until both re-linked or `ADOPT_SEC` passed; a re-link restores live, held, open and seat ids as
    locks (a restored seat for its `ttl_left` plus L5's margin: a `joined` after `ttl_left` but inside the margin
    counts as granted and the id was never free; a held run for its `window_left`) and played ids as the played set,
    so a player holding a seat or an open profile from before the restart gets `try_again`, and one with a live run
    `in_raid`; an instance not re-linked by then is dropped and its port freed; a link hello from an unregistered or
    dropped id is refused; the fake launcher records that no `kill` and no `is_process_running` was ever called for a
    registry entry; the registry entry exists before the fake launcher's `launch` is called; instance ids continue
    after a restart. An own child still running at `ORPHAN_SEC + END_MARGIN` is killed once, and its locks and slot
    free only on its reap.
  - C1.4b Registry safety: a truncated registry, and a missing one beside an existing `link_secret`, both hold the
    full `ADOPT_SEC` (every request `busy`) and never reuse an instance id found in `logs/`; a leftover `.tmp` with no
    main file is read; a first start, and a restart before any launch, serve at once; during a window a reconnect to a
    re-linked instance is answered.
  - C1.5 Open instances: an instance whose last run was `released` but which reports 480 s or more left and
    `accepting` stays eligible and takes the next request of its pool; one that reported `finished` is never seated
    again.
  - C1.6 (real processes) `LocalProcessLauncher` starts a real child (a headless Godot with `--quit-after 600`),
    reports it running, then exited with its exit code, and kills a second child it started.
  - C1.7 Full server (#768 default): at `max_instances` with no idle instance the refusal is `busy` and comes from
    `_refuse_full` alone.
- **Exclusions:** no change to `net_raid.gd`, `net_server.gd`, `net_client.gd`; no protocol change.

### C2 Instance link and director-mode admission (needs C1)
- **Scope:** L4 (incl. `held` / `reattached` and the stash-full wait), L5 (instance side), L6, and L7's instance side.
  `DirectorLink` on both ends (director: `TCPServer` on 127.0.0.1; instance: `StreamPeerTCP` client with retry), the
  link secret file and `OS.set_environment`, the message set and size limit. In `NetRaid` with a link: the seat store
  and `seated` ack, the seat check after login (`no_seat`), the `full` check, `joined`/`settled`/`released`/`finished`
  reports, `status` once a second and on change, the settled-peer drop after `RESULT_GRACE_SEC`, `unseated`, `kick`,
  the open-instance end rule with `Raid.keep_open` (L12), `retire`/`retire_refused`, `seat_refused`, `ping` and
  link-loss detection, the orphan end with the save gate (`Profile.save_gate`, deferred dirty saves, `ProfileStore`
  refusal), `welcome`, `status {seq}` / `ping {seq}` and orphan age, and the L1 instance log lines. Without a link,
  admission, settled peers, saves and the raid end are unchanged. `LocalProcessLauncher` passes the link flags and
  `--log-file`. New reject codes `no_seat`, `full` in `NetAuth.MESSAGES`.
- **AC (`tests/test_director_link.gd`, in process with the net harness and a real `InstanceDirector` over real TCP):**
  - C2.1 A seated player's hello is admitted; the director receives `seated`, `joined`, then `settled` after the run
    extracts, then `released` within `RESULT_GRACE_SEC` + 1 s once the instance drops the still-connected peer;
    between `settled` and `released` a director request for that id gets `try_again`; after `released` the instance's
    `ProfileStore` no longer holds the id and a profile intent from that client changes nothing on disk. After a
    mid-raid disconnect the run ends KIA at the clock (Q23), then `settled` and `released`.
  - C2.1b Stash-full step (X7): a player extracts with more than the stash holds: past `RESULT_GRACE_SEC` it is still
    connected and `released` is not sent; a keep and a discard intent apply and save; after leave-the-rest it is
    dropped within `RESULT_GRACE_SEC` + 1 s and `released` follows. A player who does nothing is dropped at
    `RECONCILE_MAX_SEC` (shortened by a test field) and its next profile open leaves the overflow behind. An instance
    whose clock runs out meanwhile does not finish until `released`.
  - C2.1c Reconnect (X7): a seated player drops mid-raid: the director gets `held` with a `window_left` of about 120 s;
    the same login returns with no seat and gets the same avatar (`reattached`); it also works during a link loss, and
    is refused once the save gate is latched; while it is held, L3's `held` keeps its connection slot, so a full
    instance still lets it in. After the window the hello is refused `played` and the run still counts as live.
    `test_net_reconnect.gd` passes unchanged.
  - C2.2 A hello with no seat, with another player's seat, or after the seat expired is refused `no_seat` and spawns
    nothing.
  - C2.2b Slow logins: four seated players are connected and still in a slow stub Steam check; a fifth request for
    that derelict is seated in the same instance, and all five join.
  - C2.3 Live runs at 8 refuse `full` even with a seat.
  - C2.4 A link hello with a wrong secret or version, an oversized or malformed message, and a client-side forged link
    message are refused and change nothing.
  - C2.5 Link down: the instance refuses new hellos and keeps its raid running; on reconnect its hello carries its
    played, live, held, open and seat ids and the director's locks and played set match the instance's. With the
    director's `welcome` held back, a live player who drops after the `hello` still arrives as `held` and can go back
    in, and an open profile closed after the `hello` still frees its lock through `released`.
  - C2.5b Open instance: A is the only run; B is seated; A extracts and is released while B's seat is unexpired: the
    instance does not finish, its clock keeps running, and B's hello is admitted with the remaining clock. With no run,
    no open profile and no seat, the instance stays open while its clock is at least `--instance-min-left`, takes a
    newly seated C, and finishes (`finished`, `NET: raid finished`) once it is empty again below
    `--instance-min-left`. An unlinked `--server` still finishes when its last run ends (`test_net_raid_rules.gd`
    unchanged).
  - C2.5c Seats on the instance: a hello at or after the end of the seat's `ttl` is refused `no_seat`; `unseat`
    removes the seat and acks `unseated`; a hello after `unseat` is refused `no_seat`; a refused hello never calls
    `profiles.open` (the player's profile file is unchanged); a `seat` arriving after `finished` or during a retire,
    or one that would expire below `--instance-min-left`, gets `seat_refused`.
  - C2.5d Retire: an idle instance answers `retire` with `finished`, `NET: raid finished` and (as a real process,
    `NetRaid.standalone`) exit 0; an
    instance holding a seat or a live run answers `retire_refused` and keeps running.
  - C2.5e Heartbeat: with the director's pings stopped but its socket left open (a stalled director), the instance
    declares the link lost after 3 s, closes its socket and starts retrying; with the instance's status stopped, the
    director declares the loss after 3 s and closes its socket.
  - C2.5f Deferred save: during a declared loss a run extracts; its save is refused, the profile stays open, and the
    client gets no RESULT and the director no `settled` or `released`; after the re-link's `welcome` the profile is
    saved, then RESULT, `settled`, the close and `released` follow in that order. When the gate latches instead, no
    RESULT is ever sent.
  - C2.6 Director restart (real TCP): the director object is freed, a new one starts on the same `--director-dir`
    (same registry and secret file) and port; the instance re-links within 2 s; the director's locks and played set
    match the instance's; a request for a live player id gets `in_raid`, and a new player's request is seated in the
    adopted instance (its `ready` and clock came with the hello).
  - C2.6b Dropped instance: with short orphan and margin times, a director that released an instance's locks refuses
    its later re-link hello, and that instance reaches its orphan end.
  - C2.7 Orphan end and save gate: with the orphan time set to 3 s and no director, the instance prints the orphan
    line and stops (in the harness: emits its end signal; as a real process: exit code 3); the player's profile file
    is unchanged from before the link loss and still carries the raid-started mark. After the orphan decision the test
    drives each save path: it resolves a run (extract), calls `pay_smuggler`, and sends a profile intent; every
    `Profile.save()` returns false and the file's bytes and modification time are unchanged; a new `ProfileStore.open`
    returns null. Simulated stall: the send time of the newest echoed `status` is set 70 s in the past and a settle is
    triggered in the same frame before the orphan check runs: the save is refused by the gate. Buffered pings: the
    director's pings are written to the socket, then the director stops; the instance stalls (its loop is held) past
    `ORPHAN_SEC`, then reads the buffered pings: its orphan age stays at least `ORPHAN_SEC` (they echo old status
    numbers), the gate stays latched, and a settle in that frame does not save.
  - C2.7c Re-link after a gap: a re-link 10 s after the loss stays linked for at least 10 s more, and so does a first
    link made more than 3 s after the process start; a `welcome` left in the buffer while the instance stalls past
    `ORPHAN_SEC` leaves the gate latched, and a settle in that frame does not save.
  - C2.7b Clock changes: with the wall clock the code reads moved 1 hour forward and 1 hour back (a test hook on any
    helper that reads it; the link and seat code must read none), no link is lost, no gate shuts, no seat changes. For
    200 random schedules of stalls on either side, the gate is latched before the director releases that instance's
    locks.
  - C2.8 The secret never appears in any log line, registry file, command line passed to `OS.create_process`, or outbox
    payload.
  - C2.9 `tests/test_net.gd`, `test_net_reconnect.gd`, `test_net_raid_rules.gd`, `test_net_auth.gd`,
    `test_net_profile.gd` pass unchanged (unlinked admission and settled peers).
- **Exclusions:** no client-facing director port; no client change beyond reject messages.

### C3 Director front door and the client join path (needs C2)
- **Scope:** L9, L10, L11. `--director` server mode (`DirectorServer`: ENet listener, one request per connection,
  login validation, allocation through `InstanceDirector`, the `assigned`/refusal reply, the reply-host rule) and the
  `--online <host>` client mode (online session; `DirectorClient`; "Finding a raid" screen; `--net-dock`; the
  `NetLaunch.pending` hand-off to `NetRaid`); the space map's online dock (no offline `begin_raid()`); `Boot` routes for
  both modes.
- **AC (`tests/test_director_join.gd`, in process: a director whose `LocalProcessLauncher` is replaced by an in-process
  launcher that starts harness server branches with real links):**
  - C3.1 Two clients ask for `derelict_a`: both are assigned the same instance and join it; a client asking for
    `derelict_b` gets a different instance.
  - C3.2 Forged requests are refused and launch nothing: an unknown derelict, a request naming a host, port, seed or
    instance, a second request on one connection, an oversized or malformed request, a dev login without
    `--allow-dev-login`, a release-build dev login.
  - C3.3 The reply carries only host and port (shape-checked by the client; a malformed reply fails to the title route
    with a message).
  - C3.4 A player already in a run and still connected asking again gets `in_raid`.
  - C3.4b Reconnect end to end (X7): A drops mid-raid, docks at the same derelict within the window and gets its own
    avatar back (same entity id, hp and bag); docking at the other derelict instead gets `in_raid` and its avatar is
    untouched.
  - C3.4c Lost connection on the stash-full step: with the step showing, a server disconnect closes it, enables
    Continue and shows the notice; Continue returns to the title route. In an online session the heading names the
    3-minute limit. Without the step the result screen stays as today.
  - C3.5 Repeat raider end to end: A extracts from instance 1 and presses Continue; A asks again for `derelict_a`
    and is assigned a different instance while instance 1 still has room and time.
  - C3.5b Online session survives: after Continue, after a `busy` refusal and after a failed connect to an assigned
    instance, the next dock on the space map asks the director again (a second request reaches it, with the same
    login) and neither starts an offline raid nor calls the local `begin_raid()`.
  - C3.6 Docking at a derelict with no `--online` starts the offline raid exactly as before (`test_overworld.gd`,
    `test_overworld2.gd`, `test_net_launch_path.gd` pass unchanged); with `--online` a dock changes only the `ship`
    field of the local profile file (fixture: a profile whose first-flight prompts are finished, since a dock also
    marks those).
  - C3.7 Reply host: with `--bind 127.0.0.1` the reply host is `127.0.0.1`; with `--public-host 203.0.113.5` it is
    that address and the instance is launched with the director's `--bind`; `--bind 0.0.0.0` without `--public-host`
    refuses to start with a message naming `--public-host`.
  - C3.8 A release build parses `--online` and `--director` (real paths) and ignores every L11 hook, `--net-dock`
    included.
  - C3.9 Launch flags: `--online h` without `--port` uses 24590 and with `--port 30000` uses 30000; a bare
    `--director` resolves to `127.0.0.1:24590` (the parsed config; the test binds no fixed port); `--online` with
    `--connect` is a parse error that starts single-player, and `--online` with `--server` or `--director` is a parse
    error that exits non-zero (`Boot.net_decision`); `--online --net-dock derelict_a` reaches the director without
    `Profile.get_current()` being called (the local profile file is neither created nor changed); an online dock from
    the space map saves the ship (after the return the ship is beside the derelict with the fuel it had) and changes
    no other field: no scav kit, no `scav_ready_at`, no `raid_in_progress`.
  - C3.11 Instance arguments: a director started with each L11 hook launches children whose argument list carries
    `--allow-dev-login`, `--net-mob-ignore-peers`, `--net-raid-duration <s>` and `--director-orphan-sec <s>`; without
    them, or in a release build, none is passed.
  - C3.10 A client that disconnects from the front door while its request waits leaves no reservation, seat or lock
    behind beyond L5's hold, and its next dock is not refused once that hold has passed (`try_again` until then).
- **Exclusions:** no online overworld, hub or stash; no change to the raid protocol beyond C2's codes.

### C4 Late joiners: picked-over world and stirred-up mobs (needs C3)
- **Scope:** L8 and L13: the stay-on-edge rule, turned on by `NetRaid` for server mobs, and the late-join proof.
- **AC:**
  - C4.1 (`tests/test_net_late_join.gd`, in process) The fixture places a crate, a mob and a door in view of
    `level.player_spawn`. A loots the crate, kills the mob and opens the door; B joins 30 s later: B's first snapshots
    and `CONTENTS` show the crate without A's items, the mob as a body, the door open, and B's clock equals the
    server's within one tick of rounding.
  - C4.2 B's join changes no container, body, door or mob state.
  - C4.3 On edge when B arrives: a scavenger that heard A's shots is still marked when B joins 30 s later, back in
    PATROL after `HEARD_TIME`, and notices B at 1.25x its normal range and not beyond. Also marked: a gunner A hurt; a
    mob near a door A opened; a mob near a grenade; a crawler that entered FIGHT, and its packmates that joined it; a
    vent moth that swooped; a vent crawler the captain called. Not marked: a gunner that heard only footsteps, or only
    melee noise; a mob near a door another mob opened or broke; a mob that heard nothing; the stalker after a hit.
  - C4.4 (`tests/test_mob_stirred.gd`) Offline: a mob that hears a shot calms down after `HEARD_TIME` exactly as today
    and is never marked. With the rule on, the mark holds for the rest of the raid; a marked gunner and crawler patrol
    at 1.5x, a marked brute, captain, scavenger and spitter at 1.0x; the notice bonus multiplies with the flashlight
    rule.
  - C4.5 No N7a leak to B at the join of anything out of B's sight: the fixture also places a crate and a mob out of
    view of the spawn, and the outbox check (as in `test_net_interest.gd`) finds neither in B's first snapshots.
  - C4.6 A late joiner's result counts from its join: only `Raid.add_run` (the server's path) stores the clock at the
    join, and `RaidStats.elapsed` is that minus the clock at the run's end; a run without it keeps today's
    `raid_duration - time_left` (`raid_run.gd:107`). It must not be stored in `RaidRun.setup`: offline that runs
    before the generated map raises the clock from 1200 to 1800 s (`Raid._build_extracts`); B's elapsed after a 30 s
    late join and a 20 s run is 20 s within a tick; offline, on a generated map (with the captain's lair), a run ended
    after 5 s reports 5 s.

### C5 Process tests and epic exit for C1-C5 (needs C4)
- **Scope:** the process-level proofs and design.md "Raids on planets" and "Multiplayer and PvP" for what is built.
- **AC:**
  - C5.1 `tests/test_net_instances_processes.gd` starts a real debug director (`--director --bind 127.0.0.1
    --allow-dev-login --net-mob-ignore-peers --max-instances 2 --director-raid-duration 90 --director-min-left 30
    --director-seat-ttl 5 --director-dir user://test_director_<rand> --port <random> --instance-ports <random 8-port
    block> --director-host-lock-port <random>`): seat threshold 30 + 5 + 2 = 37 s, startup check 37 + 20 = 57 s ≤ 90
    s, so the director starts and a fresh instance (90 s) takes seats until it is under 37 s left), then headless
    clients with `--online 127.0.0.1 --port <p> --dev-login <name> --net-dock derelict_a`. A joins (instance 1
    launched); B joins 5 s later (same instance: the instance log has `NET: player dev_t_a joined` and `NET: player
    dev_t_b joined`) and quits by `--net-quit-after`; once the instance log shows it left mid-raid, a second client
    with B's login comes back (director log `NET: returned dev_t_b to instance 1`, instance log `reattached`) and
    quits the same way; once instance 1 is under 37 s left (about 53 s after its launch), C joins (instance 2
    launched). Peak: five Godot children (director, two instances, A, C). Expected: the director log has `NET:
    assigned dev_t_a to instance 1`, `NET: assigned dev_t_b to instance 1` and `NET: assigned dev_t_c to instance 2`,
    two `launched` lines and two `exited code 0` lines; each instance log (from `<director dir>/logs/`) shows `NET:
    raid finished`; no child log has `SCRIPT ERROR` or `Parse Error`. Watchdog 200 s (instance 2 ends about 145 s in).
  - C5.2 `tests/test_net_director_restart_processes.gd` (the restart at process level): before any process starts, the
    test writes A's server profile (`server_profiles/dev_t_a.json` under the test's private `HOME`) with a known
    non-empty loadout made only of item ids that are not in the N15 loaner kit; a director with
    `--net-mob-ignore-peers`, `--director-orphan-sec 10` and a random port, instance-port block and host-lock port;
    client A joins instance 1; the test kills the director and starts a second one on the same `--director-dir`, port
    and host-lock port; the instance log shows `NET: director link re-linked`, the second director's log shows `NET:
    instance 1 re-linked`, and a second client process with A's dev login is refused (`NET: refused dev_t_a in_raid`);
    the test kills the second director and waits: instance 1 logs the orphan line and `NET: exiting with code 3`
    (instance 1 is not the test's child, so `OS.is_process_running` cannot see it; the test instead proves it gone by
    binding a UDP socket on its game port); a third director starts, its adoption window closes after 20 s, and A's
    login then gets `NET: assigned dev_t_a to instance 2` (ids continue after restarts); A's profile file then holds
    none of the seeded item ids in its loadout (the abandoned raid resolved as a death; the kit armed afterwards
    cannot be mistaken for them). Peak: four Godot children. Watchdog 120 s.
  - Both tests: a private `HOME` for every process, as `test_net_full_raid_processes.gd` does (#512), so profiles, the
    director directory and the logs never touch the developer's `user://` and are removed with it; random ports
    20000-45000 with one retry; instance pids read from the director log; every director, instance and client pid
    killed on every exit path. An instance whose director was killed is not the test's child: the test kills it by pid
    (works on macOS; unverified on Windows) and proves it gone by binding its game port, and C5's first run also
    confirms with `ps` (or `tasklist`) that no Godot process with `--instance-id` is left. The second director binding
    the first one's ports is the proof on that system that instances did not inherit its sockets (R9).
  - C5.3 Human playtest HG2 (§8) passes.
  - C5.4 Single-player and #36 suites unchanged.

## 6. Declared scope and exclusions (epic level)

In scope across C1-C5: new `scripts/net/director/*`, `scripts/net/finding_raid.gd`, `scenes/finding_raid.tscn`,
`scripts/net/net_raid.gd` (admission, link, reports, settled-peer drop in director mode, orphan end, hand-off,
`_server_disconnected`, L13's switch), `scripts/meta/raid_instances.gd`, `scripts/raid/raid_summary.gd`
(`end_reconcile` and the online heading), `scripts/meta/login_failed.gd` (title), `scripts/raid/raid.gd` (`keep_open`,
and `add_run` for the join clock), `scripts/raid/raid_run.gd` (join-relative elapsed), `scripts/meta/profile.gd`
(`save_gate` only), `scripts/net/profile_store.gd` (refuse `open` after an orphan end), the other `scripts/mob/*.gd`
kinds, `scripts/door.gd` and `scripts/weapons/grenade.gd` (L13 only), `scripts/net/net_launch.gd`,
`scripts/net/net_auth.gd` (codes and messages), `scripts/meta/boot.gd` (routes), `scripts/overworld/space_map.gd`
(online dock), `scripts/mob/mob.gd` (L13), new `tests/test_director*.gd`, `tests/test_net_late_join.gd`,
`tests/test_mob_stirred.gd`, `tests/test_net_instances_processes.gd`, `tests/test_net_director_restart_processes.gd`,
`docs/design.md`, `test-results/`.

Out of scope: `project.godot` (a `conflict-risk` file; no new input action, autoload or setting is needed: the
director classes are `class_name` scripts); `net_server.gd` and `net_client.gd` beyond what C2's reports need
(expected none); the raid protocol and snapshot format; the profile save format (no field added: `save_gate` is not
serialized; the lock lives in the director); the shared space map (C6, its own plan); the rented server (F1);
everything listed out of the epic in §2.

## 7. Risks and repository considerations

- **R1 `net_raid.gd` serialises C2, C3, C4.** Dispatch one at a time.
- **R2 Server authority (planning.md).** The client sends a derelict id and a credential; the server decides the
  instance, the seed and admission. Forged-traffic ACs: C2.2, C2.4, C2.5c, C3.2, C3.4. The instance re-validates the
  login, so the director's reply is not a capability. The instance sends the link secret to whatever listens on the
  director port + 1 on 127.0.0.1 without authenticating the director; that is accepted on a trusted single-tenant host
  and recorded in design.md.
- **R3 Duplication (planning.md: single owner per item).** What closes §3's hazard (two open profiles for one player,
  the pouch path included, since a death keeps the pouch): the session lock from the request until `released` (L4),
  the seat check before `profiles.open`, the director's seat hold and unseating (L5), seats, held runs and open
  profiles carried by re-link hellos (L6), and the lock holding, save gate, adoption window and fail-closed registry
  (L7). Tested by C1.1f, C1.3, C1.3b, C1.4, C1.4b, C2.1-C2.1c, C2.5-C2.7c and C5.2. No save-format change, so no
  migration.
  - *Closed since, by #806 (design.md "Pouch saves"; what follows is the plan as written, and C2 records no gap): a
    pouch item handed over just before a crash.* A player drops a stack from their pouch,
    another player picks it up and extracts (saved), and then the instance dies unsaved. The first player's file still
    holds the stack and a death keeps the pouch, so it exists twice. Any single server crash can do this today; the
    orphan end adds one more way. C2 records it in design.md; closing it means saving a profile whenever its pouch
    changes mid-raid, which is a rule for every server and its own ticket (F2, §11).
- **R4 RAM.** Each instance is a headless Godot process; `--max-instances` defaults to 4. `run_all.sh` is serial by
  default, so the suite's peak is C5.1's five Godot children (`test_net_full_raid_processes.gd` already runs three in
  every suite run). With `-j N` other files run beside it, so a RAM-limited machine runs the C5 files serially; no
  opt-in gate is added.
- **R5 Port use.** Tests use random ports 20000-45000 with one retry, as #36's harness does; the instance port range
  in tests is a random 8-port block; the link port is the director port + 1.
- **R6 Shared statics in process.** `ProfileStore` defaults to `user://server_profiles`; in-process tests give each
  branch its own directory as the harness does (design.md N9), while C5's processes share one under the test's private
  `HOME` by design (that is the case L4 protects). Each test passes its own `--director-dir`.
- **R7 Online loot has no stash screen yet.** In an online session the space map, fuel and stash screen still use the
  local profile while raids use the server's. So what a player brings out of an online raid is saved on the server but
  cannot be seen, sold or equipped, and each online raid starts from the server profile's empty loadout (the loaner
  kit). This gap predates #81 (the F7 path has it) and belongs to the online hub and stash (#72); C3 must not widen
  it. The server-side stash also fills up with no way to sell, so a player who raids often will reach the stash-full
  step with nothing to do but discard. HG1's decision block tells the owner in plain words, because it limits what
  "online raids" feel like until #72.
- **R8 Steam.** The client now logs in twice per raid (director, then instance). The Steam path is already unverified
  (`steam_ticket.gd:4-6`); whether one session ticket can be validated twice is unknown, so the client fetches a fresh
  ticket for each connection (L10). Both stay unverified against real Steam until GodotSteam is bundled; tests use dev
  logins and the stubbed validator.
- **R9 Process behaviour on Linux.** The rented server will be Linux; the hive's machines run macOS and Windows. The
  design avoids the one known gap (`is_process_running` on a non-child). The other risk was that instances inherit the
  director's sockets where `OS.create_process` forks, so a killed director's ports would stay bound and no new
  director could start. The macOS probe (§8) shows they do not: the ports were free at once and the instance saw its
  link close. Godot shares that socket and process code between macOS and Linux, so the same is expected there, but it
  is not proven: F1's first step runs C1.6, C5.1 and C5.2 on Linux before anything is deployed.
- **R10 A suspended instance.** An instance frozen (not ticking) that later resumes finds its orphan age past
  `ORPHAN_SEC`, so the save gate refuses its first save whatever runs first in the frame (C2.7). A stall that starts
  *inside* a file write and outlasts `ORPHAN_SEC + END_MARGIN` could still finish that write: for an own child the
  director kills it before releasing its locks (L7), so this remains only for an instance adopted from a director that
  crashed.
- **R11 Remote clients.** Every automated test runs on 127.0.0.1. HG3 is the only check of a client on another machine.
- **R13 Request latency.** At a full host a request may wait for login validation (up to 12 s for Steam,
  `net_raid.gd:59`), retires (up to 10 s each), a launch (up to 20 s, or twice if the first exits early) and a seat
  ack (2 s); `REQUEST_DEADLINE` (60 s) bounds the whole wait with `busy`, and the client waits 75 s, so it always gets
  an answer (L3).
- **R12 Same-host unlinked servers.** An unlinked `--server` on a host with a director shares `user://server_profiles`
  outside the director's lock; §4's deployment rule forbids it (design.md), nothing enforces it.
- **R14 Locked out after a missed reconnect.** A player whose 2-minute window passes can start no online raid until
  their abandoned avatar is killed or its raid's clock ends, up to 30 minutes (every online raid is 30 minutes long
  today, L3). It follows from Q23 (the body stays until raid end) and from one open profile per player (X3). HG1's
  decision block says so; ending the run when the window passes would be an owner change to Q23.

## 8. Verification map

Run surface: local only. Real dependencies: Godot 4.6.2, real ENet and TCP on 127.0.0.1, real child processes
(`OS.create_process`). No external service: Steam is not exercised (dev login, as in #36; the Steam validator stays
stubbed). Fixtures: dev logins `dev_t_*` with profiles in per-test directories (in process) or under the test's
private `HOME`, removed at the end (C5); per-test `--director-dir` directories deleted at the end; the seat TTL,
min-left, raid duration and orphan hooks of L11. Every network test keeps #36's rules: random ports,
`max_physics_steps_per_frame = 1`, a watchdog printing `FAIL:` (60 s in process, 200 s for C5.1, 120 s for C5.2), a
timeout on every await, cleanup of every peer, socket and child PID on every exit path.

Commands (`docs/agents/testing.md`): build `godot --headless --path . --import --quit`; smoke
`godot --headless --path . --quit-after 300`; one file `godot --headless --path . -s tests/<file>.gd`; suite
`bash tests/run_all.sh` (picks up new `tests/test_*.gd`; pass = exit 0 and no `SCRIPT ERROR|Parse Error|FAIL:`);
before a PR adding or changing a network test, `bash tests/flake_hunt.sh <name> 10 1`. "Unchanged" means
`git diff --exit-code <child base SHA> -- <test files>` exits 0 and they pass, where the child base SHA is the `main`
commit the child's branch was cut from, recorded in its PR.

| ID | Criterion | Command / action | Expected | Evidence | Earliest checkpoint | Invalidated by |
|---|---|---|---|---|---|---|
| V-C1 | C1.1-C1.7 (incl. C1.1b-f, C1.2b, C1.3b, C1.4b), X1, X3, X4 | `-s tests/test_director.gd`, `-s tests/test_raid_instances.gd` | all checks pass; real child started, killed, exit code reported | `test-results/director/output.txt` | C1, after the allocation rule | `scripts/net/director/*`, `raid_instances.gd` |
| V-C2 | C2.1-C2.9 (incl. C2.1b, C2.1c, C2.5b-f, C2.6b, C2.7b-c, C2.2b), X3, X4, X7 | `-s tests/test_director_link.gd`, then the C2.9 files; unchanged diff; flake hunt 10 | pass; refusals counted, nothing spawned; diff empty; 0/10 failed | `test-results/director-link/output.txt` | C2, after the seat check | `director_link.gd`, `instance_director.gd`, `net_raid.gd` admission/settle/end/orphan, `raid.gd`, `profile.gd` `save()`, `profile_store.gd`, `net_auth.gd` |
| V-C3 | C3.1-C3.11 (incl. C3.4b, C3.4c, C3.5b), X1, X5, X7 | `-s tests/test_director_join.gd`; overworld and launch tests unchanged; flake hunt 10 | pass; forged requests launch nothing | `test-results/director-join/output.txt` | C3, after the front door | `director_server/protocol/client.gd`, `net_launch.gd`, `boot.gd`, `space_map.gd`, `raid_summary.gd` |
| V-C4 | C4.1-C4.6, X2 | `-s tests/test_net_late_join.gd`, `-s tests/test_mob_stirred.gd`, offline mob tests unchanged | B sees the picked-over world and stirred mobs; zero N7a leaks; offline mobs unchanged | `test-results/net-late-join/output.txt` | C4 | `net_raid.gd` spawn/admission, `scripts/mob/*`, `door.gd`, `grenade.gd`, `raid_run.gd`, `raid.gd` `add_run`, loot/door state |
| V-C5 | C5.1, C5.2, X1-X5 | `-s tests/test_net_instances_processes.gd`, `-s tests/test_net_director_restart_processes.gd` (after checking free RAM); flake hunt 5 each | C5.1: 3 assignments, 1 return, 2 launches, 2 exits code 0; C5.2: re-link, `in_raid`, orphan exit 3, re-assignment after the window, death resolved | `test-results/net-instances/output.txt`, `test-results/net-director-restart/output.txt` | C5 | any director, link or `net_raid.gd` change, L11 hooks |
| V-ALL | X5, D1 | build, smoke, `bash tests/run_all.sh` | exit 0, clean output | `test-results/suite/output.txt` | every child, before PR | any change |

**Human gates.**
- **HG1 Plan approval.** Prerequisite: this plan with a red-team pass (§9). Human action: the owner approves it on the
  decision block on #781. Expected: the Status line reads APPROVED with the revision. Post-check: the `[EXECUTION PLAN]`
  comment on #81 links the approved revision before any child is filed. #768 does not block approval (§5).
- **HG2 Late-join playtest (C5; it needs C4's stirred mobs).** Prerequisite: the child's PR branch builds, and the
  local profile is past the guided first raid (else Boot routes to the stash screen or the first raid,
  `boot.gd:18-21`); the windows share `user://profile.json` for the space map, which is harmless because raids use the
  server profiles. Human action: run `godot --headless --path . -- --director --bind 127.0.0.1 --allow-dev-login`,
  then two windows `godot --path . -- --online 127.0.0.1 --dev-login a` (and `b`) that fly to the Derelict Freighter
  and dock; play a minute (loot a crate, shoot a mob); then a third window (`c`) docks at the same derelict. Expected:
  all three are in one raid; `c` finds the crate empty, the mob's body and stirred mobs near the fight, and its clock
  matches; a fourth window docking at the Derelict Cruiser gets a different raid; `a`, after extracting and pressing
  Continue, docks at the Freighter again and lands in a new raid. Then `b` closes its window mid-raid and starts again
  within 2 minutes, docks at the Freighter and is back in its own body. Note whether anyone was ambushed at the
  entrance (D19) and whether the on-edge numbers feel right (D17). Post-check: owner comment on the PR naming what was
  tried, and the director log shows one `assigned` or `returned` per dock.
- **HG3 Remote client (C5; optional, needs a second machine).** Prerequisite: two machines on one LAN. Human action:
  `godot --headless --path . -- --director --bind 0.0.0.0 --public-host <LAN IP> --allow-dev-login` on one, then
  `godot --path . -- --online <LAN IP> --dev-login r` on the other, dock at a derelict. Expected: the remote client
  joins the raid. Post-check: the director log shows the assignment and the instance log the login. Not run is
  recorded as not run (R11), never as PASS.

**Candidate evidence (planning).**
- Process and socket probe, 2026-12-22, Godot 4.6.2.stable.official.71f334935, macOS (Darwin 25.6.0), a scratch
  project outside the repo. A headless "director" listened on TCP and ENet and started a child with
  `OS.create_process`. Results: the child's open sockets (`lsof`) were only its own link; it read a value set with
  `OS.set_environment`; a second child's exit code 3 was read back; after `kill -9` of the director no process held
  either port and the child logged its link closed; a second director bound both ports at once;
  `OS.is_process_running` said false for the surviving child. Covers R9 on macOS and L7's assumptions. Invalidated by
  a Godot upgrade; says nothing certain about Linux.
- `OS.is_process_running` false for a non-child on Windows: the rev 1 red team (PR #367).
- Code reads at eb3e9a1: the citations in §3 and L13. Invalidated by changes to those lines.
- No repository test was run for this revision: it changes no code.

### Definition of Done (every child)

- **D1** Build, smoke and `bash tests/run_all.sh` pass (exit 0, clean of `SCRIPT ERROR|Parse Error|FAIL:`), with the
  child's new tests picked up by `run_all.sh`.
- **D2** `docs/design.md` records the child's decisions (§4) in the same PR; C5 updates "Raids on planets" and
  "Multiplayer and PvP" to describe what is built.
- **D3** Evidence committed under `test-results/` (root cleared first) and linked from the PR.
- **D4** Debug-only flags and hooks (L11, `--net-dock`) are read only when `OS.is_debug_build()`.
- **D5** Server authority: no client message picks an instance, port, seed or seat, or sets a position, HP, inventory,
  outcome or result; the link secret is never logged, written outside `link_secret`, put on a command line or sent to a
  client.
- **D6** `project.godot` untouched.
- **D7** "Pass unchanged" tests are byte-identical to the child's base SHA and pass.
- **D8** The child's §8 rows are PASS with evidence; nothing BLOCKED or SKIPPED is reported as PASS.

## 9. Review

`docs/agents/planning.md` requires a red team for epics and for networking or saves; this plan is all three. Rev 1 to
rev 4 were each red-teamed and BLOCKED; rev 5 fixed rev 4's findings but was never reviewed. Those reports and their
fix tables are on PR #367 (and in rev 5's §12 on branch `plan/81-live-raid-instances`). Rev 6 was reviewed whole, rev
5's unreviewed fixes included; §12 records each round.

## 10. Repository considerations from planning.md

- Gameplay or design decision change: every child updates design.md in its PR (D2); L13 is a gameplay decision
  recorded in design.md "AI mobs" by C4, and C1 updates the "about 6 players" placeholder wording.
- Epic: planned here first.
- `project.godot`: untouched, so no child is `conflict-risk` on that ground.
- Networking/loot/extraction: server authority (R2, D5).
- Inventory/stash: duplication safety by the session lock held until the profile closes; no save-format change (R3).
- Pre-made party size: not touched.

## 11. Publication

This revision (ticket #781): this file on branch `docs/issue-781-online-raids-plan`, in its own PR; the older draft PR
#367 is left alone. A decision block on #781 asks the owner to approve the plan, in plain words. No other label,
assignee or state change.

**After HG1 approval** (not now): update the Status line and post the `[EXECUTION PLAN]` comment on #81, then create the
child issues (`gh issue create --parent 81`), no assignee:

| Child | Title | Labels |
|---|---|---|
| C1 | "Online raids: the raid director's rules (rooms, seats, one raid per player) (#81 C1)" | `high`, `ready-for-agent` |
| C2 | "Online raids: raid servers take only players the director sent (#81 C2)" | `high`, `ready-for-agent` |
| C3 | "Online raids: docking at a derelict puts you in a raid (#81 C3)" | `high`, `ready-for-agent` |
| C4 | "Online raids: late joiners and enemies that stay on edge (#81 C4)" | `high`, `ready-for-agent` |
| C5 | "Online raids: whole-system tests (#81 C5)" | `high`, `ready-for-agent` |
| C6 | "Epic: Shared space map (#81 C6)" | `high`, `epic`, `needs-plan` |
| F1 | "Online raids: put them on one rented US East server" (not a #81 child: linked as related) | `medium`, `needs-info` |
| F2 | "A server crash can duplicate an item handed over from a pouch" (not a #81 child: linked as related) | `medium`, `needs-triage` |

Blocked-by edges: C1←#36, C2←C1, C3←C2, C4←C3, C5←C4, C6←C5, F1←C5 (`gh api --method POST
repos/sql-monkey-studios/derelict/issues/<child>/dependencies/blocked_by -F issue_id=<db id>`). C1←#36 is #81's own
"Depends on: #36"; the owner may drop it, since #36's code is merged and only its playtests are open.

F1 needs, before it can be planned: the owner's server account and budget, and working Steam logins (part of the Steam
release epic #83), because a public server must not accept the debug login. It also needs a service manager that
restarts a dead director within seconds (L7's one-minute rule). Its first technical step is R9's Linux check.

No other tracker writes: no reassignment, no change to #36, #69 or #72.

## 12. What changed in rev 6

| Change | Why | Where |
|---|---|---|
| H1-H6, H8, H9 are answers, no longer defaults; one approval gate instead of two | owner answers, #762-#770 | §5, HG1 |
| Capacity 8 and busiest-first move into the existing `RaidInstances` rule | D16; #551 shipped a placeholder of 6 | L3, C1 |
| A dropped player goes back through the director; held avatars keep a connection slot; `held` / `reattached` messages | #363 merged; rev 5's lock would have refused every reconnect `in_raid` | L4-L6, L9, X7 |
| A settled peer with a full stash stays connected until it has chosen, at most 180 s; the client never gets stuck | #689 merged; rev 5's 1 s drop would have lost those items and trapped the player | L4, L9, L12, X7 |
| An online dock saves the ship but starts no local raid | rev 5 skipped `persist()`, which would have handed back the fuel and moved the ship on return | L9 |
| The stay-on-edge rule is final, with the door, stalker and vent moth details; bonuses apply where range and speed are read | D17; code re-read | L13, C4 |
| Socket and process behaviour probed on macOS; process tests use a private `HOME` | rev 5's open question R9; #512 | §3, §8, C5 |
| Renting the server is a named follow-up | D20 | F1 |
| Repository, labels, line references and hive rules refreshed | moved repo, 621 commits | throughout |

### Rev 6 review, round 1 (2026-12-22): BLOCKED, all findings fixed

| Finding | Fix |
|---|---|
| B1 a waiting request held no lock, so one player could be seated in two raids | L4 lock state `requested`, taken at login and before allocation; C1.1f |
| B2 an unreadable registry skipped the adoption window | L7 atomic writes, fails closed; L1 ids also read from `logs/`; C1.4b |
| W1 the director cannot know a raid's length, and online raids are all 30 minutes | L1 `ASSUMED_RAID_SEC`, then the instance's own clock; L3, R14, §5 figures |
| W2 an instance never learned its pool; an adopted one never counted as ready | `--instance-pool`; `ready` and status fields in the hello; C2.6 |
| W3 a clock stored in `RaidRun.setup` would break offline raid times | C4.6: only `Raid.add_run`; an offline check on a generated map |
| W4 lock safety read the wall clock | L6 orphan age from echoed numbers on a monotonic clock; L5 `ttl` and `SEAT_HOLD`; C2.7b |
| W5 a stalled director could release a lock whose `joined` was already in its buffer | L5 frame order; C1.3 |
| W6 a hung instance held a slot for good | L7 the director kills its own hung child; C1.4, R10 |
| W7 the 3-minute stash-full limit was not disclosed | §5, L9 heading, HG1 |
| W8 a pouch hand-over before a crash duplicates an item | R3: recorded, not closed here |
| M1-M5 | `SEAT_TTL` 30 s; login kept in `NetLaunch.online`; early child exit; reconnect during the adoption window; the filling server stash (R7) |

### Rev 6 review, round 2 (2026-12-22): BLOCKED, all findings fixed

| Finding | Fix |
|---|---|
| B1 round 1's orphan age made an instance lose its link again right after any gap over 3 s | L6 `hello` and `welcome` carry `seq`; the 3 s rule applies only while linked; C2.7c |
| W1 a seat restored after a director restart had no stall margin | L7, C1.4 |
| W2 a connecting player was counted twice, sending later players to a new raid | L3 `waiting`, `max(waiting, seats)`; C1.1, C2.2b |
| W3 a player could be shown EXTRACTED and lose it; the one-minute rule was not disclosed | L7 RESULT waits for the save; C2.5f; §5; F1 restarts the director |
| W4 file lists missed the launcher pass-through and `instance_director.gd` | §5b; C3.11 |
| M1-M7 | C2.7 wording; the 32 s margin named (X1, §5); empty registry first; `try_again` code; HG2 log check; dock fixture; one lock naming both instances |

### Rev 6 review, round 3 (2026-12-22): PASS WITH WARNINGS, no blocking finding

A fresh reviewer read the whole plan after round 2's fixes. The fixes below were made after that review and have not
been reviewed themselves.

| Finding | Fix |
|---|---|
| W1 the director's "last heard" time was not defined across a re-link | L6 one definition (newest accepted `hello` or `status`); L7, C1.4 |
| W2 events between `hello` and `welcome` had no rule | L6 sent in order after the `hello`; C2.5 |
| W3 an instance cannot tell a refused re-link from a director crash | L6, L7: only the orphan age latches the gate |
| W4 a second request during a retire got a false `busy` or a second raid | L3 the freed slot counts as starting; C1.1c |
| W5 C4 needed `raid.gd` but could not touch it | §5b, §6, §8 |
| M1-M5 | pouch and crash details in §5, follow-up F2; two accepted miscounts (L3); a dead instance frees its share of a double lock (L4, C1.3b); refusal title and file list (L9, §5b, §6); HG2 runs in C5 |
