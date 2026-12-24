class_name Profile
extends RefCounted
## Persistent player profile: stash, loadout and secure pouch (docs/design.md, Risk and progression).
## All three are Inventory grids. Saved as versioned JSON. Pure data, no UI.

const VERSION := 3 # v3: XP migrated from the stash value (#100)
## Credits a new or migrated (v1) profile starts with.
const STARTING_CREDITS := 500
## Old saves (before XP existed) start with this percent of their stash value as XP, once (#100).
const MIGRATION_XP_PERCENT := 10
## Percent of an item's value the trader pays when you sell it.
const SELL_PERCENT := 40
## Trader stock, fixed, sold at full value. Ammo comes as one stack of its max_stack (60 rounds); the rest singly.
## The weapon attachments (#380) come last, at a higher tier: their unlock levels live in Attachments.DEFS ("trader").
const TRADER_STOCK: Array[StringName] = [&"pistol", &"smg", &"rifle", &"ammo", &"bandage", &"medkit", &"frag", &"battery",
		&"ext_mag", &"scope", &"suppressor"]
## XP and levels (#53). Level N needs 100 * N XP to reach level N + 1. There is no level cap (#158): the number keeps
## climbing, but rewards (trader tiers, small flat perks) stop at REWARD_MAX_LEVEL; past it a level is only the number.
## Levels unlock trader stock only, never raw HP or damage (docs/design.md, Risk and progression).
const XP_PER_LEVEL := 100
const REWARD_MAX_LEVEL := 20
## Sanity bound on stored XP, not a designed cap: the XP for level 9999 (50 * 9998 * 9999). A corrupt or hand-edited save
## cannot push level math or the stash screen past it (#158 review).
const MAX_XP := 4998500100
## XP for extracting, plus 10% of the extracted bag's value (credits, rounded down).
const EXTRACT_XP := 50
const EXTRACT_LOOT_PERCENT := 10
## Level at which each trader item unlocks (missing = level 1).
const UNLOCK_LEVEL := {&"pistol": 1, &"ammo": 1, &"bandage": 1, &"battery": 1, &"smg": 2, &"frag": 2, &"medkit": 3, &"rifle": 4}
## The stash at tier 0 (the size of every new and old save). The live size is stash_size(): never read this for a grid size.
const STASH_BASE_SIZE := Vector2i(10, 8)
## Stash upgrade tiers (#688), bought in order at the stash screen: each adds `rows`, costs credits and alien alloy
## (taken from the stash). Tier N is bought from tier N - 1; 10x8 -> 10x10 -> 10x12 -> 10x14.
const STASH_UPGRADES: Array[Dictionary] = [
	{"rows": 2, "credits": 1000, "alloy": 3},
	{"rows": 2, "credits": 2500, "alloy": 6},
	{"rows": 2, "credits": 5000, "alloy": 10},
]
const STASH_UPGRADE_ITEM := &"alien_alloy"
const LOADOUT_SIZE := Vector2i(10, 6) # same as the raid inventory Main creates for the player
const POUCH_SIZE := Vector2i(2, 2)
## The ship's hold (#161): the starter shuttle's hold grid (ShipData). Loot extracted from a derelict rides here, at risk
## from pirate boarders, until the ship docks at the hub. A test asserts it matches the starter's ShipData hold.
const HOLD_SIZE := Vector2i(6, 4)
const GUN_IDS: Array[StringName] = [&"pistol", &"rifle", &"smg"]
## Seconds between scav kits, measured from the moment one is issued (#335).
const SCAV_COOLDOWN := 900.0
## Load-time length caps (#522). A real raid has far fewer rooms and the tutorial far fewer prompts; these only stop a
## corrupt or hand-edited save from growing the profile without bound. (ProfileStore.MAX_AVOID_ROOMS is 64 for the union.)
const MAX_LAST_ROOMS := 64
const MAX_TUTORIAL_SEEN := 64
## Sanity bound on stored standing points per faction (#720), not a designed cap: same as MAX_XP. A corrupt or
## hand-edited save is clamped to 0..MAX_STANDING on load; add_standing holds the same bound.
const MAX_STANDING := MAX_XP
## Scalars read from a save are clamped to this magnitude before int() so a huge float cannot overflow.
const _SANE_LIMIT := 1.0e15

## Where the profile is saved. Tests redirect this so they never touch the real file.
static var save_path := "user://profile.json"
## Profile in use this session (set when the stash screen or a raid end loads it).
static var current: Profile

var stash := Inventory.new(STASH_BASE_SIZE.x, STASH_BASE_SIZE.y)
## Stash upgrades bought, 0..STASH_UPGRADES.size() (#688). Saved; a missing key (old save) is tier 0. Resizes `stash`.
var stash_tier := 0
var loadout := Inventory.new(LOADOUT_SIZE.x, LOADOUT_SIZE.y)
var pouch := Inventory.secure_pouch(POUCH_SIZE.x, POUCH_SIZE.y)
## Worn armor (#14): head, chest, legs, boots. Worn into the raid, kept on extract, lost on death.
var armor := ArmorSet.new()
## True when the last begin_raid() issued the free kit.
## Trader currency, saved with the profile.
var credits := STARTING_CREDITS
var free_kit_issued := false
## Name of the kit the last begin_raid() issued (#336); "" when none. Not saved.
var scav_kit_name := ""
var scav_start_notice_pending := false
## Unix seconds the next scav kit can be issued (#335). 0 = ready; missing in older saves = ready.
var scav_ready_at := 0.0
## Clock for the scav cooldown, in unix seconds. Tests inject a fake one.
var now_fn: Callable = func() -> float: return Time.get_unix_time_from_system()
## Account XP, saved with the profile (missing in older saves = 0). No level cap (#158); only the MAX_XP sanity bound applies.
var xp := 0
## Standing points per faction (#720, Standing rules #706): index = Factions.Faction. Saved as "standing"; a missing key
## (old save) is all 0. Server-owned: only add_standing changes it, never a client-supplied value. Never decays.
var standing: Array[int] = [0, 0, 0]
## True from the moment a raid scene starts until its result is saved. Still set at boot = the raid was quit.
var raid_in_progress := false
## An extract left items that did not fit the stash in the loadout/pouch (#689). Saved, so a quit or disconnect mid-reconcile
## cannot carry them into a raid: resolve_abandoned_raid leaves them behind. Cleared once the last overflow item is kept or dropped.
var overflow_pending := false
var hold := Inventory.new(HOLD_SIZE.x, HOLD_SIZE.y)
## True while a pirate boarding fight is running: quitting mid-boarding resolves as a lost boarding (#161).
var boarding_in_progress := false
## Test-only counter of save() calls ("one save" assertions); game code never reads it.
var save_count := 0
## Room ids of the last raid's map (#35), avoided by the next assembly. Missing in older v1 files = none.
var last_rooms := PackedStringArray()
## Guided first raid (#103). A profile made in code counts as done; a brand-new one from load_profile (no save yet)
## has it pending. Saves from before the tutorial load as done, so existing players are never forced into it.
var tutorial_done := true
## Tutorial prompt ids already shown (TutorialPrompts); each shows once.
var tutorial_seen := PackedStringArray()
## Flashlight battery charge 0..1 (#143), carried between raids (Main reads it at raid start and writes it back at the
## end, extract or death: the flashlight is not loot). Missing in older files = full.
var battery_charge := 1.0
## Overworld ship (#160): ShipState.to_dict() (fuel, x, y, heading, last_dock). Empty = never flown; missing in older files.
var ship := {}
## Overworld first-undock hint (#203): true once the "fly to the derelicts" hint has been shown. Missing in older saves = false.
var undock_hint_seen := false
## "The tutorial is over" line on the guided raid's result screen (#692): true once shown. Saves from before it load as
## tutorial_done (never shown to a player already past the tutorial); a brand-new profile has it pending. Replay does not reset it.
var tutorial_over_seen := true
## The one-time flight prompts on the first undock (#693) are waiting. Set when the guided raid ends (not on a debug
## skip), cleared when they have run. Missing in older saves = false, so they never see them.
var flight_prompts_pending := false
## The one-time hub hint after the guided raid (#691) is waiting to show. Set when the guided raid ends (not on a debug
## skip), cleared the moment the stash screen shows it. Missing in older saves = false, so they never see it.
var hub_hint_pending := false
## Successful extracts per derelict dock id (#414, planet card slice); death and MIA never count. Missing in older saves = {}.
var extracts := {}
## Explicit save path for this instance (#155: the server stores each player's profile at its own file). Empty = the
## static save_path, today's local behaviour.
var path := ""
## Blueprint ids learned at the workbench (#378): their recipes are permanent, kept through death, never wiped.
var learned := PackedStringArray()
## Emitted when a blueprint is learned, so the workbench panel redraws.
signal recipes_changed
## A client mirror of the server profile (#155): save() writes nothing, ever.
var read_only := false
## A profile kept in memory only (a release-build guest on the server): save() writes nothing.
var volatile := false
## A raid server under a director (#800): asked before every write. Never serialized.
var save_gate := Callable()
## A save the gate refused: the server writes it once the gate opens.
var dirty := false
## Set by resolve_abandoned_raid for the boot summary (#139): what the quit raid's death cost (the loadout and worn
## armor, captured before the wipe). Empty when nothing was resolved. Boot turns it into a RaidStats.
var abandoned_loss: Array[ItemStack] = []
## Set by resolve_abandoned_raid: the hold stacks an abandoned boarding lost (a subset of abandoned_loss). Boot turns
## them into the stash notice; the profile never touches the static ShipState, since the dedicated server calls it too (#631).
var abandoned_hold_loss: Array[ItemStack] = []


