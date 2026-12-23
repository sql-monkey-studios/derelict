# Technical plan: #380 Weapon attachments: muzzle/optic/mag slots, stay on the gun, swap mid-raid

Status: **approved by /atlas-implement and built** (rev 1; O1-O8 built as their defaults, except O2: pad removal was built too, per the team rule to finish known gaps). Red team: not run. `docs/agents/planning.md` has two rules that disagree here.
Its confirmed team-policy row for `needs-plan` tickets (hive.md rule 14) says to run `/atlas-red-team` only when the
owner asks. Its generic "Red-team policy" line requires a review for plans that change save data or networking, and
this plan changes both. Confirmed team policy wins, so the review is the owner's call (see section 9).
**Implementation needs the owner to accept or override O1-O8 (section 8).** Each has a default, so the owner can
accept them all with one word.

Work package: `tkneeland/derelict#380` (p2, `enhancement`, `needs-plan`, `ready-for-agent`, assigned to agage-JG).
Parents: #77 (Crafting) and #74 (Economy). Source: owner grill rounds 20-23 (Q61, Q65, Q71, Q72, Q74). Blueprint
format from #378, which has merged (PR #388), so this ticket adds the three attachment blueprints (comment on #380 by
schans2).

Planning base: `origin/main` @ cb8aed3. Branch `feat/380-attachments`. One repository. Three deliverables in a chain
(D1, then D2 and D3 in parallel, see section 4). Worker worktrees go under `.claude/worktrees/380/`. No integration
worktree is needed: D2 and D3 touch separate files apart from `docs/design.md`, which the orchestrator merges. The
plan does not touch `project.godot` (no new input action, no autoload), so the ticket is not `conflict-risk`.

## 1. Intent and contract

The fixed contract is issue #380 (not restated here). Its criteria are referenced below as:

- **AC1 Slot rules**: a test shows a pistol can't take an optic. More generally, every gun accepts only its own slots,
  and each slot takes only attachments made for it.
- **AC2 Stat effects**: a test for each attachment: the suppressor (quieter for mob hearing, plus a small cost), the
  scope (longer aim reach) and the extended mag (bigger magazine, slightly slower reload).
