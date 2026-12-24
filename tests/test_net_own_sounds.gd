extends SceneTree
## A client hears its own avatar online as it does offline (#814): only the server steps the avatar's combat.
## Run: godot --headless --path . -s tests/test_net_own_sounds.gd
## In process on tests/net_harness.gd (a server and two real ENet clients). The server avatar plays no player sounds, and
## B stands still, so every positionless sound in Sfx.sink under these names is A's client.
## S1 shot once at the predicted tick, the spawn silent, B hears it once; pitch and suppressor volume
## S2 a shot the client did not predict is heard from its spawn, once
## S3 empty click (empty gun; jammed gun, which the server tells the client: no predicted shot)
## S4 reload start and finish; a melee cancels without a finish
## S5 melee slash once per swing
## S6 med and armor swap: start, done, cancel
## S7 attachment swap: start, done
## S8 flashlight toggle; hurt
## S9 a rejoin mid-reload replays nothing
## S10 death once, no hurt with it
## S11 after the raid result, no gun or melee sound
## Units: an unacked shot stays off the ammo; the battery's sounds and an empty battery's click, from the combat state alone

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 180.0
const NAMES: Array[StringName] = [&"shot", &"empty_click", &"reload_start", &"reload_finish", &"melee_slash", &"med_start",
		&"med_done", &"med_cancel", &"flashlight_click", &"player_hurt", &"player_death"]

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	Sfx.sink = []
	if await H.start(SEED):
		S = H.S
		A = H.A
		B = H.B
		if await H.wait(func() -> bool: return A.client.own_tick >= 0, "A's own-state mirror") and await H.settle():
			await scenario_shot()
			await scenario_unpredicted_shot()
			await scenario_empty_click()
			await scenario_reload()
			await scenario_melee()
			await scenario_med_and_armor()
			await scenario_attach()
			await scenario_light_and_hurt()
			await scenario_after_result()
			scenario_unacked_ammo_units()
			scenario_battery_units()
			await scenario_rejoin()
			await scenario_rejoin_med()
			await scenario_death()
	H.cleanup()
	Sfx.sink = null
	print("net own sound tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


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


func _trigger() -> void:
	await _press(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED)


## Long enough for the server to run a frame and every answer to arrive.
func _answers() -> void:
	await H.ticks(30)


## The server avatar's magazine set to `n`, with the client's mirror of it.
func _set_ammo(n: int) -> void:
	var av := H.avatar(H.a_id)
	av.ammo = n
	if not await H.wait(func() -> bool: return A.client.local.ammo == n and not A.client.local.reloading, "A's magazine at %d" % n):
		print("  server ammo %d reloading %s, A ammo %d reloading %s" % [av.ammo, av.reloading, A.client.local.ammo, A.client.local.reloading])


func scenario_shot() -> void:
	print("-- S1 own shot")
	var local: Player = A.client.local
	await _answers()
	var mark := _mark()
	var bullets: int = S.server.bullets
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await H.ticks(1)
	A.client.input_override.buttons = 0
	await H.wait(func() -> bool: return not _heard(mark).is_empty(), "the shot's sound", 2.0)
	check(_heard(mark) == [&"shot"] and S.server.bullets == bullets,
			"S1: A hears its shot when it predicts it, before the server has fired")
	await _answers()
	check(S.server.bullets == bullets + 1 and _heard(mark, [&"shot"]) == [&"shot"], "S1: once; the server's spawn plays nothing more (%d bullets, %s)" % [S.server.bullets - bullets, str(_heard(mark))])
	var cues := (Sfx.sink as Array).slice(mark).filter(func(e: Dictionary) -> bool: return e.name == &"shot" and e.positional)
	check(cues.size() == 1, "S1: B hears A's shot once, where it was fired")
	var e: Dictionary = (Sfx.sink as Array).slice(mark).filter(func(x: Dictionary) -> bool: return x.name == &"shot" and not x.positional)[0]
	check(e.pitch == local.gun.shot_pitch and e.volume_db == 0.0, "S1: the gun's pitch at full volume")
	var av := H.avatar(H.a_id)
	var gun := av.gun_stack()
	var sup := ItemStack.new(ItemRegistry.get_def(&"suppressor"))
	av.inventory.auto_place(sup)
	Attachments.attach(gun, sup, Attachments.MUZZLE, av.inventory)
	await H.wait(func() -> bool: return Attachments.shot_db(A.client.local.gun_stack()) < 0.0, "the suppressor mirrored")
	await _answers()
	mark = _mark()
	await _trigger()
	await _answers()
	var quiet := (Sfx.sink as Array).slice(mark).filter(func(x: Dictionary) -> bool: return x.name == &"shot" and not x.positional)
	check(quiet.size() == 1 and quiet[0].volume_db == Attachments.shot_db(gun) and quiet[0].volume_db < 0.0,
			"S1: a suppressed shot, once, quieter")


func scenario_unpredicted_shot() -> void:
	print("-- S2 a shot nothing predicted")
	await _answers()
	var mark := _mark()
	var local: Player = A.client.local
	A.client.store_event(NetEvent.bullet_spawn(S.server.tick, 9001, H.a_id, 999999, local.muzzle_global(), Vector2(900, 0)))
	check(_heard(mark) == [&"shot"], "S2: an own spawn with no predicted shot is heard, once")
	mark = _mark()
	A.client._shots_unconfirmed.append([100, A.client.client_tick]) # predicted, then refused by the server
	A.client.store_event(NetEvent.bullet_spawn(S.server.tick, 9002, H.a_id, 999999, local.muzzle_global(), Vector2(900, 0)))
	check(_heard(mark) == [&"shot"], "S2: a refused prediction does not silence a later shot")
	A.client._shots_unconfirmed.clear()


func scenario_empty_click() -> void:
	print("-- S3 empty and jammed")
	var av := H.avatar(H.a_id)
	for s in av.inventory.items():
		if s.def.id == &"ammo":
			av.inventory.remove(s)
	await _set_ammo(0)
	await _answers()
	var mark := _mark()
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await H.ticks(1)
	A.client.input_override.buttons = NetInput.FIRE_HELD
	await _answers()
	A.client.input_override.buttons = 0
	await _answers() # the release reaches the server before the gun is loaded again
	check(_heard(mark) == [&"empty_click"], "S3: one click for one pull on an empty gun, held or not: %s" % str(_heard(mark)))
	await _set_ammo(5)
	av.gun_stack().durability = 0.0
	await H.wait(func() -> bool: return A.client.local.gun_jammed(), "the server says the gun is jammed")
	await _answers()
	mark = _mark()
	await _trigger()
	await _answers()
	check(_heard(mark) == [&"empty_click"], "S3: a jammed gun clicks and predicts no shot: %s" % str(_heard(mark)))
	av.gun_stack().durability = av.gun_stack().max_durability
	av.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 36))
	await H.wait(func() -> bool: return not A.client.local.gun_jammed() and A.client.local.reserve_ammo() == 36, "repaired")