static func get_current() -> Profile:
	if current == null:
		current = load_profile()
	return current


## Loads the saved profile; a missing, corrupt or wrong-version file gives a fresh one. `from_path` (default: the static
## save_path) loads and later saves that file instead (#155: the server's per-player files).
static func load_profile(from_path := "") -> Profile:
	var src := from_path if not from_path.is_empty() else save_path
	var p := Profile.new()
	p.path = from_path
	p.tutorial_done = false # a new player: the first raid is the guided one (#103)
	p.tutorial_over_seen = false # and its result screen says the tutorial is over (#692)
	if not FileAccess.file_exists(src):
		# Runs on every platform, matters on Windows: its rename removes the target before moving, so a crash between
		# the two leaves just the complete `.tmp`. Recover that one; any other missing file is a new player.
		if not FileAccess.file_exists(src + ".tmp"):
			return p
		var rescued = JSON.parse_string(FileAccess.get_file_as_string(src + ".tmp"))
		if typeof(rescued) != TYPE_DICTIONARY or from_dict(rescued) == null:
			return p
		DirAccess.rename_absolute(ProjectSettings.globalize_path(src + ".tmp"), ProjectSettings.globalize_path(src))
		if not FileAccess.file_exists(src):
			# Promotion failed: keep a copy as .bak so the next save() (which rewrites .tmp) cannot destroy the only
			# good copy, and load from the .tmp meanwhile.
			var keep := FileAccess.open(src + ".bak", FileAccess.WRITE)
			if keep != null:
				keep.store_string(JSON.stringify(rescued))
				keep.close()
			src = src + ".tmp"
	var data = null
	var f := FileAccess.open(src, FileAccess.READ)
	if f != null:
		data = JSON.parse_string(f.get_as_text())
		f.close()
	var loaded: Profile = from_dict(data) if typeof(data) == TYPE_DICTIONARY else null
	if loaded == null:
		_keep_unreadable(src)
		return p
	loaded.path = from_path
	if int(data["version"]) < VERSION:
		# One-time migration (#100): a save from before XP maps its past play onto a level by stash value. Never
		# lowers XP; saving at once stamps the new version so it is never granted twice.
		loaded.xp = clampi(maxi(loaded.xp, bag_value(loaded.stash) * MIGRATION_XP_PERCENT / 100), 0, MAX_XP)
		loaded.save()
	return loaded


## Copies an unreadable or newer-version save to `<src>.bak` (replacing an older one) so the next save() cannot destroy it.
## An empty (0-byte) source holds nothing to recover, so it writes no .bak and an existing one survives byte-identical (#654).
static func _keep_unreadable(src: String) -> void:
	var inp := FileAccess.open(src, FileAccess.READ)
	if inp == null:
		push_warning("Profile: %s is unreadable or from a newer build and could not be read; starting fresh" % src)
		return # could not read the original (transient error): never replace an earlier good .bak with nothing
	var bytes := inp.get_buffer(inp.get_length())
	inp.close()
	if bytes.is_empty():
		push_warning("Profile: %s is empty; starting fresh (any existing .bak is kept)" % src)
		return # nothing to keep: never replace an earlier .bak (maybe a newer build's save) with a 0-byte copy
	push_warning("Profile: %s is unreadable or from a newer build; keeping a copy as %s.bak and starting fresh" % [src, src])
	var out := FileAccess.open(src + ".bak", FileAccess.WRITE)
	if out != null:
		out.store_buffer(bytes)
		out.close()


