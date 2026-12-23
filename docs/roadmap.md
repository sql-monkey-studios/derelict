# Roadmap

Built from `docs/grill-decisions.md`, rounds 1-28, on 2026-11-20. It orders the work; it settles nothing new. Where this
file and a grill round disagree, the grill file wins (later rounds override earlier ones); where a grill round and
`design.md` disagree, see "Conflicts with design.md" below. Ticket states are from GitHub on 2026-11-20. "Done" means
merged to main (PR number given). Rounds past 28 are not covered here.

Order: raid feel first (R1), then the overworld (R11 "next push"), with the server track in parallel (R12).

## Phase 1: Raid feel

Goal: raids that feel scary and fair. This stays the top priority and continues alongside the later phases (R1, R11).

Rests on: raid length 8-15 min, hard cap ~20, boss 25-35 (R4-5, R17 Q37); dread, dark raids, two-way sound, the
stalker (R6); derelict vocabulary, 30-40 rooms over 3-4 floors, 60+ room pool, armor slots and perks, captain fight (R10);
mobs: spitter, crawler swarm, brute, vent moth (Q52-Q53); quick keys and auto-heal (Q50, Q50b); grenades (Q51); mid-raid
armor swap (Q49, Q86); auto battery swap (Q87); extract kinds (R4-5); blueprints only from the locked loot room (R28).

Done:
- Room-chunk maps #35 (PR #92); infested captain #34 (PR #94); captain's vault #93 (PR #95); dark raids #61 (PR #66).
- Extract kinds #98 (PR #112); gun durability and repairs #99 (PR #105); raid events slice 1 (PR #137).
- Armor #14 (PR #91); doors #45 (PR #87); ambience #54 (PR #85); boss music (PR #334).
- Flashlight battery auto-swap #347 (PR #407); raid bag armor slots #309 (PR #390).
- Blueprints from raids #378 (PR #388); only from the locked loot room #397 (PR #429).
- Scav run kit and cooldown start at raid start #408 (PR #428).
- Weapon attachments #380 (PR #430): muzzle/optic/mag, stay on the gun, swap mid-raid (R21-R23).

Open:
- #84 first guided raid / onboarding.
- #80 epic: extract kinds; #78 epic: raid events and planet cards (slice 1: #414, PR #417); #79 epic: stalker planet.
- #419 and #420 scav kit only for a broke player, kit items sell for 0 (Q85b, R27); #336 show scav kit state.
- #409 dropping pouch armor on an armor slot fails silently; #394 pad path for the armor slots.
- #355 render stall fix.

## Phase 2: First playable overworld

Goal (R1 "First playable"): one sector; dock at the hub; 2 raid planets; fuel; the hold; the bad shuttle; roaming pirates
that lead to a boarding fight. Space travel and space combat are one seamless top-down screen; the only screen change is
a boarding (R16 Q35 note).

Rests on: Zelda II-style free flight, 30-60 s sector crossings (R1); four-jet non-rotating flight, flight assist, nav map
(Flight grill 2026-11-15); per-ship control schemes (2026-11-15); layered ship combat and boarding rules, timeout means
the attacker loses (R16 Q32, R17 Q39); fuel and the distress beacon (R1, R15 Q26); build order: online raids, travel,
NPC pirates, PvP and boarding (R16 Q35); EA contents: hub, one friendly town, one lawless town, plus 1-3 more planets and
more derelicts (R25 Q82-Q83, R26 Q84, still open).

