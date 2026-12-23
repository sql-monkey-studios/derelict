# Technical plan: #161 Overworld slice 3: roaming pirates, turret ship combat and the boarding fight

Status: **rev 4.2 DRAFT**, awaiting owner decisions D1-D12 (§3) and plan approval. Red-team cycles 3 and 4 failed;
cycle-4 fixes are applied but not re-reviewed (§7). Rev 4 re-bases rev 3 (planned on
`b2d7dac`) onto `origin/main` @ `15f9b1b`, which is 302 commits newer and changes most of the code this plan edits
(see §0). Red-team record in §7.

Work package: `tkneeland/derelict#161` (p1, `ready-for-agent`, `needs-plan`, assigned agage-JG). Parents: epics #69,
#70. Vision: #1 (Q32 one seamless top-down screen, Q33 hold at risk never the stash, Q39 boarding: ~5 min, time out =
attacker loses, defender keeps everything) and `docs/design.md` "Overworld (planned)", "Overworld slice 1 (#157)",
"Overworld slice 2 (#160)", "Overworld navigation (#203)", "Overworld flight (#201)".

Branch: `feat/161-pirates` (today it holds only this plan), rebased onto `origin/main` before implementation starts.
Direct checkout (one deliverable chain on shared files; no worker worktrees needed). Not conflict-risk: `project.godot`
is not edited (`ship_fire`, `jet_*`, `aim_*`, `interact`, `restart` already exist). If implementation finds it needs
a new input action or autoload, stop and record a `[SCOPE CHANGE]`.

## 0. What changed on main since rev 3 (why rev 4)

| Merged since rev 3 | Effect on this plan |
|---|---|
| #201 four-jet flight | The hull never turns; WASD fire four jets (`ShipState.step_jets`), no drag, flight assist. A mouse-aimed turret already exists (`aim_turret`, `tick_turret`, `bolts`, `ship_fire`), but its bolts are cosmetic and design.md says damage is #161. The stall now means "no jet fires, assist included" and the ship coasts with its momentum, so close-in tuning is redone (§2 tuning, T8). |
| #160 ship in the save | `Profile.ship` stores `ShipState.to_dict()` (fuel, x, y, heading, last_dock, waypoint); `SpaceMap.persist()` saves on dock, tow and window close. Shield and hull join that dict (missing = full). Fuel is paid at the hub; `beacon()` keeps its "Pirates answered!" stub (out of scope here). |
| #203 nav markers, sector map | `SpaceMap` HUD rows are taken (fuel y 6-16, credits y 20, notice y 328, hint y 340, flight label top right, edge markers y 34-326). New HUD rows are placed around them (§2). The sector map and tow panel hold the ship still; combat must pause under them too. |
| #260 RaidRun, #139 RaidSummary | Outcomes live in `RaidRun` (one per avatar), the result screen is `RaidSummary` fed by `RaidStats`; `Main._on_raid_ended` reads `run.stats`. Boarding outcome text and routing move onto these (§2). |
| #266 MobSpawner | `Main._spawn_mobs` calls `MobSpawner.spawn_regular/spawn_captain/spawn_stalker`. Boarding calls only `spawn_regular` on a level whose only spawns are the boarders. |
| #155 server-owned profile, #156 login, #264/#265 net | `Profile.to_dict/from_dict` is also the wire format pushed to clients. A new `hold` key must load as empty when missing (old files, old servers) and is never an intent target. The overworld stays local; space combat is a node a server can own later (same shape as `ShipState`). |
| `tests/run_all.sh` | `TEST_CMD` runs every `tests/test_*.gd` automatically: no `hive.conf` edit (dropped from scope). |

Unchanged since rev 3 and still true: `Raid.try_interact()` calls `power_switch.try_flip()` unguarded; `Level.Layout`
is `{ASSEMBLED, FIXED}`; `Profile` has no hold; `apply_extract` moves the loadout and the pouch to the stash.

In-flight work on the same files (no `blocked by` edges; rebase before the PR): #267 (net loot/inventory/doors),
#268 (raid rules on the server, `RaidResultSink`), #269 (networked raid client), all schans2, touch `raid.gd`,
`raid_run.gd`, `main.gd`, `looting.gd`. Keep edits to shared files small and additive (cached mode flags, guarded
branches, new functions); put the bulk in new files.

## 1. Intent and contract

The fixed contract is issue #161 (not restated). Criteria as numbered here:

- **AC1** Pirates spawn, chase within their radius, and fire. Shield 0 stalls your engines.
- **AC2** A docked pirate starts the boarding scene. Winning returns you to space with the hold intact; losing
  applies the hold loss.
- **AC3** Headless tests cover the chase radius, the shield and stall rule, the boarding win and loss outcomes, and
  the hold-loss fraction.
- **AC4** `docs/design.md` is updated; tests are in `TEST_CMD`; the full suite passes; there is a screenshot.
- Build items without their own AC, still in scope: 1-3 visible roaming pirates; mouse-aimed turret fire; shield and
  hull on both sides; boarding interior 1-2 rooms with 2-4 pirates using the raid player and combat code; win = keep
  hold and loot their bodies; loss = lose 50% of hold items at random, respawn at the hub; hull 0 destroys the ship
  (stub allowed, say so in the PR); outcomes decided in nodes a server can own.
- **DoD** (CLAUDE.md, `docs/agents/testing.md`, `planning.md`):
  - D-1 build, smoke and `bash tests/run_all.sh` pass (no `SCRIPT ERROR|Parse Error|FAIL:`).
  - D-2 `docs/design.md` records the decisions below in the same PR, and the #201 line "tracer bolts are cosmetic"
    is updated.
  - D-3 evidence committed under `test-results/` (root cleared first, one dir per test).
  - D-4 no debug-only input or hint outside `OS.is_debug_build()` / `DebugGate.on()`.
  - D-5 server-authority shape: no outcome (hit, damage, stall, boarding, hold loss) decided in drawing or input code.
  - D-6 save compatibility: a profile (file or pushed dict) without `hold`, or a ship dict without `shield`/`hull`,
    loads (empty hold, full shield and hull); both round-trip.
  - D-7 the PR states the hull-0 stub (no ship types yet).