## A profile from its saved dictionary (a file's contents, or what the server pushes), or null when it is not a valid one.
static func from_dict(data: Dictionary) -> Profile:
	if typeof(data.get("version")) not in [TYPE_INT, TYPE_FLOAT] or int(data["version"]) not in [1, 2, VERSION]:
		return null
	var loaded := Profile.new()
	if not _read_armor(loaded, data.get("armor", {})): # missing in older files = nothing worn
		return null
	var tier := clampi(_read_int(data.get("stash_tier"), 0), 0, STASH_UPGRADES.size()) # missing in older files = tier 0 (#688)
	loaded.stash_tier = tier
	var size := stash_size_for(tier)
	loaded.stash.resize(size.x, size.y) # before _read_grid, so rows past 8 are not dropped
	if not (_read_grid(loaded.stash, data.get("stash")) and _read_grid(loaded.loadout, data.get("loadout")) \
			and _read_grid(loaded.pouch, data.get("pouch"))):
		return null
	# v1 files have no credits: migrate with the starting balance. v2 stores them.
	loaded.credits = STARTING_CREDITS if int(data["version"]) == 1 else maxi(_read_int(data.get("credits"), STARTING_CREDITS), 0)
	loaded.xp = clampi(_read_int(data.get("xp"), 0), 0, MAX_XP) # missing in older v2 and v1 files = 0
	var st = data.get("standing", [])
	if typeof(st) == TYPE_ARRAY:
		for i in mini(st.size(), loaded.standing.size()):
			loaded.standing[i] = clampi(_read_int(st[i], 0), 0, MAX_STANDING) # non-number or negative = 0 (#720)
	loaded.battery_charge = clampf(_read_float(data.get("battery"), 1.0), 0.0, 1.0) # missing in older files = full (#143)
	loaded.raid_in_progress = bool(data.get("raid_in_progress", false)) # missing in older v1 files = false
	loaded.overflow_pending = data.get("overflow_pending", false) == true # missing in older files = false (#689)
	# hold and boarding flag are missing in older files and pushes (#161): empty and false. data.get("hold", []) never
	# data.get("hold"): _read_grid rejects a non-array and the whole profile would be discarded.
	if not _read_grid(loaded.hold, data.get("hold", [])):
		return null
	loaded.boarding_in_progress = data.get("boarding_in_progress", false) == true
	var ship_data = data.get("ship", {})
	if typeof(ship_data) == TYPE_DICTIONARY:
		loaded.ship = ship_data
	loaded.undock_hint_seen = bool(data.get("undock_hint_seen", false))
	loaded.flight_prompts_pending = bool(data.get("flight_prompts_pending", false))
	loaded.hub_hint_pending = bool(data.get("hub_hint_pending", false))
	var counts = data.get("extracts", {})
	if typeof(counts) == TYPE_DICTIONARY:
		for id in counts:
			if typeof(counts[id]) in [TYPE_INT, TYPE_FLOAT] and int(counts[id]) > 0:
				loaded.extracts[str(id)] = int(counts[id])
	var rooms = data.get("last_rooms", [])
	if typeof(rooms) == TYPE_ARRAY:
		for id in rooms:
			if loaded.last_rooms.size() >= MAX_LAST_ROOMS:
				break
			loaded.last_rooms.append(str(id))
	loaded.tutorial_done = bool(data.get("tutorial_done", true)) # missing in saves from before #103 = done
	# #692: missing in saves from before it. Past the tutorial = already seen; still in it = the line is still due.
	loaded.tutorial_over_seen = bool(data.get("tutorial_over_seen", loaded.tutorial_done))
	var seen = data.get("tutorial_seen", [])
	if typeof(seen) == TYPE_ARRAY:
		for id in seen:
			if loaded.tutorial_seen.size() >= MAX_TUTORIAL_SEEN:
				break
			if not loaded.tutorial_seen.has(str(id)):
				loaded.tutorial_seen.append(str(id))
	loaded.scav_ready_at = maxf(0.0, _read_float(data.get("scav_ready_at"), 0.0)) # missing in older files = ready (#335)
	var known = data.get("learned", []) # missing in older files = none; an id that is no blueprint any more is dropped
	if typeof(known) == TYPE_ARRAY:
		for id in known:
			if Blueprints.is_blueprint(StringName(str(id))) and not loaded.learned.has(str(id)):
				loaded.learned.append(str(id))
	return loaded


## A finite int or float from a save, else `default` (#522): null, strings, arrays, dictionaries, NaN and inf all fall back.
static func _read_float(v, default: float) -> float:
	if typeof(v) in [TYPE_INT, TYPE_FLOAT] and is_finite(float(v)):
		return float(v)
	return default


## As _read_float, truncated to an int; a huge value is held to +-_SANE_LIMIT first so the conversion cannot overflow.
static func _read_int(v, default: int) -> int:
	if typeof(v) in [TYPE_INT, TYPE_FLOAT] and is_finite(float(v)):
		return int(clampf(float(v), -_SANE_LIMIT, _SANE_LIMIT))
	return default


## The saved form (what save() writes and what the server pushes to a client).
func to_dict() -> Dictionary:
	return {
		"version": VERSION,
		"stash": _write_grid(stash),
		"loadout": _write_grid(loadout),
		"pouch": _write_grid(pouch),
		"credits": credits,
		"stash_tier": stash_tier,
		"xp": xp,
		"standing": Array(standing),
		"raid_in_progress": raid_in_progress,
		"overflow_pending": overflow_pending,
		"armor": _write_armor(armor),
		"last_rooms": Array(last_rooms),
		"tutorial_done": tutorial_done,
		"tutorial_seen": Array(tutorial_seen),
		"battery": battery_charge,
		"ship": ship,
		"undock_hint_seen": undock_hint_seen,
		"tutorial_over_seen": tutorial_over_seen,
		"flight_prompts_pending": flight_prompts_pending,
		"hub_hint_pending": hub_hint_pending,
		"extracts": extracts,
		"learned": Array(learned),
		"scav_ready_at": scav_ready_at,
		"hold": _write_grid(hold),
		"boarding_in_progress": boarding_in_progress,
	}


## `pouch_rows` (#806: NetRaid._save_pouches, a mid-raid save), when given, is written in the pouch's place.
func save(pouch_rows: Variant = null) -> bool:
	save_count += 1
	if read_only:
		return false # a client mirror never writes (#155)
	if not save_gate.is_null() and not (save_gate.is_valid() and save_gate.call()):
		dirty = true # deferred, not dropped (#800)
		return false
	if volatile:
		dirty = false
		return true
	HitchLog.note("profile save")
	var target := path if not path.is_empty() else save_path
	var tmp := target + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		dirty = dirty or not save_gate.is_null() # a director instance retries a failed write too (#800)
		return false
	var data := to_dict()
	if pouch_rows != null:
		data["pouch"] = pouch_rows
	var wrote := f.store_string(JSON.stringify(data))
	f.flush()
	wrote = wrote and f.get_error() == OK
	f.close()
	# Unix rename replaces the target atomically. Godot's Windows rename deletes the target first (not atomic): the
	# old save is then gone for an instant, and load_profile() recovers the complete `.tmp` if a crash hits there.
	if not wrote or DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(target)) != OK:
		# keep the .tmp if the real file is gone (Windows rename deleted it): load_profile() recovers it
		if FileAccess.file_exists(tmp) and (not wrote or FileAccess.file_exists(target)): # file_exists is false for a directory, which is left alone
			DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp))
		dirty = dirty or not save_gate.is_null()
		return false
	dirty = false
	return true


# --- stash upgrades (#688) ---------------------------------------------------------

## The stash grid size at `tier` (clamped to the tiers that exist).
static func stash_size_for(tier: int) -> Vector2i:
	var rows := STASH_BASE_SIZE.y
	for i in clampi(tier, 0, STASH_UPGRADES.size()):
		rows += int(STASH_UPGRADES[i]["rows"])
	return Vector2i(STASH_BASE_SIZE.x, rows)


