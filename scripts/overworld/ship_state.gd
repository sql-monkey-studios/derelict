class_name ShipState
extends Node
## The player's ship in the overworld (#157): fuel, position, heading and velocity, plus the flight sim. It has no
## rendering and no input, so the dedicated server can own it later (#1); SpaceMap feeds it thrust and turn.

const MAX_FUEL := 100.0
## Fuel burned per second of thrust.
const FUEL_PER_SEC := 1.5
const THRUST := 90.0 # px/s^2
const MAX_SPEED := 130.0 # px/s
## Fastest a ship may move and still dock, at the hub and at derelicts alike (#779).
const DOCK_MAX_SPEED := 25.0 # px/s
const TURN_RATE := 2.4 # rad/s
const DRAG := 0.35 # fraction of velocity lost per second when coasting
## Credits per unit of fuel bought at the hub (#160): fuel is a credit sink (#1).
const FUEL_PRICE := 1
## The gauge turns red below this fraction of a full tank.
const LOW_FUEL_FRACTION := 0.2
## A distress-beacon tow costs this plus TOW_FEE_PER_100PX credits per 100 px from the hub.
const TOW_BASE_FEE := 25
const TOW_FEE_PER_100PX := 5.0
## Chance that a pirate answers the beacon instead of a tow ship (a stub until the pirates ticket).
const PIRATE_CHANCE := 0.25
## Where the ship was when it left space (docked at a derelict, a raid in between); empty = first visit.
static var snapshot := {}
## True while a raid started from a derelict dock is running: its result screen returns to space, not the stash.
static var raid_from_space := false
## The derelict dock id the running raid was started from (#414); empty for the guided and debug starts.
static var raid_dock := &""

## The dock a finished raid's extract counts for (#414, #458). Not cleared here: a debug restart (Shift+R) reloads the
## raid with raid_from_space still set, so the restarted raid must still know its dock. Guided raids count for none.
static func extract_dock(guided: bool) -> StringName:
	return &"" if guided else raid_dock


## Leaving the raid for space or the stash ends the dock visit: forget the dock id (#458).
static func end_dock_visit() -> void:
	raid_from_space = false
	raid_dock = &""


## One-shot message for the next screen (the hub dock's refuel result): the stash screen shows it and clears it.
static var last_notice := ""

## Four-jet flight (#201). The four hull jets, named by the side of the hull they sit on. A jet pushes the ship the
## opposite way: bottom = up (W), top = down (S), right = left (A), left = right (D).
const JET_BOTTOM := &"bottom"
const JET_TOP := &"top"
const JET_RIGHT := &"right"
const JET_LEFT := &"left"
const JETS: Array[StringName] = [JET_BOTTOM, JET_TOP, JET_RIGHT, JET_LEFT]
## One jet at full power: acceleration (px/s^2, divided by weight) and fuel burn (per second, the same rate as the
## rotate_thrust engine, so NavInfo's straight-burn fuel estimate holds for a single-jet cruise).
const JET_ACCEL := 90.0
const JET_FUEL_PER_SEC := FUEL_PER_SEC
## Shift: held jets fire this much harder, and burn this much more fuel.
const BOOST_THRUST := 2.0
const BOOST_FUEL := 2.5
## A velocity this small on an assisted axis counts as stopped.
const STOP_EPSILON := 0.001
## Turret: a bolt (it deals TURRET_DAMAGE to a pirate, #161) every TURRET_COOLDOWN s, flying BOLT_SPEED px/s for BOLT_LIFE s.
const TURRET_COOLDOWN := 0.25
const BOLT_SPEED := 320.0
const BOLT_LIFE := 0.9
const TURRET_DAMAGE := 10.0

