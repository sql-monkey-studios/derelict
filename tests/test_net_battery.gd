extends SceneTree
## The server owns the flashlight battery (#326, #36 follow-up to #264; design.md "Networking", N3a, N7a).
## Run: godot --headless --path . -s tests/test_net_battery.gd
## In process on tests/net_harness.gd (server S and clients A and B over real ENet on 127.0.0.1), seed 4242, mobs off:
##   units: protocol 14, the BATTERY intent (no fields), the combat own-state's battery charge and swap progress
##   AC1: the light on for N server ticks drains the server charge by exactly what an offline FlashlightBattery drains
##   AC4: a forged battery intent (none exists since #347) is malformed and changes nothing
##   AC2: at 0 the server light is off, the other client's puppet shows it off, and a V press is refused until a swap
##   AC3: an empty battery with a spare swaps by itself on the server and restores the charge and consumes one spare
##   AC5: the client's local battery (and the HUD gauge over it) shows the server's charge and swap progress
##   lit raid: a server avatar in a lit level is not fitted and its charge does not fall with the light on
##   save: the charge a raider leaves with is in its server profile once its result is applied, on extract and on KIA

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const DT := NetHarness.DT
const DRAIN_TICKS := 120

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(120.0)
	await process_frame
	test_units()
	if await H.start(SEED, false, false):
		S = H.S
		A = H.A
		B = H.B
		a_id = H.a_id
		b_id = H.b_id
		await H.settle()
		await scenario_drain()
		await scenario_forged_and_refused()
		await scenario_empty_and_swap()
		await scenario_swap_loses_spare()
		await scenario_lit_raid()
		await scenario_save_on_leave()
		await scenario_save_on_kia()
	H.cleanup()
	print("net battery tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func test_units() -> void:
	print("-- units")
	check(NetRaid.PROTOCOL_VERSION >= 14, "protocol 14 or later (own state: battery charge and swap progress; %d)" % NetRaid.PROTOCOL_VERSION)
	check(Player.COMBAT_STATE_FIELDS == 8, "the combat own-state has 8 fields")
	check(not RaidIntents.FIELDS.has(&"battery"), "#347: there is no BATTERY raid intent: the server swaps by itself")
	var p := (preload("res://scenes/player.tscn").instantiate() as Player)
	p.battery.charge = 0.25
	var c := p.combat_state()
	check(c.size() == 8 and is_equal_approx(float(c[6]), 0.25) and float(c[7]) == 0.0, "own state [6] is the charge, [7] the swap progress (0 idle)")
	p.free()


# --- helpers -----------------------------------------------------------------------------------------------------------

func _peer(id: int) -> NetServer.Peer:
	return S.server.peers[id]


func _spares(inv: Inventory) -> int:
	var n := 0
	for s in inv.items():
		if s.def.id == FlashlightBattery.ITEM:
			n += s.count
	return n


func _rejected(id: int, why: StringName) -> int:
	return int(_peer(id).raid_rejected.get(why, 0))


## Send `intent` to the server's packet handler as peer `id` (the forged-traffic style of the S2.3 and S5.3 checks) and
## expect it rejected for `why`, counted, with the charge and the bag unchanged.
func _forge(id: int, intent: Dictionary, why: StringName, what: String) -> void:
	var av := H.avatar(id)
	var n0 := _rejected(id, why)
	var charge0 := av.battery.charge
	var spares0 := _spares(av.inventory)
	S._on_peer_packet(id, NetIntent.encode_raid(intent))
	await H.ticks(3)
	check(_rejected(id, why) == n0 + 1 and av.battery.charge == charge0 and _spares(av.inventory) == spares0 and not av.battery.swapping,
		"forged: %s is rejected (%s), counted, and changes nothing" % [what, why])


func _press_flashlight(r: NetRaid) -> void:
	r.client.input_override.buttons |= NetInput.FLASHLIGHT_PRESSED
	await H.ticks(1)
	r.client.input_override.buttons &= ~NetInput.FLASHLIGHT_PRESSED
	await H.ticks(6)


# --- scenarios ---------------------------------------------------------------------------------------------------------

func scenario_drain() -> void:
	print("-- AC1 drain")
	var av := H.avatar(a_id)
	check(av.battery.fitted and not av.battery.debug_free and av.flashlight_on, "the server avatar's battery is fitted (dark raid), without the debug spare, light on")
	var tick0: int = S.server.tick
	var charge0 := av.battery.charge
	await H.ticks(DRAIN_TICKS)
	var n: int = S.server.tick - tick0
	var spent := charge0 - av.battery.charge
	var offline := FlashlightBattery.new()
	offline.fitted = true
	offline.charge = charge0
	for i in n:
		offline.tick(DT, true, null)
	check(n >= DRAIN_TICKS - 2 and spent > 0.0, "the server drained over %d ticks (%.6f)" % [n, spent])
	check(absf(av.battery.charge - offline.charge) < 1e-6, "the server charge equals an offline FlashlightBattery run for the same ticks (%.7f vs %.7f)" % [av.battery.charge, offline.charge])
	check(absf(spent - n * DT / LightTuning.BATTERY_LIFE_SEC) < 1e-6, "and falls by N * dt / BATTERY_LIFE_SEC")


func scenario_forged_and_refused() -> void:
	print("-- forged and refused swaps (debug build: %s)" % str(DebugGate.on()))
	var av := H.avatar(a_id)
	av.flashlight_on = false # the charge holds still while these are checked
	av.battery.charge = 0.9
	av.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"battery"), 2))
	await H.ticks(2)
	await _forge(a_id, {"action": "battery"}, RaidIntents.MALFORMED, "a forged battery intent (no such intent since #347)")
	# AC4: a forged input frame (an extra field, the S2.3 style) while the battery sits mid-charge. The light is off, so
	# the charge is static: any change would be the frame's doing.
	var rejected0: int = S.server.rejected
	var seq: int = _peer(a_id).highest_received + 1
	A._net_input.rpc_id(1, [seq, 0.0, 0.0, 0, 0.0, 9999.0, 0.0, 0.0])
	await H.ticks(6)
	check(S.server.rejected == rejected0 + 1 and av.battery.charge == 0.9 and not av.flashlight_on and not av.battery.swapping,
		"AC4: a forged input frame with an extra field is rejected and the server charge stays 0.9 (%.4f)" % av.battery.charge)
	for s in av.inventory.items():
		if s.def.id == FlashlightBattery.ITEM:
			av.inventory.remove(s)
	av.battery.charge = 0.01
	await H.ticks(2)
	await H.ticks(2)
	check(not av.battery.swapping and av.battery.charge == 0.01, "a low battery with no spare does nothing")


