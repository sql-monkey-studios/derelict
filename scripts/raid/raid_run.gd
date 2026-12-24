class_name RaidRun
extends RefCounted
## One avatar's run in a shared Raid (#260): its extract progress, outcome, kills, XP and body drop. The Raid owns
## what every avatar shares (the clock, zones, power switch, events and smuggler) and ticks each run; a run decides
## only its own avatar's result, and its RaidStats is that result value (outcome, exit, inventory, XP, kills, killer).
## Decided here in the simulation, never by the player node, so the server can hold one run per avatar.

## The run has ended; read the result from `stats`.
signal ended(run: RaidRun)

## The avatar this run belongs to.
var player: Player
## True for this machine's own player (Main's one run): it drives the zone's progress bar and the extract ticks, and
## the Raid shows the summary when it ends. Other runs are decided the same way, silently.
var local := false
var extract_progress := 0.0 # seconds stood in the current zone
var current_zone: ExtractZone
var outcome := Raid.Outcome.NONE
var extracted_at := ""
var extracted_kind := ""
## XP decided here, in the simulation (#53): kills so far, then the total once the run ends.
var kill_xp := 0
## Kills so far, from the stats (the summary breaks them down by type).
var kills: int:
	get:
		return stats.total_kills()
var xp_earned := 0
## Levels the profile gains from xp_earned (local run only: the only profile this machine knows).
var levels_gained := 0
var level_after := 1
## The result value (#139): what this run was worth.
var stats := RaidStats.new()
## False on the dedicated server (#268): NetServer leaves the body itself (Q18: the hand released first, the pouch
## kept), so the run only records the death.
var drops_body := true
## True on the server for a disconnected avatar (#268, Q23) or one whose peer has sent no input for a while (#819): it
## makes no extract progress. Always false offline.
var progress_frozen := false
## The raid clock when a server avatar's run joined (#802, plan 81 L8 and C4.6): its elapsed time counts from there. Set
## by Raid.add_run alone, never by setup: offline, setup runs before the generated map raises the clock to BOSS_DURATION.
## Negative: the run counts from the raid's start.
var joined_time_left := -1.0

var _raid: Raid
var _level: Level


func setup(raid: Raid, level: Level, p_player: Player) -> void:
	_raid = raid
	_level = level
	player = p_player
	player.damaged.connect(_on_damaged)
	player.died.connect(_on_died)


func is_over() -> bool:
	return outcome != Raid.Outcome.NONE


func extract_fraction() -> float:
	var need := _raid.extract_time if current_zone == null else current_zone.extract_seconds(_raid.extract_time)
	return 1.0 if need <= 0.0 else clampf(extract_progress / need, 0.0, 1.0)


## A mob this avatar killed: tally it and its XP.
func register_kill(xp: int, mob: Node = null) -> void:
	if is_over():
		return
	stats.record_kill(mob)
	kill_xp += xp


## One raid tick with time still on the clock: extract progress in an open zone holding this avatar.
func tick(delta: float) -> void:
	if is_over() or not is_instance_valid(player): # an avatar freed mid-raid makes no progress; the clock ends it MIA
		return
	if progress_frozen:
		if current_zone != null or extract_progress > 0.0:
			_reset_progress()
			current_zone = null
		return
	var zone := _zone_with_player()
	if zone != current_zone:
		_reset_progress()
		current_zone = zone
	if current_zone == null:
		return
	var was := extract_progress
	var need := current_zone.extract_seconds(_raid.extract_time) # 0 for the paid smuggler (#310)
	extract_progress += delta
	if local and floorf(extract_progress) > floorf(was) and extract_progress < need:
		Sfx.play(&"extract_tick")
	if local:
		current_zone.progress = extract_fraction()
	if extract_progress >= need:
		extracted_at = current_zone.zone_name
		extracted_kind = current_zone.kind
		if extracted_kind == "oneshot":
			current_zone.seal()
		end(Raid.Outcome.EXTRACTED)


