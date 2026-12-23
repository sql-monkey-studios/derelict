extends SceneTree
## Headless flashlight battery tests (#143). Run: godot --headless --path . -s tests/test_battery.gd
## Real Player and Flashlight under the real physics loop; V goes through the Input singleton, spares through the real
## Inventory, save/load through Profile at a temp path. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const T := Level.TILE
const TMP := "user://test_battery_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	Profile.save_path = TMP
	_cleanup()
	root.get_node("/root/Debug").enabled = false
	test_drain_only_while_on()
	test_beam_scale()
	await test_player_drains_only_while_lit()
	await test_low_charge_fades_and_flickers()
	await test_empty_blocks_the_light()
	await test_swap_consumes_one_battery()
	await test_swap_refusals_and_debug()
	test_no_manual_swap_action()
	test_auto_swap_rules()
	test_battery_item()
	test_save_load()
	test_gauge()
	_cleanup()
	root.get_node("/root/Debug").enabled = OS.is_debug_build()
	print("battery tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	Sfx.sink = null
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func near(a: float, b: float, eps := 0.001) -> bool:
	return absf(a - b) <= eps


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func press(action: StringName) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	var up := InputEventAction.new()
	up.action = action
	up.pressed = false
	Input.parse_input_event(up)
	Input.flush_buffered_events()


func _cleanup() -> void:
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))


func battery_stack(n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(&"battery"), n)


## Player on the ground floor with a Flashlight and a bag holding `spares` batteries (one stack).
func make_world(spares: int, charge: float) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.level_path = NodePath("../Level")
	root_node.add_child(level)
	root_node.add_child(player)
	root.add_child(root_node)
	player.global_position = Vector2(6 * T + 8, 66 * T)
	var inv := Inventory.new(6, 6)
	if spares > 0:
		inv.auto_place(battery_stack(spares))
	player.inventory = inv
	player.battery.charge = charge
	var light := Flashlight.new()
	player.add_child(light)
	return {"root": root_node, "player": player, "inv": inv, "light": light}


func teardown(w: Dictionary) -> void:
	var r: Node = w.root
	r.get_parent().remove_child(r)
	r.free()
	Sfx.sink = null
	await frames(1)


func sounds(name: StringName) -> int:
	return (Sfx.sink as Array).filter(func(s: Dictionary) -> bool: return s.name == name).size()


# --- drain ------------------------------------------------------------------------

func test_drain_only_while_on() -> void:
	var b := FlashlightBattery.new()
	b.fitted = true
	b.tick(60.0, true, null)
	check(near(b.charge, 1.0 - 60.0 / LightTuning.BATTERY_LIFE_SEC), "60 s on drains 60/%d of a full charge (%.3f)" % [LightTuning.BATTERY_LIFE_SEC, b.charge])
	check(near(LightTuning.BATTERY_LIFE_SEC, 240.0, 30.0), "a full battery is about 4 minutes")
	var before := b.charge
	b.tick(60.0, false, null)
	check(b.charge == before, "off: no drain")
	var loose := FlashlightBattery.new()
	loose.tick(60.0, true, null)
	check(loose.charge == 1.0, "no flashlight carried (lit raid): no drain")
	var died := b.tick(10000.0, true, null)
	check(died and b.charge == 0.0 and b.is_empty(), "running dry reports it once and stops at 0")
	check(not b.tick(1.0, false, null), "off and empty: nothing to report")


func test_beam_scale() -> void:
	check(FlashlightBattery.beam_scale(1.0) == 1.0, "full charge: full beam")
	check(FlashlightBattery.beam_scale(LightTuning.BATTERY_LOW) == 1.0, "at the low threshold: still full")
	check(near(FlashlightBattery.beam_scale(LightTuning.BATTERY_LOW / 2.0), 0.8), "half way to empty: 80%")
	check(near(FlashlightBattery.beam_scale(0.0), 0.6), "empty: 60%")
	check(near(LightTuning.BATTERY_LOW, 0.2), "low below 20%")