func scenario_reload() -> void:
	print("-- S4 reload")
	var av := H.avatar(H.a_id)
	await _set_ammo(3)
	await _answers()
	var mark := _mark()
	await _press(NetInput.RELOAD_PRESSED)
	await H.wait(func() -> bool: return av.reloading, "the server reloading")
	await H.wait(func() -> bool: return not av.reloading, "the reload done", 8.0)
	await _answers()
	check(_heard(mark) == [&"reload_start", &"reload_finish"], "S4: reload start and finish once each: %s" % str(_heard(mark)))
	await _set_ammo(3)
	await _answers()
	mark = _mark()
	await _press(NetInput.RELOAD_PRESSED)
	await H.wait(func() -> bool: return A.client.local.reloading, "A sees the reload")
	await _press(NetInput.MELEE_PRESSED)
	await _answers()
	check(not av.reloading and _heard(mark) == [&"reload_start", &"melee_slash"],
			"S4: a melee cancels it with no finish sound: %s" % str(_heard(mark)))
	await _set_ammo(3)
	await _answers()
	mark = _mark()
	var hold := func() -> void: # keep the server's reload just short of done until the melee arrives
		if av.reloading:
			av._reload_timer = 0.05
	await _press(NetInput.RELOAD_PRESSED)
	await H.wait(func() -> bool: return av.reloading, "the server reloading")
	physics_frame.connect(hold)
	await H.wait(func() -> bool: return A.client.local.reload_progress > 0.95, "A sees the reload all but done")
	await _press(NetInput.MELEE_PRESSED)
	await H.wait(func() -> bool: return not av.reloading, "the melee cancelling it")
	physics_frame.disconnect(hold)
	await _answers()
	check(av.ammo == 3 and _heard(mark) == [&"reload_start", &"melee_slash"],
			"S4: nor when it cancels one all but done: %s" % str(_heard(mark)))