## Shield and hull (#161). Shield 0 stalls the engines: no jet fires, assist included; the ship coasts.
var hull_state := ShipHull.new()
var fuel := MAX_FUEL
var velocity := Vector2.ZERO
## Heading in radians; 0 points up the screen. Fixed at 0 under the four-jet scheme.
var heading := 0.0
var position := Vector2.ZERO
## Id of the dock point the ship last left or was towed to.
var last_dock := &"hub"
var bounds := Rect2(0, 0, 4000, 3000)
## The flight scheme and weight come from the ship type (ShipData), never from a player setting.
var scheme := ShipData.SCHEME_FOUR_JET
var weight := 1.0
## Flight assist (four-jet scheme): with no key held on an axis the opposing jet fires by itself to stop the ship.
## On by default; it burns fuel, so switching it off is the cheap way to cross a long distance.
var flight_assist := true
## True on a tick where Shift was held with a jet firing.
var boosting := false
## Power 0..1 each jet fired on the last tick (keys and assist both), for the flames and the sound.
var jets := {JET_BOTTOM: 0.0, JET_TOP: 0.0, JET_RIGHT: 0.0, JET_LEFT: 0.0}
## The turret's aim angle in radians (Vector2.RIGHT.angle() = 0), independent of the hull's heading.
var turret_angle := -PI * 0.5
var turret_cooldown := 0.0
## Tracer bolts in flight: {pos: Vector2, vel: Vector2, life: float, damage: float}.
var bolts: Array[Dictionary] = []
## Dock id the player set a waypoint on in the sector map (#201); empty = none.
var waypoint := &""


func _init() -> void:
	apply_data(ShipData.starter())


## Takes the ship type's scheme and weight from ship data (ShipData.get_ship).
func apply_data(d: Dictionary) -> void:
	scheme = d.get("scheme", ShipData.SCHEME_FOUR_JET)
	weight = maxf(0.1, float(d.get("weight", 1.0)))
	hull_state = ShipHull.new(float(d.get("shield", 60.0)), float(d.get("hull", 100.0)))


func has_fuel() -> bool:
	return fuel > 0.0


func is_stalled() -> bool:
	return hull_state.is_stalled()


## Docking needs a slow approach (#779): SpaceMap.dock refuses, and its hint says so, while this is false.
func slow_enough_to_dock() -> bool:
	return velocity.length() <= DOCK_MAX_SPEED


## One tick of rotate_thrust flight. thrust in 0..1 (needs fuel and burns it), turn in -1..1 (free).
func step(delta: float, thrust: float, turn: float) -> void:
	hull_state.step(delta)
	heading = wrapf(heading + turn * TURN_RATE * delta, -PI, PI)
	var t := clampf(thrust, 0.0, 1.0) if has_fuel() and not is_stalled() else 0.0
	if t > 0.0:
		velocity += Vector2.UP.rotated(heading) * THRUST * t * delta
		fuel = maxf(0.0, fuel - FUEL_PER_SEC * t * delta)
	else:
		velocity *= maxf(0.0, 1.0 - DRAG * delta)
	velocity = velocity.limit_length(MAX_SPEED)
	_move(delta)


