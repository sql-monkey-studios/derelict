# Technical plan: #363 Net: reconnect to a held avatar within 2 minutes of a disconnect (Q23)

Status: **draft, unapproved** (rev 2). Red team: required by `docs/agents/planning.md` (the ticket is `conflict-risk`
and the plan changes networking/server authority). Rev 1 was red-teamed once: REVISE, one blocking finding (F1, the
seq reset replays N12 spread rolls) and seven non-blocking ones (F2-F8). Rev 2 folds all eight in (section 9).

Work package: `tkneeland/derelict#363` (p2, `conflict-risk`, `needs-plan`, `ready-for-agent`, assigned to schans2).
Triagemaster order on the ticket: plan now, **implement only after #364 merges** (both edit `net_raid.gd` and
`tests/test_net_raid_rules.gd`).

Planning base: `origin/main` @ 0475981 (planning started at d583efc). Plan branch `plan/363-reconnect` (this file only). Implementation: one
repository, one deliverable chain, one PR; `project.godot` untouched (no hive HOT_FILE).

## 1. Intent and contract

The fixed contract is issue #363 (not restated). Criteria as referenced below:

- **AC1 Reattach**: a peer that disconnected mid-raid and logs in again with the same player id within 120 s gets its
  existing avatar back (same hp, loadout, position), not `in_use`; it receives `raid_info` and snapshots as on a first
  join.
- **AC2 Authority**: identity only from the validated login; the client states nothing about its old avatar. A
  reconnect for an avatar that already died, extracted or was settled is refused `played`.
- **AC3 Window lapse**: after 120 s with no reconnect the avatar stays held as today (KIA at raid end through
  `RaidRun.end_disconnected`).
- **AC4 Double login**: a second connection for an id whose peer is still connected stays `in_use`.
- **AC5 Tests + docs**: headless net-harness tests for inside the window, after the window, after death, double login;
  `docs/design.md` "Disconnect" paragraph updated in the same PR (remove "No reconnect").
- **DoD (repository policy)**:
  - D1 build, smoke and `bash tests/run_all.sh` pass (no `SCRIPT ERROR|Parse Error|FAIL:` lines).
  - D2 `docs/design.md` updated in the same PR (confirmed team policy), every "no reconnect" statement included.
  - D3 evidence committed under `test-results/` (root cleared first, testing.md).
  - D4 server authority: no client field decides the reattach; nothing new is trusted from a client.
  - D5 no debug-only input or HUD hint added (none needed; the only test seam is a server-side field tests set).

## 2. Decisions resolved in this plan