func scenario_melee() -> void:
	print("-- S5 melee")
	await _answers()
	var mark := _mark()
	await _press(NetInput.MELEE_PRESSED)
	await _press(NetInput.MELEE_PRESSED) # on cooldown: no swing, no sound
	await _answers()
	check(_heard(mark) == [&"melee_slash"], "S5: one slash for one swing: %s" % str(_heard(mark)))
	var e: Dictionary = (Sfx.sink as Array).slice(mark).filter(func(x: Dictionary) -> bool: return x.name == &"melee_slash")[0]
	check(e.volume_db == Player.MELEE_SFX_DB, "S5: at offline's level")


func scenario_med_and_armor() -> void:
	print("-- S6 med and armor swap")
	var av := H.avatar(H.a_id)
	av.hp = 40.0
	await H.wait(func() -> bool: return A.client.local.hp == 40.0, "A hurt")
	var mark := _mark()
	check(A.client.use_quick(ItemDef.QUICK_HEAL), "S6: the heal intent is sent")
	await H.wait(func() -> bool: return av.med_using, "the server using the med")
	await H.wait(func() -> bool: return not av.med_using, "the med done", 10.0)
	await _answers()
	check(_heard(mark) == [&"med_start", &"med_done"], "S6: med start and done once each: %s" % str(_heard(mark)))
	av.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	av.hp = 40.0
	await H.wait(func() -> bool: return A.client.local.hp == 40.0 and A.client.bag.items().any(
			func(s: ItemStack) -> bool: return s.def.id == &"bandage"), "a second bandage")
	mark = _mark()
	A.client.use_quick(ItemDef.QUICK_HEAL)
	await H.wait(func() -> bool: return A.client.local.med_using, "A sees the med")
	await _press(NetInput.JUMP_PRESSED)
	await _answers()
	check(_heard(mark) == [&"med_start", &"med_cancel"], "S6: a cancelled med: %s" % str(_heard(mark)))
	await H.ticks(60) # the jump lands
	mark = _mark()
	A.client.use_quick(ItemDef.QUICK_HEAL)
	await H.wait(func() -> bool: return A.client.local.med_using, "A sees the med")
	av.inventory.remove(av._med_stack)
	await H.wait(func() -> bool: return not av.med_using, "the med's time over", 10.0)
	await _answers()
	check(_heard(mark) == [&"med_start"], "S6: a med that left the bag ends silently: %s" % str(_heard(mark)))
	av.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	await H.wait(func() -> bool: return A.client.bag.items().any(
			func(s: ItemStack) -> bool: return s.def.id == &"bandage"), "a third bandage")
	mark = _mark()
	A.client.use_quick(ItemDef.QUICK_HEAL)
	await H.wait(func() -> bool: return A.client.local.med_using, "A sees the med")
	av.inventory.remove(av._med_stack)
	await _answers()
	await _press(NetInput.JUMP_PRESSED)
	await _answers()
	check(_heard(mark) == [&"med_start", &"med_cancel"], "S6: cancelled by hand it is still heard: %s" % str(_heard(mark)))
	await H.ticks(60)
	var plate := ItemStack.new(ItemRegistry.get_def(&"plate"))
	av.inventory.auto_place(plate)
	await _answers()
	mark = _mark()
	check(av.start_equip(plate), "S6: the server starts the armor swap")
	await H.wait(func() -> bool: return not av.equipping, "the swap done", 8.0)
	await _answers()
	check(_heard(mark) == [&"med_start", &"med_done"], "S6: armor swap start and done: %s" % str(_heard(mark)))