func test_player_drains_only_while_lit() -> void:
	var w := make_world(0, 1.0)
	var p: Player = w.player
	await frames(2)
	check(p.battery.fitted, "the flashlight fits the player's battery")
	p.flashlight_on = true
	var c0 := p.battery.charge
	await frames(30)
	check(p.battery.charge < c0, "on: charge drains under the physics loop (%.5f < %.5f)" % [p.battery.charge, c0])
	p.flashlight_on = false
	var c1 := p.battery.charge
	await frames(30)
	check(p.battery.charge == c1, "off: charge holds")
	var lamp := Headlamp.new()
	p.add_child(lamp)
	await frames(30)
	check(p.battery.charge == c1, "a headlamp alone does not drain it")
	await teardown(w)


# --- fade and flicker --------------------------------------------------------------------

func test_low_charge_fades_and_flickers() -> void:
	var w := make_world(0, 1.0)
	var p: Player = w.player
	var light: Flashlight = w.light
	p.flashlight_on = false # beam_range() reads the charge only; with the light off, real frames under load can't drain it
	await process_frame
	check(near(light.beam_range(), LightTuning.FLASHLIGHT_RANGE, 0.5) and near(light.beam_energy(), LightTuning.FLASHLIGHT_ENERGY),
		"full: full range and energy")
	# Seed 143 is tuned to the current BATTERY_FLICKER_RATE/TIME and 600 frames: retuning them or changing the RNG
	# usage means re-checking that the flicker below still shows up (seen > 0) and stays occasional (seen < 300).
	# Fixed 60 fps steps and a seeded RNG: headless frame deltas are near zero, which would starve the flicker roll.
	light._rng.seed = 143
	var flick := false
	p.flashlight_on = true # the roll needs the light on; _process is stepped by hand, no real frame is awaited here
	for i in 600:
		light._process(1.0 / 60.0)
		flick = flick or light.flickering()
	check(not flick, "full: never flickers")
	p.flashlight_on = false
	p.battery.charge = 0.1
	await process_frame
	check(near(light.beam_range(), LightTuning.FLASHLIGHT_RANGE * 0.8, 0.5), "10%%: range fades to 80%% (%.1f)" % light.beam_range())
	p.battery.charge = 0.0001
	await process_frame
	check(light.beam_range() < LightTuning.FLASHLIGHT_RANGE * 0.61, "near empty: range near 60%% (%.1f)" % light.beam_range())
	# Reseed right before the roll: the real frames awaited above also consume draws, a load-dependent number of them.
	# The light stayed off since setup (no drain while awaiting frames); switch it on only for the flicker roll.
	p.flashlight_on = true
	light._rng.seed = 143
	light._flicker_left = 0.0
	var seen := 0
	for i in 600:
		p.battery.charge = 0.1
		light._process(1.0 / 60.0)
		if light.flickering():
			seen += 1
	check(seen > 0, "low: the beam flickers now and then (%d of 600 frames)" % seen)
	check(seen < 300, "low: the flicker is occasional, not constant (%d of 600)" % seen)
	await teardown(w)


# --- empty ----------------------------------------------------------------------------

func test_empty_blocks_the_light() -> void:
	var w := make_world(0, 0.00001)
	var p: Player = w.player
	var light: Flashlight = w.light
	Sfx.sink = []
	p.flashlight_on = true
	await frames(3)
	check(not p.flashlight_on, "running dry turns the flashlight off")
	await process_frame
	check(not light.is_lit(), "and the cone goes dark")
	Sfx.sink = []
	p.toggle_flashlight()
	check(not p.flashlight_on, "at 0 the flashlight won't turn on")
	check(sounds(&"empty_click") == 1 and sounds(&"flashlight_click") == 0, "an empty click plays instead")
	press(&"flashlight")
	await process_frame
	check(not p.flashlight_on, "V does nothing either")
	p.flashlight_on = true # a raid that starts on an empty battery: the light goes straight off
	await frames(2)
	check(not p.flashlight_on, "a light left on with an empty battery switches off")
	await teardown(w)


# --- swap -----------------------------------------------------------------------------