| # | Decision | Value | Why |
|---|---|---|---|
| P1 | How a new connection takes over the held avatar | **Link alias**: the avatar keeps its entity id (the peer id it first joined with: `Peer.id`, every snapshot entry, GONE, bullet shooter id, intent order, every `.bind(id)`); a new field `Peer.net_id` holds the current transport (ENet) peer id, and `NetServer.links` maps transport id -> entity id for live links. Only the 5 transport boundaries translate (section 4). | Re-keying `server.peers` to the new ENet id would mean rebinding 8 signal connections (`spread_provider`, `projectile_spawned`, `grenade_thrown`, `damaged`, `died`, `items_used`, the Looting watches), rewriting other viewers' `known`, `_live` shooters and `_thrown`, and would show every other client a GONE plus a new puppet. The alias touches none of that and other clients see nothing change. |
| P2 | What the reconnecting client is told as its id | `raid_info[2]` = the entity id (unchanged shape). | `NetClient` compares shooter ids with `raid.my_id` (own cosmetic bullets) and the snapshot never lists the viewer itself, so the client must use the entity id. The client never sends an id, so this trusts nothing. |
| P3 | Window clock | `NetRaid.RECONNECT_WINDOW_SEC := 120.0`, measured in server ticks: `Peer.disconnected_tick` = `server.tick` at the drop; reattachable while `server.tick - disconnected_tick <= RECONNECT_WINDOW_SEC * Engine.physics_ticks_per_second` (inclusive). Each new drop starts a new window. | Server ticks are the server's game time (the raid clock steps with them); no wall clock read, deterministic in tests. |
| P4 | Refusal after the window | `played` ("You already played this raid. Join the next one."). Not `in_use`. | `in_use` says "already connected", which is false for a held avatar whose link is gone; `played` is true (its run is lost, KIA at raid end). AC4 scopes `in_use` to a still-connected peer. |
| P5 | Check order in `_on_peer_packet` after the player id is known | (1) a peer with that id whose link is live -> `in_use`; (2) a held peer (`disconnected`) with that id: the raid over / clock out, or not reattachable (P6) -> `played`; else reattach; (3) `_had_run` -> `played`; (4) raid over / clock out -> `raid_over`; (5) a first join whose transport id is already an entity id in `server.peers` (ENet reissued a held avatar's id) -> `in_use` (retryable: the next connection gets another id); (6) first join as today. | `in_use` stays first (AC4). `played` stays ahead of `raid_over`, as today (net_raid.gd:453-458), so a settled player still hears `played` after the clock ends (AC2 "refused as today"). No reattach once the clock is out (the held run is about to end KIA). (5) keeps `add_peer` from overwriting a held Peer (red team F4). |
| P6 | Reattachable | `p.disconnected and p.in_raid and not p.kia and not p.extracted and not p.run.is_over()` and inside the window. | Covers "died, extracted or settled" (AC2), including a death on this tick that is not settled yet (`run.is_over()` / `kia`). |
| P7 | Profile on reattach | Reuse the open `p.profile`; the reattach path makes **no per-join profile mutation**: no `profiles.open`, `resolve_abandoned_raid`, `mark_raid_started`, nor anything #364 adds at the join (for example a `last_rooms` read or write, or counting the player as a joiner for the room choice). Push it (`push_profile`) after `raid_info`, as a first join does. | `resolve_abandoned_raid` would treat the live raid as abandoned and clear the loadout (the avatar's bag). A reattach is the same run, not a new join. |
| P8 | Link state reset on reattach (`NetServer.reattach`) | `net_id` = new id, `links` updated; `disconnected = false`, `remote = true`, `run.progress_frozen = false`; input state reset: `roll_base += highest_received` (P15) **before** `buffer` cleared, `highest_received = 0`, `ack = 0`, `idle_ticks = 0`, `empty_streak = 0`, `held` neutral, `current_seq = 0`; viewer state reset: `known`, `known_bullets`, `known_mobs`, `known_bodies`, `known_containers`, `known_doors` cleared, `contents_open = 0`, `own_last = []`, `own_dirty = true`, `busy_last = 0`; the Looting session closes its container and bag (`_leave_container`, `_leave_bag`; the hand was released at the drop); `raid_queue` cleared. NetRaid erases `_state_n` / `_state_zone` for the entity. Avatar, hp, inventory, armor, pouch, run, loan records, body and kill credit untouched. | A new client's input seq restarts at 1: a stale `highest_received` would drop every frame for as long as the old session ran, and a stale `ack` would confuse its reconciliation. A fresh client has no puppets, views or mirrors, so it must get full state and no GONE for things it never saw. `progress_frozen` left true would make the player unable to extract. |
| P9 | Drop of a link | `_on_peer_disconnected(net)` translates through `links` and erases that link at once (held or removed). A drop for a transport id with no link (unaccepted, validating, refused, or a stale link) touches no avatar. | A later connection that ENet happens to give the same numeric id can never act for the held avatar. |
| P10 | Ingress for unknown links | `_on_peer_packet` treats a packet as an intent only when `links` has the sender; `_net_input` passes `links[sender]` and drops the frame (counted `ignored`) when there is none. | Today `_on_peer_packet` checks `server.peers.has(id)` (an entity id): with held avatars that would let a new connection whose ENet id equals a held entity id skip the hello. |
| P11 | Protocol version | **No bump** (stays 14). | No message shape changes: the hello, `raid_info`, snapshots and events are the same. A v14 client reconnects with its normal join. |
| P12 | Stale link (client crashed, ENet has not timed out yet); full server | A stale link stays `in_use` until ENet reports the drop; the player retries. A held avatar does not hold an ENet slot (`create_server(port, MAX_PEERS)` counts live links), so a full server can keep its owner from reconnecting (existing behaviour). Both documented in design.md; no change to ENet timeouts or the peer cap here. | AC4 requires `in_use` while the server sees the peer connected; it cannot tell a dead link from a live one. Lowering the server's ENet peer timeout or reserving held slots are possible follow-ups (not filed by this plan). |
| P13 | Client code | No change expected in `net_client.gd`: the reconnecting client is a fresh `NetRaid` that joins as on a first join (its predicted avatar spawns at the level spawn and the first snapshot's own move state snaps it to the server's position; OWN, CONTENTS, RAID_STATE and the profile push follow). Touch it only if the reconnect test proves a client gap; record it in `[SCOPE CHANGE]` if so. | Keeps the change server-side. |
| P15 | N12 spread across a reattach (red team F1) | New `Peer.roll_base := 0`. `_spread_offset` rolls `spread_roll(raid_seed, _salt, id, p.roll_base + p.current_seq)`. A reattach adds the old session's `highest_received` to `roll_base` before resetting it (P8), so no (entity id, roll seq) pair repeats across sessions. The `BULLET_SPAWN` seq, the snapshot `ack` and the input seq stay `current_seq` (the client's cosmetic matching and reconciliation unchanged). design.md N12 says so. | Without it a fresh client restarts at seq 1 under the same entity id and gets the first session's rolls again; it can derive each roll from its own shots' spawn velocities and pre-cancel the spread with its aim, which N12's salt exists to prevent. Seqs at or below `highest_received` are the only ones that could have been rolled, so the sum never overlaps. |
| P14 | Test placement | New `tests/test_net_reconnect.gd` on `tests/net_harness.gd` for AC1-AC4 plus the unit checks; the existing no-reconnect assertions in `test_net_raid_rules.gd`, `test_net_profile.gd` and the Steam path in `test_net_auth.gd` are updated (section 6). | The ticket's "Touches" names `test_net_raid_rules.gd` and `test_net_auth.gd`; that file already runs ~260 s on a shared fixture, so the new scenarios get their own file (run_all.sh picks it up). |

