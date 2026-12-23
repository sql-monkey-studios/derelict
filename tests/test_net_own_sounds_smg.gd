extends SceneTree
## A client with no pistol in its loadout hears its own gun as it does offline (#814, #812): the predicted avatar joins
## holding the kit pistol, and its first OWN swaps the gun, which starts a weapon switch the client has to count out.
## Run: godot --headless --path . -s tests/test_net_own_sounds_smg.gd
## In process on tests/net_harness.gd. A carries an SMG, ammo and a mounted scope; B stands still, so every positionless
## sound in Sfx.sink under these names is A's client.
## G1 the switch runs out; a shot is heard at the predicted tick, once
## G2 reload pressed with the trigger held: no shot the server refuses
## G3 empty click (empty gun; jammed gun)
## G4 an attachment replaced by an identical one is done, not cancelled

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 90.0
const NAMES: Array[StringName] = [&"shot", &"empty_click", &"reload_start", &"reload_finish", &"med_start", &"med_done",
		&"med_cancel"]

var H: NetHarness
var S: NetRaid
var A: NetRaid


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	Sfx.sink = []
	H.loadouts["a"] = _fixture_a
	if await H.start(SEED):
		S = H.S
		A = H.A
		if await H.wait(func() -> bool: return A.client.own_tick >= 0, "A's own-state mirror") and await H.settle():
			await scenario_switch_and_shot()
			await scenario_reload_with_trigger()
			await scenario_empty_click()
			await scenario_identical_attachment()
	H.cleanup()
	Sfx.sink = null
	print("net own sound smg tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func _fixture_a(p: Profile) -> void:
	var smg := ItemStack.new(ItemRegistry.get_def(&"smg"))
	smg.attachments[Attachments.OPTIC] = ItemRegistry.get_def(&"scope")
	p.loadout.auto_place(smg)
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 36))


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


## The positionless sounds under `names` since `mark`, in order.
func _heard(mark: int, names: Array[StringName] = NAMES) -> Array:
	var out := []
	for e: Dictionary in (Sfx.sink as Array).slice(mark):
		if not e.has("action") and not e.positional and e.name in names:
			out.append(e.name)
	return out


func _mark() -> int:
	return (Sfx.sink as Array).size()


## A press: the buttons down for exactly one client tick.
func _press(buttons: int) -> void:
	A.client.input_override.buttons = buttons
	await H.ticks(1)
	A.client.input_override.buttons = 0


## Long enough for the server to run a frame and every answer to arrive.
func _answers() -> void:
	await H.ticks(30)


func scenario_switch_and_shot() -> void:
	print("-- G1 the switch after joining, and a shot")
	var local: Player = A.client.local
	await H.ticks(60)
	check(local.gun != null and local.gun.id == &"smg" and local.gun.auto, "G1: fixture: A holds the SMG")
	check(not local.switching, "G1: the switch to it has run out")
	var mark := _mark()
	var bullets: int = S.server.bullets
	await _press(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED)
	await H.wait(func() -> bool: return not _heard(mark).is_empty(), "the shot's sound", 2.0)
	check(_heard(mark) == [&"shot"] and S.server.bullets == bullets,
			"G1: A hears its shot when it predicts it, before the server has fired: %s" % str(_heard(mark)))
	await _answers()
	check(S.server.bullets == bullets + 1 and _heard(mark) == [&"shot"], "G1: once: %s" % str(_heard(mark)))


func scenario_reload_with_trigger() -> void:
	print("-- G2 reload pressed with the trigger held")
	var av := H.avatar(H.a_id)
	await _answers()
	var mark := _mark()
	var bullets: int = S.server.bullets
	await _press(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED | NetInput.RELOAD_PRESSED)
	A.client.input_override.buttons = NetInput.FIRE_HELD
	await H.ticks(30)
	check(av.reloading and S.server.bullets == bullets, "G2: fixture: the server reloads and fires nothing")
	A.client.input_override.buttons = 0
	await H.wait(func() -> bool: return not av.reloading, "the reload done", 8.0)
	await _answers()
	check(_heard(mark, [&"shot"]).is_empty(), "G2: and A hears no shot: %s" % str(_heard(mark)))
	check(_heard(mark) == [&"reload_start", &"reload_finish"], "G2: only the reload: %s" % str(_heard(mark)))


func scenario_empty_click() -> void:
	print("-- G3 empty and jammed")
	var av := H.avatar(H.a_id)
	for s in av.inventory.items():
		if s.def.id == &"ammo":
			av.inventory.remove(s)
	av.ammo = 0
	await H.wait(func() -> bool: return A.client.local.ammo == 0, "A's magazine empty")
	await _answers()
	var mark := _mark()
	await _press(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED)
	await _answers()
	check(_heard(mark) == [&"empty_click"], "G3: an empty gun clicks: %s" % str(_heard(mark)))
	av.ammo = 5
	av.gun_stack().durability = 0.0
	await H.wait(func() -> bool: return A.client.local.ammo == 5 and A.client.local.gun_jammed(), "the gun jammed")
	await _answers()
	mark = _mark()
	await _press(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED)
	await _answers()
	check(_heard(mark) == [&"empty_click"], "G3: a jammed gun clicks: %s" % str(_heard(mark)))
	av.gun_stack().durability = av.gun_stack().max_durability
	await H.wait(func() -> bool: return not A.client.local.gun_jammed(), "repaired")


func scenario_identical_attachment() -> void:
	print("-- G4 a scope replaced by a scope")
	var av := H.avatar(H.a_id)
	var spare := ItemStack.new(ItemRegistry.get_def(&"scope"))
	av.inventory.auto_place(spare)
	await H.wait(func() -> bool: return A.client.bag.items().any(
			func(s: ItemStack) -> bool: return s.def.id == &"scope"), "the spare scope mirrored")
	await _answers()
	var mark := _mark()
	check(av.start_attach(av.gun_stack(), spare, Attachments.OPTIC), "G4: the server starts the replacement")
	await H.wait(func() -> bool: return not av.attaching, "the replacement done", 8.0)
	await _answers()
	check(_heard(mark) == [&"med_start", &"med_done"], "G4: start and done: %s" % str(_heard(mark)))