func scenario_empty_and_swap() -> void:
	print("-- AC2 empty light, AC3 swap, AC5 HUD")
	var av := H.avatar(a_id)
	check(av.battery.charge == 0.01 and not av.flashlight_on, "setup: a nearly empty battery, light off")
	await _press_flashlight(A) # a little charge: the press turns it on
	check(av.flashlight_on, "a press with a little charge turns the light on")
	var b_sees: Player = B.client.puppets.get(a_id)
	await H.wait(func() -> bool: return b_sees != null and b_sees.flashlight_on, "B's puppet of A to show the light on")
	check(b_sees != null and b_sees.flashlight_on, "before it runs dry, B's puppet of A shows the light on")
	await H.wait(func() -> bool: return av.battery.is_empty() and not av.flashlight_on, "the battery to run dry and the server light to go off")
	check(av.battery.is_empty() and not av.flashlight_on, "at 0 charge the server's light is off")
	await H.wait(func() -> bool: return b_sees != null and not b_sees.flashlight_on, "B's puppet of A to show the light off")
	check(b_sees != null and not b_sees.flashlight_on, "the next snapshot's puppet entry for A has flashlight false")
	await _press_flashlight(A)
	check(not av.flashlight_on and av.battery.is_empty(), "a flashlight press on an empty battery is refused")
	# HUD: the net HUD has the gauge and it reads the local avatar's battery (the server's value)
	A.build_hud()
	var gauge: BatteryGauge = null
	for c in A.hud.get_children():
		if c is BatteryGauge:
			gauge = c
	check(gauge != null and gauge.player == A.client.local, "the net HUD has a battery gauge over the local avatar")
	await H.wait(func() -> bool: return A.client.own_combat.size() == 8 and float(A.client.own_combat[6]) == 0.0, "an own state with the empty charge")
	check(A.client.local.battery.charge == av.battery.charge and BatteryGauge.fill(A.client.local) == 0.0, "AC5: the client's local charge (and the gauge) equals the server's after a snapshot")
	# swap from a spare
	av.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"battery"), 2))
	await H.ticks(3)
	await H.wait(func() -> bool: return av.battery.swapping, "the server to start the swap by itself (#347)")
	check(av.battery.swapping and av.battery.charge == 0.0, "AC3: an empty battery with a spare swaps in on the server with no client action")
	await H.ticks(int(LightTuning.BATTERY_SWAP_TIME * 60.0 * 0.5))
	await H.wait(func() -> bool: return A.client.local.battery.swapping and A.client.local.battery.swap_progress > 0.0, "the client to show the swap")
	var lp := A.client.local.battery.swap_progress
	check(lp > 0.0 and lp <= 1.0 and absf(lp - av.battery.swap_progress) < 0.2 and BatteryGauge.fill(A.client.local) == lp,
		"AC5: mid-swap the client's swap progress (%.2f) follows the server's (%.2f) and the gauge shows it" % [lp, av.battery.swap_progress])
	await H.wait(func() -> bool: return not av.battery.swapping, "the swap to finish", 10.0)
	check(av.battery.charge == 1.0 and _spares(av.inventory) == 1, "after BATTERY_SWAP_TIME the charge is 1.0 and one spare is used")
	await H.wait(func() -> bool: return A.client.local.battery.charge == 1.0 and not A.client.local.battery.swapping, "the client to show the full charge")
	check(A.client.local.battery.charge == av.battery.charge, "AC5: the client's charge is the server's after the swap")
	await _press_flashlight(A)
	check(av.flashlight_on, "with charge back, the light turns on again")