## 3. Affected areas

- `scripts/net/net_server.gd`: `Peer.net_id`, `Peer.disconnected_tick`, `Peer.roll_base` and `_spread_offset` (P15); `links` (transport id -> entity id),
  `entity_of(net_id) -> int` (0 when none); `add_peer` sets `net_id = id` and `links[id] = id`; `remove_peer` erases
  the peer's link; new `reattach(id: int, net_id: int)` (P8 state reset, minus the NetRaid-owned `_state_*`); comment on
  `Peer.disconnected` updated; `receive` unchanged (it is called with entity ids).
- `scripts/net/net_raid.gd`: `RECONNECT_WINDOW_SEC`; `_on_peer_packet` (P5, P10, the reattach branch); a small
  `_reattachable(p) -> bool` (P3, P6); `_on_peer_disconnected` (P9, sets `disconnected_tick`, erases the link); `_send`
  (rpc_id to `p.net_id`); `_net_input` (P10); header and Q23 comments ("minus reconnect" goes).
- `tests/test_net_reconnect.gd` (new), `tests/test_net_raid_rules.gd`, `tests/test_net_profile.gd`,
  `tests/test_net_auth.gd`; `tests/test_net.gd` comment only (line 775, "Q23 minus reconnect").
- `docs/design.md`: Networking "Gone" bullet, "N12 Spread" (P15), "Disconnect (the Q23 record, minus reconnect)"
  (reattach rule, window, P12 limits), "One run per player per raid", Login "Failure" (code meanings, P4, P5 (5)),
  Profile "Disconnect mid-raid (#268, the Q23 record)".