## One tick of four-jet flight. up/down/left/right are the W/S/A/D key strengths (0..1, analog on a pad stick); each
## fires its own jet (W the bottom jet, and so on) and they combine, so W+D is a diagonal and W+S fires both and
## cancels (burning fuel for nothing). `boost` (Shift) fires the held jets harder. There is no drag: the ship keeps its
## momentum. With flight_assist on, an axis with no key held on it is braked by the opposing jet, which burns fuel just
## like a key press. Without fuel no jet fires and the ship coasts. The hull never turns.
func step_jets(delta: float, up: float, down: float, left: float, right: float, boost := false) -> void:
	hull_state.step(delta)
	var can_fire := has_fuel() and not is_stalled() # a stall kills the jets like an empty tank, assist included
	var keyed := {JET_BOTTOM: clampf(up, 0.0, 1.0), JET_TOP: clampf(down, 0.0, 1.0), JET_RIGHT: clampf(left, 0.0, 1.0), JET_LEFT: clampf(right, 0.0, 1.0)}
	var power := {JET_BOTTOM: 0.0, JET_TOP: 0.0, JET_RIGHT: 0.0, JET_LEFT: 0.0} # thrust, with boost applied
	var burn := 0.0 # fuel per second at full power this tick
	var any_keyed := false
	for j in JETS:
		any_keyed = any_keyed or keyed[j] > 0.0
	var free_y: bool = keyed[JET_BOTTOM] == 0.0 and keyed[JET_TOP] == 0.0 # no key held on the vertical axis
	var free_x: bool = keyed[JET_RIGHT] == 0.0 and keyed[JET_LEFT] == 0.0
	boosting = boost and any_keyed and can_fire
	var accel := JET_ACCEL / weight
	if can_fire:
		var tm := BOOST_THRUST if boost else 1.0
		var fm := BOOST_FUEL if boost else 1.0
		for j in JETS:
			power[j] = keyed[j] * tm
			burn += keyed[j] * fm * JET_FUEL_PER_SEC
		if flight_assist:
			# Per axis: no key held on it and still moving -> the jet that pushes against the motion fires just hard
			# enough to stop within this tick (never overshoots).
			if free_y and velocity.y != 0.0:
				var k := clampf(absf(velocity.y) / (accel * delta), 0.0, 1.0)
				var j: StringName = JET_TOP if velocity.y < 0.0 else JET_BOTTOM
				power[j] = k
				keyed[j] = k
				burn += k * JET_FUEL_PER_SEC
			if free_x and velocity.x != 0.0:
				var k := clampf(absf(velocity.x) / (accel * delta), 0.0, 1.0)
				var j: StringName = JET_LEFT if velocity.x < 0.0 else JET_RIGHT
				power[j] = k
				keyed[j] = k
				burn += k * JET_FUEL_PER_SEC
		var need := burn * delta
		if need > fuel: # the last drops of fuel give a weaker burn
			var f := fuel / need
			for j in JETS:
				power[j] *= f
				keyed[j] *= f
			burn *= f
		fuel = maxf(0.0, fuel - burn * delta)
	else: # no fuel, no jet: no thrust and no flame, assist included
		for j in JETS:
			keyed[j] = 0.0
	for j in JETS:
		jets[j] = keyed[j]
	velocity += Vector2(power[JET_LEFT] - power[JET_RIGHT], power[JET_TOP] - power[JET_BOTTOM]) * accel * delta
	if flight_assist and free_y and absf(velocity.y) < STOP_EPSILON:
		velocity.y = 0.0
	if flight_assist and free_x and absf(velocity.x) < STOP_EPSILON:
		velocity.x = 0.0
	velocity = velocity.limit_length(MAX_SPEED)
	_move(delta)


## All jets off (the ship is held still by a screen): no flames, no sound.
func clear_jets() -> void:
	for j in JETS:
		jets[j] = 0.0
	boosting = false


## Total jet power fired on the last tick (0 to 4): what the jet sound's volume follows.
func jet_power() -> float:
	var t := 0.0
	for j in JETS:
		t += jets[j]
	return t


## The turret turns toward `dir` (screen direction from the ship to the cursor or the right stick); a zero vector
## keeps the last aim. The hull's heading is untouched.
func aim_turret(dir: Vector2) -> void:
	if dir.length_squared() > 0.000001:
		turret_angle = dir.angle()


func turret_dir() -> Vector2:
	return Vector2.from_angle(turret_angle)


## One tick of the turret: cooldown, tracer bolts in flight, and a new bolt when `firing` and the cooldown is up.
## Returns true on a tick that fired.
func tick_turret(delta: float, firing: bool) -> bool:
	turret_cooldown = maxf(0.0, turret_cooldown - delta)
	for b in bolts:
		b.pos += b.vel * delta
		b.life -= delta
	bolts = bolts.filter(func(b: Dictionary) -> bool: return b.life > 0.0)
	if not firing or turret_cooldown > 0.0:
		return false
	turret_cooldown = TURRET_COOLDOWN
	bolts.append({"pos": position + turret_dir() * 10.0, "vel": turret_dir() * BOLT_SPEED + velocity, "life": BOLT_LIFE, "damage": TURRET_DAMAGE})
	return true