func scenario_save_on_leave() -> void:
	print("-- save on leave")
	var pb := _peer(b_id)
	await H.ticks(90)
	var charge: float = pb.avatar.battery.charge
	check(charge < 1.0, "B's server charge drained (%.5f)" % charge)
	check(S.resolve_raid(b_id, &"extract"), "the server applies B's extract")
	check(pb.profile.battery_charge == charge, "the drained charge is in B's server profile (%.5f)" % pb.profile.battery_charge)


func scenario_swap_loses_spare() -> void:
	print("-- AC3 a spare removed mid-swap")
	var av := H.avatar(a_id)
	av.flashlight_on = false # the charge holds still
	av.battery.charge = 0.0
	check(_spares(av.inventory) >= 1 and not av.battery.debug_free, "setup: a spare in the bag, no debug freebie")
	await H.wait(func() -> bool: return av.battery.swapping, "the server to start the swap")
	for st in av.inventory.items():
		if st.def.id == FlashlightBattery.ITEM:
			av.inventory.remove(st)
	await H.wait(func() -> bool: return not av.battery.swapping, "the swap to finish", 10.0)
	check(av.battery.charge == 0.0 and _spares(av.inventory) == 0,
		"AC3: with the spare gone mid-swap nothing refills (charge %.3f) and no spare is used" % av.battery.charge)


## A lit level: the server fits no battery (no Flashlight node would be added there), so the charge never falls.
func scenario_lit_raid() -> void:
	print("-- lit raid")
	var was: bool = S.level.dark
	S.level.dark = false
	var lit: Player = S._spawn_avatar(900, Player.NetRole.SERVER)
	S.level.dark = was
	check(not lit.battery.fitted and not lit.battery.debug_free, "a server avatar spawned in a lit level is not fitted")
	lit.flashlight_on = true
	for i in DRAIN_TICKS:
		lit.step_combat(NetInput.new(), DT)
	check(lit.battery.charge == 1.0 and lit.flashlight_on, "with the light on in a lit raid the charge does not fall (%.4f)" % lit.battery.charge)
	lit.queue_free()


func scenario_save_on_kia() -> void:
	print("-- save on KIA")
	var pa := _peer(a_id)
	var av := pa.avatar
	av.battery.charge = 1.0
	av.flashlight_on = true
	await H.ticks(90)
	var charge := av.battery.charge
	check(charge < 1.0 and not pa.kia, "A's server charge drained (%.5f)" % charge)
	av.take_damage(av.max_hp * 10.0)
	await H.wait(func() -> bool: return pa.kia and not pa.in_raid, "A to be killed in action and its result applied")
	check(pa.kia and pa.profile.battery_charge == charge and charge == av.battery.charge,
		"the drained charge is in A's server profile after a KIA (%.5f)" % pa.profile.battery_charge)