Out of scope: `scripts/net/net_client.gd` (P13), `NetAuth` codes and messages (no new code), ENet timeouts (P12),
any menu "Rejoin" button, the immediate-supersede of a stale link, `project.godot`.

## 4. Transport boundaries (the only places a transport id appears)

| Place | Today | After |
|---|---|---|
| `_on_peer_connected(id)`, `_unthrottle(id)`, `_unaccepted`, `_validating`, `_refuse_peer(id)`, `_end_process` | transport id | unchanged (transport id) |
| `_on_peer_packet(id, ...)` | `server.peers.has(id)` -> intent | `server.entity_of(id)` != 0 -> `_on_intent_packet(entity, ...)`; else the hello path |
| `_net_input` | `server.receive(get_remote_sender_id(), ...)` | `var e := server.entity_of(sender)`; `e == 0` -> `server.ignored += 1`; else `server.receive(e, ...)` |
| `_send(id, ...)` (entity id) | `rpc_id(id, ...)` | `rpc_id(p.net_id if p != null else id, ...)` |
| `_on_peer_disconnected(id)` | `server.peers.get(id)` | `server.peers.get(server.entity_of(id))`, link erased |

Existing tests call `S._on_peer_packet(a_id, ...)` and `server.receive(id, ...)` with first-join ids; a first join
has `net_id == id`, so they keep working.

Egress the other way round: a first join still keys its avatar and Peer by its transport id (`_spawn_avatar(id)`,
`server.add_peer(id)`). ENet only avoids the ids of live links, so it may reissue a held avatar's id; P5 (5) refuses
that join (`in_use`) instead of letting `add_peer` overwrite the held Peer.

## 5. Ordered steps

Start only after #364 has merged: rebase `plan/363-reconnect` (or branch `feat/363-reconnect` from the new
`origin/main` and carry this file over), rerun the build check, and re-read `_on_peer_packet`, `_build_level` and the
raid_info `_send` call for #364's edits (if #364 bumped `PROTOCOL_VERSION`, P11 still holds: this ticket adds no bump).
Also find every per-join profile read or write #364 added to the first-join path and keep it off the reattach path
(P7).

1. **NetServer link alias** (`net_server.gd`): `net_id`, `disconnected_tick`, `roll_base` (P15, `_spread_offset`),
   `links`, `entity_of`, the `add_peer` / `remove_peer` link bookkeeping, `reattach` (P8). Checkpoint: build + `tests/test_net.gd` (S2 harness, peers added
   both ways) green.
2. **NetRaid boundaries** (`net_raid.gd`): `_send`, `_net_input`, `_on_peer_packet` intent routing, `_on_peer_disconnected`
   (P9: erase the link, stamp `disconnected_tick`). No behaviour change yet. Checkpoint: build +
   `tests/test_net_loot.gd` (calls `_on_peer_packet` directly) + `tests/test_net_raid_rules.gd` still green.
3. **Reattach rule** (`net_raid.gd`): `RECONNECT_WINDOW_SEC`, `_reattachable`, the P5 order in `_on_peer_packet`; the
   reattach branch: `server.reattach(entity, id)`, erase `_state_n` / `_state_zone`, log `NET: peer %d reattached to
   its avatar` (no player id or credential in the line), `_send(entity, &"raid_info", [PROTOCOL_VERSION, seed,
   entity, server.tick, room_ids, token, time_left])`, `push_profile(entity)`. No `profiles.open`, no `_spawn_avatar`,
   no `add_peer`, no loan setup, no `_had_run` change (P7).
4. **Tests** (section 6): new `tests/test_net_reconnect.gd`; update the three existing files.
5. **Docs** (`docs/design.md`, the section 3 list) and code comments.
6. **Verify** (section 7) and commit evidence.