## This profile's stash grid size. The one place a stash size is read from: the stash screen and the server's intent
## bounds check both use it, so a client never decides its own size.
func stash_size() -> Vector2i:
	return stash_size_for(stash_tier)


## The next upgrade ({"rows", "credits", "alloy"}), or {} when the stash is fully upgraded.
func next_stash_upgrade() -> Dictionary:
	return STASH_UPGRADES[stash_tier] if stash_tier < STASH_UPGRADES.size() else {}


## Why the next upgrade cannot be bought, "" when it can: the one rule upgrade_stash and the stash screen share.
func stash_upgrade_block() -> String:
	var up := next_stash_upgrade()
	if read_only:
		return "Not available"
	if up.is_empty():
		return "Stash fully upgraded"
	var lacks := []
	if credits < int(up["credits"]):
		lacks.append("%d more cr" % (int(up["credits"]) - credits))
	var have := stash.count_of(STASH_UPGRADE_ITEM)
	if have < int(up["alloy"]):
		lacks.append("%d more alloy" % (int(up["alloy"]) - have))
	return "" if lacks.is_empty() else "Need " + " and ".join(lacks)


## Buys the next stash tier: charges its credits and takes its alien alloy from the stash, then grows the grid by its rows.
## Tiers go in order, so there is nothing to name. False, with no change, when unaffordable, fully upgraded or a client
## mirror. Saves.
func upgrade_stash() -> bool:
	if not stash_upgrade_block().is_empty():
		return false
	var up := next_stash_upgrade()
	var need := int(up["alloy"])
	for s in stash.items():
		if need <= 0:
			break
		if s.def.id != STASH_UPGRADE_ITEM:
			continue
		var k := mini(s.count, need)
		need -= k
		if k == s.count:
			stash.remove(s)
		else:
			s.count -= k
	credits -= int(up["credits"])
	stash_tier += 1
	var size := stash_size()
	stash.resize(size.x, size.y) # growing never evicts; emits changed, which redraws a mirrored stash screen too
	save()
	return true


# --- blueprints (#378) ------------------------------------------------------

func has_learned(id: StringName) -> bool:
	return learned.has(str(id))


## Learns a blueprint from a stash stack: the recipe is stored for good and one blueprint is consumed. False, with no
## change, for a stack not in the stash, a non-blueprint, one already learned (keep it to sell or trade) or a client mirror.
func learn_blueprint(stack: ItemStack) -> bool:
	if read_only or stack == null or stack.owner_inventory != stash or not Blueprints.is_blueprint(stack.def.id) \
			or has_learned(stack.def.id):
		return false
	learned.append(str(stack.def.id))
	recipes_changed.emit()
	stash.remove(stack)
	save()
	return true


# --- guided first raid (#103) -----------------------------------------------

func has_seen_prompt(id: StringName) -> bool:
	return tutorial_seen.has(str(id))


## Records a tutorial prompt as shown and saves.
func mark_prompt_seen(id: StringName) -> void:
	if not has_seen_prompt(id):
		tutorial_seen.append(str(id))
	save()


## The guided raid is over (extract, death or a debug skip): normal raids from now on. `hub_hint` queues the one-time
## stash hint (#691); only a played guided raid asks for it.
func finish_tutorial(hub_hint := false) -> void:
	if hub_hint and not tutorial_done:
		hub_hint_pending = true
		flight_prompts_pending = true
	tutorial_done = true
	save()


## The hub hint was shown: never again. Saves at once.
func mark_hub_hint_shown() -> void:
	hub_hint_pending = false
	save()


## The first-undock hint (#203) has been shown: never again. Saves at once.
func mark_undock_hint_seen() -> void:
	undock_hint_seen = true
	flight_prompts_pending = false
	save()


## The result screen's "tutorial is over" line (#692) has been shown: never again. Saves at once.
func mark_tutorial_over_seen() -> void:
	tutorial_over_seen = true
	save()


## Stash screen "Replay tutorial": the next raid is the guided one, with every prompt unseen.
func replay_tutorial() -> void:
	tutorial_done = false
	tutorial_seen = PackedStringArray()
	save()


## Total XP needed to reach a level (level 1 = 0): 100 * (1 + 2 + ... + (level - 1)).
static func xp_for_level(level: int) -> int:
	var n := maxi(level, 1) - 1
	return XP_PER_LEVEL * n * (n + 1) / 2


## Level for a total XP, 1 and up (no designed cap; MAX_XP is only a sanity bound). Closed form, the inverse of
## xp_for_level: n(n + 1) <= xp / 50 with n = level - 1. sqrt can be off by one near a boundary, so nudge to exact.
static func level_for_xp(total_xp: int) -> int:
	var xp_now := clampi(total_xp, 0, MAX_XP)
	var n := int((sqrt(1.0 + 4.0 * float(xp_now) / (XP_PER_LEVEL / 2.0)) - 1.0) / 2.0)
	while xp_for_level(n + 2) <= xp_now:
		n += 1
	while n > 0 and xp_for_level(n + 1) > xp_now:
		n -= 1
	return n + 1


## Total trader-item value of a bag (credits, value * count), counting what is mounted on its guns (#380), so mounting
## an attachment never lowers the extract XP.
static func bag_value(inv: Inventory) -> int:
	var v := 0
	if inv == null:
		return 0 # a raid with no inventory attached (tests)
	for s in inv.items():
		v += s.def.value * s.count + s.attachment_value()
	return v


## XP an extract is worth for a bag: 50 plus 10% of its value, rounded down.
static func extract_xp(inv: Inventory) -> int:
	return EXTRACT_XP + bag_value(inv) * EXTRACT_LOOT_PERCENT / 100


func level() -> int:
	return level_for_xp(xp)


## The level rewards are computed from: the real level, held at REWARD_MAX_LEVEL (#158).
func reward_level() -> int:
	return mini(level(), REWARD_MAX_LEVEL)


## XP into the current level and the XP the level needs.
func level_progress() -> Vector2i:
	var l := level()
	return Vector2i(xp - xp_for_level(l), XP_PER_LEVEL * l)


## Level a trader item unlocks at (an attachment's comes from Attachments.DEFS, #380).
static func unlock_level(item_id: StringName) -> int:
	var att := Attachments.entry(item_id)
	if not att.is_empty():
		return int(att.trader)
	return int(UNLOCK_LEVEL.get(item_id, 1))


## True when the reward level reaches `needed` (trader stock, workbench recipes). The one place that compares it.
func has_reward_level(needed: int) -> bool:
	return reward_level() >= needed


func is_unlocked(item_id: StringName) -> bool:
	return has_reward_level(unlock_level(item_id))


## Adds XP (never negative) and saves. Returns the levels gained.
func award_xp(amount: int) -> int:
	var before := level()
	xp = clampi(xp + clampi(amount, 0, MAX_XP), 0, MAX_XP)
	save()
	return level() - before


## Standing points with `faction` (Factions.Faction); 0 for an unknown faction (#720).
func standing_points(faction: int) -> int:
	return standing[faction] if faction >= 0 and faction < standing.size() else 0