Done:
- #157 slice 1: one-sector space map, fly the shuttle, dock (closed).
- #160 slice 2: ship state in the save, drifting when dry, distress beacon and tow, paid fuel (closed).
- #201 four-jet flight and nav map; #203 edge markers, sector map on M (closed).
- Space map synth pad (PR #332); planet card slice, extract count and raid time (#414, PR #417).

Open:
- #161 slice 3: roaming pirates, turret ship combat and the boarding fight (needs a plan; its prerequisite #35 is done).
- #69 epic: space map and flight; #70 epic: ship combat and boarding.
- #1 owner decisions (placeholders such as ship numbers wait on it).
- Grow the EA place list (R26 Q84): no ticket yet.

## Phase 3: Economy and towns

Goal: credits with real sinks, a hub, and two EA towns that feel different (R7-R8, R15, R24-R25).

Rests on: one currency, sinks are market fee, repairs, fuel, stash upgrades (R15 Q25); NPCs sell basics at fixed prices
and buy at ~40% (Q27); drifting prices, handful of regional goods, heavy selling dips a price (R7, R25 Q80-Q81); market
board with 10% seller fee, 10 listings, 48 h expiry, one board per hub (R24 Q77, Q79); face-to-face trade first (R12); home
station and hub (R9); towns: street, cantina, board, dock, clinic or fence/smuggler/fight pit (R7-R8); witness-based
reputation, NPC witnesses only (R8, R18 Q44); three factions, five standing tiers, no decay, no good/evil meter
(R19 Q58, R20 Q59, R22 Q70, R23 Q75); EA contracts: fetch, kill, timed delivery, bounty (R24 Q76); player bounties, payoff
at +25% (R19 Q57, R20 Q63); no dailies (R18 Q47).

Done:
- Trader #44 (PR #88); XP and levels #53 (PR #90); gun durability and repairs #99 (PR #105).
- Salvage at the workbench #379 (PR #395).

Open:
- #74 epic: economy, durability and sinks; #73 epic: towns; #72 epic: home station and hub.
- #75 epic: reputation, witnesses, bounties and contraband (faction standing and player bounties land here).
- #82 epic: controller support (R9 wants the input layer pad-ready); #83 epic: Steam release, with #415 desktop export presets.

## Phase 4: Ships and crafting

Goal: buy and fit ships, craft ammo, meds and parts (R1, R11, R19-R22).

Rests on: hull stats and typed module slots (R1); EA roster: shuttle, hauler, interceptor, gunship; slots 2/4/1/3 (R20 Q60,
R21 Q64, Q66); crafted parts are weapon attachments and ship modules from blueprints (R20 Q61); blueprints learned for
good or kept to trade (R19 Q55); salvage at ~50% (Q56); faction ship and blueprint unlocks (R21 Q67); escape pods, per-crew
hold tabs (R22 Q68-Q69); attachment rules: 3 gun slots (pistol 2), stay on the gun, ~3 s swap, no wear (R21 Q65, R22 Q71,
R23 Q72, Q74); blueprints are the rarest loot (R28).

Done:
- Ship roster data: hauler, interceptor, gunship #416 (PR #418).
- Crafting recipes slice 1 (five recipes, per design.md); blueprints #378 (PR #388); salvage #379 (PR #395).
- Weapon attachments and their blueprints #380 (PR #430).

Open:
- #71 epic: ships and typed modules (buying ships, module items, escape pods, faction unlocks).
- #77 epic: crafting (parts, ship crafting module).

## Phase 5: Multiplayer and PvP

Goal: online-only at launch, server-authoritative (R11); PvPvE raids, then space PvP and boarding (R13-R17).

Rests on: server track in parallel with the overworld (R12); Steam login, server-owned saves (R12); PvPvE, friendly fire
off, raid kills are not crimes (R13 Q14); party up to 3 plus a breakable truce gesture (Q15); max 8 per raid, typical ~6
(R14 Q20, R17 Q36); PvP death like PvE, body lootable (R14 Q18); 2-min reconnect (R14 Q23); no player cap in space, interest
management (R17 Q38); safe logout only docked (Q40); party crewing one ship (Q41); US-East only for EA, own servers,
fog-of-war culling (R13 Q16-Q17).

Done (server track, PRs): full networked raid, #36 S7 (PR #337); server-owned flashlight battery (PR #348); server raid
events (PR #349); raid avoids a player's last rooms #364 (PR #393).

Open:
- #36 multiplayer epic: dedicated headless server with 2+ clients in one raid.
- #81 epic: live raid instances (about 6 per instance, join with 8+ min left).
- #363 reconnect to a held avatar within 2 minutes (Q23); #411 cap and validate the avoid-room list.
- #70 epic: ship combat and boarding (shared with phase 2); #75 epic: Wanted flag and bounties (shared with phase 3).

## Phase 6: Later

Not in early access (R1, R13, R14, R24); no tickets beyond the epics unless noted.

- Crew roles and passenger and smuggling contracts (R1, R24 Q76): #76 epic: crew roles and contracts. NPC crew fill empty seats later (R17 Q41).
- Hull insurance (R1; no insurance in EA, R14 Q22): no ticket.
- Player-pirate career and player bounties at scale (R1, R19 Q57): under #75 and #70.
- Settlements (R1 "far future"): no ticket.
- Autopilot unlock (Flight grill), market board fee reductions, mask for witness crimes (R8), raid events beyond the first slice (R9): under their epics.
- Cosmetic shop, Steam Deck, controller polish (R9, R13): #82, #83.

## Not yet in design.md

The grill file says rounds 19-26 are not folded into `design.md`. Checked against `design.md`, this is only partly true.

Reflected in design.md:
- R19 Q55 and Q56: blueprints learned or kept, salvage at the workbench (Blueprints and salvage sections, #378, #379).
- R20-R21 Q60, Q64, Q66: the four-ship roster and module slot counts (Ships and modules, #416).
- R21 Q65, R22 Q71, R23 Q72 and Q74: attachment slots and rules (Weapon attachments section, #380, PR #430).

Later rounds, also reflected: R27 and R28, scav kit (partly, see conflicts) and blueprints only from the locked loot room (#397).

Not in design.md:
- R19 Q57-Q58 and R20 Q59, Q63: player-placed bounties (10 min before payout, payoff at +25%), the three factions.
- R20 Q61: crafted parts as attachments and modules. Attachments are covered (#380), but the Crafting section still lists parts as "Open" and ship modules are not covered.
- R21 Q67 and R22 Q70, R23 Q75: faction unlocks, five standing tiers, rivalry, no decay.
- R22 Q68-Q69 and R23 Q73: escape pods and the 60 s flight home, per-crew hold tabs.
- R24 Q76-Q79: EA contract kinds, market board fee and limits, party reward split, per-hub boards.
- R25 Q80-Q83 and R26 Q84: regional NPC goods, price dips, the EA places (hub, friendly town, lawless town, more planets).

Rounds 11-18 (online-only launch, trading, reconnect, max 8 players, parties) are also mostly absent from design.md outside
the Networking section; see the conflicts below.

## Conflicts with design.md

Each item: the grill answer, then design.md. The grill answer wins unless the owner says otherwise.

- R27 Q85b, free kit: "ONE free thing: the random scav kit, only for a truly broke player (no gun in loadout or stash, and fewer credits than the cheapest gun) ... items sell for 0 ... The always-there free pistol is removed" vs design.md Scav run (Risk and progression): kit issued "when the loadout holds no gun and the cooldown is clear", pistol kits sold at the trader's price, and "With no loadout a player carries the SMG only" (Guns). Tickets #419, #420.
- R13 Q15 and R14 Q20: hub party up to 3, max 8 per raid vs design.md Structure: "Solo or duo queue. Bigger groups form in-raid through alliances", and a final target of "20-30 players" per raid (World).
- R12: "direct face-to-face trade at the hub first, then a market board" vs design.md Inventory: "NPC traders only. Player trading waits for a deliberate design".
- R14 Q22 and R15 Q25: no insurance in EA; sinks are market fee, repairs, fuel, stash upgrades vs design.md Economy: "Credit sinks: repairs, fuel, insurance, docking fees and bribes".
- R24 Q76: smuggling and passenger contracts come after EA; EA has fetch, kill, delivery, bounty vs design.md Crew: "Passenger and smuggling contracts come first".
- R19 Q57 and R24 Q76: player-placed bounties, and bounty contracts, are in EA vs design.md Bounties: "Player bounties come later".
- R21 Q65: gun attachment slots muzzle, optic, magazine. design.md's Weapon attachments section (#380) matches, but an older line under Risk and progression still says "mod slots (scope, mag, barrel)": a stale line inside design.md.
- R20 Q61: crafted parts are attachments and ship modules vs design.md Crafting: "Parts and ship crafting modules are still **Open**" (the Weapon attachments section, #380, already settles the attachment half).

No conflict found for the rest of rounds 1-28 that design.md covers (raid length, extract kinds, armor slots, boss phases,
XP and levels, flight scheme, ship roster, blueprints).