## 6. Tests

### New: `tests/test_net_reconnect.gd` (NetHarness, `H.start(SEED, true)`, no mobs, watchdog <= 120 s)

Units (no network):

- U1 window boundary: with `W := int(NetRaid.RECONNECT_WINDOW_SEC * Engine.physics_ticks_per_second)`, a `Peer` held
  at tick T is reattachable at `T + W` and not at `T + W + 1`.
- U2 `_reattachable` is false for a held peer that is `kia`, `extracted`, not `in_raid`, or whose `run.is_over()`
  (each alone), and true for a fresh held one.
- U3 N12 across a reattach (P15): for one Peer, the roll `_spread_offset` uses at `current_seq = k` differs before and
  after `reattach` when the old session's `highest_received >= k` (roll seq `k` vs `roll_base + k`), and `roll_base`
  grows by the old `highest_received` on each reattach.

Scenarios (real ENet on 127.0.0.1):

- R1 reattach inside the window (AC1, AC2, D4): fixture: A at a distinctive spot (`_place` as in
  test_net_raid_rules), A's hp lowered by server damage to a known value, one known stack placed in A's bag. Record the
  avatar node, its position, hp, bag uids, `profile`, and that B's client draws A (`B.client.puppets.has(a_id)`). A
  closes its link; wait for `disconnected`. A2 = `H.branch("A2")` with `config["dev_login"] = "t_a"` joins. Check:
  `A2.my_id == a_id`; `S.server.peers.size()` unchanged and `S.avatars_node` child count unchanged; the same avatar
  node; hp, bag uids, armor uids, pouch uids, the loan records (`loaned`, `loaner`) and position (within 0.5 px)
  unchanged; the first OWN A2 receives mirrors that bag, pouch and armor (the `own_last` / `own_dirty` reset); the same `Profile` object and the saved file's loadout
  unchanged (P7); `A2.client != null` (raid_info), snapshots arrive (`snapshots_seen > 0`), own state (`own_tick >= 0`)
  and the profile push (`A2.profile != null`); `disconnected == false`, `remote == true`,
  `run.progress_frozen == false`; A2's `input_override.move_x = 1.0` moves the server avatar within 30 ticks (the seq
  reset, P8); B never got a GONE for `a_id` across the drop and reattach (outbox or `B.client.puppets` stayed).
- R2 identity from the login only (AC2): while A is held again (A2 closes), a login as another id (`t_x`) gets a new
  avatar with a new entity id and A's held avatar is untouched (still `disconnected`, same position). The hello format
  is unchanged (no field names an avatar): checked by `decode_hello` returning the same 4 fields.
- R3 a second drop opens a new window: A3 (`t_a`) reattaches to the same avatar after the second drop; the old
  transport ids map to nothing (`S.server.entity_of(old) == 0`).
- R4 double login (AC4): while A3 is connected, A4 (`t_a`) is refused `in_use`; A3 keeps its avatar and its link.
- R5 after the window (AC3, P4): B closes; rewind B's `disconnected_tick` by `W + 1` ticks; B2 (`t_b`) is refused
  `played`, gets no `raid_info` and no profile; B's avatar stays held (`disconnected`, in the world, damageable, `run`
  open). KIA at raid end for a lapsed window is proved in test_net_raid_rules S6.2 (E, below).
- R6 after death (AC2): C joins, closes, is killed by server damage (`take_damage`), its KIA result settles and the
  peer goes; C2 (`t_c`) is refused `played`.
- R7 ENet id reuse (P5 (5)): calling the first-join path with a transport id that is already a held entity id (drive
  `_on_peer_packet` with a valid dev hello under that id, as tests already call `_on_peer_packet` directly; put the id
  in `S._unaccepted` first, as `_on_peer_connected` would) refuses it `in_use` and leaves the held Peer, its avatar and
  its bindings untouched. If `_refuse_peer`'s `send_bytes` to an id with no live link prints an engine error, factor the
  P5 (5) guard into a helper and unit-test the helper instead of driving the packet path.