## 2. Shape

Simulation is split from presentation, as #157 and #201 did with `ShipState`:

- **`ShipHull`** (new, `scripts/overworld/ship_hull.gd`, RefCounted): `shield`, `hull`, maxima, regen timer, stall
  timer, `_stall_armed`. `take_hit(damage)` drains the shield first and spills the rest into the hull; the shield
  reaching 0 while armed starts a `STALL_TIME` stall and disarms; the shield rising above 0 re-arms. `step(delta)`
  counts the stall down and regenerates the shield at `REGEN_RATE` after `REGEN_DELAY` without a hit. `is_stalled()`,
  `is_destroyed()`, `restore()`, `to_dict()/from_dict()` (clamped; non-finite or missing = full; `_stall_armed` =
  shield > 0 after a load, so a ship saved at shield 0 does not stall on its next hit until it regenerated). Maxima
  come from ship data: `ShipData.starter()` gains `shield` 60, `hull` 100 and `hold` `Vector2i(10, 6)` (ship stats
  live in the ship-type seam, `ship_data.gd:6`); pirates use `PirateShip` constants. Used by the player ship and
  every pirate.
- **`ShipState`** (edit): owns `hull_state: ShipHull` (the same field name on `PirateShip`). `step_jets` treats `hull_state.is_stalled()` like an empty tank: no jet fires,
  assist included, no fuel burns, the ship coasts. `step` (rotate_thrust) ignores thrust while stalled (turning still
  works). `hull_state.step(delta)` runs once per tick from both. Bolts gain a `damage` field (`TURRET_DAMAGE`); the
  turret still fires while stalled (you can fight back). `to_dict()` adds `"shield"`, `"hull"`; `from_dict()` reads
  them only when present and finite (older saves = full). `is_stalled()` helper.