func scenario_attach() -> void:
	print("-- S7 attachment swap")
	var av := H.avatar(H.a_id)
	await _answers()
	var mark := _mark()
	check(av.start_attach(av.gun_stack(), null, Attachments.MUZZLE), "S7: the server starts removing the suppressor")
	await H.wait(func() -> bool: return not av.attaching, "the removal done", 8.0)
	await _answers()
	check(_heard(mark) == [&"med_start", &"med_done"], "S7: attachment swap start and done: %s" % str(_heard(mark)))


func scenario_light_and_hurt() -> void:
	print("-- S8 flashlight and hurt")
	var av := H.avatar(H.a_id)
	await _answers()
	var mark := _mark()
	await _press(NetInput.FLASHLIGHT_PRESSED)
	await _answers()
	await _press(NetInput.FLASHLIGHT_PRESSED)
	await _answers()
	check(_heard(mark) == [&"flashlight_click", &"flashlight_click"], "S8: one click per toggle: %s" % str(_heard(mark)))
	av.hp = av.max_hp
	await H.wait(func() -> bool: return A.client.local.hp == av.max_hp, "A healthy")
	mark = _mark()
	av.take_damage(5.0, Vector2.LEFT, av.global_position, null)
	await _answers()
	check(_heard(mark) == [&"player_hurt"], "S8: one hurt for one hit: %s" % str(_heard(mark)))


func scenario_after_result() -> void:
	print("-- S11 after the raid result")
	await _answers()
	var mark := _mark()
	A.client.result = RaidStats.new()
	A.client.pause_sending = true # the real server steps no avatar that is out, so it must not see these presses
	await _trigger()
	await _press(NetInput.MELEE_PRESSED)
	check(_heard(mark, [&"shot", &"empty_click", &"melee_slash"]).is_empty(),
			"S11: a click on the result screen neither fires nor slashes: %s" % str(_heard(mark)))
	await _answers()
	A.client.pause_sending = false
	A.client.result = null


func scenario_unacked_ammo_units() -> void:
	print("-- units: unacked shots")
	var c := A.client
	var local: Player = c.local
	var snap := func(ack: int) -> Array:
		return [S.server.tick, ack, local.get_move_state(), [],
				[local.hp, 5, false, 0.0, local.slot, local.flashlight_on, local.battery.charge, 0.0, false]]
	c._shots_unacked = [[c.seq + 5, local.slot]]
	c._newest = snap.call(c.seq)
	c._reconcile()
	check(local.ammo == 4, "U: a shot the server has not acked stays spent (%d)" % local.ammo)
	c._newest = snap.call(c.seq + 5)
	c._reconcile()
	check(local.ammo == 5 and c._shots_unacked.is_empty(), "U: once acked the server's count wins (%d)" % local.ammo)


## The battery ticks only on the server, so this drives the
## client's side with combat states: [hp, ammo, reloading, progress, slot, light on, charge, swap progress, jammed].
func scenario_battery_units() -> void:
	print("-- units: battery")
	var c := A.client
	var local: Player = c.local
	var state := func(light: bool, charge: float, swap: float) -> Array:
		return [local.hp, local.ammo, false, 0.0, local.slot, light, charge, swap, false]
	c._apply_own_combat(state.call(true, 0.01, 0.0))
	var mark := _mark()
	c._apply_own_combat(state.call(false, 0.0, 0.1))
	check(_heard(mark) == [&"empty_click", &"reload_start"], "U: a battery running dry clicks and starts the swap: %s" % str(_heard(mark)))
	mark = _mark()
	c._apply_own_combat(state.call(false, 0.0, 0.5))
	c._predict_cues(_frame(NetInput.FLASHLIGHT_PRESSED), 1.0 / 60.0)
	check(_heard(mark) == [&"empty_click"], "U: the toggle on an empty battery clicks: %s" % str(_heard(mark)))
	mark = _mark()
	c._apply_own_combat(state.call(false, 1.0, 0.0))
	c._apply_own_combat(state.call(false, 1.0, 0.0))
	check(_heard(mark) == [&"reload_finish"], "U: the swap finishing, once: %s" % str(_heard(mark)))