## Standing tier (Factions.Tier) with `faction`, from its points via Standing.tier_for_points (#720).
func standing_tier(faction: int) -> int:
	return Standing.tier_for_points(standing_points(faction))


## Server-side only (#720): `faction` gains `gained` points (negative counts as 0) and its rival, if any, loses
## Standing.rival_loss(gained), floored at 0. Held to MAX_STANDING. Does not save (the caller saves); a client mirror
## and an unknown faction change nothing.
func add_standing(faction: int, gained: int) -> void:
	if read_only or faction < 0 or faction >= standing.size() or gained <= 0:
		return
	gained = mini(gained, MAX_STANDING)
	standing[faction] = mini(Standing.apply_gain(standing[faction], gained), MAX_STANDING)
	var rival := Factions.rival_of(faction)
	if rival >= 0:
		standing[rival] = Standing.apply_loss(standing[rival], Standing.rival_loss(gained))


## Server-side only (#738, part of #74): charges the docking fee for `place` (Places.Place) from `credits`, using the
## Free Trader tier via DockingFees.fee. Returns the credits charged (0 for a free dock), or -1 and charges nothing when
## credits are short or this is a read-only client mirror (the caller refuses the dock). Takes no client-supplied amount.
## Does not save (the caller saves).
func charge_dock_fee(place: int) -> int:
	if read_only:
		return -1
	var fee := DockingFees.fee(place, standing_tier(Factions.Faction.FREE_TRADERS))
	if fee > credits:
		return -1
	credits = maxi(0, credits - fee)
	return fee


## Server-side only (#739, part of #76): pays one completed contract to this player, solo path (a party is paid through
## ContractRewards.split). Looks up ContractRewards.base_reward(kind, target, bounty_amount); when it is ok, adds its
## credits and gives `faction` (Factions.Faction, the posting faction) its standing via add_standing, which applies the
## rival loss. Returns the reward dict {ok, credits, standing}. An unknown or post-EA kind, a KILL with an unknown target,
## an unknown faction or a read-only client mirror changes nothing and returns ok: false. Does not save (the caller saves).
func apply_contract_reward(kind: int, faction: int, target: StringName = &"", bounty_amount: int = 0) -> Dictionary:
	var none := {"ok": false, "credits": 0, "standing": 0}
	if read_only or faction < 0 or faction >= standing.size():
		return none
	var reward := ContractRewards.base_reward(kind, target, bounty_amount)
	if not reward.get("ok", false):
		return none
	credits += int(reward.credits)
	add_standing(faction, int(reward.standing))
	return reward


## Successful extracts from derelict `id` (#414).
func extract_count(id: StringName) -> int:
	return int(extracts.get(str(id), 0))


## Extract: everything in the raid inventory and the pouch goes to the stash. What does not fit stays in the loadout/pouch
## and sets `overflow_pending` (#689): the raid result screen reconciles it (keep_overflow / discard_item / settle_overflow)
## before the player can go on. `dock_id` is the derelict the raid was started from (#414): its extract count goes up by 1;
## empty (guided or debug start) counts nowhere.
func apply_extract(raid_inventory: Inventory = null, dock_id: StringName = &"") -> void:
	_adopt(raid_inventory)
	if dock_id != &"":
		extracts[str(dock_id)] = extract_count(dock_id) + 1
	raid_in_progress = false
	_move_all(loadout, stash)
	_move_all(pouch, stash)
	overflow_pending = not overflow_items().is_empty()
	save()


## The stacks an extract could not fit into the stash (loadout, then pouch); empty when nothing is pending (#689).
func overflow_items() -> Array[ItemStack]:
	var out := loadout.items()
	out.append_array(pouch.items())
	return out


## Reconcile step: take one overflow stack into the stash (it fits as a whole, or nothing changes). Saves. False when no
## overflow is pending, the stack is not an overflow stack, or the stash has no room for it.
func keep_overflow(stack: ItemStack) -> bool:
	if not overflow_pending or stack == null or (stack.owner_inventory != loadout and stack.owner_inventory != pouch):
		return false
	var before := stack.count
	var placed := stash.auto_place(stack)
	if not placed and stack.count == before:
		return false # nothing moved
	_finish_overflow_step()
	return placed


## Reconcile step: leave one stack behind for good, from the stash (to make room) or the overflow. Saves. False when no
## overflow is pending or the stack is in neither.
func discard_item(stack: ItemStack) -> bool:
	if not overflow_pending or stack == null:
		return false
	var src := stack.owner_inventory
	if src != stash and src != loadout and src != pouch:
		return false
	src.remove(stack)
	_finish_overflow_step()
	return true


## Reconcile step: leave every remaining overflow stack behind. Returns how many were dropped. Saves.
func settle_overflow() -> int:
	if not overflow_pending:
		return 0 # the loadout and pouch are the player's own kit unless an extract overflowed
	var n := 0
	for s in overflow_items():
		s.owner_inventory.remove(s)
		n += 1
	overflow_pending = false
	save()
	return n


func _finish_overflow_step() -> void:
	if overflow_items().is_empty():
		overflow_pending = false
	save()


## Death or MIA: the loadout is lost, the pouch is kept.
func apply_death(raid_inventory: Inventory = null) -> void:
	_adopt(raid_inventory)
	raid_in_progress = false
	for s in loadout.items():
		loadout.remove(s)
	armor.clear()
	_sync_loadout_rows()
	save()


## D1: an extract from a raid started at a derelict. The bag goes into the ship's hold (leftovers stay in the bag), the
## pouch goes to the stash as usual. `dock_id` counts the extract like apply_extract.
func apply_extract_to_hold(raid_inventory: Inventory = null, dock_id: StringName = &"") -> void:
	_adopt(raid_inventory)
	if dock_id != &"":
		extracts[str(dock_id)] = extract_count(dock_id) + 1
	raid_in_progress = false
	_move_all(loadout, hold)
	_move_all(pouch, stash)
	save()


## Docking at the hub: the hold unloads into the stash (leftovers stay in the hold). Does not save.
func unload_hold() -> void:
	_move_all(hold, stash)


## A won boarding (D1): the bag, with anything looted from the boarders, joins the hold; the pouch goes to the stash.
func apply_boarding_win(raid_inventory: Inventory = null) -> void:
	_adopt(raid_inventory)
	_move_all(loadout, hold)
	_move_all(pouch, stash)
	raid_in_progress = false
	boarding_in_progress = false
	save()


## A lost boarding: the on-foot kit is lost like a death (D2, the pouch is kept), half the hold is taken (D7), the rest
## unloads into the stash, and the ship is back at the hub with a full hull. One save. Returns the hold stacks lost.
func apply_boarding_loss(raid_inventory: Inventory = null, rng: RandomNumberGenerator = null) -> Array[ItemStack]:
	_adopt(raid_inventory)
	for s in loadout.items():
		loadout.remove(s)
	armor.clear()
	_sync_loadout_rows()
	if rng == null:
		rng = RandomNumberGenerator.new()
		rng.randomize()
	var lost := Boarding.hold_loss(hold, Boarding.HOLD_LOSS_FRACTION, rng)
	unload_hold()
	write_ship(hub_ship_dict())
	raid_in_progress = false
	boarding_in_progress = false
	save()
	return lost


