# Owner grill decisions

Every design decision settled in grill sessions with the owner, in order. Later rounds override earlier ones. Agents: check this file and docs/design.md before asking the owner a design question. Each round is added here right after the owner answers it. Rounds 19-26 (2026-11-17) are not yet folded into design.md.


These are the grill decisions from 2026-11-12. **Raid feel comes first.** The overworld is a planned epic behind it, with room-chunk maps (#35) as its prerequisite.

**Space map**
- A Zelda II-style top-down space map with free flight. Sector crossings take 30–60 s.
- Ship combat in layers: pirates disable your shields and engines, then board you (a side-view fight). The ship is destroyed only at hull 0, which should be rare with good flying.

**Hub, cargo and loss**
- The hub is a home station holding the stash, trader and workbench.
- The ship's hold is at risk until you dock. Losing a boarding fight costs part of the hold.
- Losing the ship costs the ship and its hold. You get a free shuttle that should be really bad, and later hull insurance.

**Ships**
- Hull stats: hull/shield, hold grid, speed, hardpoints, fuel. Ships are bought with credits.
- Modules go in typed slots by category (weapon, defense, utility, cargo, crew) and size, so a freighter can't mount big guns.
- Module ideas: crafting, passenger cabin, solar, fuel efficiency.

**Fuel:** you can run dry, then drift with a distress beacon (pay a tow, or a pirate answers).

**Encounters:** mostly visible roaming pirates, plus random ambushes in debris fields.

**Planets:** the hub, raid planets, friendly towns, and lawless GTA-style towns.
- Danger rings out from the hub, with loot and risk rising toward the edge.
- Towns are side-view scenes.

**Multiplayer and PvP**
- Single-player first, structured for the server. Sectors become shared once #36 lands.
- Safe zones; attacking a player flags you Wanted (bounty, friendly towns refuse docking). There's a player-pirate career.

**Crew:** ship roles (gunner, engineer, medic), not raid followers. Passenger and smuggling contracts come first. Raid-following allies come later, if ever.

**Crafting:** scrap and alien alloy become ammo, meds and parts, at the hub workbench or a ship crafting module. It still needs fleshing out.

**Far future:** settlements.

**First playable:** one sector, dock at the hub, 2 raid planets, fuel, the hold, the bad shuttle, roaming pirates leading to a boarding fight.

**Why:** the user wants to expand the game, but they called raid feel the most important thing.
**How to apply:** after the raid-feel tickets, write this into docs/design.md and file the epics. Never contradict it without asking.

**Rounds 4–5 (raids):**
- **Length:** raids last 8–15 min with a hard cap near 20 (then MIA). Boss raids last 25–35 min.
- **Planet card:** danger and faction, a time estimate, ships in orbit, contracts, your extract count, and your own notes.
- **Contracts:** from the hub board and from towns.
- **Factions:** creatures (derelicts), scavengers (outposts), security drones (vaults).
- **Progression:** gear first, with a light capped XP layer.
- **Tone:** gritty, scary raids and scrappy, funny towns. The user loves scary raids.
- **Live instances:** about 6 players each. You join one with room and at least 8 min left, otherwise a new one starts. Late joiners land in a picked-over map with stirred-up mobs.
- **Extract kinds:** always-open, conditional, paid smuggler, and a shared one-shot. Some stay hidden until found.
- **Bosses:** phases, telegraphed attacks, unique drops. Each spawns only a few times per day.

**Round 6 (fear):**
- **Lighting:** many raids are dark, so the flashlight cone is your vision and also gives you away. Some raids are lit by setting: planet surfaces, powered stations. Flashlights are an upgrade path.
- **Sound runs both ways:** you hear threats, and mobs hear your running, gunfire and doors. Crouch-walking is quiet.
- **Stalker:** an unkillable hunter, much rarer than 1 in 5. It may live on one specific raid planet.
- **Fear style:** mostly dread, with only a few cheap ambushes.

**Round 7 (towns and economy):**
- **Currency:** credits everywhere; lawless towns also take barter.
- **Prices:** they drift by planet and by supply.
- **Lawless towns:** GTA-style. No guards, so fights are allowed and theft is possible. Each has a few trusted vendors.
- **Town layout:** like LoZ II, a side-view street outside with buildings you walk into (shops, bar, board).
- **Reputation is witness-based.** A crime only counts if someone sees or reports it. A clean, unseen crime doesn't hurt you with good towns.

**Round 8:**
- **Witnesses:** line of sight with a short report delay. Silence or scare the witness and the crime never counts. A mask later makes the crime count against "unknown".
  - **Why:** the user hates morality meters that pigeonhole players into "good" or "bad". A skilled player keeps a good reputation and still does crimes.
- **Town streets:** bar or speakeasy (Star Wars cantina vibe), shops, contract board, dock. Friendly towns add a clinic. Lawless towns add a fence, a smuggler and a fight pit.
- **Bounties:** NPC hunters scale with the bounty; player bounties come later.
- **Contraband:** friendly docks scan your hold. A shielded-hold module hides it.
- **Ship combat:** top-down with WASD and mouse-aimed turrets, plus a heavy weapon on a cooldown. Agility trades against firepower.
- **Home station:** upgrades are the long-term sink, never wiped.
- **Wipes:** none for now.
- **First 10 minutes:** a guided first raid, then the game opens up.
- **Art:** 16 px pixel art on a 640×360 base. Each scene type gets its own palette.
  - The user asked if this is SNES resolution; it isn't (SNES is 256×224). They confirmed keeping 640×360.

**Round 9:**
- **Home:** a private, instanced home station docked at a shared central hub (safe zone, trader, board, cantina). Late game, a player can move home to a planet or own a mobile station.
- **Audio:**
  - Raids have no music: ambient drones and Minecraft-cave-style eerie sounds. Music only plays for bosses.
  - Towns get cantina tunes. **The user will write a full jazz tune for the speakeasy.**
  - Space gets a synth pad.
- **Platform and input:** keyboard and mouse first; controller support is strongly wanted, so build the input layer ready for it. Ship on Steam (PC, Mac, Linux), plus Steam Deck once the controller is in.
- **Name:** "Derelict" is a working title; don't spend time on it.
- **Raid events:** rotating per-planet modifiers (solar storm, power surge, infestation), shown on the planet card. Not every planet has one at any given time, so events stay occasional. They come after the first playable.
**Round 10 (raid work):**
- **Vocabulary:** a raid location is called a **derelict**. Derelicts aren't always planets; they can also be abandoned ships, infested vessels, stations or surfaces.
- **Room-chunk maps (#35):** hand-made rooms stitched together at random. The owner's condition is that players must not notice the room recycling.
- **Map size:** 30–40 rooms across 3–4 floors, with gating by power, keycard or weight.
- **Armor:** Minecraft-style separate slots: head, chest, legs, boots. Some pieces give abilities or buffs.
- **Trader:** a trader tab on the stash screen for now; it moves to the hub later.
- **First boss:** the infested captain. A security mech comes later as the vault boss.
- **Rooms:** a pool of 60+ per derelict type, with randomized props, loot spots, lights and vents per room, and mirroring. Each derelict gets 1–2 unique set-piece rooms. The generator avoids rooms seen last raid.
- **Derelict types:** infested colony ship first (crawlers, captain). Later: wrecked freighter (scavengers), dead research station (drones, vault), surface crash site (partly lit).
- **Armor:** four slots, each piece with at most one perk rolled from a per-slot list. Examples: headlamp, night vision, ears, rig pockets, carry capacity, quiet crouch, silent steps, high jump, no fall damage.
- **Captain boss fight:** three phases.
  - **Phase 1:** it stalks the dark bridge, and you only hear it.
  - **Phase 2:** charge and spit attacks, plus crawlers from the vents.
  - **Phase 3:** it enrages and the lights die.
- **Captain drop:** the captain's ID/keycard. It opens the ship's locked vault room, and is also a future quest hook (talk to the right NPC).
- **Name clash:** another upcoming Steam game is called "Derelict" (first-person sci-fi alien-ship horror, PvE). The owner loves the name, so it's still unresolved.
- **Durability:** light durability on guns and armor. Repairs slowly lower max durability. Repairs, fuel, insurance, docking fees and bribes are the credit sinks.

**Round 11 (2026-11-13):**
- **Next push:** the overworld first playable starts next. Raids still need more work, which continues alongside it.
- **Crafting:** basic ammo and meds are known from the start; other recipes come from blueprints found in raids. A plus: only some players knowing a recipe makes crafters an economic role.
- **Secure pouch:** it exists already (2x2, kept on death, tested in test_profile). Home-station upgrades can grow it.
- **Levels:** no level cap, so players can flex their number. Rewards dwindle past some point. Levels give trader tiers and small flat perks, never fair-fight power.
- **Name:** "Derelict" stays the working title; decide later.
- **ONLINE-ONLY AT LAUNCH:** multiplayer is required at launch, with no offline single-player; you need internet to play. The overworld is built first, but every system must be server-authoritative and the server (#36) is on the launch path, not optional.
**Round 12 (2026-11-13):**
- **Server track:** it runs in parallel with the overworld. Assign by weekly headroom per hive rule 5; don't go easy on Austin.
- **Trading:** direct face-to-face trade at the hub first, then a market board later that takes a fee (a credit sink).
- **Accounts:** Steam login only, plus a debug login for dev and tests.
- **Saves:** the server owns the stash, credits and XP; the local profile.json is only for dev and tests.
- **Level display:** levels show in the hub and on the profile card, never over heads in raids.

**Round 13 (2026-11-13):** Q12 buy once (~$20), no shop at launch, cosmetics maybe later. Q13 Steam Early Access with the first playable (one sector, raids, hub). Q14 PvPvE raids; party/alliance friendly fire off; raid kills aren't crimes, Wanted/witness only in towns and space safe zones. Q15 both: hub party up to 3 plus an in-raid breakable truce gesture (warning when broken). Q16 our own servers, US-East only for EA, autoscaling fleet. Q17 server authority + fog-of-war culling for EA; EAC before 1.0 only if it isn't a hassle. The owner said "dont wanna do anything that is annoying to do", so prefer low-effort options.

**Round 14 (2026-11-13):** Q18 PvP death = same as PvE: all but the secure pouch stays on the body, lootable by anyone for the rest of the raid. Q19 shared hub instances (~30 players). Q20 max 8 players per raid. Q21 no matchmaking; overworld sector depth = difficulty/payout bands. Q22 no insurance in EA; revisit after. Q23 disconnect: body stays (killable), 2-min reconnect, otherwise dead at raid end. Q24 proximity text bubbles + quick-chat emotes (the truce gesture is one), no in-game voice in EA.

**Round 15 (2026-11-13):** Q25 one currency (credits); sinks = market fee, repairs, fuel, stash upgrades. Q26 travel costs fuel (deeper = more); some areas/planets may charge tolls. Owner REJECTED "no space combat in EA" — space fighting is core to space travel; scope being grilled in round 16. Q27 NPCs sell basics at fixed prices, buy anything at ~40% (price floor). Q28 one home station in EA. Q29 stash starts small, upgrades cost credits + raid parts. Q30 raids 20 min, late-opening extracts, timeout = death.

**Round 16 (2026-11-13), reconfirms the earlier ship decisions above. CHECK THIS FILE BEFORE ASKING; the owner noticed a repeat question.** Q31 NPC pirates on deeper routes plus player interdiction in lawless sectors; home safe zones have no PvP. Q32 ship combat is top-down (bird's eye); boarding drops into a side-view fight. Blowing a ship up is possible, but boarding pays more. Q33 the hold is at risk, never the stash; repairs are a credit sink; hull 0 = ship lost (free bad shuttle, per the earlier decision). Q34 upgrades AND buying other ships, both in EA. Q35 build order: online raids → travel (fuel, tolls) → NPC pirates → PvP and boarding. IMPORTANT: space travel and space combat are the SAME seamless top-down screen. The only screen change is when someone boards (to side view).

**Round 17 (2026-11-13):** Q36 raid cap 8 players (typical ~6; late joiners fill slots). Q37 normal raids have a 20-min hard cap, mostly 8–15; boss derelicts have a 30-min cap. Q38 NO player cap in space, never bar entry ("there cant be a limit"). Tech answer: one shared world per sector, and the server only sends ships near you (interest management, same idea as fog culling). Q39 boarding: the attacker latches, both ships stop and are exposed to third parties, a ~5-min side-view fight on the defender's ship, the defender controls doors. TIMEOUT = THE ATTACKER LOSES: the boarding fails, the boarders are ejected, the latch breaks and the defender keeps the hold. Q40 safe logout only when docked; a disconnect in space drifts 2 min (attackable), then returns you to the last dock. Q41 a party can crew one ship (pilot/gunner/engineer) or fly separate ships; NPC crew fill empty seats later.

**Round 18 (2026-11-13):** Q42 dying in a lawless town costs only what you carry on foot (not the hold or stash); respawn in the ship medbay with a credit bill. Q43 theft only from NPC shops and stalls, no pickpocketing players. Q44 only NPCs are witnesses. Q45 EA contracts: retrieve, hunt, haul (contraband haul pays more). Q46 party members each get the full reward; solo completion gives ~+25% credits and XP plus a solo record. KEEP THE PLAYER CARD UNCLUTTERED: show at most one highlight (e.g. the best solo feat), with full records behind a click. Q47 no login rewards or dailies; the board refreshes itself. Q48 EA towns = the shared hub plus one lawless town.

**Playtest grill (2026-11-13, issue #176):** Q49 armor can be equipped/swapped mid-raid with a 2–3 s equip time, interrupted by hits. Q50 the owner likes auto-heal ("fills HP the most without wasting"), but it must be communicated, and the choice system must generalize to non-HP consumables and multiple throwables; follow-up Q50b asked. Q51 grenade throw follows the aim angle (aim up = lob), hold to charge distance. Q52 new infested-ship mobs: spitter (ranged acid), small fast crawler swarm, brute (armored charger, breaks doors), PLUS a flying enemy to break up the big rooms.
**Q50b (starting point; the owner says it's subject to change):** three quick keys (Heal, Throw, Use). Tap uses the selected item; hold opens a radial wheel of that category from the bag. The Heal wheel's first entry is "Auto" (the default: heals the most without wasting HP). A HUD icon shows what each key will use. **Q53** flyer = vent moth: hangs on big-room ceilings, drops on hearing you, swoops in an arc and goes back up; dies in 1–2 hits but is hard to hit; attracted by the flashlight.
**Overworld playtest (2026-11-13):** ship controls feel like Asteroids; the owner wants something more sophisticated but is unsure what (proposed: WASD strafe with flight assist, hull faces the mouse, turrets aim at the cursor). A nav map (M) plus HUD edge markers are needed; the owner didn't know other docks existed. Filed for Sam.
**Flight grill (2026-11-15, final):** the ship has 4 visible jets, one per side; WASD fires each one (W = bottom jet, the ship goes up), the jets combine, and the ship keeps inertia. The hull does not rotate; only the turret follows the mouse (keys and mouse stay separate). Flight assist (on by default, F toggles it) brakes with visible opposing jets and burns fuel; off means coasting, cheaper for long trips. Shift boost; heavier ships are slower. Nav map: HUD edge arrows with distance/fuel, M sector map, click a waypoint, first-undock hint. Autopilot = late-game unlock. #201, agage-JG.
**Per-ship controls (2026-11-15):** each ship type has its own flight scheme. The starter ship uses the 4-jet non-rotating scheme; a future super-fast interceptor uses Asteroids-style rotate+thrust with sharp turning. Ship variety = control variety.

**Round 19 (2026-11-17):** Q54 was a REPEAT: a free kit already exists (design.md ~628: pistol + 24 ammo when the loadout has no gun; ~720: scav run with a free random cheap loadout on a ~15 min cooldown). Grep docs/design.md too before asking. Q55 a found blueprint is learned permanently, or kept unlearned to trade or sell. Q56 salvage junk at the workbench into ~50% of its crafting materials. Q57 player-placed bounties: when a Wanted player kills you, you can put credits on their head; no collecting on your own party member; it pays out only after it has been up 10 min. Q58 three space factions: the Authority (polices safe sectors, refuses docking to Wanted players), Free Traders (hubs, contracts) and Pirate clans (lawless sectors, fences). Standing comes from business and contracts, never a good/evil meter.
**Round 20 (2026-11-17):** Q59 faction standing unlocks better contracts, discounts (≤15%) and SEVERAL unique ships/blueprints per faction; low standing means worse prices and fewer contracts, never being hunted. Q60 EA ships: starter shuttle (4-jet, small hold), hauler (4-jet, big hold, slow), interceptor (rotate_thrust, fast, tiny hold), plus a 4th (owner wants one more; see round 21). Q61 crafted "parts" = weapon attachments (scope, extended mag, suppressor) and ship modules (hold expander, fuel tank, shielded hold), made from blueprints. Q62 common blueprints drop anywhere; rare ones only from bosses, vaults and high-danger planets. Q63 a player bounty stays up until collected, or you pay it off at an Authority station for the amount + 25% (a credit sink).
**Round 21 (2026-11-17):** Q64 4th EA ship = gunship: 4-jet, heavy, medium hold, two extra turret seats so a party of up to 3 can crew one ship (one pilots, the others man turrets). Q65 guns have 3 attachment slots (muzzle, optic, magazine); pistols have only muzzle and magazine. Q66 ship module slots: shuttle 2, interceptor 1, gunship 3, hauler 4 ("good for now"; may be retuned later). Q67 faction unlocks: Authority = gunship, bounty-tracker module (shows Wanted players nearby), armor blueprint; Free Traders = hauler, hold-expander blueprint, cheaper docking; Pirate clans = interceptor, shielded-hold module, suppressor blueprint. The starter shuttle is free for everyone.
**Round 22 (2026-11-17):** Note: design.md line ~778 already has typed module slots (category + size), so Q66 counts are the total slots per ship. Q68 when a ship is destroyed, everyone aboard ejects in escape pods that drift to the nearest safe hub, keeping their personal gear; only the ship and hold are lost. Pods can be shot down in lawless sectors (that costs personal gear). Q69 the hold belongs to the ship owner, and each crew member gets a locked hold tab the owner can't take from. Q70 five standing tiers per faction (Unknown, Known, Trusted, Respected, Honored), with unlocks at Trusted, Respected and Honored. Authority and Pirates are rivals (work for one slightly lowers the other); Traders are neutral. Q71 attachments stay mounted on the gun and drop with it on death; removing one is a manual action (a looter gets the gun with its attachments).
**Round 23 (2026-11-17):** Q72 attachments can be swapped anywhere the inventory opens, including mid-raid: ~3 s per swap, no shooting while swapping. Q73 escape pods fly home for ~60 s in real time (huntable in lawless space), skippable in safe sectors. Q74 attachments never wear out (only guns and armor have durability). Q75 faction standing never decays; it changes only through what you do.
**Round 24 (2026-11-17):** Q76 the EA contract board has fetch, kill (boss or NPC pirate), timed delivery (hauler) and bounty contracts; smuggling and passenger contracts come after EA. Owner: these are a starting set, not a cap; new kinds can be added later. Q77 market board: the seller pays a 10% fee, max 10 listings per player, listings expire after 48 h back to the stash, and Free Trader standing lowers the fee by up to 5%. Q78 party rewards: every member gets full XP and standing; credits are split evenly. Q79 each hub has its own market board (regional prices, hauler trade routes).
**Round 25 (2026-11-17):** Q80 hubs and towns trade a handful of NPC goods (ore, fuel cells, medical supplies, alien artifacts), each cheap where it's produced and dear elsewhere. Q81 heavy selling dips a good's local price; it recovers over a few hours. Q82/Q83 the EA sector has the central hub station (Free Traders, safe, home docks, start), one friendly town planet (Authority: bounties and payoffs, clinic) and one lawless town planet (Pirates: fence, smuggler, fight pit). Each has its own market board. The owner wants MORE than hub + 2 towns: 1-3 more planets (round 26).
**Round 26 (open, 2026-11-17):** Q84 the owner wants MORE than 7 EA places, at least more derelicts. Proposed so far: hub, friendly town, mining colony (neutral trade), infested colony ship, wrecked freighter, lawless town, dead research station. Next: grow the derelict list (e.g. a surface crash site, more variants). The grill paused here at tkneeland 99% weekly; the owner continues on tommykneeland, using ~/Downloads/derelict-grill-notes.md.

**Round 27 (2026-11-19):** Q85 (#335) the owner asked what separates the free pistol from the scav kit, given farming risk; superseded by Q85b. Q85b ONE free thing: the random scav kit, only for a truly broke player (no gun in loadout or stash, and fewer credits than the cheapest gun), on a 15 min cooldown. Scav kit items sell for 0, can't be traded and can't be salvaged into crafting materials: useless except to get a broke player back on their feet. The always-there free pistol is removed. During the cooldown you raid unarmed or wait ("if you keep dying, too bad, wait 15 mins"). Q86 (#309) armor is equipped only through the 4 vertical armor slots in the raid bag, Minecraft style. No ctrl-click. Shift-click auto-swaps armor. The swap stays timed (2.5 s, half move speed, cancelled by damage/jump/fire). Q87 (#347) the owner doesn't want complex controls: when the flashlight battery dies and a spare is in the bag, it swaps in automatically (normal swap time). The manual battery-swap action is removed from keyboard and pad. Holding View toggles the minimap on a pad.

**Round 28 (2026-11-19), overrides Q62:** blueprints are some of the rarest, highest-tier loot in the game. They spawn rarely and only in the most guarded loot spots, never from ordinary crates or mob bodies. On the infested colony ship they're found ONLY in the locked chest room (the locked strongroom/vault crates), not on bodies and not on the captain. Other derelicts follow the same rule: only their top locked loot room.

**Round 29 (2026-11-27), overrides #380 O4:** selling or salvaging a gun with attachments mounted is allowed; the attachments go with it, no "remove attachments first" step (saves the user extra unneeded clicks). The trader pays the gun plus each attachment at its own 40% sell price; the workbench returns the gun's salvage plus each attachment's own salvage (3/4/6 scrap), so salvage never gives more than the parts. Online follows the same rule, server-side (#687).

**Round 30 (2026-11-27), #688:** (alloy costs superseded by the #710 follow-up below: now 3/6/10) Q25/Q29 stash upgrades are fixed at three tiers of +2 rows, bought in order from the stash screen: 10x8 to 10x10 (1000 cr + 5 alien alloy), 10x12 (2500 + 10), 10x14 (5000 + 20). The alloy comes out of the stash. The tier lives on the profile and the server decides it online (the upgrade is an intent; the client never names its stash size). The stash grid scrolls past 8 rows so the screen still fits 640x360. Design in design.md, Stash upgrades.

**Round 30 follow-up (2026-11-28), #710:** owner decision on #1 (option B): the stash upgrade alloy cost is cut from 5/10/20 to 3/6/10, credits stay 1000/2500/5000. Alien alloy is 2x2 and does not stack, so 20 alloy for tier 3 filled 80 of the 120 cells of a 10x12 stash; 10 alloy fill 40.

**Round 31 (2026-11-27), #689, replaces the "stays put" extract rule:** Q-stash-full the owner: when an extract does not fit the stash, "result screen of the raid has you reconcile it, and you pick what you keep vs don't take." The result screen shows the stash plus the overflow; the player drops stash items or overflow items; whatever is not kept is left behind (gone). They cannot leave the screen with unresolved overflow, so nothing rides silently into the next raid (quitting mid-way leaves the rest behind). Online the server computes the overflow and applies keep/discard as intents. Built (#689): keep places via the stash's auto-placement (no manual cell dragging); design in design.md, Persistence.