func test_swap_consumes_one_battery() -> void:
	var w := make_world(3, 0.1)
	var p: Player = w.player
	var inv: Inventory = w.inv
	Sfx.sink = []
	await frames(3)
	check(not p.battery.swapping, "#347: low (not empty) with a spare: nothing swaps by itself")
	p.battery.charge = 0.0 # the battery dies: the spare swaps in automatically
	await frames(2)
	check(p.battery.swapping, "#347: an empty battery with a spare in the bag starts a swap by itself")
	check(sounds(&"reload_start") == 1, "a swap starts with a click")
	await frames(30)
	check(p.battery.swapping and p.battery.charge < 0.01, "half a second in: still swapping, charge unchanged")
	check(p.battery.swap_progress > 0.3 and p.battery.swap_progress < 0.7, "progress mid-swap (%.2f)" % p.battery.swap_progress)
	await frames(35)
	check(not p.battery.swapping and p.battery.charge > 0.99, "after 1 s: full charge (%.3f)" % p.battery.charge)
	check(FlashlightBattery.spare(inv).count == 2, "one battery used (2 left)")
	check(sounds(&"reload_finish") == 1, "a swap ends with a click")
	# The last one: the stack leaves the bag.
	p.battery.charge = 0.0
	p.flashlight_on = false
	inv.remove(FlashlightBattery.spare(inv))
	inv.auto_place(battery_stack(1))
	await frames(2)
	check(p.battery.swapping, "the last spare swaps in automatically too")
	await frames(70)
	check(p.battery.charge > 0.99 and FlashlightBattery.spare(inv) == null, "the last spare is used up and removed")
	p.toggle_flashlight()
	check(p.flashlight_on, "after a swap the light turns on again")
	await teardown(w)


func test_swap_refusals_and_debug() -> void:
	var w := make_world(2, 0.5)
	var p: Player = w.player
	var inv: Inventory = w.inv
	check(not p.battery.start_swap(inv), "above 20%: no swap")
	p.battery.charge = 0.1
	check(p.battery.start_swap(inv) and not p.battery.start_swap(inv), "no second swap while one runs")
	var empty := Inventory.new(4, 4)
	var b := FlashlightBattery.new()
	b.charge = 0.05
	check(not b.start_swap(empty), "no spare in the bag: no swap")
	check(not b.start_swap(null), "no bag: no swap")
	# The spare leaves the bag mid-swap: nothing to put in.
	b.charge = 0.05
	var bag := Inventory.new(4, 4)
	bag.auto_place(battery_stack(1))
	b.start_swap(bag)
	bag.remove(FlashlightBattery.spare(bag))
	b.tick(2.0, false, bag)
	check(not b.swapping and near(b.charge, 0.05), "a spare dropped mid-swap refills nothing")
	# Debug: like infinite reserve ammo, an empty bag still refills, using nothing.
	root.get_node("/root/Debug").enabled = true
	var d := FlashlightBattery.new()
	d.charge = 0.0
	check(d.start_swap(empty), "debug: a swap with an empty bag starts")
	d.tick(2.0, false, empty)
	check(d.charge == 1.0 and empty.items().is_empty(), "debug: it refills without an item")
	d.fitted = true
	d.tick(60.0, true, empty)
	check(d.charge < 1.0, "debug: the charge still drains (no infinite battery)")
	root.get_node("/root/Debug").enabled = false
	await teardown(w)


func test_no_manual_swap_action() -> void:
	check(not InputMap.has_action(&"swap_battery"), "#347: there is no manual swap_battery action")
	var others := []
	for a in InputMap.get_actions():
		if a == &"distress_beacon" or String(a).begins_with("ui_"): # the beacon is space-only (#160)
			continue
		for e in InputMap.action_get_events(a):
			if e is InputEventKey and (e.physical_keycode == KEY_B or e.keycode == KEY_B):
				others.append(a)
	check(others.is_empty(), "no game action other than the beacon uses B (%s)" % [others])


