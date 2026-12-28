# Derelict: design

A 2D side-view platforming extraction shooter set in vertical alien ruins. Settled in the grilling session on
2026-11-12. Changing a decision here is a design change: update this doc in the same PR.

## Core loop

Gear up in the hub town → drop into a raid → loot, fight, ally up → **extract** (reach an exit point before the timer
ends and keep everything) or **die** (lose everything except the secure pouch) → upgrade in town → repeat.

## Structure

- Persistent hub town plus raid instances. Raids run on **dedicated headless Godot servers** (server-authoritative; a
  player host could cheat loot).
- Hub party of up to 3 (grill Q15); a raid holds at most 8 players, typically about 6, and late joiners fill slots
  (grill Q20, Q36). Bigger groups also form in raids through alliances (see Social).
- Business model: buy-to-play with cosmetic-only purchases. Nothing that gives an in-raid edge.
- Engine: Godot 4.6, GL Compatibility renderer. On macOS it runs through ANGLE (Metal-backed,
  `rendering/gl_compatibility/driver.macos="opengl3_angle"`): native OpenGL froze the game on a secondary, non-native
  display (#19). On a Mac with an AMD GPU, ANGLE stalls for 5-6 s waiting on the GPU mid-draw, so the game sets
  `ANGLE_FEATURE_OVERRIDES_ENABLED=useShadowBuffersWhenAppropriate` and relaunches itself once, as the variable must be
  set before ANGLE starts (#819, `scripts/mac_gpu_fix.gd`). Game flags, user args and a scene path carry over to the
  relaunch; engine flags (such as `--resolution` or `--position`) do not. A run with `--log-file`, `--write-movie`,
  `--main-pack`, `--quit` or `--quit-after` is not relaunched, as losing one of those would break it. The relaunched
  process is given `--log-file` for the usual `user://logs/godot.log`, so the logs rotate once a launch. The process the caller started exits at once: its exit code and Ctrl+C no longer follow the game. Opt out
  with `--no-mac-gpu-fix` (`godot --path . -- --no-mac-gpu-fix`, or the exported binary with `++ --no-mac-gpu-fix`).
  Runs under the editor debugger, `-s` script runs, opted-out runs and runs with the flags above are not relaunched,
  so they can still freeze.

## World

- Side view, pixel art: 16px tiles, 640×360 base resolution, integer scaling.
- **Text** (#56): one pixel font for every label, toast, HUD readout, the raid result, the stash screen, the loot panel and
  damage numbers: Silkscreen (SIL OFL 1.1, from google/fonts; source `assets/fonts/src/silkscreen.ttf`, license
  `assets/fonts/silkscreen-OFL.txt`), built by `tools/font/build_font.gd` into `assets/fonts/silkscreen.res` (a saved
  FontFile needs no import, so a fresh clone loads it on its first run), set as the project's default theme font (`gui/theme/custom_font`, which also replaces `ThemeDB.fallback_font`
  for `draw_string`). Antialiasing, hinting and subpixel positioning are off and no system font fallback, so
  every glyph pixel is fully on or off. It is drawn on an 8 px em: UI text uses size 8, big text (raid timer, raid
  result) 16; never a size that is not a multiple of 8. Text is drawn into the 640×360 viewport and upscaled with
  the integer stretch, so it stays crisp at 1× to 4× and in fullscreen. Silkscreen is caps-only (lowercase draws as
  caps). Its wider glyphs moved the loot panel to 18 px cells (from 14: a 16 px item rect, so icons draw 1:1 and
  the 8 px count fits; it was 6 px) and its controls hint under the grids, and the HUD readout wraps left of
  the minimap. The trader tab (x=470, 170 px to the edge) uses a short hint and clipped 150 px stock rows; `tests/test_font.gd`
  measures every stash trader, pause menu and tutorial prompt string against the 640×360 viewport.
- **Line-of-sight fog**: you only see what your character could see. Walls and floors hide enemies; sound cues show
  where they are.
  - Prototype rules (#2): sight is cast from the player's eye, the shoulder (20 px up standing, 9 px crouching), so
    crouching behind cover lowers your view. Only solid tiles and closed doors block sight; one-way platforms and
    ladders do not (the same rule as bullets). Terrain fog is classified per 16 px tile but drawn soft (#19): one fog-alpha pixel per tile,
    scaled up with linear filtering, so fog edges blend over a tile instead of showing hard squares. Tiles in sight
    are clear, terrain you have seen stays dimly visible under 0.55 fog (explored memory), and never-seen terrain is
    near-black fog. Fog fades instead of popping: a tile clears in about 0.1 s and fogs over in about 0.3 s. Open
    air (the clear colour, 0.13/0.13/0.18) is kept clearly lighter than fog (0.02/0.02/0.035) so fog reads as fog.
    The fade is cosmetic only: enemies are still shown and hidden instantly by exact line of sight. Enemies, bullets and
    hit effects are shown only while one of their sample points is exactly in sight, and are never remembered; a wall
    spark is judged 3 px in front of the wall. Extract zones, their labels, the power switch, loot crates and doors are
    world features: they are dimmed and remembered with the terrain. Bodies (dead mobs, a dead player) are entities: hidden
    when unseen, like a living mob. The fog is client-side presentation only and decides no damage, loot or
    extraction. The fog is scoped to its World2D (#261): it hides and reveals only entities in its own world, so two client
    views in one process never hide each other's entities. Sight and muffle queries given a node or world
    (`FogOfWar.point_in_sight(p, where)`, `Sfx.play_at(..., where)`) answer for that world only; a query without one
    still counts every world's fog (most `Sfx.play_at` callers, until the network slices pass their world). The sight
    polygon is a pure function of (eye, view rect, space state) that the server can call without a camera.
- **HUD minimap** (#23): top-right, under the raid timer, a semi-transparent dark panel with a 1 px border showing a
  128×64 px window of the map at 1 px per tile that follows the player, clamped to the real map bounds (#184: the
  bounding box of the placed rooms, not the whole grid, so empty grid cells never show as filler; if the map is smaller
  than the window in an axis the panel shrinks to the map). It reveals only
  explored terrain: its source is the fog's seen memory, so a tile appears once it has been seen (solid tiles light,
  platforms and ladders amber, open explored air dark-tinted, never-seen tiles transparent). The player is a bright
  blinking dot. Extracts and the power switch get markers once one of their tiles is seen; an extract glows only while
  open. Enemies are never shown. With no fog (or fog disabled) the whole level is shown. M hides or shows it.
- **Dark raids and the flashlight** (#61): raids should feel like dread. A level with `Level.dark` (on for the
  derelict) gets a `CanvasModulate` tint of `Color(0.22, 0.22, 0.27)` (#117; #61 shipped 0.12/0.12/0.16) over the world canvas (`Darkness`,
  `scripts/light/darkness.gd`); the HUD is on a CanvasLayer and stays unaffected. The fog of war is still the
  authority on what is visible; light only changes what you can make out. The player carries a `Flashlight`
  (`scripts/light/flashlight.gd`): a PointLight2D with a cone texture generated in code, shining from the shoulder
  along the aim, about 160 px long with a 25° half-angle, plus a small soft circle (about 24 px) so you always see
  your own feet, and a brief muzzle light on each shot. **V** (the `flashlight` action; F is the consumable key)
  toggles it with a `flashlight_click`; it starts on. The light is your vision and also gives you away: a mob's
  notice range (`Mob.notice_range_for`) doubles when your light is on and the mob is within the cone half-angle +
  10° of the beam, drops to 60% when your light is off, and is unchanged otherwise. Dim red emergency lights
  (`Level.emergency_lights`) mark every extract and the power switch, plus the rooms' `L` markers and the `l` markers
  that roll in (half of them), so which lights work differs per raid. The fixed debug layout keeps its 6. Shadows (#96): every light in a raid (the flashlight's cone, feet and
  muzzle lights, the headlamp, the emergency lights and so the lair's) has `shadow_enabled`, so light stops at solid
  walls and closed doors. The tileset has an occlusion layer: `T_SOLID` has a full-tile `OccluderPolygon2D`;
  platforms and ladders have none. A `Door` (and so the `VaultDoor`) carries a `LightOccluder2D` the size of the door,
  `visible` while it is closed and hidden once the open slide finishes (the same moment its collision goes). The
  shadow filter stays at the default `SHADOW_FILTER_NONE`, the cheapest on the Compatibility renderer. Emergency
  lights are placed in open air (a test checks no light starts in or on a solid tile), because a light inside an
  occluder goes dark. Mob noticing is unchanged; this is only what you see. The fog still hides things through walls. Flashlight upgrades are a later ticket.
- **Flashlight battery** (#143): the flashlight runs on a battery (`FlashlightBattery`,
  `scripts/light/flashlight_battery.gd`, owned and ticked by the Player; numbers in `LightTuning`). A full charge is
  240 s (4 min) of beam. It drains only while the flashlight is on and carried (a `Flashlight` node fits it, so lit
  raids never drain it); the headlamp is free. Below 20% the cone's range and energy fade linearly with the charge to
  60% at empty, and the beam drops out for 0.08 s now and then (about 0.6 times a second; presentation only, so mobs
  still read `flashlight_on`). At 0 the light switches off, and V will not turn it on: an `empty_click` plays instead.
  **Swap: automatic** (#347, grill Q87: keep the controls simple; there is no manual swap action on keyboard or pad).
  The moment a fitted battery is empty and a `battery` is in the bag, the swap starts by itself; it takes 1 s
  (`reload_start` / `reload_finish` clicks, no new sounds), then uses one battery and refills to full. The light stays
  off until V is pressed again. A low (not empty) battery never swaps by itself, and with no spare it stays empty.
  A spare dropped mid-swap refills nothing. The server decides it in the battery tick (no client intent). Firing and moving are not blocked. The `battery` item is 1x1, stacks to 4, 0.2 kg, value 50; crates roll
  it at weight 10 (1-2), and the trader sells it singly from level 1. The HUD shows a small cell left of the weapon
  bar (`BatteryGauge`, same cell style): "LT" / "OFF" and a charge bar (green, yellow under 50%, red under 20%), "SWP"
  with the swap's progress mid-swap; hidden in lit raids. The charge is saved in the profile (`battery`, a 0..1 float;
  missing in older saves = full, no version bump) and carries over between raids whatever the outcome (the flashlight is
  not loot). A networked server runs the same drain, swap and save for each avatar (#326). **Debug**: the charge still
  drains and the auto-swap uses real spares only (no free spare), so the low and empty states stay playable in debug.
- **Lit terrain** (#117): playtest said walls and floors were always black. Two causes: the 0.12 ambient, and the
  full-tile occluders from #96, which put every pixel of a solid tile behind its own front edge, so no light ever
  landed on terrain. Fix: **inset occluders on open faces.** Each solid cell gets one of 15 alternative tiles of
  `T_SOLID` (`Level._light_faces`, bits N/E/S/W for the sides that face a non-solid cell; off the map counts as
  solid) whose occluder is pulled in by `LightTuning.FACE_DEPTH` (6 px) on those sides only. Light lands on the first
  6 px of every wall and floor face and stops past it; sides touching another solid tile stay flush, so a wall of
  tiles has no gap to leak through, and a one-tile wall keeps a 4 px occluder. Collision is the full tile as before,
  and alternative 0 (anything placed without the pass) keeps the full occluder. Rejected: shrinking every occluder
  (gaps between neighbouring tiles leak light through walls); one-way `cull_mode` on the tile polygon (tried: each
  tile's back edges shadow the next tile along a floor, so only the cells nearest a light lit up); a separate
  terrain light mask or an unshadowed fill light (terrain behind a wall would light up, so walls stop reading as
  walls); rim lighting (a shader, more cost on the Compatibility renderer for the same look). The ambient is raised
  to 0.22/0.22/0.27 so terrain silhouettes always read faintly. **Every lighting number lives in
  `scripts/light/light_tuning.gd` (`LightTuning`)** with comments; Darkness, Flashlight, Headlamp and Level read it.
  Captures: `godot --path . -s tests/capture_lighting.gd` writes `test-results/lighting-before/` and
  `test-results/lighting-after/`.
  Perf (#121): every shadowed light costs a render pass, and a dozen of them took a raid from 60 fps to ~10 on a Mac GPU, so `ShadowBudget` (wired in `main.gd`) keeps `shadow_enabled` on only the 3 emergency lights nearest the player; the flashlight and headlamp always cast.
- **Raid ambience** (#54): no music in raids, only dread (`Ambience`, `scripts/fx/ambience.gd`, wired in `main.gd` for
  dark levels). A 4 s seamless looping drone (`ambient_drone`, its own `AudioStreamPlayer` on the `SFX` bus) ducks
  -8 dB for 0.4 s after each player shot, then recovers over 0.5 s. Every 30-90 s one of five Minecraft-cave-style
  one-shots (`eerie_groan`, `eerie_creak`, `eerie_thud`, `eerie_hiss`, `eerie_clank`) plays positionally (`Sfx.play_at`)
  from a random direction 200-400 px from the player. About half of the existing emergency lights flicker
  (deterministic dips to 10-50% brightness, 12 steps per second); no second light set. Two of the flickering lights
  also throw an occasional `Fx.spark` with a `spark_crackle`. Schedule, picks, offsets and flicker are pure functions
  of `level.loot_seed` (so a raid is reproducible per seed). **Ambience bus (#100)**: the drone and the eerie one-shots play on an `Ambience` bus at -6 dB (in `default_bus_layout.tres`, created in code if missing) that feeds the SFX bus; `ambience_volume` (0..1, `[audio]` in settings.cfg) scales it further. **F9** (`toggle_ambience`) toggles the drone and the eerie
  sounds with a HUD toast, saved in `user://settings.cfg` (`[audio] ambience`); it is a player setting, not debug.
  Gunfire and other SFX are untouched; the crackle is not gated by F9.
- **Doors** (#45, `scripts/door.gd`, `class_name Door extends StaticBody2D`): 1 tile wide and 3 tall (16×48), origin
  at the feet. Closed, a door is on the solid world layer, so it blocks movement, bullets (they stop and spark on it as
  on a wall), grenade blasts, mob sight and the fog's sight rays; the fog also casts rays at a closed door's four
  corners (`LineOfSight.polygon` extra corners), so its edges are as exact as a tile's. E within 24 px of the door's
  feet toggles it, but a container in range always takes E first (`Looting.interact` tries a door only when no
  container is in range). The panel slides up over 0.25 s and the collision changes only when the slide finishes; a
  door that finishes closing on a body in the doorway slides back open. A patrolling mob blocked by a closed door
  opens it and waits for the slide (`Mob.can_open_doors`); crawlers set it false and turn back; **brutes break them** (#189, `Door.break_open`: the door is open for good at once, never closes again, and the smash is heard like a toggle; `VaultDoor.break_open` refuses, so the vault door stays locked and is a wall to a brute). Gunners don't chase
  (they fight standing), so patrol is their only door path. Opening or closing plays a positional `door_open` /
  `door_close` and calls `Mob.hear` on every mob within 120 px except whoever toggled it. Doors (`Level.door_spawns`, spawned
  by Main) stand in 3-tile wall gaps: about a third of the used side sockets between rooms (by seed) and every `D`
  marker in a room. The fixed debug layout keeps its 4. A door's gap tiles are air, so the reachability test treats doors as open.
- **Captain's vault** (#93, `scripts/vault_door.gd`, `class_name VaultDoor extends Door`; room `data/rooms/vault_strongroom.txt`,
  tag `vault`): every assembled map has one vault room (`RoomLayout.vault_cell`, role `vault`), at least 3 rooms from
  the start. A raised strongroom alcove holds 2-3 top-tier crates behind a locked door (`K` marker = the door's feet,
  `T` = crate spots; the layout keeps 2-3 `T`). E at the door (`Looting.toggle_door`) makes the simulation check the
  player's bag and secure pouch for the captain's ID card (`captain_id`); a client never decides. With the card the door
  opens and stays open (nothing toggles it again; mobs can't open it) and the card is **not** used up (it stays a
  quest item for a later NPC hook). Without it a floating "LOCKED — captain's ID" shows above the door for 1.5 s (#181: a black-outlined `WorldLabel`, `scripts/fx/world_label.gd`; in a dark raid it is moved onto the untinted `Darkness.TOP_GROUP` layer, like damage numbers, so the tint does not dim it, and it registers with the fog so it only shows while the door or the air beside it is in sight. The power switch's "[E] POWER" prompt does the same, and an extract's name gets an outlined untinted copy over its dim in-place text while the zone is in sight; `tests/test_labels.gd`). The
  crates (`Looting.spawn_vault_crates`, `LootContainer.vault_crate`) roll 3-4 times from `LootTable.VAULT` (rifle, medkit,
  alien alloy, helmet, plate carrier, greaves, combat boots; none of the common crate items). The door gap is air, so the
  reachability test counts the vault interior as reachable through it. Tests: `tests/test_vault.gd`.
- **Room-chunk derelicts** (#35): a raid map is assembled from hand-made **room chunks**, randomly per raid, so the
  layout is new every time while every room is hand-made. The goal is that players don't notice a few room designs
  being recycled: the pool grows towards 60+ rooms; the pool ships 57 (47 rooms for the normal, start, extract, power and set-piece roles, 26 of them added in #101, plus the captain's lair, #34, the vault, #93, and 8 big rooms, #118).
  - **Rooms** are 16×9 tiles (one 256×144 px screen) in `data/rooms/*.txt` (`RoomChunk`, `scripts/rooms/`), each
    with an `id`, `tags` (`start`, `extract`, `power`, `set_piece`, `boss`, `vault`, `normal`), a `theme` (`quarters`, `engine`,
    `cargo`, `medbay`, `bridge`) and an optional `name` (extract labels). Theme is a tag only for now.
  - **Big rooms** (#118): a room file may declare `size: 2x1` (cells across x down, 1-3 each way); it is then
    `16*x` by `9*y` tiles and covers that many grid cells, e.g. a 32x9 cargo hold, a 16x18 engine shaft, a 32x18 hangar.
    Its outer ring is solid; the inner cell lines are open interior. The socket rules hold per covered cell: door
    sockets at rows 5-7 of every cell row on both side walls (so they line up with 1x1 neighbours), and columns 7-8 of
    every cell column free of solid tiles from ceiling to floor, with no platform on the standing row above the floor.
    A ladder from the room above runs down the whole tall room. Big rooms are tagged `normal` only (the special roles
    stay in 1x1 rooms). Tall rooms carry their own ladders (`H`) from the floor to a mid-level landing under the upper
    door sockets, so a full bag can always climb out. The pool has 8: `cargo_hold`, `quarters_mess_hall`,
    `engine_turbine_hall` (2x1), `bridge_command_spine` (3x1), `engine_shaft`, `medbay_atrium` (1x2), `cargo_hangar`,
    `engine_reactor_core` (2x2).
  - **Layout** (`RoomLayout`): a grid of 8×4 room cells (4 floors, 128×36 tiles). **Shape first** (#118, grids of 24+
    cells): 1-4 cells on the grid's border above the bottom floor are left **empty** (solid hull), each only if the
    rest stays connected, so the silhouette differs per raid; then 2-4 big rooms (at most 10 cells together, keeping 4
    bottom-floor cells for 1x1 rooms) are placed on free cells, preferring rooms unused on this map and not seen last
    raid, mirrored at random; every other cell gets a 1x1 room. A seeded depth-first spanning tree connects every
    room (a big room is one node; each connection is one cell edge between two different rooms), plus 2–5 extra
    connections as loops. Room distances (extracts far from the start, the vault, the power switch) count rooms, so
    crossing a big room is one step. The world, camera limits, fog and darkness still span the whole grid;
    an empty cell is just solid tiles, never seen by the fog. The minimap (#184) spans only the placed rooms' bounding box, so empty cells at the edges never show. A used side socket is a 3-tile doorway
    (about a third get a door); a used vertical socket is a ladder in column 7 through the floor; unused sockets stay
    solid wall. One start room anywhere; 2–3 extracts plus a paid smuggler extract (#98), all at least 4 rooms (over open sockets) from the start and far
    from each other; the last of the 2–3 placed is the conditional one, opened by the power switch, which sits at
    least 3 rooms from the start; one boss lair per map (#34, the `boss` role: on the bottom floor, at least 2 rooms
    from the start when the layout allows; the map is one connected graph, so it is always reachable); one vault (#93, the `vault` role, at least 3 rooms from the start); one set-piece
    room per map; the rest normal rooms.
  - **Variation:** each placement is mirrored at random; `?` crates and `l` lights roll in half the time; 6 gunners,
    2 scavengers (on leftover `m` spots), 3 crawlers, 3 spitters, 0-2 brutes and 8 crates are drawn from the rooms' markers by seed and spread over the floors. A room is picked
    per cell from those tagged for its role, preferring rooms not yet on this map and not next to the same room.
  - **Avoid last raid:** the room ids of a raid are stored in the profile (`last_rooms`) or, with no profile, in
    `user://last_rooms.txt` (`RoomHistory`), and the next raid prefers other rooms. It is a soft avoid: when a
    role's pool runs out, seen rooms are used again.
  - **Determinism:** the whole map (tiles, rooms, mirroring, variants, doors, mob and crate picks) is a pure function
    of `Level.layout_seed`, the avoid list and the room files (loaded in file-name order), so a server can hand
    clients the seed and they build the same derelict. Main rolls the seed in `_enter_tree`, before the level is
    ready. `Level.fixed()` keeps the old hand-placed 160×68 map as a debug layout; tests with fixed coordinates use it.
  - Exports must include `*.txt` (`data/rooms/` is not a Godot resource).
- **How to add a room:** copy a file in `data/rooms/`, give it a unique `id`, `tags` and a `theme`, and draw the 9
  rows of 16 characters. Legend: `#` solid, `-` one-way platform, `H` ladder (a `-` right above an `H` is its top),
  `.` empty; markers on empty cells: `P` spawn (start rooms, exactly one), `m` gunner (or scavenger), `c` crawler, `a` spitter, `b` brute, `w` crawler swarm, `v` vent moth perch (big rooms only, on an empty cell directly under a solid tile), `C` crate, `?`
  crate half the time, `X` extract zone (one run of 3+ on a row, extract rooms), `S` power switch (power rooms,
  exactly one), `L` emergency light, `l` light half the time, `D` door (needs a 3-tile gap under a solid tile), `B`
  the captain's spawn and `V` a crawler vent (boss rooms: exactly one `B` and at least two `V`, both standing).
  Rules: the outer ring is solid; rows 5–7 next to each side wall stay open (side sockets); columns 7–8 have no
  solid tile and no marker except lights in rows 1–7 (ladder shaft), and no platform on row 7 there; markers that
  stand need a floor under them. Keep it fun and reachable (#58): at most 3 tiles up and 3 across between surfaces,
  floor obstacles at most 2 tall so a full bag gets through, and no ledge in the top two rows (no headroom). Then run
  `tests/test_chunks.gd`: it validates every file and runs the reachability check on 20 seeds. A big room adds a
  `size:` line and draws `9*y` rows of `16*x` characters; tall rooms need a landing at the door rows of each cell
  row and a way up (ladders) for a full bag. `tests/capture_bigrooms.gd` draws map overviews to
  `test-results/bigrooms-*/`.
- Three vertical layers: surface (open, sniper-friendly) → ruins (tight corridors, mobs) → deep vault (boss lair, best loot).
- Final target: ~20×10 screens, max 8 players per raid (typical ~6; grill Q20, Q36), 8–15 min raids with a hard cap near 20, and boss raids of 25–35 min (see Overworld). The prototype raid timer is a 20 min hard cap (`Raid.NORMAL_DURATION`, 1200 s) and 30 min (`Raid.BOSS_DURATION`, 1800 s) on a boss derelict, i.e. a level with the captain's lair; the cap is set when the map is built and events and the HUD timer scale from it. First playable: ~10×6 screens, up to 8 players (grill Q20).
- Prototype extracts: 3 fixed exits everyone knows plus 1 conditional (e.g. power the elevator). Standing in the zone
  for ~8s extracts you; damage interrupts it. Timer runs out = MIA (counts as death). Online, a disconnected or silent
  player makes no extract progress (see "Disconnect" under Networking).
- **Extract kinds** (#98): each extract dict has a `kind` and a `hidden` flag. Assembled maps have 3-4 extracts:
  - `open`: always open. The first one placed is always visible, so every raid has a known way out; any further
    open extract is hidden about half the time.
  - `conditional`: opened by the power switch (as before).
  - `smuggler`: every map has one, in an extra extract room, always hidden. It stays closed until the player stands in
    the zone and presses interact (E) with 250 credits: the Raid deducts them from `Profile.get_current()` and saves at
    once (paid once per raid, charged on payment, not on extract). With too few credits the zone reads
    "SMUGGLER — 250 cr (you have N)". Decided in the simulation (`Raid.try_interact`). **Extraction through a paid
    smuggler is instant** (#310): no stay timer and no damage interrupt; a player standing in the open zone leaves on
    the next raid tick (the payment is the cost). Regular kinds keep the ~8 s stay, reset by damage
    (`ExtractZone.extract_seconds`, used by `RaidRun.tick`, so the server's per-avatar runs behave the same).
  - `oneshot`: sometimes the second extract. It seals for good (`SEALED`) once someone has extracted through it; single
    player, so it simply works once.
  - **Hidden** zones are not drawn, and are left out of `Raid.revealed_extracts()` and the minimap, until the fog has
    seen one of their tiles (`Raid.fog`; no fog = everything revealed). Revealed stays revealed.
  - Zone labels and the HUD countdown show the kind; the raid summary says how you left (the exit line, #139). Tests: `tests/test_extracts.gd`.
- **Raid events** (#107, first slice of #78; `RaidEvents`, `scripts/raid/raid_events.gd`, owned by `Raid`): about 40% of
  raids roll one event from the level's `layout_seed` (evenly among four), decided in the simulation; lights, sounds and
  the HUD line only present it. The roll is announced at raid start ("EVENT: ...", top-centre HUD) and again when it
  triggers; the raid summary carries "Event: ..." (#139). **Blackout:** 3-8 min in, every emergency light is hidden for 60 s and
  the ambience drone drops 12 dB; flipping the power switch restores them early. **Infestation surge:** 3-12 min in, a
  map-wide crawler screech, then 3 extra crawlers 3 s later at out-of-sight room spawn points 128-640 px from the player
  (Main instantiates them). **Hull breach:** from the start one extract (`ExtractZone.breach()`, labelled BREACHED, not
  reopened by the power switch) is closed for the whole raid; at least one non-conditional extract always stays open.
  **Supply drop:** halfway through, a `LootTable.VAULT` crate appears in a far crate spot with a cyan beacon light and a
  map-wide beacon sound (existing `timer_warning`; no new sfx). Debug key **Y** forces the next event (cycles
  blackout, surge, breach, supply) at once. Tests: `tests/test_events.gd`. Networked (#457): the dedicated
  server runs the blackout and sends it to every live client as a `BLACKOUT` event (see "Raid events (D3)").
  The surge's screech and the supply-drop beacon also reach networked clients (#494; see "Raid events (D3)").

## Movement and combat

- WASD to move, mouse to aim and shoot.
- Grounded by default (jump, crouch, ladders, ropes). Grapple, jetpack and dash come from **gear you can lose**.
- **Weight** lowers jump height, climb speed and how well mobility gear works. Heavy hauls take the long way out.
  `Player.weight` is carried kg / capacity and runs past the limit, up to 1.5 (`Player.OVERLOAD_WEIGHT`, #774).
  **Jump** keeps getting worse the further over the limit you are: the velocity factor runs from 1.0 empty to
  `heavy_jump_factor` at 1.5, which costs -19% jump height at half load, -36% at the limit, -44% at 1.25 and -51% at
  1.5 and beyond. **Climb** and **run speed** reach their full penalty at the limit (-55% and -15%) and get no worse
  past it. A bag with no capacity and anything in it counts as 1.5. The HUD states this from half load (#314).
- Every extract must be reachable, and every area escapable, at max carry weight: no mandatory rise taller than the max-weight jump (about 2 tiles).
  "Max carry weight" and "full bag", wherever this document uses them for reachability, mean the worst load: 1.5x
  capacity or more, not the carry limit itself.
- **Jump** (#58, measured by `tests/test_level.gd` running the real Player headless, jump held): empty bag rises
  76.9 px (4.8 tiles) and clears a 99.7 px gap at full run; a load at the limit (weight 1) rises 48.7 px (3.0 tiles)
  and clears 68.1 px; a full bag (weight 1.5, the worst load) rises 37.0 px (2.3 tiles) and clears 60.8 px. Constants
  unchanged: `jump_height` 80, `gravity` 950, `heavy_jump_factor` 0.7. Level rule: free-standing
  platforms rise at most 3 tiles (48 px) above the floor or platform below and sit at most 3 columns across, so an
  empty-bag player always has spare height; mandatory routes rise at most 2 tiles. The level test checks, with a
  2 px margin, that every standable surface is reachable from spawn with an empty bag and every extract with a full bag.
- **Jump input** (#13): a jump buffered before landing (0.12 s) is always a full jump, even if the key was released
  before landing; Space pressed up to 0.12 s before grabbing a ladder jumps off it at once; one press feeds one
  jump; S onto a ladder top always grabs it. A ladder jump with W still held is cut when W is released, as before.
  A bullet fired from inside a body hits that body, for player and mob shots alike (a player standing in a mob
  shoots it, and is shot by it).
- **Guns** (`GunDef` resources, built in `GunRegistry`; ids match the inventory items). Every gun uses the `ammo` item.

  | Gun | Fire | Rate | Mag | Reload | Damage | Bullet speed | Spread | Shot pitch |
  |---|---|---|---|---|---|---|---|---|
  | pistol | semi | 6/s max | 12 | 0.9 s | 18 | 900 | 1.0 deg | 1.15 |
  | smg | auto | 10/s | 30 | 1.2 s | 12 | 950 | 1.5 deg | 1.0 |
  | rifle (1x4) | semi | 1.4/s | 5 | 2.0 s | 55 | 1400 | 0.3 deg | 0.75 |

  Semi-auto fires once per press (one press is buffered through the cooldown). The player carries up to 3 slots, keys
  1/2/3. A switch takes 0.3 s, blocks firing and cancels a reload. Each gun keeps its own magazine. A reload takes
  `min(missing, ammo in the inventory)` ammo items; with none it will not start, except in debug builds, which keep an
  infinite reserve. With no loadout a player carries the SMG only; debug builds start with all three. The HUD reads
  `PISTOL 12/12  [ammo 60]`.
- **Combat feedback** (#31, `scripts/fx/combat_feedback.gd`, presentation only; it decides nothing). `Projectile`
  calls `CombatFeedback.on_hit(target, at, damage, killed, shooter)` for anything it damages (the dummy, and mobs
  later); only bullets whose `shooter` is the player give feedback.
  - Hit marker: 4 small diagonal ticks around the crosshair for 0.15 s. A kill shows a red X for 0.3 s.
  - Damage numbers: a pixel-font number floats up 12 px over 0.6 s and fades; white for a hit, yellow for a kill. It
    is shown only when the hit point is in sight (`FogOfWar.point_in_sight`), so an unseen hit gives the marker but no
    number. In a dark raid (#61) numbers are drawn on a world-space `CanvasLayer` that follows the camera
    (`Darkness.TOP_GROUP`), outside the CanvasModulate, so they read at full brightness; fog hiding still applies.
  - Screen shake: firing 1.2, taking damage 4.0. F8 (`toggle_shake`) turns shake off or on with a HUD toast, saved in
    `user://settings.cfg` (`[video] screen_shake`).
  - Hurt vignette: a red edge vignette on the HUD layer, alpha 0.02 per damage point (0.4 at most), fading over 0.35 s.
  - Muzzle flash: the player's existing 0.04 s flash circle is kept. Each shot also ejects a 2x1 px shell casing
    sideways and up that falls and is gone after 0.8 s, at most 30 alive (the oldest goes first). Casings register
    with the fog like bullets, so they are hidden when unseen.
- Visible projectile bullets (no hitscan). Single HP bar, armor that soaks damage and degrades (see Armor), heals that take time (see Meds).
- **Meds** (#32): `bandage` (1x1, +20 HP, 2 s) and `medkit` (1x2, +60 HP, 5 s); `ItemDef.heal` / `use_time` mark an item
  as a med. F (`use_med`, the Heal quick key, see Quick-use keys) uses the selected med; on **Auto** (the default) that is `best_med()`: the
  smallest whose heal covers the HP you are missing, else the largest carried (20 missing: bandage; 30 or 70 missing: medkit). It does nothing at full HP, mid-reload or with no meds, and debug builds get no free meds. While
  using a med you move at 50% speed; pulling the trigger, jumping or taking damage cancels the use and keeps the item.
  The item is consumed, and the HP added (capped at max), only when the use completes. The heal lives in the player
  simulation (`Player.start_med` / `cancel_med`); the HUD only reads `med_using` / `med_progress` and draws a green ring
  (radius 12) around the crosshair. Sounds: `med_start`, `med_done`, `med_cancel`.
- **Quick-use keys** (#182, `scripts/inventory/quick_slots.gd`; a starting point, easy to change): three keys, **Heal** (F,
  pad d-pad down), **Throw** (Q, pad LB) and **Use** (X, pad LT; for future non-HP consumables such as stims, empty for now;
  G and H were rejected as not ergonomic, #60). A **tap** uses the selected item of the key's category and acts on **release**
  (a press cannot yet tell a tap from a hold). A **hold** (`QuickSlots.HOLD_TIME`, 0.25 s) opens a radial wheel of that
  category's items from the bag: aim with the mouse (relative motion past a 10 px deadzone) or the right stick (past 0.5; back
  at centre keeps the entry), release to **select** (release does not use the item; a release with nothing lit keeps the old
  selection). The wheel is centred on the 640x360 view, freezes aim and the gun while open, closes without committing on death
  or when a loot panel opens, and the cursor is warped back on close. The category comes from `ItemDef.quick_category`
  (`QUICK_HEAL` / `QUICK_THROW` / `QUICK_USE`), never from item ids, so new throwables and consumables just set it (a throw still spawns a frag `Grenade`; per-item throw behaviour is future work). The Heal
  wheel's first entry is **Auto** (today's `best_med()`); entries follow `ItemRegistry` order, one per item id. A selection is an
  item id held in memory for the raid (no save data); one no longer in the bag falls back to Auto (Throw and Use: the first
  item). A small HUD cell per key (right of the weapon bar) shows the key and the icon of what a tap would use now (Auto shows
  the med it would pick, marked A); the consuming code stays in `Player.start_med` / `throw_grenade`, which re-check the stack
  is in the bag, so this is client intent only (online quick-use would send the item id and the server would re-validate).
  **H2 resolved by #183:** holding the Throw key (Q / LB) charges the throw (see Frag grenades) instead of opening a wheel, so the Throw
  wheel is off by default (`QuickSlots.THROW_HOLD_CHARGES`, true; false gives it back) and the throw uses the first listed throwable; Heal and Use keep
  their wheel. `QuickSlots.HOLD_OPENS_WHEEL` (default true) is the global
  switch; set it false and holding a key opens no wheel (a hold is a slow tap), freeing the hold for #183.
  *(decided #182/#183, 2026-11-21: keep hold-Q = charge and the Throw wheel off by default; revisit when a second throwable ships)*
- **Frag grenades** (#42, `scripts/weapons/grenade.gd`): item `frag` (1x1, 0.4 kg, stacks to 3), found in crates at weight 6.
  Q (`throw_grenade`, the Throw quick key, see Quick-use keys) throws one of the selected throwable (the first listed by default) along the aim angle (aim up to lob over a wall, level for a flat throw). **Hold to charge** (#183): speed rises from `Grenade.MIN_SPEED` 120 to `MAX_SPEED` 420 px/s over `CHARGE_TIME` 0.6 s, released on key-up (a tap throws at 120); the cursor distance no longer sets strength; a thin HUD bar under the crosshair shows the charge; entering a refused state (med, reload, loot, death) cancels the charge and keeps the frag. A full charge at 60 degrees clears a 4-tile wall (apex ~110 px; the previous 120..320 range could not).
  Refused while looting, using a med, reloading or dead; the throw consumes one frag. Flight is a
  deterministic kinematic arc (gravity 600, a ray per tick against solid tiles only, so one-way platforms are
  ignored) that bounces with restitution 0.4 and explodes 2.0 s after the throw. `Grenade.explode(world, at)` damages
  every node in the `damageable` group (mobs, the player, the dummy) within 48 px of its centre: 80 at the centre
  falling linearly to 10 at the edge; a ray from the blast to the target centre that hits a solid tile blocks it.
  You can kill yourself. Any mob within 200 px (cover ignored) hears it: `Mob.hear(at)` sends a patrolling mob to
  ALERT for 4 s even with nothing in sight (mobs already fighting or retreating are unchanged; the dead hear nothing).
  Damage and the alert are simulation-side. Presentation: `explosion` sound, a particle burst, a 6.0 camera shake
  through `CombatFeedback.shake` (the F8 toggle applies), and a ring ping (`Fx.ping`) that is not fog-hidden, so the
  blast shows through the fog like a sound cue. The grenade itself is a fog entity, hidden when unseen.
- **Melee** (#136, `Player.melee` / `melee_strike`): **C** (the `melee` action; V stays the flashlight) is a quick
  knife slash along the aim with any gun out or none; it uses no ammo. A press starts a 0.08 s wind-up and a small
  lunge (150 px/s along the aim's side, which ground friction eats within a few px), then strikes once. Cooldown 0.45 s
  from the press; holding C swings once, mashing swings at most once per 0.45 s. It is refused while dead or looting,
  and it cancels a reload (the magazine stays as it was) or a med use. The strike hits the **nearest** damageable whose
  body centre is within **28 px of the shoulder** (about one tile of reach past touching a human-sized mob), inside a
  60° half-angle cone around the aim, with no solid tile between: **35 damage**, **70 (backstab, 2x)** on a mob still on
  PATROL, which has not noticed you (ALERT, FIGHT and RETREAT take the normal 35). It is quiet: only mobs within 48 px
  of the shoulder hear it (`Mob.hear`), where a gunshot carries 480 px to a scavenger, so a melee kill does not give
  you away. The damage is decided in the player simulation; the input only starts the swing. Presentation: the
  `melee_slash` swish at -12 dB (the movement-sound level, #125), a pale arc sweeping the cone at reach for 0.12 s,
  the target's usual hit flash, a white spark, and the gun's hit marker and damage number (`CombatFeedback.on_hit`).
  Crouch-walking up to a patrolling mob and knifing it is the stealth payoff (see Fear: sound runs both ways).
- **AI mobs** (#6, `scripts/mob/mob.gd`): server-side simulation, never the HUD. States PATROL → ALERT → FIGHT →
  RETREAT → DEAD. They walk their floor and turn at walls and ledges; they never drop down or through one-way
  platforms (same gravity and one-way rules as the player). They notice the player by line of sight from the eye
  (22 px up) with the fog's rule (only solid tiles block), within 220 px (scaled by your flashlight, #61), after a 0.4 s reaction delay (ALERT); being
  hit makes them fight at once and turn toward the shot. In FIGHT they stop and fire visible bullets in bursts of 3
  (±4° spread, 8 damage each, 1.2 s between bursts) out to 300 px, and give up after 4 s without sight. Their bullets
  hit world + player only, so they pass through other mobs (no mob friendly fire). Below 30% HP (once) they retreat
  for 3 s away from the player to the nearest spot on their floor where solid tiles block sight (or just away when
  there is none), then fight again. 60 HP; at 0 they emit `died(at)` and the body stays down as a marker (for looting,
  #5); bullets pass through it. All tunables are exports. A raid spawns 6 mobs, spread round-robin over every floor of
  the assembled derelict (#35), and none respawn; the old target dummy is kept only for tests and the fog captures.
- **Stay on edge** (#802, plan 81 L13; decided #764, D17). **Online raids only**: an enemy, once set off, stays on edge.
  `Mob.stir_enabled` is off by default and `NetRaid` turns it on for every mob that enters the server's mobs (the captain's
  vent crawlers and a surge's crawlers too). Offline raids never turn it on, so single-player is unchanged.
  - **What marks it** (`Mob.stir`, a living mob, for the rest of the raid): a gunshot it hears (the kinds that hear
    gunfire), a door a player opens or closes within earshot, a grenade within earshot, the captain's call (its
    vent crawlers), any damage it takes, or a fight (the vent moth: its swoop). **Footsteps and melee noise never count**,
    nor does a door another mob used: patrolling mobs open doors all raid long, so mobs near doors would be on edge before
    anyone arrived. `stir` is called where those happen, never from `hear`, which footsteps reach too.
  - **Effect:** 1.25x notice range (`STIR_NOTICE_MULT`) for every kind that spots by sight, applied where the range is
    read, so it multiplies with the flashlight rule; 1.5x patrol speed (`STIR_PATROL_MULT`) for the gunner and the
    crawler (swarms included) only. A marked mob still calms from ALERT to PATROL after 4 s (`HEARD_TIME`): it is quicker
    to notice, not permanently alert. Nothing is sent to clients; positions already show it.
  - **The stalker is outside the rule:** it hunts by sound, never spots by sight and never calms down.
  - Both numbers are constants, to tune after the late-join playtest. `tests/test_mob_stirred.gd` (the rule),
    `tests/test_net_late_join.gd` (what a late joiner finds).
- **Mob targets** (#263, N14): a mob keeps a candidate set (`Mob.targets`, filled with `add_target`; `target` is the avatar it is engaged with). It notices every live candidate by its existing sight and flashlight rule and engages the nearest one it notices (a hit from a registered avatar engages that avatar; captain vent crawlers inherit the captain's candidates); once engaged it keeps that target and re-picks (the nearest other noticed candidate) only when the target dies, leaves, or is lost for the mob's existing memory time. Footsteps and gunfire are heard from every live candidate, and the stalker strikes the nearest avatar in reach and treats any avatar's view as "seen". With one player nothing changes.
- **Ladder camping** (#775): a ladder is not a safe spot. A melee mob has a vertical reach (brute and captain: their
  height; crawler and swarm: height + 8 px; gunner, scavenger, spitter: none, they shoot; vent moth and stalker are
  unaffected), and a **ladder camper** that far above or below it is **out of reach**. A player is a ladder camper on a
  ladder and after leaving it (a hop, a fall) until they touch a floor; a jump from a floor is not camping. A crawler's
  or swarm's lunge bites a camper anywhere inside its reach:
  - The mob **shrugs off** their bullets, melee and grenade blasts: no damage, no flash, a wall-hit sound
    (`impact_wall`), no hit marker or damage number, and it does not turn to fight.
  - A fighting mob whose target stays out of reach for 1 s (`Mob.unreached_time`; an attack under way finishes first)
    turns to another player it notices, else walks back to its **starting spot** (where it first stood) and patrols from
    there, so you have to come to it. A shrugged hit sends a mob that was not fighting home too, unless it notices a
    player it can reach (one camper cannot shield a teammate); one already walking home is not sent again. On the way it ignores sounds, though seeing a reachable
    player ends the walk; a wall or ledge it cannot pass, or 2 s without getting closer, makes it patrol where it is.
  - Noticing skips out-of-reach players.
  - Gunners, scavengers and spitters aim at the body centre, or at the shoulder when the world hides the centre (a head
    showing through a hatch).
- **Crawler** (#43, `scripts/mob/crawler.gd`, `class_name Crawler extends Mob`): a fast melee mob. It reuses the
  gunner's patrol, notice and death from `Mob` and overrides the fight. 30 HP, patrols at 1.6x the gunner's speed
  (56 px/s), a 16x14 body (a 16x8 sickly green shell on legs) that fits 1-tile gaps like a crouched player. It notices
  you by the same sight ray (eye 8 px up, 220 px) after a 0.2 s reaction, and screeches (`crawler_screech`). In FIGHT it
  rushes along its floor at 110 px/s, hops up steps of at most 1 tile and drops down ledges of at most 1 tile (on
  patrol it turns at every ledge, as the gunner does). Within 20 px it lunges: a short forward hop that deals 15 damage
  once, on overlap with the player, then a 0.8 s cooldown. It never retreats. While it moves it skitters
  (`crawler_skitter`, at most every 0.25 s). Both sounds are positional, so they come muffled through the fog. Its body
  drops creature loot, never a gun. A raid spawns 3 crawlers (`Level.crawler_spawns`), one per floor below the top
  floor first.
  **Swarm** (#188): a variant of the same `Crawler` (`make_swarm_member`, `Crawler.spawn_swarm`; no new class): a pack of
  5-8 small crawlers (count rolled by seed) from one `w` room marker. Each has 8 HP (one pistol or melee hit kills it),
  patrols and rushes at 1.5x a crawler, bites for 4, and has a 12x10 body and yellower art. They share a pack: the
  first member to notice the player (or be hit) alerts every living packmate within 160 px straight into FIGHT
  (`SWARM_ALERT_RADIUS`, not chained; members further off keep patrolling). Like crawlers they can't open doors, so a
  closed door stops them, and one frag (10-80 damage in its 48 px radius) kills a clustered pack. A map rolls 0-2
  swarms (`RoomLayout.SWARMS`) from `w` spots at least 2 rooms from the start, picked after every other mob so earlier
  picks are unchanged; loot seeds 800+. A member killed outright alerts packmates within 160 px too. Rewards (reversible
  defaults): each member is worth `SWARM_XP` = 3 (a quarter of a crawler's 10, so a pack is about two crawlers), and only
  `SWARM_LOOT_BODIES` = 1 member per pack (the first spawned) drops the normal crawler loot body; the rest drop none, so
  one frag into a pack is not a loot farm. The guided first raid has no swarms. All numbers are tunable constants.
- **Scavenger** (#106, `scripts/mob/scavenger.gd`, `class_name Scavenger extends Mob`): the second faction, armed
  human raiders (the main faction on wrecked freighters later). Human-sized (the gunner's 12x30 body, 60 HP, tan
  coveralls); it reuses the gunner's patrol, notice (`notice_range_for`, 0.35 s reaction) and death. It carries a
  pistol (60) or SMG (40) from `GunRegistry`, rolled from its loot seed (`LootTable.scav_gun`): the gun's magazine and
  2 spare magazines, the player's `Projectile` at 0.6x the gun's damage and speed, bursts of 2 (pistol) or 4 (SMG).
  It hears gunfire within 480 px; footsteps use the shared rule for every mob (see **Footstep noise**). All decisions
  are simulation.
  - **Cover:** entering FIGHT it picks cover from the tile map (`cover_spot`): a short walk (10 tiles) along its
    floor to the nearest air cell next to a solid tile where solid tiles block every line from its eye to you. It
    waits there 0.7 s, then **peeks**: it steps out to the nearest spot within 4 tiles with sight (or closes in when
    there is none), fires a burst, and ducks back. With no cover it fights from the open.
  - **Reload:** an empty magazine sends it back away from you, to cover on the far side when there is one, while it
    reloads (1.5x the gun's reload time); out of spare ammo it runs.
  - **Flee:** below 25% HP it flees away from you for 5 s, once, if it has room to run; cornered it fights on.
  - **Flashlight:** in a dark raid it carries a cone light (the player's cone texture) that points where it faces or
    aims. The light is a separate node beside it, so the fog hiding its body still lets you spot it by its light.
  - **Loot:** its body holds the gun it used (at 40% durability once guns have durability), 10-30 ammo and one roll
    from `LootTable.SCAV` (bandage, scrap, medkit, frag, alien alloy, cap, vest); seed index 400 + its spawn index.
    30 XP a kill.
  - **Spawns:** 2 per map (`RoomLayout.scavs`, `Level.scav_spawns`), on the `m` spots the 6 gunners did not take
    (never the start room): each leftover spot has a 30% roll in seeded order until 2 are placed, then the rest top
    up to 2. They are picked after every other seeded pick, so gunners, crawlers and crates are unchanged.
- **Spitter** (#187, `scripts/mob/spitter.gd`, `scenes/spitter.tscn`, `class_name Spitter extends Mob`): a slow ranged
  mob that keeps its distance. 40 HP, a 14x22 body (16x24 green-yellow placeholder, eye 18 px up), patrols at 0.8x the
  gunner's speed (28 px/s), notices like the gunner (220 px, flashlight rule) after a 0.5 s reaction, fights out to
  320 px. Never retreats (kiting is its retreat), never opens doors, never walks off a ledge. 15 XP a kill.
  - **Kiting** (horizontal distance `dx` to the seen target, it always faces it): closer than 120 px it backs off at
    40 px/s until 160 px; farther than 220 px it closes in at 40 px/s until 200 px; in between it holds still. A wall or
    ledge behind or ahead stops it, and it keeps spitting. Out of sight it stands, and patrols again after 4 s.
  - **Spit:** whenever the target is seen within 320 px and the cooldown is done, it lobs an `AcidSpit` (the captain's
    arcing glob, parameters per spawn) from its mouth at the player's body: 10 damage, every 2.0 s (the first 0.5 s
    after it notices), 140 px/s on a 400 px/s^2 arc. The glob hits world and player only (never mobs), so it clears a
    1-tile obstacle and stops at a wall. Sound: `boss_spit`, positional (muffled through the fog, not map-wide).
  - **Arc clearance:** before spitting it steps the arc against the world tiles; under a low ceiling it falls back to a
    flatter, faster shot (flights 0.6 to 0.18 s). With no clear arc it holds fire (no wasted glob, cooldown not spent) and
    looks again after 0.25 s.
  - **Loot:** creature body, 1-2 rolls of scrap (60) or alien alloy (40), never a gun (`LootTable.SPITTER`, seed
    index 600 + its spawn index).
  - **Spawns:** 3 per map (`RoomLayout.spitters`, `Level.spitter_spawns`), from `a` markers (never the start room),
    spread over every floor; picked after the scavengers so every earlier pick is unchanged. None on the fixed debug
    map or in the guided first raid.
- **Brute** (#189, `scripts/mob/brute.gd`, `scenes/brute.tscn`, `class_name Brute extends Mob`): a slow, armored mob that charges
  and breaks doors, so you must move, use cover or spend a grenade. It reuses the gunner's patrol, notice (220 px, flashlight
  rule, 0.5 s reaction), hearing, death and loot from `Mob`. 250 HP, a 28x32 body drawn as a 2x2-tile placeholder (red-brown
  hide, grey plates), patrols at 0.6x the gunner's speed (21 px/s) and walks toward you at 40 px/s. Never retreats, hops,
  climbs or drops down a ledge. 60 XP a kill.
  - **Armor:** a Mob-side soak (`Mob.soak`, `Mob.blast_soak`, 0 for every other mob): it takes **50%** of bullet and melee
    damage (`take_damage`) and **75%** of a grenade blast (`take_blast_damage`, called by `Grenade.explode`), i.e. soaks 25%.
  - **Charge:** seeing the player on its floor within 220 px, it winds up for **0.5 s** (still, trembling, red, warning bars
    over its head, `boss_charge`; `is_telegraphing`), locks the direction (a hit cannot turn it during the wind-up or run), then runs straight at 260 px/s for up to **200 px**.
    Contact (centre within half its width + 8 px, and within a body's height vertically) deals **35** once per charge
    and knocks the player back (`Player.knockback`: 240 px/s held for 6 frames against input and friction, plus a small hop; simulation only); it then recovers for 0.5 s. A charge that ends on a wall, a ledge or
    its full distance **stuns** it for 1 s (`impact_wall` on a wall). Then a 1 s cooldown before the next wind-up. All decided
    in the simulation.
  - **Doors:** a closed door in its way (patrolling, walking toward you or charging) is smashed with `Door.break_open` and it
    carries on, no stun. The vault door refuses to break (see Doors), so there it is a wall: the charge stuns it and a patrol
    turns back. Crawlers still turn back at every closed door.
  - **Loot:** creature body (`LootTable.BRUTE`, see Loot).
  - **Spawns:** 0-2 per map (`RoomLayout.brutes`, `Level.brute_spawns`; the count is a seeded roll), from `b` markers (11 normal
    rooms) in rooms at least 3 rooms from the start (`RoomLayout.BRUTE_MIN_ROOMS`), spread over the floors; the last pick, so
    every earlier pick is unchanged. None on the fixed debug map or in the guided first raid.
- **Vent moth** (#190, `scripts/mob/vent_moth.gd`, `scenes/vent_moth.tscn`, `class_name VentMoth extends Mob`): a flying
  ambusher that hangs on the ceiling of a big room (#118) and breaks up their height. It reuses `Mob`'s hearing
  (`Mob.hear`), the flashlight notice rule (`Mob.notice_range_for`, #61), hit/death plumbing and fog registration, and
  replaces the walking brain: no gravity, no patrol, no gun. **20 HP** (two pistol hits), a 14x10 body hanging 5 px under
  the ceiling tile, drawn as a placeholder (grey-violet body, blurring wings; amber eyes perched, red once awake). 15 XP a
  kill, and no loot body. Its origin is its body centre (it flies).
  - **Phases** (`VentMoth.Phase`): PERCH (hangs nearly still, a 0.6 px sway, never patrols) → TELEGRAPH (it let go: wings
    blur, it trembles (draw only: the body stays on its perch), a red mark over it, `crawler_skitter`; 0.4 s) → SWOOP → CLIMB → REST (2 s hanging, deaf to everything)
    → PERCH. A hit or a sound only wakes it from PERCH, so it cannot be chain-baited mid-swoop or while resting.
  - **Waking:** a gunshot within **400 px** (any candidate avatar's `shot_fired`, #263), or any `Mob.hear` (a grenade, a
    door, a melee swing, footsteps within the player's footstep radius), a hit, or noticing an avatar (the nearest one it
    notices becomes its target, #263 N14) within its base **140 px** through
    `Mob.notice_range_for`: a **lit flashlight pointed at it (within the cone half-angle + 10 degrees) doubles that to
    280 px**, a dark flashlight cuts it to 84 px, a lit one pointed elsewhere leaves 140 px. Noticing needs a clear line to
    the player (the fog's rule: solid tiles block, platforms do not).
  - **Swoop:** deterministic. At the end of the telegraph it locks the player's body centre when it has a clear line to it, else the heard spot (nothing seen or heard: it just climbs back)
    and flies pos(u) = lerp(perch, aim, u) + (0, 28 * sin(pi * u)), u = elapsed / duration, at **260 px/s** along the arc
    (a dip below the straight line). It moves with `move_and_collide` against solid tiles only (`collision_mask =
    WORLD`: it ignores one-way platforms and gravity, not solid walls), so a **solid wall cancels the swoop** on contact and
    it climbs back. Contact (body centres within 9 px) deals **10** damage **once per swoop** and ends it. The arc is the
    same every time for the same start and aim.
  - **Climb and rest:** it climbs at 130 px/s straight back to its perch; if a wall is in the way it hangs under the nearest
    ceiling above it (or to either side), which becomes its new perch; a climb that has not arrived after 3 s settles on the ceiling above it. It then rests 2 s before it can wake again. A moth killed in the air falls to the floor and lies there.
  - **Hard to hit mid-swoop:** the hitbox shrinks from 14x10 to **7x5** while swooping (and it moves 260 px/s), with no
    aim assist: a fixed 8-shot burst aimed at its position hits a perched moth 8 times and a moth crossing the shot at most once (0 in practice)
    (`tests/test_vent_moth.gd`).
  - **Spawns:** 0-3 per map (`RoomLayout.MOTHS`, `RoomLayout.moths`, `Level.moth_spawns`; the count is a seeded roll) from
    `v` markers, spread over the floors; the last pick of all, so every earlier pick is unchanged. A `v` is a **ceiling
    marker**: it sits on an empty cell with a solid tile directly above it, needs no floor, and is **only valid in a big
    room** (`RoomChunk.errors` rejects it elsewhere); each of the 8 big rooms carries one or two on its top row. A perch is
    not a floor spot, so `Level.all_mob_spawns` (and the stalker's roam spots) leave it out. None on the fixed debug map or in
    the guided first raid. Simulation only: waking, damage and death are decided in the simulation, never on a client; sounds
    are positional. All numbers are tunable (`@export`/constants).
- **Infested captain** (#34, `scripts/mob/captain.gd`, `class_name Captain extends Mob`): the first boss, a dread
  payoff rather than a bullet sponge. It lives in the bridge lair (`data/rooms/bridge_lair.txt`, tag `boss`, its `B`
  marker; `Level.lair_rect`, `Level.boss_spawn`, `Level.vent_spawns`) and spawns every raid for now (a few times a
  day comes later). It never leaves the lair (`home_rect`; it turns and stops at the lair's inner columns) and never
  opens doors or retreats. 600 HP (10x a gunner), a 20x38 body, the gunner's sight notice (0.5 s reaction, 320 px fight
  range). Server-side simulation; phases are one-way (`phase_for`, `phase_changed`), so healing never undoes one.
  - **Phase 1, stalk (over 66% HP):** creeps the dark bridge at 28 px/s with no light of its own; its steps
    (`boss_step`, every 0.55 s while it moves) and growls (`boss_growl`, every 4-8 s) give it away before you see it.
    Its only attack is a swipe within 30 px: a 0.3 s wind-up, then 22 damage if you are still in reach (1 s cooldown).
  - **Phase 2, charge and spit (66% to 33%):** a roar (`boss_roar`) and attacks by range (`choose_attack`): swipe
    within 30 px, spit within 120 px, charge beyond. The spit is a slow acid glob (`AcidSpit`, a Projectile with
    gravity 400, about 150 px/s across, 18 damage, 1.8 s cooldown) lobbed to land on you. The charge is telegraphed:
    it stops, flashes and snarls (`boss_charge`) for 0.6 s, then dashes at 380 px/s for up to 0.6 s, hitting once for
    40 (2.5 s cooldown); it stops at walls and the lair's edge. It walks at 50 px/s. The lair's vents open: a wave of
    2 crawlers at the `V` markers right away and every 9 s, never more than 4 vent crawlers alive.
  - **Phase 3, enrage (under 33%):** another roar; 1.35x speed (dash too), cooldowns and vent waves at 0.6x, growls
    more often. The bridge's lights die (`LairLights`, presentation only, following `phase_changed`): every emergency
    light in the lair goes off, and any emergency light within 128 px of the living captain fades toward black.
  - **Sound:** every captain sound (hits, death, steps, growls, roars, swipe, wind-up, spit, the vent hiss) is played
    map-wide (`Sfx.play_at(..., map_wide = true)`): positional and fog-muffled like any world sound, but never culled by
    the player's hearing range, so the fight is a cue across the map. No boss music.
  - **Drop:** its body (`LootContainer.captain_body`) always holds the **captain's ID card** (`captain_id`: 1x1,
    0.05 kg, value 400, a plain valuable the trader buys but never sells, found nowhere else), one guaranteed
    high-tier roll (`LootTable.CAPTAIN_HIGH`: rifle, medkit, alien alloy, riot helmet or plate carrier) and ammo. The
    card opens the vault door (#93, see the [Captain's vault](#world) entry under World): the door checks the card in the bag or pouch and
    stays open; the card is not used up (a later NPC hook can still use it). 250 XP.

## Bag (#57)

Tab (the `inventory` action) opens your own bag in a raid: the raid grid plus the secure pouch (hidden when there
is no profile). Shift-click moves an item between the two (Inventory `auto_place`); shift+right-click drops it at your feet as
a small 8x8 `LootContainer` pile (kind PILE, in the fog group like a body) that E can pick back up. Open, the bag
blocks firing like the loot panel (`player.looting`); Tab or Esc closes it and that Esc does not release the mouse;
E closes it and opens a container in range. Opening or closing the bag releases GUI focus, and the stash screen's buttons take no keyboard focus, so Space / Enter never press a hidden button (#100). `Looting` owns the state and the moves, `LootPanel` draws and forwards.

## Armor (#14)

Minecraft-style worn armor: four slots, **head, chest, legs, boots**, one piece each (`ArmorSet`,
`scripts/inventory/armor_set.gd`). Worn pieces sit outside every grid. They live in the profile
(`Profile.armor`), are worn into the raid (`Player.armor` is the same set), stay worn after an extract and are
lost on death or MIA, like the rest of the loadout. On death the worn pieces come off into your body with the bag, so
others can loot them (`RaidRun._strip_armor_into`). No set bonuses.

- **Soak**: each piece has armor points. A hit's soak is `min(0.6, sum of armor / 100)` of the damage, summed over
  pieces with durability left (`Player.take_damage` → `ArmorSet.absorb`). The chest carries most of the armor.
- **Durability**: each soaked hit wears one random worn piece, weighted by armor, by half the absorbed amount
  (clamped at 0). A piece at 0 durability soaks nothing. Each stack stores `durability` and `max_durability`; repair
  repair is at the trader (see Gun durability and repairs, #99).
- **Weight**: worn pieces count toward carried kg (`Player.carried_kg`), so they lower jump, climb and run speed
  through the existing weight system.
- **Starter pieces** (`ItemRegistry`, `ItemDef.make_armor`):

  | Id | Name | Slot | Armor | Kg | Durability | Value | Size |
  |---|---|---|---|---|---|---|---|
  | cap | Padded Cap | head | 4 | 0.6 | 30 | 120 | 2x2 |
  | helmet | Riot Helmet | head | 12 | 2.0 | 60 | 400 | 2x2 |
  | vest | Kevlar Vest | chest | 15 | 3.0 | 60 | 450 | 2x2 |
  | plate | Plate Carrier | chest | 35 | 8.0 | 120 | 1200 | 2x3 |
  | pants | Cargo Pants | legs | 4 | 0.8 | 30 | 100 | 2x2 |
  | greaves | Greaves | legs | 12 | 3.0 | 60 | 380 | 2x2 |
  | runners | Runners | boots | 2 | 0.5 | 20 | 60 | 2x1 |
  | combat_boots | Combat Boots | boots | 6 | 1.5 | 40 | 220 | 2x1 |

  The light set is 25 armor (25% soak, 5.4 kg); the heavy set is 65 armor, capped at 60% (14.5 kg).
- **Loot**: crates roll armor at low weight (light 2, heavy 1 each: 12 of 130). A dead gunner's body holds one
  piece 15% of the time (`LootTable.MOB_ARMOR`, light 3, heavy 1), rolled after its gun and ammo. Dropped pieces
  are at full durability.
- **Perks**: at most one per piece, rolled when the loot is generated, from the same seeded RNG
  (`ArmorSet.roll_perk`: 50% none, else uniform from the slot's list), and stored on the `ItemStack` (`perk`). Only
  perks with a real hook can roll:
  - Head, `headlamp`: a second soft light (`Headlamp`, a 112 px radial PointLight2D, energy 0.65, so about 5-6
    tiles read; #117 raised it from 64 px / 0.45) around the player
    in a dark level, next to the flashlight. Presentation only; mobs' notice rule is unchanged.
  - Head, `ears`: positional world sounds are heard 1.5x as far (`Sfx.audible_range`, 900 → 1350 px; Main sets it
    per raid from `Player.audible_range`).
  - Chest, `pockets`: +1 row in the raid bag (10x6 → 10x7) while worn. A pockets chest cannot come off while its row
    holds loot.
  - Legs, `carry`: +20% carry capacity (`Player.carry_capacity`, 40 → 48 kg) before the slowdown.
  - Boots, `spring`: +10% jump velocity.
  - Legs, `quiet` (#131): halves the crouch-walk footstep radius mobs hear (40 → 20 px; `ArmorSet.QUIET_MULT`).
    Running noise is unchanged.
  - Boots, `silent` (#131): footsteps never alert mobs (`Player.footstep_radius` is 0). Gunfire, melee noise and doors
    still do.
  - **Pending hook** (not in the roll lists; no new systems were built for them): head `night vision` (skipped by the
    owner for now); boots `soft` (there is no fall damage).
- **Saving**: armor stacks save `perk`, `dur` and `max_dur` in their grid rows, and the profile saves the worn
  pieces under `armor` (slot → row). These are optional fields: older files load with nothing worn and armor at full
  durability with no perk, so the profile version is unchanged.
- **Changing armor in a raid** (#180, slots #309): allowed, and only through the four armor slots. The open bag shows
  head, chest, legs and boots stacked vertically left of the bag grid (Minecraft style). Equip by picking armor up and
  dropping it on its own slot (`RaidIntents.WEAR_HELD`: the hand puts the piece back in its grid (bag or pouch), then
  the swap starts from there, so pouch armor is worn too, #409; a pouch piece frees no bag room, so the replaced
  piece needs a free bag spot, #409), or shift-click armor in the bag grid (`WEAR`, auto-swaps it into its slot).
  Ctrl-click no longer equips anything.
  On a pad, A on bag-grid armor does the same (#394). **The bag stays open during the swap** (#773, changed after the
  playtest; before it a started swap closed the bag, #434), offline and networked, and the player closes it with Tab /
  Esc / B as usual; closing it does not cancel the swap. A click in the open bag is a click, not a shot, so it does
  not cancel the swap either, nor does that press still held as the bag closes. While a swap runs, shift-click and pad
  A do nothing on armor or attachments (bag or pouch), so a repeat cannot cancel it; taking the item out of its grid
  another way still cancels the swap at completion.
  Armor on the wrong slot does nothing, and a worn piece cannot be dragged out of a slot mid-raid (swapping in a
  replacement is how it comes off). The swap stays timed (`Player.start_equip`, the same simulation path as meds). It
  takes `Player.EQUIP_TIME` = 2.5 s at 50% move speed. Taking damage, jumping, firing (a new press with no panel open,
  #773) or a melee swing cancels it and keeps both pieces where they were. The swap happens only on completion: the
  new piece is worn and the replaced one goes into the bag, so soak and weight update then.
  A swap whose old piece cannot fit back in the bag is refused up front (and again at completion if the bag filled
  meanwhile). The HUD draws a blue ring around the crosshair like the med ring. Default taken (switch
  `Player.EQUIP_REFUSES_POCKETS`): a swap that wears or removes a pockets piece is refused mid-raid, because the raid
  bag cannot change rows yet. The decision lives where damage is decided, so the server will own the outcome; the
  client only sends the intent.
- **UI**: the stash screen shows four armor boxes (head, chest, legs, boots) under the stash, each with the piece,
  its perk and a durability bar. Clicking armor in the stash or loadout wears it in its own slot (the piece there goes
  back to where the new one came from, else the stash); shift-click wears it (ctrl-click sends other items to the pouch); clicking a box takes
  the piece off into the stash. The HUD shows worn armor as a thin strip under the HP bar (its soak).

## Audio

- Original retro SFX only: `tools/sfx/gen_sfx.py` (stdlib, sfxr-style, fixed seeds) synthesises every sound into
  `assets/sfx/` as 16-bit mono 44.1 kHz WAVs. Rerunning it gives byte-identical files, so there are no third-party
  assets and no licence questions. Change a sound by editing the script and rerunning it.
- Playback goes through one static `Sfx` helper (`scripts/sfx.gd`) with a small voice pool per sound. Repeated sounds
  (shots, steps, impacts, hits, ladder) get a slight random pitch (about ±5–8%).
- **Movement trim** (#125): player steps, jumps and landings carry `SFX_MOVE_DB` (-12 dB, `scripts/player.gd`) so they
  sit well below gunfire; crouch steps (-8 dB) and the fall-speed landing scale stay as offsets on top. Gunfire itself
  now plays 8 dB quieter (#776, below), so the gap is smaller.
- **Room for voice chat** (#776): players talk over a call outside the game, which therefore cannot duck it and can only
  be quieter in a fight.
  - **Combat trim:** the loud combat sounds (gunshot, explosion, wall impact, dummy hit and death, player hurt and death,
    crawler screech, and the captain's step, growl, roar, swipe, charge wind-up and spit) play 8 dB quieter
    (`Sfx.COMBAT_TRIM_DB`, the list in `Sfx.COMBAT_SOUNDS`). It is added where the voice is played, so it holds on the
    muffled bus and callers keep passing their own volume. The crawler skitter is left out: it is already quiet and is
    the stealth cue. UI, movement, ambience, eerie, low-health and music levels are not trimmed. The stalker's
    breathing tops out 8 dB quieter too (`StalkerDread.NEAR_DB`, -10 dB).
  - **Compressor:** in sight, the combat sounds play on a `Combat` bus (`Sfx.COMBAT_BUS`, feeds `SFX`) with an
    `AudioEffectCompressor` (threshold -12 dB, ratio 1.9:1, attack 100 us, release 250 ms, no make-up gain) so stacked
    sounds do not add up. Nothing else is compressed: Godot counts each dB over the threshold about 2.08 times, so on
    the shared `SFX` bus it would turn down single UI and raid sounds, and a ratio above about 1.92 would make a louder
    sound come out quieter. Muffled combat sounds keep the low-pass bus and are not compressed.
- **Low-health cue** (#776, `scripts/hud/low_health.gd`, in the offline HUD and the networked client's): while the player
  is alive at 25% of max HP or less (where the health bar turns red), a `low_health` sound (heartbeat double thump and a
  soft tone) plays on entering and every 1.6 s after, with a `LOW HEALTH` line beside the health bar and a gently pulsing
  red edge. It stops on healing above 25%, death, extraction or the raid ending. Presentation only; a client reads the HP
  the server sends it.
- Buses live in the committed `default_bus_layout.tres`: `SFX` (sends to Master), `SFX Muffled` (a low-pass that
  sends to `SFX`) and `Combat` (compressed, sends to `SFX`); `Ambience` also sends to `SFX`.
- **SFX volume** is a real player setting, not debug: `-` and `=` step the `SFX` bus in 3 dB steps from 0 dB down to
  -30 dB, then mute. The HUD shows it briefly (e.g. `SFX -6 dB`, about 1.5 s). It is saved in `user://settings.cfg`
  (`[audio] sfx_volume_db`) and loaded at start.
- World sounds (bullet impacts on walls, dummy and mob hits and deaths, mob gunshots, crawler skitter and screech, doors) are 2D-positional. Player, UI and raid sounds are not.
- **Map-wide sounds** (#34): the boss fight's sounds pass `map_wide` to `Sfx.play_at`. They stay positional and
  follow the fog rule, but their max distance is `Sfx.MAP_WIDE_DISTANCE` (100000 px) instead of the player's hearing
  range, so range never culls them.
- **Fog rule**: a world sound from outside the player's line of sight still plays, because sound is information in an
  extraction shooter, but it is 9 dB quieter and low-passed (the `SFX Muffled` bus). A wall impact is judged where its
  spark is, 3 px in front of the wall; a dummy or mob is judged at its centre, a mob gunshot at its muzzle.
- Prototype sound list: gunshot, empty click, reload start and finish, wall impact, dummy hit, dummy death, player
  hurt, player death, jump, land (louder for faster falls), footsteps (every 24 px of ground travel, 8 dB quieter
  crouched), ladder rungs (every 14 px actually climbed, so idling or pushing into a ceiling is silent), inventory
  pick-up and place, loot container open and close (one lid sound, played lower for closing), raid timer warning (entering the last 60 s) and ticks (each of the last 10 s), extract countdown
  ticks (each second in the zone), extract success, MIA/KIA sting, power switch, crawler skitter and screech, grenade explosion, door open and close,
  the captain's step, growl, roar, swipe, charge wind-up and spit, and the low-health heartbeat.
- The gun auto-reloads on its last round: the reload-start sound plays once per reload, and every trigger pull at 0
  ammo plays the empty click.
- Inventory pick-up and place hook the inventory's `placed` / `removed` signals (a merge-only quick-move counts as a
  place). Moving items in the loot panel and the stash screen plays them.
- Restarting a raid stops every sound, so the end-of-raid sting does not carry into the new raid.
- Sound is presentation only and decides nothing. Headless runs (tests, a dedicated server) record `Sfx` calls but
  play nothing.

## Social

- In-raid alliance: offer and accept → friendly fire off, shared vision through fog, shared pings.
- Betrayal is allowed but telegraphed: leaving starts a visible ~5s breaking timer before friendly fire returns.
- AI mobs patrol everywhere (prototype rules under Movement and combat). Bosses sit in fixed lairs; their fights are **loud** and audible across the map, which
  pulls in third parties.

## Gun durability and repairs (#99)

The first economy sink (#74). Guns and armor share one model: each `ItemStack` stores `durability` and
`max_durability`, saved per item. Any `ItemDef` with a `max_durability` > 0 wears (`ItemDef.has_durability`).

- **Tuning** (on the item definition): pistol 600, SMG 800, rifle 800.
- **Wear**: each shot costs the gun in hand 1 point (`Player._fire`). A debug gun that is not carried has no stack
  and does not wear.
- **Worn spread**: under 30% of max the spread grows linearly from x1 at 30% to x1.5 at 0 (`ItemStack.spread_mult`).
- **Jam**: at 0 the gun will not fire until repaired. The trigger plays the existing `empty_click` and no ammo is
  spent. The weapon bar's ammo line reads `DUR n%` after the ammo, `JAMMED` at 0. Stash cells draw a durability bar.
- **Repair** (trader tab, a Repair section under the stock; stash items only): `Profile.repair(stack)` restores the
  item to its current max. Cost = `missing / current max x 40% of value`, rounded up, minimum 5 cr
  (`Profile.repair_cost`). Each repair then lowers max durability by 5% of the original max, floor 50% of the
  original, so gear can be repaired forever but never back to new. The button shows the price and is disabled while
  credits fall short. Applies to armor too.
- **Sell value**: worn gear sells for `floor(40% of value x durability / original max)` per item
  (`Profile.sell_price`); a broken gun pays 0.
- **Saving**: guns write `dur` and `max_dur` in their grid rows like armor. Older saves have none and load at full
  durability, so the profile version is unchanged.

## Weapon attachments (#380, grill Q61/Q65/Q71/Q72/Q74)

Guns take attachments in up to three slots: **muzzle**, **optic** and **magazine**. The pistol has muzzle and
magazine only; the SMG and rifle have all three (`ItemDef.attach_slots`). Each attachment is a 1x1 item made for one
slot (`ItemDef.attach_slot`). Every number lives in one table, `Attachments.DEFS` (`scripts/weapons/attachments.gd`):

| Item | Slot | kg, value | Effect while mounted | Trader | Blueprint |
|---|---|---|---|---|---|
| Extended Mag (`ext_mag`) | magazine | 0.3, 200 | magazine x1.5 rounded up (pistol 18, SMG 45, rifle 8); reload x1.15 | Lvl 5 | rare, 7 scrap |
| Scope (`scope`) | optic | 0.3, 250 | camera lead 0.22 -> 0.40 of the cursor offset, cap 80 -> 160 px; stick aim point 80 -> 140 px | Lvl 6 | rare, 9 scrap |
| Suppressor (`suppressor`) | muzzle | 0.4, 350 | mobs hear the shot at x0.5 range (scavenger 240, stalker 280, moth 200); damage x0.9; your own shot sound -8 dB | Lvl 7 | rare, 12 scrap |

- **Stays on the gun.** A mounted attachment is recorded on the gun's stack (`ItemStack.attachments`, slot -> def) and
  is in no grid; it adds its weight to the gun and its value to the extract XP (`Profile.bag_value`). Death, drops,
  piles and looting move the gun itself, so a looter gets the gun with its attachments. Taking one off is a manual
  action. Mounting takes the attachment out of its grid and removing makes a fresh item in one; `Attachments.attach` /
  `detach` are the only places either happens, after a dry-run fit check, so an attachment always has exactly one owner
  (a grid cell or a gun) and is never duplicated.
- **Effective stats.** The gun in hand fights with `Attachments.effective(base, stack)`: `Player.equip` and `sync_guns`
  rebuild a held gun when its attachments change and keep its magazine count. A bigger magazine never fills itself (a
  "full" magazine is fixed at the old size first). Mob hearing reads `Player.shot_noise_mult()` and the camera reads
  `Player.look_ahead_factor()` / `look_ahead_cap()`, all from the gun in hand. Grenades, footsteps and melee are unchanged.
- **The raid swap.** Mounting, removing or replacing takes **3 s** (`Player.ATTACH_TIME`, `start_attach`), built like
  the armor equip: no shooting, reload, med or throw while it runs, and it can't start during a reload, med, armor equip
  or another swap. A fresh fire press, a jump or up press, damage or death cancels it with nothing changed; fire already
  held when it started does not, nor does fire pressed while a panel is open (a click in the bag is not a shot, #773;
  the armor equip too), and neither does a jump or up press in its first 0.15 s (`Player.ATTACH_JUMP_GRACE`:
  pad A starts the swap and is also jump, and online that jump can reach the server a tick or two after the intent). No
  movement penalty. On completion it checks everything again (the gun still in the bag, the attachment still in the very
  grid it started in, room for what comes off) and applies in one step, or plays the cancel sound and changes nothing.
  The attachment comes from the bag or the player's own secure pouch; one that has moved to any other grid by the end
  (online, perhaps another player's pouch) is never pulled out of it. A replaced one goes to the bag. Removing an
  extended mag from a gun whose magazine count is known puts the rounds above the smaller magazine in the bag as ammo;
  with no room for them the removal is refused rather than lose a round. A magazine that still reads full (never fired
  since it was loaded; the count is not saved, so every gun loads that way) spills nothing and stays full of the smaller
  magazine, so remounting and reloading can never mint rounds. The HUD shows the equip ring (`attach_progress`) and the
  sounds are the med ones.
- **The raid intent.** The swap is `RaidIntents.ATTACH` `{gun, item, slot}` (item 0 = remove what is in the slot),
  sent by `Looting.attach` with the bag open. It refuses a gun not in the bag (`NOT_OWNED`), a slot the gun lacks or an
  attachment for another slot (`NOT_ATTACHABLE`), an empty slot to remove from or a busy actor (`STATE`), and a dead one.
- **Online** the swap is a server-validated intent: the client sends `ATTACH` as input only; the server validates it on
  its own avatar's session (`RaidIntents`, the same rules), runs and times the swap, rebuilds the gun's stats, and alone
  decides what a suppressed shot lets mobs hear and how far a scope widens that avatar's sight (Networking, N13). The
  client learns the swap from `OWN`: its busy bits gain `BUSY_ATTACH`, so its predicted avatar predicts no shot the
  server would refuse (a fresh fire press with the bag closed, or a jump or up press, cancels the swap there, as on
  the server, #773, with the jump grace counted from when the client sends `ATTACH`, #793; an armor swap,
  `BUSY_EQUIP`, is predicted the same way, without a grace), and its bag mirror
  shows the attachment mounted only once the server has applied it. The swap's progress is not mirrored, so there is no
  ring online (as with the armor equip). Every stack entry carries the gun's mounted attachment ids, so a body's
  `CONTENTS` and the own-bag mirror show them (protocol 16).
- **Out of a raid** the stash screen mounts and removes **instantly** (`Profile.attach(gun, att)` /
  `Profile.detach(gun, slot)`) on any profile grid, and saves. A removed attachment goes to the gun's own grid, else the
  stash. Like crafting, these are not networked; a client mirror never calls them.
- **No durability** (Q74): attachments never wear; only guns and armor do.
- **Sell and salvage.** A gun is sold or salvaged **with its attachments** (#687, the owner overriding #380 O4: no
  "remove attachments first" step). The trader pays the gun plus each mounted attachment at the attachment's own 40%
  (`Profile.sell_price`, rounded down per attachment), in one sale. The workbench returns the gun's salvage plus each
  attachment's own salvage recipe (3, 4 and 6 scrap), merged per material, so salvage never gives more than the parts are
  worth (`Workbench.salvage_yield`). The stash price label and the salvage row preview show the combined value. Online
  the server prices and applies it (the sell intent), the client never decides the value.
- **Sources** (Q65): raid loot (each crate rolls a 4% chance, each vault crate and the captain's body 20%, from
  `LootTable.ATTACHMENTS` weighted extended mag 3, scope 2, suppressor 1, the fill's last roll (after a vault crate's blueprint
  roll) so every earlier seeded roll is unchanged; mob and scavenger guns never carry any), the three rare blueprints (Blueprints below) and
  the trader at levels 5, 6 and 7.
- **Saving.** A gun row gains `"att": ["scope", "ext_mag"]` (slot order). Older rows have none and load bare; an id
  that is unknown, for a slot the gun lacks, or for a slot already filled is dropped. No profile version bump.
- **UI (#380).** Three boxes (32x24 px in the raid bag, 24 px on the stash screen), **MUZ, OPT, MAG**, show the **gun
  in focus**: the last gun the mouse or pad cursor hovered in the bag (the stash screen: in any of its grids),
  otherwise the gun in hand (the stash: the first gun in the loadout). The raid bag draws them under the four armor
  boxes; the stash screen beside the worn-armor slots. A slot the gun lacks is drawn **crossed out** (the pistol's OPT
  box). A gun's cell draws a 1 px dot per mounted attachment, and its tooltip lists "Muzzle: Suppressor" and so on.
  **Mount** by dropping a held attachment on its box or on the gun's cell, or by shift-clicking an attachment (it goes
  to the gun in focus, into its own slot; one that fits nowhere quick-moves as before). A drop on the wrong box or on
  a gun without that slot is refused and the hand keeps the attachment. In the raid bag a drop that does fit puts the
  attachment back in its grid before ATTACH is sent, so a swap that is then refused (a busy player, no room for the
  one it replaces; online the server's refusal arrives later) leaves the attachment in the bag or pouch, not in the
  hand. **Remove** by clicking a filled box with an empty hand. In a raid each gesture sends ATTACH, so it is the 3 s
  swap. The bag stays open during it, as for armor, and clicks in the open bag do not cancel it (#773, changed after
  the playtest; before it a started swap closed the bag, #444). While a swap runs, shift-click and pad A do nothing on
  armor or attachments, so a repeat never moves the one being mounted out of the bag (#773); on the stash screen it is
  instant (`Profile.attach` / `detach`; a removal with no room says "No room: make space first").
  **Pad, raid bag:** A on an attachment in the bag grid mounts it on the gun in focus (the cursor resting on a gun
  focuses it). Left off the bag grid's first column moves the cursor onto the three boxes; Up and Down walk them, and
  Right or B returns to the grid. A on a filled box starts the removal swap, as a click does (the bag stays open, #773);
  A on an empty box does nothing. **Pad, stash screen:** the three boxes take focus like the armor boxes (right of the
  last
  armor box, left of the pouch, Down to the exit). A on a filled box removes instantly; A on an attachment in a grid
  mounts it on the gun in focus, as shift-click does (one that fits no gun in focus moves as before). The bag hints
  gain "attach" ("drop on gun: attach", pad "pouch/attach"); the stash hints gain "On gun: attach" (keyboard) and
  "move, wear, attach" (pad). **A fitted gun sells and salvages with its attachments (#687):**
  the grid cell shows the combined price and the Workbench salvage row lists the combined yield. The trader's 11 stock rows use a 19 px
  pitch and the repair section lists 3 rows, so everything stays on the 640x360 screen.

## Risk and progression

- **Stash upgrades (#688, grill Q25/Q29):** the stash starts at 10x8 and has three paid tiers of +2 rows, bought in
  order: tier 1 to 10x10 for 1000 cr + 3 alien alloy, tier 2 to 10x12 for 2500 cr + 6, tier 3 to 10x14 for 5000 cr + 10.
  The alloy is taken from the stash itself (not the loadout or pouch). The button sits under the stash grid on the
  stash screen (the home station's screen), shows the next tier's size and cost, and is disabled with a reason line
  ("Need 400 more cr and 3 more alloy") while credits or alloy are short; a pad reaches it from the stash grid's
  bottom edge. The tier is saved on the profile (`stash_tier`, no version bump; a save without it is tier 0) and
  `Profile.stash_size()` is the only place a stash size is read. Online it is a server intent (`upgrade_stash`,
  no fields): the server validates, charges and resizes, and the stash-cell bounds check in `NetIntent.decode` uses the
  player's server-side tier, never a size the client names. The stash screen shows at most 8 rows of the stash and
  scrolls (mouse wheel, pad cursor) beyond that, so the screen layout stays inside 640x360 at 10x14. Alien alloy
  does not stack and takes a 2x2 cell block, so the 10 alloy of tier 3 fill 40 of the 120 cells a 10x12 stash has (cut
  from 5/10/20 on #710: 20 alloy filled 80 of those 120 cells).

- **Persistence (local, #33)**: `Profile` (`scripts/meta/profile.gd`) holds the **stash** (10x8 at tier 0, up to 10x14 with paid upgrades, see Stash upgrades below), **loadout** (10x6, the
  raid inventory) and **secure pouch** (2x2), all `Inventory` grids, saved to `user://profile.json` with `version: 2` (v1 files migrate on load, keeping the stash, and gain the starting credits).
  **Extract** moves the loadout and pouch into the stash. Anything that doesn't fit is **reconciled on the raid result screen** (#689, below), never carried silently into the next raid; **death or MIA** clears
  the loadout and keeps the pouch. A new profile has an empty stash. After a raid result, R opens the stash screen
  (click holds a stack, shift-click quick-moves stash/loadout, ctrl-click the pouch, see Stack splitting under Inventory; while the guided first raid is pending, or in debug builds, Enter or Start Raid begins the next raid). A **scav kit** (#335, see Scav run under Risk and progression) is issued only to a broke player (#419: no gun (pistol, rifle, smg) in the loadout or stash, and credits under the cheapest gun's buy price) once the scav cooldown has run out. The stash
  screen reads "Guns in your loadout are the guns you raid with." beside Start Raid (#59).
  **Stash full on extract (#689)**: when an extract cannot fit everything, `Profile.apply_extract` leaves the overflow in the loadout/pouch and sets the saved `overflow_pending` flag. The result screen then shows a **reconcile** step (`ReconcileView`, inside `RaidSummary`): the stash grid (scrolls past 8 rows) beside the list of items that did not fit. The player keeps an overflow stack (it goes into the stash if it fits whole, else "No room"), drops a stash or overflow stack for good to make room, or leaves everything remaining behind (gone, like an item dropped in the raid). Continue is off, and no key or button leaves, until nothing is left in the loadout/pouch. Keep and drop are one rule each in `Profile` (`keep_overflow`, `discard_item`, `settle_overflow`); nothing sells during reconcile. Mouse: left-click an overflow row keeps, right-click drops. Keyboard: arrows, Enter keeps, X drops, L leaves all behind. Pad: D-pad, A keeps, Y drops, X leaves all behind. With no overflow the result screen is unchanged. Quitting or disconnecting mid-reconcile leaves the rest behind on the next load (`resolve_abandoned_raid`), so overflow never rides into a raid. A connection lost on the result screen closes the step, says so and turns Continue on (#787); a keep or discard not yet answered may not have reached the server. Online the server computes the overflow and the client sends `keep`, `discard` and `leave_overflow` intents; while overflow is pending the server accepts only those (no sell, move or buy) and the client shows only the profile the server pushes back. A raid from space that unloads into the hold (D1) is unchanged: its leftovers stay in the bag.
  **Hub no-raid (#199)**: once the guided first raid is done, the hub stash has no Start Raid button and Enter does
  nothing; raids start only by docking at a derelict, and Undock is the way out. The direct start stays for the guided
  first raid (tutorial pending, including Replay tutorial) and in debug builds (DebugGate.on()).
- **Title screen (#817)**: starting the game opens `scenes/title_screen.tscn` (`TitleScreen`): the name, a wreck in
  space drawn in code, and **Play**, **Join online** (#821, "Join online" under Networking), **Settings** and **Quit**. Play goes back through `Boot`, which then does the game
  flow below unchanged, so a new player lands in the guided raid, a tutorial player on the stash screen, everyone else
  on the space map, and an abandoned raid shows its result screen first. Settings is the pause menu's Settings page
  alone (Back, Esc or B close it). One button always has the focus: arrows, d-pad or stick, then Enter or A; the mouse
  works too. The screen touches no profile. Every other boot also opens it ("Back to title" after a failed login,
  Continue after a networked raid). The launch flags `--server` / `--connect` skip it, and so do headless runs (tests
  turn it on with `Boot.show_title_headless`). No new music. Tests:
  `tests/test_title_screen.gd`; picture: `tests/capture_title_screen.gd`.
- **Game flow (#40)**: the project main scene is `scenes/boot.tscn` (`Boot`). After the title screen's Play it loads
  the profile; a raid still marked `raid_in_progress` (set and saved when the raid scene starts, cleared in the same
  save as the extract or death result) was quit mid-raid, so it is resolved as a death (loadout lost, pouch kept). It
  then opens the stash screen if a saved profile existed, otherwise goes straight into a raid with the free kit. Esc on
  the stash screen opens the pause menu. There is no quit-save; the flag is the whole mechanism, and the missing flag =
  false.
- **Raid summary (#139)**: when a raid ends, `RaidSummary` (`scripts/raid/raid_summary.gd`) replaces the old text
  overlay. One Continue button leaves it; Enter, Space, Esc and plain R also continue, and so do Start, A and B on a
  pad, with the hint under the button following the active device (#344). The summary only displays a `RaidStats`
  (`scripts/raid/raid_stats.gd`, `Raid.stats`), which `Raid` fills in the
  simulation from `register_kill(xp, mob)`, the player's `damaged`/`died` and `_end`; all numbers and wording live in
  `RaidStats`. **Extract**: EXTRACTED, raid time, kills by mob type, "Exited via <zone>, <kind>, with mm:ss left"
  (`record_exit`; it replaces the old `Raid.result_detail()`), XP gained and "Level up! Now Lvl N", then the items brought
  out with their total trader value (`Profile.sell_price`). **KIA**: KILLED IN ACTION, "Killed by: <label>", raid time,
  kills, XP and the value of what was lost (bag plus worn armor, read before the body strips it).
  **Item list**: one line per item type (stacks merged, most valuable first), at most 8 lines, then "+N more (X cr)";
  it comes last, after every fixed-size line, so a big bag can never push the XP lines or Continue off the screen.
  **Names**: a mob or grenade names itself with `kill_label()` ("Gunner", "Crawler", "Scavenger", "Captain (boss)",
  "Grenade"); `RaidStats` calls it, so it never needs the class names. **Killer attribution**: every `take_damage`
  takes an optional 4th `source` (a projectile passes its `shooter`, a grenade itself, a crawler lunge or captain
  swipe/dash `self`); the Player keeps `last_damage_source` and the killer label comes from it. The debug damage key
  reads "Unknown". **Raid time** is `raid_duration - time_left` when the raid ends, shown in whole seconds, so MIA reads
  exactly the full duration (a networked run counts from
  its join instead, "Late joiners" under Networking). **MIA** uses the KIA layout, titled MISSING IN ACTION, cause "the raid timer".
  **Quit mid-raid**: no screen can show at quit time, so `Boot` shows the KIA summary at the next launch (cause "You
  quit mid-raid (counts as death, #40)", the lost loadout's value, raid time and kills "unknown";
  `Profile.abandoned_loss` is captured before the death wipes it). Headless boots skip that screen (the raid is still
  resolved). One **Continue** (`RaidSummary.continue_now()`: the button, Enter, Space, Esc or plain R, once) goes to the
  stash screen; the debug Shift+R still restarts straight into a raid. The cursor is visible (#55).
  Tests: `tests/test_raid_summary.gd`.
- **Shared raid, per-avatar runs (#260, #36 W3)**: `Raid` (`scripts/raid/raid.gd`) is what every avatar in one raid
  shares: the clock (and MIA at timeout), the extract zones, the power switch, the raid event and the smuggler. Each
  avatar has one `RaidRun` (`scripts/raid/raid_run.gd`) for what is its own: extract progress, outcome, kills, XP and
  the body drop on death. A run's `RaidStats` is its result value: outcome, exit zone, the raid inventory it ended
  with (`RaidStats.inventory`), XP, kills and killer. Runs end independently: one avatar extracting or dying does not
  end another's run, an extract zone tracks each player standing in it (`ExtractZone.has_player(player)`), and when
  the clock reaches 0 every run still in the raid is MIA (a run that already ended keeps its outcome). A mob kill is
  credited to the run of the avatar named as killer (`Raid.register_kill(xp, mob, killer)`); a kill naming no avatar
  is the only run's in a one-run raid and nobody's when several runs share it. Single player is unchanged: `Raid.run`
  is the one local run (the player at `player_path`), the Raid's old fields (`outcome`, `stats`, `kill_xp`,
  `xp_earned`, ...) read through to it, its end pauses the game and shows the summary, and `Main` banks the result
  from `Raid.run.stats`. Other runs (`Raid.add_run(player)`, for the server's other avatars) end silently and are
  reported by `Raid.run_ended`; only the local run reads the profile for the level-up. Tests:
  `tests/test_raid_runs.gd`.
- **Trader (#44, repairs #99)**: every `ItemDef` has a `value` (credits per unit) and the profile saves a `credits` balance (new and
  migrated v1 profiles start with 500). The stash screen shows credits and has a **Trader** tab (for now; it moves into
  the hub station later, so the logic lives in `Profile`, not the UI). **Sell**: `Profile.sell(stack)`, click a stash or
  pouch item (the pouch is on the screen; the loadout is not sellable) and the whole stack pays `floor(value * count * 40%)`
  (rounded once per stack, #100); while the trader is open each stash and pouch cell shows its stack's total price. **Buy**: `Profile.buy(id)`, a fixed stock at full value: pistol, smg, rifle, ammo, bandage, medkit, frag, battery (#143). Ammo is
  one stack of 60 rounds (price = 60 x unit value); everything else is a single item. A buy fails with no change when
  credits are short or the stash has no room, and the UI toasts why. Values: ammo 1 (a full 60 round stack sells for 24 and costs 60), bandage 40, medkit 150, frag 80,
  pistol 200, smg 450, rifle 700, alien alloy 600, scrap 30, battery 50.
- Death drops everything as a lootable body, except a small **secure pouch**.
- **Loot (#5)**: 8 **crates** (16x16, `LootContainer`, `scripts/loot/`) sit at room crate markers spread over the
  floors (`Level.crate_spawns`, #35). Each has a 4x3 grid filled at raid start by a weighted `LootTable`: 2-4 rolls of ammo
  stacks, medkits, bandages, scrap, alien alloy and occasionally a pistol, SMG or rifle. Every container's RNG is seeded from the
  level's loot seed plus its index (`LootTable.seed_for`), so a seed always gives the same contents; Main rolls a new
  level seed each raid. A **dead mob** becomes lootable: its body gets a 4x3 grid with one gun (pistol 50, SMG 35,
  rifle 15) plus 15-45 ammo, rolled at death. A **dead crawler** is a creature body: 1-2 rolls of scrap (70) or alien
  alloy (30), never a gun (`LootTable.CRAWLER`, seed index 200 + its spawn index). A **dead brute** is a creature body too: 2-3 rolls of alien alloy (45), scrap (35), vest (10) or plate (10), never a gun (`LootTable.BRUTE`, seed index 700 + its spawn index). A **dead player** leaves a body in the level holding the raid inventory
  (same grid, same places); the secure pouch is not on it. Allies will loot it later. Contents are rolled and moved in
  the simulation (`Looting`), never by the UI.
- **Looting**: E within 24 px opens the nearest container (crate or body). The **loot panel** shows its grid and yours
  side by side with item icons (#115); a shift-click quick-moves an item to the other grid (`Inventory.auto_place`; if it
  doesn't fit it stays). E or Esc closes it, and that Esc never releases the mouse; walking more than 40 px away also
  closes it. The panel box is as wide as the wider of the grid pair and the controls hint and is centred in the view, so
  it never leaves 640x360 (#312; `tests/test_inventory_fit.gd` measures it, and the stash screen's controls, in every layout).
  While it is open you can't fire, but you can move. A gun picked up mid-raid is equipped
  right away (#47): the raid inventory's `changed` re-syncs the gun slots (`Player.sync_guns`), which stay in pistol,
  smg, rifle order. Guns you still hold keep their magazine, a new gun starts with a full one, and the selected gun stays
  selected while carried. Dropping or moving out the gun in hand switches to slot 0 (cancelling a reload; otherwise a
  reload carries on), and with no guns left you are unarmed and the HUD reads `NO GUN`. Debug builds with no gun in the
  bag keep all three guns.
- **HUD declutter (#119)**: HP is a 10-segment bar top-left (`scripts/hud/health_bar.gd`) with a small number; damage
  flashes the bar and leaves a pale ghost over the lost HP that drains, a heal lights the regained part green (heal tick).
  At 25% HP or less the low-health cue shows beside the bar (see Audio, #776).
  There is no stamina in the game, so no stamina bar. The top-left text is trimmed to a fading objective/extract hint
  (`scripts/hud/hint_feed.gd`: shown 6 s, fades over 1 s, reappears only when the text changes), weight line
  from half load (#314): pale `HEAVY` while filling, amber `OVERLOADED` at the limit, each spelling out what it costs
  (`jump -36%, climb -55%, run -15%` at the limit, `jump -51%, ...` at 1.5x it; jump is apex height, the velocity
  factor squared, all read from `Player.jump_factor`, `climb_factor` and `run_factor`) plus carried/capacity kg, and
  dev text (controls, jump/climb multipliers) only when `OS.is_debug_build()` and the debug gate are both on. The raid
  timer is compact (10 px) top-right above the minimap. Ammo (`AMMO n`, `DUR`, `JAMMED`,
  `RELOADING`, `NO GUN`) is a line centred just above the weapon bar. Tests: `tests/test_hud.gd`; captures:
  `tests/capture_hud.gd` -> `test-results/hud-*`.
- **Debug gate off by default (#119)**: the `Debug` autoload starts disabled even in debug builds, so a playtest run with `godot --path .` shows the real HUD and rules (no controls text, no infinite reserve). Start with `godot --path . -- --dev` or press F3 (debug builds only) to toggle it. Headless `-s` tests have no autoload and still fall back to the build flavour.
- **Weapon bar and wheel (#59)**: a HUD bar at the bottom centre shows one cell per slot as `N SHORT mag/size` (e.g.
  `1 PST 12/12`; short names are `ItemDef.short`: PST, SMG, RFL), with an amber border on the gun in hand; empty slots
  are dimmed and read `N -`. The mouse wheel cycles the held guns: wheel down = next, wheel up = previous (a trackpad
  two-finger scroll does the same, one step per 250 ms so a flick's momentum does not keep stepping), wrapping, at most one step per 80 ms, with the same rules as keys 1-3 (0.3 s switch,
  no firing meanwhile, cancels a reload); it does nothing with fewer than two guns. The wheel does not switch while the
  loot or bag panel is open (the player ignores it while looting); keys 1-3 still do. The bar only reads the player; switching stays in
  the `Player` simulation.
- **One re-insert per raid**: with ≥10 min left you can drop back into the same raid on your scav kit (uses its
  cooldown). Your body is marked only on your map. Allies may also loot your body, extract and hand it back in the hub.
- **Scav run**: free random cheap loadout on a ~15 min cooldown, only for a truly broke player, so a broke player can always play.
  Built (#335): `Profile.begin_raid(seed)` issues one random kit from the table in `scripts/meta/scav_kits.gd` (pistol + 24
  ammo; pistol + 12 ammo + bandage; pistol + 24 ammo + battery; each worth under 200 cr at the trader's sell price) when the
  player is broke and the cooldown is clear, then sets `scav_ready_at = now + 900 s` (saved as `scav_ready_at`, unix
  seconds; a save without it is ready). Within the cooldown and with no gun the raid starts with what the loadout holds
  (possibly nothing, the `NO GUN` state). The first raid of a new profile (guided raid, tutorial not done) always gets a kit.
  Broke rule (#419, Q85b): broke = no gun (`GUN_IDS`) in the loadout or the stash (a gun in the ship's hold does not count, #777) AND `credits` below the cheapest gun's trader buy
  price (`Profile.cheapest_gun_price()`, derived from the buy table, 200 cr today). A player with a stash gun, or enough credits,
  gets no kit, the cooldown does not start and `free_kit_issued` stays false. The decision lives in `Profile.begin_raid`.
  Fix (#408): `begin_raid` runs only when a raid actually starts (Start Raid / Enter on the stash, docking at a derelict, the
  first-launch raid, and the #269 dev-join raid from the stash button or the space map F7), never when the stash screen
  opens, so looking at the stash and quitting costs no kit and no cooldown. There is no "Free kit issued" toast: the scene
  changes in the same frame, and the loadout shows the kit on arrival.
  A kit that does not fit the loadout is not issued at all. `scav_seconds_left(now)` reads the timer. The pick is seeded by the caller, never the global RNG.
  UI (#336, `scripts/meta/scav_ui.gd`, presentation only; every value comes from `Profile`, whose injectable clock tests advance): the stash
  screen shows one 8 px line at (270, 340) beside Start Raid / Undock when the loadout has no gun: "Scav kit ready" (cooldown clear) or
  "Scav kit in m:ss" (rounded up, refreshed at most once a second while the screen is open, and at once when the loadout or stash
  changes); nothing with a gun in the loadout. It also shows nothing when the player is not broke (a stash gun, or credits for a gun,
  #419), since no kit would be issued and "ready" would mislead. With the cooldown clear but no room for the kit it reads "Loadout full:
  no room for a scav kit". "Ready" comes from `Profile.can_issue_scav_kit()`, the same rule `begin_raid` uses, so the screen and the
  issue cannot disagree. Raid start shows one fading HUD line on its own row (y 104, its own `HintFeed`, clear of the objective hint):
  "Scav kit issued: <kit name>" when that `begin_raid` issued a kit, or "No gun. Scav kit in m:ss." when the raid starts unarmed on
  cooldown for a broke player; never when starting with a gun. The line is one-shot per `begin_raid`
  (`Profile.take_scav_start_notice()`), so a restart without a new `begin_raid` shows nothing. (There is no stash toast, since the
  scene changes in the same frame as the issue; the HUD line is the issued-kit notice.)
  Scav issue (#420, Q85b): every stack a kit issues carries `ItemStack.scav`. A marked stack sells for 0 at the trader
  (`Profile.sell_price`), cannot be salvaged (`Workbench.salvage_yield` is empty, so `salvage_status` says not salvageable
  and `salvageable()` omits it), never merges with an unmarked stack of the same item, and keeps the mark through extract,
  quick-move, splits and save/load (saved as `"scav": true` only when set; older saves load unmarked, no version bump).
  Using it (firing, healing, battery) is unchanged. The tooltip adds "Scav issue" and shows Value 0. Only `ScavKits.stacks`
  sets the mark, inside the server-side `Profile`; `ScavKits.value` still measures the unmarked trader value. The raid wire
  (`NetLoot.stack_entry`) does not carry it, like perk and durability for non-armor: sell and salvage run on the server's
  profile, and a client mirror never sells or salvages, so `PROTOCOL_VERSION` is unchanged. The future market board reuses the mark.
- Inventory: **light Tetris**. A grid with a few shapes (1×1 ammo/meds, 1×2 pistols/materials, 2×2 bulky materials,
  1×4 rifles); quick-move while in a raid, drag/rotate in the stash. The data model is a real grid from day one.
- **Stack splitting** (#179, Minecraft-style, on every item grid: stash, loadout, pouch, the raid bag and loot containers).
  The mouse carries one held stack. **Left click** picks up the whole stack, or places the held one (a different item
  is swapped into the hand; the same item merges up to its stack limit and the rest stays held). **Right click** picks
  up half the stack, rounded up, or places one item from the held stack (onto an empty cell or a same-item stack with
  room); a 1-item stack or a non-stackable item behaves exactly like a left click. **Shift-click** quick-moves the stack
  (stash <-> loadout, wearing armor; pouch -> stash; in a raid bag <-> pouch, or wears armor into its slot (#309); container <-> you); **ctrl-click** in the
  stash moves it to the pouch; in the bag **shift+right-click** drops it. **Drag-painting** with a held stack: left-drag
  spreads it evenly over the empty or same-item cells crossed (the remainder stays held), right-drag drops one in each;
  cells holding another item are skipped. Every gesture is a `StackCursor` call (`scripts/inventory/stack_cursor.gd`)
  built on `Inventory.split_stack` / `merge_stacks` / `place`, so the UI never computes a count and a server can own the
  same calls; no unit is created or lost (tests assert conservation per item id). A stack still in hand when the screen
  or panel closes goes back to where it came from (else any grid with room; in a raid, failing that, it is dropped at the
  player's feet as a pile through `Looting.drop_loose`, never discarded). The hold is also released when the panel leaves
  the tree and on extraction or death (`Looting.release_hold`). In a raid every gesture goes through `Looting.hold_click` /
  `hold_paint`, which refuse grids the player cannot reach. Anything that saves the profile (quick-move, sell, buy,
  repair, armor) releases the held stack first, so a saved file never lacks it. A plain click on armor still wears it.
  On the pad, A on bag-grid armor wears it (#394) and A = quick-move otherwise; the rest of controller slot management
  belongs to #82.
- Bulky **materials** are only usable at **hub benches** (gunsmith, armory, workshop; benches upgrade too). Gear has
  upgrade levels +1 to +5. Weapon mods are attachments: muzzle, optic and magazine, with only muzzle and magazine
  on pistols (grill Q65; see Weapon attachments). Upgraded gear is lost on death like anything else.
- **Account XP** unlocks horizontal things only: trader tiers, bench upgrades, recipes, small perks. Never raw HP or damage.
- **Player trading** (grill round 12): direct face-to-face trade at the hub first, then a market board that takes a
  fee. Not built yet; until then the NPC traders are the only buyers and sellers.

## Overworld (planned)

Settled in the 2026-11-12 grill. Planned, not built: nothing here changes the prototype rules above. Never contradict
it without asking the owner. Tone: gritty, scary raids and scrappy, funny towns.

### Priority

- **Raid feel comes first.** The overworld is a planned epic behind it.
- Prerequisite: room-chunk maps (#35).

### Space map and flight

- Zelda II-style top-down space map with free flight. Sector crossings take 30-60 s.
- Planet kinds: the hub, raid planets, friendly towns, lawless GTA-style towns.
- Towns are side-view scenes.
- The space map plays a quiet looping synth pad (see Audio).

### Ship combat and boarding

- Top-down, WASD to fly, mouse-aimed turrets, plus a heavy weapon on a cooldown. Agility trades against firepower.
- Layered: pirates disable your shields and engines, then board you (a side-view fight).
- The ship is destroyed only at hull 0, which should be rare with good flying.
- Losing a boarding fight costs part of the hold.
- Losing the ship costs the ship and its hold. You get a free shuttle that should be really bad. Hull insurance comes later.

### Home station and hub

- Home is a private, instanced home station docked at a shared central hub (safe zone, trader, board, cantina).
- The home station holds your stash, workbench, hangar and med bay. The trader, contract board and cantina are on the shared hub. Home-station upgrades are the long-term sink and are never wiped.
- Late game, a player can move home to a planet or own a mobile station.
- The ship's hold is at risk until you dock.

### Ships and modules (typed slots)

- Hull stats: hull/shield, hold grid, speed, hardpoints, fuel. Ships are bought with credits.
- Modules go in typed slots by category (weapon, defense, utility, cargo, crew) and size, so a freighter can't mount big guns.
- **Roster (#416, data only):** starter shuttle (4-jet, small hold, 2 module slots), hauler (4-jet, big hold, slow, 4
  slots), interceptor (rotate_thrust, fast, tiny hold, 1 slot), gunship (4-jet, heavy, medium hold, 3 slots, 3 turret
  seats including the pilot's). Hold size runs hauler > gunship > starter > interceptor; weight is above 1.0 for hauler
  and gunship and below 1.0 for the interceptor. The numbers in `ShipData` (hold sizes, weights) are placeholders until
  the owner sets them (#1); tests assert only the ordering and the slot counts.
- **Ship prices and buying, first pass (TM draft, 2026-11-27):** the starter shuttle is free (Q67). The others are
  bought with credits: interceptor 3500, hauler 5000, gunship 7500. These sit between the stash upgrades (1000 to
  5000) and the rest of the economy (rifle 700, alien alloy 600), so a first ship is a few good raids' savings.
  A ship is only sold once its faction's standing reaches Respected (Factions and standing), and the faction's
  standing discount applies (3% to 15%). It is bought at the home hangar and moves into it, owned by that player. One ship
  is active at a time. Trading a ship in pays 40% of its price (Q27). Losing the ship gives the free shuttle (Ships above).
  The server validates standing and credits and charges; no client decides the purchase.
  The pure price, standing gate and trade-in rules are built in `scripts/overworld/ship_prices.gd` (#707); buying, UI and
  hangar wiring are not.
- Module ideas: crafting, passenger cabin, solar, fuel efficiency, shielded hold (hides contraband).

### Fuel

- You can run dry, then drift with a distress beacon: pay a tow, or a pirate answers.

### Encounters

- Mostly visible roaming pirates, plus random ambushes in debris fields.

### Planets and danger rings

- Danger rings out from the hub; loot and risk rise toward the edge.
- Factions: creatures (derelicts), scavengers (outposts), security drones (vaults).
- Contracts come from the hub board and from towns.

### Raids on planets

- **Length:** 8-15 min, hard cap near 20 (then MIA). Boss raids last 25-35 min.
- **Planet card:** danger and faction, a time estimate, ships in orbit, contracts, your extract count, your own notes.
  Active events show here.
  Slice 1 (#414): the sector map (M) lists, under each derelict, "Extracted N times" and "Raid: 8-15 min". The count
  is saved per derelict dock id in `profile.json` (`extracts`, no version bump; older saves load with 0). An extract
  from a raid started by docking at a derelict adds 1; death, MIA, the guided first raid and debug direct-starts do
  not. The time is the design's 8-15 min for every derelict (a placeholder until per-planet values, #1). Danger,
  faction, ships in orbit, contracts and notes are not built yet.
- **Live instances:** at most 8 players, typically about 6, busiest filled first. You join one with room and at least 8 min left, otherwise a new one starts.
  Late joiners land in a picked-over map with stirred-up mobs. Needs the server (#36). Decided, D16; "Raid instance
  director" under Networking.
- **Online raids as built** (#81 C1-C5; only in an online session, `--online <host>`, with a raid director to reach; how
  it works is under Networking):
  - Docking at a derelict puts you in a raid of that derelict. Each derelict has its own raids, and the server picks one.
  - A raid you have had a run in is not offered to you again: after an extract or a death, docking there again joins or
    starts another.
  - One raid at a time per player. If your connection drops, dock at the same derelict within 2 minutes to get your body
    back. After that you can start no online raid until that body is killed or its raid's clock ends.
  - A server runs at most 4 raids at once *(default)*; past that you are told the raid servers are busy.
  - An online raid lasts 30 minutes today (every generated map has the captain's lair), so it takes new players for
    about its first 21 minutes.
  - There is no online stash screen yet (#72): what you bring out is saved on the server, and the local stash screen does
    not show it.

  Without `--online`, docking starts an offline raid as before. The HG2 late-join playtest has not been run.
- **Extract kinds:** always-open, conditional, paid smuggler, and a shared one-shot. Some stay hidden until found.
- **Bosses:** phases, telegraphed attacks, unique drops. Each spawns only a few times per day.
- **Events:** rotating per-planet modifiers (solar storm, power surge, infestation), shown on the planet card. Not every
  planet has one at a time, so they stay occasional. After the first playable.

### Fear (dark, sound, stalker)

- **Lighting:** many raids are dark, so the flashlight cone is your vision and also gives you away (#61 is the
  prototype). Some raids are lit by setting: planet surfaces, powered stations. Flashlights are an upgrade path.
- **Sound runs both ways:** you hear threats; mobs hear your running, gunfire and doors. Crouch-walking is quiet.
- **Footstep noise** (#131): one rule in `Mob`, for every mob (gunner, scavenger, crawler, captain). A patrolling mob
  within `Player.footstep_radius()` of the player hears it through `Mob.hear` (turns toward it and goes ALERT).
  The radius is 140 px running or walking upright (`Player.FOOTSTEP_RADIUS`), 40 px crouch-walking
  (`FOOTSTEP_CROUCH_RADIUS`), and 0 when standing still or airborne. Legs `quiet` halves the crouch radius; boots
  `silent` makes it 0 (gunfire, melee and doors still carry). It runs in the simulation, never on a client. Mobs
  already fighting or retreating are unaffected, as for any heard sound.
- **Stalker:** an unkillable hunter, much rarer than 1 in 5. It may live on one specific raid planet.
  Slice 1 (#141): about 1 raid in 8 (seeded from the layout seed), at most one, never in the start room; a debug flag
  (`Debug.force_stalker` or `-- --stalker`) forces it. Hits only stagger it (knockback, flinch): no HP, no bar, no death.
  It hunts by sound only (gunfire, doors, grenades; footsteps with #131), never by sight: it walks to the last heard
  spot, searches a few seconds, drifts off and vents to another room (it also vents to reach a noise on another storey,
  only while the player can't see it). On reaching the player it lands one heavy hit (60% of max HP, never a one-shot
  from full), then retreats out of sight and ignores sounds for 25 s. Dread cue: a low drone and breathing that grows
  as it nears, heard through walls, and emergency lights near it flicker.
- **Style:** mostly dread, with only a few cheap ambushes.

### Towns (streets, buildings, cantina/speakeasy, lawless rules)

- Like LoZ II: a side-view street outside, with buildings you walk into (shops, bar, board).
- Streets: bar or speakeasy (Star Wars cantina vibe), shops, contract board, dock.
- Friendly towns add a clinic. Lawless towns add a fence, a smuggler and a fight pit.
- **Lawless towns:** GTA-style. No guards, so fights are allowed and theft is possible. Each has a few trusted vendors.
- **Dying in a lawless town (grill round 18, Q42):** it costs only what you carry on foot, not the hold or the stash.
  You respawn in the ship medbay with a credit bill.
- **Theft (grill round 18, Q43):** theft only from NPC shops and stalls; no pickpocketing players.

### Economy (credits, barter, drifting prices, sinks, durability)

- Credits everywhere; lawless towns also take barter.
- Prices drift by planet and by supply.
- Trader and XP already have tickets: #44 (trader), #53 (XP).
- **Durability:** light durability on guns (#99) and armor (#14). Trader repairs cost credits and slowly lower max durability (5% of the original per repair, floor 50%).
- **Credit sinks (EA, grill Q25):** market fee, repairs, fuel and stash upgrades (1000, 2500 and 5000 cr, plus 3, 6 and 10 alien
  alloy; see Stash upgrades under Risk and progression). No insurance in EA (grill Q22);
  insurance and bribes come later. **Docking fees** are a small extra sink, first pass (TM draft, 2026-11-27; the pure rules are built in
  `scripts/meta/docking_fees.gd`, #703, with no UI, save or Sector wiring yet): the
  friendly town charges 20 cr per dock, the lawless town 30 cr, and the hub and home docks are free. Free Traders get
  cheaper docking (grill Q67); the discount by tier is under Factions and standing. Because Q25 leaves docking out of
  the EA sink list, the owner may zero these fees without touching anything else.
- **Economy scale (reference for the first-pass numbers below):** a full tank of fuel is 100 cr (`ShipState.FUEL_PRICE`
  is 1 cr per unit); the pistol costs 200 cr, the SMG 450 and the rifle 700; alien alloy is worth 600; the trader buys
  at 40% of value; the stash upgrade tiers cost 1000, 2500 and 5000 cr plus 3, 6 and 10 alien alloy (#688, cut on #710).
- Market board, regional goods, the EA place list and crafted parts: see the sections below (grill Q77-Q84).

### Market board (Planned, not built; epic #74, boards live at hubs and towns, #72/#73)

Source: grill round 12 (R12), Q25, Q77, Q79.

- **Order (R12):** direct face-to-face trade at the hub comes first; the market board comes after it and takes a fee (a
  credit sink; Q25 lists the market fee as an EA sink).
- **Fee and limits (Q77):** the seller pays a 10% fee; each player has at most 10 listings; a listing expires after 48 h
  and goes back to the stash.
- **Free Trader standing (Q77):** lowers the fee by up to 5%. (How that scales by tier is below.)
- **One board per hub (Q79):** each hub has its own market board, with regional prices (hauler trade routes).

**First pass (TM draft, 2026-11-27)**, for the owner to tune after playtesting:

- **Fee by Free Trader tier:** the 5% in Q77 is read as percentage points off the 10% fee, at Honored. The seller's fee
  is: Unknown 10%, Known 9%, Trusted 8%, Respected 7%, Honored 5%. The fee is rounded up to a whole credit, at least
  1 cr, and is charged when the listing sells (an expired listing costs nothing). The table and the fee rule are in code: `MarketBoard.fee_for_tier(listing, tier)` and
  `MarketBoard.FEE_PERCENT_BY_TIER` (#704); wiring it into a sale is later server work.
- **Buyer:** the buyer pays the listed price and no fee, so the fee is the only sink on a sale.
- **Listed items:** a listed item leaves the stash while it is up (held by the board) and returns to the stash on
  expiry or cancel. The server holds it and settles the sale; no client decides the price or the transfer.
- **Standing from trade:** see Factions and standing (Free Traders).

### Regional goods and NPC prices (Pure rules built #705; trading UI, server dip state and items planned; epic #74)

Source: grill Q27, Q80, Q81.

- **Built (Q27, #237):** NPCs sell basics at fixed prices and buy anything at about 40% of value (a price floor). This
  is the existing trader (see Economy above).
- **Regional goods (Q80):** hubs and towns trade a handful of NPC goods: ore, fuel cells, medical supplies and alien
  artifacts. Each is cheap where it is produced and dear elsewhere.
- **Price dips (Q81):** heavy selling dips a good's local price; it recovers over a few hours.

**First pass (TM draft, 2026-11-27)**, for the owner to tune after playtesting:

- **Base price and producer:** each good has a base price. Where it is produced it sells for 70% of base; everywhere
  else it costs 130% of base.

  | Good | Base | Produced at |
  | --- | --- | --- |
  | Fuel cells | 25 cr | Central hub |
  | Ore | 40 cr | Lawless town (and a mining colony, if Q84 adds one) |
  | Medical supplies | 60 cr | Friendly town |
  | Alien artifacts | 400 cr | Lawless town |

- **Buying and selling:** an NPC sells a regional good at the local price and buys it at 90% of the local price. This is
  an exception to Q27's 40%: the 40% floor applies to loot items, and a trade good bought at 70% and sold elsewhere at
  130% x 90% = 117% of base gives a hauler about a 67% margin on a full route. The 10% spread plus dips keep it from
  being free money.
- **Dips (Q81):** each unit sold drops that good's local price by 2% of base, to a floor of 50% of base; it recovers
  at 10% of base per hour, so a full dip heals in about 5 hours ("a few hours").
- **Built (#705):** the pure rules above live in `scripts/meta/regional_goods.gd` (`RegionalGoods`: `local_price`, `buy_price` rounded up, `sell_price` rounded down, `dip_after_sale`, `dip_recovered`; integer credits, min 1). Not built: any UI, the server-held dip state, and the items.
- **Carried in the ship hold:** yes. Regional goods are ordinary stackable hold items (ore and fuel cells 1x1, medical
  supplies 1x1, an alien artifact 2x2), so the hold size is the hauler's cargo limit and losing the ship loses them.

### EA place list (Planned, not built; epics #72 hub, #73 towns)

Source: grill Q82, Q83, Q84 (round 26 is still open).

- **Central hub station (Q82/Q83):** Free Traders, safe, home docks, where you start. It has its own market board.
- **Friendly town planet (Q82/Q83):** the Authority; bounties and payoffs, and a clinic. It has its own market board.
- **Lawless town planet (Q82/Q83):** the Pirates; a fence, a smuggler and a fight pit. It has its own market board.
- **Open (Q84, round 26 not finished):** the owner wants more places than the hub and two towns (Q83: 1-3 more planets),
  and at least more derelicts. Proposed so far, none decided: a mining colony (neutral trade), an infested colony ship,
  a wrecked freighter and a dead research station. Next in the grill: grow the derelict list (for example a surface
  crash site, more variants). The grill is paused, so the final EA place count is **not decided**.

**Not decided:** the final list and count of EA places beyond the hub and two towns (Q84 open); which places get which
derelict type.

### Crafted parts (Q61; attachments built #380, ship modules planned, epic #77)

Source: grill Q61; blueprint sourcing is the built #397 text under Blueprints below.

- **Parts (Q61):** weapon attachments (scope, extended mag, suppressor; built, #380, see Weapon attachments) and ship
  modules (hold expander, fuel tank, shielded hold), all made from blueprints.
- **Rare blueprints (#397):** they come only from the locked loot room (Blueprints below; this replaces Q62's rare
  sources, grill round 28).

**Ship crafting module, first pass (TM draft, 2026-11-27):** it makes only the five consumable recipes of the hub
workbench (see Crafting): ammo, bandage, medkit, frag and the alloy medkits. It cannot make weapon attachments or ship
modules; those stay at the hub workbench, so blueprints keep their reason to go home. It uses the same recipes and costs as
the workbench, and takes its scrap and alloy from the ship's hold. The pure rules are built (#722,
`scripts/meta/ship_crafting.gd`); the module's UI and install flow are not.

**Not decided:** recipes and costs for the parts themselves (hold expander, fuel tank, shielded hold, bounty tracker).

### Reputation (witness-based, no morality meter)

- A crime only counts if someone sees or reports it. A clean, unseen crime doesn't hurt you with good towns.
- Witnesses: line of sight with a short report delay. Silence or scare the witness and the crime never counts.
- A mask later makes the crime count against "unknown".
- Why: the owner hates morality meters that pigeonhole players into good or bad. A skilled player keeps a good
  reputation and still does crimes.

### Bounties

- NPC hunters scale with the bounty. Player-placed bounties are in EA (grill Q57, Q63).
- Attacking a player in a town or space safe zone flags you Wanted; a raid kill is not a crime (grill Q14; see Player
  bounties and Wanted below).

### Contraband

- Friendly docks scan your hold. A shielded-hold module hides it.

### Factions and standing (Planned, not built; epic #75, ship unlocks #71)

Source: grill Q58, Q59, Q67, Q70, Q75. Nothing here is built.

The decided data (factions, tiers, rivals, unlock table) lives in `scripts/meta/factions.gd`; standing points, tier thresholds and the tier-to-unlock mapping have first-pass values below (TM draft, 2026-11-27). The pure rules for points, tiers, discount, rival loss and market-sale standing are built in `scripts/meta/standing.gd` (#706). Standing is now stored per faction in the server-owned profile (`Profile.standing`, `add_standing` applies a gain and the rival loss, #720; saved, never decays); nothing calls it yet.

- **Three factions (Q58):** the Authority (polices safe sectors, refuses docking to Wanted players), Free Traders (hubs,
  contracts) and Pirate clans (lawless sectors, fences).
- **No morality meter (Q58):** standing comes from business and contracts, never a good/evil meter. It is also separate
  from witness-based crime (see Reputation above).
- **Five tiers per faction (Q70):** Unknown, Known, Trusted, Respected, Honored. Unlocks come at Trusted, Respected and
  Honored.
- **Rivals (Q70):** the Authority and the Pirate clans are rivals; working for one slightly lowers standing with the
  other. The Free Traders are neutral.
- **Standing never decays (Q75):** it changes only through what you do.
- **What standing does (Q59):** better contracts, discounts of up to 15%, and several unique ships and blueprints per
  faction. Low standing means worse prices and fewer contracts, never being hunted.
- **Unlocks (Q67):**

  | Faction | Unlocks |
  | --- | --- |
  | Authority | Gunship, bounty-tracker module (shows Wanted players nearby), armor blueprint |
  | Free Traders | Hauler, hold-expander blueprint, cheaper docking |
  | Pirate clans | Interceptor, shielded-hold module, suppressor blueprint |

  The starter shuttle is free for everyone (Q67).

**First pass (TM draft, 2026-11-27)**, for the owner to tune after playtesting. These fill the numbers that used to
stay with #1:

- **Tier thresholds (Q70):** standing points per faction: Unknown 0, Known 100, Trusted 500, Respected 1500, Honored
  4000. At the contract rewards (Contracts section, +40 to +100 each) Known takes about 2-3 contracts and Honored
  about 60-80.
- **Standing per action:** a contract gives the standing in the Contracts table. An NPC pirate kill in a raid or
  in space gives the Authority +5 (clans get nothing from it). For Free Traders, each sale on the market board gives +1
  per 100 cr of sale price, at most +10 per sale. Standing stays business-only (Q58).
- **Rival loss (Q70, "slightly"):** the rival of the faction you gain with loses 10% of the points you gained, rounded
  down, never below 0. Free Traders have no rival.
- **Unlock tier (Q70, Q67):** Trusted: the blueprint (armor for the Authority, hold expander for Free Traders,
  suppressor for the Pirate clans). Respected: the ship (gunship, hauler, interceptor). Honored: the module or perk
  (bounty tracker, free docking, shielded hold).
- **Price discount (Q59, up to 15%):** Unknown 0%, Known 3%, Trusted 6%, Respected 10%, Honored 15%, on that
  faction's trader and ship prices.
- **Cheaper docking (Q67):** Free Trader tier takes this off the docking fee at any dock: Unknown 0%, Known 10%,
  Trusted 25%, Respected 50%, Honored 100% (free). The discounted fee rounds up to a whole credit. Pure rules built
  (`DockingFees.fee`, #703); not yet charged anywhere.

### Player bounties and Wanted (Planned, not built; epic #75, with #70)

Source: grill Q14, Q44, Q57, Q63.

- **Where Wanted applies (Q14):** raids are PvPvE and raid kills are not crimes. Wanted and witness rules apply only in
  towns and space safe zones. Party/alliance friendly fire is off (Q14).
- **Witnesses (Q44):** only NPCs are witnesses.
- **Placing a bounty (Q57):** when a Wanted player kills you, you can put credits on their head. You cannot collect on
  your own party member.
- **Payout (Q57):** a bounty pays out only after it has been up for 10 minutes.
- **Lifetime (Q63):** a bounty stays up until it is collected, or until the target pays it off at an Authority station
  for the bounty amount plus 25% (a credit sink).
- **Authority (Q58):** refuses docking to Wanted players.
- **Built so far (#534):** only the pure rules (10-minute payout delay, party exclusion, payoff cost) exist, in `scripts/meta/bounties.gd`. The Wanted flag, board, payouts and persistence are not built.

**Not decided:** what sets or ends the Wanted flag in the new model beyond "attacking a player in a town or safe zone"
(older grill text, round 1, says attacking a player flags you Wanted; Q14 narrows where); the minimum or maximum bounty
amount; whether NPC hunters (Bounties above) and player bounties stack.

### Contracts (Planned, not built; epic #76)

Source: grill Q45, Q47, Q76, Q78, rounds 4-5.

- **Where (rounds 4-5):** contracts come from the hub board and from towns.
- **EA kinds (Q76):** fetch, kill (a boss or an NPC pirate), timed delivery (a hauler job) and bounty. This is a starting
  set, not a cap; new kinds can be added later (Q76, Q45).
- **Later, not EA (Q76):** smuggling and passenger contracts come after EA.
- **Party rewards (Q78):** every member gets full XP and standing; credits are split evenly.
- **No dailies (Q47):** no login rewards or daily quests; the board refreshes itself.
- **Player card (grill round 18, Q46):** keep the player card uncluttered. Show at most one highlight (e.g. the best solo
  feat), with full records behind a click.

**Rewards, first pass (TM draft, 2026-11-27):** credits per contract; standing is in the Factions section.

| Kind | Credits | Standing |
| --- | --- | --- |
| Fetch | 150 | +40 |
| Kill, NPC pirate | 250 | +50 |
| Kill, boss | 600 | +100 |
| Timed delivery (hauler) | 300 | +60 |
| Bounty | the bounty amount | +40 |

Standing goes to the faction that posted the contract. A party splits credits and gets full standing (Q78).

**Not decided:** board refresh timing; whether Q46's solo bonus (about +25%
credits and XP, round 18) still applies alongside Q78's split; whether Q45's "contraband haul pays more" survives now that
smuggling is post-EA.

### Escape pods and the hold (Planned, not built; epic #71)

Source: grill Q68, Q69, Q73.

- **Ship destroyed (Q68):** everyone aboard ejects in escape pods that drift to the nearest safe hub. They keep their
  personal gear; only the ship and its hold are lost.
- **Flight home (Q73):** about 60 s in real time, skippable in safe sectors.
- **Lawless sectors (Q68, Q73):** pods can be shot down and hunted there, which costs the victim their personal gear.
- **Hold ownership (Q69):** the hold belongs to the ship owner. Each crew member gets a locked hold tab that the owner
  cannot take from.

**First pass (TM draft, 2026-11-27):**

- **Crew hold tab:** a fixed 4x3 grid (12 cells) per crew member, in addition to the ship's hold, so it never shrinks the
  owner's hold. It stays locked to its crew member (Q69).
- **Shot-down pod:** the victim's personal gear drops as lootable loot at the pod's wreck, so the hunter can take it; it
  is not destroyed. Attachments stay on a dropped gun (Q71). This matches Q68's "costs personal gear" and keeps hunting
  worth something. The server spawns the drop and decides who loots it.

**Not decided:** what "skippable" looks like in play (Q73 gives only the word).

### Crew

- Ship roles (gunner, engineer, medic), not raid followers.
- EA contracts are fetch, kill, timed delivery and bounty (a starting set, not a cap); smuggling and passenger
  contracts come after EA (grill Q76).
  Raid-following allies come later, if ever.

### Crafting

- Scrap and alien alloy become ammo, meds and parts, at the hub workbench or a ship crafting module.
- **Decided (slice 1, #126):** five recipes, below.
  - 2 scrap -> 60 ammo; 2 scrap -> 1 bandage; 3 bandage + 1 scrap -> 1 medkit; 3 scrap -> 1 frag; 1 alien alloy -> 3 medkits.
  - **Decided (grill Q61):** parts are weapon attachments (done, #380) and ship modules, both made from blueprints.
  - **First pass (TM draft, 2026-11-27):** the ship crafting module makes only these five consumable recipes (see
    Crafted parts); attachments and ship modules need the hub workbench.

### Progression

- Gear first, with a light capped XP layer (#53). Account XP unlocks horizontal things only and never raw HP or damage.
  - **XP sources** (decided in the simulation: `Mob.xp_reward` tallied by `Raid`, banked by `Profile.award_xp`): a gunner
    kill 25, a crawler kill 10, a brute kill 60; an extract +50 plus 10% (rounded down) of the extracted bag's item value. Death and MIA
    give the kill XP only.
  - **Levels**: level N needs 100 x N XP to reach level N+1; no level cap (#158: the number keeps climbing, so a player can show off a big level). Rewards stop at level 20 (`Profile.REWARD_MAX_LEVEL`, `reward_level()`); past it a level is only the number, never fair-fight power. Old saves clamped at the former cap of 10 keep their XP and level. Stored XP is bounded at the level-9999 threshold (`Profile.MAX_XP`, a sanity bound against corrupt saves, not a design cap); `level_for_xp` is closed form.
    Saved in the profile as `xp`. **Old-save migration (#100)**: profile version 3; loading a v1 or v2 save grants XP equal to 10% of its stash value (never lowering existing XP), saved at once so it happens once.
  - **Unlocks**: each level unlocks trader stock tiers. Level 1: pistol, ammo, bandage, battery. Level 2: SMG, frag. Level 3:
    medkit. Level 4: rifle. Level 5: extended mag. Level 6: scope. Level 7: suppressor (#380; the attachment levels live in `Attachments.DEFS`). Levels 8 and up only show progress for now (unlock checks use `reward_level()`, held at 20). `Profile.buy` refuses a locked item; the stash screen
    shows the level, an XP bar and greys out locked stock with "Lvl N". No max-HP or reload-speed bonuses.
  - The raid result screen shows the XP earned and a level-up banner.

### Multiplayer and PvP

- Online-only at launch (#1, rounds 11-12): a headless dedicated server runs each raid (see Networking). Single-player
  stays for dev and offline tests. Shared sectors (the shared space map, #804) come later;
  their plan, `docs/plans/804-shared-space-map.md`, awaits a member's approval.
- **Built so far** (#81 C1-C5): shared raids on the derelicts. Players join one live raid, late ones too, and can fight
  each other there; a raid director on the server's host places them and starts and reaps the raids ("Raids on planets";
  Networking).
- **Not built:** the shared space map (#804; each player's space map is still their own), the rented US East server for
  the director (plan 81 F1; "Join online", #821, is a separate one-raid playtest server) and Steam logins for release
  builds (#83). Neither human check of plan 81 has been run: the HG2 late-join playtest, or HG3 (a client on a second
  machine). Every automated check so far runs on one machine.
- Safe zones. Attacking a player in a town or space safe zone flags you Wanted: a bounty, and friendly towns refuse
  docking. Raid kills are not crimes (grill Q14; see Player bounties and Wanted).
- There is a player-pirate career.

### Audio

- Raids have no music: ambient drones and Minecraft-cave-style eerie sounds. Music only plays for bosses.
- **Boss music (#331)**: `boss_theme`, a 16 s seamless loop (A minor: a low pulse under a cold bed and a slow rising line;
  generated by `tools/sfx/gen_sfx.py`). `BossMusic` (built by `Main` for a raid with a captain, never the guided raid)
  starts it the first time the captain is in its fight state (it has woken, the trigger of its boss sounds) and stops it
  for good on the captain's death (1.5 s fade), the local run ending (player death, extract, MIA timeout) or the raid
  scene being freed (a restart also calls `Sfx.stop_all`). Exactly one voice (`Sfx.loop_start` keeps one per sound).
  It plays on the `SFX` bus at -12 dB, so the SFX volume applies, and ducks the `Ambience` drone by 10 dB while it
  plays. Presentation only: it reads simulation state and decides nothing; nothing plays headless or on the dedicated
  server (the networked raid scene does not build it). No music volume setting.
- Towns get cantina tunes. The owner will write a full jazz tune for the speakeasy.
- Space gets a synth pad (#330): `space_pad`, an 8 s seamless loop (soft detuned sine/triangle A minor add9 chord with a
  slow swell, generated by `tools/sfx/gen_sfx.py` like every other sound). `SpaceMap` starts it on entering and stops it
  on leaving (docking into a raid, the stash screen, quit to boot) through `Sfx.loop_start` / `Sfx.loop_stop`, which keep
  one voice per looping sound (re-entering never stacks) and record to the test sink; headless runs play nothing. It plays
  on the `Ambience` bus at -14 dB, like the raid drone, so the SFX volume and `ambience_volume` scale it. Raids, the stash
  screen and the result overlays never play it. Presentation only.

### Art

- 16 px pixel art on a 640x360 base (not SNES resolution, which is 256x224; the owner confirmed keeping 640x360).
- Each scene type gets its own palette.
- "Derelict" is a working title; don't spend time on it.

### Platform and input

- Keyboard and mouse first. Controller support is strongly wanted, so build the input layer ready for it.
- Ship on Steam (PC, Mac, Linux), plus Steam Deck once the controller is in.

### Dev tools

- **Hitch logger (#121, #175)**: in debug builds (`OS.is_debug_build()`, even with the debug gate off, so normal playtests record freezes) the `HitchWatch` autoload (`scripts/debug/hitch_logger.gd`) appends any
  frame over 100 ms to `user://hitches.log` as `timestamp frame=<ms> scene=<name> run=<pid>:<mode> phases=[...] win=[...] class=<class> mon=[...] events=[...]`.
  `win` is the window state at the stall (`focus`, `draw` = `window_can_draw()`, `mode`, `screen`, `hz`, `vsync`, `drawn` = frames drawn
  since the previous frame, `change` = the last focus/can_draw flip and its age, e.g. `hidden@1200ms`); `class` is the pure
  `HitchLogger.classify()` result: `render`, `process`, `physics`, `os` (the dominant phase), `no-draw` (a window that could not draw:
  `draw=0`, or `drawn=0` with the os phase dominant, and no render phase; a process or physics stall is never no-draw; never on a headless display, which uses the dominant phase) or `unknown` (no phases). The first
  hitch of each log path per process is preceded by one session line (`session driver=.. method=.. adapter=.. vendor=.. type=.. api=..
  screens=..`); it is written once per log path per process, so deleting the log mid-process does not write another.
  `HitchWatch.last_frame()` returns `{ms, phases, win, class}` of the frame just closed for every frame (set before the phase reset;
  read it from a `process_frame` listener, `phase_ms()` is already reset by then). All of this sampling stays behind the
  `OS.is_debug_build()` gate. `tests/soak_raid.gd` prints the session line, tags each frame over 250 ms with class and window state,
  takes `--vsync=on|off` (it prints the mode read back; `off` is uncapped unless `--maxfps=N`; both restored at finish) and
  summarises both `all over 250ms` and `visible over 250ms` (no-draw reported separately; unknown counts as visible; the no-draw
  exclusion from the bar waits for owner approval that the occlusion hypothesis is confirmed).
  `run` names the process (`game`, `headless`, or `script <path>` for `godot -s`); `godot -s` runs (tests, perf harnesses) log to
  `user://hitches_scripts.log` instead, because headless tests on a busy machine have multi-second frames (a level built in one
  frame) that read like game freezes (#175). `phases` splits the frame's wall time into `process` (scripts, timers, tweens,
  deferred calls), `render` (viewports, GPU driver, buffer swap/vsync), `os` (OS and input events, joypads, audio server update,
  debugger, frame pacing; also `_input` handlers and the first physics step's area/body callbacks) and `physics` (also
  multiplayer RPC handlers), so a freeze names where the main thread was; the comment in `hitch_logger.gd` has the detail. `mon`
  carries node, object, draw-call and video-memory counts. The events are the last 8
  tags from `HitchLog.note("...")` (profile/settings saves, level build, mob spawns, power/raid end, scene changes); add a
  note at any new heavy point. The events ring is only filled with the debug gate on. Freezes with an empty events list and a
  quiet log usually mean CPU contention (background Godot test suites) rather than game code. `tests/perf_raid.gd` is a scripted
  raid profile (not in TEST_CMD; it logs to `user://hitches_perf.log`); evidence lives in `test-results/hitch-profile/` and
  `test-results/freeze-soak/`.
- **Dev call telemetry (#778)**: a tester on a recorded dev call opens Pause > Dev call, types a name and the call code and
  joins, and the game's state lands beside the call notes on the hub (game id `derelict`, the same hub contract as match3).
  Nothing is sent without a typed code, the code is not saved across launches, and a dedicated server never joins.
  `CallLink` (autoload `CallFeed`) is the transport; `CallState` reads the current scene without changing it and queues
  `scene`, `round_start`, `round_end` and, every 30 s if changed, `snapshot` events. These events carry only game state (build,
  scene, mode, health, weapon, ammo, load, time left, kills, result, exit, killer label, item value, ship speed): no
  player id, server address, credential, file path or free text beyond the typed name. It stays joined across scenes;
  join and leave from the stash screen, the space map or a raid. While the Dev call page is open (or a text
  field has the focus) the keys and pad buttons are the page's: the avatar gets neutral input, no game hotkey or tutorial
  prompt sees them and the bag stays shut. A raid can end under the page; the page then closes and the result screen
  gets the focus and the keys. Joining or leaving by the button moves the focus off it, so a jump key cannot undo it.
- **Screen recording in a dev call (#790)**: the shared desktop recorder (claude-hive `game-recorder/`, v1.1.0) records the
  game's own picture, with no other window and no sound, and uploads it to the hub so the video lines up with the call
  notes. It is not committed: **the builder runs `bash tools/fetch_call_recorder.sh` (version and sha256 pinned) before
  importing and exporting** on Windows and macOS, and ships the library Godot puts beside the program. A clone or a build
  without it boots and behaves as before. The script needs `unzip`, which some Windows bash installs lack. There is no
  autoload entry: `CallFeed` makes the recorder as its own child when the addon is there, never on a dedicated server or
  a headless run. The Dev call page then has the recorder's box, "Also record the game screen (only the game, no
  sound)", unticked; neither it nor the code is saved. Recording needs both the hub's yes to the code and the tick (in
  either order). `● REC` and Stop show at the top right, under the raid timer and the minimap, with a ring at the
  pointer; the click on Stop never fires the gun; a pad cannot press Stop and unticks the box instead. Leaving, a closed, unknown, full or refused call, and a full hub (HTTP 507) stop the
  video and clear the box. When a recording ends by itself, the recorder's corner says why for 10 seconds. During a raid of
  an online match the recorder
  holds uploads back, two finished segments at most (a session's first segment still goes); older ones upload. The
  call code is hidden on the page while joined, because the window is what is recorded. It works on the stash screen, in
  a raid and in space, offline and online.

### Onboarding

- The first 10 minutes: a guided first raid, then the game opens up.
- **Guided first raid (#103, first slice of #84):** a new profile (no save yet) has `Profile.tutorial_done` false, so
  its first raid is the guided one; saves from before #103 load as done, so existing players never get it. The map
  is fixed: `GuidedRaid` builds a 3x2 RoomLayout from seed 11 (10 until #118 changed the room picks) and six hand-picked rooms
  (airlock start, the generator, the SHUTTLE DOCK and the powered CARGO HATCH). It is lit
  (`Level.dark = false`), with 2 weak gunners (30 HP, 4 damage, slower bursts), no crawlers, spitters or brutes, no boss and no vault.
  `TutorialPrompts` shows contextual prompts one at a time, never a wall of text: move and jump (at the start),
  ladder (next to one), first crate (E, Tab bag), first enemy in sight (shoot, reload), low HP at half or less
  (meds, jumps the queue) and the extract (stay in the zone). Short how-the-game-works prompts (#313) queue right behind the
  prompt that introduces them, still one at a time: the goal and MIA (after move), weight and loot risk (after the crate), armor, meds
  and durability with repairs (after the enemy). A prompt goes when you press one of its actions or
  after 8 s, and is saved in the profile (`tutorial_seen`) the moment it shows, so it never shows twice. Extracting
  or dying ends the tutorial (normal raids from then on). The stash screen's "Replay tutorial" button resets it and
  starts the guided raid again. Debug builds can skip it with F8 (the raid restarts as a normal one).
- **Tutorial over line (#692, H3 of #84):** the guided raid's result screen (extract or death) adds one line under the
  stats: the tutorial is over, next you sell your loot and gear up in the hub, then Undock to find a derelict. It shows once
  (`Profile.tutorial_over_seen`, saved with the profile; Replay tutorial does not bring it back) and old saves already past
  the tutorial load with it seen, so they never get it. It names no key or button, so it needs no glyphs; it wraps inside the summary's text column.
- **Hub hint after the guided raid (#691, H2 of #84):** the first stash screen after the guided raid ends (extract or
  death) shows one gold line under the help line: sell loot at the Trader, the loadout is what you take on a raid,
  Undock to find raids. `Profile.hub_hint_pending` is set when the guided raid ends and cleared (and saved) the moment
  the line shows, so it is one time only. Saves from before it, and the debug F8 skip, never set it.
- **Flight prompts on the first undock (#693, H6 of #84; folds in the #203 undock hint):** the first time in space after
  the guided raid shows three prompts, one at a time in `SpaceMap`, in the same hint panel: thrust and steer (by hull
  scheme), the sector map with the derelicts to fly to (the old #203 hint, no longer shown on its own), then fly close to
  a derelict, slow down and dock. Each goes when you do it (thrust, open the map, dock) or after 8 s (its clock stops
  while the map or tow screen covers the HUD). Buttons follow the active device (`InputGlyphs`). `Profile.flight_prompts_pending`
  is set when the guided raid ends (with the hub hint) and cleared, and saved, when the sequence ends, so it is one
  time only. Saves from before it, and the debug F8 skip, never set it: old saves past the tutorial do not see it.

### Wipes

- None for now.

### First playable

- One sector, dock at the hub, 2 raid planets, fuel, the hold, the bad shuttle, and roaming pirates leading to a
  boarding fight.
- Raid events come after it.

### Far future

- Settlements.

### Open

- Crafting beyond the first-pass ship module rule needs fleshing out (above).
- Player bounties are in EA (grill Q57, Q63; see Player bounties and Wanted); the player-pirate career is only
  named, not designed.
- Everything not written here is undecided; ask the owner before filling gaps.

## Prototype milestone

One map, 4–8 players, 3 guns, 1 boss, raid → extract → stash → hub end to end. Placeholder or asset-pack art until the
loop is fun. Movement and shooting feel come first.

- Pause and settings menu (#108): Esc opens a menu (Resume, Join online, Settings, Controls, Dev call, Quit to desktop; online, Back to single player instead of Join online, see "Join online (#821)") in a raid, on the stash screen and in space (#777; no mouse recapture there). Raids are live, so the menu does not pause them: the simulation keeps running under it and the menu says "raid continues"; opening it releases the mouse and closing it recaptures it. Esc in a loot panel or bag closes that first. A debug build adds a "Freeze game" toggle that truly pauses. Settings: master, SFX and Ambience volume sliders (the Ambience bus is created in code if missing), fullscreen, integer-scale lock, screen-shake intensity 0-100%, show damage numbers. They are saved to `user://settings.cfg` (the `Settings` autoload) and applied on boot; the SFX slider is the same state as the - / = keys, and F8/F9 still work. The Controls page is a read-only list of the active device's bindings (Heal, Throw and Use item are listed as "hold: pick", #182).
- Discoverable quit (#186): the title screen has Quit (#817), and the stash screen has a **Quit** button at the bottom right and a small dim "Esc: menu" hint above it. Quit saves the profile and then runs the Esc menu's `quit_to_desktop` (the stash screen holds its PauseMenu as `pause_menu`, which tests swap for a spy). The raid HUD shows the same "Esc: menu" hint under the controls hints, gated like them (debug build with the debug gate on). No confirmation dialog.
- Controls: Esc releases the mouse cursor (shows it, hides the crosshair, no firing; the game does not pause); a left click in the window recaptures it and that click does not fire. Focus loss also releases it. The mouse is also released (OS cursor visible) when a raid ends (extract, death or MIA result screen) and on the boot and stash screens; on the result screen no click, pad button or menu Resume takes it back (#827); entering a raid captures it again. While the game holds the mouse the crosshair stands in for the hidden cursor, in an offline and a networked raid alike, drawn over the open inventory and loot panel; an open quick-use wheel hides it.

## Item icons and tooltips (#115)

Every item is drawn as a code-made pixel icon on a 16x16 grid (`ItemIcons.draw(canvas_item, def, rect)`), scaled into
its cell; guns turn to lie along a tall footprint. The stash, the bag and loot panel, the armor slots and the trader
stock rows all use that one helper. A stack count prints in the cell corner as `60` (digits only since #56, so it fits a 16 px item rect in the pixel font; the tooltip keeps `x60`); durability bars and trader sell
prices stay on the stash cells. `ItemDef.short` (3 letters) and `ItemDef.description` live in `ItemRegistry.META`, the
single source for any remaining text (the weapon bar). Hovering a cell shows `ItemTooltip`: full name (with count),
description, heal or armor facts, value (per unit and total for stacks) and durability for gear.
`ItemTooltip.tooltip_for(stack)` builds the text, so a pad cursor can reuse it through `StashScreen.show_tip`.

## Workbench (slice 1) (#126)

The stash screen has a **Workbench** button that opens a panel of fixed recipes (`Workbench.RECIPES`, a data table in
`scripts/meta/workbench.gd`; `WorkbenchPanel` draws it). Crafting turns stash salvage into ammo and meds. It is decided by
the meta/profile layer (`Workbench.craft(profile, recipe)`), never inside a raid or by a raid client.

- **Recipes:** 2 scrap -> 60 ammo; 2 scrap -> 1 bandage; 3 bandage + 1 scrap -> 1 medkit; 3 scrap -> 1 frag; 1 alien alloy -> 3 medkits.
- **Balance rule** (asserted for every recipe in `tests/test_workbench.gd`): `SELL_PERCENT/100 x input value < output value <= input value` (0.4 today, #237).
  A recipe never creates credits (selling the result can't beat selling the inputs at 40%), yet beats selling the inputs and
  buying the output.
- **Unlock level:** a recipe follows its output's trader unlock level (frag Lvl 2, medkit Lvl 3), so crafting can't skip
  progression. Below it the button is disabled and shows "Lvl N".
- **Inputs come from the stash only**, not the loadout or pouch (same as repair). Each row shows have/need per input ("scrap 2/3").
- **Atomic:** the fit check runs after the inputs are taken out, so freed cells count. If the output still doesn't fit, nothing
  is consumed and the button is disabled. A successful craft saves the profile.
- Not in slice 1: crafting in a raid, ship modules, crafting timers.

### Blueprints (#378, grill Q55/Q62)

Blueprints are loot items (`Blueprints.DEFS` in `scripts/meta/blueprints.gd`, one 1x1 item each, registered in `ItemRegistry`)
that teach a workbench recipe beyond the five built-in ones.

- **Sources (#397, owner override of Q62, grill round 28):** blueprints are the rarest loot. They never drop from ordinary
  crates, mob/scavenger/crawler/spitter/brute bodies or the captain. On the colony ship they come **only** from the locked loot
  room: each vault strongroom crate (behind the locked `K` door) has a 12% chance of one blueprint, 30% of those rare (the Plate
  Carrier: 2 alien alloy -> 1 plate carrier; or one of the three attachment blueprints below, #380), the rest common (Ammo Cache:
  1 alien alloy -> 300 ammo; Medkit Assembly: 4 bandages -> 1 medkit); `LootTable.COMMON_BLUEPRINTS` / `RARE_BLUEPRINTS`,
  asserted in `tests/test_blueprints.gd`. The blueprint roll comes after the vault's item rolls, so every existing seeded layout
  is unchanged (the #380 attachment roll comes after it); a roll that does not fit the container is dropped. The "high-danger
  planets" source of Q62 waits for planets to have a danger level.
- **Learn or keep:** at the Workbench panel an unlearned blueprint in the stash shows a **Learn** row. Learning stores the recipe
  on the profile (`Profile.learned`, saved as `learned`, no version bump) and consumes one blueprint. A learned recipe is permanent:
  it survives death and is never wiped. Keeping the blueprint unlearned leaves it a stash item that sells to the trader at the
  usual 40% of its value (or trades to another player). A duplicate of a learned blueprint cannot be learned and stays sellable.
- Learned recipes join the panel after the five built-in ones and follow the same balance rule and unlock levels. Learning is a
  meta/profile-layer action like crafting; a client mirror never learns.
- Attachment blueprints (#380), one rare `Blueprints.DEFS` entry each, scrap only: Extended Mag Blueprint (250 cr: 7 scrap -> 1
  extended mag), Scope Blueprint (300 cr: 9 scrap -> 1 scope), Suppressor Blueprint (400 cr: 12 scrap -> 1 suppressor). Each
  passes the balance rule (84 < 200 <= 210, 108 < 250 <= 270, 144 < 350 <= 360). A recipe with alien alloy would salvage
  back an alloy worth more than the attachment, so none uses it. Their recipes unlock at the attachment's trader level (5, 6, 7).

### Salvage (#379, grill Q56)

The Workbench panel's header button (**Salvage >** / **< Craft**) switches it to a list of the stash items that can be
salvaged (`Workbench.salvage`), up to 8 rows at once. Salvaging turns an unwanted item into crafting materials.

- **Yield, item a recipe makes:** the first recipe that makes it (built-in before blueprint, learned or not) gives back, per
  input, 50% of what that many units took, rounded down but at least 1, once the stack holds one whole batch (a medkit
  gives 1 bandage + 1 scrap, a plate carrier 1 alien alloy, 60 ammo 1 scrap). Less than a batch counts as no recipe.
- **Yield, anything else:** 50% of its credit value in scrap (alien items in alien alloy; none exist yet besides the alloy),
  rounded down, no minimum: pistol 3 scrap, rifle 11, padded cap 2. An item worth too little for one whole scrap is not listed.
- **Never more than went in:** salvage never returns more of an input than crafting the item took, nor more value than the
  item's own, so crafting then salvaging can't create anything (asserted for every item and stack size in `tests/test_workbench.gd`).
- **Broken gear still salvages**, at full yield (wear does not lower it).
- **Never salvaged:** the materials themselves (scrap, alien alloy), blueprints (learn or sell them) and key items (the captain's ID).
- **Confirm:** a stack worth more than 150 credits (value x count) or carrying a rolled armor perk needs a second press: the first press arms the row ("Sure?
  ...") and pressing anything else disarms it, so a click never destroys good gear. A perked piece's prompt adds "(loses its perk)". Cheaper stacks salvage on one press. A gun's loaded rounds are lost, as when it is sold. An empty list says "Nothing to salvage in the stash" on entering salvage mode; salvaging the last row keeps its "Salvaged X" line instead.
- **Atomic, stash only:** like crafting, it works on stash items only, checks on a dry run that the materials fit once the item's
  cells are freed (else nothing happens), removes the item and adds the materials in one step and saves. A client mirror never salvages.
## Overworld slice 1 (#157)

- One sector (4000x3000 px) with the hub station and 2 derelicts as dock points. Top-down flight: W thrusts, A/D turn,
  E docks within 48 px. A crossing takes about 30 s at top speed.
- **Docking speed (#779):** a ship docks only at 25 px/s or slower (`ShipState.DOCK_MAX_SPEED`, about 20% of top speed), at the
  hub and at derelicts alike. Faster than that E does nothing, and the dock hint turns amber and reads "Too fast to dock at ...:
  speed N, max 25". A four-jet ship has no drag, so one with an empty tank cannot brake: if it drifts past a dock too fast it
  needs the distress beacon. The number is a first pass, to tune at playtest.
- Hub dock: refuels (free in slice 1, paid since slice 2) and opens the stash screen (Undock button returns to space). Derelict dock: starts a raid;
  its result screen (extract or death) returns you to space beside that derelict, fuel kept.
- Fuel: 100 units, 1.5/s while thrusting, turning and coasting are free. Empty means no thrust (slice 2 below).
- Boot goes into space (after the title screen's Play) for a saved profile whose guided first raid (#103) is done.
- Server-authoritative in shape: ship state (fuel, position, heading, velocity, flight sim) is a node, `ShipState`, with
  no input or drawing; `SpaceMap` only feeds it input. Ship state is saved in the profile (slice 2 below).
- Controller (#102, slice 1 of #82; keyboard and mouse stay primary): every gameplay action has a pad binding. Left
  stick moves (up/down need a firm 0.5 push, since up also jumps and down crouches); A jumps; B crouches / drops
  through; X interacts; Y reloads; RB fires; LB throws a grenade (hold: pick the throwable); LT uses an item (#182); d-pad left / up / right pick weapons 1 / 2 / 3
  (the d-pad does not move); d-pad down uses a med (hold: pick the med, right stick aims the wheel); right-stick click toggles the flashlight; Back opens the bag;
  Start is the menu button (closes panels, continues from the raid result screen, as do A and B, #344). In menus A accepts and B backs out.
- Last-used device: a pad button or a stick past 0.25 makes the pad active; a key, a mouse click or mouse movement
  makes keyboard/mouse active. The active device picks the aim source, the button hints and whether pad UI focus exists.
- Right-stick aim: past a 0.25 deadzone the stick aims, the crosshair sits 80 px out along it (also the grenade
  throw distance), and the camera leads toward it. A released stick keeps its aim; the still mouse is ignored until the
  keyboard/mouse is used again. Aim is input only, as before.
- Melee (#136, key C) is the right trigger (RT) on a pad (#152); it was the one gameplay action without a pad binding.
- Button prompts follow the active device (#152): `InputGlyphs.label(action)` returns the key or mouse button (keyboard/mouse) or the
  pad button (pad), read from the InputMap, and `fill("{interact} open")` swaps tokens in a template. Pad names are Xbox-style
  (default, text only): A/B/X/Y, LB/RB, LT/RT, L3/R3, D-Up/D-Down/D-Left/D-Right, View (Back), Menu (Start), L Stick / R Stick. Pseudo-actions
  `move`, `climb`, `dpad`, `menu` (Esc / Menu), `jets` and `continue` (Enter / Space / Esc / R, A / B / Menu) cover prompts that are not one
  binding. Every player-facing prompt uses it (loot/interact, extract, tutorial, pause-menu controls page, quick-key bar, map footers, HUD,
  stash and raid result hints) and re-words on
  `InputDevice.hub.device_changed` without reopening the screen. Out of scope: icons, PlayStation names, remapping.
- Pad buttons never release the mouse (only Esc does); a pad button press recaptures it.
- Pad UI: in the stash (and trader) the grids and armor boxes take focus only while the pad is active. The d-pad moves
  a cell cursor, focus neighbours link the panels and buttons, A clicks (move, wear, sell, buy; Start Raid only while it is shown, otherwise Undock is the way down) and Y
  shift-clicks (pouch). The open bag or loot panel holds focus the same way: d-pad cursor across both grids, A moves
  the item (in the bag, A on bag-grid armor wears it instead: timed swap, the bag stays open, #773; pouch armor and
  other items still quick-move, #394), Y drops it (bag; in a
  container-only panel Y is still the panel's and does nothing, never a reload), B / Back / X close it. A pad A or Y the
  open panel uses never reaches the game as a jump, up or reload, offline or networked, because the client strips that
  press from its input frame (`NetInput.consume_press`, #394, #433). Offline, `Player._pad_in_panel` also gates jump and
  reload while the panel is open; the strip covers the server and the tick after the bag closes. Keyboard Tab and
  Space behave as before, since a key press takes the pad focus away.
  The pause menu does the same: with the pad active each page focuses its first control (Resume, first slider, Back), d-pad Up/Down walk the rows, Left/Right adjust sliders, A activates, B / Start goes back or closes.
  The pad Controls page reads "Settings: <control>" for actions with no pad button but a Settings page control (shake, Ambience, SFX volume) (#345), and "Hold View" for Minimap (#347): on a pad a tap of View is the bag (acted on at release) and holding it 0.4 s toggles the minimap (`Looting`, `InputGlyphs.PAD_HOLD`; keyboard M is unchanged). `toggle_minimap` stays in the pad coverage test's `PAD_EXEMPT` since a hold is not an InputMap binding.
  The Trader tab, its stock rows and the Repair rows are pad-reachable too (#298): d-pad Right from the loadout reaches the tab, A opens it, Down walks the stock then the repair rows, Left returns to the loadout.
  The Workbench toggle and the Replay tutorial button are pad-reachable too (#299): d-pad Right from the Trader tab reaches Workbench, A toggles it (closing the Trader), Down walks the header's Salvage button (#379: A switches to the salvage rows and back) and then the craftable recipe rows (locked, short or full rows are skipped), A crafts, Left or B returns to the toggle and Left from there to the tab; Down from the armor still lands on Start Raid / Undock, and Replay tutorial hangs off it as on screen (Left of Undock, Up from Start Raid), so a pad player never replays the tutorial by accident.

## Networking (#154)

Online-only at launch (#1, rounds 11-12): a headless dedicated server runs each raid and is the source of truth. Slice 1
moves players; shooting and PvP run on the server since #264 (#36 S2), mobs since #266 (#36 S4), and loot and doors
since #267 (#36 S5); raid rules join in a later slice. Items marked *(default)* are the plan's defaults for the owner's
open questions on #1 that are still open (H1; H4 is handled by #516, H2, H3, H5 and H6 are decided); change them here when the owner decides, marked *(decided, ...)*.

Terms: **dedicated server** (a headless process that runs one raid and owns every gameplay node), **avatar** (a
player's body in a networked raid), **input frame** (one tick of a player's controls), **snapshot** (the server's
per-peer view of the raid), **prediction** (a client runs its own avatar ahead of the server), **reconciliation**
(correcting that prediction from a snapshot), **puppet** (a remote avatar a client draws from snapshots), **interest
management** (deciding what each peer may know), **raid instance** (one dedicated server process running one raid of
one derelict), **director** (the server process that places players in instances and launches and reaps them),
**seat** (the director's short-lived grant of one slot in one instance to one player id), **session lock** (the
director's record that a player id has a request being placed, a seat, a live run or an open server profile; at most
one per id), **held run** (a run whose player dropped; its avatar stands in the raid, #363), **played set** (the player
ids that have had a run in an instance), **orphan end** (an instance that lost its director link for too long quitting
without saving), **starting instance** (launched, not yet `ready`; it takes reservations), **reservation** (a room slot
the director holds on a starting instance for a waiting request), **retire** (the director asking an idle instance to
finish normally to free a capacity slot), **idle instance** (linked, no live run, no open profile, no seat or
reservation), **unlinked server** (a `--server` started without `--director-link`), **director-mode instance** (one
started with it), **save gate** (what a director-mode instance asks before every profile write).

- **N1 Transport.** Godot high-level multiplayer: `SceneMultiplayer` over `ENetMultiplayerPeer` (UDP). The server is
  peer 1 and the authority of every gameplay node. `server_relay` is off on every peer: clients never talk to each
  other. Gameplay state does not use `MultiplayerSynchronizer`/`MultiplayerSpawner`; the server sends each peer its own
  snapshot by RPC, so one function decides what each peer may know (N7). Default port 24600 *(default, H1)*.
  WebSocket/WebRTC are rejected (TCP head-of-line blocking; browsers are not a target). A Steam sockets peer is a later
  transport swap behind the same `MultiplayerPeer`, decided with Steam login.
  - ENet's packet throttle is off for every client (the server sets its deceleration to 0 on connect, and ENet sends the
    setting to the client): the default throttle lowers itself on round-trip jitter alone, not loss, and then drops that
    share of a peer's unreliable packets at the sender, so a burst of reliable events (a firefight) could starve the
    peer's snapshots. Snapshots are already small and budgeted (R4 in the #36 plan: at most 1200 bytes; see "Server
    mobs"), so nothing needs throttling. (#266)
  - A silent peer is not dropped before 15 s, and on a settled connection a gone one is dropped by 30 s: both ends set
    ENet's peer timeout (`NetRaid.PEER_TIMEOUT_*`), because ENet's default gives up from 5 s and a client whose render
    froze that long lost its connection. The server sets it only once it accepts the peer's hello (a reattach too), so a
    connection that never logs in keeps ENet's default. `tests/test_net_stall.gd` stalls each end for 11 s. (#819)
  - A server that froze did not tick meanwhile and can lose the input sent during it. The input seq jump cap
    (`NetServer.MAX_SEQ_JUMP`) therefore also accepts any seq the real time since the join or reattach explains (the
    client numbers one frame a tick), or the client's controls would stay dead on a live connection. (#819)
  - No UDP packet carries more than 500 bytes (#818): the hosted server's network stopped delivering packets of 520
    bytes and up while 512 still arrived. ENet joins messages into packets of up to about 1400 bytes and Godot has no
    setting for it, so `SmallPackets` (`scripts/net/small_packets.gd`) sits between ENet and the network on both ends: a
    packet that fits passes unchanged, a larger one travels as pieces and is joined at the other end. A lost piece
    loses its whole packet, which ENet treats as any other loss. On the server ENet listens on 127.0.0.1 only and
    `SmallPackets` owns the public port. `tests/test_net_small_packets.gd` joins real clients through a relay that drops
    everything over 512 bytes.
  - On a server `SmallPackets` also keeps one machine from locking others out (#836). It holds 64 remotes, at most 24
    of them from one address (an IPv4 address, or an IPv6 /64); past that a new one from that address is refused and
    none of its own is ended. Each remote carries one ENet connection (a second connect id is dropped until the server
    releases the place). Until the server accepts its login, ENet gets at most 32768 bytes of a remote, so it never puts
    a huge message together for a stranger. The raid server's ENet host has 64 slots and caps the players at 8 when the
    hello is accepted, so a connection that never logs in takes no player's place. It frees the place of a logged-in
    peer that disconnects in about a second. Limits: three or more addresses together can still fill the 64 places; a
    forged source address can use up that address's 24; and players behind one shared address share the 24. A "Join
    online" join takes two places (the screen's probe holds one for 60 s, then the join), so 8 players hold 16; an
    address that holds 24, logged in or not, is refused more until the old ones go.
- **N2 Rates.** Server and clients simulate at the 60 Hz physics rate. A client sends one packet per tick holding its
  last 4 unacked input frames (unreliable ordered), so a lost packet costs nothing. The server sends each peer a
  snapshot at 20 Hz (every 3rd tick).
- **N3 Input frames** are the only client-to-server gameplay message: `[seq, move_x, move_y, buttons, aim]` (buttons:
  jump held, up held, down held, jump pressed, up pressed; protocol 5 sends the v3 frame, N3b). A client never sends a
  position, velocity or outcome.
  - The input RPC is the only `any_peer` method; every server-to-client RPC is `authority`, so the engine drops it if a
    client calls it.
  - The server rejects (and counts) a packet that is not an Array of 1-8 well-formed frames, whole. It clamps the axes
    to -1..1, masks unknown buttons and wraps the aim; a frame at or below the highest `seq` received is ignored. The
    sender is only ever `get_remote_sender_id()`. A frame whose `seq` is more than 64 (2 x the 32-frame buffer cap) past
    the highest received, plus one per tick the peer has been silent (a client that stalled N ticks is N ahead), is
    dropped, so one huge `seq` cannot make the server ignore the peer's later frames.
  - Each avatar applies at most one frame per tick, so sending more frames never moves faster. With no new frame the
    server repeats the held controls with the "pressed" edges cleared, and after 12 consecutive ticks without a frame
    it decays them to neutral (axes and buttons off, aim kept), so a stalled client stops instead of running on until
    ENet times out. When the buffer stays above 6 frames for 10
    ticks it drops the oldest down to 2 and folds their "pressed" edges forward, so a jump press is never lost
    *(decided, H6 2026-11-25: keep it; tune in the first remote playtest)*.
- **N3a Intents (#36 plan; the offline seam is #259; networked in #267, see "As built" below).** Discrete
  actions that are not per-tick controls go as intents: a Dictionary naming an action and ids only (item instance ids,
  a container or door id, a grid of the actor's own, a cell), never a position, a count result, HP or an outcome.
  `RaidIntents.apply(actor, intent) -> bool` (`scripts/loot/raid_intents.gd`) is the one place a player changes an
  inventory, a container or a door in a raid: it validates the intent (well-formed with exactly the action's fields;
  reach from the actor's position: OPEN_RANGE to open a container, CLOSE_RANGE while it is open, the door's 24 px;
  ownership: every named stack is in one of the actor's own grids, `bag`, `pouch` while the bag is open, or the
  `container` it has open; state: the cell still holds the stack the click named, the hand holds what the intent says,
  a door is not already going that way) and then applies it, or rejects it with nothing changed and counts it on the
  actor. The actor is the player's `Looting` session (body, bag, pouch, open container, cursor hand). Offline, Looting
  builds each intent from what the player pointed at and applies it through the same validator, so single-player and
  the server share one rule. Actions: open and close a container, open and close the bag, quick-move (container and bag,
  bag and pouch), drop to a pile, wear armor (`WEAR`, and `WEAR_HELD` for the held piece dropped on its slot, #309; the
  bag stays open during the swap, #773), a cursor click or drag (#179), release the hand (never refused, so a held
  stack always lands), a door (the vault door: open only, the card checked by the simulation), and since #267 D3
  quick-use: `MED` (start a med) and `THROW` (throw a grenade; see "Quick-use intents"), (the #326 `BATTERY` intent was removed in #347:
  the server swaps a spare in by itself when the battery is empty).
  - **Item instance ids.** Every `ItemStack` gets a `uid` when it is made (a split makes a new one); containers and
    doors get one too. They are unique in the process, so within a raid, and never saved: the profile save format is
    unchanged and a loaded stack gets a fresh id. An intent whose stack id is held by more than one stack the actor can
    touch is refused, so a duplicated stack can never be moved on.
  - A repeated intent is refused by the state check (the stack has left the named grid, the cell changed, the door is
    already going that way), so applying one twice never moves anything twice.
  - Not intents: simulation-side changes (crate fills, a death's body, mobs and brutes moving doors, the tick closing a
    container out of reach or the bag of a dead player). Quick-use meds and grenades are intents on a networked server
    since #267 D3 (`MED`, `THROW`: see "Quick-use intents"). Deferred: the equip timer's completion
    (`Player._update_equip`) already re-checks `can_equip` (the stack is still in the bag), but that check lives in
    `Player`, not in the intent.
  - **As built (#267 D1, protocol 8).** *Transport, a recorded deviation from the plan's `_net_intent` RPC:* a raid
    intent rides #155's reliable `send_bytes` intent channel as its own packet type, `NetIntent.RAID_MAGIC` (`0x4C`)
    then one `RaidIntents` intent as a JSON object, like the profile intents beside it (#267 R1; D1 sent
    `var_to_bytes`, whose decoder logs an engine error line for every malformed packet a client sends). On the wire an
    action and a grid name are strings, ids whole numbers, a cell an `[x, y]` pair and a PAINT target a `[grid, cell]`
    pair; at most `NetIntent.MAX_RAID_BYTES` (8192; a PAINT over `RaidIntents.MAX_PAINT` cells is about 3.5 KB). The
    server checks the magic and the size, accepts only printable ASCII, parses with `JSON.parse` (silent on bad input)
    and rebuilds the Dictionary to `RaidIntents.FIELDS` (exactly the action's fields, each converted to its type: a
    `StringName`, an `int`, a `bool`, a `float`, a `Vector2i`), or drops it as `MALFORMED`; a malformed packet prints
    nothing. JSON has one number type, so a THROW's speed sent as `200` is the float 200. `RaidIntents.validate` then
    checks the meaning. Why: `_net_input` stays the only `any_peer` RPC (N3's invariant, which the S2.3 test checks on
    the RPC table); the channel already exists, names its sender by the packet's own peer, and lets the server bound a
    packet before decoding it instead of after the engine's RPC decoding. A client calls
    `NetRaid.send_raid_intent(intent)`. #155's sell, move and buy keep their own magic and rules (rejected while
    `in_raid`). *Queue:* `NetServer.receive_raid_intent` counts a packet against the peer's budget, rejects one that
    does not decode (`MALFORMED`), and queues the rest; at the start of the next server tick, before any avatar steps,
    the queue is applied in ascending peer id, then arrival order within a peer, each through
    `RaidIntents.apply(<that avatar's server Looting session>, intent)`: sender = the packet's peer only, reach from
    that avatar's server position at that tick, ownership, state. So two takes of one stack in one tick go to the lower
    peer id; the other finds the stack gone (`not_owned`). *Line of sight (#267 R1):* reach is a distance, so a crate,
    body, pile or door within it may stand behind a wall or a closed door (container uids are sequential, so a forger
    can name one). On the server an OPEN or DOOR that `RaidIntents` would accept also needs a clear segment on the world
    layer (`LineOfSight.MASK`: solid tiles and closed doors) from the avatar's shoulder eye to a crate's centre, to any
    of a body's or pile's fog points, or to a door's centre past that door itself (`NetServer._blocked`, one to three
    rays per such intent); else it is rejected as `blocked` and counted, nothing applied. Offline `Looting` and
    `RaidIntents` are unchanged. The vault (`vault_strongroom`) puts its crates (`T`) 16 px and more inside the locked
    door (`K`), behind solid tiles above and below, so no vault crate is within 24 px of a spot outside it; the check
    covers a moved or future layout and any crate behind a thin wall. *Budget:* `NetServer.MAX_RAID_INTENTS_PER_SECOND`
    (20) per peer per `INTENT_WINDOW_TICKS` (60) window; the excess is counted (`Peer.raid_throttled`) and dropped
    unapplied. Applied intents (`Peer.raid_applied`) and rejections by `RaidIntents` reason (`Peer.raid_rejected`) are
    counted per peer. *The actor:* each SERVER avatar has its own `Looting` session (`Peer.looting`, a child of the
    avatar, input off) with its pouch and its own hand; its tick closes a container out of `CLOSE_RANGE` and the bag of
    a dead avatar, as offline. Offline is unchanged: `Looting` applies its own intents locally.
- **N3b Input frame v3 (#36 plan; the offline seam is #262, sent since #264 at protocol 5).** Per-tick combat controls
  go in the input frame, not intents: `[seq, move_x, move_y, buttons, aim, slot]`. The buttons add fire held, fire
  pressed, reload pressed, melee pressed and flashlight pressed; `slot` is the selected weapon slot (0-2, clamped).
  `NetInput.encode_v3` / `decode_v3` carry it (decode rejects a malformed frame the way v2 does, requires an int slot,
  masks unknown bits). Clients send v3 (`NetClient` packs `encode_v3`) and the server decodes only v3
  (`NetInput.decode_packet`), so a v2 frame is now malformed; `encode` / `decode` stay as the v2 codec. A held repeat
  clears the new "pressed" edges and dropped frames fold them forward, like jump. A slot past the held guns selects
  nothing (the server avatar keeps its gun). A pad press the open panel used has its jump/up/reload edges stripped
  before sending (`NetInput.consume_press`, #394, #433; see Pad UI).
  - Server: each tick a live avatar runs `step_movement` then `Player.step_combat` on the same frame, so the gun, its
    `fire_rate` cooldown, the magazine and the reload timer are the server's alone; a flood of fire presses never
    shoots faster. A server avatar's trigger ignores `MouseCapture`, and the debug build's infinite reserve is offline
    only: a network avatar reloads from its carried `ammo`.
  - Offline seam: `Player` combat and its cancels read a frame, not `Input` directly: the gun (fire held, reload), melee, the
    med cancel (fire held, jump or up pressed) and the armor-equip cancel (a new fire press, jump or up pressed).
    OFFLINE samples that frame from `Input` once per tick exactly as before (a direct call outside the tick, such as
    the bag UI starting an equip, samples it then); the weapon keys, wheel and flashlight stay input events offline.
    `Player.step_combat(frame, delta)` runs the same pieces (gun timers, the frame's slot and flashlight press, melee,
    med, equip, the battery drain since #326, gun) for a server avatar, not the quick keys: those arrive as the `MED`
    and `THROW` raid intents since #267 D3 ("Quick-use intents"). `QuickSlots.tick` reads its keys from
    `QuickSlots.sample_keys()` (still `Input` offline).
  - Spread (N12) comes from `Player.spread_provider` (shot spread in, angle offset out; a non-number or non-finite offset counts as 0); unset, offline keeps
    `randf_range(-spread, spread)` exactly. Each shot's bullet takes `Player.shot_hit_mask` (default
    `Projectile.HIT_MASK`, world and enemies), so S2 (#264) adds players for PvP.
- **N4 Prediction** for your own avatar: the client runs the same `Player` movement step on its own frame at once and
  keeps its unacked frames with the predicted state after each. At the start of each physics tick it compares the
  newest snapshot's state at the acked `seq` with its prediction; on a mismatch (over 0.01 px or a different flag) it
  restores the server's state and replays the unacked frames silently. A correction over 0.5 px is drawn as an offset
  that decays over 0.1 s; one over 64 px snaps. All movement stepping runs inside the physics frame. Movement timers
  are separate from gun and visual timers, so a replay never speeds up the gun. The movement state ends with the
  carried weight (#264): a server avatar carries its kit, so a client restores the server's weight with the rest of the
  state and predicts at it (a different weight counts as a mismatch).
- **N5 Other players** are drawn by snapshot interpolation 100 ms (two snapshot intervals) in the past *(decided #154 H3, 2026-11-21:
  100 ms, tuned in the first remote playtest)*, linearly between the two snapshots around that time, holding the last pose when starved (no
  extrapolation). A puppet missing from one snapshot stays; it is removed only once the render time has passed the last
  snapshot that listed it, so a single dropped or short snapshot never flickers it. Puppets are presentation only: no collision, not damageable, no input.
- **N6 Bullets** (slice 2): projectiles exist only on the server. A peer that can see the shooter gets a spawn event
  (id, shooter, origin, velocity, tick); a peer that cannot gets the bullet only from where it enters its view, with
  no shooter id. Clients fly a cosmetic copy and remove it on the server's hit or despawn event; the shooter's client
  shows its shot at once and matches it to the server's by (shooter, input `seq`). Hits, damage and kills are the
  server's alone. No lag-compensation rewind at first, since bullets are visible travelling projectiles *(decided #154 H2, 2026-11-21: no rewind; revisit after the first networked PvP playtest)*.
  - As built (#264, server half): a server avatar's shot spawns a real `Projectile` in the server's world with
    `hit_mask = Projectile.HIT_MASK | Layers.PLAYER` (the shooter excluded by RID, as offline); `Player.take_damage`,
    with armor, runs on the server. The server names each bullet (`NetServer.bullets`) and sends the spawn event (bullet
    id, shooter peer id, the shooter's input `seq`, origin at the muzzle, velocity, tick) to every live peer to whom the
    shooter is relevant under N7's snapshot-tick sight cache when it fires (the shooter always is); the bullet's end
    (`Projectile.ended`) goes as a hit or despawn event (bullet id, tick) only to the peers that still know it (below).
    The server draws nothing (no casing). The client half (cosmetic bullets, the predicted shot and the HUD) is built:
    see the N11 "As built (#264 D2, client half)" bullet.
  - As built (#265, entering and leaving view): every server tick, each live bullet older than the tick is tested
    against the sight (N7) of every peer. A projectile steps after `NetRaid` in the frame (and first steps the
    frame after its spawn), so the position read at tick T is the bullet's at T - 1 on the spawn's timeline, and these
    events are stamped T - 1.
    - Entering: the first time it is inside the sight of a peer that does not know it, that peer gets `BULLET_ENTER`
      (bullet id, position, velocity, tick): no shooter id, no `seq`. Never while the bullet is within its shooter's
      hitbox (read from its collision shape) grown by 2 px (`NetServer.MUZZLE_MARGIN`): a hidden shooter's muzzle is
      never placed, and the first entry is the first position clear of that margin. The client draws it like a remote
      cosmetic from the entry point (fast-forwarded by the ticks it came late; nothing to snap).
    - Leaving: a peer that knows it, once its position is out of that peer's sight, gets `BULLET_DESPAWN` there and
      forgets it (it can enter again). The point it left view is in view, so a third peer never learns where an unseen
      target was hit.
    - The real end (`HIT` or `DESPAWN`) goes only to the peers that still know the bullet; a hit whose point (1 px short
      of it) is outside a knower's sight reaches that knower as a `DESPAWN`, the same notice as leaving view.
- **N7 Interest management.** Each peer's snapshot is built through one filter, `NetServer.relevant(viewer, entity)`.
  Slice 1: every avatar is relevant. From slice 2 an entity's state is sent only while it is in sight of that peer's
  player by the fog's own rule (cast from the shoulder; solid tiles and closed doors block), computed on the server.
  When sight is lost the server sends one "gone" notice and the client fades the entity out over a short time
  (`NetClient.GONE_FADE_SEC`, 0.25 s, a tunable const), frozen at its last drawn position and pose: no grace period of
  live state, since nothing more is sent *(decided, #154 H4: "slight fade, makes it look less glitchy and more
  intentional"; #516)*. Sounds go out as positional cue events, never entity state. A hidden enemy's state never
  reaches the client, so a wallhack has nothing to show.
  - **Gone fade (#516).** A remote avatar's, mob's or mob body's puppet hidden by its `GONE` leaves the live tables at
    once (`NetClient.puppets`, `mob_puppets`, `body_puppets`) and its node goes to `NetClient.fading`: alpha falls
    linearly from 1 to 0 over the fade, then it is removed. During the fade it is cosmetic only: no interpolation, no
    movement, no hit marker or interaction, and no new information (the server sends nothing after `GONE`, so it can
    only show the last state the client already had). No protocol or server change. A snapshot entry newer than the
    `GONE` (the N11 ordering rule) during the fade cancels it: the same node is live again at full alpha and its live
    position; one built before the `GONE` stays ignored. Deaths and the raid ending keep their at-once removal; the
    wire carries no reason with a `GONE`, so the client reads it from what it already has: a body first listed at or
    after the `GONE`'s tick within `NetClient.DEATH_BODY_PX` (48 px) of the puppet (a mob's body entry, which begins
    in the snapshot its `GONE` comes with; a KIA avatar's player-body container, where it fell) is a death; an avatar
    standing in an extract zone is taken as extracted; this avatar dead (its snapshot at 0 HP) or its raid result in
    ends every fade. These guesses are presentation only: they pick between fading and going, never a death, loot or
    an extract. A death that leaves no body (a vent moth, a swarm crawler past the pack's loot bodies), a mob the
    server frees, and any other removal the wire cannot tell from leaving sight (an avatar's peer removed with no body
    and outside an extract zone) fade. A puppet's flashlight light is not faded (lights ignore modulate).
  - As built (#265, #36 S3): `relevant(viewer, entity)` is the fog's own rule, evaluated per point as one segment cast
    (`NetServer.point_in_sight`): a point is in sight when it is inside the **N13 rect** (640x360 grown by the fog's
    `VIEW_GROW`, 32 px, and the camera's `max_look_ahead`, 80 px, on each side: 864x584, centred on the viewer avatar's
    shoulder eye; `NetServer.sight_rect`) and the segment from the shoulder eye to it is clear of `LineOfSight.MASK` in
    the server's physics space, so solid tiles block. The fog's sight polygon (`FogOfWar.compute_sight`) is star-shaped
    around that eye, so this is exactly being inside it (`tests/test_net_interest.gd` keeps the polygon as its oracle
    and checks they agree). A ray per (viewer, point) is cheap enough to run every tick for 8 peers; the polygon per
    viewer per snapshot tick was not (its frame spike every third tick made `tests/test_net.gd`'s prediction check
    flaky). An avatar is relevant while its shoulder eye or body centre is in sight. A viewer always sees itself; a KIA
    avatar is nobody's, and a KIA viewer sees nobody else (see "Death (KIA)").
  - Deviation from the #36 plan: the N13 rect is centred on the avatar's shoulder eye (the fog's eye), not its position.
  - **Scoped avatars (#380, O8).** The rect grows per avatar by its own camera lead cap, `Player.look_ahead_cap()`: 80 px
    (`NetServer.LOOK_AHEAD`, the unscoped base), or 160 px while the gun in its hand has a scope (1024x744). The server
    reads it from its own copy of that avatar's bag, so a client can never claim a scope. Each viewer's rect is read with
    its eye, once per snapshot tick, and cached beside it (a killed viewer keeps both); the client fog's clamp
    (`NetServer.sight_rect` on the predicted avatar, whose bag mirror carries the attachments) grows the same way.
  - Each viewer's eye is read at most once per snapshot tick (after every avatar has moved on it) and cached until the
    next; snapshots, bullet spawns and the bullets' entry and leave checks all cast from the cached eye. Shots fired
    during the avatar loop are announced (spawn, sound cue) after it, once that tick's cache is current; no sight
    decision is ever made mid-loop, when only some avatars have moved. A viewer killed this tick keeps the eye it had
    when it died, and the end of a bullet it knew is judged from there.
  - **Gone:** an avatar listed in a peer's last snapshot that is not relevant now gets that peer one `GONE` (N11) before
    the snapshot; a peer removed from the server sends it at once. The client ends the live puppet at once (no grace)
    and fades its node out (#516, "Gone fade" above).
    Since #268 a mid-raid disconnect removes nothing (the avatar stays in the raid, "Raid rules and results"): its
    `GONE` comes when the avatar leaves the raid. A reconnect (#363) keeps the avatar and its entity id, so other
    viewers see no `GONE` and no new puppet.
  - **Sound cues:** a shot by an avatar a live peer cannot see, within `Sfx.MAX_DISTANCE` (900 px) of that peer's
    avatar, gets it a `SOUND` (cue `GUNSHOT`, the muzzle position, tick), no entity id; the client plays it with
    `Sfx.play_at`. A shot the peer can see (a `BULLET_SPAWN` from another shooter) is played the same way at its origin.
  - **Client fog (#265 D2):** each client runs its own `FogOfWar` on its predicted avatar (built when it joins; never on
    the server) for terrain dimming and hiding puppets and cosmetic bullets out of sight. It is presentation only; the
    server's `relevant()` stays the authority on what a client knows. No protocol change.
    - N13 clause: the client's fog never shows terrain or entities outside the server's sight rect. The camera's screen
      is clamped to the level's edges, so near the left or right map edge it reaches past the N13 rect; the networked
      client's fog therefore intersects its view with `NetServer.sight_rect(<its avatar>)` on every compute
      (`FogOfWar.view_clamp`; unset offline, where the view is exactly the camera's).
    - Built only on a client with a display, like the HUD (`NetRaid.build_fog()`, which a test calls on a headless
      client): its per-tick sight cast in every headless harness client slowed the in-process harness enough to make
      `tests/test_net.gd`'s prediction check flaky.
  - Doors (#267 D2, see "Server doors"): a closed server door sits on the world layer the sight segment casts against
    (`LineOfSight.MASK`), so it blocks `point_in_sight` and the server's rule from the moment its collision changes
    (the cast reads the live physics space). The client fog passes its own door nodes' corners to `compute_sight` as
    offline (`FogOfWar` gathers the doors of its own world), and those nodes follow the last state the client saw.
- **N7a Send seam and leak capture (#36 plan, built in #264).** Every server-to-client payload leaves through one
  function, `NetRaid._send(peer, kind, payload)`, for every kind: `snapshot`, `event` (N11), `raid_info`, `profile`,
  and since #267 `contents` and `own` (the loot payloads, sent by the N11 event RPC as `CONTENTS` and `OWN` events; a
  raid intent gets no reply of its own: its effect shows in the next `own` and `contents`, except a DOOR intent the
  locked vault door refuses, which gets its actor alone a `REFUSED` event: "Door feedback"). In a debug build only, with
  the test flag `NetRaid.capture_outbox` set, `_send` first appends `[server tick, kind, deep copy of payload]` to the
  peer's `NetServer.Peer.outbox`, a ring of the last 600 ticks (10 s). A test avatar with no network behind it gets
  nothing. Leak checks (S3 on) read the outbox, never `Peer.sent`; the checker is `leaks()` in `tests/net_harness.gd`
  (#265), run on the outbox and on the client's received record (`NetClient.snapshot_log` and `events`, debug builds).
  **Leak** (for viewer V and an entity X the server says V cannot see at tick T): X's id as an entity key; a
  `Vector2` within 2 px of X or inside its hitbox (positional sound cues excepted); a damage, hit or death event naming
  X as attacker or source; contents of a container V has not opened in reach; the state of a body, pile or door out of
  V's sight. A bullet entering V's view without a shooter id is not a leak of its shooter. The checker reads ids from
  ints and packed int arrays, and positions from `Vector2`, `Vector2i`, `Rect2`/`Rect2i` corners and centre, packed
  vector and float arrays and any two floats side by side; its attacker clause covers the end of a bullet whose spawn
  naming X was sent to V inside the hidden interval. One exception to `_send`: the login reject packet
  (`NetAuth.encode_reject`, sent by `send_bytes` to a peer with no avatar) is the one payload outside it; it carries
  only a reject code.
- **N8 Launch flags.** One binary. `--server [--port N] [--bind IP] [--seed S]` runs a dedicated server for one raid
  (with `--headless`); `--connect <host> [--port N]` joins as a client. Flags work before or after `--`. No flag:
  single-player as before (dev and offline tests). `--server` and `--connect` are the real launch path and work in
  release builds *(decided, H5 2026-11-24: on for playtesting; the only way to join until Steam login lands)*. Dev runs and tests bind 127.0.0.1; a real server binds `*`. A client that cannot
  connect in 10 s prints `NET: connection failed`; on a lost server a headless client prints `NET: disconnected` and
  quits. Debug-only test hooks (`--net-quit-after`, `--net-exit-when-empty <sec>` (#772: a server quits when nobody has
  connected within that long of listening, or about 1 s after its last connected peer leaves; a disconnected player's
  held avatar does not count), `--net-token`, `--net-autopilot`, `--net-report`, `--net-raid-duration`,
  and #269's `--net-autopilot-route <file>`, `--net-autopilot-hunt`, `--net-mob-ignore-peers`; the last two take no
  value, and #821's `--net-idle-exit <sec>`, `--net-restart-when-done`, `--net-stop-file <path>` and `--net-reconnect-window <sec>`, see "Join online") are read only when `OS.is_debug_build()`. A bad net flag (an unusable `--port`, `--seed`, `--bind` or `--connect`) logs
  `NET: bad launch flags: ...` and starts single-player instead, so a release player is never locked out of the game;
  with `--server` it still exits non-zero, so a misconfigured server is loud.
  **Dev launch path (#269).** Debug builds only: the stash screen's "Join dev server" button (beside Undock) and the
  space map's F7 key (with an "F7: join dev server (debug)" hint) join `127.0.0.1:24600` as a client without
  `--connect`. `NetLaunch.dev_join` builds the same config as `--connect 127.0.0.1 --port 24600 --dev-login p<pid>`
  (the name is unique per process, so two windows are two players); `NetLaunch.pending` hands it to the NetRaid once
  (`current()` returns and clears it). A release build has no button, key, hint or hand-off for this dev join ("Join online", #821, is the one every build has). The button, F7 and the hint
  are gated by build flavour (`OS.is_debug_build()`), deliberately not by DebugGate (#119), so HG2 works from
  `godot --path .` without `--dev`. A dev join first probes `127.0.0.1:24600` (`DevServer`, #772), waiting up
  to 2 s and showing "Starting local server..." meanwhile. A server that answers is used as it is and never stopped. If
  none answers, the game starts its own headless one from the same executable (`--server --bind 127.0.0.1 --port 24600
  --allow-dev-login --net-exit-when-empty 60`, log in `user://dev_server.log`), waits up to 30 s for it, then joins. That
  server exits on its own when nobody is connected to it, so it does not stay after the client that started it leaves,
  quits, crashes or is killed (a killed client takes up to about 30 s to be noticed), and a second window that joined it
  keeps playing. A client that never connected stops the server it started. Each dev join's `p<pid>` login creates a new `server_profiles/dev_p<pid>.json` on
  the dev server. Continue on the result screen still returns to the title route offline; a dev join that cannot reach
  the server, or loses it, shows the reason and returns to the title route the same way (a headless client exits). HG2 playtest (to keep one
  server across both windows): `godot --headless --path . -- --server --bind 127.0.0.1 --seed 4242 --allow-dev-login`, then two `godot --path .` windows that join from the stash or the space
  map, or start with `-- --connect 127.0.0.1 --dev-login <name>`.
- **N9 Test harness.** In-process: three `SubViewport` branches (server, client A, client B), each with its own
  `World2D` and `SceneMultiplayer`, joined over real ENet on 127.0.0.1 (`tests/net_harness.gd`, used by
  `tests/test_net.gd`, `tests/test_net_combat.gd`, `tests/test_net_interest.gd` and `tests/test_net_fog.gd`; it sets
  `Profile.current` to a read-only sentinel before the server starts and checks it is unchanged after). Process level:
  three Godot processes with the real flags (`tests/test_net_processes.gd`).
- **N10 Slice 1 raid.** The server's `Level` built from its seed plus one avatar per peer at the spawn. No mobs (until
  #266: see "Server mobs"), crates (until #267: "Server loot"), doors (until #267 D2: "Server doors"), extracts, raid
  timer, fog, darkness or HUD (an HP/ammo HUD since #264). The client never reads or writes a local profile file and
  never writes the profile: it holds a pushed read-only mirror (the server owns the profile: see "Server-owned profile
  (#155)"). On connect the client's first message is a hello (protocol version, login credential and debug token: see "Login (#156)"), sent
  as a reliable custom packet (`SceneMultiplayer.send_bytes`), not an RPC, so the input RPC stays the only `any_peer`
  method. The server spawns nothing for a peer until a matching hello arrives: a different protocol version, a wrong
  token or a malformed hello gets the peer disconnected (`NET: refused peer ...`), as does a peer silent for 5 s. Then
  the server creates the avatar and sends `raid_info` (protocol version, seed, your peer id, server tick, room ids); the
  client still refuses a different protocol version (`NET: protocol mismatch`) or a map whose room ids differ
  (`NET: map mismatch`). The client type- and shape-checks `raid_info` and every snapshot field; a malformed one
  disconnects it (`NET: malformed raid_info` / `NET: malformed snapshot`). A repeated `raid_info` is ignored. Rooms to
  avoid (#364): the raid is built once at server start, before any peer joins, so the server uses the union of every
  saved server profile's `last_rooms`; the raid_info carries that list (protocol 15, eighth field) so the client
  assembles the same map, and each player's result records the raid's room ids into its profile `last_rooms`, as
  `RoomHistory` does offline. The list is capped at 64 room ids (#411, above the room library, so a normal server never hits it): the server
  reads only profile files named for a valid id, keeps valid room ids, most recently saved profile first; the client
  refuses a `raid_info` whose avoid list is longer or holds a non-room-id string (`NET: malformed raid_info`). The
  wire shape is unchanged (no protocol bump).
- **Snapshot (protocol 5, #264).** `[server tick, ack seq, own movement state, puppet entries, own combat state]`; the
  combat own-state is `Player.combat_state()`: `[hp, ammo in the magazine, reloading, reload progress, slot, flashlight
  on, battery charge, battery swap progress, gun in hand jammed]` (the ninth from protocol 23, #814: the mirrored stacks
  carry no durability; the sixth from protocol 13, the last two from protocol 14: the server's
  battery charge 0..1 and the swap progress 0..1, 0 when idle; the client shows them and never ticks its own battery. A
  puppet entry stays a binary light flag, no charge: N7a). The client type-checks it with the rest
  (`NetClient.valid_snapshot`) and keeps the newest in `NetClient.own_combat`.
  Protocol 6 (#265): same shape; puppet entries list only the avatars relevant to the peer (N7), and the events add
  `GONE`, `BULLET_ENTER` and `SOUND`. Protocol 7 (#266): the server sends `[..., own combat state, mob entries, body
  entries]` (see "Server mobs"); the client still accepts the 5-field form as a snapshot with no mob payload.
  Protocol 8 (#267): `[..., mob entries, body entries, container entries]` (see "Server loot"), plus the `GONE` in
  `NS_CONTAINER` and the `CONTENTS` and `OWN` events; the client still accepts the 5- and 7-field forms.
  Protocol 9 (#267 D2): `[..., container entries, door entries]` (see "Server doors"), plus the `GONE` in `NS_DOOR`;
  the client still accepts the 5-, 7- and 8-field forms. Bumped from 8 (unreleased) because the snapshot has a new
  field: a protocol-8 client would refuse it as a malformed snapshot mid-raid, while the bump refuses it at the hello.
  Protocol 10 (#267 D3): the snapshot is unchanged; the events add the grenade's spawn and entry forms (`PROJ_GRENADE`),
  `EXPLOSION`, the `BLAST` cue and `REFUSED`, and the raid intents `MED` and `THROW` (see "Server grenades", "Quick-use
  intents", "Door feedback"). Bumped because a protocol-9 client would refuse those events as malformed mid-raid. Still
  protocol 10 after the #267 review (R1, before any release): raid intents travel as JSON instead of `var_to_bytes`
  (N3a "As built"), and `OWN` adds the worn pieces' perks and the busy bits (10 fields: "Server loot"). History: 5
  (#264) v3 frames, N11 events, combat own-state; 6 (#265) sight-filtered snapshots, `GONE`, `BULLET_ENTER`, `SOUND`;
  7 (#266) mobs and bodies; 8 (#267 D1) containers, `CONTENTS`, `OWN`, raid intents; 9 (#267 D2) doors; 10 (#267 D3,
  R1) grenades, `EXPLOSION`, `BLAST`, `REFUSED`, `MED`, `THROW`, JSON intents, `OWN`'s perks and busy bits; 11 (#268)
  the `RESULT` event and the `POWER` and `PAY` raid intents (see "Raid rules and results"): new shapes a protocol-10
  peer would refuse mid-raid, so the bump refuses it at the hello; 12 (#268 D2) the `raid_info` clock field (a seventh
  field, the server's remaining raid time) and the `RAID_STATE` event (see "The client's side of the rules"); 13 (#269 D2)
  a ninth field on the puppet entry (`flashlight on`) and a sixth on the combat own-state (see "Client presentation"):
  new shapes a protocol-12 peer would refuse as malformed mid-raid, so the bump refuses it at the hello; 14 (#326) the
  combat own-state's battery charge and swap progress (a seventh and eighth field) (and, until #347 removed it, a `BATTERY` raid intent): a
  protocol-13 peer would refuse the own-state, so the bump refuses it at the hello; 15 (#364) the `raid_info`'s eighth
  field (the rooms the layout avoided); 16 (#380) a seventh field on every loot stack entry (the attachment ids mounted
  on a gun, in slot order: `NetLoot.stack_entry`) and `BUSY_ATTACH` (4) in `OWN`'s busy bits, with the `ATTACH` raid
  intent: shapes a protocol-15 peer would refuse as malformed, so the bump refuses it at the hello; 17 (#493) the
  `ANNOUNCE` event (a raid event line by fixed `RaidEvents.Line` id; see Raid events (D3)): a new event shape a
  protocol-16 peer would refuse as malformed mid-raid, so the bump refuses it at the hello; 18 (#457) the `BLACKOUT`
  event (`[kind, tick, on]`, one bool for both edges): a protocol-17 peer would refuse it as malformed mid-raid, so the
  bump refuses it at the hello; 19 (#494) the `BEACON` event (`[kind, tick, at, sound]`) and the `SCREECH` map-wide
  cue: shapes a protocol-18 peer would refuse as malformed mid-raid, so the bump refuses it at the hello; 20 (#774) the
  movement state's weight runs past 1 (to 1.5) and the jump penalty is spread over that range: no new field, but a
  protocol-19 client would predict another jump from the same snapshot, so the bump refuses it at the hello; 23 (#814)
  the combat own-state's ninth field (the gun in hand is jammed): a protocol-22 peer would refuse the own-state, so the
  bump refuses it at the hello.
- **Own-avatar sounds (#814).** Only the server steps an avatar's combat, so it plays none of that avatar's sounds and
  the client plays them itself (`NetClient`). Predicted with the input, at once: the shot (the gun's pitch, a
  suppressor's volume; the server's spawn of it then plays nothing, and an own spawn nothing predicted is heard then),
  the empty click and the melee slash. From the server's word: reload, flashlight and battery sounds (combat own-state
  changes), med, armor and attachment swap sounds (`OWN`'s busy bits), hurt (`DAMAGE`) and death (`DEATH`). As offline,
  a melee that cancels a reload plays no finish, and a med that left the bag ends silently when its time runs out. The first
  state after a join or rejoin plays nothing. Movement sounds are the predicted movement step's own.
- **Client presentation (#269, #36 S7; protocol 13).** A networked client with a display gets the rest of the single-player
  look through one idempotent `NetRaid.build_presentation()` (called from `_on_raid_info` beside `build_hud`, `build_fog`
  and `build_loot_ui`; never on the server, not in a headless client unless a test calls it). Presentation only: nothing
  here decides damage, loot or extraction.
  - **Darkness and lights.** `Darkness.apply` on the client (the tint and the emergency lights; none on a lit level),
    `ShadowBudget` on those lights, and a `Flashlight` on the local predicted avatar.
  - **Other players' flashlights.** Each puppet carries a `Flashlight` whose cone follows the entry's ninth field,
    `flashlight on` (`Player.puppet_entry`, `PUPPET_FIELDS` 9). The local avatar's follows the combat own-state's sixth
    field (`COMBAT_STATE_FIELDS` 9: after it the battery charge and swap progress, #326, and the gun jammed, #814;
    `NetClient._apply_own_combat`). There is no local prediction of the toggle: the server handles the frame's
    flashlight bit (V) and its state is the truth, so the cone changes a round trip after the press. A puppet's battery
    never ticks on a client, so it neither drains nor flickers. Only avatars in sight are puppets, so the new field
    shows nothing the player could not already see.
  - **Ambience.** `Ambience` (drone, eerie one-shots, flickering emergency lights, ducking on the local shots) on the
    local avatar and the client's lights, after `Ambience.load_settings()`. On the server's `BLACKOUT` event (#457) the
    client hides its emergency lights and drops the drone (`Ambience.blackout`), and shows them again on the event's
    end; a late joiner or a reattach starts dark when a blackout is running. The surge's screech arrives as a map-wide
    cue and the supply-drop beacon's light and sound are built from the server's `BEACON` event (#494). **Not built:**
    `LairLights` and `StalkerDread` (a client has no captain or stalker node).
  - **Minimap.** `Minimap.setup(level, local avatar, fog, null)` in the net HUD layer. With no client `Raid`, an extract
    shows open when it is not conditional, except the breached zone, which shows shut (`Minimap.set_breached`); the
    client cannot know the power switch's state or which other zones are open. The power switch shows off.
  - **Extract zones.** The client builds the level's zones from the seed for the hull breach only (#327). It draws just
    a breached, non-hidden zone (BREACHED); the others are not drawn, because the client cannot know power, payment,
    seal or reveal state.
  - **Combat feedback** from what the client legitimately has. A locally predicted shot shakes the camera and ejects a
    casing (`NetClient._predict_shot` emits the avatar's `shot_fired`; nothing else listens on a predicted avatar). The
    `DAMAGE` event (to the victim only: amount and direction, no attacker) emits the local avatar's `damaged`, which
    `CombatFeedback.watch_player` turns into the hurt vignette and shake. A hit marker shows when one of this client's own
    bullets (a cosmetic whose spawn named this peer in the avatar namespace) ends with `BULLET_HIT` within a few pixels
    of a visible puppet's hitbox or a visible live mob puppet's sample points (`NetClient._struck_body`: the event
    carries no point, and `BULLET_HIT` also fires on walls, which are not marked). **No damage numbers and no kill
    marker:** the server sends the shooter no amount and no kill. `NetRaidHud` ticks `CombatFeedback` and draws the
    vignette with `hud.gd`'s static `draw_vignette`; the hit markers are part of the crosshair below.
    It also holds the low-health cue (`LowHealth`, #776), fed by the avatar's mirrored HP and ended by its result.
  - **Crosshair** (#815). `NetRaidHud` draws the offline crosshair (`hud.gd`'s static `draw_crosshair` and
    `crosshair_shown`: hit markers, pad aim point, rings, throw charge) on its own canvas layer, above the loot panel and
    below the result screen and the pause menu, and takes the mouse when it is built. The server sends no med, armor or
    attachment swap progress, only that one is running, so those three rings do not fill on a client; reload's does.
  - **Pause menu.** `PauseMenu` in a networked mode (`PauseMenu.net`): the status says the raid continues, `can_true_pause`
    is false (no freeze), the controls page drops the "Restart (result)" row, and Esc does nothing while the result
    screen (`NetRaid.summary`) is up. Offline is unchanged.
  - **Tests.** `tests/test_net_presentation.gd`; the protocol-12 hello refusal is checked there too.
- **N11 Events (#36 plan, built in #264).** One-shot server-to-client messages go in one `authority` reliable RPC,
  `NetRaid._net_event(Variant)`, through `_send`. Each is an Array `[kind, server tick, ...]` (`NetEvent`):
  - `BULLET_SPAWN` (bullet id, shooter peer id, shooter's input `seq`, origin, velocity), to the peers that see the
    shooter (N6);
  - `BULLET_ENTER` (bullet id, position, velocity; no shooter id or `seq`), to a peer that cannot see the shooter, once,
    when the bullet enters its sight (N6, #265);
  - `BULLET_HIT` and `BULLET_DESPAWN` (bullet id), to the peers that still know the bullet; a `BULLET_DESPAWN` also
    goes to a peer when the bullet leaves its sight (N6, #265);
  - `DAMAGE` (amount after armor, direction), to the victim only: no attacker or source id (N7a);
  - `DEATH`, to the victim; it is sent before the lethal hit's `DAMAGE` (#814), so that hit sounds as the death alone;
  - `GONE` (entity id), once, when an avatar the peer was told about leaves its sight (sight lost, KIA, an extract, or
    its peer removed; #265, #268);
  - `SOUND` (cue, position; no entity id), an unseen gunshot within 900 px (N7, #265).
  - Protocol 7 (#266, see "Server mobs"): a mob's shot is `BULLET_SPAWN` with the mob id, `seq` 0, then `NS_MOB` and
    the projectile kind (and, for acid, the spit gravity); a mob's or a mob body's `GONE` adds its namespace (`NS_MOB`,
    `NS_BODY`; an avatar's keeps the 3-field form); an acid `BULLET_ENTER` adds `PROJ_ACID` and the spit gravity; an
    unseen acid lob is an `ACID` cue (positional, as `GUNSHOT`); and a map-wide `SOUND` (cue only, no position or
    id) carries the captain's `BOSS_ROAR` or the surge's `SCREECH` (#494).
  - Protocol 10 (#267 D3): a grenade's `BULLET_SPAWN` is 10 fields (`NS_AVATAR`, `PROJ_GRENADE`, its gravity) and its
    `BULLET_ENTER` 7 (`PROJ_GRENADE`, gravity); `EXPLOSION` (grenade id, position) to the peers in sight of a blast;
    `SOUND` with the positional `BLAST` cue to the rest within 900 px; `REFUSED` (reason, door uid) to the actor alone.
  - `BLACKOUT [kind, tick, on: bool]` (#457, protocol 18): the blackout starts (`true`) or ends (`false`), one event per
    edge, to every live peer in the raid (not KIA or extracted). A peer that joins or reattaches while a blackout runs
    is sent one `true` after its `raid_info`. The client keeps it as `NetClient.blackout` (with `blackout_changed`).
  - `BEACON [kind, tick, at: Vector2, sound: bool]` (#494, protocol 19): the supply drop's crate position, sent to every
    live peer in the raid (not KIA or extracted) when the crate spawns, with `sound` true. A peer that joins or
    reattaches after the drop is sent it after its `raid_info` with `sound` false. The client keeps it as
    `NetClient.beacon_at` (with `beacon_received`), builds offline's light there and keeps it for the raid.
  - The client type- and shape-checks every event and disconnects on a malformed one (`NET: malformed event`), like a
    malformed snapshot; it keeps the last 600 in `NetClient.events` (test record). Container contents and the own
    state joined in #267 (`CONTENTS`, `OWN`: "Server loot"); raid results joined in #268 (`RESULT` and `RAID_STATE`:
    "Raid rules and results"); raid event lines joined in #493 (`ANNOUNCE`: "Raid events (D3)"). **Ordering rule**
    (built in #265): the client keeps, per entity, the server tick of the last `GONE` (`NetClient.gone_tick`); a
    snapshot at or below it has that entity's entry ignored (it was built before the entity left sight), a later one
    re-adds it. On a `GONE` the client drops the live puppet and the entity's stored entries up to that tick at once
    (its node fades out, #516: N7 "Gone fade"). Events for one entity apply in tick order; a cosmetic bullet is
    fast-forwarded by the ticks it arrived late. Debug builds also keep every applied snapshot
    (`NetClient.snapshot_log`) and every played sound (`sound_log`: cues and seen remote shots, and from #266 each
    map-wide cue with a null position), and a test hook (`hold_snapshots`) holds snapshots back to deliver them late
    (S3.3).
  - As built (#264 D2, client half; `NetClient`, `CosmeticBullet`): bullets a client draws are `CosmeticBullet` nodes
    (no physics, no collision, no damage, never a `Projectile`); the server's events place and end them.
    - Own shot: when the frame fires and the local gun can (fire-rate timer, magazine, not reloading or switching) the
      client draws a bullet at once with plain `randf` spread, tagged with the frame's `seq`. The predicted avatar
      carries the kit's pistol so the prediction matches the server's gun.
    - Snap: a spawn event with shooter == my peer id and that `seq` moves the matching bullet to the event's origin and
      velocity, fast-forwarded by the ticks it came late (estimated server tick minus the event tick, 0..30), then
      tracks it by the server's bullet id. A predicted bullet never confirmed is removed after 0.5 s.
    - Remote shots: a spawn event from another shooter (or an own shot with no prediction) spawns a bullet at the
      event's origin and velocity, fast-forwarded the same way; another shooter's shot also plays `shot` at the origin
      with `Sfx.play_at`, as a sound cue does (#265).
    - Removal: `BULLET_HIT` / `BULLET_DESPAWN` removes the bullet with that id; a 1 s life is the fallback.
    - Debug record: `NetClient.cosmetic_log` (debug builds only, last 200): spawn tick, id, `seq`, origin, direction,
      snapped, fast-forward, removed and why, and `entered` (placed by a `BULLET_ENTER`).
    - HP/ammo readout: each snapshot's own combat state (HP, ammo, reloading, reload progress, slot) overwrites the
      local avatar, so the server wins over any prediction. A client with a display (`NetRaid.build_hud`) shows the
      `HealthBar`, `WeaponBar` and `BatteryGauge` (#326) bound to it on a CanvasLayer; the server and a headless client
      build none. Minimap, combat feedback and darkness are S7.
- **N12 Spread.** Offline keeps `randf_range(-spread, spread)` exactly. A server avatar's `spread_provider` is
  `NetServer._spread_offset`: the roll is the first 4 bytes of SHA-256 (`HashingContext`) of the raid seed, a per-raid
  salt, the peer id and the frame's input `seq`, mapped to `-spread..spread`. The salt is 16 bytes from
  `Crypto.generate_random_bytes`, drawn when the server starts; it is never sent, printed, logged or put in any
  payload, so a client cannot pre-cancel the spread with a forged aim. A repeated (held) frame keeps its `seq`, so two
  shots on one repeated frame share a roll. The shooter's client draws its own shot with plain random spread (the
  server's air, crouch and worn-gun rules) and snaps it to the spawn event for its (shooter, `seq`) (client half, N11).
  Across a reconnect (#363) the client's `seq` restarts at 1 under the same entity id, so the roll uses
  `Peer.roll_base + seq` (`roll_base` grows by the old session's highest received `seq` at each reattach): no (peer id,
  roll seq) pair repeats, and a client cannot replay the first session's rolls. The `BULLET_SPAWN` `seq`, the snapshot
  `ack` and the input `seq` stay the client's own.
- **N15 Server kit, now the fallback (#264; amended by the owner in #267).** The kit is a pistol, one `ammo` stack of 3
  pistol magazines (36 rounds), one bandage and an empty pouch. Perks and level are the defaults. The plan's per-avatar
  balance of 250 credits is gone (#268, a recorded deviation): the smuggler is paid from the server profile's credits
  ("Raid rules and results"). Since #268 the kit is a **loaner** (the owner's rule on #268, below).
- **Arming from the real loadout (#267, owner decision 2026-11-17).** `NetServer.arm_avatar(avatar, profile)` arms each
  SERVER avatar before it enters the tree from the server profile the login opened, the way `Main` arms the offline
  player from `Profile.current` but never from it: the avatar's bag is the profile's loadout itself (so it is
  `Peer.raid_inventory`, and loot taken mid-raid lands in it), its worn armor the profile's `armor`, its pouch
  (`Peer.pouch`, the session's pouch) the profile's `pouch`, its flashlight battery the profile's saved charge, and its
  guns the ones carried (`Main.carried_guns`, without the debug all-guns fallback); a gun taken or dropped mid-raid is
  equipped or gone at once (the bag's `changed` re-syncs them, #47). `Player._ready`'s default SMG never applies to a
  SERVER avatar, so one that carries no gun is unarmed. **Fallback:** an empty loadout gets the kit's three stacks
  placed in it (the owner's choice over unarmed); a non-empty loadout is used as is. A test avatar with no profile
  carries the kit in a bag of its own. The server never reads `Profile.current`, and nothing a client sends arms it.
  The kit goes into the loadout, so a death loses it like anything carried; an extract does not bank it (the loaner
  rule, #268). *Notes from the #267 review, settled in #268:* the avatar's bag, armor and pouch are the profile's own
  objects (aliases, not copies). A disconnect no longer applies anything at once (the avatar stays in the raid), and a
  result is applied only when the run ends: a KIA's body is built first by moving the stacks into the body's own
  inventory, so `apply_death` clearing the loadout in place empties nothing the body holds. Since #326 the server drains
  the flashlight battery (fitted in a dark raid, never with the debug free spare), swaps a spare in by itself when it is empty (#347), and
  saves the avatar's charge into the profile when its result is applied, as `Main` does offline.
- **Death (KIA, #264).** At 0 HP a server avatar is killed in action: out of play (never stepped again, in nobody's
  snapshot, not damageable, no collision), the peer stays connected (it keeps getting its own snapshots at 0 HP) and
  does not respawn. Its bag and worn armor stay where it fell as a `LootContainer` player body (`NetServer.Peer.body`);
  a stack on its hand goes back to the bag (or pouch) first (#267). A mid-raid disconnect does the same before its MIA
  (#267 R1: `NetRaid._on_peer_disconnected` releases the hand first, so a held stack, a pouch item included, is never
  destroyed with the session). Since #268 its run ends KIA and the result is applied at the server's next tick
  ("Raid rules and results"); the body is the server's (`RaidRun.drops_body` is false on the server).
  - A KIA viewer is relevant to itself only (#265): it keeps getting its own snapshots but no other avatar, bullet
    spawn, entry or sound cue, so a dead player cannot ghost for a live one; each avatar it knew gets it a `GONE` at its
    next snapshot, and each bullet it knew a `BULLET_DESPAWN`.
- **Q14 PvPvE.** Players can shoot each other (server bullets hit `Layers.PLAYER`). Friendly fire is on for everyone
  until parties exist.
- **Q18 Body loot.** A dead player's body holds everything it carried and wore except the secure pouch, which stays
  with the player. Networked (#267): that is the real loadout it was armed from (the kit only for an empty one) and its
  worn armor, minus the pouch; another player opens and loots it like any container (see "Server loot").
- **Server loot (#267 D1, #36 S5; protocol 8).** *Containers as entities:* the server spawns the level's crates and
  vault crates exactly as offline (`Looting.spawn_crates` / `spawn_vault_crates`, the level's loot seed and indices;
  doors come with D2). *Loot seed (#267 R1):* the server rolls `Level.loot_seed` per raid from a crypto RNG
  (`Crypto.generate_random_bytes`, 4 bytes, as many as offline's `randi()`) before it spawns crates and mobs, so every
  raid's crate and mob-body loot differs; the layout seed is public (`raid_info`), and a predictable loot seed would let
  a client derive every container's contents. It is never sent, printed or logged. Tests pin it through the debug-only
  `NetRaid.test_loot_seed` (the harness pins 0 unless a test asks for the roll). Every lootable thing in the raid, a
  crate or vault crate, a mob's body, a player's body and a pile (a DROP), is an entity in the container namespace
  (`NetEvent.NS_CONTAINER`), named by its `LootContainer.uid`, the id a `RaidIntents` OPEN names it by. A mob's body
  keeps its S4 body entry (`NS_BODY`, its drawn corpse) and is looted through its container entry.
  `NetServer.container_relevant(viewer, c)` is the sight rule on the container's fog points; while it holds, the
  viewer's snapshot lists the container at index 7 as `NetLoot.container_entry` `[uid, kind (LootContainer.Kind),
  position, stack count]` (its visible state: has loot, and how much); when it stops, the viewer gets a `GONE` in
  `NS_CONTAINER`. Nothing about who has it open is sent (that would place a hidden looter). Accepted (#267 review F6a):
  a viewer who sees a crate sees its count change while someone it cannot see loots it, so it learns the crate is being
  looted; the crate is in its sight, and the count is the crate's visible state. Accepted (F6b): a dropped pile appears
  at its dropper's feet, which is where a hidden dropper stood; that is inherent to a pile in sight.
  Container entries are cut with the mob and body entries under R4. *Contents to the opener only:* when a peer's OPEN
  succeeds, that peer, and only that peer, gets `CONTENTS [tick, uid, true, grid]` (every stack with its uid, item,
  count and cell), again whenever the contents change while it stays open and in reach, and `CONTENTS [tick, uid,
  false]` once a CLOSE or leaving reach ends them (N7a's contents clause). *Own-state mirror:* each peer gets `OWN
  [tick, bag open, open container uid, bag, pouch, worn armor, hand, worn perks, busy bits]` whenever it changes (sent
  at the end of the tick, only when it differs from the last one; a med or armor swap starting or ending counts): the
  authoritative mirror its UI shows. Never another avatar's. The worn perks (one string per worn piece, "" for none)
  and the busy bits (`NetLoot.BUSY_MED`, `BUSY_EQUIP`) came with #267 R1, for prediction ("Quick-use intents"). Both
  are sent through `_send` (kinds `contents` and `own`) by the N11 event RPC. *Client (the panel is D3: "Client loot
  UI"):* `NetClient` keeps `containers` (the entries in sight, the N11 ordering rule per namespace), the own mirror
  (`bag`, `pouch`, `armor_pieces`, `hand`, `bag_open`, `open_container`) and the open `contents`, as `Inventory` /
  `ItemStack` objects carrying the server's uids, so an intent can name them; its avatar's guns follow the mirrored bag.
  A payload that is malformed, or well shaped but not mirrorable (an unknown item, two stacks on a cell, one uid twice),
  disconnects. `NetLoot` (`scripts/net/net_loot.gd`) holds the shapes, the checks and the mirror builders. *Tests:*
  `tests/test_net_loot.gd` (S5.1-S5.4, S5.6 for containers, bodies, piles and bags, and the fallback);
  `tests/net_harness.gd`'s `leaks()` checks the container namespace (an entry, a `GONE`, `CONTENTS`, an `OWN` naming
  it open) with `container_truth`, and `loot_uids` reads the stack uids of loot payloads. The harness gives A and B
  in-memory server profiles (an empty loadout, so the kit, unless a test names a loadout fixture) and keeps any other
  branch's profile in its own emptied directory.
- **Server doors (#267 D2, #36 S5; protocol 9).** *Spawn:* the server and every client build the level's vault door and
  doors exactly as single player's Main places them (`VaultDoor.spawn`, then `Door.spawn_all`: same seed-built level,
  same places, all closed; `NetRaid.doors`). *Server-owned state:* the server's doors are simulated as offline. A door
  changes only through a player's `RaidIntents` DOOR intent (D1's channel and queue: reach from the avatar's server
  position, the vault door open only with the card checked by the simulation; out of reach, an unknown id or closing
  the vault door is rejected and counted) or the simulation (a mob opening it, a brute breaking it). A closed door
  collides for every server avatar and mob and blocks sight (N7 "Doors"). *Doors as entities:* each door is an entity
  in the door namespace (`NetEvent.NS_DOOR`), named by its `Door.uid`, the id a DOOR intent names.
  `NetServer.door_relevant(viewer, d)` is the sight rule on the door's centre and a point 2 px outside each face at
  mid-height (`NetDoors.sight_points`: a closed door's own body blocks a ray to its centre, so it is seen by its face,
  from either side); while it holds, the viewer's snapshot lists the door at index 8 as `NetDoors.entry`
  `[uid, state, position]`, the state one of `CLOSED`, `CLOSING` (still open, sliding shut), `OPENING` (still closed,
  sliding open), `OPEN`, `BROKEN`; when it stops, the viewer gets a `GONE` in `NS_DOOR`. The state of a door out of a
  viewer's sight is never sent (N7a's state clause). The position is sent although every client holds the level: the
  server's uid is a process counter the client cannot derive, so the client finds its own node by the door's place
  (`NetRaid.local_door_at`). Door entries are cut with the mob, body and container entries under R4. *Client
  prediction:* each door entry drives the client's own node for that door (`NetDoors.apply` →
  `Door.apply_net_state`; `Door.net_driven`: its slide only animates the panel, the collision is the server's state),
  so the predicted avatar, and every replay, collides against the last state the client saw. A door out of sight keeps
  that state. When it is wrong (the door changed while the client could not see it), the server's movement result
  corrects the avatar through the normal N4 reconciliation; nothing door-specific is added. A client door plays no
  sound and alerts nothing (the server's simulation did). Offline doors are unchanged (`net_driven` is false there).
  *Tests:* `tests/test_net_doors.gd` (S5.5: A's close blocks B's server movement and both clients' sight, server
  `point_in_sight` and each client fog; B, out of sight when it closed, walks into it with its snapshots held back
  (the S3.3 hook) so its client predicts open and walks through, and reconciliation corrects it to the server's
  position; S5.6 for doors; forged DOOR intents); `leaks()` checks the door namespace (an entry, a `GONE`), with no
  position clause for a door (its place is the shared level's).
- **Client loot UI (#267 D3, #36 S5; protocol 10).** The loot panel and the bag on a networked client are views of the
  server's state. A client with a display (or a test: `NetRaid.build_loot_ui()`, idempotent, never on the server) builds
  the real `LootPanel` over a `Looting` session in networked mode (`Looting.net_send` = `NetRaid.send_raid_intent`),
  the way `Main` builds them offline. Every gesture (E on a container or door, Tab, a shift-click quick-move, a drop, a
  wear, a cell click, a drag, a release, closing) builds the same `RaidIntents` intent `Looting` builds offline (one
  code path, `Looting._intent`) and sends it; nothing is applied locally (the session's own `intents_applied` stays 0).
  The session's state is only the server's: `NetClient` hands it the mirrors on every `OWN` (`Looting.apply_net_view`:
  bag open, the open container, the bag, pouch and hand), so the panel opens, closes, and shows a stack moved, held or
  placed only when the server's next mirror arrives; the opening and closing play and signal as an applied intent does
  offline. The client draws each container in sight as a view node (`NetClient.container_views`: a `LootContainer`
  outside `LootContainer.GROUP`, so nothing finds or simulates it as a real one, carrying the server's uid, placed by
  its entry; the open one carries the `CONTENTS` mirror and stays until the server closes it). The E key's nearest
  container is among those views and its nearest door among the client's mapped door nodes (`NetClient.door_uids`: a
  door is named by the server's uid). E with the bag open sends the bag's close and then the open, which the server
  applies in that order. The session's tick changes nothing (the server's closes a container out of reach). Every `OWN`
  or `CONTENTS` replaces the mirror objects, so the panel remembers a click's or drag's cells by grid name (`bag`,
  `pouch`, `container`) and resolves them to the session's grids when it sends (#267 R1): a drag across a mirror update
  keeps its cells. Offline `Looting` is unchanged: with `net_send` unset it applies its intents through
  `RaidIntents.apply` as before.
- **Quick-use intents (#267 D3).** Two `RaidIntents` actions beside the loot ones (`BATTERY` was removed in #347), ids only plus one control: `MED {item}` (a med stack's uid in the bag; 0 = the Heal key's
  Auto, the server's `Player.best_med`) and `THROW {item, speed: float}` (a throwable's uid; the speed is the offline
  cursor-distance control, clamped to `Grenade.MIN_SPEED..MAX_SPEED`, the one non-id field: a recorded deviation from
  "ids only", since a dedicated server has no cursor). They are validated like the others (well-formed, ownership: the
  stack is the actor's and in its bag once; state, what `Player` re-checks offline: alive, not already healing or
  equipping, not reloading, below full HP for a med, not looting for a throw; a stack that is not a med or not a
  throwable is `not_usable`) and applied through the avatar's own `Player.start_med` / `throw_grenade`, exactly as
  offline. The med is timed on the server and cancelled by the server's frame (fire held, a jump or up press) or a hit,
  as offline; its heal and the item's use reach the client through the combat own-state and `OWN`. A client with a
  display reads the quick keys each tick (`QuickSlots.tick` over the mirrored bag: taps and the wheel) and sends
  `NetClient.use_quick(cat)`. Offline, `Player`'s own med and grenade paths are unchanged (the quick keys still call
  `start_med` / `throw_grenade`). *Prediction (#267 R1):* the predicted avatar carries the mirrored bag and wears the
  mirrored armor with its perks (so its weight, a spring perk's jump and a worn gun's spread are the server avatar's),
  and takes `OWN`'s busy bits as `med_using` / `equipping`, so it walks at `Player.MED_SPEED_MULT` while the server's
  med or armor swap runs; it never steps the use itself. The client learns a use's start and its end one round trip
  late, so each may cost a reconciliation correction (and one more when the `OWN` and the snapshot showing the change
  arrive out of order): `tests/test_net_loot.gd` allows at most 4 over one walked bandage and none for a jump in spring
  boots.
- **Server grenades (#267 D3, N6).** A thrown grenade is a server projectile: `Player.grenade_thrown` names it
  (`NetServer._on_grenade`, kind `PROJ_GRENADE`, announced after the step's avatar loop at one sight time, F6). Its
  spawn `[BULLET_SPAWN, tick, id, thrower, 0, origin, velocity, NS_AVATAR, PROJ_GRENADE, gravity]` goes to the peers
  that see the thrower (a throw is silent: no cue to the rest); any other peer gets `BULLET_ENTER [..., PROJ_GRENADE,
  gravity]` (no thrower id) where it enters its sight, never within the thrower's hitbox grown by `MUZZLE_MARGIN` (F1),
  and a despawn where it leaves. Its blast (`Grenade.detonated`, before the damage) goes as `EXPLOSION [tick, id,
  position]` only to the live peers in sight of it (F1 again: a blast inside the hitbox of a thrower the peer cannot see
  is not placed), and as a positional `BLAST` cue to the others within `Sfx.MAX_DISTANCE` (a peer that knew the grenade
  gets its despawn first). The damage is the offline blast's, on the server, and reaches each victim as a `DAMAGE`
  (amount and direction only); a kill by it, a mob's included, is the thrower's (#267 R1: `Mob.killer()` names only a
  player, so `NetServer._on_mob_died` passes a grenade source on and `register_kill` resolves its thrower). The client
  draws a `CosmeticGrenade` (the grenade's own arc, `Grenade.advance`, bounces included, in its own world: no fuse, no
  damage, no alert), removes it on the `EXPLOSION` or a despawn, and plays the blast's effects (`Grenade.effects`:
  sound, burst, ping, shake). Accepted (#267 review F6c): an explosion shows where it went off, also to a viewer who
  never saw the grenade; a blast in sight is the blast's visible state.
- **Door feedback (#267 D3).** A client plays a door's sound when a door it saw in the last snapshot changes state
  (opening, closing, broken), as the server's simulation played it offline (`NetClient.door_sound_log`, debug). The
  locked vault door's refusal goes to the actor alone: a DOOR intent that the vault door refused (still locked: no card)
  gets that peer, and nobody else, `REFUSED [tick, REFUSED_LOCKED, door uid]`, and its client shows the door's LOCKED
  message (`VaultDoor.show_locked`). *Tests:* `tests/test_net_loot_ui.gd` (S5.1 through A's panel; the panel applies
  nothing itself; meds healing over the use time and cancelled by a hit and by B's own jump frame; forged MED and THROW
  intents; a hidden thrower's grenade damaging B and C, reaching them with no thrower id and the leak checker clean;
  a mob killed by A's grenade crediting A's run; a drag across a mirror update; the vault door's refusal to its actor
  only; a door's sound on both clients in sight).
- The server caps a raid at 8 players (`NetRaid.MAX_PEERS`). That is a technical limit, not a party-size rule. It is
  checked at the hello (`full`, before a held avatar is given back or a profile is opened), not by ENet (#836).
- **Server mobs (#266, #36 S4 D1; protocol 7).** The regular kinds as built: gunner, crawler, swarm, scavenger, spitter,
  brute, vent moth; the captain, the stalker and the raid event's surge from D3; a client draws mobs from D2.
  - **Shared spawn.** `MobSpawner` (`scripts/mob/mob_spawner.gd`) holds the roster code `Main` used to inline:
    `spawn_regular`, `spawn_captain`, `spawn_stalker`, `spawn_surge`. `Main` calls it unchanged (single player is the
    same roster, order, loot seeds and candidates). The server (`NetRaid._spawn_mobs`) calls `spawn_regular` with the
    level it built from the raid seed, under a `Mobs` node, so it spawns exactly the single-player roster.
  - **Candidates.** Every mob's candidates are every live avatar (#263 `add_target`): a mob spawned before anyone
    joined gets each avatar when its peer joins (`NetServer.add_peer`), and a mob added later gets every live avatar
    (`NetServer.add_mob`, via the `Mobs` node's `child_entered_tree`).
  - **Ids and namespaces.** A mob gets a small per-raid id (1, 2, ... in spawn order; `NetMobs`); a mob that dies
    leaving a body gives that body the next body id (1, 2, ... in order of death). Ids live in their own namespaces
    (`NetEvent.NS_MOB`, `NS_BODY`), never mixed with an avatar's ENet peer id (`NS_AVATAR`).
  - **Entries.** Mob entry `[id, bits, position]`, `bits` = kind (4 bits) | `Mob.State` (3) | facing left (1) | HP byte
    `ceil(hp / max_hp x 255)`, 1-255 for a live mob (8): 36 bytes encoded, for the R4 budget. Body entry `[id, kind,
    position]`: the drawn corpse only; its loot is looted through its container entry (`NS_CONTAINER`, #267: "Server
    loot"). A dead mob's entry ends (a `GONE` in the mob namespace at the next
    snapshot) and its body entry begins in that same snapshot; a vent moth leaves no body.
  - **Ids are monotonic.** Mob ids and body ids only ever count up in a raid, so a client can count the spawns and the
    deaths it is told about (the highest id it has seen). That is accepted: the layout seed, which every client gets in
    `raid_info` (#154, before S4), already gives away the whole starting roster, and the ids say no more than that
    plus how many joined or died, never where.
  - **Sight.** A mob reaches a viewer only through `NetServer.mob_relevant`: one of its fog sample points in sight
    (`point_in_sight`, the N7 rule, one ray per point); a body through `body_relevant` on three points just above where
    it lies. Each viewer gets a namespaced `GONE` when one leaves its sight; a KIA viewer sees none (F7 from #265: a
    dead player cannot ghost for a live one). Each mob class holds its own points (`fog_points_at`, a static on `Mob`
    and on each kind that overrides it), so a client's `MobPuppet` is tested by its fog at the same points
    (`NetMobs.sample_points`).
  - **Events (protocol 7).** Avatar shapes are unchanged. A mob's bullet is `BULLET_SPAWN [.., mob id, 0, origin,
    velocity, NS_MOB, PROJ_BULLET]` and its acid `[.., NS_MOB, PROJ_ACID, gravity]`: the shooter's spit gravity
    (`AcidSpit.gravity`, a float, 0 to 10000) rides along so the client's arc follows the server's. A mob's or body's
    `GONE` is `[GONE, tick, id, namespace]`; a `BULLET_ENTER` adds the projectile kind and the gravity only for acid
    (`[.., PROJ_ACID, gravity]`), so a plain bullet entering view never says whether a mob or a player fired it. Cues:
    `GUNSHOT` and `ACID` (positional, `[SOUND, tick, cue, position]`), and from D3 `BOSS_ROAR` and
    #494's `SCREECH` (map-wide only, `[SOUND, tick, cue]`); a cue in the other form is malformed.
  - **Mob projectiles** (a gunner's or scavenger's bullet, a spitter's or the captain's acid) are server `Projectile`s
    hitting world and `PLAYER`, as offline, and go through the S3 rules: the spawn (naming the mob) only to viewers
    that see the mob, otherwise a `BULLET_ENTER` where it enters view and never within the mob's hitbox + 2 px (F1
    from #265: a hidden shooter's muzzle is never placed; judged from the mob's recorded positions this tick and last),
    leave-despawn, ends only to the viewers that see them, and a `SOUND` cue for an unseen shot within 900 px. A mob
    shoots in its own `_physics_process`, after the server's step in the frame, so its shot is announced in the next
    step, once `NetMobs.record` has the mob where it stood when it fired, and stamped with that tick: the spawn, the
    mob's recorded position and its snapshot entry agree (N1 in the #266 review). A mob that died between its shot and
    that step still counts as seen where it fell.
  - **Kill credit.** `Mob.take_damage` keeps the last damage source; `Mob.killer()` is it when it is a player. A death
    calls the raid group's `register_kill(xp, mob, killer)` (single player: the one run, as before), and on the server
    `NetServer.register_kill` credits the killer's W3 `RaidRun` (`NetServer.Peer.run`); a grenade's kill is its
    thrower's (#267 D3, R1); a kill naming no avatar is nobody's. Since #268 the server runs a `Raid`, but it never
    joins the `raid` group, so the group call still reaches nobody there and `NetServer` stays the one credit path (and
    credits PvP kills too: "Raid rules and results").
  - **Noticing** uses the server avatar's `flashlight_on` (toggled by the input frame's flashlight bit) and its aim:
    the #61 rule, unchanged.
  - **Client (D1).** Accepts and type-checks the mob and body entries and the new events (a malformed one disconnects),
    keeps the newest snapshot's `NetClient.mobs` and `bodies`, and applies the N11 ordering rule per namespace
    (`NetClient.ns_gone_tick`).
  - **Client mob puppets (D2).** Each mob entry is drawn by a `MobPuppet` (`scripts/net/mob_puppet.gd`): a plain
    `Node2D` with the kind's offline placeholder art, facing, anim state and HP bar from the entry, and a white flash
    when its HP drops. It has no collision, physics, AI or `Mob` script, is never damageable and registers no kills.
    Mob puppets are interpolated like avatar puppets (N5: 100 ms behind, no extrapolation) and removed on their
    namespaced `GONE` (faded out since #516, unless it was a death: N7 "Gone fade") or once the render time passes the
    last snapshot that listed them. Each body entry is a static dead-look `MobPuppet` (its loot is its container
    entry's: "Client loot UI") removed with its entry or faded out on its `GONE`. A mob's `BULLET_SPAWN` or
    `BULLET_ENTER` draws a `CosmeticBullet` (`acid` for `PROJ_ACID`, lobbed under the gravity its event carries), never
    the own predicted shot; its sound plays at the origin by cue. Puppets and mob cosmetics register with the client
    fog. Protocol stays 7. The captain and the stalker draw with their offline looks (D3): the captain's growths follow
    the phase its HP fraction gives, without the wind-up flash; the stalker has its pale eyes and no health bar. A vent
    crawler is a crawler. Only a body entry draws a corpse: a swarm crawler past the pack's first `SWARM_LOOT_BODIES`
    and a vent moth leave no body, so a client's puppet of one fades out on its `GONE` (#516; offline they leave a
    corpse look for a moment; that presentation is S7).
  - **Captain (D3).** `NetRaid._spawn_mobs` spawns it after the regular kinds through `MobSpawner.spawn_captain`, as
    `Main` does: on a level with a lair, with its loot seed index, lair rect and vents. Its phase-2 vent crawlers are
    added under the `Mobs` node, so each gets the next mob id and every live avatar as a candidate (`add_mob`); they
    also inherit the captain's candidates (#263). Offline every captain sound is map-wide and positional (heard through
    fog). On the wire its roars, at each phase change and at its death, go out map-wide as `[SOUND, tick, BOSS_ROAR]`
    with no position and no id (`NetServer.map_wide_cue`, to every live peer; a KIA peer hears none), so they never
    give away where an unseen captain is. Its acid lob is a mob projectile (D1's rules), so a viewer that cannot see the
    captain gets a positional `ACID` cue within 900 px of the lob, as for any unseen shot: N7a's exemption for sound
    cues (a position, never an id). Its steps, growls and vent hiss are not sent. The lair lights (phase 3) are
    presentation, S7.
  - **Stalker (D3).** Spawned through `MobSpawner.spawn_stalker` on the same raid-chance roll as offline (about 1 raid
    in 8 from the layout seed; forced by `Debug.force_stalker` in debug builds). In the vents (`is_venting()`: hidden,
    no body) it is relevant to nobody, wherever it stands, so no entry is sent and a viewer that knew it gets a `GONE`
    as it slips in. On the server it has no fog, so `player_sees` takes its no-fog branch: a clear ray within 400 px
    from any live candidate's eye, and every live avatar is a candidate. It takes no damage, so its HP byte always reads
    full, and it never leaves a body.
  - **Raid events (D3).** The server runs the raid's seeded event as offline (`RaidEvents.setup_server`: the same
    layout seed, table, chance and trigger time, the raid length from `Raid.duration_for`), ticked by `NetRaid` before
    each server step. The server's shared `Raid` (S6, #268) holds the zones the breach closes, and of the mob events
    only the infestation surge spawns crawlers (a mobless debug server's surge spawns nothing): its crawlers
    spawn through `MobSpawner.spawn_surge` under the `Mobs` node, at the spots offline picks around its player, here
    around the first live avatar in join order (`NetRaid.surge_origin`; the player spawn with none live), with the
    same loot seed indices, as server mobs with every live avatar as a candidate. The spots are out of sight of that
    first live avatar only, and by offline's rule (`RaidEvents.sight_blocked`: a tile-stepped line from its feet, not
    the N7 sight rule), falling back to the farthest spots even in sight on a sparse map; any other avatar may see a
    crawler appear (seed 4242, origin at the spawn: 2 of the 3 spots are in the spawn room). The hull breach and the
    supply drop act on the server (#327), mobs or not: the breach closes the zone `RaidEvents.breach_index` picks from
    tick 0 (the existing extract rule keeps it shut; a client builds the same level, derives the same index and shows
    it BREACHED, no wire data), and at the trigger time the drop's vault crate spawns at a far crate spot chosen by
    offline's rule (`RaidEvents.supply_spot`, around `surge_origin`) as an ordinary server container (#267:
    server-rolled contents, intents, N7a sight filtering). The surge's screech goes out at the surge trigger (3 s
    before the crawlers spawn) as the map-wide `SCREECH` cue, to every live peer, and a late joiner never gets it. The
    beacon goes to every live peer when the crate spawns as `BEACON [kind, tick, at, sound]`: the client builds
    offline's cyan light above the crate and plays `timer_warning` (#494). A peer that joins or reattaches after the
    drop is sent the beacon without the sound, and with no drop nothing is sent. The beacon stays for the raid, as
    offline's does; the crate is still an ordinary container. The blackout acts on the server (#457): `RaidEvents` runs
    it for `BLACKOUT_TIME` or until a `POWER` flip ends it early, and each edge goes to every live peer as `BLACKOUT
    [kind, tick, on]`. It changes only lights and ambience, so no loot, damage or extraction rule reads it. A peer that
    joins or reattaches mid-blackout is sent one `true` after its `raid_info`, so it starts dark.
    The event's announcement is sent (#493, protocol 17) as `ANNOUNCE [kind, tick, line id]`, where the id is a fixed
    line (`RaidEvents.Line`: the four `EVENT: <name>` roll lines, the surge, the breach and the supply drop, plus
    `BLACKOUT` and `POWER_RESTORED` from #457; never free text). `RaidEvents.line_text` is the one table of texts, so
    the offline HUD and the client show the same words; the breach line is formatted with the client's own breached
    zone (derived from the seed, as above), so no name is sent. On a dedicated server the roll and the breach happen at
    start, before any peer joins, and a blackout may already be running when one does, so a peer's first entry into
    the raid is sent the raid's standing line: the breach line when its zone is sealed, the blackout line while a
    blackout is running, the supply line while the supply crate is in the raid (#507: an emptied crate still counts),
    else `EVENT: <name>` for a rolled event that has not fired yet. One rule for every event: once it is over (the
    surge has fired, the blackout has ended) the standing line is nothing, as it is on an eventless raid. A line that fires while
    peers are in the raid (the surge, the supply drop, the blackout trigger, POWER RESTORED) goes at once to every
    remote peer then in it that has not extracted or finished its run. Any other line that fired before a peer joined
    is not replayed, and a reattach (#363) is sent no announcement. The client keeps the line for
    `RaidEvents.ANNOUNCE_TIME`, counted in its own tick, a later line replacing it, and draws it top centre on the net
    HUD as offline does; it decides nothing.
  - **Snapshot budget (R4, the #36 plan).** One snapshot must fit one ENet packet: at most
    1200 bytes of `var_to_bytes` payload (`NetServer.SNAPSHOT_BUDGET`, under a 1400-byte path MTU less ENet and UDP/IP
    headers); never raised. `NetServer.snapshot_for` measures each snapshot it builds; over the budget it drops mob and
    body entries, farthest from the viewer's avatar first, until it fits (`_cut_to_budget`; avatars and the own state
    are never dropped). An entity dropped by the cut is simply not listed, so a viewer that knew it gets the same
    namespaced `GONE` as when it leaves sight, and it re-enters like a re-sighting once it fits (the N11 ordering rule
    takes it back from a later snapshot). Debug builds count the cut snapshots and dropped entries
    (`NetServer.snapshots_cut`, `snapshot_drops`) and the largest snapshot before any cut (`snapshot_uncut_max`).
    A mob a viewer sees but whose entry was cut can still have its shots reach that viewer as spawns naming it.
  - **Tick time and snapshot size (D4, S4.4, S4.5).** `tests/test_net_mobs.gd` ends with a report-only scenario run
    twice (`NetHarness.perf_start` / `perf_run`): the seed-4242 roster (28 mobs) and 8 test avatars with no network
    (`NetServer.add_peer(.., remote = false)`), 600 real engine physics frames with the mobs' own AI and physics
    running against the avatars, (1) spread over the map, each beside a roster mob, and (2) clustered: the 8 side by
    side in the spawn room, all in each other's sight, pulling the trigger as fast as the pistol fires (so every shot's
    spawn or entry decision and `_check_bullets` run for every viewer), next to a full swarm (`RoomLayout.SWARM_MAX`, 8
    new swarm crawlers) and 12 roster mobs moved in, 4 of them killed so their bodies lie there too: R4's worst case.
    Each prints `INFO: S4.4 [spread|clustered, holding fire] server tick (whole physics frame) p50 X ms, p95 Y ms, max Z
    ms over 600 ticks (..)`. The whole tick is timed from the start of the physics frame (where the events,
    `NetServer.step` and, on a snapshot tick, `snapshot_for` of all 8 viewers run) to the end of the last node's
    `_physics_process` (a probe node at the highest processing priority), so it includes every mob's AI, rays and
    `move_and_slide`; a second line reports the net server logic alone, labelled as such.
    `Performance.TIME_PHYSICS_PROCESS` is not usable per tick (the engine refreshes it about once a second, as the
    worst frame of that second, physics step included), so it is printed only as an upper-bound cross-check. It never
    fails on the numbers (machine load varies), only on the run not happening. The by-hand check is
    `godot --headless --path . -s tests/perf_net_server.gd` (not a `test_*.gd`, so `run_all.sh` skips it): the same
    two scenarios, exiting 1 when either one's whole-tick p95 is not under 16.6 ms. Its output is kept in
    `test-results/perf-net-server/`. Measured on the dev machine (5 runs): spread, whole tick p50 2.0-2.7 ms, p95
    5.4-8.5 ms, max 8.9-11.7 ms; clustered and holding fire, whole tick p50 2.9-3.6 ms, p95 8.6-9.7 ms, max 11.9-13.2
    ms (the net logic alone p95 5.8-6.6 ms). Snapshot size: every snapshot is measured over the whole run, as it leaves (`NetRaid._send` calls
    `NetServer.note_snapshot` in debug builds) or, for the perf avatars with no network, as `snapshot_for` builds it
    (`perf_run` calls `note_snapshot`): a size histogram, count and maximum per server (`snapshot_hist`,
    `snapshot_count`, `snapshot_max`). The worst case needs the cut: before it, the clustered snapshot reaches 1540
    bytes (the networked scenario that crowds 34 gunners beside A, 1776); with it, every snapshot of every run is
    within 1200 (max 1200, p95 1180 over about 4280 snapshots; 13924 entries dropped in the clustered run, 120 in the
    networked one, none in the spread run). The test prints `INFO: S4.5 snapshot bytes max M, p95 P (budget 1200) ..` with the drops and
    asserts max <= 1200 in every run and that a run that needed the cut used it. Delta compression is not used.
  - **Tests.** `tests/test_net_mobs.gd`. The in-process S2/S3 net tests start the harness with mobs off, and so do
    the login and profile tests (`tests/test_net_auth.gd`, `tests/test_net_profile.gd`): `NetRaid.spawn_mobs`, read
    only in debug builds (a release server always spawns its mobs). `tests/test_net_processes.gd` runs a real
    `--server` process, which spawns its mobs as any server does.
- **Raid rules and results (#268, #36 S6; protocol 11, 12 from D2).** The server runs single player's rules, not a fork of them.
  - **One shared raid.** `NetRaid.rules` is one W3 `Raid` (`Raid.setup_server`): one clock (`Raid.duration_for`, the
    captain's lair raising it as offline), the level's extract zones, its power switch and smuggler, the vault and the
    captain's ID, and the raid's seeded events, which `RaidEvents.setup_server` started and `NetRaid` ticks. Each avatar
    that joins gets one `RaidRun` (`Raid.add_run`, from `NetServer.add_peer`), whose `RaidStats` is that avatar's result.
    The server raid has no local run, reads no input, plays no sound and draws nothing; it is not in the `raid` group;
    the tree does not step it: `NetRaid` calls `Raid.step` after its server step, every tick. Its clock starts when
    the server starts. Single player is unchanged (`Raid._physics_process` is `step`; `try_interact` and
    `_pay_smuggler` are the same code over the local profile).
  - **Extraction.** By `RaidRun`'s own rule: 8 s standing in an open zone (a hit resets the count). The run ends
    EXTRACTED and the avatar leaves play: out of the tree (a mob drops a target that left), not damageable, no
    collision, no body; each viewer that knew it gets a normal `GONE` at its next snapshot (`Peer.extracted`, and
    `Peer.kia` for "out of play"). Its peer stays connected until the process ends, so its result reaches it; it gets
    no more snapshots and its raid intents are ignored.
  - **Power switch and smuggler: raid intents.** Two actions on N3a's raid-intent channel, ids only: `POWER` (no
    field: the level's one switch) and `PAY` (`zone`: the smuggler zone's 1-based index in the raid's zones, the level's
    extract order, which every client builds from the seed). They are queued and applied like every raid intent, and
    validated like `OPEN` and `DOOR` (`NetServer._apply_rule_intent`): the sender's own avatar, alive and its run open;
    reach from where it stands at that tick (overlapping the switch's area, standing in the zone: the offline interact
    key's reach); and a clear line from its shoulder eye on `LineOfSight.MASK` (to the switch's centre; to the zone's
    nearest point, which is the eye itself while it stands inside, so for `PAY` reach is the check that bites). A
    rejection changes nothing and is counted per peer by reason: `reach`, `blocked`, `unknown`, `dead`, `state` (the
    switch already on; a zone that is not a smuggler's, already open (a second payment), sealed or breached) and
    `funds` (new: too few credits). An accepted `POWER` flips the switch silently (`PowerSwitch.flip`) and the raid's
    own handler opens the conditional zones; an accepted `PAY` is `Raid.pay_smuggler`. A paid smuggler zone opens for
    every player in the raid, not only the payer (one shared `Raid`, one zone state: #268 F2, T8).
  - **Smuggler credits: the server profile's (a recorded deviation).** The plan said "the N15 credits", but N15 was
    "until #155", and the owner moved arming to the real server profile (#267). So `PAY` takes
    `ExtractZone.SMUGGLER_FEE` (250) from the payer's server `Profile.credits` and saves at once, exactly as offline's
    `_pay_smuggler` does with the local profile, then pushes the profile; `Peer.credits` is gone. Reversible if the
    owner prefers a per-raid 250.
  - **Crash guard (#268 F2, T5).** That save also writes the in-raid loadout. So, as offline (Main marks, Boot
    resolves), the server uses `Profile`'s own guard: at a join it resolves a raid an earlier server left unsettled
    (`resolve_abandoned_raid`: a death) and marks this one started (`mark_raid_started`, saved); every settled result
    clears the mark (`apply_extract` / `apply_death`). A server crash mid-raid therefore costs the loadout (a death) at
    the player's next join instead of banking the raid bag.
  - **Pouch saves (#806).** A death keeps the pouch, so the file's pouch must never hold a stack that has left the
    avatar's: it may since have been banked by another player's extract. At the end of each server tick, before any run
    is settled, the server saves a raider's profile if what a death would now keep in the pouch has changed (its stacks,
    plus one the hand took from it, minus loaner kit parked there). A crash therefore leaves the pouch as it was at its
    last change, not at the join: items put in it during the raid are kept, as at a death.
  - **Vault and the captain's ID.** As offline: the captain's ID is an item in the captain's body, looted with raid
    intents like any stack; a `DOOR` open of the vault door opens it only for an actor carrying the card in its bag or
    pouch (the check runs on the server, in `VaultDoor.interact`); otherwise its actor gets `REFUSED` (#267 D3).
  - **Results.** Each run ends exactly once: EXTRACTED (an extract), KIA (a server death, with S2's body rule) or MIA
    (the clock reached 0 while the run was unfinished and the peer connected; resolved one tick late, as offline, so a
    lethal hit on the last tick wins as KIA). `NetRaid._settle` handles each ended run at the next server tick, in this
    order:
    0. **The session closes (#268 F2, T3).** The hand's stack goes back (its grid, the bag or the pouch), the open
       container and the bag close, and queued raid intents are dropped. From the moment a run ends (any outcome, MIA
       included) or its result is applied, the peer's raid intents are ignored (`NetServer.receive_raid_intent`, and the
       queue skips them), so nothing can reach a loadout the death rule already wiped, nor be banked by a later profile
       move.
    1. **The loaner (owner rule on #268: lent kit units are taken back on an extract; everything else the player
       carries out, looted or its own, banks as normal).** The server records, per peer, how many units of each item it
       lent when it placed the kit into an empty loadout (`Peer.loaned`, counted per item, so splitting or merging
       stacks cannot dodge it; `Peer.loaner` keeps the kit stack uids only to strip those stacks first), and what the
       pouch held at the join (`Peer.pre_raid`: the player's own). Kit units used up in the raid are drawn off the loan
       first (`Player.items_used`: a reload's ammo, a finished med, a throw; #268 F2). On an extract the units still on
       loan are removed wherever they sit (the bag, the pouch, worn armor), kit-uid stacks first, never more than the
       units carried beyond what the pouch held before the raid: so looted units of the same item, and the player's own
       pouch stacks, bank. **On a KIA or MIA** (since #268 D2; an owner decision, 2026-11-17 on #268, extending the
       owner's first text, which said nothing special happens on a death or MIA) the server still removes pouch stacks
       that carry a kit uid (only those, same bound), before the profile is saved, which closes the "park the kit in the
       pouch, die, keep it" farm. The rest of the kit is in the body (or lost) like anything carried. The run's
       item lines are then what is banked (the bag), and its XP the run's kill XP plus `Profile.extract_xp` of that bag
       (50 plus 10% of its value).
    2. `NetRaid.resolve_raid(id, kind, xp)` applies it to the server profile and saves (`extract`: `apply_extract` and
       the XP; `death` / `mia`: `apply_death`, plus the run's kill XP), and pushes it; the levels gained and the level
       after go into the run's `RaidStats`.
    3. **`RaidResultSink`** (`scripts/net/raid_result_sink.gd`): `receive(player_id, stats)` gets each avatar's
       `RaidStats` exactly once (E5). `NetRaid.result_sink` defaults to `LogResultSink`, one line per result (outcome,
       extract, item lines and value, XP, kills; never a player id or a credential). Profile persistence stays in
       `resolve_raid` (#155); the sink is the seam a future result store implements.
    4. **The result event**, through `_send` to that peer only (N7a): `RESULT` `[kind, tick, outcome, exit name, exit
       kind, exit time left, item value, item lines as [line, value], XP, levels gained, level after, kills as
       [label, count], elapsed, killer, event line]` (`NetEvent.result`; a client rebuilds the `RaidStats` with
       `NetEvent.result_stats`, keeps it as `NetClient.result` and emits `result_received`). The killer is a mob kind,
       `"another player"` (`NetServer.PVP_KILLER`) for PvP, or `RaidStats.DISCONNECTED`; never a peer id, name or player
       id. No other peer ever learns another's result. The client type-checks it (15 fields, bounded text, no negative
       numbers) and disconnects on a malformed one.
  - **The client's side of the rules (#268 D2; protocol 12).** Display and proposals only; the server decides.
    - **Raid clock.** `raid_info` carries a seventh field, the server's remaining raid time (a float, so a late joiner
      starts at the server's clock), and the server sends each peer a `RAID_STATE` event `[kind, tick, time left,
      extract progress, extract time, zone name, zone kind]` (`NetEvent.raid_state`, `_send` kind `raid_state`, to its
      own peer only) with its snapshots: every snapshot while its avatar stands in an open zone (and once as it leaves),
      else once a second. The client keeps `NetClient.time_left` and counts it down between updates; at 0 it just reads
      0 until the server's MIA result arrives. `NetRaidHud` draws it with the offline HUD's own widgets
      (`hud.gd`'s static `draw_clock` / `draw_extract`), and hides it once the peer's result is in. The clock never ends a raid on a
      client. The clock starts at server start, not at the first join.
    - **Own extract progress.** The same event mirrors the avatar's own `RaidRun` progress and zone; the HUD shows the
      offline extract bar from it.
    - **Interact.** E with no container or door to take it (`Looting.net_rules`) sends `POWER` (no fields) near the
      power switch, or `PAY` with `zone` = the 1-based index into the level's extracts in the level's order (the order
      the server builds `Raid.zones` in; derived from the level on both sides, never a position) in a smuggler's zone
      (`NetClient.rule_intent`). The client cannot tell whether the switch is on or the zone open, so it proposes and
      the server validates (a repeat is a counted STATE rejection). A `POWER` flip also ends a running blackout on the
      server, which then sends `BLACKOUT` off (#457). The server sends no rejection reason, so the client
      shows no refusal text for these (the locked vault door's REFUSED is the only one).
    - **Result screen.** The `RESULT` event opens the single-player `RaidSummary` on the rebuilt `RaidStats`
      (`NetRaid._on_result_received`, display clients only; a test's `show_summary` is read only in a debug build). Continue (button, Enter, Space, Esc, R) calls
      `NetRaid.leave_to_menu`: the peer closes and the client goes back to the title route (Boot with the net flags
      ignored, as after a failed login). The client writes no profile: the server already saved. The server's
      disconnect after the raid ends does not close the screen.
    - **PvP.** A kill of another player gives 0 XP (credited to the killer's run, as above).
    - **Tests.** `tests/test_net_raid_client.gd`; the pouch strip is in `tests/test_net_raid_rules.gd`.
  - **Kill credit: one path.** Every kill an avatar makes is credited once to the killer's run through
    `NetServer.register_kill`: a mob's (`_on_mob_died`) and, since #268, another avatar's (`_on_died`: 0 XP, recorded
    as a `"Player"` kill, `Player.kill_label`), by gun, melee or grenade (the grenade's thrower). The server raid never
    joins the `raid` group, so `Mob`'s group call reaches nothing there. The victim's run records its own death first
    (its `died` handler is connected before the server's), so its lost items and cause are read before the body is
    built.
  - **Disconnect (the Q23 record; reconnect, #363).** A peer that disconnects while its run is unfinished keeps its
    avatar in the world and in the raid, damageable, standing still with no input (its buffer cleared, its held input
    neutral). The server keeps its `Peer` (`disconnected`, `disconnected_tick`, and `remote` false so `_send` never
    targets it) and its profile open. While the link is live a second login with that id is refused (`in_use`). Within
    `NetRaid.RECONNECT_WINDOW_SEC` (120 s, counted in server ticks, inclusive; each drop starts a new window; the playtest
    server widens it to the whole raid, #821) the same
    validated player id logging in again gets the held avatar back (`NetServer.reattach`): same entity id, hp, loadout,
    pouch, position and run; it is sent `raid_info` (with the entity id, the clock as it stands) and its profile and then
    snapshots as on a first join. Nothing about the old avatar comes from the client: the only input is the validated
    login. The reattach opens no profile, resolves no abandoned raid and spawns nothing. The link state resets as for a
    fresh client (input seq, ack, viewer sets, open container and bag, queued intents; the N12 `roll_base`). A held
    avatar that died, extracted, was settled, or whose window lapsed is refused (`played`, not `in_use`: it is not
    connected; its run is lost). Limits: a client that crashed and relaunches can be
    refused as `in_use` until the server drops the old connection (15 to 30 s, longer right after a stall, #819); a held
    avatar holds no player's place, so a full server (`MAX_PEERS`) can refuse its owner `full` (no slot reservation). A
    first join whose transport id equals a held avatar's entity id (ENet reissued it) is refused `in_use`; a retry gets
    another id. Killed, S2's body rule applies (the body holds the loadout minus the
    pouch, a held stack released first, and others loot it); its result is KIA at its death, or KIA
    (`RaidRun.end_disconnected`, not MIA) when the clock reaches 0. Then the profile closes and the peer goes. A
    disconnect after the run ended, or with no raid, behaves as before (profile closed, peer removed). The immediate MIA
    on a mid-raid disconnect is gone.
  - **Silent peer, no extract (#819, Q23).** A connected peer from which the server has accepted no input frame for
    `NetServer.SILENT_EXTRACT_TICKS` (180 server ticks, 3 s) or more makes no extract progress: its progress resets, as
    on a disconnect, and starts again from 0 once input resumes. ENet holds a silent peer for 15 s or more ("Networking"
    N1), longer than the extract takes, so without this a frozen or crashed client in an open zone would be extracted.
    Progress still counts during the first 3 s of silence. MIA and death rules are unchanged.
    `tests/test_net_stall.gd`.
  - **One run per player per raid (#268 F2, T1, T4).** The server keeps every player id that has had a run in this
    raid (`NetRaid._had_run`, set at the join). A hello naming one is refused (`played`: "You already played this raid.
    Join the next one."), even after its result closed its peer: back in, it would get a fresh kit and walk to its own
    body. A hello once the raid is over or its clock has reached 0 is refused too (`raid_over`): it would only go MIA
    at once. Both are per process; the next raid starts with no one played.
  - **Raid end and process exit.** When every run has ended (or the clock ran out with no run) and every result is
    settled, the server prints `NET: raid finished` and emits `NetRaid.raid_finished`, once. A real `--server`
    process (`standalone`) then waits while a connected player with a full stash is still choosing what to keep (#810:
    at most 3 minutes from the raid's end, `NetInstance.RECONCILE_MAX_SEC`, the same limit as a director-mode instance;
    *decided, sam-mule-schantz 2026-12-24*), and `RESULT_GRACE_SEC` (1 s) more so each `RESULT` arrives first,
    disconnects its peers, and quits with exit 0 0.3 s later: one raid per process. The in-process harness (`standalone` false) neither
    disconnects nor quits. A director-mode instance ends differently (#800, "Director-mode admission" below).
  - **Debug hook.** `--net-raid-duration <s>` (`NetLaunch`, read only in a debug build) sets the raid's length instead
    of `Raid.duration_for`; the real clock still runs and still ends the raid. A test sets the same through
    `NetRaid.test_raid_duration` (the harness's `raid_duration`), also read only in a debug build.
  - **Tests.** `tests/test_net_raid_rules.gd` (S6.1-S6.5, E5, the loaner, the power switch, the vault, N7a for
    results; #268 F2: a PvP grenade kill's credit, the rejoin after a result and the late join refused, the loan drawn
    down by use with looted ammo and the player's own pouch bandage banked, and nothing applied after a MIA). The S1-S5 tests that disconnected a peer mid-raid now expect Q23 (`test_net`, `test_net_interest`,
    `test_net_loot` F9, `test_net_profile`, `test_net_auth`), and `test_net_combat` expects B's KIA result to be
    applied and no per-avatar credits.
- **Full networked raid test (#269, #36 S7).** Three debug hooks play a raid end to end with no human.
  - **Hooks' rules.** All three are read only when `OS.is_debug_build()` (N8). `--net-mob-ignore-peers` (server, no
    value; harness `mob_ignore_peers`, `NetRaid.test_mob_ignore_peers`): `NetServer.add_peer` and `add_mob` give no mob
    an avatar as a target; mobs still spawn and run. `--net-autopilot-hunt` and `--net-autopilot-route <file>` (client;
    `NetAutopilot`) write only the input frame the client sends (axes, buttons, aim, as the older `--net-autopilot`
    does). No hook sets a position, velocity, HP, inventory, outcome or result, calls server code or sends a new message
    kind: the server's damage, KIA and 8 s extract rules judge everything. *Hunt:* once a puppet exists (in sight), aim
    at the nearest one's body centre, keep a 48 px stand-off, pulse the semi-auto pistol's trigger and reload on an empty
    magazine; it waits for a first sighting and ends 30 ticks after the last puppet went, then the route starts; a victim never seen
    means no route (the hunter is MIA at the clock). *Route:* closed-loop on the predicted
    avatar, segment by segment, then stand still in the zone.
  - **Fixture** `tests/data/net_route_4242.json`: `{seed, zone, tick_budget, waypoints: [{x, y, jump, up, down}]}` in
    16 px standing tiles, with optional `gap` (a same-level running jump) and `door` per waypoint. A segment ends with
    the feet at the waypoint and off any ladder; a jump segment may also end on a higher floor at its column, and a
    waypoint under a one-way platform is reached by dropping through it (S + jump). Seed 4242 targets SERVICE HATCH.
    It was generated by a reachability probe of the real level (`tests/level_reach.gd`), then hand-tuned against the
    route test.
  - **Door step (deviation from S7's door-free route).** Seed 4242 has no door-free route from the spawn to an extract
    open from the start, so the fixture names one door step (tile (62,34), door (63,34)). There the autopilot stands
    still and sends the same `RaidIntents.DOOR` intent a player's E sends; the server checks reach and state as for any
    player. The seed stays 4242.
  - **Tests.** `tests/test_net_route.gd` (in process, the harness's doors closed, mobs ignoring peers): the server's
    avatar must stand in the zone within the tick budget and then extract by the 8 s rule; otherwise it prints
    `FAIL: route stale: seed 4242 layout changed (...)`, meaning the level or the movement changed under the fixture. `run_all.sh` runs the process test before the route
    test (sorted names), so read a process-test failure together with the route test.
    `tests/test_net_full_raid_processes.gd` (S7.1): a real server (`--seed 4242 --net-raid-duration 90
    --net-mob-ignore-peers`, no `--net-quit-after`), a victim client standing at the spawn, then a hunter client with
    hunt and route. The victim ends KIA killed by `another player`, the hunter EXTRACTED at the fixture's zone, the server
    logs both results and `NET: raid finished` and exits 0 by itself (`OS.get_process_exit_code`), and no child log has
    `SCRIPT ERROR` or `Parse Error`. Watchdog 180 s; every child is killed on every exit path; the logs and the two dev
    profiles are deleted. A debug client prints `NET: my result ...` on its own `RESULT` so the test reads it.
- **Director process tests (#803, plan 81 C5).** Two tests run a real debug director, the instances it launches and
  headless `--online ... --net-dock derelict_a` clients. They share `tests/director_process_rig.gd`: a private `HOME`
  for every process (#512), random ports 20000-45000 (a director that does not start is retried once), every process
  killed on every exit path the test script runs (an instance by the pid its director logged, proven gone by binding
  its game port), and every log printed after checking that it does not carry the link secret. A test process that is
  itself killed runs none of that, so every director and client is also given `--net-quit-after` past the watchdog (a
  debug director honours it, #803), and an instance ends by its orphan rule or raid clock. The children also write
  straight to the test's stdout, so check captured output for the 64-character secret before committing it.
  - `tests/test_net_instances_processes.gd` (two instances at most, 90 s raids): A joins instance 1; B joins it, quits
    mid-raid, returns to its avatar with the same login and quits again; once instance 1 is under the 37 s a seat needs,
    C is seated in a new instance 2. Both instances finish and exit 0. Watchdog 200 s; at most five Godot children.
  - `tests/test_net_director_restart_processes.gd`: A joins with a seeded server profile; the director is killed and a
    new one on the same directory and ports adopts the instance and refuses a second login of A `in_raid`; with that
    director killed too, the instance ends itself without saving (`--director-orphan-sec 10`); a third director drops
    it after its adoption window and seats A in instance 2, where the seeded loadout is lost as in a death. Watchdog
    120 s; at most four Godot children.

  Their timings are real, so they need a machine that is not heavily loaded. They have passed on macOS and on
  CI's Linux runner (#803; plan 81 R9), not on Windows.

### Server-owned profile (#155)

The server owns the profile (stash, pouch, loadout, credits, XP, level; #1 round 12). The local `profile.json` stays for
single-player, dev and offline tests only.

- **Store.** `ProfileStore` (`scripts/net/profile_store.gd`) keeps one `Profile` per player id, loaded on join from
  `user://server_profiles/<id>.json` on the server (a missing or bad file gives a fresh profile) and saved by the
  `Profile` methods themselves. A profile has an optional explicit `path` (empty = `Profile.save_path`, today's local
  behaviour, and Boot's headless path, are unchanged), plus `to_dict()` / `from_dict()` shared by the file and the wire.
- **Player id.** Derived by the server from a validated login (see "Login (#156)" below).
  Every id is checked against `^[A-Za-z0-9_-]{1,32}$` (anchored at the end of the string, so a trailing newline fails; this
  also keeps a path out of the file name), and an id already in use by a connected peer is refused. A client never names
  its own id.
- **Join push.** After the hello is accepted the server sends `raid_info`, then the profile by the `authority` reliable
  RPC `_net_profile` (a client calling it is dropped by the engine; the input RPC stays the only `any_peer` method). The
  client keeps a read-only mirror (`NetRaid.profile`): `save()` writes nothing, and a `--connect` client never writes
  `user://profile.json`, credits, items or XP. A malformed push disconnects (`NET: malformed profile`). The server pushes
  again after every intent and every raid result.
- **Intents** travel as reliable `send_bytes` packets (`NetIntent`: magic `0x49` plus a JSON object of at most 256 bytes),
  never an RPC. Exactly three exist: `sell` (`inv` stash or pouch, cell `x`,`y`), `move` (`inv` stash, loadout or pouch,
  cell, `pouch` bool: `Profile.quick_move`) and `buy` (trader stock item id). The server checks types, whole-number cells
  inside the named grid, exact field sets and known ids, then applies it with `Profile.sell` / `quick_move` / `buy`
  (which save) to its own profile.
- **Rejection.** Anything else (a forged "set credits" or "add item", an unknown type, an extra field, a malformed or
  oversized packet, a cell with no item, an unaffordable buy) is counted in `NetServer.intents_rejected` and changes
  nothing; the server pushes its profile back so the client's mirror snaps to the truth. Accepted ones count in
  `intents_applied`. A packet from a peer with no avatar is ignored (`NetServer.ignored`).
- **Raid results.** `NetRaid.resolve_raid(peer_id, kind, xp)` is a server-side API, called by the server's raid rules
  when a run ends (#268, "Raid rules and results" under Networking): `extract` calls `Profile.apply_extract`, then
  awards `Profile.extract_xp` of the bag (50 plus 10% of its value) unless a server-side `xp` overrides it (the rules
  pass the run's kill XP plus that); `death` and `mia` (MIA is the death rule) call `Profile.apply_death` (loadout
  lost, pouch kept); a death or MIA awards nothing unless the server passes an explicit XP amount (the run's kill XP).
  Each peer carries a raid inventory (`NetServer.Peer.raid_inventory`, the profile's loadout carried in) that loot
  lands in. No client message reaches it.
- **Trading is a between-raids action.** A peer is `in_raid` from the moment it is accepted, and while it is, the server
  rejects every intent (counted in `intents_rejected`, nothing changes, the profile is pushed back): the raid inventory
  is the profile's loadout, so a mid-raid move or sell would let a client decide what it extracts. A raid result from
  `resolve_raid` ends the raid (`in_raid` false); then the profile is pushed and sell, move and buy are accepted.
- **Disconnect mid-raid (#268, the Q23 record).** A peer that drops while still `in_raid` gets no result at once: its
  avatar stays in the raid and its profile stays open (so its id stays in use for a different link; the same id may reattach within 120 s, #363) until its run ends
  (KIA when killed, or KIA when the clock runs out); then the result is saved, the profile closed and the peer removed.
  A later login with the same id gets the post-KIA profile. A peer whose result was already applied (an extract, a
  KIA, MIA) and then disconnects is closed at once, as before.
- **Loadout, not kit (#267; #264 used the kit).** The networked avatar carries `raid_inventory`, the profile's loadout
  itself, with the profile's armor and pouch (see "Arming from the real loadout" under Networking); an empty loadout
  is armed with the N15 pistol kit placed in it.
- **Intent budget.** Each peer may send `NetServer.MAX_INTENTS_PER_SECOND` (10) intents per window of
  `INTENT_WINDOW_TICKS` (60) server ticks (fixed windows keyed on the server tick). Packets over the budget are dropped
  without being applied and without a profile push-back, counted in `intents_throttled`, so a flood cannot force a push
  and a disk save per packet.
- **Offline unchanged.** Without `--connect` the game uses the local profile path exactly as before; old v1 and v2 files
  still load.

### Login (#156)

Owner decision (#1, round 12): **Steam login only**, no passwords of our own, plus a debug login for dev and tests. The
server derives the player id; a client never names one.

- **Hello (protocol 4 on; 5 since #264, same hello format).** `[magic 0x48, version u32, kind u8, credential length u16,
  credential, token]`. `kind` is `KIND_STEAM` (1: the credential is a Steam auth session ticket, at most 1024 bytes) or `KIND_DEV` (0: the credential
  is the dev-login name). The v3 debug player id is gone. Code: `NetAuth` (`scripts/net/net_auth.gd`), the hello codec in
  `NetRaid`.
- **Steam login.** The client gets an auth session ticket from GodotSteam (`SteamTicket.fetch`, which needs the `Steam`
  singleton and Steam running) and sends it in the hello. The server hands it to its `AuthValidator`
  (`NetRaid.auth`); the real one, `SteamWebValidator`, calls Steam's Web API `ISteamUserAuth/AuthenticateUserTicket`. A
  ticket is accepted only on result `OK` with a 17-digit SteamID64 and no publisher ban. The player id is
  `steam_<SteamID64>`, the same for every session and every ticket of that account, so the profile store key is stable. The
  same account twice at once is refused (`in_use`). Validation is asynchronous: the peer has no avatar until it
  finishes, and a peer that leaves meanwhile is dropped without one.
- **Steam configuration (owner step).** The server needs the Steam app id and a publisher Web API key, read from the
  environment (`DERELICT_STEAM_APP_ID`, `DERELICT_STEAM_WEB_KEY`) and never from the command line, a file in the repo, or a
  log line (the key travels only in the HTTPS request URL, which is never printed). Until both are set (a positive integer app id and a non-blank key) the server logs
  `NET: steam login is not configured` and refuses every ticket as `unavailable`, so it fails closed. The client also
  needs the GodotSteam extension and `steam_appid.txt` for local runs. **Neither the Steam path nor GodotSteam is verified
  against real Steam yet**: the server logic is tested with a stubbed validator and canned Web API replies, and the real
  call waits for the app id (a `needs-human` step on the ticket).
- **Debug login.** `--dev-login <name>` on a client sends `KIND_DEV`; the server derives `dev_<name>` (name
  `[A-Za-z0-9_-]{1,28}`, so the id is fixed per name). It works only when the server is a debug build started with
  `--allow-dev-login`, and the client is a debug build or a playtest join (#821: "Join online", a `playtest` config set
  in-game, never by a command line; one rule, `NetRaid.sends_debug_login`, covers the login and the token). A release build refuses either flag at launch (`NET: bad
  launch flags`, and a release `--server` exits non-zero) and never honours a dev credential even if one arrives; a debug
  server without `--allow-dev-login` refuses a dev login with `dev_disabled` and does not consult Steam. A dev name cannot
  pose as a Steam account: the ids live in different namespaces (`dev_steam_<id>` is not `steam_<id>`). All headless tests
  use it (`--allow-dev-login` on the server, `--dev-login <name>` on clients).
- **Failure.** A refused peer is sent one reliable reject packet (magic `0x52` plus a short code: `bad_hello`, `version`,
  `token`, `timeout`, `dev_disabled`, `bad_name`, `invalid_ticket`, `unavailable`, `in_use`; since #268 F2 `played` and
  `raid_over`: "One run per player per raid"; `played` is also a held avatar's refusal past its reconnect window or after
  its death, #363; since #800 `no_seat`, from a director-mode server, and `full`, since #836 from any server) and
  disconnected 0.3 s later
  so the code arrives first. The client turns the code into a message (`NetAuth.message_for`), logs `NET: login failed:
  ...`, and a windowed client shows the `LoginFailed` screen with that message and a Back to title button (Boot, with the
  net flags ignored for the rest of the run). The screen has a title, never a bare "Login failed" (#821: "Could not join"
  unless the session says otherwise). A client with neither a dev login nor a Steam ticket reports `no_steam`
  without connecting. A headless client just exits non-zero.
- **Secrets.** No Steam app id, key or ticket is committed or logged. The server logs only `NET: login accepted for peer N
  (steam|debug)`, never the id, ticket or key.
  The raid director is the exception: its `NET:` lines name the player id (plan 81), on the operator's own host.

### Raid instance director (#799, plan 81 C1)

Decided with `docs/plans/81-live-raid-instances.md` (L1-L5, L7). **Built:** the director's logic only
(`scripts/net/director/`, `tests/test_director.gd`), since C2 the instance link and director-mode admission, and
since C3 the `--director` front door and the online dock (both below), and, with C4, late joiners ("Late joiners" below).

- **Process model.** One raid per process (N8). The director launches `--server` children on its own host through
  `InstanceLauncher` (`LocalProcessLauncher` today; one server for now, D20). Ports 24601-24640, at most 4 instances
  *(default)*. Instance ids never repeat on a host. It refuses to start when a raid is shorter than a fresh instance
  needs to be seated (532 s with the defaults), or when another director holds the host lock (127.0.0.1:24589).
- **Pools and allocation.** Instances are pooled by derelict dock id. `RaidInstances` picks the busiest joinable one
  (live runs + seats), then most time left, then oldest; 8 players (D16). Joinable also means a free player's place
  (`MAX_PEERS`; a connection with no accepted hello takes none, and `waiting` counts only logins in the Steam check,
  #836),
  at least 8 min left plus the seat time and status slack (512 s), and the player not in its played set. Otherwise a
  new instance starts; at the host's limit the idle instance with the least time left is retired first; with none idle
  the request is refused `busy`, in one place (`_refuse_full`, #768). An instance that has not finished 10 s after a
  `retire` takes requests again.
- **Waiting.** Requests for a starting instance reserve slots, so many at once cause one launch. No `ready` in 20 s:
  `busy`, and the child is killed. A child that exits before `ready` is tried once more. A request ends after 60 s.
- **Session lock.** Taken as soon as the login yields a player id, so one id never gets two seats. Before a seat is
  sent, a refusal, the deadline or a cancel frees it; a sent seat also frees it on `unseated`, `seat_refused` or the
  seat's expiry; once joined, only the instance's `released` (never `settled` alone) or the director forgetting the
  instance does. A locked id is
  refused `in_raid` (a run) or `try_again`, except a reconnect: the same derelict, while the run is held, returns the
  player to that instance. A join the director did not grant locks the id or is kicked. An id that two instances name
  (that join, or a re-link hello naming an id locked elsewhere) is a run locked to both until each has released it or
  been forgotten; one that holds only an unused seat also leaves on `unseated`, `seat_refused` or the seat's expiry.
  `settled`, `held` and `reattached` count only for the instance that sent them: a run is an open profile once every
  instance that had it has settled.
- **Seats.** `seat` then `seated` then the client's answer. A seat lasts 30 s; the director holds slot and lock for
  37 s from sending. No ack in 2 s: the client gets `busy` and the seat is unseated.
- **Frame order.** Buffered link events, then timers, then requests. All timing is monotonic.
- **Link loss and crashes.** A link is lost on a close or 3 s of silence; its locks are kept until it re-links or 70 s
  after it was last heard, then the instance is dropped. The director only checks or kills processes it launched
  itself: one that never became ready, or one still running 70 s after it fell silent or after it finished and closed
  its link (plan 81 L7 names the first two; the third was added in review).
- **Registry and restart.** `user://director/instances.json` is written before a launch, atomically. A restarted
  director refuses `busy` (reconnects excepted) until every registered instance re-linked or 70 s passed; an
  unreadable registry, or a missing one beside `link_secret`, holds the whole window. The link secret is 32 random
  bytes in `link_secret` (owner-only, written whole, replaced when damaged; without it the director does not start),
  never logged, never on a command line, never sent to a client.

### Director-mode admission (#800, plan 81 C2)

Decided with `docs/plans/81-live-raid-instances.md` (L4-L7, L12) and the #800 execution plan (P1-P7). **Built:** the
link (`scripts/net/director/director_link.gd`, `scripts/net/director/instance_link.gd`), a raid server's side of it
(`scripts/net/net_instance.gd`), `tests/test_director_link.gd`. An unlinked server admits, saves and ends as before.

- **Launch.** `--server --director-link <port> --instance-id <n> --instance-pool <derelict id> --instance-min-left <s>`;
  the port is the director's link port itself. `LocalProcessLauncher` adds them and `--log-file
  <director dir>/logs/instance_<n>.log`. The link secret reaches a child only in the environment
  (`DERELICT_LINK_SECRET`). `--director-orphan-sec` is a debug hook. The stop file, idle exit, exit-when-empty and
  restart-when-done flags are ignored: the rules below alone end a director-mode instance.
- **Link.** TCP on 127.0.0.1, a u32 length and one JSON object with a `type`, at most 4 KB (the `hello` 64 KB),
  versioned by `DirectorLink.VERSION`. The `hello` carries the secret, the status and the played, live, held, open and
  seat ids; the director checks every field's type before it reads any, answers `welcome` first and then whatever that
  hello caused, and a newer accepted hello replaces the older socket. A `status` goes once a second and on every change
  and is answered by `ping`. Either side declares a loss after 3 s of silence and closes; the instance retries every
  2 s. Log lines: `NET: director link up` / `lost` / `re-linked`.
- **Admission.** A first join needs the link up and an unexpired seat for that player id (`no_seat`), and fewer than 8
  live runs (`full`). The check runs after the login, the session, played and raid-over checks and before the profile
  is opened, so a refused hello touches no file. It logs `NET: player <id> joined`. A held avatar is taken back with no
  seat, also while the link is down, but not once the gate has latched. A `seat` is refused (`seat_refused`) after the
  raid has finished or retired, or when the clock is under `--instance-min-left` plus the seat's time.
- **Settled peers.** A settled peer still connected is dropped `RESULT_GRACE_SEC` after its `RESULT`; with a full stash
  (#689) `RESULT_GRACE_SEC` after nothing is pending, and at most 180 s after its `RESULT`. `released` follows the
  profile's close. A server's own disconnect emits no signal, so the server runs its disconnect handling itself.
- **Kick.** `kick` disconnects the player for good: a live avatar stays until its result, cannot be reattached
  (`played`) and is not reported `held`.
- **Open instance.** `Raid.keep_open` keeps the clock running with no live run. The instance finishes (`finished`,
  `NET: raid finished`, exit 0) once it has no live run, no open profile and no unexpired seat, and its clock is under
  `--instance-min-left` or has run out; or at once on `retire` when it has none of the three (else `retire_refused`).
- **Save gate.** Every profile a director-mode instance opens asks `Profile.save_gate` before writing. It is shut until
  a fresh `welcome`, shut from a declared loss, and latched once the orphan age reaches `ORPHAN_SEC` (60 s): the time
  since the instance SENT the newest message the director has echoed, on its own monotonic clock, so buffered replies
  and wall-clock changes cannot make a stalled instance look linked. The gate checks that age on every call.
- **Deferred saves.** A save the gate refuses marks the profile dirty. Its `RESULT`, `settled`, close and `released`
  wait, also when the peer leaves. The pouch pass (#806) is skipped while the gate is shut. When it opens, nothing else
  is written until that pass has put every file's pouch right, losers first, a run whose result is waiting included
  (its in-raid record with the pouch it has); a failed one keeps everything after it waiting and is retried. So a crash
  at any point leaves a handed-over pouch item in one file at most. `void_raid` obeys the gate too.
- **Orphan end.** At the latch every open profile turns read only and nothing else opens; the server prints `NET:
  director link lost for 60 s; ending without saving` and `NET: exiting with code 3`, disconnects everyone and exits 3
  (the harness gets `NetRaid.orphaned`). Unsaved runs keep the raid-started mark, so the next login settles them as
  deaths.

### Director front door and online docking (#801, plan 81 C3)

Decided with `docs/plans/81-live-raid-instances.md` (L1, L3, L5, L9-L11) and the #801 execution plan (Q1-Q7 and its
amendment). **Built:** `scripts/net/director/director_server.gd`, `director_protocol.gd`, `director_client.gd`,
`scripts/net/finding_raid.gd` (`scenes/finding_raid.tscn`), `tests/test_director_join.gd`.

- **Director process.** `--director [--bind a] [--port p] [--public-host h] [--instance-ports A-B] [--max-instances n]`,
  default 127.0.0.1:24590, instances on 24601-24640, at most 4. The instance link is on the port above the front door's.
  It loads no profile and caps its frame rate like a headless raid server. Every instance binds `--bind`. Clients are
  told `--public-host`, else `--bind`; a wildcard bind (`0.0.0.0`, `::`, `*`) without `--public-host` refuses to start.
  Log lines: `NET: director listening on <bind>:<port>`, `NET: refused <player id or -> <code>`.
- **Front door.** ENet behind `SmallPackets` (no UDP packet over 512 bytes), one JSON request and one reply per
  connection. The request is the protocol version, the login (dev name or Steam ticket), the derelict id and, in a debug
  build, the join code: anything more, such as a host, port, seed or instance, is malformed. The reply is `assigned`
  with a host and a port, or `refused` with a code. A client picks nothing else about the raid.
- **Login.** The raid server's own rules (`NetAuth`, the Steam validator), the join code (`--net-token`, debug only)
  included: a wrong one is refused at the front door, with the raid server's limit of 10 wrong codes a minute per
  address, and the right one is passed to every instance, which the client then joins with it.
- **Limits.** 64 connections; a connection silent for 5 s, a second request, or one over 4 KB is refused `bad_hello`; a
  Steam check is waited for 12 s (`unavailable`). A finished connection's relay place is freed in about a second. A client
  that does not close after its answer is dropped 12 s later, and one that vanished after 12 to 15 s, so a game frozen
  for less than 12 s still reads its answer. The 60 s request deadline counts from the request's arrival, the login
  check included; a client that leaves during the check never becomes a request, and one that leaves while waiting
  cancels it.
  At most 8 connections at once from one address (one more is dropped, and frees its place within seconds even if it
  never answers). The relay under it allows 24 places per address and 32768 bytes before a login (#836; the director
  accepts no login there: its whole exchange is one request of at most 4 KB). Steam checks: at most 16 in flight,
  counted until the validator returns, and 10 per address per 60 s; the excess is `unavailable` without asking Steam. An
  empty or too long ticket is `invalid_ticket` and counts for neither.
- **Frame order.** Each director frame: link events, the director's timers, then front-door cancels and requests, so a
  request is never seated on an instance whose link loss falls due in that frame.
- **Online session.** `--online <host> [--port p]` (any build; default port 24590) marks the whole process: the game
  stays single-player, and only a derelict dock differs. It cannot be combined with `--server` or `--director`; with
  `--connect` it is a flag error and the game starts single-player. It is not a playtest session, and "Join online"
  (#821, below) is unchanged and never marks one.
- **The dock.** The ship is placed and saved as for an offline raid, and nothing else in the local profile changes (no
  boarding, no scav kit, no raid mark). The "Finding a raid" screen asks the director, then starts the networked scene on
  the assigned instance. Esc or pad B cancels back to the space map. The client accepts only a host of 1-253 characters
  and a port of 1-65535, waits 10 s to connect and 75 s for the answer.
- **Failures.** The login failure screen: "Could not join a raid" for a director refusal that is not about the login,
  the usual login titles for one that is, "Could not connect to the server." when the director or the instance cannot be
  reached. No "Join again". Continue (there and on the result screen) goes to the title; the session stays online, so
  the next dock asks the director again. A headless client exits instead.
- **Stash full online.** The result screen's heading adds "Choose within 3 minutes" (the instance's limit, above), as in
  every networked raid (#810). A lost connection closes the step as in any networked raid (#787).
- **Debug hooks** (debug builds only; a release build ignores them). Director: `--allow-dev-login`,
  `--net-mob-ignore-peers`, `--director-raid-duration` (to instances as `--net-raid-duration`),
  `--director-orphan-sec` (to instances), `--director-min-left`, `--director-seat-ttl`, `--director-dir`,
  `--director-host-lock-port`, `--net-token`. Client: `--net-dock <derelict id>` (with `--online`) goes straight to the
  screen without loading the local profile. No hook seats, moves or settles a player.

### Late joiners (#802, plan 81 C4)

Decided with `docs/plans/81-live-raid-instances.md` (L8, L13). **Built:** `Mob.stir` and its triggers, the join clock in
`Raid.add_run`, and `tests/test_net_late_join.gd`.

- **The world as it is** (L8). A late joiner joins the live world: nothing is reset or refilled for them. Looted
  containers stay looted, the dead stay bodies, doors stay as they were left, and joining changes none of it. Its clock
  is the server's, and it is sent nothing it cannot see (N7a).
- **Same entrance** (D19). It spawns at `level.player_spawn` like everyone. Players can fight each other, so an ambush
  there is possible: accepted until playtests show it.
- **Stirred-up mobs** follow the stay-on-edge rule (see "Stay on edge" under Movement and combat).
- **Result.** A late joiner's raid time counts from its join: `Raid.add_run`, the server's path, keeps the clock at the
  join (`RaidRun.joined_time_left`). It is not taken at `RaidRun.setup`: offline that runs before the generated map
  raises the clock to 30 min. Offline raid times are unchanged.

### Join online (#821)

*(decided, tkneeland 2026-12-23)* The game starts in single player; **Join online** puts the player on the hosted
playtest server, which is on only while somebody plays. One raid at a time today; the button is not tied to a raid and
stays the way in as docking (#801) and the shared space map (#804) arrive. Plan: `docs/plans/821-join-online.md`.

- **Where.** The title screen, and the Esc menu when not online (stash, space, raid). It is off during a live
  single-player raid ("Finish your raid to join online": leaving a raid counts as a death). Leaving for online first does
  what quitting does (the space map saves ship and fuel); after that nothing writes the single-player profile.
- **The screen** (`PlaytestScreen`, `scripts/meta/playtest_screen.gd`). The first time it asks for a name (the dev-login
  rule, `[A-Za-z0-9_-]{1,28}`) and the join code, and remembers both in `user://playtest.cfg` (`PlaytestJoin`, never
  the profile); a refused code asks again. Then "Starting the server...": it POSTs `{"code": ...}` to
  `https://derelict-raid.fly.dev/join` every 3 s (the right code starts the stopped machine) and, once that says
  `started`, probes `derelict-raid.fly.dev:24600` over UDP (IPv4) until the server answers, then joins with a `playtest`
  client config. It gives up after 90 s ("The server will not start. Check your internet, then try again in a minute."). Too many wrong codes (429):
  "Too many wrong codes. Wait a minute."
- **Versions.** The gate reports the server's release; when both sides have one and they differ, the screen says so
  before connecting. The protocol check at the hello stays.
- **In a playtest session** every failure lands on the failure screen (`LoginFailed`) with a title ("Wrong join code",
  "Different versions", "Could not join", "Connection lost") and **Join again**; the client never quits, so a checkout
  that differs from the server (map mismatch, malformed data) is told. A second run while the team is still in: "Your
  team is still in the raid. Join again when it ends." The result screen offers **Join again** (J / pad X) beside
  Continue (a connection lost while it is up stays on it); joining again waits 2 s before it probes. While a teammate
  with a full stash is still choosing what to keep (3 minutes at most, #810) the next raid has not started, so joining
  again shows "Your team is still in the raid" too. A player who disconnected gets the same character back while the raid is still running. The online Esc menu has **Back to single
  player**; the avatar stays in the raid.
- **The server's flags** (debug builds; `tools/raidserver`). `--net-idle-exit <sec>` quits 0 after that long with no
  logged-in player, from the start and after the last one leaves (a connection that never logs in does not count; the
  playtest server uses 300). `--net-restart-when-done`: the end of a raid quits 75 instead of 0, and the machine's script
  starts a fresh one. `--net-stop-file <path>` (looked for once a second): the raid is **voided**: every unsettled
  player's profile is written back as it was right after they joined (held avatars included), everyone is disconnected
  and the server quits 0. `--net-reconnect-window <sec>`: how long a dropped player can take their avatar back (the
  playtest server passes the raid limit, 3600, so it is the whole raid). The end of a raid with everyone who played gone
  quits 0, not 75: nobody is waiting for another.
- **What a voided raid does not undo.** A raider who already extracted or died keeps that result, so an item they carried
  out of another raider's kit exists twice after a void. Accepted for the dev playtest.
- **Join code guesses.** The gate refuses an address after 10 wrong codes in a minute, and so does the game server
  (every hello from it, the right code too, until the minute passes).
- **Hard limits.** One raid at most 1 hour; the machine at most 4 hours from boot, whatever happens. An update or a limit
  voids the raid (no death, no loot, nobody loses gear). A crash counts as a death, as does an avatar left behind when
  the server idles out.
- **The hosted check (#818).** `RAID_TOKEN=<join code> bash tools/raidserver/hosted_soak.sh`, from a checkout that
  matches the server's release, keeps 3 headless debug clients on the hosted server for 45 minutes: it asks the gate to
  start the machine, connects over IPv4, and puts a fresh dev name in when a raid ends. The server must be started with
  `--net-mob-ignore-peers` for the run (idle bots die within seconds without it) and restored afterwards. A drop is a
  joined client that is disconnected, exits or gets no snapshot for 20 s. A client's own result ends the time counted as
  in a raid; after it, a disconnect or exit is a drop while another client of that raid has no result, and so is a 20 s
  snapshot gap after a KIA (an extracted client is sent none; MIA ends the raid). It passes (exit 0) with no drop, at
  least 2 raids (told apart by their layout seed), no join that connected and never got the map, no join failing for
  120 s after an earlier one worked, and every client in a raid at least 90% of the time. The summary (with each client's
  longest snapshot gap) and the client logs go to a log directory, the join code blanked. A deploy during the run voids
  the raid and shows as drops. Each client leaves a `dev_s...` profile on the server. A client left behind by a killed
  script quits by itself after the deadline (`--net-quit-after`).
  `tests/test_hosted_soak.sh` runs it against a local server.

  The raid machine's start command takes the flag like this (`fly machines list -a derelict-raid` gives the machine id;
  nobody should be playing), and the second command restores it, as does any release:

  ```sh
  fly machine update <id> -a derelict-raid --skip-start -y --command "bash -c 'sed s/--net-restart-when-done/\"--net-restart-when-done --net-mob-ignore-peers\"/ /game/tools/raidserver/raid.sh >/tmp/soak.sh && exec bash /tmp/soak.sh'"
  fly machine update <id> -a derelict-raid --skip-start -y --command "bash /game/tools/raidserver/raid.sh"
  ```
- **Identity, dev playtest only.** The name is the identity (`dev_<name>`): anyone with the join code can play as any
  name, and the code and name travel unencrypted over UDP (the gate request is HTTPS). Steam logins (#83) replace this
  for real players. No Fly token or join code is in the download or the repo.
- Tests: `tests/test_playtest_join.gd`, `tests/test_net_playtest.gd`, `tests/test_join_online_menu.gd`,
  `tests/test_net_server_flags.gd`.

## Overworld slice 2 (#160)

- **Ship in the save:** the profile stores `ship` (fuel, x, y, heading, last dock id). SpaceMap writes it on every dock,
  on a tow and on a window-close request (not per frame), so quitting in space and relaunching restores fuel and position
  (at rest). Missing in older saves = a first visit at the hub. The server owns it later (#155); it uses the local
  profile path like the stash for now.
- **Paid fuel:** the hub sells fuel on dock at 1 credit per unit, as many units as your credits cover (a partial
  refuel: 5 fuel and 40 credits gives 45 fuel; 0 credits sells nothing). A full tank is free. The result shows as a
  notice on the stash screen that the dock opens, once; you can always dock and sell loot. Fuel is a credit sink (#1),
  and a tow always costs more than the same refuel at the hub.
- **Drifting:** at 0 fuel thrust does nothing; the ship coasts (rotate_thrust: to a stop under drag; four-jet: with its momentum, no jet or assist fires). Turning is still free.
- **Distress beacon:** `distress_beacon` action, B (pad: Y), in space, only when the tank is dry. A tow ship answers (75%): the fee is 25 credits
  plus 5 per 100 px from the hub (at most what you have, so a broke ship is never stranded). With a 25% chance
  pirates answer instead: a stub that shows "Pirates answered!" and tows you anyway, free (the fight is the pirates
  ticket). Either way you land beside the hub at rest with a full tank, and a result screen shows what happened
  (E or Continue closes it).
- **HUD:** the fuel gauge turns red below 20%. The dry hint reads "Out of fuel: drifting | Distress beacon: B (tow N cr)".
  Credits show under the gauge.

## Overworld inventory and escape menu (#777)

- **Ship inventory:** `inventory` (Tab, pad View) in space opens a full-screen overlay with the ship's hold, the loadout,
  the secure pouch, worn armor and the gun attachment boxes; the gestures are the stash screen's. The hold takes the
  stash's place (quick-move, armor taken off, attachments removed, a stack left in hand). The stash, trader, repairs,
  workbench and raid start stay at the hub. Tab, Esc, B or Close shut it. It does not open over the sector map or the
  tow screen.
- **Not under attack:** the inventory pauses combat, so it stays shut while pirates are on the ship (engines stalled, a
  pirate chasing or closing in, or a pirate shot in flight): no moving cargo out of the hold to dodge its loss. A notice
  says "Pirates on you: cargo stays shut". The Esc menu still opens.
- **Kept safe:** an armor swap that would have nowhere in the hold for the old piece is refused with a notice, and closing
  the window with a held stack that fits no grid saves nothing (the last empty-hand save stays).
- **Escape menu:** Esc or pad Menu opens the game menu (Resume, Join online, Settings, Controls, Dev call, Quit to desktop). With the
  sector map open, Esc closes only the map. Quit to desktop saves the ship first.
- While either is open the ship is held still, combat is paused and no game key reaches the ship. A line at the bottom
  right of the HUD names both keys.

## Overworld navigation (#203)

- **Edge markers:** every dock (hub and derelicts) that is off screen gets an arrow at the screen edge, on the line from
  the ship to the dock, with its name and "N km  fuel F" (1 km = 100 px; fuel is the cost of a straight burn at top
  speed, rounded up, with the last 48 px free). A dock on screen shows its name in the world instead, so it has no
  marker; one within 24 px of the screen edge counts as off screen. The marker text is red when the tank cannot cover
  the fuel. Arrows stay clear of the fuel gauge rows (y 34 to 326), and markers bunched on one edge stack inward.
- **Sector map:** the `sector_map` action, M (pad: left-stick click), opens a full-screen overlay: each dock by name
  with its distance and fuel cost from the ship, and the whole sector drawn at 0.08 with every dock and the ship. M,
  Esc closes it, and on a pad so do B and Start (both are `ui_cancel`). The ship holds still while it is open, and E and the beacon key (B) do nothing under it. It does not open over
  the tow screen. In a raid M is still the minimap: the two live in different scenes. Later it opens the planet card.
- **First-undock hint:** the first time the space map opens after the guided raid is done, a short panel names the
  derelicts to fly to and points at the arrows and M. It sits centred at y 120, in the band no edge marker can reach, and goes away after 12 s on screen. It hides while the sector map, the tow screen, the ship inventory or the Esc menu is open, and its clock stops with it. The profile
  stores `undock_hint_seen` (saved once it has been on screen for its full 12 s, so it is never lost unread; missing in older saves = unseen, so existing players see it
  once). It is shown only once ever.
- Every label is 8 px, except the map title (16 px), and is measured against 640x360 in `tests/test_navmap.gd`. The
  flight controls are not part of this (#201).

## Overworld flight (#201)

- **Control scheme is per ship, in ship data, never a player setting.** `ShipData.get_ship(id)` names each ship's
  `scheme` and `weight`. The starter shuttle is `four_jet`. The slice 1 flight (A/D turn, W thrust, drag when coasting)
  is kept as the second scheme, `rotate_thrust` (`ShipState.step`), for a later fast interceptor with sharp turning;
  that ship is not built yet. `SpaceMap` flies whichever scheme `ship.scheme` names. Unknown ship ids fall back to the starter.
- **Four visible jets** (`ShipState.step_jets`): one thruster on each side of the hull, drawn as a nozzle. Holding a
  key fires that jet, with a flame and a sound, and pushes the ship the opposite way: **W** the bottom jet (ship goes
  up), **S** the top jet (down), **A** the right jet (left), **D** the left jet (right). The jets are held
  independently and combine (W + D flies diagonally; W + S fires both and cancels, burning fuel for nothing). A jet gives
  90 px/s^2 (`JET_ACCEL`) divided by the ship's weight; top speed stays 130 px/s. Pad: the left stick fires the jets,
  analog (a half-pushed stick is a half-power jet).
- **Keys and mouse are separate.** The hull keeps a fixed orientation (heading 0) and never turns. Only the **turret**
  follows the mouse (pad: the right stick, which holds its last aim) and fires on the left mouse button (pad: right
  trigger). The turret fires a bolt every 0.25 s; since #161 a bolt deals 10 damage to a pirate (see Overworld slice 3).
- **Inertia:** the four-jet ship has no drag and keeps its momentum, as in space.
- **Flight assist** (toggle, **F**, pad A, which does nothing else in space; on by default; the HUD, top right, shows ON or OFF): with no key
  held on an axis, the jet that pushes against the motion fires by itself (visibly and audibly) just hard enough to stop
  within the tick, so the ship comes to a dead stop without overshooting. It works per axis (holding D does not stop
  the sideways motion but still brakes any vertical drift). It burns fuel like a key press, so it suits short precise
  moves. With assist off the ship coasts for free, which is the cheap way across a long distance.
- **Fuel:** each jet burns 1.5 units per second at full power (the same rate as the rotate_thrust engine, so the
  distance and fuel numbers on the nav map, a straight single-jet burn, still hold; a diagonal or an assist-braked trip
  costs more), whether a key or flight assist fires it. With the tank empty no jet fires, assist included, and the ship coasts.
- **Boost:** **Shift** (pad: left bumper) fires the held jets 2x as hard and burns 2.5x the fuel. It does not raise the top speed.
  Assist braking is not boosted.
- **Weight:** a heavier ship accelerates and brakes proportionally slower (a weight 2 ship is half as quick); agility
  trades against firepower. The starter is weight 1.0.
- **Jet sound:** one looped `jet_thrust` sound, louder with more jets firing (+3 dB and a higher pitch on boost),
  silent at rest. Generated by `tools/sfx/gen_jet.gd` (no Python needed).
- **Waypoint:** in the M sector map a click on a location (its list row or its dot; pad and keyboard: Up/Down pick a
  row, accept sets it) sets a waypoint on that dock, shown as a yellow `[WP]` and ring on the map, a `WP`-tagged
  yellow-outlined edge marker on the HUD (and a ring and `WP` tag on the dock in the world); clicking it again clears
  it, as does docking there. One waypoint at a time. It is saved in the ship snapshot (`waypoint` dock id, missing in older
  saves = none). There is still no autopilot (a late-game unlock).
- Actions (project.godot): `jet_up/down/left/right` (WASD, left stick), `ship_boost`, `flight_assist`, `ship_fire`.
  The overworld and the raid are different scenes, so F (raid: use medkit) and the mouse button do not clash.
- Every new label is 8 px and measured against 640x360 in `tests/test_flight.gd`.

## Overworld slice 3 (#161): pirates, ship combat, boarding

Built from `docs/plans/161-overworld-pirates.md` (rev 4.2) with the plan's stated defaults for owner decisions D1-D12
(unanswered by the owner, so the defaults are built; the owner changes them at playtest). Tests: the simulation
(`tests/test_pirates.gd`), the Profile rules (`tests/test_pirates_profile.gd`), the boarding scene
(`tests/test_boarding.gd`) and the SpaceMap wiring (`tests/test_pirates_space.gd`).

- **On the map:** `SpaceMap` draws the pirates (only those on screen, no edge markers) and their shots, and shows SHIELD
  and HULL bars on the fuel row, `HOLD n` (stacks) on the credits row, and a red `ENGINES STALLED n.n s` at y 140
  while stalled (hidden under the first-undock hint and the tow panel). The sector map and the tow panel pause combat.
  `dock()` refuses while `SpaceCombat.can_dock()` is false (and above the docking speed, #779). On `boarded` the ship
  parks with a full shield and one save writes the ship and both in-progress flags before the boarding scene loads.

- **Shield and hull** (`ShipHull`): the starter shuttle has shield 60 and hull 100, a pirate 30 and 40. A hit drains the
  shield first and spills into the hull. The shield regenerates 8 per second after 3 s without a hit.
- **The stall:** the shield reaching 0 stalls the engines for 6 s (edge-triggered: it re-arms once the shield is above 0
  again). No jet fires, flight assist included, no fuel burns and the ship coasts; the turret still fires. A stalled
  ship cannot dock. The stall is not saved.
- **Turret damage:** the #201 bolts deal 10 damage (they were cosmetic).
- **Pirates** (`PirateShip`, `SpaceCombat`): 1-3 per sector visit at three anchors at least 900 px from every dock, never
  within 300 px of the hub (D5). They roam 400 px around their anchor, chase a player within 500 px, give up past 750 px
  and fire within 260 px (8 damage, 0.8 s cooldown). Speed 110 px/s against the player's 130, so flying away works.
  **They aim to disable, not destroy (D12):** a target whose shield is 0 is not shot; the pirate closes in at 240 px/s
  and boards when within 20 px of a stalled player. Pirates use the same shield and stall rule (D11): a stalled pirate
  neither thrusts nor fires and cannot board. Pirates respawn every time the space map opens (D10).
- **Outcomes** are decided in `SpaceCombat` (no input, no drawing), one latch per combat: hull 0 emits `ship_lost`, a
  pirate docking emits `boarded` (2-4 boarders); `ship_lost` wins when both happen in one tick.
- **The hold** (`Profile.hold`, saved as `hold`, empty when missing; the grid is the starter ship's hold) is at risk until
  the ship docks at the hub (D1): an extract from a raid started at a derelict moves the bag into the hold (leftovers
  stay in the bag), the pouch goes to the stash, and docking at the hub unloads the hold into the stash.
- **A lost boarding** (D2, D7): the on-foot kit is lost like a death (the pouch is kept), then half the hold is lost at
  random (a stack is one item, `ceil(stacks x 0.5)` stacks), the rest unloads into the stash, and the ship is back at the
  hub with a full shield and hull. Quitting mid-boarding resolves the same way on the next launch. A won boarding keeps
  the hold and adds the bag. The boarding timer is 5:00; time out means you win (D3).
- **Hull 0** (D4, a stub: there is one ship type): the hold is emptied, the loadout is kept, and you respawn at the hub
  in the same starter shuttle with a full hull, shield and fuel.
- **Repairs** (D6): docking at the hub restores shield and hull free for now (paid repairs later, Q33).