## D4: the ship was destroyed. The hold is emptied (its cargo is gone), the loadout is kept, and `ship_dict` (the
## respawn at the hub) is written. One save.
func lose_ship(ship_dict: Dictionary) -> void:
	for s in hold.items():
		hold.remove(s)
	write_ship(ship_dict)
	save()


## A boarding starts: the ship at the boarding spot plus both in-progress flags in one save, so a crash in between
## resolves as a lost boarding.
func mark_boarding_started(ship_dict: Dictionary) -> void:
	write_ship(ship_dict)
	raid_in_progress = true
	boarding_in_progress = true
	save()


## Writes the saved ship and the overworld's in-memory snapshot together (SpaceMap reads the snapshot first).
func write_ship(ship_dict: Dictionary) -> void:
	ship = ship_dict
	ShipState.snapshot = ship_dict.duplicate()


## The ship parked at the hub undock point with a full shield and hull; fuel and waypoint are kept.
func hub_ship_dict() -> Dictionary:
	var at := Sector.dock_by_id(Sector.HUB).position + Sector.UNDOCK_OFFSET
	var d := ship.duplicate()
	d["x"] = at.x
	d["y"] = at.y
	d["heading"] = 0.0
	d["last_dock"] = String(Sector.HUB)
	d["shield"] = float(ShipData.starter()["shield"])
	d["hull"] = float(ShipData.starter()["hull"])
	if not d.has("fuel"):
		d["fuel"] = ShipState.MAX_FUEL
	return d


## Marks a raid as started and saves, so quitting mid-raid can be resolved as a death on the next launch.
func mark_raid_started() -> void:
	raid_in_progress = true
	save()


## The stash-screen notice for hold stacks pirates took in a lost boarding; Main and resolve_abandoned_raid share it (#631).
static func hold_loss_notice(lost: Array) -> String:
	var names: Array[String] = []
	for s in lost:
		names.append(s.def.name)
	return "Pirates took from your hold: %s" % ", ".join(names)


## Next-launch check: a raid still marked in progress was quit, so it counts as a death (loadout lost,
## pouch kept). Returns true if one was resolved.
func resolve_abandoned_raid() -> bool:
	settle_overflow() # an extract's reconcile never finished (quit, disconnect): what did not fit is left behind (#689)
	abandoned_loss = []
	abandoned_hold_loss = []
	if boarding_in_progress: # quitting mid-boarding is a lost boarding, never a dodge (#161)
		var kit := loadout.items()
		kit.append_array(armor.pieces())
		abandoned_loss = kit
		var lost := apply_boarding_loss(null, null)
		abandoned_loss.append_array(lost)
		abandoned_hold_loss = lost
		return true
	if not raid_in_progress:
		return false
	abandoned_loss = loadout.items()
	abandoned_loss.append_array(armor.pieces())
	apply_death()
	return true


## Seconds until the next scav kit can be issued; 0 when ready. `now` < 0 reads the profile's clock.
func scav_seconds_left(now := -1.0) -> float:
	if now < 0.0:
		now = float(now_fn.call())
	# Self-heal (#522): a stored deadline further out than one cooldown (a bad value, or a clock set back) is pulled in to
	# now + SCAV_COOLDOWN, so it costs at most one cooldown from now and then expires. Clamping only the result would
	# return the cap forever.
	if scav_ready_at > now + SCAV_COOLDOWN:
		scav_ready_at = now + SCAV_COOLDOWN
	return maxf(0.0, scav_ready_at - now)


## Credits the trader charges for the cheapest gun, read from the buy table (#419).
static func cheapest_gun_price() -> int:
	var best := 0
	for id in GUN_IDS:
		if TRADER_STOCK.has(id):
			var price := buy_price(id)
			if price > 0 and (best == 0 or price < best):
				best = price
	return best


## True when no gun is in the loadout or stash and credits are under the cheapest gun (#419, Q85b): a "truly broke" player.
func is_broke() -> bool:
	return not _holds_gun() and credits < cheapest_gun_price()


## True when the loadout (what a raid starts with) holds a gun (#336).
func loadout_has_gun() -> bool:
	for s in loadout.items():
		if GUN_IDS.has(s.def.id):
			return true
	return false


func _holds_gun() -> bool:
	for inv in [loadout, stash]:
		for s in inv.items():
			if GUN_IDS.has(s.def.id):
				return true
	return false


## Called when a raid starts: issues a scav kit (ScavKits) only to a broke player (is_broke) once the cooldown has run
## out (#419); the first raid of a new profile (the guided one, tutorial not done) ignores the cooldown. `seed_value` picks the kit
## (default: the clock, never the global RNG). A kit that does not fit changes nothing. Returns true if issued.
func begin_raid(seed_value := -1) -> bool:
	free_kit_issued = false
	scav_kit_name = ""
	scav_start_notice_pending = true # the raid HUD shows the kit line once, for this raid start only (#336)
	var now := float(now_fn.call())
	var kit_index := ScavKits.pick_index(int(now) if seed_value < 0 else seed_value)
	if not can_issue_scav_kit(now, kit_index):
		save()
		return false
	for s in ScavKits.stacks(kit_index):
		loadout.auto_place(s) # fits: can_issue_scav_kit dry-ran the same placement
	free_kit_issued = true
	scav_ready_at = now + SCAV_COOLDOWN
	scav_kit_name = String(ScavKits.KITS[kit_index]["name"])
	save()
	return true


## The single scav issue rule (#419, #335), used by begin_raid and the stash line so they cannot drift: no gun held, the
## player broke (the guided first raid, tutorial not done, ignores credits and the cooldown), the cooldown clear, and the
## kit fits the loadout. `kit_index` -1 asks "would any kit the seed could pick fit" (every kit must fit).
func can_issue_scav_kit(now := -1.0, kit_index := -1) -> bool:
	if _holds_gun():
		return false
	if tutorial_done and (credits >= cheapest_gun_price() or scav_seconds_left(now) > 0.0):
		return false
	for i in ScavKits.KITS.size() if kit_index < 0 else 0:
		if not _kit_fits(i):
			return false
	return kit_index < 0 or _kit_fits(kit_index)


## Dry run of a kit's placement on a scratch copy of the loadout (nothing real changes).
func _kit_fits(index: int) -> bool:
	var scratch := Inventory.new(loadout.width, loadout.height)
	for it in loadout.items():
		scratch.place(ItemStack.new(it.def, it.count), it.pos, it.rotated)
	for s in ScavKits.stacks(index):
		if not scratch.auto_place(s):
			return false
	return true


## True once per begin_raid: the raid HUD calls it to show the scav line for that raid start only.
func take_scav_start_notice() -> bool:
	var pending := scav_start_notice_pending
	scav_start_notice_pending = false
	return pending


## `home`, or the stash when it is null: the grid beside the loadout (#777).
func _home(home: Inventory) -> Inventory:
	return stash if home == null else home