### Updated existing tests

- `tests/test_net_raid_rules.gd` S6.3 (`scenario_disconnect_kill`, the `dup` block near line 388): C is held and a
  same-id login would now reattach. Before the `dup` login, rewind `pc.disconnected_tick` past the window; expect
  `played` (was `in_use`, "no reconnect (#156)"); C stays held, so the kill, body and T1 checks run as before. Header
  comment line for S6.3 updated.
- `tests/test_net_raid_rules.gd` S6.2 (`scenario_clock`), AC3 (red team F3): `RAID_SEC` is 80 s, so E is still inside
  its window when the clock ends. Before the clock runs out, rewind `pe.disconnected_tick` past the window, so the
  existing "the disconnected E, still standing, counts as KIA (not MIA)" check proves KIA via `end_disconnected` for a
  lapsed window. Add one check after the clock: a settled id (C, `t_c`) logging in then is still refused `played`, not
  `raid_over` (P5 order, red team F2), beside the existing T4 `raid_over` check for a never-joined id.
- `tests/test_net_profile.gd` `scenario_disconnect_mia` (near line 447): D (same id) now reattaches. Expect D accepted
  onto the same avatar, `D.profile` holding the rifle, and the saved loadout still holding it (no abandoned-raid wipe,
  P7). Then D closes, the server sees the drop, and the kill / KIA / `played` checks continue as before.
- `tests/test_net_auth.gd` (c) Steam: add a held-avatar reconnect over the stubbed Steam path: `a2` (TICKET_A2, the
  same account) joins, disconnects; a `TICKET_BAD` login is refused `invalid_ticket` and the held avatar is untouched;
  a TICKET_A1 login (same account) reattaches to the same avatar (the `await` validation path). Keep the existing
  `in_use` and `played` checks. Update the scenario list in the file header. The file's `WATCHDOG_SEC` is 60 s: time
  the file after the change and raise the watchdog if the run takes more than half of it.
- `tests/test_net.gd` line 775: comment wording only.

## 7. Verification map