func _frame(buttons: int) -> NetInput:
	var f := NetInput.new()
	f.buttons = buttons
	return f


func scenario_rejoin() -> void:
	print("-- S9 rejoin mid-reload")
	var av := H.avatar(H.a_id)
	var peer: NetServer.Peer = S.server.peers[H.a_id]
	await _set_ammo(3)
	await _press(NetInput.RELOAD_PRESSED)
	await H.wait(func() -> bool: return av.reloading, "the server reloading")
	A.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return peer.disconnected, "the drop")
	A.set_physics_process(false)
	var mark := _mark()
	var again := H.branch("A2")
	again.config["dev_login"] = "t_a"
	again.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return again.client != null and again.client.own_tick >= 0 and not peer.disconnected, "A back")
	A = again
	await _answers()
	check(_heard(mark, [&"reload_start", &"med_start", &"med_done", &"med_cancel", &"player_hurt", &"flashlight_click"]).is_empty(),
			"S9: joining replays nothing: %s" % str(_heard(mark)))


func scenario_rejoin_med() -> void:
	print("-- S9 rejoin mid-med")
	var av := H.avatar(H.a_id)
	var peer: NetServer.Peer = S.server.peers[H.a_id]
	await H.wait(func() -> bool: return not av.reloading, "the reload over", 8.0)
	av.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	av.hp = 40.0
	await H.wait(func() -> bool: return A.client.local.hp == 40.0, "A hurt")
	check(av.start_med(), "S9: a med in use")
	await H.wait(func() -> bool: return A.client.local.med_using, "A sees the med")
	A.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return peer.disconnected, "the drop")
	A.set_physics_process(false)
	var mark := _mark()
	var again := H.branch("A3")
	again.config["dev_login"] = "t_a"
	again.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return again.client != null and again.client.own_tick >= 0 and not peer.disconnected, "A back again")
	A = again
	check(_heard(mark, [&"med_start"]).is_empty(), "S9: the med under way is not started again: %s" % str(_heard(mark)))
	await H.wait(func() -> bool: return not av.med_using, "the med over", 10.0)
	await _answers()
	check(_heard(mark, [&"med_start"]).is_empty() and _heard(mark, [&"med_done", &"med_cancel"]).size() <= 1,
			"S9: and ends at most once: %s" % str(_heard(mark)))


func scenario_death() -> void:
	print("-- S10 death")
	var av := H.avatar(H.a_id)
	await H.wait(func() -> bool: return not av.reloading, "the reload over", 8.0)
	av.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	av.hp = 40.0
	await H.wait(func() -> bool: return A.client.local.hp == 40.0, "A hurt")
	check(av.start_med(), "S10: a med in use")
	await H.wait(func() -> bool: return A.client.local.med_using, "A sees the med")
	var mark := _mark()
	var deaths_at_hit := [] # death sounds heard when each DAMAGE reached A
	var seen := func(_amount: float) -> void: deaths_at_hit.append(_heard(mark, [&"player_death"]).size())
	A.client.local.damaged.connect(seen)
	av.take_damage(1000.0, Vector2.LEFT, av.global_position, null)
	await _answers()
	A.client.local.damaged.disconnect(seen)
	check(deaths_at_hit == [1], "S10: A knows it died before the lethal hit arrives, so the two cannot sound apart: %s"
			% str(deaths_at_hit))
	check(_heard(mark) == [&"med_cancel", &"player_death"] or _heard(mark) == [&"player_death", &"med_cancel"],
			"S10: one death sound, no hurt, the med cancelled: %s" % str(_heard(mark)))