## Quick-move for the stash screen and the ship inventory. `home` is the grid beside the loadout: the stash (null), or
## the hold in space (#777). Plain: home <-> loadout (pouch -> home). Shift: into the pouch (out of the pouch -> home).
## Returns true if the whole stack moved.
func quick_move(stack: ItemStack, to_pouch := false, home: Inventory = null) -> bool:
	var base := _home(home)
	var src := stack.owner_inventory
	if not to_pouch and src != pouch and ArmorSet.fits(stack):
		return wear_armor(stack, base)
	var dst: Inventory
	if src == pouch:
		dst = base
	elif to_pouch:
		dst = pouch
	else:
		dst = loadout if src == base else base
	if src == null or dst.auto_place(stack):
		save()
		return src != null
	save()
	return false


## Credits the trader pays for a stack: 40% of its total value, rounded down once per stack (#100). Worn gear (#99) pays
## in proportion to its durability over the item's original max. A fitted gun (#687) also pays each mounted attachment at
## its own 40% (rounded down per attachment); attachments never wear.
static func sell_price(stack: ItemStack) -> int:
	if stack.scav: # #420: scav issue sells for nothing
		return 0
	if RegionalGoods.GOODS.has(stack.def.id): # #721: trade goods are priced by RegionalGoods, not the 40% floor
		return 0
	var total := stack.def.value * stack.count * SELL_PERCENT / 100 # rounded down once for the whole stack (#100)
	if stack.def.has_durability(): # worn items sell for less (#99)
		total = floori(total * float(stack.durability) / stack.def.max_durability)
	for d: ItemDef in stack.attachments.values():
		total += d.value * SELL_PERCENT / 100
	return total


## Repairs (#99). Cost: missing / current max x 40% of the item's value, at least 5 credits; 0 = nothing to repair.
const REPAIR_PERCENT := 40
const REPAIR_MIN_COST := 5
## Each repair lowers max durability by this fraction of the original max, never below MAX_DURABILITY_FLOOR of it.
const REPAIR_MAX_LOSS := 0.05
const MAX_DURABILITY_FLOOR := 0.5


static func repair_cost(stack: ItemStack) -> int:
	if not stack.def.has_durability() or stack.max_durability <= 0.0 or stack.durability >= stack.max_durability:
		return 0
	var missing := stack.max_durability - stack.durability
	return maxi(ceili(missing / stack.max_durability * REPAIR_PERCENT / 100.0 * stack.def.value), REPAIR_MIN_COST)


## Repairs a stash item back to its current max, then lowers that max. Returns the credits paid; 0, with no change,
## for an item not in the stash, one with nothing to repair, or too few credits.
func repair(stack: ItemStack) -> int:
	if stack.owner_inventory != stash:
		return 0
	var cost := repair_cost(stack)
	if cost <= 0 or credits < cost:
		return 0
	var original := stack.def.max_durability
	stack.max_durability = maxf(stack.max_durability - original * REPAIR_MAX_LOSS, original * MAX_DURABILITY_FLOOR)
	stack.durability = stack.max_durability
	credits -= cost
	save()
	return cost


## Units in one bought stack: ammo is a full stack, everything else a single item.
static func buy_count(def: ItemDef) -> int:
	return def.max_stack if def.id == &"ammo" else 1


## Credits the trader charges for one bought stack: full value per unit.
static func buy_price(item_id: StringName) -> int:
	var def := ItemRegistry.get_def(item_id)
	return 0 if def == null else def.value * buy_count(def)


## Sells a whole stack from the stash or the pouch. Returns the credits paid, 0 (and no change) if the stack is
## not in either. A gun's mounted attachments are sold with it (#687).
func sell(stack: ItemStack) -> int:
	var src := stack.owner_inventory
	if src == null or (src != stash and src != pouch) or RegionalGoods.GOODS.has(stack.def.id): # trade goods stay put (#721)
		return 0
	var price := sell_price(stack)
	src.remove(stack)
	credits += price
	save()
	return price


## Buys one stock item into the stash. False, with no change, for an item not in stock, still locked by level, too few credits or no room.
func buy(item_id: StringName) -> bool:
	if not TRADER_STOCK.has(item_id) or not is_unlocked(item_id):
		return false
	var def := ItemRegistry.get_def(item_id)
	var price := buy_price(item_id)
	if def == null or credits < price:
		return false
	var bought := ItemStack.new(def, buy_count(def))
	# auto_place tops up stacks before it fails, so only call it once the whole stack is known to fit.
	var merge_room := 0
	for s in stash.items():
		if s.def == def:
			merge_room += s.space_left()
	if merge_room < bought.count and stash.find_fit(bought).is_empty():
		return false
	if not stash.auto_place(bought):
		return false
	credits -= price
	save()
	return true


# --- weapon attachments (#380) ------------------------------------------------
# Out of a raid, mounting and removing are instant (the 3 s swap is a raid rule: Player.start_attach). Not networked:
# like crafting and salvage, a client mirror never calls these (read_only refuses).

## Mounts attachment `att` on `gun` in the slot it is made for. Both must be in this profile's stash, hold, loadout or pouch.
## An attachment already in that slot comes off into the grid `att` came from (its cell is free now). Saves. False,
## with no change, for a slot the gun lacks (a pistol takes no optic), anything outside these grids, or a client mirror.
func attach(gun: ItemStack, att: ItemStack) -> bool:
	if read_only or gun == null or att == null or att.def == null or not _is_mine(gun) or not _is_mine(att):
		return false
	if Attachments.attach(gun, att, att.def.attach_slot, att.owner_inventory) != Attachments.OK:
		return false
	save()
	return true


## Removes whatever is in `slot` on `gun` (a stack in the stash, hold, loadout or pouch). It goes to the gun's own grid,
## else `home` (null = the stash); an extended mag's spare rounds go with it. Saves. False, with no change, for an empty
## slot, no room in either grid, a gun outside these grids, or a client mirror.
func detach(gun: ItemStack, slot: StringName, home: Inventory = null) -> bool:
	if read_only or gun == null or not _is_mine(gun):
		return false
	for dest in [gun.owner_inventory, _home(home)]:
		if Attachments.detach(gun, slot, dest) == Attachments.OK:
			save()
			return true
	return false


## True when `stack` is in this profile's stash, hold, loadout or pouch.
func _is_mine(stack: ItemStack) -> bool:
	var inv := stack.owner_inventory
	return inv != null and (inv == stash or inv == hold or inv == loadout or inv == pouch)


## The raid's inventory becomes the loadout; any previous loadout contents go to the stash first.
func _adopt(raid_inventory: Inventory) -> void:
	if raid_inventory == null or raid_inventory == loadout:
		return
	_move_all(loadout, stash)
	loadout = raid_inventory


static func _move_all(from: Inventory, to: Inventory) -> void:
	for s in from.items():
		to.auto_place(s)


static func _write_grid(inv: Inventory) -> Array:
	var out := []
	for s in inv.items():
		out.append(write_row(s))
	return out