- **`PirateShip`** (new, `scripts/overworld/pirate_ship.gd`, RefCounted): position, velocity, anchor, `hull_state`,
  fire cooldown, state `ROAM | CHASE | CLOSE_IN`. `think(delta, player_pos, player_stalled, rng) -> bool` (fires this
  tick). ROAM wanders to random points within `ROAM_RADIUS` of its anchor at `PIRATE_SPEED`. CHASE when the
  pirate-to-player distance is within `CHASE_RADIUS` and the player is outside the hub safe zone; back to ROAM beyond
  `LEASH_RADIUS` or when the player enters the safe zone. While the player is stalled it stops firing ("pirates aim to
  disable") and flies at the player at `CLOSE_IN_SPEED` (CLOSE_IN). A stalled pirate coasts. Never enters the safe
  zone (its target point is pushed out to the zone edge).
- **`SpaceCombat`** (new, `scripts/overworld/space_combat.gd`, Node, no input, no drawing): owns the pirates and the
  pirate shots (plain dicts: pos, vel, damage, life). `setup(ship, rng)`, `spawn_pirates(player_pos)` places 1-3 at
  `Sector.pirate_anchors()` (rule in §2 tuning). `step(delta)` runs pirate AI and fire, moves pirate shots, resolves
  hits by distance (`SHIP_RADIUS`) for the player's bolts (read from `ship.bolts`, removed on hit) and pirate shots,
  removes pirates at hull 0, then decides at most one outcome per combat: a single latch `outcome` (NONE, BOARDED,
  SHIP_LOST); `ship_lost` takes precedence when both happen in one tick (the hull is gone, nobody boards). It emits
  `ship_lost` or `boarded(boarders: int, seed: int)` once (pirate within `BOARD_RANGE` of the stalled player); after
  the latch is set, `step` does nothing. `can_dock()` (false while the player is stalled or an outcome is latched) is
  the sim-side rule `SpaceMap.dock()` asks. A stalled pirate neither thrusts nor fires. These are the outcome decisions
  a server owns later. `paused` (bool) skips everything. `spawn_count_override` (-1 = roll) lets tests and captures
  ask for 0 pirates or a fixed count.
- **`Boarding`** (new, `scripts/overworld/boarding.gd`, RefCounted, statics like `GuidedRaid`):
  `static var pending := {}` (`{"boarders": int, "seed": int}`; empty = none), `begin(boarders, seed)`, `active()`,
  `finish()`, `configure(level)` (BOARDING layout, lit, no smuggler), `boarders_for(seed)` (2-4), and the pure rule
  `static func hold_loss(hold: Inventory, fraction: float, rng) -> Array[ItemStack]` that removes and returns the lost
  stacks (D7). Constants `BOARDERS_MIN 2`, `BOARDERS_MAX 4`, `TIME 300.0`, `HOLD_LOSS_FRACTION 0.5`.
- **Boarding scene** = the raid scene (`scenes/main.tscn`) in boarding mode, so the player, HUD, looting, loot panel,
  fog, pause menu and result screen are the raid's own code:
  - `Level`: `Layout.BOARDING` paints one chunk, `data/ship/shuttle_interior.txt` (a `size: 2x1` big room, 32x9
    tiles = 512 px, narrower than the 640 px view: the camera clamps to the map, so 128 px of space shows beside the
    hull, deliberately, as the outside of a shuttle; one `P`, four `m` spots, an `X` run named COCKPIT, `L` lights,
    no crates, no doors), parsed with
    `RoomChunk.parse`. It lives outside `data/rooms/` so `RoomLibrary` never puts it in a raid. The painter sets the
    static `Level.W/H` to 32x9 (fog and minimap read them), sets `scav_spawns` to the first `boarders` `m` spots, and
    leaves every other spawn list, crates, doors, lair, vault and `power_switch_pos` empty. Verify `RoomChunk.parse`
    accepts the chunk standalone; if it needs neighbours or sockets, use the smallest painter that does not.
  - `Main`: `_enter_tree` checks `Boarding.active()` **before** `GuidedRaid.wanted()` (a replayed tutorial never turns
    a boarding into the guided map), caches `boarding := true`, calls `Boarding.configure(level)` and returns.
    `_ready` skips `RoomHistory.remember` in boarding. `_spawn_mobs` in boarding calls only
    `MobSpawner.spawn_regular` (which then spawns exactly the boarders as `Scavenger`s with `LootTable.SCAV` bodies)
    and sets each one's `pirate` flag (tint only); no captain, no stalker (`Stalker.forced()` is ignored).
  - `Scavenger` (edit): `var pirate := false` that only changes the tint.
  - `Raid`: `var boarding := false`, set by `Main._enter_tree` through the node (or read from `Boarding.active()` in
    `Raid._ready`, cached; never read `Boarding.pending` after that). In boarding: `raid_duration` and `time_left`
    are `Boarding.TIME`, set before `raid.gd:110` reads them, and `_build_extracts` does not re-derive a boarding
    duration; `_build_extracts` builds the zones but no power switch and no `RaidEvents` (`events` stays null; Main,
    Minimap and RaidRun already null-check it; the two unguarded uses, `events.force` on the debug event key at
    `raid.gd:261` and `events.restore_power()` at `raid.gd:323`, get guards); `try_interact()` gets a null guard on `power_switch` (fixes a latent SCRIPT ERROR on any
    map without a switch); the COCKPIT zone is conditional and opens when every boarder is dead (Raid connects each
    boarder's death, or counts `register_kill` against `Boarding` boarders); `var timeout_outcome := Outcome.MIA`,
    set to `EXTRACTED` in boarding (time out = the boarders give up and leave, Q39/D3), used by the timeout branch of
    `_physics_process`. Extracting at the COCKPIT = **won**; KIA = **lost**. Debug Shift+R restart is disabled in
    boarding; R / Continue still continue.
  - `RaidRun` / `RaidStats`: `RaidStats.boarding` (bool, set by the run from the raid). `title()` in boarding:
    won "BOARDERS REPELLED", lost "BOARDED: PIRATES RAIDED YOUR HOLD"; `exit_line()` in boarding (its boarding branch
    comes before the empty-`exit_name` return): "Boarders repelled at the cockpit" (won by extract) or "The boarders
    gave up" (timeout win), never the powered-exit text. The hold stacks lost are decided after the summary is built,
    so `apply_boarding_loss` returns them and Main writes "Pirates took from your hold: <names>" to
    `ShipState.last_notice`, which the stash screen (the loss route) already shows once; the abandoned path sets the
    same notice for Boot's route. `RaidStats.mob_label` reads "Pirate" for a `Scavenger` with `pirate` set. `_settle_xp` awards no extract
    XP in boarding (kill XP counts).
  - **Route seam:** pure `Raid.next_scene() -> String` (boarding won -> `SpaceMap.SPACE_SCENE`; boarding lost ->
    `SpaceMap.STASH_SCENE`, the ship is docked at the hub; otherwise today's `raid_from_space` rule) plus a
    `scene_changer` Callable like SpaceMap's; `to_stash()` uses both and clears `ShipState.raid_from_space` as today.
  - **Outcome application** (`Main._on_raid_ended`, boarding branch, after `release_hold()`; battery charge saved and
    kill XP awarded on both outcomes):
    - **won** (`result.is_extracted()`): `Profile.apply_boarding_win(result.inventory)` = the D1 rule: bag (with
      anything looted from the bodies) into the hold, leftovers stay in the bag; pouch -> stash (today's extract rule
      for the pouch); `raid_in_progress` and `boarding_in_progress` cleared; one `save()`. The ship snapshot is the
      boarding spot with shield restored to full and the stall cleared, hull kept.
    - **lost**: `Profile.apply_boarding_loss(result.inventory, rng)` = the D2 kit rule (`apply_death` semantics without
      its own save), then `Boarding.hold_loss`, then `unload_hold()` of what is left (the ship is now at the hub),
      then **inside the same function** rewrites `Profile.ship` to the hub undock point
      (`Sector.dock_by_id(&"hub").position + UNDOCK_OFFSET`, `last_dock = hub`, full shield and hull, fuel and
      waypoint kept), flags cleared, one `save()`. Main only mirrors `Profile.ship` into `ShipState.snapshot`. So the
      live loss and the abandoned loss (Boot -> `resolve_abandoned_raid`) end in the same saved state, ship included.
    - `Boarding.finish()` runs at the end of the branch, so the next derelict dock builds a normal raid.
  - **Normal raid from a derelict** (D1, `Main._on_raid_ended`, non-boarding branch): when
    `ShipState.raid_from_space` and extracted, `Profile.apply_extract_to_hold(result.inventory)` (bag -> hold,
    leftovers stay in the bag, pouch -> stash, flag cleared, saved) instead of `apply_extract`. Death is unchanged.
  - HUD objective hint in boarding: "Repel the boarders (n left)" until they are dead, then the cockpit hint.
  - `ExtractZone`: `closed_label` (default "NO POWER"; boarding sets "BOARDERS ABOARD").
- **`Profile`** (edit): `const HOLD_SIZE := Vector2i(10, 6)` (equal to the starter's `ShipData` `hold`; a test
  asserts they match until ship types make the hold size per ship); `var hold := Inventory.new(...)`; saved as
  `"hold"`. `from_dict` reads `data.get("hold", [])` (never `data.get("hold")`: `_read_grid` rejects a non-array and
  the whole profile would be discarded). No version bump (same pattern as `battery`, `ship`). `var
  boarding_in_progress` saved likewise (missing = false). New: `apply_extract_to_hold(inv)`, `unload_hold()` (hold ->
  stash, leftovers stay in the hold), `apply_boarding_win(inv)`, `apply_boarding_loss(inv, rng)` (ship rewrite to
  the hub inside it), `lose_ship(ship_dict)` (hold cleared and `ship` written, one save),
  `mark_boarding_started(ship_dict)` (writes `ship` and sets both flags, one save). `resolve_abandoned_raid()` checks
  `boarding_in_progress` first and resolves it as `apply_boarding_loss(null, rng)` (fills `abandoned_loss` for Boot's
  summary as today), so quitting is never a dodge and live and abandoned losses end in the same state.
  **Duplication safety (single owner per item):** every transfer is a move through `Inventory` (`_move_all`, `remove`
  then `auto_place`), never a copy; an item is in exactly one of bag, pouch, hold, stash or a body. Each outcome and
  its in-progress flags are written in one `save()`, so a crash before it replays the whole outcome once and a crash
  after it replays nothing. **Wire format:** `hold` rides in the #155 profile push to clients (a read-only mirror);
  `NetIntent` `move`/`sell` keep their `inv` whitelist (stash, loadout, pouch), so the hold is never an intent
  target; `test_net_profile.gd` must still pass.
- **`SpaceMap`** (edit): creates `SpaceCombat` (child node, `setup(ship, rng)`, `spawn_pirates`), steps it after
  `_fly` in `_physics_process` and sets `paused` while the tow panel or sector map is open. Draws pirates (hull,
  shield ring when > 0), pirate shots, and on the HUD: `SHIELD` and `HULL` bars on the fuel row (y 6-16, between the
  fuel bar, which ends at x 134, and the flight label, which starts at x 352; nothing enters the edge-marker band
  `NavMarkers.TEXT_AREA` y 34-326), `HOLD n` (n = stacks) on the credits row, and `ENGINES STALLED n.n s` (red,
  centred at y 140, below `UNDOCK_HINT_Y` 120 and out of reach of the 3-deep top markers; it hides while the
  first-undock hint shows). All measured in `tests/test_pirates.gd` against 640x360 like `test_navmap.gd`. Pirates
  are drawn only when on screen (no edge markers). `dock()` returns false unless `combat.can_dock()`. On `boarded`:
  the ship is placed in place with shield full and stall cleared, then **one save** writes `Profile.ship`,
  `raid_in_progress` and `boarding_in_progress` together (`Profile.mark_boarding_started(ship_dict)`), so a crash in
  the gap resolves as a lost boarding; then `Boarding.begin`, `Profile.begin_raid()` (free kit when the bag holds no
  gun), `ShipState.raid_from_space = true`, `_go(RAID_SCENE)`; `Main._ready` skips `mark_raid_started()` when the
  boarding flag is already set. On `ship_lost`: the ship is placed at the hub undock point with a fresh hull and full
  fuel (D4), then `Profile.lose_ship(ship_dict)` empties the hold and writes `Profile.ship` in **one save**, then
  `_go(STASH_SCENE)`. The hub dock also `unload_hold()`s and `restore()`s the hull (free, D6) before `persist()`.
  **Snapshot rule:** every path that writes `Profile.ship` (boarding start, boarding win, boarding loss, ship lost,
  plus today's `persist()`) also sets `ShipState.snapshot` to the same dict in the same call (a
  `Profile`-side helper `write_ship(dict)` does both), because `SpaceMap._ready` reads `Profile.ship` only when the
  snapshot is empty. Hull mutations that SpaceMap triggers go through sim methods, never direct writes:
  `ShipHull.prepare_for_boarding()` (shield full, stall cleared) and `ShipHull.repair()` (hub dock, D6).
  SpaceMap's `rng` is seeded from `randi()` in `_ready`; tests that do not test combat set `spawn_count_override = 0`
  through a static test hook (`SpaceCombat.test_spawn_count`, default -1) so existing overworld tests stay
  deterministic.
- Pirates respawn on every `SpaceMap._ready` (after every raid, boarding, undock and relaunch): killed pirates come
  back. Stated in design.md; persistent pirates come with server-owned space (Q38) or later.

### Tuning (first pass, all `const`, recorded in design.md)

| Thing | Value |
|---|---|
| Player shield / hull | 60 / 100 |
| Pirate shield / hull | 30 / 40 |
| Shield regen | 8/s after 3 s without a hit |
| Stall at shield 0 | 6 s, edge-triggered (re-arms once the shield is above 0 again) |
| Player turret | existing `TURRET_COOLDOWN` 0.25 s, `BOLT_SPEED` 320, `BOLT_LIFE` 0.9 s; new `TURRET_DAMAGE` 10 |
| Pirate gun | 8 dmg, 0.8 s cooldown, 4 deg spread, shot 260 px/s, 1.1 s life, fires only within 260 px |
| Pirate speed / accel | 110 px/s (player top 130: good flying escapes) / 200 px/s^2 |
| Close-in (player stalled) | 240 px/s, accel 400 px/s^2. Worst case: the stalled player coasts away at 130 px/s with no drag; a pirate at rest 260 px behind closes the gap in ~3 s, inside the 6 s stall (T8). |
| Pirates per sector visit | 1-3 (`rng`); anchors (1700, 300), (3400, 1300), (1900, 2600), each >= 900 px from the hub (1000, 1500) and both derelicts (2600, 700), (3200, 2400) (closest pair: (1700, 300) to derelict_a, ~985 px), so a roaming pirate (400 px roam radius) never sits on a dock; a pirate spawns on a 300 px ring around its anchor at the ring point farthest from the player; anchors closer than 900 px to the player are skipped unless that would leave 0, then the farthest anchor is used (always >= 1) |
| Roam / chase / leash radius | 400 from the anchor / 500 / 750 pirate-to-player |
| Hub safe zone | 300 px around the hub (`Sector.HUB_SAFE_RADIUS`) |
| Ship radius (hit test) / board range | 8 px / 20 px from a stalled player |
| Boarders | 2-4; boarding timer 5:00 |
| Hold | 10x6; loss per D7 |

## 3. Decisions (owner confirms at plan review; defaults are what gets built)

Unanswered since rev 3 (asked on #161, 2026-11-14). Still open:

- **D1 What fills the hold.** Default: an extract from a raid started at a derelict moves the bag into the hold
  (leftovers stay in the bag); the pouch goes to the stash as today; docking at the hub unloads the hold into the
  stash (leftovers stay in the hold); stash-launched raids (guided, debug) keep extract-to-stash. Follows Q33 and "the
  ship's hold is at risk until you dock". Consequences: your own guns and meds ride in the hold, exposed to the 50%
  loss; the next derelict or boarding after an unbanked raid uses the free pistol kit unless you dock first.
- **D2 Boarding death and the on-foot kit.** Default: a lost boarding is a death for what you carry on foot (bag and
  worn armor drop as a body, pouch kept; Q42 precedent), plus the hold loss. Alternative: hold loss only, kit kept.
- **D3 Boarding timer.** Default 5:00; time out = the boarders give up and you win (Q39 settles the rule).
- **D4 Hull 0 stub.** Default: the hold is emptied, the loadout is kept, you respawn at the hub (stash screen) in the
  same starter shuttle with full hull, shield and fuel. No ship types exist yet (`ShipData` has only the starter), so
  "the bad free shuttle" is the starter; the PR says so.
- **D5 Hub safe zone.** Default: pirates never chase within 300 px of the hub.
- **D6 Repairs.** Default: docking at the hub restores shield and hull free for now (Q33 paid repairs later).
- **D7 How "50% of hold items" counts.** Default: a stack is one item; lose `ceil(stacks x 0.5)` stacks at random (a
  one-stack hold loses it). Alternatives: count units (split stacks), or round down.
- **Deferred:** Q39 "the defender controls its doors" (the shuttle interior has no doors in this slice); the beacon's
  "Pirates answered!" stub stays a stub (a real pirate answering is a follow-up ticket); the heavy weapon.
- **Quit mid-boarding** resolves on next launch as a lost boarding (D2 rule + hold loss), at the hub.
- **D8 Quitting mid-chase.** Default: quitting in space (outside a boarding) is not punished in this slice; the stall
  and the pirates are not saved, so a relaunch puts you where you were with fresh pirates >= 900 px away. Q40's
  "a disconnect in space leaves the ship drifting for 2 minutes" needs the server-owned space sim; it comes with it.
- **D9 Beacon while chased.** Default: unchanged from #160 (works whenever the tank is dry, also mid-chase, and tows
  you to the hub with the hold intact). Alternative: refuse the beacon while a pirate is chasing or you are stalled.
- **D11 Do pirates stall, and can a disabled pirate board?** Default: pirates use the same shield/stall rule (a
  stalled pirate neither thrusts nor fires) and only a pirate that is not stalled can board. Tuning consequence: the
  player's turret (40 DPS) kills a 70 HP pirate in ~1.75 s, so a player who fights back is rarely boarded by one
  pirate; boarding mostly comes from two or more pirates, or from not fighting. Alternative: pirates do not stall,
  or a lower turret DPS (e.g. 6 dmg) so one pirate is a real threat. The owner picks at playtest; T8 covers the
  boarding window either way.
- **D12 After a stall without a boarding.** Default: pirates hold fire on a target whose shield is 0 (they aim to
  disable, not destroy), so the shield regenerates, re-arms and the next fight can stall you again; hull damage comes
  only from shots that land while the shield is up and spill over. Hull 0 stays rare (ticket). Checked by T29.
- **D10 Pirate reset.** Default: pirates respawn every time the space map opens (after a dock, raid, boarding or
  relaunch), so docking resets every encounter. Persistent pirates come with server-owned space (Q38).

## 4. Ordered steps and deliverables

Rebase `feat/161-pirates` onto `origin/main` first. W1 and W2 are independent; W3 needs W2; W4 needs W1-W3; W5 last.

1. **W1 Space combat sim**: new `ship_hull.gd`, `pirate_ship.gd`, `space_combat.gd`; edit `ship_state.gd` (stall in
   both flight schemes, bolt damage, hull in the dict), `sector.gd` (`pirate_anchors()`, `HUB_SAFE_RADIUS`). Tests
   T1-T9, T15a, T27, T29 in `tests/test_pirates.gd`.
2. **W2 Hold and outcomes in Profile**: edit `profile.gd`; `Boarding.hold_loss` (new `boarding.gd`, rule part). Tests
   T10-T14, T15b, T20.
3. **W3 Boarding scene**: `boarding.gd` (scene part), `data/ship/shuttle_interior.txt`; edit `level.gd`, `main.gd`,
   `raid.gd`, `raid_run.gd`, `raid_stats.gd`, `extract_zone.gd` (`closed_label`), `hud.gd` (hint), `scavenger.gd`
   (tint). Tests T16-T19, T25, T26.
4. **W4 SpaceMap wiring**: edit `space_map.gd`; extract-to-hold branch in `Main._on_raid_ended`. Tests T21-T24, T28;
   `tests/capture_pirates.gd`.
5. **W5 Docs and evidence**: `docs/design.md` new section "Overworld slice 3 (#161)" with §2 tuning and §3 decisions;
   update the Persistence bullet (hold), the #201 turret line (bolts now deal damage), the #160 beacon line (still a
   stub). Clear `test-results/`, run build, smoke, suite, capture; commit evidence; rebase on `origin/main` and rerun.

### Declared scope

In: `scripts/overworld/{ship_hull,pirate_ship,space_combat,boarding}.gd` (+ `.uid`),
`scripts/overworld/{ship_state,ship_data,sector,space_map}.gd`, `scripts/meta/profile.gd`, `scripts/main.gd`,
`scripts/raid/{raid,raid_run,raid_stats,extract_zone}.gd`, `scripts/level.gd`, `scripts/hud.gd` (hint only),
`scripts/mob/scavenger.gd` (pirate flag: tint and kill label only), `data/ship/shuttle_interior.txt`, existing
`tests/test_overworld*.gd`, `test_flight.gd`, `test_navmap.gd`, `test_flow.gd` (only to set the 0-pirate hook),
`tests/test_pirates.gd`,
`tests/capture_pirates.gd`, `docs/design.md`, `test-results/`. `scripts/meta/boot.gd` only if the abandoned-boarding
summary needs a different title (T20 calls `Boot.route` read-only). Existing tests edited only where a changed default makes them wrong (state which).

Out: heavy weapon; debris-field ambushes; pirate edge markers; loot from pirates destroyed in space; paid repairs;
ship types and a distinct bad shuttle; a hold grid on the stash screen; the beacon pirate fight; networking or a
server-side space sim; `project.godot`; `hive.conf`; raid balance.

## 5. Verification map

Run surface: **local only**. All headless commands from the repo root. Evidence root `test-results/` (cleared at W5
start). No real external dependency. Earliest checkpoint = the deliverable that unlocks it; any edit to the listed
files invalidates it.

| # | Criterion | Check (in `tests/test_pirates.gd` unless noted) | Expected | Earliest | Invalidated by |
|---|---|---|---|---|---|
| T1 | AC1 spawn | `spawn_pirates` with seeds 1..20 from the hub undock point, both derelict undock points and 100 px from each anchor | always 1-3; none in the safe zone; >= 900 px from the player whenever any anchor allows it; every anchor >= 900 px from every dock (asserted over `Sector.docks()`) | W1 | space_combat, sector |
| T2 | AC1/AC3 chase radius | pirate-to-player 499 / 501 px; then 760 px while chasing | CHASE at 499, ROAM at 501, ROAM again past the 750 px leash | W1 | pirate_ship |
| T3 | AC1 safe zone | player inside 300 px of the hub, pirate 200 px outside the zone edge; 10 s of steps | no CHASE; the pirate never enters the zone | W1 | pirate_ship, sector |
| T4 | AC1 fire | chasing pirate within 260 px, step 1 s | >= 1 pirate shot; none fired out of range; cooldown respected | W1 | pirate_ship, space_combat |
| T5 | AC3 shield/hull | `take_hit(25)` on shield 20 | shield 0, hull -5 | W1 | ship_hull |
| T6 | AC1/AC3 stall (four-jet) | shield to 0; `step_jets(1/60, up=1, ...)` for 1 s; also `step` (rotate_thrust) | `is_stalled`; velocity unchanged by the keys, no assist braking, fuel unchanged, every `jets[j]` 0; turret still fires; the stall ends after `ShipHull.STALL_TIME` (small deltas); a second hit at shield 0 does not re-stall until the shield regenerated above 0 | W1 | ship_hull, ship_state |
| T7 | AC1 turret damage | `ship.tick_turret(fire)` aimed at a pirate on the line, then `combat.step` | the bolt is consumed; pirate shield then hull drop by `TURRET_DAMAGE`; at hull 0 the pirate is removed | W1 | ship_state, space_combat |
| T8 | disable rule | stalled player coasting away at 130 px/s, pirate at rest 260 px behind; 1/60 s ticks | no new pirate shots while stalled; the pirate reaches board range before `STALL_TIME` | W1 | pirate_ship, tuning |
| T9 | AC2 trigger | stalled player, pirate within 20 px | `boarded` emitted exactly once, boarders in 2..4; `can_dock()` false; further steps do nothing. Same tick as a lethal pirate shot: only `ship_lost` is emitted | W1 | space_combat |
| T29 | D12 | stall the player, keep the pirate out of board range (player pinned at a sector edge, pirate leashed), 10 s of steps | no pirate shot fired while the player's shield is 0; the shield regenerates above 0 after `REGEN_DELAY`; a later hit to 0 stalls again; hull loss only from spill | W1 | pirate_ship, ship_hull |
| T27 | D-6 ship dict | `ShipState.from_dict` of a #160 dict without shield/hull; round-trip with values; NaN shield | full / identical / rejected-to-full, the rest of the dict still loads | W1 | ship_state, ship_hull |
| T10 | AC3 hold-loss fraction | `hold_loss` on 10, 5, 1, 0 stacks, seeds 1..20 | (D7 default) 5, 3, 1, 0 lost; lost stacks distinct; the rest untouched; same seed = same result | W2 | boarding, inventory, D7 |
| T11 | AC2 loss applies | `apply_boarding_loss` on a hold of 6 distinct stacks, empty stash | 3 of the 6 reach the stash, the hold is empty, the other 3 exist nowhere; D2 kit rule applied; `ship` is at the hub undock point with `last_dock` hub and full shield/hull, fuel kept; one save; the saved file reflects all of it | W2 | profile |
| T12 | AC2 win keeps hold | `apply_boarding_win` with a bag of 2 stacks and a hold of 4 | hold has the 4 plus the 2; bag empty; pouch moved to the stash | W2 | profile |
| T13 | D-6 save compat | load a v3 file and a `from_dict` dict without `hold`/`boarding_in_progress`; round-trip a filled hold through file and `to_dict/from_dict` | empty hold, false flag, profile otherwise intact; identical stacks after reload | W2 | profile |
| T14 | D1 | `apply_extract_to_hold`, then `unload_hold` into a nearly full stash | bag -> hold; pouch -> stash; hold -> stash, leftovers stay in the hold | W2 | profile |
| T15a | D4 hull 0 sim | player hull to 0 via pirate shots | `ship_lost` emitted once | W1 | space_combat |
| T15b | D4 hull 0 profile | `lose_ship` | hold empty, loadout kept, saved | W2 | profile |
| T20 | quit mid-boarding | profile saved with `boarding_in_progress`, `resolve_abandoned_raid` | same end state as T11 (kit rule, hold loss, rest unloaded, `ship` at the hub undock point), applied once; `abandoned_loss` filled; a second call changes nothing; then `Boot.route` + a new SpaceMap puts the ship at the hub | W2 (+W4 for the SpaceMap step) | profile, boot, space_map |
| T16 | AC2 boarding scene | `Boarding.begin(3, seed)`, instantiate `main.tscn` headless | BOARDING layout, `Level.W/H` 32x9; exactly 3 `Scavenger`s (pirate tint), no other Mob kinds, no Captain/Stalker; no PowerSwitch; `events` null; COCKPIT closed with "BOARDERS ABOARD"; timer 300 | W3 | main, raid, level, boarding |
| T17 | AC2/AC3 win | kill every boarder via `take_damage`; move a body's gun into the bag with `Looting.transfer`; stand in COCKPIT; step past `extract_time` | zone opens after the last kill; outcome EXTRACTED; title "BOARDERS REPELLED", exit line "Boarders repelled at the cockpit", kills listed as "Pirate"; prior hold stacks present; the looted gun in the hold (not stash, not bag); flags cleared; `Boarding.active()` false; `next_scene()` = space and `scene_changer` receives it on continue; debug Shift+R does nothing | W3 | raid, raid_run, raid_stats, main, profile |
| T18 | AC2/AC3 loss | player `take_damage` to death; then instantiate SpaceMap | outcome KIA; D7 count lost from the hold, the rest in the stash; D2 kit rule; `next_scene()` = stash; flags cleared; `Boarding.active()` false; the new SpaceMap's ship is at the hub undock point with full hull and shield | W3+W4 | raid, main, profile, space_map |
| T19 | D3 timeout | `time_left = 0.01`, step twice (resolves one tick late) | outcome EXTRACTED, title "BOARDERS REPELLED", exit line "The boarders gave up", no extract XP, `next_scene()` = space | W3 | raid, raid_run, raid_stats |
| T25 | null guards | boarding scene, `Raid.try_interact()`; with `DebugGate` on, a `debug_event` key event; kill the last boarder (opens the COCKPIT without a switch) | `try_interact` false; nothing happens on the key; no SCRIPT ERROR in output | W3 | raid |
| T26 | mode order | `tutorial_done = false` and `Boarding.begin(2, seed)`; instantiate `main.tscn` | BOARDING layout, not the guided map | W3 | main |
| T21 | AC2 space -> boarding | SpaceMap with `scene_changer`: stall the player, pirate within board range, step | `_went == RAID_SCENE`, `Boarding.active()`; the saved file and `ShipState.snapshot` both have `ship` (shield full, stall cleared), with `raid_in_progress` and `boarding_in_progress`, from one save (save counter); on `ship_lost` the file has an empty hold and the hub ship from one save, and a new SpaceMap puts the ship at the hub undock point with full fuel, shield and hull | W4 | space_map, profile |
| T22 | AC2 win -> space | after a won boarding, instantiate SpaceMap | ship at the exact position where it was boarded (recorded before the scene change, not read back from the snapshot), shield full, hull kept, no pirate within 900 px | W4 | space_map, space_combat |
| T23 | D1 wiring | a raid from a derelict ends EXTRACTED via `Main._on_raid_ended` | items in the hold, not the stash | W4 | main |
| T24 | dock while stalled | stalled ship at the hub | `dock()` false | W4 | space_map |
| T28 | HUD fit + pause | new labels measured against 640x360 (8 px font); open the sector map, step 1 s | every label inside the screen; SHIELD/HULL bars inside x 140-345, y 6-16; `ENGINES STALLED` at y >= 120 and not overlapping the undock hint; nothing new inside `NavMarkers.TEXT_AREA` except the stall text; no pirate moves or fires while the map is open | W4 | space_map |
| AC4a | screenshot | `godot --path . -s tests/capture_pirates.gd` (needs a display, like `capture_flight.gd`) | `test-results/pirates-space/screenshot.png` (pirates, shots, shield/hull bars, stall text) and `test-results/pirates-boarding/screenshot.png` | W4 | space_map, level, data/ship |
| D-1 | build | `godot --headless --path . --import --quit` | exit 0, no `SCRIPT ERROR`/`Parse Error` | each W | any script |
| D-1 | suite | `bash tests/run_all.sh` (TEST_CMD; picks up `test_pirates.gd` automatically; includes `test_overworld*.gd`, `test_flight.gd`, `test_profile.gd`, `test_net_profile.gd`, `test_raid_runs.gd`, `test_raid_summary.gd`) | exit 0; output saved to `test-results/pirates-test-cmd/output.txt` | W5 | anything |
| D-1 | smoke | `godot --headless --path . --quit-after 300` | no script errors; output to `test-results/pirates-smoke/output.txt` | W5 | anything |
| D-5 | server-authority shape | (a) T1-T15a run on `SpaceCombat`/`ShipHull`/`ShipState`/`PirateShip` with no SpaceMap in the tree, T10-T20 on `Profile`/`Boarding`/`Raid`; (b) shell: `grep -nE 'take_hit|\.shield *=|\.hull *=|_stall|stall_left|hold_loss|apply_boarding' scripts/overworld/space_map.gd` | (a) pass; (b) no match (SpaceMap only reads hull state, calls `can_dock()`, `prepare_for_boarding()`, `repair()` and reacts to signals) | W4 | space_map, sim files |
| D-4 | debug gating | `git diff origin/main -- scripts \| grep -n "is_debug_build\|DebugGate\|debug_"` reviewed | every debug key/hint gated | W5 | any script |
| D-2/D-7 | docs | diff of `docs/design.md`; PR body | slice 3 section with tuning and D1-D7 as decided; #201 turret line updated; doors and beacon fight deferred; pirates respawn per map load; hull-0 stub in the PR | W5 | docs |

Fixtures: tests set `Profile.save_path` to `user://test_pirates_tmp.json` and delete it at the end; they reset
`ShipState.snapshot`, `ShipState.raid_from_space`, `Boarding.pending`, `Profile.current` and `get_tree().paused`
before and after each test. Seeds are fixed. "One save" is observed through a save counter: a test-only
`Profile.save_count` (incremented in `save()`, never read by game code) that tests reset and assert.

**Human gate (not a PASS criterion):** owner playtest at human review. Prerequisite: PR open, branch checked out.
Action: `godot --path .`, fly from the hub toward a derelict, fight a pirate, let your shield drop, get boarded, win
once and lose once. Expected: chase and turret feel, a stall you notice (jets dead, ship drifting), a boarding fight
in the shuttle interior, the hold halves on a loss. Post-check: owner comment on the PR; tuning changes become a
follow-up commit.

**Candidate evidence from planning:** none (no check was exercised while planning).

## 6. Risks

- Merge conflicts with #267/#268/#269 in `raid.gd`, `raid_run.gd`, `main.gd`: rebase right before starting and before
  the PR; rerun the full suite after each rebase. If #268 replaces `Main._on_raid_ended` with a result sink, move the
  boarding and extract-to-hold branches onto it unchanged in behaviour and record a `[SCOPE CHANGE]`.
- A four-jet ship stalled at top speed coasts with no drag; if T8 fails at the tuned close-in speed, raise
  `CLOSE_IN_SPEED`, never lengthen the stall past the boarding window silently (record the change in design.md).
- `Raid` assumes a power switch and an assembled map; boarding mode must not create the switch at (0, 0).
- Boarding with an empty bag must issue the free kit (`Profile.begin_raid()` before the scene change), or the player
  is unarmed.
- Static state (`ShipState.snapshot`, `raid_from_space`, `Boarding.pending`, `Level.W/H`) leaks between tests.
- The result screen pauses the tree; tests that step after an outcome must unpause.

## 7. Red-team record

Cycle 1 (rev 1): **FAIL**, applied in rev 2 (lost boarding reappeared at the boarding spot; bag and pouch after a win
undefined; unguarded `power_switch.try_flip()`; item counting raised to D7; `Boarding.finish()` placement; mode order
vs the guided raid).

Cycle 2 (rev 2): **FAIL**, applied in rev 3 (route and Shift+R read `Boarding.pending` after `finish()`; no route
seam; T6 constant; spawn anchors; `unload_hold()` call site; T19 timeout; COCKPIT label; radii; TEST_CMD placement;
close-in accel).

Rev 4 is a re-base onto `15f9b1b` (§0), reviewed as a new draft.

Cycle 3 (fresh reviewer, rev 4): **FAIL**. Confirmed on the base: hold load safety, intent whitelist, no-drag stall
maths (~3 s to board range), result-screen unpause, timeout and route seams. Applied in rev 4.1:
- B1 abandoned loss left the ship at the boarding spot (rewrite was in Main, after the save): the hub rewrite of
  `Profile.ship` moved inside `apply_boarding_loss` before its one save; T11/T20 assert the ship and the relaunch.
- W1 HUD bars inside the edge-marker band: moved to the fuel row (x 140-345, y 6-16); stall text to y 140; T28.
- W2 `events.force` / `events.restore_power` unguarded: guards added; T25 presses the debug event key.
- W3 `boarded` and `ship_lost` in one tick: single outcome latch, `ship_lost` wins; T9.
- W4 anchor (2000, 400) was 671 px from derelict_a: moved to (1700, 300); T1 asserts anchor-to-dock >= 900 px.
- W5 D-5 unproved: D-5 row added; `can_dock()` moved into SpaceCombat.
- W6 quit/beacon/reset escapes raised as owner decisions D8-D10.
- W7 crash gaps: boarding start writes ship + both flags in one save; `lose_ship(ship_dict)` one save; T21.
- Minor: boarding exit line and "Pirate" kill label; neutral loss title; interior width deliberate; shield/hull/hold
  in `ShipData.starter()`; duration set before `raid.gd:110`; 0-pirate test hook for existing overworld tests;
  stalled pirates hold fire; `_stall_armed` after load.

Cycle 4 (fresh reviewer, rev 4.1): **FAIL**. Confirmed the cycle-3 fixes, line numbers, HUD geometry, anchor
distances, T8 maths, hold load and intent safety. Applied in rev 4.2 (**not re-reviewed**; the planner stopped after
two failed cycles in this run, per the skill):
- B1 `ShipState.snapshot` was never refreshed on hull 0, boarding start or win, so the ship reappeared at the last
  dock: snapshot rule (every `Profile.ship` write also sets the snapshot); T21 relaunch after hull 0; T22 exact spot.
- W1 pirate stall symmetry, disabled-pirate boarding and turret DPS raised as D11. W2 post-stall hull kill: D12
  default "hold fire at shield 0" + T29. W3 SpaceMap hull writes moved behind `prepare_for_boarding()` / `repair()`;
  D-5 grep widened and written for a shell. W4 lost hold stacks shown via `ShipState.last_notice` on the stash screen.
  W5 timeout text is the exit line, branch before the empty-name return. W6 `Profile.save_count` seam.
- Not applied (minor, for implementation): `persist()` also runs on waypoint toggles; minimap draws a POWER marker
  from `power_switch_pos` when fog is off (`minimap.gd:166-169`, outside scope: set `power_switch_pos` to an
  off-map sentinel or accept); T16 should assert `RoomChunk.errors()` empty and the 216 px vertical void is
  deliberate; T12 should use non-stacking items; stall text must be added before `_nav_map` and hidden under the tow
  panel; `test_raid_summary.gd` joins the 0-pirate hook list; "no extract XP in boarding" and the lit interior are
  stated defaults the owner can change.
