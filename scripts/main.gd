class_name Main
extends Node2D
## Test level wiring: places the player and the mobs (#6) at the level's spawns,
## sets camera limits and hooks shot shake. Dead mobs stay down as bodies.

@onready var level: Level = $Level
@onready var player: Player = $Player
@onready var camera: GameCamera = $GameCamera
## The infested captain in its lair (#34); null on a map with no lair.
var captain: Captain
## True when this is the profile's guided first raid (#103): a fixed lit 3x2 map, 2 weak gunners and tutorial prompts.
var guided := false
## The raid's stalker (#141); null in most raids.
var stalker: Stalker
## True when this raid is a boarding (#161): the shuttle interior with 2-4 pirate boarders. Cached at the start; the
## outcome is applied from it, never from Boarding.pending (finished before the next frame).
var boarding := false


## Runs before the children are ready: the level is assembled (#35) from a fresh seed, avoiding last raid's rooms,
## or, while the profile's tutorial is pending, as the fixed guided map (#103).
func _enter_tree() -> void:
	var lv := get_node("Level") as Level
	if Boarding.active(): # before the guided check: a replayed tutorial never turns a boarding into the guided map
		boarding = true
		Boarding.configure(lv)
		return
	guided = GuidedRaid.wanted(Profile.current)
	if guided:
		GuidedRaid.configure(lv)
		return
	lv.layout_seed = randi()
	lv.avoid_rooms = RoomHistory.last()


func _ready() -> void:
	if not guided and not boarding: # neither the guided map nor the shuttle counts as last raid's rooms
		RoomHistory.remember(level.room_ids) # saved with the profile by mark_raid_started below
	# Carried kg drives player.weight. After the stash screen, the profile's loadout is the raid inventory.
	player.inventory = Profile.current.loadout if Profile.current != null else Inventory.new()
	if Profile.current != null and not boarding: # a boarding was marked started, with the ship, by the space map
		Profile.current.mark_raid_started() # quitting from here counts as a death (resolved by Boot)
	Sfx.watch_inventory(player.inventory)
	# Worn armor (#14) goes into the raid with the bag; ears widen what you hear.
	player.armor = Profile.current.armor if Profile.current != null else ArmorSet.new()
	Sfx.set_audible_range(player.audible_range())
	var carried := raid_guns(player.inventory)
	if not carried.is_empty():
		player.equip(carried) # guns brought from the stash are the ones you fight with
	# Guns gained or lost mid-raid are equipped or dropped right away (#47).
	player.inventory.changed.connect(func() -> void: player.sync_guns(raid_guns(player.inventory)))
	Sfx.load_settings()
	CombatFeedback.load_settings()
	Ambience.load_settings()
	player.global_position = level.player_spawn
	var r := level.world_rect()
	camera.apply_limits(r)
	camera.global_position = player.global_position
	player.shot_fired.connect(func(_dir: Vector2) -> void: CombatFeedback.shake(camera, 1.2))
	CombatFeedback.watch_player(player, camera)
	level.loot_seed = randi() # a fresh roll of crate and body loot every raid
	if guided:
		GuidedRaid.trim(level)
	_spawn_mobs()
	HitchLog.note("spawn crates/doors")
	# Loot (#5): crates, E to open the nearest container, the loot panel in the HUD.
	var looting := Looting.new()
	looting.name = "Looting"
	looting.setup(player)
	looting.pouch = Profile.current.pouch if Profile.current != null else null # no profile: no pouch section
	add_child(looting)
	looting.spawn_crates(level)
	looting.spawn_vault_crates(level)
	VaultDoor.spawn(level)
	Door.spawn_all(level) # #45: doors at room boundaries; E toggles them through Looting
	# Line-of-sight fog, built in code so main.tscn is untouched.
	var fog := FogOfWar.new()
	fog.setup(level, player, camera)
	add_child(fog)
	($Raid as Raid).fog = fog # #98: hidden extracts are revealed by what the fog has seen
	# Dark raid (#61): world tint + emergency lights, and the player's flashlight. Fog still decides visibility.
	if Profile.current != null:
		player.battery.charge = Profile.current.battery_charge # #143: the charge carries over between raids
	var tint := Darkness.apply(self, level)
	if tint != null:
		var budget := ShadowBudget.new() # #121: only the nearest emergency lights keep shadows
		budget.name = "ShadowBudget"
		budget.setup(tint.get_meta("lights"), player)
		add_child(budget)
		player.add_child(Flashlight.new())
		Headlamp.attach(player, level) # headlamp perk (#14)
		# Raid atmosphere (#54): drone, eerie one-shots, flickering emergency lights.
		var ambience := Ambience.new()
		ambience.name = "Ambience"
		ambience.setup(level, player, tint.get_meta("lights"))
		add_child(ambience)
		var events := ($Raid as Raid).events
		if events != null:
			events.lights = tint.get_meta("lights")
			events.blackout_changed.connect(func(on: bool) -> void: ambience.blackout = on)
		if captain != null: # #34: the lair's lights die in the captain's phase 3
			var lair_lights := LairLights.new()
			lair_lights.setup(captain, tint.get_meta("lights"), level.lair_rect)
			add_child(lair_lights)
			if not guided: # #331: the captain fight's theme (the guided raid never plays it)
				var boss_music := BossMusic.new()
				boss_music.name = "BossMusic"
				boss_music.setup(captain, $Raid as Raid, ambience)
				add_child(boss_music)
	if stalker != null: # #141: its drone grows as it nears, and lights near it flicker
		var dread := StalkerDread.new()
		dread.name = "StalkerDread"
		dread.setup(stalker, player, tint.get_meta("lights") if tint != null else [], level.lair_rect)
		add_child(dread)
	# Minimap (#23) in the HUD, under the crosshair.
	($Raid as Raid).ended.connect(_on_raid_ended)
	if ($Raid as Raid).events != null:
		($Raid as Raid).events.surge_spawned.connect(_spawn_surge)
	var hud := $HUD
	var mm := Minimap.new()
	mm.setup(level, player, fog, $Raid as Raid)
	hud.add_child(mm)
	hud.move_child(mm, hud.get_node("Crosshair").get_index())
	var pause_menu := PauseMenu.new() # Esc menu (#108); the raid keeps running under it
	pause_menu.raid = $Raid as Raid
	add_child(pause_menu)
	var loot_panel := LootPanel.new()
	loot_panel.setup(looting, player)
	hud.add_child(loot_panel)
	hud.move_child(loot_panel, hud.get_node("Crosshair").get_index())
	if guided:
		var prompts := TutorialPrompts.new()
		prompts.name = "TutorialPrompts"
		prompts.setup(Profile.current, player, level, $Raid as Raid, looting)
		prompts.skipped.connect(($Raid as Raid).restart) # debug skip: straight into a normal raid
		add_child(prompts)