func test_auto_swap_rules() -> void:
	var bag := Inventory.new(4, 4)
	bag.auto_place(battery_stack(1))
	var b := FlashlightBattery.new()
	b.fitted = true
	b.charge = 0.0
	b.tick(0.01, false, bag)
	check(b.swapping, "an empty fitted battery with a spare auto-swaps")
	var low := FlashlightBattery.new()
	low.fitted = true
	low.charge = 0.1
	low.tick(0.01, false, bag)
	check(not low.swapping, "a low (not empty) battery does not")
	var unfitted := FlashlightBattery.new()
	unfitted.charge = 0.0
	unfitted.tick(0.01, false, bag)
	check(not unfitted.swapping, "an unfitted battery (lit raid) does not")
	var none := FlashlightBattery.new()
	none.fitted = true
	none.charge = 0.0
	root.get_node("/root/Debug").enabled = true
	none.tick(0.01, false, Inventory.new(4, 4))
	root.get_node("/root/Debug").enabled = false
	check(not none.swapping, "no spare in the bag: no auto-swap, even with the debug freebie")


# --- item, loot, trader ------------------------------------------------------------------

func test_battery_item() -> void:
	var d := ItemRegistry.get_def(&"battery")
	check(d != null and d.size == Vector2i(1, 1) and d.max_stack == 4, "battery is a 1x1 item stacking to 4")
	check(d.value > 0 and d.short == "BAT" and ItemIcons.has_icon(&"battery"), "it has a value, short label and icon")
	check(LootTable.CRATE.any(func(e: Dictionary) -> bool: return e.id == &"battery"), "it is in the crate loot table")
	var dropped := false
	for seed in 300:
		var inv := Inventory.new(4, 3)
		LootTable.fill_crate(inv, seed)
		if inv.items().any(func(s: ItemStack) -> bool: return s.def.id == &"battery"):
			dropped = true
			break
	check(dropped, "crates drop batteries")
	check(Profile.TRADER_STOCK.has(&"battery") and Profile.unlock_level(&"battery") == 1, "the trader sells it from level 1")
	var p := Profile.new()
	var before := p.credits
	check(p.buy(&"battery") and p.credits == before - d.value, "buying one costs its value")
	check(FlashlightBattery.spare(p.stash) != null and FlashlightBattery.spare(p.stash).count == 1, "the bought battery lands in the stash")


# --- save / load ------------------------------------------------------------------------

func test_save_load() -> void:
	var p := Profile.new()
	check(p.battery_charge == 1.0, "a new profile has a full battery")
	p.battery_charge = 0.37
	p.save()
	var q := Profile.load_profile()
	check(near(q.battery_charge, 0.37), "charge round-trips through the save (%.3f)" % q.battery_charge)
	# An old save (no battery field) loads as full.
	var f := FileAccess.open(TMP, FileAccess.READ)
	var data: Dictionary = JSON.parse_string(f.get_as_text())
	f.close()
	data.erase("battery")
	f = FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(JSON.stringify(data))
	f.close()
	var old := Profile.load_profile()
	check(old.battery_charge == 1.0, "an old save without a battery loads as full")
	check(old.credits == p.credits, "and the rest of it still loads")
	data["battery"] = 7.0
	f = FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(JSON.stringify(data))
	f.close()
	check(Profile.load_profile().battery_charge == 1.0, "an out-of-range charge is clamped")


# --- HUD ------------------------------------------------------------------------------

func test_gauge() -> void:
	var p: Player = PLAYER_SCENE.instantiate()
	p.battery.charge = 0.5
	p.flashlight_on = true
	check(BatteryGauge.state_text(p) == "LT" and near(BatteryGauge.fill(p), 0.5), "gauge: on at half charge")
	p.flashlight_on = false
	check(BatteryGauge.state_text(p) == "OFF", "gauge: off")
	p.battery.charge = 0.1
	check(BatteryGauge.bar_color(p).r > 0.9 and BatteryGauge.bar_color(p).g < 0.5, "gauge: red when low")
	p.battery.swapping = true
	p.battery.swap_progress = 0.25
	check(BatteryGauge.state_text(p) == "SWP" and near(BatteryGauge.fill(p), 0.25), "gauge: swap progress mid-swap")
	var vp := Vector2(640, 360)
	check(not BatteryGauge.cell_rect(vp).intersects(WeaponBar.cell_rect(0, vp)), "gauge sits beside the weapon bar, not on it")
	p.free()