- **AC3 Persistence**: tests show attachments stay on the gun through stash moves, drops, death and looting.
- **AC4 Swap timing**: a test shows a swap blocks firing for its duration (about 3 s).
- **AC5 No durability**: a test shows attachments never wear.
- **AC6 Smoke**: the smoke run is clean.
- **AC7 Fonts**: every UI font size is a multiple of 8.
- **AC8 Server intent** (from the "What" list): online, a swap is a raid intent that the server validates.
- **AC9 Sources** (from the "What" list): attachments drop as raid loot, can be crafted from blueprints (three
  `Blueprints.DEFS` entries, per the #378 comment) and are sold by the trader at a higher tier.
- **DoD (repository policy)**:
  - DoD1: build, smoke and `bash tests/run_all.sh` all pass, with no `SCRIPT ERROR|Parse Error|FAIL:` line anywhere in
    their output.
  - DoD2: `docs/design.md` is updated in the same PR (confirmed team policy).
  - DoD3: evidence is committed under `test-results/`. Clear that root first (testing.md). Screenshots are needed,
    because the new bag and stash boxes are visual state.
  - DoD4: server authority. The client sends input only. The server applies the swap, decides when it ends, and works
    out the stats. It also decides what a suppressed shot lets mobs hear and how far the scope extends sight for
    interest management (see the N13 risk in section 7).
  - DoD5: no debug-only input or HUD text is added. Anything like that would have to sit behind `OS.is_debug_build()`
    (via `DebugGate`).
  - DoD6: duplication safety and old saves. Each attachment has exactly one owner: a grid cell or a gun, never both.
    Saves without an `att` field still load, with no version bump.

## 2. Decisions resolved in this plan (all tuning lives in one table, `Attachments.DEFS`)

| Item id | Name | Slot | Size, kg, value | Effect while mounted | Trader | Blueprint (rarity, value, recipe) |
|---|---|---|---|---|---|---|
| `ext_mag` | Extended Mag | `mag` | 1x1, 0.3, 200 | magazine x1.5 rounded up (pistol 18, SMG 45, rifle 8); reload x1.15 | Lvl 5 | `bp_ext_mag` rare, 250, 7 scrap |
| `scope` | Scope | `optic` | 1x1, 0.3, 250 | camera look-ahead 0.22 -> 0.40, cap 80 -> 160 px; pad aim radius 80 -> 140 | Lvl 6 | `bp_scope` rare, 300, 9 scrap |
| `suppressor` | Suppressor | `muzzle` | 1x1, 0.4, 350 | mobs hear the shot at x0.5 range (scavenger 240, stalker 280, moth 200); damage x0.9; the shooter's own shot sound -8 dB | Lvl 7 | `bp_suppressor` rare, 400, 12 scrap |

- **Gun slots** (`ItemDef.attach_slots`): pistol `[muzzle, mag]`; SMG and rifle `[muzzle, optic, mag]`. Slot names are
  `&"muzzle"`, `&"optic"`, `&"mag"`.
- **Balance check.** Every recipe passes the Workbench rule `0.4 x input < output <= input`: ext mag 84 < 200 <= 210,
  scope 108 < 250 <= 270, suppressor 144 < 350 <= 360. Each recipe uses scrap only. A recipe that used alien alloy
  would salvage back 1 alloy (600 cr) from an item worth less, which breaks the salvage "never more value" rule that
  `tests/test_workbench.gd` checks for every item.
- **Blueprint rarity.** All three blueprints are RARE (captain and vault only, today's `LootTable.RARE_BLUEPRINTS`).
  This agrees with Q67, where the suppressor blueprint is a faction unlock. It also agrees with grill round 28 (PR
  #396, not yet merged), which keeps blueprints to the top locked loot rooms. If round 28's code lands first, the
  three entries simply join whatever rare pool it defines.
- **Attachments as loot.** Each source gets one extra roll for an attachment, made after its blueprint roll, so every
  existing seeded layout stays the same:
  - crates: 4%;
  - vault crates: 20%;
  - the captain's body: 20%.

  The table is `LootTable.ATTACHMENTS`, weighted ext_mag 3, scope 2, suppressor 1. Mob and scavenger guns never spawn
  with attachments.
- **Data model.**
  - `ItemStack.attachments: Dictionary`, slot (StringName) -> attachment `ItemDef`. The ids are enough, because
    attachments have no per-instance state (Q74: no durability).
  - Mounting removes the attachment stack from its grid and records its def on the gun. Removing makes a fresh
    `ItemStack` and places it in a grid. An attachment is therefore never in two places at once.
  - `ItemStack.split` and `Workbench._copy` copy the dictionary.
  - `ItemStack.total_weight()` adds the mounted weights.
  - `Profile.bag_value` (extract XP) adds the mounted values, so mounting never lowers XP.
- **Save format.** A gun row gains an optional `"att": ["scope", "ext_mag"]`. On load, ids that are unknown, don't fit
  a slot on the gun, or repeat a slot are dropped. No profile version bump: older rows have no `att` and load bare,
  the same pattern as `dur` and `perk`.
- **Effective stats.**
  - `Attachments.effective(base: GunDef, stack: ItemStack) -> GunDef` returns a modified duplicate.
  - `Player.equip` and `Player.sync_guns` build every held gun from `GunRegistry` base + `_gun_stack(id)`.
    `sync_guns` already re-runs on `inventory.changed`, and a mount emits it, so `gun.magazine_size`, the weapon bar and
    reloads need no other change. Today `sync_guns` keeps the held `GunDef` as it is; this plan re-derives it and keeps
    the magazine count.
  - The gun used for a type stays the first stack of that id, the same rule as durability (`Player._gun_stack`).
- **Suppressor hearing.** `Player.shot_noise_mult()` reads the gun in hand. `Mob._on_candidate_shot` multiplies
  `_gunfire_range()` by it. On a server this runs on the server avatar, so the server decides it. Grenades, footsteps
  and melee don't change.
- **Scope reach.** `Player.look_ahead_cap()` (80 or 160) and `look_ahead_factor()` drive `GameCamera`. Raise
  `GameCamera.VERTICAL_LIMIT_MARGIN` to cover 24 + 160 + slack. Use `Player.PAD_AIM_RADIUS` for the scoped value.
  Online, the server sight rect grows for a scoped avatar (D3, section 7 risk R1).
- **The swap** (`Player.start_attach` / `cancel_attach` / `_update_attach`, built like the armor equip):
  - `ATTACH_TIME := 3.0`. Mount, remove and replace each count as one swap.
  - While `attaching` is true: no firing, no reload start, no med, no throw. Every place that checks `equipping` today
    checks `attaching` as well. A swap can't start during a reload, med, equip or another swap.
  - Cancelled by a new fire press, a jump or up press, damage (`take_damage`) or death. Fire already held at the start
    doesn't cancel it (the same as the armor equip).
  - No movement penalty: the ticket only blocks shooting.
  - The swap runs to the end with the bag closed.
  - On completion it re-checks everything: the gun and the attachment are still in the bag, and there is room. Then it
    applies the swap in one step, or plays `med_cancel` and changes nothing.
  - **Replacing** a mounted attachment puts the old one in the bag.
  - **Removing an extended mag** puts the rounds above the new capacity back in the bag as `ammo`. The room for them is
    checked at the start and again at completion, so the swap is refused rather than losing rounds.
  - Sounds reuse `med_start` / `med_done` / `med_cancel`. The HUD ring reuses the equip ring, with the same colour,
    driven by `attach_progress`.
- **Raid intent** `RaidIntents.ATTACH`, fields `{gun: int, item: int, slot: StringName}`:
  - `item` is the uid of the attachment stack to mount; `item == 0` removes whatever is in `slot`.
  - `gun` must be a stack in the actor's bag.
  - The attachment must be in the bag or the pouch.
  - The bag must be open.
  - New rejection reason `NOT_ATTACHABLE`: the slot isn't on this gun, or the attachment is for another slot.
  - A remove with nothing in the slot is `STATE`, as is a busy actor.
  - The intent is applied by `Player.start_attach`, which re-checks everything. Offline it goes through
    `RaidIntents.apply`. Online, `NetIntent.decode_raid` rebuilds it from `RaidIntents.FIELDS` with no new code, and
    `NetServer` applies it in its existing generic intent loop.
- **Stash screen (out of raid).** `Profile.attach(gun, att)` and `Profile.detach(gun, slot)` are **instant** (O3), work
  on any profile grid (stash, loadout, pouch) and save. A client mirror never calls them, and there is no NetIntent
  profile intent for them: like craft, salvage and repair today, they are not networked.
- **Sell and salvage.** A gun with anything mounted is refused by `Profile.sell` and `Workbench.salvage`. The tooltip
  and button say "Remove attachments first" (O4, overridden by #687: a fitted gun now sells and salvages with its attachments). Attachments themselves sell at 40% and salvage like any crafted item.
  Repair is unchanged.
- **Network (D3).**
  - The stack entry gains a seventh field: an Array of up to 3 attachment id strings. `STACK_FIELDS` becomes 7.
    `_valid_stack` checks the types and lengths. `mirror_stack` keeps only ids that fit the gun's slots.
  - OWN's busy bits gain `BUSY_ATTACH = 4`. The predicted avatar sets `attaching` from it, so `_update_gun` predicts no
    shot that the server would refuse.
  - The swap's progress isn't mirrored, so there is no ring online. Equip already works this way.
  - `NetRaid.PROTOCOL_VERSION` goes to main's current value + 1, which is 16 at planning time, with a history line.
  - The OWN change detection (`own.slice(2)` key) picks up a mount automatically, because the stack entry changes.
- **UI (D2, O1/O2).**
  - **Raid bag**:
    - A column of three 24 px boxes (MUZ, OPT, MAG) under the four armor boxes.
    - The boxes show the **gun in focus**: the last gun the mouse or pad cursor hovered in the bag, otherwise the gun
      in hand.
    - The pistol's OPT box is drawn crossed out.
    - **Mount**: drop a held attachment on its box or on the gun's cell. Or shift-click an attachment in the bag grid,
      which mounts it on the gun in focus into its own slot.
    - **Remove**: click a filled box with an empty hand. The removal is timed, and the attachment goes to the bag.
    - Each gesture sends ATTACH. A started swap closes the bag, as with armor (Q86).
      Superseded by #773: the bag stays open.
  - **Stash screen**: the same three boxes beside the worn-armor slots, showing the last hovered gun. The same gestures
    work there, but instantly, through `Profile.attach` / `Profile.detach`. A removed attachment goes to the gun's own
    grid, otherwise the stash, otherwise it is refused.
  - **Cells and tooltips**: a gun cell draws a 1 px dot per mounted attachment. `ItemTooltip` lists "Muzzle:
    Suppressor" and so on, plus the attachment's effect line.
  - **Hints**: the hint lines gain "drop on gun: attach".
  - Every new text uses font size 8. Icons are code-drawn on the 16 px grid in `ItemIcons`, and `ICON_IDS` gains the
    three ids.
- **Pad.** In the bag grid, `ui_accept` on an attachment mounts it on the gun in focus, as #394 does for armor. Pad
  removal has no cursor onto the boxes yet, the same gap #394 leaves for armor. A follow-up ticket is proposed in
  section 10 (O2).

## 3. Affected areas and interfaces

New:

| File | What |
|---|---|
| `scripts/weapons/attachments.gd` (`class_name Attachments`) | `DEFS` table; `SLOTS`; `slots_for(gun_def)`, `fits(gun_stack, att_def, slot)`, `effective(base, stack)`, `noise_mult(stack)`, `look_cap(stack)`, `can_attach` / `attach` / `detach` on an `Inventory` (the pure rules, shared by Player and Profile) |
| `tests/test_attachments.gd` | AC1-AC5 offline, plus the save, sell and salvage rules |
| `tests/capture_attachments.gd` | windowed capture of the bag and stash boxes (D2) |

Changed:

| File | What |
|---|---|
| `scripts/inventory/item_def.gd` | `attach_slot: StringName`, `attach_slots: Array[StringName]`, `is_attachment()`, `make_attachment` |
| `scripts/inventory/item_stack.gd` | `attachments`, copied in `split`; `total_weight` adds mounted weight; `attachment_value()` |
| `scripts/inventory/item_registry.gd` | gun slots; the three attachment defs registered from `Attachments.DEFS` before the blueprint loop (so blueprint descriptions resolve their names); `META` entries |
| `scripts/inventory/item_icons.gd`, `item_tooltip.gd` | icons; attachment lines |
| `scripts/meta/profile.gd` | row `att` write and read; `attach` / `detach`; `sell` refuses a gun with attachments; `TRADER_STOCK` / `UNLOCK_LEVEL`; `bag_value` |
| `scripts/meta/workbench.gd` | `_copy` copies attachments; `salvage_status` refuses a gun with attachments |
| `scripts/meta/blueprints.gd`, `scripts/loot/loot_table.gd` | the three rare blueprints; `ATTACHMENTS` and the extra last rolls |
| `scripts/player.gd` | effective stats in `equip` / `sync_guns`; `shot_noise_mult`, `look_ahead_cap`; the attach swap; `attaching` added to every busy check; quieter shot sound |
| `scripts/mob/mob.gd` | `_on_candidate_shot` scales by `p.shot_noise_mult()` |
| `scripts/game_camera.gd` | reads the target's look-ahead; margin |
| `scripts/hud.gd` | ring while `attaching` |
| `scripts/loot/raid_intents.gd`, `scripts/loot/looting.gd` | ATTACH and `NOT_ATTACHABLE`; `Looting.attach(gun, item, slot)` |
| `scripts/loot/loot_panel.gd` (D2) | the boxes, gestures, focus gun, hint; pad A |
| `scripts/meta/stash_screen.gd` (D2) | the boxes, gestures, cell dots, hint |
| `scripts/net/net_loot.gd`, `net_client.gd`, `net_server.gd`, `net_raid.gd` (D3) | stack field 7; `BUSY_ATTACH`; mirror; per-avatar sight grow; protocol |
| `docs/design.md` | new "Weapon attachments (#380)" section after "Gun durability and repairs"; Crafting / Blueprints line 1060 (the `DEFS` entries now exist); trader unlocks (Progression); Networking protocol history and N13 |

Tests that may need updating: `test_items.gd` (every item has an icon, description and short label), `test_trader.gd`,
`test_blueprints.gd`, `test_workbench.gd`, `test_profile.gd`, `test_raid_intents.gd`, `test_equip_raid.gd` (the
busy checks), `test_camera.gd`, `test_net_loot.gd`, `test_net_interest.gd` (N13 for a scoped avatar), `test_loot.gd`
(the seeded layouts must stay the same).

Out of scope: puppets' shot sound for other peers (still full volume), better versions of the attachments, a crafting
module on ship, any attachment durability, networking the stash-screen attach (it stays offline-only, like craft),
and attachments on mob or scav guns.

## 4. Ordered implementation steps and deliverables

**D1: core rules, offline swap, sources (one worker, Sonnet).** It touches everything in section 3 except
`loot_panel.gd`, `stash_screen.gd` and the four `scripts/net/` files. Order:

1. `Attachments` table and pure rules. Item defs and gun slots. `ItemStack.attachments`, plus copying, weight and
   value.
2. Profile save and load, `attach` / `detach`, and the sell, salvage and trader rules. Blueprints and loot rolls.
   Icons, `META` and the tooltip.
3. Player: effective stats, the attach swap, the busy checks, the noise multiplier, the scope look-ahead. Mob hearing.
   Camera. HUD ring.
4. `RaidIntents.ATTACH` and `Looting.attach`.
5. `tests/test_attachments.gd`. Update the existing tests listed in section 3. Write `docs/design.md` "Weapon
   attachments (#380)" and the Crafting, Blueprints and Progression lines.

Checkpoint after D1: build, then `test_attachments`, then `bash tests/run_all.sh`, then smoke.

**D2: bag and stash UI (one worker, Sonnet; after D1).** Touches `loot_panel.gd`, `stash_screen.gd`, `hud.gd` (hint
only, if needed) and `tests/capture_attachments.gd`, and adds UI tests to `test_attachments.gd` or `test_pad.gd`. This
is the focus-gun logic, the gestures, the pad A path, the cell dots and the hints. design.md: the UI paragraph of the
new section.

**D3: network (one worker, Sonnet; after D1, in parallel with D2).** Touches `scripts/net/*`, `test_net_loot.gd` and
`test_net_interest.gd`, and adds `tests/test_net_attachments.gd` (or extends `test_net_loot.gd`). This is the seventh
stack field and its validation, `BUSY_ATTACH`, the client mirror, the per-avatar N13 grow
(`NetServer.sight_rect(av)` uses `av.look_ahead_cap()`; `LOOK_AHEAD` stays the unscoped base) and the protocol bump.
design.md: the Networking protocol history and N13 lines.

**Integration (orchestrator).**
1. Merge D2 and D3 into the feature branch and resolve the `docs/design.md` hunks.
2. Clear `test-results/` in its own commit, then run the full verification map below and commit the evidence.
3. AI review, then the PR.

## 5. Acceptance coverage

| Criterion | Where proved |
|---|---|
| AC1 | `test_attachments`: pistol + scope refused by `Attachments.fits`, `Profile.attach` and `RaidIntents` (`NOT_ATTACHABLE`); rifle and SMG take all three; each slot rejects the other two attachments |
| AC2 | `test_attachments`: the effective `GunDef` numbers for each gun; a real `Scavenger` node 300 px away hears an unsuppressed shot but not a suppressed one; the scoped camera lead cap is 160 vs 80; a suppressed bullet deals 0.9x damage |
| AC3 | `test_attachments`: Profile `to_dict` / `from_dict` round trip; `quick_move` stash <-> loadout; DROP to a pile and pick it back up; death (`LootContainer.player_body` + armor strip) then TRANSFER into a looter's bag; the gun keeps its attachments, and the attachment count in the world is the same (no duplicate). D3: a NetLoot `stack_entry` / `mirror_stack` round trip and a server body's CONTENTS carry them |
| AC4 | `test_attachments` (stepped with `_update_attach` / `step_combat`, no real-time waits): fire held for the whole 3 s fires no projectile; at 2.9 s nothing has changed, at 3.0 s the swap applies; fire held before the start doesn't cancel it; a fresh press, a jump or damage cancels with no change; reload, med and throw are refused during it |
| AC5 | `test_attachments`: no attachment def has durability; 100 shots wear only the gun; save rows for attachments have no `dur` |
| AC6 | smoke |
| AC7 | `tests/test_font.gd` (`test_only_whole_pixel_font_sizes_are_used_in_ui_code`) plus the capture screenshot |
| AC8 | D3 net test: a client's ATTACH goes to the server and is applied there (the client's mirror changes only after OWN); forged intents (a gun owned by another peer, a wrong slot, a dead actor, a busy actor) are refused and nothing changes; the client predicts no shot while `BUSY_ATTACH` is set |
| AC9 | `test_blueprints` / `test_workbench` (the three rare entries; the balance and salvage rules hold for every item); `test_trader` (refused below Lvl 5/6/7, allowed at it); `test_attachments` (loot: a fixed seed rolls an attachment, and the existing seeded crates are unchanged) |
| DoD1-6 | the verification map; the design.md diff; `git diff --stat` of `test-results/`; review against DoD4 and DoD6 |

## 6. Verification map

Run surface: local only (testing.md). Godot 4.6 on PATH as `godot`. Evidence root: `test-results/`, cleared in its own
commit first. Each check writes `test-results/<check>/output.txt` (tee'd raw output), plus `screenshot.png` for
captures.

| # | Check | Command | Expected | Earliest checkpoint | Invalidated by |
|---|---|---|---|---|---|
| V1 | build | `godot --headless --path . --import --quit` | exit 0, no `SCRIPT ERROR\|Parse Error` | after each deliverable | any script change |
| V2 | attachments unit | `godot --headless --path . -s tests/test_attachments.gd` | all checks PASS, exit 0 | D1 step 5 | changes to player, attachments, profile, raid_intents, loot_table |
| V3 | net attachments | `godot --headless --path . -s tests/test_net_attachments.gd` (or `test_net_loot.gd`) | PASS; real server and client over ENet loopback (the harness `tests/net_harness.gd`) | D3 end | net or player change |
| V4 | interest (N13) | `godot --headless --path . -s tests/test_net_interest.gd` | PASS with the scoped grow | D3 end | the sight rect or camera |
| V5 | fonts | `godot --headless --path . -s tests/test_font.gd` | PASS | D2 end | any UI text |
| V6 | full suite | `bash tests/run_all.sh` | exit 0, no FAIL line | after integration | anything |
| V7 | smoke | `godot --headless --path . --quit-after 300` | no `SCRIPT ERROR` | after integration | anything |
| V8 | UI capture | `godot --path . -s tests/capture_attachments.gd` (needs a display) | `test-results/attachments-ui/bag.png` and `stash.png`: the boxes, a mounted scope on a rifle, the pistol's crossed-out OPT, readable 8 px text | D2 end | loot_panel, stash_screen or icons |

Real dependencies: none outside the repository. The network checks use the real server and client code on loopback
inside one process (the existing harness). Fixtures: tests use temporary `user://` profile paths (pattern from
`capture_workbench.gd`: save and restore `Profile.save_path`) and clean them up. No secrets.

Candidate evidence captured while planning: none (nothing was run; every claim here comes from reading the code at
cb8aed3).

Human-gated: the owner's feel check at human review. Prerequisite: the PR branch is checked out.
1. Run `godot --path .`. In the stash, put a scope and an extended mag on a rifle.
2. Raid. Swap the suppressor onto the SMG mid-raid near a scavenger and check that it doesn't hear shots from about
   300 px away.
3. Expected: the swap takes about 3 s, you can't shoot during it, and the scoped camera reaches further.
4. Post-action check: after you extract, the stash still shows the rifle with its attachments.

## 7. Risks and repository considerations

- **R1, interest management (networking, anti-cheat).** The scope widens the client's view past the server's N13
  sight rect (`NetServer.LOOK_AHEAD` = 80 mirrors the camera, and `test_net_interest` asserts that). Without D3's
  per-avatar grow, a scoped player would see entities that pop in at the edge.
  - The server grows the rect only for an avatar whose gun in hand, on the server's own copy, has a scope. A client
    can't claim one.
  - Watch the sight-cache cost: the rect becomes per avatar instead of a constant, and `_rect_at` callers need the
    avatar.
- **R2, save data.** Old saves have no `att` and load bare. A save with a bad `att` drops only the bad ids. A downgrade
  would lose the attachments, which is acceptable before release. `ItemStack.uid` is never saved, unchanged.
- **R3, duplication.**
  - Mounting and removing each happen in one function (`Attachments.attach` / `detach`) that moves the item and records
    it in the same step, after a dry-run fit check.
  - Death, drop and looting move the `ItemStack` object itself (`LootContainer.player_body`, `auto_place`), so the
    attachments go with it.
  - `split` and `Workbench._copy` copy them (guns don't stack, but the copy keeps dry runs honest).
- **R4, seeded loot.** New rolls come last, so earlier rolls don't change. Adding entries to `RARE_BLUEPRINTS`
  changes which rare blueprint a seed gives. Any test pinned to "the plate carrier from seed X" must be checked.
- **R5, file overlap with open work.**
  - #394 (pad A on bag armor) edits the same `_pad_gui_input` lines in `loot_panel.gd`. Rebase onto whichever lands
    first.
  - PR #396 (grill round 28, docs only) may change the blueprint pools (see section 2).
  - Any network ticket bumping `PROTOCOL_VERSION` conflicts on that one line. Take main's value + 1 at rebase time.
- **R6, stats in two places.** All attachment numbers live in `Attachments.DEFS`. design.md quotes them once, in the new
  section.
- **planning.md rows that apply:**
  - design.md is updated in the same PR (policy).
  - Networking and loot: server authority, the client sends input only (DoD4).
  - Item data model: single owner and save compatibility (DoD6).
  - `project.godot` is not touched.
  - Party size: n/a.
- **Hive:** rule 12 runs the standards and spec review pass on this PR (it is `needs-plan`).

## 8. Human decisions (each default is applied unless the owner overrides it)

- **O1, UI gestures.** Boxes for a "gun in focus" (the last hovered gun, otherwise the gun in hand). Mount by dropping
  on a box or on the gun, or by shift-clicking an attachment. Remove by clicking a filled box. Alternative: drag onto
  the gun only, with no boxes (but then there is no way to remove).
- **O2, pad.** A on an attachment in the bag mounts it. Pad removal is deferred to a follow-up, as #394 deferred armor
  take-off.
- **O3, stash timing.** Instant out of a raid; 3 s only in a raid. Alternative: 3 s everywhere.
- **O4, sell and salvage.** A gun with attachments is refused until they are removed. Alternatives: sell the gun with
  its attachments at 40% of their value, or strip them into the stash automatically.
- **O5, the suppressor's cost.** Damage x0.9 (the ticket allows damage or range). Alternative: bullet life x0.85
  (range).
- **O6, the numbers in the section 2 table** (values, trader levels 5/6/7, loot chances, x1.5 magazine, x1.15 reload,
  x0.5 hearing, 160 px reach).
- **O7, firing during a swap.** A new fire press cancels the swap and the gun fires normally, the armor rule from
  Q86. Alternative: the trigger does nothing for the full 3 s.
- **O8, the scope online.** The server sight rect grows for scoped avatars (R1). Alternative: make the scope offline
  presentation only (no sight change, so scoped players see fog at the edge online).

## 9. Red-team review

Not run (see the status line). If the owner asks, dispatch `atlas-red-team-reviewer` with issue #380, this file and the
paths in section 3. Its focus would be R1 (N13), R3 (duplication) and the ATTACH validation.

## 10. Tracker

The issue is already `ready-for-agent`, which comes after `atlas:planning` and `atlas:plan-review` in the lifecycle.
This plan makes no label change, so the state does not go backwards. Storage is the repository (this file, drafts
permitted). Proposed writes, none performed by the planner:

1. Commit this file on branch `plan/380-attachments` and open a draft PR "Plan #380: weapon attachments (draft)"
   (`Refs #380`).
2. Comment on #380: `[PLAN] Draft technical plan: <PR url>`, with the defaults for O1-O8.
3. Once the owner approves: `/atlas-implement #380`, which posts `[EXECUTION PLAN]` linking this file.
4. Follow-up ticket for after merge: "Controller: remove attachments with the pad (cursor onto the bag's attachment
   boxes)". Parent #82. Labels `needs-triage`, `enhancement`.