## Gun defs for the gun items in an inventory, in registry slot order (pistol, smg, rifle), one per type.
static func carried_guns(inv: Inventory) -> Array:
	var ids := {}
	for s in inv.items():
		ids[s.def.id] = true
	return GunRegistry.all().filter(func(g: GunDef) -> bool: return ids.has(g.id))


## Guns to fight with for this bag: the carried ones; debug builds with no gun in the bag keep all three.
static func raid_guns(inv: Inventory) -> Array:
	var carried := carried_guns(inv)
	if carried.is_empty() and DebugGate.on():
		return GunRegistry.all()
	return carried


## The level's roster through the shared spawner (#266: the dedicated server spawns the same one), then the captain
## (#34, every raid with a lair) and the stalker (#141, about 1 raid in 8).
func _spawn_mobs() -> void:
	HitchLog.note("spawn mobs %d" % (level.all_mob_spawns().size() - level.swarm_spawns.size() + level.swarm_sizes.reduce(func(a: int, b: int) -> int: return a + b, 0) + level.moth_spawns.size()))
	var spawned := MobSpawner.spawn_regular(self, level, _avatars(), guided)
	if boarding: # only the boarders (the level's only spawns); no captain, no stalker
		for m in spawned:
			if m is Scavenger:
				(m as Scavenger).pirate = true
		return
	captain = MobSpawner.spawn_captain(self, level, _avatars())
	stalker = MobSpawner.spawn_stalker(self, level, _avatars())


## Every avatar mobs may notice (#263), the multiplayer seam: offline the one local player (the server adds every
## peer's avatar, NetServer.add_peer).
func _avatars() -> Array[Player]:
	return [player]


## Infestation surge (#107): the extra crawlers the simulation placed.
func _spawn_surge(positions: Array) -> void:
	MobSpawner.spawn_surge(self, level, positions, _avatars())


## Persist the raid result, read from this machine's one run's RaidStats (#260): extract keeps the loot, death/MIA
## loses the loadout (pouch kept).
func _on_raid_ended(_outcome: Raid.Outcome) -> void:
	var held_looting := get_node_or_null("Looting") as Looting
	if held_looting != null:
		held_looting.release_hold() # a stack on the loot cursor is in no grid: put it back before the profile banks the bag (#179)
	var result := ($Raid as Raid).run.stats
	var profile := Profile.get_current()
	profile.battery_charge = player.battery.charge # saved by apply_extract / apply_death below (#143)
	if boarding:
		_apply_boarding(profile, result)
	elif result.is_extracted():
		if ShipState.raid_from_space: # D1: loot from a derelict raid rides home in the ship's hold
			profile.apply_extract_to_hold(result.inventory, ShipState.extract_dock(guided))
		else:
			profile.apply_extract(result.inventory, ShipState.extract_dock(guided)) # #414
	else:
		profile.apply_death(result.inventory)
	if guided:
		profile.finish_tutorial(true) # extract or death: back to normal raids
		var summary := ($Raid as Raid).summary
		if summary != null and not profile.tutorial_over_seen: # #692: once, on the result screen
			summary.add_tutorial_over_line()
			profile.mark_tutorial_over_seen()
	profile.award_xp(result.xp_gained) # decided by the run; the profile only banks it (#53)


## A finished boarding (#161). Won (the cockpit, or the boarders gave up): the bag joins the hold. Lost: the kit and
## half the hold are gone, the rest unloads and the ship is back at the hub (Profile does all of it, in one save).
## Boarding.finish() ends the branch, so the next derelict dock builds a normal raid.
func _apply_boarding(profile: Profile, result: RaidStats) -> void:
	if result.is_extracted():
		profile.apply_boarding_win(result.inventory)
	else:
		var lost := profile.apply_boarding_loss(result.inventory)
		if not lost.is_empty():
			ShipState.last_notice = Profile.hold_loss_notice(lost) # the stash screen shows it once
	Boarding.finish()