## One stack as its saved row.
static func write_row(s: ItemStack) -> Dictionary:
	var row := {"id": str(s.def.id), "count": s.count, "x": s.pos.x, "y": s.pos.y, "rot": s.rotated}
	_write_armor_fields(s, row)
	_write_attachments(s, row)
	if s.scav:
		row["scav"] = true # only when true: older saves load unmarked, no version bump (#420)
	return row


static func _read_grid(inv: Inventory, rows) -> bool:
	if typeof(rows) != TYPE_ARRAY:
		return false
	for r in rows:
		if typeof(r) != TYPE_DICTIONARY:
			return false
		var def := ItemRegistry.get_def(StringName(str(r.get("id", ""))))
		if def == null:
			continue # item removed from the game: drop it
		var s := ItemStack.new(def, _read_int(r.get("count"), 1))
		if not s.is_valid():
			continue
		_read_armor_fields(s, r)
		_read_attachments(s, r)
		s.scav = r.get("scav", false) == true
		var pos := Vector2i(_read_int(r.get("x"), -1), _read_int(r.get("y"), -1))
		if not inv.place(s, pos, bool(r.get("rot", false))):
			inv.auto_place(s)
	return true


# --- armor (#14) ----------------------------------------------------------

## Wears an armor piece from the stash, hold or loadout in its slot; a piece already there goes to where the new one
## came from (else `home`, null = the stash). False, with no change, for non-armor, no room for the old piece, or taking off a
## pockets chest whose bag row holds loot. An old piece that would hang into the pocket row being removed needs room in
## `home`, else the swap is refused (#777).
func wear_armor(stack: ItemStack, home: Inventory = null) -> bool:
	if not ArmorSet.fits(stack):
		return false
	var slot := stack.def.armor_slot
	var old := armor.piece(slot)
	if old != null and not _pocket_row_free_without(old):
		return false
	var base := _home(home)
	var src := stack.owner_inventory
	var at := stack.pos
	var turned := stack.rotated
	if src != null:
		src.remove(stack)
	if old != null:
		armor.take_off(slot)
		if not ((src != null and src.auto_place(old)) or base.auto_place(old)):
			return _undo_wear(old, stack, src, at, turned) # no room for the old piece
	armor.wear(stack)
	# A bag losing its pocket row evicts what hangs into it, and only `home` may take the old piece then.
	if old != null and old.owner_inventory == loadout and old.pos.y + old.footprint().y > loadout_rows() \
			and base.find_fit(old).is_empty():
		return _undo_wear(old, stack, src, at, turned)
	_sync_loadout_rows(home)
	save()
	return true


## A refused swap: `old` is worn again and `stack` is back where it was. Returns false for wear_armor to pass on.
func _undo_wear(old: ItemStack, stack: ItemStack, src: Inventory, at: Vector2i, turned: bool) -> bool:
	if old.owner_inventory != null:
		old.owner_inventory.remove(old)
	armor.wear(old)
	if src != null:
		src.place(stack, at, turned)
	return false


## Takes the piece off `slot` into `home` (null = the stash). False if the slot is empty, that grid is full, or it is a
## pockets chest whose bag row still holds loot.
func take_off_armor(slot: StringName, home: Inventory = null) -> bool:
	var dest := _home(home)
	var s := armor.piece(slot)
	if s == null or not _pocket_row_free_without(s) or dest.find_fit(s).is_empty():
		return false
	armor.take_off(slot)
	dest.auto_place(s)
	_sync_loadout_rows(home)
	save()
	return true


## Raid bag rows: LOADOUT_SIZE.y, plus ArmorSet.POCKET_ROWS while a pockets piece is worn.
func loadout_rows() -> int:
	return LOADOUT_SIZE.y + (ArmorSet.POCKET_ROWS if armor.has_perk(&"pockets") else 0)


## True if taking `piece` off leaves no loot outside the bag rows that remain.
func _pocket_row_free_without(piece: ItemStack) -> bool:
	if piece.perk != &"pockets":
		return true
	for s in loadout.items():
		if s.pos.y + s.footprint().y > LOADOUT_SIZE.y:
			return false
	return true


## A stack the shrinking bag evicts goes to `home` (null = the stash), else the pouch, else the stash.
func _sync_loadout_rows(home: Inventory = null) -> void:
	if loadout.height != loadout_rows():
		for s in loadout.resize(loadout.width, loadout_rows()):
			if not _home(home).auto_place(s) and not pouch.auto_place(s):
				stash.auto_place(s)


static func _write_armor(worn: ArmorSet) -> Dictionary:
	var out := {}
	for s in worn.pieces():
		var row := {"id": str(s.def.id)}
		_write_armor_fields(s, row)
		out[str(s.def.armor_slot)] = row
	return out


## Reads the worn pieces, then sizes the raid bag to match (before its grid is read, so a pocket row loads).
static func _read_armor(p: Profile, rows) -> bool:
	if typeof(rows) != TYPE_DICTIONARY:
		return false
	for slot in rows:
		var r = rows[slot]
		if typeof(r) != TYPE_DICTIONARY:
			return false
		var def := ItemRegistry.get_def(StringName(str(r.get("id", ""))))
		if def == null or def.armor_slot != StringName(str(slot)):
			continue # removed from the game, or no longer for this slot: drop it
		var s := ItemStack.new(def)
		_read_armor_fields(s, r)
		p.armor.wear(s)
	p._sync_loadout_rows()
	return true


## Perk (armor) and durability (armor and guns), only where the item has them (older files have none: no perk, full durability).
static func _write_armor_fields(s: ItemStack, row: Dictionary) -> void:
	if s.def.has_durability():
		if s.def.is_armor():
			row["perk"] = str(s.perk)
		row["dur"] = s.durability
		row["max_dur"] = s.max_durability


## A gun's mounted attachments (#380), as "att": ids in slot order; written only when something is mounted.
static func _write_attachments(s: ItemStack, row: Dictionary) -> void:
	if s.attachments.is_empty():
		return
	var ids := []
	for slot in Attachments.SLOTS:
		var d := Attachments.mounted(s, slot)
		if d != null:
			ids.append(str(d.id))
	row["att"] = ids


## Reads "att" (missing in older saves = nothing mounted, no version bump). An id that is unknown, not an attachment,
## for a slot this gun lacks, or for a slot already filled is dropped.
static func _read_attachments(s: ItemStack, row: Dictionary) -> void:
	var ids = row.get("att", [])
	if typeof(ids) != TYPE_ARRAY:
		return
	for id in ids:
		var d := ItemRegistry.get_def(StringName(str(id)))
		if d == null or not Attachments.fits(s, d, d.attach_slot) or s.attachments.has(d.attach_slot):
			continue
		s.attachments[d.attach_slot] = d


static func _read_armor_fields(s: ItemStack, row: Dictionary) -> void:
	if not s.def.has_durability():
		return
	s.perk = StringName(str(row.get("perk", "")))
	var max_dur := _read_float(row.get("max_dur"), s.def.max_durability)
	if max_dur <= 0.0 or max_dur > s.def.max_durability:
		max_dur = s.def.max_durability # invalid or above the item's own max (#522)
	s.max_durability = max_dur
	s.durability = clampf(_read_float(row.get("dur"), max_dur), 0.0, max_dur)
