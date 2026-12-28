# Technical plan: #804 Shared space map (#81 C6)

Status: **DRAFT rev 4, not approved.** Written for #848. No build ticket is filed until a member approves it (HG1, §9).

Work package: `sql-monkey-studios/derelict#804` (epic; `high`, `needs-plan`; part of #81, exit criterion X6 of
`docs/plans/81-live-raid-instances.md`, called "plan 81" here). Planning base: `main` @ 39da073, Godot 4.6.2. Depends on
#803, closed.

## 1. Intent and contract

#804's contract is short: the shared space map, the later stage of the one online epic (Settled:
tkneeland/derelict:D15); the owner adds (2026-12-23, on #804) that the dev server should be the full map, not one raid,
and that "Join online" (#821) should lead into it. #81's scope line is "Sectors become shared once the server lands".

Today each player's space map is local, even in an `--online` session: only the raid is shared. After this epic an online
player flies in one sector that a server runs, sees the other ships near them, docks at a derelict into a shared raid,
comes back to the same sector, and banks the loot at the hub, all on the server's profile.

Owner decisions it builds on (`docs/grill-decisions.md`, `docs/design.md`); none is reopened:

| Source | Rule | Where used |
|---|---|---|
| Q38 | One shared world per sector; no player cap, never bar entry; the server sends only ships near you | S1, S4, S6 |
| Q40 | Safe logout only when docked; a disconnect in space drifts 2 minutes, then returns to the last dock | S7 |
| Q35 | Build order: online raids, travel, NPC pirates, PvP and boarding | §2, §5 H1 |
| Q31, Q33 | No PvP near home; the hold is at risk, never the stash | S9 |
| #1 rounds 11-12 | The server owns stash, credits and XP; single player stays for dev and offline tests | S3, S8 |
| D1 of #161 | An extract from a docked raid goes into the hold; docking at the hub unloads it into the stash | S9 |
| D16, D19, D20, D25, #768 | 8 per raid, one entrance, one server, Fly while only the devs play, "busy" when full | S5, S11 |

## 2. Exit criteria (HG1 approves them)

- **E1 One shared sector.** Online players fly in one sector run by the server. Each sees the ships near it move, and is
  sent nothing about ships that are not near it.
- **E2 Server authority.** The client sends controls and requests only. Position, speed, fuel, docking, tow, credits,
  hold and stash are the server's. No client message sets one, names a player, or starts a raid at a derelict the ship is
  not docked at.
- **E3 The round trip.** Sector → dock → raid → result → sector beside the same derelict → hub, without the title screen
  in between, and with the loot of the raid in the online stash at the end.
- **E4 One owner per profile.** A player id has at most one open server profile across the sector and every raid, through
  docks, disconnects, crashes and director restarts (plan 81 X3 and X4, extended to the sector).
- **E5 Leaving.** At the hub leaving is safe at once. In flight the ship drifts for 2 minutes, can be taken back in that
  time, and then waits at its last dock.
- **E6 Join online leads into the map**, on the hosted dev server, on the same machine and at no new monthly cost.
- **E7 Unchanged paths.** Offline single player, `--server`/`--connect` and the debug dev join behave as today; going
  online writes nothing to the single-player profile; the full suite passes; design.md records every decision.

**Not in the epic:** NPC pirates and boarding online (Q35; §5 H1); player-versus-player damage in space, Wanted and
interdiction (Q35 puts them last; #70, #75); more sectors, towns and more derelicts (#69, #73); ship purchase and
modules (#71); the rest of the home station (#72: workbench, repairs, attachments, trading); parties; chat; Steam
logins (#83); the rented Amazon server (#805).

## 3. Current state (read at 39da073)

- **The map is a local scene.** `SpaceMap` (`scripts/overworld/space_map.gd`, 777 lines) reads input, steps a
  `ShipState`, runs `SpaceCombat`, draws, and writes `Profile.get_current()` on dock, tow, waypoint and quit (`persist`).
  `ShipState` and `SpaceCombat` hold no input and no drawing, on purpose, so that a server can own them.
  `SpaceCombat` knows one ship only.
- **The hub and tow rules sit in the scene**: `dock()`, `buy_fuel()` and `beacon()` mix ship, profile and UI.
- **Docking online (#801)** saves the local ship, opens `FindingRaid`, and asks the director for a raid by derelict id.
  The director believes the client about where it is docked. After the result, Continue goes to the title.
- **Raid loot online goes straight to the server stash** (`NetRaid._apply_result` → `Profile.apply_extract`, with no dock
  id, so extracts are not counted). There is no online stash screen; the local one shows the local profile (plan 81 R7).
- **The director** (`InstanceDirector`) assumes every instance is a raid: pools are the derelicts, `_eligible` applies
  clock, room and played set, `_slots` counts all, `_idle_instance` may retire any. Its lock, seat, adoption and save
  gate rules do not depend on a raid. `InstanceLink` is free of `NetRaid`; `NetInstance` is tied to it.
- **A lock on a run whose owner's window has passed lasts until the body dies or the clock ends** (plan 81 R14, up to 30
  minutes). Today that player can still fly the local map.
- **Transport.** `SmallPackets` keeps UDP packets at 500 bytes or less (#818) with at most `MAX_LINKS` = 64 remotes and 24
  per address. The director already uses ENet through it without `SceneMultiplayer`.
- **Profile intents are reusable.** `NetIntent.decode` and `NetIntent.apply(profile, intent)` are static: `sell`, `move`,
  `buy`, `upgrade_stash`, and the reconcile ones. None covers repair, attachments, armor removal or crafting.
- **`Profile.write_ship` sets the static `ShipState.snapshot`**, so `lose_ship`, `mark_boarding_started` and
  `apply_boarding_loss` must not be called in a process that holds many players' ships without fixing that first.
- **The dev server** (`tools/raidserver`): `raid.sh` runs `--server` raids one after another on UDP 24600 on one
  `performance-1x`, 2 GB Fly machine; the gate starts it; idle exit 300 s, stop file, 1 hour a raid, 4 hours a boot. A
  director-mode raid ignores the idle, stop and restart flags, and the director has none of its own.
- **#818 is still open** for its 45-minute check on the hosted server.

## 4. Decisions

Written to design.md "Networking" by the package that builds each. Items marked *(default)* are the plan's numbers.

New terms: **sector server** (the process that runs one sector for all its players), **dock pass** (the server-written
note in a profile's `ship` that the ship is docked at a named derelict; it admits its owner to one raid there), **drift**
(a disconnected player's ship coasting with its jets off until its window ends).

- **S1 One sector, one process.** A new mode of the same binary, `--sector-server`, runs the one sector that exists
  (`Sector`). It is separate from the director (which loads no profile and must stay responsive) and from raids. Q38 rules
  out a second copy of the sector and a player cap, so the sector has no ship limit and never answers `busy` for being
  full. What a crowd costs is speed: S6 measures 100 and 200 ships. More sectors later mean more such processes.
- **S2 Simulation.** `SectorWorld` (no network, no drawing) holds one `ShipState` per player and steps it 60 times a
  second with `step_jets` (or `step` for a rotate-thrust hull), one input frame per ship per tick, so a faster client
  gains nothing. An empty buffer repeats the held controls and then goes neutral, as `NetServer.next_frame` does.
  `SpaceRules` (new, static) takes the hub dock, fuel purchase and tow rules out of `SpaceMap`; offline and server call
  the same functions. The tow roll is the server's.
- **S3 The server's ship.** Position, fuel, hull and last dock live in the server profile's existing `ship` field, set
  directly (`profile.ship = ...`), never through `write_ship`. A profile without one starts at the hub. Saved on dock,
  tow and leaving, and every 60 s in flight, spread over the ships *(default)*. A sector crash therefore costs at most a
  minute of flying and never an item. No save version bump: the only new key is `ship.docked`, absent in older files and
  ignored by `ShipState.from_dict`.
  - *An abandoned raid first.* The sector is now usually the first to open a profile after a raid, so on every open it
    calls `Profile.resolve_abandoned_raid()` and saves **before** the ship appears or any intent is accepted; if that save
    fails the player is refused `try_again`. A crashed raid is then a death, as at a raid join today (pouch, hold and
    stash kept). A profile left at `overflow_pending` (an extract's stash step never finished) loses what did not fit,
    which is the loadout and the pouch (`settle_overflow`, #689); hold and stash are kept. Without this, a
    mid-raid pouch save (which writes the raid bag too) could be banked at the hub beside its copy.
  - *The waypoint* stays on the client and lasts for the session; the server neither takes nor stores one online.
- **S4 What a client is told.** Snapshots 20 times a second: its own ship exactly (acked input, position, velocity, fuel,
  shield, hull), and other ships within 600 px, kept until 700 px, nearest 32 first *(default)*. The screen's half
  diagonal is 367 px. Another ship is a small per-session number, a name, position, velocity, jets, turret angle and a
  firing flag: never a player id, fuel, hold or credits. The sector map (M) shows docks and your own ship only.
  - *Names (default):* a dev login shows its name beside its ship. A Steam login shows "Pilot" until #83 supplies names.
  - *Turret:* bolts are drawn for everyone near and hit nothing in this epic.
- **S5 The director runs the sector.** `--director --with-sector` launches one instance of the reserved pool `sector` at
  start, and again on the next request if it has exited. That instance: is not counted in `--max-instances`; is never
  retired for being idle; has no clock, room or played rule; and is adopted after a director restart like any other.
  Lock, seat, `released`, link loss and orphan rules apply to it unchanged. Without the flag the director behaves as
  today. Rules for a request, after the login:
  - *Lock free:* a seat, then `assigned`.
  - *Sector asked, lock on the sector:* `assigned` to it with no new seat. The sector gives the validated player its own
    ship back. An older connection still open is told `replaced` and dropped; that code is final, so two windows on one
    login do not keep taking the ship from each other.
  - *Sector asked, lock on a run that can be taken back:* `assigned` to that raid. This is how a dropped raider returns.
  - *Any other lock:* the director **keeps the request waiting**, inside its existing 60 s deadline, and applies these
    rules again when the lock changes. One login covers the wait. It waits for: an unused raid seat (it sends `unseat`
    first; without this the seat would hold the player for 37 s), a run whose drop the raid has not noticed yet (up to
    about 40 s), a profile about to close, and, for a raid request, the sector's `released`. At the deadline the answer is
    `in_raid` for a run and `try_again` otherwise. One waiting request per player id; a second gets `try_again`.
  - *After a director restart* requests wait too, instead of today's instant `busy`, until its instances have re-linked.
  - *A lock that ends in between.* If the sector has let the player go before the client arrives, it answers `no_seat` and
    the client asks the director once more.
  - *Never two sectors.* While a sector is registered, linked or not, no other is launched; requests wait. The director
    sees its own child exit at once and starts a new one. A sector adopted from an earlier director run that crashes is
    given up only after 70 s (plan 81 L7), so that rare case can end in `busy` once.
  - *Raid asked with `--with-sector`:* once the lock is free and before anything is placed or launched, the player's
    profile file must carry a dock pass for that derelict, else `not_docked`. The file is safe to read there because a
    free lock means nobody has the profile open.
  - The reply gains `place` (`sector` or `raid`); `DirectorProtocol.VERSION` becomes 2.
- **S6 Transport and size.** Raw packets over ENet behind `SmallPackets`, as the director does, with a versioned codec
  and strict decoding. `SmallPackets.host` takes a link limit (default 64 as now; the sector
  passes 4095, ENet's own peer maximum, so no limit of ours turns a player away). The 24 places per address (#836) stay,
  as a flood guard. The sector follows design.md "Networking" N1 as `NetRaid` does: ENet's packet throttle off for every
  client (#266), and a silent peer not dropped before 15 s, gone by 30 s on a settled connection (#819). Input at 30
  packets a second, each repeating the last frames so that one lost packet costs nothing. Unlike the director, the sector
  keeps its connections, so it calls `SmallPackets.accept` after the login (else a client goes silent after 32 KB) and
  `release` when a player leaves. Interest uses a grid of 700 px
  cells. Targets: with 100 ships the server's step plus snapshots stay under 8 ms at the 95th percentile on the machine
  that runs the test; 200 is measured and reported.
- **S7 Leaving and coming back.** At the hub a disconnect saves, closes and releases at
  once. In flight the ship drifts for 120 s with its jets off, assist included, then is placed at its last dock, saved
  and released. Quitting the game or "Back to single player" in flight is the same, and the Esc menu says so. The client
  calls the sector lost after 15 s without a snapshot, the transport's patience (S6), or at once on a closed connection. It then asks to enter again by
  itself, once; the director may hold that request for up to 60 s. A refusal shows the failure screen with Join again.
  - *A failed save* on leaving keeps the profile open and the lock held, and is retried, as `NetInstance.holds` does.
- **S8 Hub.** Docking at the hub keeps the connection. The server buys fuel, unloads the hold, repairs, saves, hides the
  ship from others and answers. The client shows the online hub screen on a read-only mirror of the server profile.
  Until the online hub screen exists (M6, or for good if H2 is no) docking also moves the loadout into the stash, as an
  extract does today; otherwise leftover loot there would keep a player from the loaner kit, and so unarmed, for good.
  Profile intents are accepted only in this state, 10 a second. Dock, tow and intents are refused while the save gate is
  shut.
- **S9 Dock at a derelict.** Order on the server: check range, speed and stall on its own ship; put the ship beside the
  dock; write the dock pass; **save; close the profile; send `released`; only then answer the client**. The director
  reads links before its front door, so the client's raid request normally finds the lock free; if the link broke in
  between, the request waits (S5) until the next hello clears it. If the save fails, the dock is refused and the ship
  flies on.
  - *Using the pass.* The raid instance erases it in the same write that marks the raid started, so one dock admits to
    one raid. A run opened with a pass is a *ship run*: its extract calls `apply_extract_to_hold` with the derelict's id
    (loot in the hold, leftovers stay in the bag, the extract counted) and never opens the stash-full step. A run without
    one, as on an unlinked server, is settled as today.
  - *Not using it.* A raid that was busy, refused or cancelled leaves the pass in place; entering the sector erases it and
    puts the ship beside the derelict.
  - *A voided raid* restores the profile as it was after the pass was erased: the player is back beside the derelict.
- **S10 Client.** `OnlineSpaceMap extends SpaceMap` (as `ShipInventory extends StashScreen`): the same HUD, flight and
  drawing. `SpaceMap` gets small seams (which profile, where the ship comes from, dock, tow, persist, combat) whose
  offline versions do what it does now. It predicts its own ship with the same `ShipState`, replays unacked frames on
  each snapshot, blends small corrections and snaps large ones; other ships are drawn 100 ms late. It never touches
  `Profile.get_current()`. No pirates are spawned.
  - *Off online:* the ship inventory (Tab), the F7 dev join and the first-undock hint, which all use the local profile. Tab
    says "Cargo opens at the hub"; the HUD still counts the stacks in the hold.
  - *Open screens do not stop the ship.* Offline the sector map and the Esc menu hold it still. Online they send neutral
    controls, so flight assist brakes it or it coasts, on both sides alike.
  - *No gun.* Docking at a derelict with items in the bag but no gun shows "No gun in your bag: no free kit" and asks for a
    second press. The loaner rule itself (only an empty loadout gets the kit) is the owner's and stays.
  - `FindingRaid` becomes the one waiting screen for both places ("Entering space", "Finding a raid"). Its
    75 s limit already outlasts the director's deadline, so it needs no retries of its own.
  - An `--online` session goes title → Play → sector. The hybrid of a local map with online docks (#801) is removed;
    `--net-dock` stays as a debug hook against a director without a sector.
  - The raid's Continue returns to the sector. `NetLaunch.online` is cleared by "Back to single player".
- **S11 Dev server.** The Fly machine runs, instead of `--server`: `--director --with-sector --bind fly-global-services
  --public-host derelict-raid.fly.dev --port 24600 --instance-ports 24602-24609 --max-instances 2 --allow-dev-login
  --net-token <code> --net-idle-exit 300 --net-stop-file <path> --net-reconnect-window 3600` *(2 is a default)*. Without
  `--public-host` clients would be told to join `fly-global-services`.
  - *Ports.* Fly does not rewrite UDP ports, so each public port is the port bound: front door 24600 (unchanged, so the
    probe and the gate stay as they are), instances 24602-24609, one `[[services]]` block each; the link is TCP on
    127.0.0.1:24601. Clients resolve the host to IPv4, as "Join online" does now.
  - *Idle.* `--net-idle-exit` on the director: nobody connected to any instance and no request for 300 s ends everything,
    exit 0. The director sends a new link message `stop {void: false}`: the sector puts drifting ships at their last dock,
    saves and ends; a raid ends without saving, so a body left in it counts as a death at the next login, as today.
  - *Stop.* `--net-stop-file` on the director sends `stop {void: true}`: raids void themselves (`void_raid`), and the
    sector saves every ship where it is and ends.
  - *Both* wait at most 8 s, kill what is left of the director's own children, reap them and write an empty registry before
    exit. The registry is on the volume, so without this the next start would wait 70 s for instances that are gone.
  - *Crash.* `raid.sh` starts a crashed director again, at most 3 times a boot; it re-adopts its instances (plan 81 L7).
  - *Limits.* 4 hours a boot stays. The 1-hour raid limit is met by the raid clock (30 minutes) plus the stash step.
  - *Reconnect window.* The director passes `--net-reconnect-window` on, so a dropped raider can return for the whole
    raid there, as the playtest server allows now.

## 5. Open questions for a person

The plan is written with the recommended answer to H2. Each block is its own decision ticket under #804. H3 changes a
grill rule (Q23), so without an answer the rule stays as it is. #848 files these tickets; no build ticket does.

**H1 Pirates: already answered, not asked.** The build order is online raids, travel, NPC pirates, then PvP and boarding
(Q35), and ship combat (#70) is parked. So the first shared map has no pirates (#850, closed). A member who wants it
otherwise says so on the approval.

**H2 Online stash**

<!-- hive-decision -->
**Question:** Should a simple online stash be built as part of the shared map?
**Context:**
What you bring out of an online raid is saved on the server, but there is no screen to see, sell or wear it. With a shared map you would dock at the hub and find nothing to do there.
The full home station is parked. This takes one piece from it: a screen that shows your online stash and lets you sell, buy, move gear between stash, loadout and pouch, and buy stash space.
Repairs, crafting and gun attachments would stay out until the home station is built.
**Options:**
- Build the simple online stash now
- Leave it for the home station: the hub only refuels you and stores your loot and gear, so every raid starts with the free kit. Once the stash is full, what does not fit stays in your bag, and you may have to raid with it
**Recommended:** Build the simple online stash now. Without it the trip raid, hub, next raid has no reward you can use.

**H3 Dropping out of a raid**

<!-- hive-decision -->
**Question:** If someone drops out of an online raid and does not return in time, should their body die right then?
**Context:**
You chose this rule earlier: a dropped player has 2 minutes to reconnect, otherwise is dead at raid end. This would change it.
Today a dropped player has 2 minutes to come back. After that they can never return to that raid, but their body stands there until somebody kills it or the raid ends, up to 30 minutes later.
Until then the game cannot let them into the shared map, because their gear is still in that raid. They would be locked out of everything online for that time.
If the body dies when the time is up, others can still loot it and the player loses the same gear. They can play again at once.
On the dev server the time to return is the whole raid, so this matters once other people play.
**Options:**
- The body dies when the time to return is up
- Keep it standing until the raid ends, and lock the player out until then
**Recommended:** The body dies when the time to return is up. The result for the player is the same and nobody waits half an hour.

**HG1 Approval**

<!-- hive-decision -->
**Question:** Do you approve this plan for the shared space map, so the building tasks can be written?
**Context:**
Today only raids are shared online; everyone flies alone. This plan puts all online players on one space map run by the server, and makes Join online lead there.

How it would work:
- You see other players' ships near you, with their names. You fly to a derelict, dock, and land in a shared raid there, as now.
- After the raid you are back beside that derelict with your loot in the ship's hold. Fly to the hub to put it in your online stash.
- The dev server runs the map and up to 2 raids at once on the machine we already pay for, or 1 raid if 2 turn out to be too much for it.

Rules you might not expect:
- Online progress is separate. Nothing from your single-player save comes along.
- If you quit or lose connection while flying, your ship drifts for 2 minutes and then waits at the last place you docked. At the hub you can leave safely at any time.
- Players cannot hurt each other in space yet.
- You can look at your cargo only at the hub, not while flying.
- Loot that does not fit the ship's hold stays in your bag. The free gun is only for an empty bag, so the game warns you before you dock for a raid without a gun.
- When we update the dev server during a raid, everyone still inside gets their gear back. An item someone already carried out can then exist twice, as today.
- In a crowd you see the 32 ships nearest to you.
- There is no player limit: nobody is turned away from space. If very many fly at once, the one server gets slower for everyone. It is tested with 100 ships, and 200 are measured.
- If the server crashes you can lose up to a minute of flying, never an item from your ship or stash. A raid that was running can count as a death, as today.

The first version has no pirates: your build order puts travel before pirates.
The online stash, and what happens to someone who drops out of a raid, are asked separately. Without an answer, the simple stash is built and the drop-out rule stays as it is.
**Options:**
- Approve the plan
- Change something (say what)
**Recommended:** Approve the plan. It follows your earlier answers about space, and every step can be tried on its own.

## 6. Work packages

One child ticket each, filed after HG1. M1 → M2; then M3 and M4 may run side by side (they share only
design.md and `test-results/`; the second to merge takes `main` in and redoes both); M5
needs both; then M6 → M7 → M8. Every child also meets the Definition of Done in §8.

### M1 Rules without a network
**Files:** new `scripts/overworld/space_rules.gd`, `scripts/net/sector/sector_world.gd`, `tests/test_sector_world.gd`;
`scripts/overworld/space_map.gd` (calls `SpaceRules`).
- M1.1 `SpaceRules` hub dock, fuel and tow give today's numbers and texts; the existing overworld tests pass unchanged.
- M1.2 Two ships fed the same frames as two lone `ShipState`s end in identical states; frames sent at twice the rate move
  a ship no farther than one frame a tick.
- M1.3 Dock is refused out of range, over 25 px/s, stalled, drifting, or already docked. A tow is refused with fuel left.
- M1.4 Drift: 120 s with no jet and no fuel use, then the last dock; taken back at 119 s it is where it drifted to.
- M1.5 Interest: a ship is known at 600 px, kept to 700, gone past it; 40 ships in range give the nearest 32; a ship at the
  hub is known to nobody.

### M2 Sector server and client link (without a director)
**Files:** new `scripts/net/sector/sector_protocol.gd`, `sector_server.gd`, `sector_client.gd`,
`tests/test_sector_net.gd`, `tests/perf_sector.gd`; `scripts/net/small_packets.gd` (link limit), `net_launch.gd`,
`boot.gd` (`--sector-server`),
`net_auth.gd` (`replaced`).
- M2.1 Two in-process clients over real ENet on 127.0.0.1 log in by dev login, fly, and see each other within 600 px; the
  server's outbox holds nothing about a ship beyond 700 px, and no player id, fuel or credits of another player.
- M2.1b A client that has sent more than 32 KB still flies.
- M2.1c Both ends have the packet throttle off and the raid's peer timeout; a server or client stalled for 11 s keeps the
  connection and the ship, as `tests/test_net_stall.gd` does for a raid.
- M2.2 Malformed, oversized, replayed and non-finite packets, an unknown version, a wrong join code and a dev login on a
  release server are refused by the raid server's rules and move nothing.
- M2.3 Prediction: at 100 ms delay and 5% loss (a test shim) the client's ship ends within 1 px of the server's once the
  controls rest.
- M2.4 The same login twice: the second connection takes the ship over, the first gets `replaced` and does not return by
  itself; there is one ship and one open profile.
- M2.5 No UDP packet over 500 bytes with 40 ships in range and 32 sent. `SmallPackets` callers that pass no limit keep 64 links;
  `tests/test_net_small_packets.gd` passes unchanged.
- M2.6 `perf_sector.gd` reports step and snapshot time for 100 and 200 ships (S6 target at 100).
- M2.7 Requests over the network: dock, undock and tow each answer with the server's result; a refused one says why. At the
  hub fuel, credits, hold, stash and repair change as offline and the profile is pushed; at a derelict the pass is saved
  and the profile closed before the answer.
- M2.8 Saves: on dock, tow, end of drift and every 60 s in flight; a fresh server start puts the ship where the
  file says. A failed save on leaving keeps the profile open until a retry succeeds.
- M2.9 A profile with `raid_in_progress` or `overflow_pending` is resolved and saved before its ship appears, by the
  shipped rule: after `raid_in_progress` the loadout and armor are gone and pouch, hold and stash kept; after
  `overflow_pending` the loadout and pouch are gone and hold and stash kept.

### M3 The online map screen
**Files:** new `scripts/overworld/online_space_map.gd`, `scenes/online_space_map.tscn`, `tests/test_online_space_map.gd`,
`tests/capture_online_space.gd`; `space_map.gd` (seams), `scripts/pause_menu.gd`.
- M3.1 With a fake session the screen flies, shows docks, HUD and other ships with names, and asks the server to dock, tow
  and undock; it changes no profile. Tab, F7 and the first-undock hint do nothing to the local profile (S10). The
  sector map and the Esc menu send neutral controls. The no-gun warning shows as in S10. The single-player profile file is byte-identical after a session.
- M3.2 Offline `SpaceMap`: every existing overworld test passes unchanged.
- M3.3 The Esc menu in flight says that the ship drifts for 2 minutes; at the hub it does not.
- M3.4 Screenshots at 640×360: two ships with names, a name at the screen edge, the drift notice. No text is cut off.

### M4 The director runs the sector
**Files:** `scripts/net/director/instance_director.gd`, `director_server.gd`, `director_protocol.gd`,
`director_client.gd`, `local_process_launcher.gd`; new `scripts/net/sector/sector_instance.gd`,
`tests/test_director_sector.gd`; `sector_server.gd` and `sector_protocol.gd` (link, gate, refusals);
`scripts/meta/profile.gd` (dock pass, ship runs), `scripts/net/profile_store.gd` (read a dock pass without opening), `net_raid.gd` and
`net_instance.gd` (use the pass, ship runs), `net_auth.gd` (`not_docked`), `net_launch.gd`.
- M4.1 `--with-sector`: one sector at start, not counted in `--max-instances`, never retired; launched again on the next
  request after it exits; adopted after a director restart.
- M4.2 Each request rule of S5, including the return to a held raid run. With the real
  timeouts on a fake clock: an unused raid seat is unseated and the player reaches the sector; a run not yet reported
  `held` is waited for, then returned to; the deadline, a cancel, a second request, a request during adoption
  and a drift that ends just before the client arrives behave as S5 says.
- M4.2b No second sector is launched while one is registered: link loss, a hung sector, an adopted one that died.
- M4.3 A raid request with no pass, a pass for the other derelict, or a pass already used is `not_docked`: nothing is
  launched, seated or written.
- M4.4 Dock order (S9): with the file, link and reply recorded, the save comes before `released` and `released` before the
  reply; a failed save or a shut gate refuses the dock and leaves the profile open here. With `released` lost on a broken
  link, the raid request waits and is served after the re-link.
- M4.5 One owner: over a scripted run of 200 random docks, drops, returns, raid kills, sector kills, director kills and delayed links,
  no player id is ever open in two processes' stores at once and the total of a marked item never changes.
- M4.5b A raid is killed after a pouch save wrote its bag, and another player has banked an item from that bag. Its owner
  enters the sector: loadout gone, pouch and hold kept, the item exists once.
- M4.6 The sector's save gate and orphan end follow plan 81 L6 and L7: with the director gone for 60 s it stops without
  writing.
- M4.7 Ship runs: an extract lands in the hold with the count raised and leftovers in the bag; a death keeps the hold; a
  void puts the player beside the derelict. Runs without a pass are settled as today.
- M4.8 Without `--with-sector`: `test_director.gd`, `test_director_link.gd` and both C5 process tests pass, changed only
  where the reply's new field requires it.
- M4.9 *(only if H3 is answered yes)* At the end of the reconnect window the held avatar dies in place, leaves its body,
  is settled as a death and released; before that it can still be taken back.

### M5 The round trip
**Files:** `scripts/net/finding_raid.gd`, `net_raid.gd` (Continue), `net_launch.gd`, `boot.gd`,
`scripts/meta/login_failed.gd`, `scripts/raid/raid_summary.gd`, `online_space_map.gd`; `tests/test_director_join.gd`
(the hybrid dock's checks are replaced), new `tests/test_online_round_trip.gd`.
- M5.1 Against a real director, sector and raid in process: enter, dock at A, raid, extract, Continue, and the ship is
  beside A with the loot in the server's hold; then the hub, and it is in the server's stash.
- M5.2 The same after a death: hold and ship unchanged, loadout gone.
- M5.3 Busy, cancel, and a raid connection that fails after `assigned` each lead back into the sector beside the derelict,
  the last one without waiting for the seat to run out.
- M5.4 A client killed mid-raid and started again at once, before the raid has noticed, lands in its own body within the
  director's deadline; one killed in flight gets its ship back.
- M5.5 A lost sector connection re-enters by itself; if that is refused, the failure screen offers Join again.
- M5.6 "Back to single player" ends the session: the next dock is offline and the local profile is unchanged.

### M6 The online hub screen *(H2; without it the hub shows fuel, stored loot and Undock only)*
**Files:** new `scripts/meta/online_hub.gd`, `scenes/online_hub.tscn`, `tests/test_online_hub.gd`,
`tests/capture_online_hub.gd`; `sector_server.gd` (intents), `online_space_map.gd`.
- M6.1 The screen shows the server's stash, loadout, pouch, armor and credits; sell, buy, move and upgrade each go out as
  the existing intent and the screen changes only when the server's profile arrives.
- M6.2 Intents are refused in flight, over the budget, malformed, and while the save gate is shut; nothing changes.
- M6.3 Only actions an intent covers are offered; no repair, craft, attach or armor-removal control is shown.
- M6.4 Every control works on keyboard, mouse and pad; screenshots at 640×360 with a 10x14 stash.
- M6.5 Gear moved to the loadout at the hub is what the next raid starts with, and then no loaner kit is given; from
  this package on, docking at the hub leaves the loadout alone.

### M7 Whole-system tests
**Files:** new `tests/test_net_sector_processes.gd`, `tests/test_net_sector_restart_processes.gd`; `docs/design.md`.
- M7.1 Real processes: a director with the sector and one raid, two headless clients. Both enter, dock at the same
  derelict, share a raid, one extracts and one dies, both return and dock at the hub. The server profiles hold the right
  items. Every process exits cleanly and no log has `SCRIPT ERROR` or `Parse Error`.
- M7.2 The sector is killed with one client in flight and one in a raid: the raid goes on, the flyer is back within 30 s
  of the kill, with a ship at most 60 s old. Then the director is killed and restarted: sector and raid re-link and no profile is
  opened twice.
- M7.3 HG2, the local playtest (§7).

### M8 The dev server
**Files:** `tools/raidserver/raid.sh`, `fly.toml`, `scripts/net/director/*` (idle, stop, window pass-through, playtest
login), `scripts/net/net_instance.gd`, `net_raid.gd` (no Join again on a map session's result), `scripts/net/sector/*` (`stop`,
playtest login), `scripts/net/finding_raid.gd`,
`scripts/meta/playtest_join.gd`, `playtest_screen.gd`, `tests/test_raid_sh.sh`, `tests/test_net_playtest.gd`,
`tests/test_playtest_join.gd`, new `tests/test_director_stop.gd`, `docs/design.md`.
- M8.1 Join online enters the map on a release client too, with the debug login only in a playtest session, as today.
- M8.2 Idle exit, stop file, void and restart after a crash as in S11, with real processes and short limits; `assigned`
  carries the public host. After an idle exit and after a stop, the first join of the next start is served without the 70 s
  wait.
- M8.3 On Fly, from the branch: the first join starts the machine; two clients from two networks fly, raid and return for
  45 minutes with no drop; an idle machine stops after 5 minutes; an update during a raid costs nobody gear.
- M8.4 Memory and processor use on Fly with the map, 2 raids and 4 clients are recorded. If the machine cannot carry
  2 raids, lower `--max-instances` to 1. A larger machine is new spending and needs a member's yes first.
- M8.5 HG3, the team playtest (§7).

## 7. Verification map

Run surface: local only, except M8.3 to M8.5 (the Fly app the hive already runs; Settled: tkneeland/derelict:D25). Real
dependencies: Godot 4.6.2, real ENet and TCP, real child processes, Fly for M8. Steam is not exercised: its validator
stays stubbed. Fixtures: dev logins `dev_t_*`; per-test profile and director directories; process tests use a private
`HOME`, random ports with one retry, a watchdog, and kill every child on every exit path (plan 81 C5's rules). On Fly:
two throwaway accounts, `dev_v10_a` and `dev_v10_b` (`--dev-login v10_a`, `v10_b`), their profile
files deleted afterwards; the join code is never printed, logged or committed.

Commands: `docs/agents/testing.md` (build, smoke, one file, suite, flake hunt). "One file" below is
`godot --headless --path . -s tests/<file>.gd`.

| ID | Covers | Action | Expected | Evidence under `test-results/` | Earliest checkpoint | Invalidated by |
|---|---|---|---|---|---|---|
| V1 | M1.1-M1.5, E2, E5 | one file: `test_sector_world`; overworld tests | pass; old tests byte-identical | `sector-world/output.txt` | M1 | `space_rules.gd`, `sector_world.gd`, `ship_state.gd` |
| V2 | M2.1-M2.5, M2.7-M2.9, E1, E2, E5 | one file: `test_sector_net`, `test_net_small_packets`; flake hunt 10 | pass; 0/10 failed; nothing leaked | `sector-net/output.txt` | M2, once two clients log in | `scripts/net/sector/*`, `small_packets.gd` |
| V3 | M2.6 | one file: `perf_sector` | 100 ships under 8 ms p95; 200 reported | `sector-perf/output.txt` | M2 | sector step or snapshot code |
| V4 | M3.1-M3.4, E7 | one file: `test_online_space_map`; `capture_online_space`; overworld tests | pass; screenshots readable | `online-space/` (png, txt) | M3 | `space_map.gd`, `online_space_map.gd` |
| V5 | M4.1-M4.9, E2, E4 | one file: `test_director_sector`, `test_director`, `test_director_link`; flake hunt 10 | pass; no double open; item total constant | `director-sector/output.txt` | M4, after the dock order | `director/*`, `sector_instance.gd`, `net_raid.gd` admission and settle, `profile.gd` |
| V6 | M5.1-M5.6, E3, E5, E7 | one file: `test_online_round_trip`, `test_director_join` | pass; local profile unchanged | `online-round-trip/output.txt` | M5 | any file of M3 to M5 |
| V7 | M6.1-M6.5, E3 | one file: `test_online_hub`; `capture_online_hub` | pass; screenshots readable | `online-hub/` (png, txt) | M6 | `online_hub.gd`, `net_intent.gd` |
| V8 | M7.1, M7.2, E3, E4 | one file: both process tests; flake hunt 5 each | pass; clean logs; right items | `net-sector/`, `net-sector-restart/` | M7 | any server or link change |
| V9 | M8.1, M8.2, E6 | one file: `test_director_stop`, `test_net_playtest`, `test_playtest_join`; `bash tests/test_raid_sh.sh` | pass | `dev-server/output.txt` | M8 | `tools/raidserver/*`, director, join screens |
| V10 | M8.3, M8.4, E6 | branch deployed to Fly; two clients, 45 minutes | no drop; stop and idle observed; use recorded | `dev-server-live/` (sanitized logs) | M8, after V9 | the same, and Fly's configuration |
| V11 | E7, every DoD | build, smoke, `bash tests/run_all.sh` | exit 0, clean output | `suite/output.txt` | every child, before its PR | any change |

**Human gates**
- **HG1 Plan approval.** Before: a red-team pass (§9). Action: a member answers the approval block. Expected: the Status
  line reads APPROVED. After: the approval is linked on #804, then the children are filed.
- **HG2 Local playtest (M7).** Before: M7.1 and M7.2 pass. Action: run
  `godot --headless --path . -- --director --with-sector --bind 127.0.0.1 --allow-dev-login`, then two windows with
  `godot --path . -- --online 127.0.0.1 --dev-login a` (and `b`); fly together, dock, raid, return, sell at the hub, close
  one window in flight and start it again. Expected: each sees the other move smoothly, and the ship is where it drifted
  to. After: a comment naming what was tried, and the director log shows one `assigned` or `returned` per change of place.
- **HG3 Team playtest (M8).** Before: V10 passes and the release is out. Action: at least three people use Join online
  and play one round trip. Expected: nobody needs a command, nobody is dropped. After: the server log shows each player's
  enter, dock and return; findings become tickets. A gate that was not run is recorded as not run, never as PASS.

**Candidate evidence (this planning session, 2026-12-27, Apple M1, macOS, Godot 4.6.2, scratch script outside the repo)**

| What | Result | Says nothing about | Invalidated by |
|---|---|---|---|
| `ShipState.step_jets` for 100 and 200 ships, per tick | p95 0.6 ms and 1.3 ms | Fly's processor; codec and network cost | `ship_state.gd`, Godot |
| Every pair of ships compared, no grid | p95 1.7 ms at 100, 7.5 ms at 200 (so the grid in S6 matters past 100) | the same | none in the repo |
| The same 3600 frames on two `ShipState`s | identical position and fuel | different processors | `ship_state.gd` |
| Resident memory, idle headless raid server and idle director | about 194 MB and 190 MB | a server with players; Linux | Godot, level size |

So a director, a sector and 2 raids should need roughly 0.8 GB before players, against 2 GB on the Fly machine. The
sector's own memory is assumed to be like the director's; M8.4 measures it. Fly's documentation (read 2026-12-27,
docs.fly.io, "UDP and TCP" and "Configuration") says UDP needs the `fly-global-services` address, a dedicated IPv4 and the
same port inside and out, and that an app can have several services. It gives no example with several UDP ports, so M8
first proves two UDP ports from one machine.

## 8. Definition of Done (every child)

- **D1** Build, smoke and `bash tests/run_all.sh` pass with the child's new tests in it.
- **D2** design.md records the child's decisions in the same PR. M7 rewrites "Multiplayer and PvP" and "Online raids as
  built"; M8 rewrites "Join online".
- **D3** Evidence is committed under `test-results/` (root cleared first) and linked from the PR.
- **D4** Debug hooks are read only when `OS.is_debug_build()`; the playtest exception of #821 stays its one rule.
- **D5** No client message sets a position, fuel, credit, item, place or player id. Secrets, the join code and the link
  secret are never logged or committed.
- **D6** `project.godot` is untouched (no new input action, autoload or setting is needed).
- **D7** Tests named "unchanged" are byte-identical to the child's base commit.
- **D8** The child's rows in §7 are PASS with evidence; BLOCKED or SKIPPED is reported as such.

## 9. Risks, review and publication

- **R1 Duplication** (planning.md: one owner per item). The hand-over between sector and raid is the new hazard. S9's
  order, the lock held until `released`, the save gate and the dock pass close it; so does resolving an abandoned raid on
  every open. M2.9, M4.4, M4.5, M4.5b and M7.2 test it.
  *One accepted exception stays:* voiding a raid (`stop` on the dev server) gives everyone still inside their gear back,
  so an item someone already carried out exists twice (design.md "Join online"). M4.5 leaves voids out for that reason.
- **R2 `net_raid.gd` and `space_map.gd` are shared.** M4 and M5 both touch the first, M1 and M3 the second; the order in
  §6 keeps each pair apart. No other online ticket should run beside M4 or M5.
- **R3 More logins.** Each change of place is a login, so a Steam player costs two to three checks per raid
  (waiting at the director costs none). The director
  allows 10 a minute per address. Real Steam is still unverified (plan 81 R8).
- **R4 One processor on Fly.** A two-player raid took about 40% of a core on the owner's Mac (#805). The map plus 2 raids
  may not fit; M8.4 decides with numbers.
- **R5 #818 open.** If its hosted check fails, M8.3 fails for the same reason. M1 to M7 do not wait for it.
- **R6 The loot changes route.** Online loot now waits in a 6x4 hold until the hub. What does not fit stays in the bag and
  goes into the next raid, where a death loses it. This is the offline rule.
- **R7 Lock-out (H3).** Without a yes, a raider past the window is refused the whole online game for up to 30 minutes.
- **R8 Existing dev profiles** keep their stash; they have no ship yet and start at the hub.

**Review.** `docs/agents/planning.md` requires a red team here (epic, networking, saves). §10 records it.

**Publication.** #848's PR adds this file and points design.md's "Shared sectors" line at it. #848 then files HG1, H2 and
H3, one `ready-for-human` sub-issue of #804 each (#850, filed for H1, is closed as answered). After approval only: Status line to APPROVED, an `[EXECUTION PLAN]` comment on #804, and
children M1 to M8 as sub-issues of #804 (`high`, `ready-for-agent`, no assignee) with blocked-by edges M2←M1, M3←M2,
M4←M2, M5←M3 and M4, M6←M5, M7←M6, M8←M7. One more ticket asks for the plan of online pirates and boarding; it needs a
member to unpark #70.

## 10. Red-team record

**Round 1 (rev 1, 2026-12-27): BLOCKED**, 2 blocking, 9 warnings, 4 minor. All fixed in rev 2:

| Finding | Fix |
|---|---|
| B1 the sector never resolved an abandoned raid, so a raid crash could duplicate an item | S3, M2.9, M4.5, M4.5b |
| B2 a 6 s client retry against locks that last up to 40 s | S5: the request waits at the director; M4.2, M5.3, M5.4 |
| W1 two windows on one login fight over the ship | S5 `replaced`; M2.4 |
| W2, W3 a second sector, or no way to notice a lost one | S5 never two sectors, S7 5 s without a snapshot; M4.2b, M7.2 |
| W4 Tab, F7 and the hint use the local profile | S10 off online; M3.1; HG1 |
| W5 leftover loot blocks the loaner kit for good | S8 loadout to the stash until M6; H2 text |
| W6 no package owned the server's dock, hub and save work | M2.7 to M2.9; M4 files |
| W7 the Fly command lacked the public host | S11, M8.2 |
| W8 a lost `released` | S5, S9, M4.4 |
| W9 HG1 promised two raids | HG1 text |
| m1 to m4 | HG1, S3 waypoint, M2.5, M8 files |

**Round 2 (rev 2, 2026-12-27, a fresh reviewer): PASS WITH WARNINGS**, no blocking finding, 4 warnings, 5 minor. The fixes
below are rev 3 and have not been reviewed again.

| Finding | Fix |
|---|---|
| W1 the relay cuts a client off after 32 KB without `accept` | S6, M2.1b |
| W2 an idle exit or stop made the next start `busy` for 70 s | S11 empty registry, S5 waits after a restart; M4.2, M8.2 |
| W3 leftover loot can mean a raid with no gun | S10 warning, HG1; M3.1 |
| W4 voiding a raid can copy an item | named in R1 and HG1 |
| m1 to m5 | S10 open screens, S5 `no_seat`, S7 failed save, M2 and M8 files, §6 |

**After the hive review of #849 (2026-12-27), rev 4.** M2.9 and S3 state what `overflow_pending` loses; the 200-ship
`busy` is gone (Q38); S6 and M2.1c carry N1's transport rules and S7's 5 s is now 15 s; H1 is not asked (Q35); H3 names
Q23; V10's accounts are named. Where the rows above say otherwise, this is current.