## Resolves the run once and fills its RaidStats; later calls do nothing.
func end(o: Raid.Outcome) -> void:
	if is_over():
		return
	outcome = o
	stats.boarding = _raid.boarding
	HitchLog.note("raid end %d" % o)
	_settle_xp()
	var from := _raid.raid_duration if joined_time_left < 0.0 else joined_time_left # a late joiner's run: from its join
	stats.elapsed = from - _raid.time_left # exact (MIA is all of it); the debug short timer shortens it
	if o == Raid.Outcome.EXTRACTED:
		stats.record_items(_bag_stacks())
		stats.record_exit(extracted_at, extracted_kind, _raid.time_left)
	elif o == Raid.Outcome.MIA:
		stats.record_items(_lost_stacks())
	stats.event_line = _raid.events.result_text() if _raid.events != null else ""
	stats.inventory = player.inventory if is_instance_valid(player) else null
	stats.finish(o, xp_earned, levels_gained, level_after)
	ended.emit(self)


func _zone_with_player() -> ExtractZone:
	for z in _raid.zones:
		if z.is_open and z.has_player(player):
			return z
	return null


func _reset_progress() -> void:
	extract_progress = 0.0
	if local and current_zone != null:
		current_zone.progress = 0.0


func _on_damaged(amount: float) -> void:
	if is_over():
		return # a finished run's result is frozen, even if its avatar is still standing in the level
	stats.record_damage(amount)
	if current_zone != null and extract_progress > 0.0:
		_reset_progress()


## Death wins over a same-frame timer expiry; end resolves the outcome once.
func _on_died() -> void:
	if is_over():
		return
	var src := player.last_damage_source
	stats.record_death(src if is_instance_valid(src) else null)
	stats.record_items(_lost_stacks()) # read before the body strips it
	if drops_body:
		_drop_body()
	end(Raid.Outcome.KIA)


## Server (#268, the Q23 record): a disconnected avatar still standing in the raid when the clock runs out counts as
## dead: KIA (not MIA), with what it carried and wore lost, and DISCONNECTED as its cause. No body: the raid is over.
func end_disconnected() -> void:
	if is_over():
		return
	stats.killer = RaidStats.DISCONNECTED
	stats.record_items(_lost_stacks())
	end(Raid.Outcome.KIA)


## The stacks in the raid inventory (empty with none).
func _bag_stacks() -> Array[ItemStack]:
	var out: Array[ItemStack] = []
	if is_instance_valid(player) and player.inventory != null:
		out.append_array(player.inventory.items())
	return out


## What death or MIA costs: the raid inventory plus worn armor (the pouch is kept).
func _lost_stacks() -> Array[ItemStack]:
	var out := _bag_stacks()
	if is_instance_valid(player) and player.armor != null:
		out.append_array(player.armor.pieces())
	return out


## The dead avatar's raid inventory (not the pouch) stays in the level as a lootable body (#5).
func _drop_body() -> void:
	var body := LootContainer.player_body(player.inventory)
	_strip_armor_into(body)
	_level.add_child(body)
	body.global_position = player.global_position


## Worn armor comes off into the body (#14): death drops everything you wore, like the bag. The body grows rows
## if a piece doesn't fit, so nothing is lost.
func _strip_armor_into(body: LootContainer) -> void:
	if player.armor == null:
		return
	for slot in ArmorSet.SLOTS:
		var s := player.armor.take_off(slot)
		if s == null:
			continue
		if body.inventory == null:
			body.inventory = Inventory.new(10, 6)
		while not body.inventory.auto_place(s):
			body.inventory.resize(body.inventory.width, body.inventory.height + 1)


## Kill XP always counts (death included); an extract adds 50 + 10% of the bag's value. The profile applies it.
## Only the local run reads the profile for the level-up; another avatar's profile is not known here.
func _settle_xp() -> void:
	xp_earned = kill_xp
	if outcome == Raid.Outcome.EXTRACTED and not _raid.boarding: # a boarding win pays kill XP only
		xp_earned += Profile.extract_xp(player.inventory)
	if not local:
		return
	var profile := Profile.get_current()
	var before := Profile.level_for_xp(profile.xp)
	level_after = Profile.level_for_xp(profile.xp + xp_earned)
	levels_gained = level_after - before