Run surface: **local only**. Real dependency: ENet over 127.0.0.1 in process (the repo's standard net seam); no external
service, no fixture outside `user://test_net_harness_profiles` (the harness wipes it) and the existing test profile
paths each test file already cleans up. No human gate. Evidence root `test-results/` cleared once before capture.

| Criterion | Command | Expected | Evidence | Earliest checkpoint | Invalidated by |
|---|---|---|---|---|---|
| AC1 | `godot --headless --path . -s tests/test_net_reconnect.gd` | R1, R3 PASS lines, exit 0 | `test-results/test_net_reconnect/output.txt` | step 4 | any edit to `net_raid.gd`, `net_server.gd`, `net_harness.gd`, the new test |
| AC2 | same file (U2, U3, R2, R6, R7) + `godot --headless --path . -s tests/test_net_auth.gd` + test_net_raid_rules S6.2 (settled id after the clock: `played`) | PASS, exit 0 | `test-results/test_net_reconnect/output.txt`, `test-results/test_net_auth/output.txt`, `test-results/test_net_raid_rules/output.txt` | step 4 | same, plus `net_auth.gd` |
| AC3 | same file (U1, R5) + `godot --headless --path . -s tests/test_net_raid_rules.gd` (S6.2: E, window lapsed, KIA via `end_disconnected`; S6.3: `played` after the window) | PASS, exit 0 | `.../test_net_reconnect/output.txt`, `test-results/test_net_raid_rules/output.txt` | step 4 | same, plus `raid.gd`, `raid_run.gd` |
| AC4 | same file (R4) + test_net_auth (b), (c) `in_use` | PASS | as above | step 4 | same |
| AC5 tests | `bash tests/run_all.sh --list` lists `test_net_reconnect.gd` | listed | `test-results/run_all/list.txt` | step 4 | test file rename |
| AC5 docs / D2 | `grep -n -i "no reconnect\|minus reconnect" docs/design.md scripts/net tests; echo "exit=$?"` | no match, `exit=1` | `test-results/docs_grep/output.txt` | step 5 | any later doc or comment edit |
| D1 build | `godot --headless --path . --import --quit` | exit 0, no `SCRIPT ERROR\|Parse Error` | `test-results/build/output.txt` | step 1 | any script edit |
| D1 smoke | `godot --headless --path . --quit-after 300` | exit 0, no script errors | `test-results/smoke/output.txt` | step 6 | any script edit |
| D1 unit | `bash tests/run_all.sh` | exit 0, no `SCRIPT ERROR\|Parse Error\|FAIL:` | `test-results/run_all/output.txt` | step 6 (integrated) | any edit |
| D1 flake | `bash tests/flake_hunt.sh net_reconnect 10 1` | `net_reconnect: 0/10 failed` | `test-results/flake_hunt/output.txt` | step 6 | any edit to the test or net code |
| D4 | runtime part: R2, R7, U3 above. Review part (not captured PASS evidence): the reattach keys only on the validated `player_id`; no new client-read field; `_on_peer_packet` / `_net_input` go through `links`; `_spread_offset` uses `roll_base + current_seq` | holds | tests: as above; review: the `[AI CODE REVIEW]` record on the ticket | step 6 | any edit to the boundaries or `_spread_offset` |

`flake_hunt` parallel load stays 1 (the harness saves profiles under `user://`). Run Godot jobs one at a time on the
RAM-limited machine.

Candidate evidence from planning: none. Every check depends on the code this plan changes, so nothing run at
d583efc would survive the implementation.

## 8. Risks

- **#364 conflict**: same files (`net_raid.gd`, `test_net_raid_rules.gd`, `design.md` Networking). Mitigation: start
  after it merges (triagemaster order); rebase and re-read the hunks named in section 5.
- **Missed transport boundary**: a call site that uses an entity id as a transport id (or the reverse) would work for
  every first join and fail only after a reattach. Mitigation: section 4 is the complete list from
  `grep rpc_id|send_bytes|disconnect_peer|get_peers|get_remote_sender_id|get_peer(` over `scripts/` at d583efc; R1's
  movement and snapshot checks fail on any miss in `_send` or `_net_input`.
- **Stale ENet link** (P12): a crashed client may see `in_use` until ENet times out. Documented; not fixed here.
- **Settle race**: a held avatar killed on the tick a reconnect arrives: P6 refuses on `kia` / `run.is_over()` before
  settle, U2 covers it.
- **N12 replay** (P15): any future code that rolls on `current_seq` alone for a server avatar would reopen it; the
  design.md N12 note names `roll_base`.

## 9. Revision log

- **Rev 2** (red team of rev 1: REVISE).
  - F1 (blocking): the seq reset let a reconnecting client replay its first session's N12 spread rolls and pre-cancel
    them. Fixed by P15 (`roll_base`), U3, design.md N12.
  - F2: P5 put `raid_over` ahead of `played`, changing the code a settled player hears after the clock. Order fixed;
    S6.2 check added.
  - F3: AC3 was not exercised for a lapsed window (E is inside its window at an 80 s clock). S6.2 now rewinds E's
    window; map row updated.
  - F4: ENet may reissue a held entity id to a first join, and `add_peer` would overwrite the held Peer. P5 (5), R7,
    section 4 note.
  - F5: R1 now checks armor, pouch, the loan records and the first OWN.
  - F6: the docs grep is captured under `test-results/docs_grep/`; the review part of D4 is not cited as captured
    evidence.
  - F7: P7 and section 5 cover any per-join profile mutation #364 adds.
  - F8: U1 uses the P3 formula; test_net_auth watchdog to be measured; full-server limit noted in P12.
- **Rev 1**: first draft.