## Sets the waypoint on dock `id`, or clears it when it is already set there. Returns true when it is set afterwards.
## An unknown id clears it.
func toggle_waypoint(id: StringName) -> bool:
	if id == waypoint or Sector.dock_by_id(id) == null:
		waypoint = &""
	else:
		waypoint = id
	return waypoint != &""


func _move(delta: float) -> void:
	position += velocity * delta
	var clamped := Vector2(clampf(position.x, bounds.position.x, bounds.end.x), clampf(position.y, bounds.position.y, bounds.end.y))
	if clamped != position:
		position = clamped
		velocity = Vector2.ZERO


## True when the gauge should warn (below LOW_FUEL_FRACTION of a full tank).
func is_low() -> bool:
	return fuel < MAX_FUEL * LOW_FUEL_FRACTION


## Whole fuel units missing from the tank (a partial unit counts as one).
func missing_units() -> int:
	return ceili(MAX_FUEL - fuel)


## Credits a full refill costs right now (#160).
func refuel_cost() -> int:
	return missing_units() * FUEL_PRICE


## Buys as much fuel as `credits` covers, up to a full tank (partial refuel). Returns the credits charged: 0 when the
## tank is already full or `credits` buys not even one unit (nothing changes then).
func buy_refuel(credits: int) -> int:
	var units := mini(missing_units(), maxi(credits, 0) / FUEL_PRICE)
	if units <= 0:
		return 0
	fuel = minf(MAX_FUEL, fuel + units)
	return units * FUEL_PRICE


## Free full tank: what a tow includes.
func refuel() -> void:
	fuel = MAX_FUEL


## Credits a tow from here to the hub costs: a base fee plus a rate per 100 px of distance.
func tow_fee(hub: Vector2) -> int:
	return TOW_BASE_FEE + roundi(position.distance_to(hub) / 100.0 * TOW_FEE_PER_100PX)


## Stops dead at a spot (docking, returning from a raid, a tow).
func place(at: Vector2, face: float) -> void:
	position = at
	heading = face
	velocity = Vector2.ZERO


## The saved form: plain numbers and a string, so it round-trips through the profile's JSON.
func to_dict() -> Dictionary:
	return {"fuel": fuel, "x": position.x, "y": position.y, "heading": heading, "last_dock": String(last_dock), "waypoint": String(waypoint), "shield": hull_state.shield, "hull": hull_state.hull}


## Restores from `to_dict` output (at rest). False, and nothing changed, when it is empty or malformed. Values are
## clamped into the tank and the sector.
func from_dict(d: Dictionary) -> bool:
	for key in ["fuel", "x", "y", "heading"]:
		if typeof(d.get(key)) not in [TYPE_FLOAT, TYPE_INT] or not is_finite(float(d[key])): # JSON can carry NaN and Inf
			return false
	var at := Vector2(clampf(float(d["x"]), bounds.position.x, bounds.end.x), clampf(float(d["y"]), bounds.position.y, bounds.end.y))
	place(at, wrapf(float(d["heading"]), -PI, PI))
	fuel = clampf(float(d["fuel"]), 0.0, MAX_FUEL)
	if typeof(d.get("last_dock")) == TYPE_STRING and not String(d["last_dock"]).is_empty():
		last_dock = StringName(d["last_dock"])
	var wp: Variant = d.get("waypoint") # absent in older saves
	waypoint = StringName(wp) if typeof(wp) == TYPE_STRING and Sector.dock_by_id(StringName(wp)) != null else &""
	hull_state.from_dict(d) # missing or non-finite shield/hull = full (#161)
	return true


func save_snapshot() -> void:
	snapshot = to_dict()


func load_snapshot() -> bool:
	return from_dict(snapshot)
