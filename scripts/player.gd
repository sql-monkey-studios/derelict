class_name Player
extends CharacterBody2D
## Side-view platformer controller + mouse-aimed gun (or right-stick aimed while the pad is active, #102).
## Origin is at the feet. Collision: layer 3 (player), mask world + platforms.

signal shot_fired(direction: Vector2)
## A shot's bullet, emitted once it is in the tree (#264: the server sends each one out as an N11 spawn event).
signal projectile_spawned(bullet: Projectile)
## A grenade left this player's hand, in flight (#267 D3: a server names it and sends it through N6).
signal grenade_thrown(grenade: Grenade)
signal damaged(amount: float)
signal died
## Units of an item this player used up from its bag: a reload's ammo, a finished med, a throw (#268 F2: a server draws
## the loaner kit's loan down by them).
signal items_used(item_id: StringName, units: int)

const STAND_SIZE := Vector2(10, 28)
const CROUCH_SIZE := Vector2(10, 14)
const MAX_SLOTS := 3
## Carried / capacity at which the jump is at its worst (#774): heavier loads cost nothing more.
const OVERLOAD_WEIGHT := 1.5
## Mouse wheel / trackpad switching (#59): at most one step per this many ms; a pan gesture steps once its accumulated
## vertical delta reaches PAN_STEP.
const WHEEL_REPEAT_MSEC := 80
const PAN_STEP := 1.0
## A pan gesture this long after the previous one starts a fresh accumulation.
const PAN_RESET_MSEC := 300
## After a pan step, pan deltas are dropped for this long, so macOS momentum after a flick does not keep stepping.
const PAN_REPEAT_MSEC := 250
## Right-stick aim (#102): the stick aims once it is past this deadzone, and the aim point sits this far out.
const PAD_AIM_DEADZONE := 0.25
const PAD_AIM_RADIUS := 80.0

@export var level_path: NodePath

@export_group("Run")
@export var run_speed := 130.0
@export var crouch_speed_mult := 0.45
@export var ground_accel := 1400.0
@export var ground_decel := 1800.0
@export var air_accel := 900.0
@export var air_decel := 450.0

@export_group("Jump")
## Apex height in pixels at weight 0 (5 tiles).
@export var jump_height := 80.0
@export var gravity := 950.0
@export var fall_gravity_mult := 1.6
@export var max_fall_speed := 540.0
## Upward velocity is multiplied by this when jump is released early.
@export var jump_cut_mult := 0.45
@export var coyote_time := 0.1
@export var jump_buffer_time := 0.12
@export var drop_through_time := 0.25

@export_group("Ladder")
@export var climb_speed := 80.0
@export var ladder_snap_speed := 240.0

@export_group("Weight")
## 0 = empty-handed, 1 = at the carry limit, up to OVERLOAD_WEIGHT past it (#774). Adjust live with [ and ].
@export_range(0.0, OVERLOAD_WEIGHT, 0.05) var weight := 0.0
## Jump velocity multiplier at weight OVERLOAD_WEIGHT, the worst case (apex height scales with its square).
@export var heavy_jump_factor := 0.7
## Climb speed multiplier at weight 1 and above.
@export var heavy_climb_factor := 0.45
## Run speed multiplier at weight 1 and above.
@export var heavy_run_factor := 0.85
@export var weight_step := 0.1
## Carried kg that maps to weight 1 when an inventory is attached.
@export var max_carry_kg := 40.0:
	set(value):
		max_carry_kg = value
		if inventory != null or armor != null:
			_sync_weight()

## Carried inventory; when set, weight follows its total kg (the [ ] debug keys still override until the next change).
var inventory: Inventory:
	set(value):
		if inventory != null and inventory.changed.is_connected(_sync_weight):
			inventory.changed.disconnect(_sync_weight)
		inventory = value
		if inventory != null:
			inventory.changed.connect(_sync_weight)
			_sync_weight()

## Worn armor (#14): soaks hits in take_damage, adds weight, and its perks tune jump, capacity and hearing.
var armor: ArmorSet:
	set(value):
		if armor != null and armor.changed.is_connected(_sync_weight):
			armor.changed.disconnect(_sync_weight)
		armor = value
		if armor != null:
			armor.changed.connect(_sync_weight)
			_sync_weight()

@export_group("Gun")
## Seconds a weapon switch takes, during which you cannot fire.
@export var switch_time := 0.3
@export var air_spread_deg := 4.0
@export var crouch_spread_mult := 0.5
@export var muzzle_distance := 15.0
## The spread angle source (#262, design.md "Networking" N12): called with the shot's spread (degrees), returns the
## angle offset (degrees). Unset (OFFLINE): randf_range(-spread, spread), exactly as before; a server sets its hash.
var spread_provider := Callable()
## What this player's next bullets collide with (#262; S2 adds other players for PvP). Default: Projectile.HIT_MASK.
var shot_hit_mask := Projectile.HIT_MASK

@export_group("Health")
@export var max_hp := 100.0

var hp := 100.0
## Equipped guns (up to MAX_SLOTS); keys 1-3 and the mouse wheel select. Stats live in GunDef; each gun keeps its own magazine.
var guns: Array[GunDef] = []
var slot := 0
var ammo: int:
	get:
		return _mags[slot] if slot < _mags.size() else 0
	set(value):
		if slot < _mags.size():
			_mags[slot] = value
			var st := _gun_stack(guns[slot].id)
			if st != null:
				st.mag = value # the gun item remembers its magazine (#11)
var gun: GunDef:
	get:
		return guns[slot] if slot < guns.size() else null
var switching: bool:
	get:
		return _switch_timer > 0.0
var reloading := false
## True while a loot panel is open (#5): no firing; movement stays allowed.
var looting := false
var reload_progress := 0.0 # 0..1 while reloading
var crouching := false
var on_ladder := false
var _off_ladder := false # left a ladder and has not touched a floor since (is_ladder_camper)
var aim_angle := 0.0
## True once the right stick has aimed while the pad is active; the (still) mouse is ignored until the
## keyboard/mouse is used again.
var pad_aiming := false
var facing := 1.0

var _level: Level
var _coyote := 0.0
var _knock_vx := 0.0
var _knock_frames := 0
var _jump_buffer := 0.0
var _ladder_jump_buffer := 0.0 # Space only (W climbs); one press feeds one jump (#13)
var _jumping := false # rising from a jump, eligible for jump cut
var _drop_timer := 0.0
## Clock for the wheel / pan debounce (ms); a test swaps it for a fake so the checks do not depend on wall-clock timing (#195).
var debounce_clock := Callable(Time, "get_ticks_msec")
var _fire_cd := 0.0
var _switch_timer := 0.0
var _last_wheel_msec := -WHEEL_REPEAT_MSEC
var _pan_accum := 0.0
var _last_pan_msec := -PAN_RESET_MSEC
var _last_pan_step_msec := -PAN_REPEAT_MSEC
var _mags: Array[int] = []
var _prev_fire := false
var _semi_pending := false # a semi-auto press waiting for the cooldown / reload / switch to end
var _reload_timer := 0.0
var _recoil := 0.0
var _flash := 0.0
var _ladder_x := 0.0
var _shape: RectangleShape2D
var _collider: CollisionShape2D

# --- networking (#154, design.md "Networking") ------------------------------
## OFFLINE: single-player, exactly as before. SERVER: an avatar the dedicated server steps from a peer's input frames.
## PREDICTED: this client's own avatar, stepped (and replayed) by NetClient. PUPPET: another player on this client,
## posed from snapshots (no physics, collision, damage or input). Set before the node enters the tree.
enum NetRole { OFFLINE, SERVER, PREDICTED, PUPPET }

## Fields of a puppet entry: [peer id, position, crouching, on_ladder, facing, aim, grounded, moving, flashlight on].
const PUPPET_FIELDS := 9
## Fields of a movement state (get_move_state).
const MOVE_STATE_FIELDS := 13
## Fields of the combat own-state (combat_state): [hp, ammo in the magazine, reloading, reload progress, slot, flashlight on,
## battery charge 0..1 (#326), battery swap progress 0..1 (0 when not swapping), gun in hand jammed (#814)].
const COMBAT_STATE_FIELDS := 9

var net_role := NetRole.OFFLINE
## This tick's movement input. Movement reads it instead of the global Input (OFFLINE samples it each tick).
var input := NetInput.new()
## On the floor after the last move_and_slide; movement starts from it instead of is_on_floor(), so a restored
## state (reconciliation) knows its floor contact.
var _floor := false
## True while NetClient replays unacked frames: movement sounds stay silent.
var _replaying := false
## A visible reconciliation correction, drawn as an offset that decays to zero (PREDICTED only).
var draw_offset := Vector2.ZERO
var _draw_offset_speed := 0.0
var _puppet_grounded := false
var _puppet_moving := false


func _ready() -> void:
	collision_layer = Layers.PLAYER
	collision_mask = Layers.WORLD | Layers.PLATFORM
	_level = get_node_or_null(level_path) as Level
	hp = max_hp
	if net_role == NetRole.OFFLINE or net_role == NetRole.SERVER:
		add_to_group(&"damageable")
	if guns.is_empty() and net_role != NetRole.SERVER: # a server avatar fights only with guns it carried (#267)
		equip([GunRegistry.get_def(&"smg")])
	_collider = $CollisionShape2D
	_shape = (_collider.shape as RectangleShape2D).duplicate() # the scene resource is shared by every instance
	_collider.shape = _shape
	_set_crouch(false)
	if net_role != NetRole.OFFLINE:
		set_physics_process(false) # stepped or posed by NetRaid, never by tree order
	battery.silent = net_role == NetRole.SERVER
	if net_role == NetRole.SERVER or net_role == NetRole.PUPPET:
		set_process_input(false)
		set_process_unhandled_input(false)
	if net_role == NetRole.PUPPET:
		collision_layer = 0
		collision_mask = 0
		_collider.disabled = true


## The level this player moves in (for nodes added from code, where level_path is not set).
func set_level(l: Level) -> void:
	_level = l


# --- derived tunables -----------------------------------------------------

## What the carried weight leaves of the jump velocity: it falls all the way to OVERLOAD_WEIGHT (#774).
func jump_factor() -> float:
	return lerpf(1.0, heavy_jump_factor, clampf(weight / OVERLOAD_WEIGHT, 0.0, 1.0))


## Climb and run stop getting worse at the carry limit (weight 1).
func climb_factor() -> float:
	return lerpf(1.0, heavy_climb_factor, minf(weight, 1.0))


func run_factor() -> float:
	return lerpf(1.0, heavy_run_factor, minf(weight, 1.0))


func jump_velocity() -> float:
	var v := sqrt(2.0 * gravity * jump_height) * jump_factor()
	return v * ArmorSet.SPRING_MULT if has_perk(&"spring") else v


func climb_velocity() -> float:
	return climb_speed * climb_factor()


func max_run_speed() -> float:
	var s := run_speed * run_factor()
	s = s * crouch_speed_mult if crouching else s
	return s * MED_SPEED_MULT if med_using or equipping else s


func shoulder_local() -> Vector2:
	return Vector2(0, -9) if crouching else Vector2(0, -20)


## The points FogOfWar tests when this avatar is registered with a fog (a networked puppet, #265 D2): the server's own
## relevance points (NetServer: shoulder eye and body centre). Offline players are never registered.
func fog_sample_points() -> PackedVector2Array:
	return PackedVector2Array([global_position + shoulder_local(), damage_center()])


func muzzle_global() -> Vector2:
	return global_position + shoulder_local() + Vector2.from_angle(aim_angle) * muzzle_distance


## Body centre, for blast damage.
func damage_center() -> Vector2:
	return global_position + Vector2(0, -_shape.size.y / 2.0)


## True if worn armor carries `perk` (#14).
func has_perk(perk: StringName) -> bool:
	return armor != null and armor.has_perk(perk)


## Kg carried: the bag plus worn armor.
func carried_kg() -> float:
	return (inventory.total_weight() if inventory != null else 0.0) + (armor.total_weight() if armor != null else 0.0)


## Kg that maps to weight 1: max_carry_kg, raised by the carry perk.
func carry_capacity() -> float:
	return max_carry_kg * (ArmorSet.CARRY_MULT if has_perk(&"carry") else 1.0)


## How far a footstep carries to mobs (#131): running or walking upright, and crouch-walking. Tunable.
const FOOTSTEP_RADIUS := 140.0
const FOOTSTEP_CROUCH_RADIUS := 40.0


## How far mobs can hear this player's footsteps right now (#131): 0 when airborne or standing still. Crouch-walking
## uses the small radius, halved by the legs `quiet` perk; boots `silent` make footsteps inaudible (0).
func footstep_radius() -> float:
	if not is_on_floor() or absf(velocity.x) <= 1.0 or has_perk(&"silent"):
		return 0.0
	if crouching:
		return FOOTSTEP_CROUCH_RADIUS * (ArmorSet.QUIET_MULT if has_perk(&"quiet") else 1.0)
	return FOOTSTEP_RADIUS


## How far away world sounds can be heard (Sfx positional range), raised by the ears perk.
func audible_range() -> float:
	return Sfx.MAX_DISTANCE * (ArmorSet.EARS_MULT if has_perk(&"ears") else 1.0)


func _sync_weight() -> void:
	if carry_capacity() > 0.0:
		weight = clampf(carried_kg() / carry_capacity(), 0.0, OVERLOAD_WEIGHT)
	else:
		var empty := (inventory == null or inventory.items().is_empty()) and (armor == null or armor.pieces().is_empty())
		weight = 0.0 if empty else OVERLOAD_WEIGHT


## Whatever dealt the last hit (a mob, a grenade...), kept for the raid summary's killer (#139). Null = unknown.
var last_damage_source: Node = null
## What a kill of this avatar is called on the killer's raid summary (#268, PvP): never its name or id.
const KILL_LABEL := "Player"
## The direction of the last hit (#264: the server's damage event tells the victim this and the amount, nothing else).
var last_damage_dir := Vector2.ZERO


## Name on the raid summary (#139): another player's avatar killed in a networked raid (#268).
func kill_label() -> String:
	return KILL_LABEL


func take_damage(amount: float, dir: Vector2 = Vector2.ZERO, _at: Vector2 = Vector2.ZERO, source: Node = null) -> void:
	if amount <= 0.0 or hp <= 0.0:
		return
	last_damage_source = source
	last_damage_dir = dir
	if armor != null:
		amount = armor.absorb(amount) # worn armor soaks part of the hit and wears (#14)
	hp = maxf(hp - amount, 0.0)
	cancel_med()
	cancel_equip() # a hit interrupts an armor swap too (#180)
	cancel_attach() # and an attachment swap (#380)
	_sfx(&"player_death" if hp <= 0.0 else &"player_hurt")
	damaged.emit(amount)
	if hp <= 0.0:
		cancel_equip() # no armor swap (or HUD ring) on a dead player
		cancel_attach()
		died.emit()


## This avatar's own cues (positionless): never on the server's avatar, whose player hears them on their own client
## (#814, NetClient).
func _sfx(sound: StringName, volume_db := 0.0, pitch := 1.0) -> void:
	if net_role != NetRole.SERVER:
		Sfx.play(sound, volume_db, pitch)


## The gun in hand's shot, its carried item `worn` (null: none): the gun's pitch, and a suppressor quietens it (#380).
func play_shot_sound(worn: ItemStack) -> void:
	_sfx(&"shot", Attachments.shot_db(worn), gun.shot_pitch)


# --- loop -----------------------------------------------------------------

func _input(event: InputEvent) -> void:
	MouseCapture.handle_event(event)
	var mm := event as InputEventMouseMotion
	if mm != null and quick.is_open():
		quick.point_mouse(mm.relative) # the open quick-use wheel aims with the mouse (#182)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		MouseCapture.release()


## Flashlight (#61): on at the start of a raid; V toggles it. Mobs notice a lit player from further away
## (Mob.notice_range_for). The light itself is the Flashlight node Main adds in a dark raid.
var flashlight_on := true
## Its battery (#143): drains while on; a spare from the bag swaps in by itself when it runs dry (#347). An empty battery will not turn on.
var battery := FlashlightBattery.new()


func toggle_flashlight() -> void:
	if not flashlight_on and battery.is_empty():
		_sfx(&"empty_click")
		return
	flashlight_on = not flashlight_on
	_sfx(&"flashlight_click")


func _unhandled_input(event: InputEvent) -> void:
	if net_role != NetRole.OFFLINE:
		return # slice 1 networked raid: movement only (no weapon keys, wheel, flashlight, battery or debug keys)
	var mb := event as InputEventMouseButton
	if mb != null and mb.pressed and (mb.button_index == MOUSE_BUTTON_WHEEL_DOWN or mb.button_index == MOUSE_BUTTON_WHEEL_UP):
		_wheel_step(1 if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN else -1)
		get_viewport().set_input_as_handled()
		return
	var pg := event as InputEventPanGesture
	if pg != null and pg.delta.y != 0.0:
		var now: int = debounce_clock.call()
		if now - _last_pan_msec > PAN_RESET_MSEC: # a new scroll: forget a stale partial one
			_pan_accum = 0.0
		_last_pan_msec = now
		if now - _last_pan_step_msec < PAN_REPEAT_MSEC: # momentum tail of the last step: drop it
			_pan_accum = 0.0
		else:
			_pan_accum += pg.delta.y
			if absf(_pan_accum) >= PAN_STEP:
				_last_pan_step_msec = now
				_wheel_step(1 if _pan_accum > 0.0 else -1)
				_pan_accum = 0.0
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("flashlight"):
		toggle_flashlight()
		return
	for i in MAX_SLOTS:
		if event.is_action_pressed("weapon_%d" % (i + 1)):
			select_slot(i)
			return
	if not DebugGate.on():
		return
	if event.is_action_pressed("weight_up"):
		weight = clampf(snappedf(weight + weight_step, 0.05), 0.0, OVERLOAD_WEIGHT)
	elif event.is_action_pressed("weight_down"):
		weight = clampf(snappedf(weight - weight_step, 0.05), 0.0, OVERLOAD_WEIGHT)


## One wheel (or trackpad) step, ignored while looting and dropped if it follows the previous one by less than WHEEL_REPEAT_MSEC.
func _wheel_step(dir: int) -> void:
	if looting: # the loot / bag panel is open: the wheel is free for it (keys 1-3 still switch)
		return
	var now: int = debounce_clock.call()
	if now - _last_wheel_msec < WHEEL_REPEAT_MSEC:
		return
	_last_wheel_msec = now
	cycle_slot(dir)


func _physics_process(delta: float) -> void:
	input = NetInput.sample_local(self) # once per tick, where the movement code used to read Input
	_tick_move_timers(delta)
	tick_gun_timers(delta)
	_update_aim()
	_update_melee(delta, input)
	_update_med(delta, input)
	_update_equip(delta, input)
	_update_attach(delta, input)
	_tick_battery(delta)
	_update_quick_keys(delta)
	if on_ladder:
		_ladder_physics(delta)
	else:
		_normal_physics(delta)
	_update_gun(delta, input)
	queue_redraw()


## Movement timers, ticked by every step (a network replay too). Gun and visual timers tick separately, so a replay
## never speeds up the gun.
func _tick_move_timers(delta: float) -> void:
	_coyote = maxf(_coyote - delta, 0.0)
	_jump_buffer = maxf(_jump_buffer - delta, 0.0)
	_ladder_jump_buffer = maxf(_ladder_jump_buffer - delta, 0.0)
	if input.jump_pressed():
		_ladder_jump_buffer = jump_buffer_time
	if _drop_timer > 0.0:
		_drop_timer -= delta
		if _drop_timer <= 0.0 and not on_ladder:
			_collide_platforms(true)


## Fire cooldown, weapon switch, recoil and muzzle flash: one tick. A predicted avatar's is NetClient's to call.
func tick_gun_timers(delta: float) -> void:
	_fire_cd = maxf(_fire_cd - delta, 0.0)
	_switch_timer = maxf(_switch_timer - delta, 0.0)
	_recoil = move_toward(_recoil, 0.0, 30.0 * delta)
	_flash = maxf(_flash - delta, 0.0)


func _update_aim() -> void:
	if quick.is_open():
		return # the open quick-use wheel owns the stick and the mouse (#182)
	if InputDevice.is_pad() and NetInput.keys_taken(self):
		return # the pad is the Dev call page's: the aim stays where it was (#778)
	if not InputDevice.is_pad():
		pad_aiming = false
	else:
		var stick := Input.get_vector(&"aim_left", &"aim_right", &"aim_up", &"aim_down", PAD_AIM_DEADZONE)
		if stick != Vector2.ZERO:
			pad_aiming = true
			aim_angle = stick.angle()
			if absf(stick.x) > 0.05:
				facing = signf(stick.x)
	if pad_aiming:
		return
	var to_mouse := get_global_mouse_position() - (global_position + shoulder_local())
	if to_mouse.length_squared() > 1.0:
		aim_angle = to_mouse.angle()
	if absf(to_mouse.x) > 1.0:
		facing = signf(to_mouse.x)


## Aim from the local mouse or pad (a PREDICTED avatar, before its input frame is sampled).
func update_local_aim() -> void:
	_update_aim()


## Where the aim points: the cursor, or a point pad_aim_radius() out along a stick aim.
func aim_target() -> Vector2:
	if pad_aiming:
		return global_position + shoulder_local() + Vector2.from_angle(aim_angle) * pad_aim_radius()
	return get_global_mouse_position()


## How far out the right-stick aim point sits: PAD_AIM_RADIUS, further with a scope on the gun in hand (#380).
func pad_aim_radius() -> float:
	return Attachments.pad_aim_radius(gun_stack(), PAD_AIM_RADIUS)


## The camera's base cursor lead (GameCamera's defaults): the fraction of the cursor offset and its cap in px. A scope on
## the gun in hand raises both (#380); GameCamera and, online, the server's sight rect read look_ahead_cap().
const LOOK_AHEAD_FACTOR := 0.22
const LOOK_AHEAD_CAP := 80.0


## The camera's cursor lead fraction with the gun in hand: LOOK_AHEAD_FACTOR, or a scope's larger one (#380).
func look_ahead_factor() -> float:
	return Attachments.look_factor(gun_stack(), LOOK_AHEAD_FACTOR)


## The camera's cursor lead cap in px with the gun in hand: LOOK_AHEAD_CAP, or a scope's larger one (#380). Online the
## server grows this avatar's sight rect by it (NetServer.sight_rect).
func look_ahead_cap() -> float:
	return Attachments.look_cap(gun_stack(), LOOK_AHEAD_CAP)


## How far mobs hear this player's next shot, as a multiplier on their gunfire range: a suppressor on the gun in hand
## halves it (#380). Mob._on_candidate_shot reads it; on a server it is the server avatar's own gun, never a client's word.
func shot_noise_mult() -> float:
	return Attachments.noise_mult(gun_stack())


## A pad user in a loot panel or the bag (#102): A and Y drive the panel, so they don't jump or reload.
func _pad_in_panel() -> bool:
	return looting and InputDevice.is_pad()


func _jump_held() -> bool:
	return input.jump_held() or input.up_held()


func _ladder_here() -> bool:
	return _level != null and (_level.is_ladder_at(global_position + Vector2(0, -14)) \
		or _level.is_ladder_at(global_position + Vector2(0, -2)))


func _normal_physics(delta: float) -> void:
	var dir := input.move_x
	var grounded := _floor
	if grounded:
		_coyote = coyote_time
		_jumping = false

	# Ladder grab: W while overlapping a ladder, or S while standing on a ladder top.
	if _level != null:
		if input.up_held() and _ladder_here() and _can_grab_ladder():
			_grab_ladder()
			return
		if input.down_held() and grounded \
				and _level.is_ladder_at(global_position + Vector2(0, 4)) \
				and not input.jump_held() and _can_grab_ladder(true):
			_ladder_jump_buffer = 0.0 # climbing down: a Space tapped before landing must not throw you off (#13)
			_grab_ladder()
			return

	# Jump input: Space always, W when no ladder is in reach.
	if (input.jump_pressed() or input.up_pressed()) and not _pad_in_panel():
		_jump_buffer = jump_buffer_time

	# Drop through one-way platforms: S + jump.
	if _jump_buffer > 0.0 and grounded and input.down_held() \
			and _level != null and _level.is_platform_at(global_position + Vector2(0, 4)):
		_jump_buffer = 0.0
		_ladder_jump_buffer = 0.0
		_coyote = 0.0
		_drop_timer = drop_through_time
		_collide_platforms(false)
		position.y += 1.0

	# Crouch (grounded only); stay crouched if there is no headroom.
	var want_crouch := grounded and input.down_held()
	if want_crouch != crouching:
		if want_crouch or _can_stand():
			_set_crouch(want_crouch)

	# Horizontal
	var target := dir * max_run_speed()
	var accel: float
	if grounded:
		accel = ground_accel if dir != 0.0 else ground_decel
	else:
		accel = air_accel if dir != 0.0 else air_decel
	if _knock_frames > 0: # a knockback (#189) overrides input and friction for its frames
		_knock_frames -= 1
		velocity.x = _knock_vx
	else:
		velocity.x = move_toward(velocity.x, target, accel * delta)

	# Jump (buffered + coyote)
	if _jump_buffer > 0.0 and _coyote > 0.0:
		if crouching and _can_stand():
			_set_crouch(false)
		if not crouching:
			velocity.y = -jump_velocity()
			_jump_buffer = 0.0
			_ladder_jump_buffer = 0.0
			_coyote = 0.0
			_jumping = _jump_held() # a key already released at take-off gives the full jump (#13)
			if _move_sfx():
				Sfx.play(&"jump", SFX_MOVE_DB)

	# Variable jump height: cut upward speed once when the key is released.
	if _jumping:
		if velocity.y >= 0.0:
			_jumping = false
		elif not _jump_held():
			velocity.y *= jump_cut_mult
			_jumping = false

	var g := gravity * (fall_gravity_mult if velocity.y > 0.0 else 1.0)
	velocity.y = minf(velocity.y + g * delta, max_fall_speed)
	var fall_speed := velocity.y
	move_and_slide()
	_floor = is_on_floor()
	if _floor:
		_off_ladder = false
	if _move_sfx():
		_sfx_after_move(grounded, fall_speed, delta)


## Grabbing stands the player up, so a crouched player needs headroom to do it.
## Going down from a ladder top, the stand-up happens one crouch-height lower.
func _can_grab_ladder(down := false) -> bool:
	if not crouching or _can_stand():
		return true
	return down and _can_stand(_stand_drop())


func _stand_drop() -> Vector2:
	return Vector2(0, STAND_SIZE.y - CROUCH_SIZE.y)


func _grab_ladder() -> void:
	var x_ref := global_position + Vector2(0, -2) if _ladder_here() else global_position + Vector2(0, 4)
	if crouching:
		if not _can_stand():
			position += _stand_drop()
		_set_crouch(false)
	on_ladder = true
	_jumping = false
	_ladder_x = _level.column_center_x(x_ref)
	velocity = Vector2.ZERO
	_collide_platforms(false) # climb through ladder tops


func _release_ladder() -> void:
	on_ladder = false
	_off_ladder = not is_on_floor()
	if _drop_timer <= 0.0:
		_collide_platforms(true)


func _ladder_physics(delta: float) -> void:
	var v := input.move_y
	var dir := input.move_x
	velocity = Vector2(0.0, v * climb_velocity())
	var snap_dx := move_toward(global_position.x, _ladder_x, ladder_snap_speed * delta) - global_position.x
	if snap_dx != 0.0:
		move_and_collide(Vector2(snap_dx, 0.0)) # slide to the rung by collision, never through a wall

	if _ladder_jump_buffer > 0.0 and not _pad_in_panel():
		_release_ladder()
		_jump_buffer = 0.0
		_ladder_jump_buffer = 0.0
		velocity = Vector2(dir * max_run_speed(), -jump_velocity() * 0.75)
		_jumping = _jump_held()
		if _move_sfx():
			Sfx.play(&"jump", SFX_MOVE_DB)
		move_and_slide()
		_floor = is_on_floor()
		return

	var climb_from := global_position.y
	move_and_slide()
	_floor = is_on_floor()
	if _move_sfx():
		_sfx_climb(absf(global_position.y - climb_from)) # actual movement: silent against a ceiling

	var still_on := _ladder_here() or _level.is_ladder_at(global_position + Vector2(0, 4))
	if not still_on:
		_release_ladder() # climbed off the top or slid off the bottom
	elif is_on_floor() and (v > 0.0 or (dir != 0.0 and v == 0.0)):
		_release_ladder() # reached the bottom, or walked off


## On a ladder, or off one (a hop, a fall) with no floor touched since: what melee mobs cannot be cheesed by (#775).
## Not in get_move_state: only a mob reads it, and mobs run where the avatar is authoritative (offline, server).
func is_ladder_camper() -> bool:
	return on_ladder or _off_ladder


func _can_stand(offset := Vector2.ZERO) -> bool:
	var q := PhysicsShapeQueryParameters2D.new()
	var rect := RectangleShape2D.new()
	rect.size = STAND_SIZE - Vector2(2, 2)
	q.shape = rect
	q.transform = Transform2D(0.0, global_position + offset + Vector2(0, -STAND_SIZE.y / 2.0 - 1.0))
	q.collision_mask = Layers.WORLD
	q.exclude = [get_rid()]
	return get_world_2d().direct_space_state.intersect_shape(q, 1).is_empty()


func _collide_platforms(on: bool) -> void:
	collision_mask = (collision_mask | Layers.PLATFORM) if on else (collision_mask & ~Layers.PLATFORM)


func _set_crouch(on: bool) -> void:
	crouching = on
	var size := CROUCH_SIZE if on else STAND_SIZE
	_shape.size = size
	_collider.position = Vector2(0, -size.y / 2.0)


# --- network roles (#154) -----------------------------------------------------

## Movement sounds play for the local player only: never on the server, a puppet, or a silent replay.
func _move_sfx() -> bool:
	return not _replaying and (net_role == NetRole.OFFLINE or net_role == NetRole.PREDICTED)


## One movement step on `frame` (SERVER and PREDICTED): the same movement code an OFFLINE player runs each tick,
## without guns, meds, grenades or melee. Must run inside the physics frame (move_and_slide uses the physics delta
## only there).
func step_movement(frame: NetInput, delta: float) -> void:
	assert(Engine.is_in_physics_frame(), "Player.step_movement outside the physics frame")
	input = frame
	if net_role != NetRole.OFFLINE and not _replaying:
		aim_angle = frame.aim
		if absf(cos(frame.aim)) > 0.05:
			facing = signf(cos(frame.aim))
	_tick_move_timers(delta)
	if on_ladder:
		_ladder_physics(delta)
	else:
		_normal_physics(delta)
	queue_redraw()


## Drains the flashlight battery and advances a swap; the light goes off when it runs dry (#143). The one code path
## for offline (_physics_process) and a server avatar (step_combat), so both drain alike (#326).
func _tick_battery(delta: float) -> void:
	if battery.tick(delta, flashlight_on, inventory):
		flashlight_on = false
		_sfx(&"empty_click")


## One combat step on `frame` (#262 W1; S2 calls it for a SERVER avatar after step_movement): gun timers, the frame's
## weapon slot and flashlight press, melee, the med and armor-equip cancels, and the gun, all read from `frame`, never
## from Input. An OFFLINE player runs these pieces from _physics_process on its sampled frame (its weapon keys and
## flashlight act as input events in _unhandled_input there). The battery drains here too (#326), as offline. Not
## stepped here: the quick keys, which offline still read Input through QuickSlots.sample_keys and on a networked server
## arrive as MED and THROW raid intents (#267 D3, RaidIntents); the battery swap is the server tick's (#347).
func step_combat(frame: NetInput, delta: float) -> void:
	tick_gun_timers(delta)
	if frame.slot != slot:
		select_slot(frame.slot)
	if frame.flashlight_pressed():
		toggle_flashlight()
	_update_melee(delta, frame)
	_update_med(delta, frame)
	_update_equip(delta, frame)
	_update_attach(delta, frame)
	_tick_battery(delta)
	_update_gun(delta, frame)


## The frame a combat step reads: `frame` when given; otherwise an OFFLINE player's controls read from Input right now
## (a call outside the physics tick, such as the bag UI starting an equip, sees what Input shows at that moment), or a
## network role's last frame.
func _combat_frame(frame: NetInput) -> NetInput:
	if frame != null:
		return frame
	return NetInput.sample_controls(self) if net_role == NetRole.OFFLINE else input


## A silent re-simulation of an unacked frame after a reconciliation (PREDICTED).
func replay_movement(frame: NetInput, delta: float) -> void:
	_replaying = true
	step_movement(frame, delta)
	_replaying = false


## Everything the movement step reads or writes, as one Array (snapshot own-state and prediction record). The last field
## is the carried weight (#264: a server avatar carries its kit, so the predicting client must run at the same weight).
func get_move_state() -> Array:
	return [global_position, velocity, _floor, on_ladder, _ladder_x, crouching, _coyote, _jump_buffer,
		_ladder_jump_buffer, _jumping, _drop_timer, collision_mask & Layers.PLATFORM != 0, weight]


## Restore a get_move_state() Array. The engine's floor contact cannot be set directly: a grounded state re-snaps to
## the floor (apply_floor_snap), an airborne one clears a stale contact with a tiny upward slide.
func set_move_state(s: Array) -> void:
	if s.size() != MOVE_STATE_FIELDS:
		return
	var pos: Vector2 = s[0]
	var vel: Vector2 = s[1]
	_floor = bool(s[2])
	on_ladder = bool(s[3])
	_ladder_x = float(s[4])
	if crouching != bool(s[5]):
		_set_crouch(s[5])
	_coyote = float(s[6])
	_jump_buffer = float(s[7])
	_ladder_jump_buffer = float(s[8])
	_jumping = bool(s[9])
	_drop_timer = float(s[10])
	_collide_platforms(bool(s[11]))
	weight = float(s[12])
	global_position = pos
	if _floor:
		apply_floor_snap()
	elif is_on_floor():
		velocity = Vector2(0.0, -1.0)
		move_and_slide()
		global_position = pos
	velocity = vel


## True when two movement states match: positions and velocities within `eps`, every flag equal, the same weight.
static func same_move_state(a: Array, b: Array, eps: float) -> bool:
	if a.size() != MOVE_STATE_FIELDS or b.size() != MOVE_STATE_FIELDS:
		return false
	if (a[0] as Vector2).distance_to(b[0]) > eps or (a[1] as Vector2).distance_to(b[1]) > eps:
		return false
	if absf(float(a[12]) - float(b[12])) > 1e-6:
		return false
	for i in [2, 3, 5, 9, 11]:
		if bool(a[i]) != bool(b[i]):
			return false
	return true


## The combat part of this avatar's own state (#264, the snapshot's own-state): [hp, ammo (current magazine), reloading,
## reload progress 0..1, slot, flashlight on (#269: the server owns the V toggle; the client only shows it), battery
## charge 0..1 and swap progress 0..1 (#326: the server owns the battery; the client's HUD only shows it), gun in hand
## jammed (#814: the client's mirrored gun has no durability)].
func combat_state() -> Array:
	return [hp, ammo, reloading, reload_progress, slot, flashlight_on, battery.charge,
		battery.swap_progress if battery.swapping else 0.0, gun_jammed()]


## This avatar as another client draws it: [peer id, position, crouching, on_ladder, facing, aim, grounded, moving,
## flashlight on]. Only an avatar in sight is a puppet, so its light state tells no one what sight does not already show.
func puppet_entry(peer_id: int) -> Array:
	return [peer_id, global_position, crouching, on_ladder, facing, aim_angle, _floor, absf(velocity.x) > 10.0, flashlight_on]


## Pose a PUPPET from an entry; its drawing reads these fields, never its own physics.
func apply_puppet(e: Array) -> void:
	if e.size() != PUPPET_FIELDS:
		return
	global_position = e[1]
	if crouching != bool(e[2]):
		_set_crouch(e[2])
	on_ladder = e[3]
	facing = e[4]
	aim_angle = e[5]
	_puppet_grounded = e[6]
	_puppet_moving = e[7]
	flashlight_on = bool(e[8]) # the Flashlight node shows it; a puppet's battery never ticks, so it neither drains nor flickers
	queue_redraw()


## Show a reconciliation correction as an offset that decays to zero over `decay_sec` (PREDICTED).
func set_draw_offset(offset: Vector2, decay_sec: float) -> void:
	draw_offset = offset
	_draw_offset_speed = offset.length() / decay_sec if decay_sec > 0.0 else 0.0
	queue_redraw()


## Shrink the correction offset toward zero (once per client tick).
func decay_draw_offset(delta: float) -> void:
	if draw_offset != Vector2.ZERO:
		draw_offset = draw_offset.move_toward(Vector2.ZERO, _draw_offset_speed * delta)
		queue_redraw()


# --- gun ------------------------------------------------------------------

## Equip up to MAX_SLOTS guns (copied, so tuning one player's gun never touches the registry); each magazine starts from its item's remembered count (full if never fired).
## Each gun's stats include what its carried item has mounted (#380, Attachments.effective).
func equip(defs: Array) -> void:
	guns.clear()
	_mags.clear()
	_att_keys.clear()
	for d in defs.slice(0, MAX_SLOTS):
		var st := _gun_stack((d as GunDef).id)
		var g := Attachments.effective(d as GunDef, st)
		guns.append(g)
		_mags.append(_carried_mag(g))
		_att_keys.append(Attachments.key(st))
	slot = 0
	reloading = false
	reload_progress = 0.0
	_switch_timer = 0.0


## Mid-raid re-equip (#47): `defs` is the full gun list now carried, in slot order. Guns still held (by id) keep their
## magazine, new guns start from their item's remembered magazine (full if never fired), and the gun in hand stays selected if still carried, else slot 0. A reload is
## cancelled only when the gun in hand changes.
## A held gun whose mounted attachments changed (#380: a mount or removal emits inventory.changed) is rebuilt from `defs`
## with the new stats (Attachments.effective) and keeps its magazine count, cut to a smaller magazine (Attachments.detach
## already put the spare rounds in the bag).
func sync_guns(defs: Array) -> void:
	var old_id: StringName = gun.id if gun != null else &""
	var held := {}
	for i in guns.size():
		held[guns[i].id] = [guns[i], _mags[i], _att_keys[i] if i < _att_keys.size() else ""]
	var new_guns: Array[GunDef] = []
	var new_mags: Array[int] = []
	var new_keys: Array[String] = []
	for d in defs.slice(0, MAX_SLOTS):
		var def := d as GunDef
		var st := _gun_stack(def.id)
		var k := Attachments.key(st)
		if held.has(def.id) and held[def.id][2] == k:
			new_guns.append(held[def.id][0])
			new_mags.append(held[def.id][1])
		elif held.has(def.id):
			var g := Attachments.effective(def, st)
			new_guns.append(g)
			new_mags.append(clampi(held[def.id][1], 0, g.magazine_size))
		else:
			var g := Attachments.effective(def, st)
			new_guns.append(g)
			new_mags.append(_carried_mag(g))
		new_keys.append(k)
	guns = new_guns
	_mags = new_mags
	_att_keys = new_keys
	slot = 0
	for i in guns.size():
		if guns[i].id == old_id:
			slot = i
	var new_id: StringName = gun.id if gun != null else &""
	if new_id != old_id:
		reloading = false
		reload_progress = 0.0
		_fire_cd = 0.0
		_switch_timer = switch_time if gun != null else 0.0


## Rounds in slot i's magazine (0 for an empty slot). Read-only view for the HUD weapon bar (#59).
func mag(i: int) -> int:
	return _mags[i] if i >= 0 and i < _mags.size() else 0


## Mouse wheel (#59): step to the next (dir = 1) or previous (dir = -1) held gun, wrapping and skipping
## empty slots. Same rules as select_slot (switch time, cancels a reload). No-op with fewer than two guns.
func cycle_slot(dir: int) -> void:
	if guns.size() < 2 or dir == 0:
		return
	select_slot(posmod(slot + signi(dir), guns.size()))


## The inventory item for a gun id, or null (no inventory, or a debug gun that is not carried).
func _gun_stack(id: StringName) -> ItemStack:
	if inventory == null:
		return null
	for s in inventory.items():
		if s.def.id == id:
			return s
	return null


## Starting magazine for a newly equipped gun: what its item remembers, else full.
func _carried_mag(g: GunDef) -> int:
	var st := _gun_stack(g.id)
	return clampi(st.mag, 0, g.magazine_size) if st != null and st.mag >= 0 else g.magazine_size


## Switch to a slot: takes switch_time, blocks firing, cancels a reload. No-op for the current or a missing slot.
func select_slot(i: int) -> void:
	if i == slot or i < 0 or i >= guns.size():
		return
	reloading = false
	reload_progress = 0.0
	slot = i
	_switch_timer = switch_time
	_fire_cd = 0.0


## Ammo items carried in the inventory.
func reserve_ammo() -> int:
	var n := 0
	if inventory != null:
		for s in inventory.items():
			if s.def.id == &"ammo":
				n += s.count
	return n


func _take_reserve(n: int) -> void:
	for s in inventory.items():
		if n <= 0:
			break
		if s.def.id != &"ammo":
			continue
		var took := mini(n, s.count)
		n -= took
		s.count -= took
		if s.count <= 0:
			inventory.remove(s)
		else:
			inventory.changed.emit() # weight changed
		items_used.emit(&"ammo", took)
	

func _can_reload() -> bool:
	return gun != null and not equipping and not attaching and ammo < gun.magazine_size and (reserve_ammo() > 0 or _debug_reserve())


## Debug builds keep an infinite reserve offline only: a network avatar's reloads always come out of its carried ammo.
func _debug_reserve() -> bool:
	return net_role == NetRole.OFFLINE and DebugGate.on()


func _finish_reload() -> void:
	var missing := gun.magazine_size - ammo
	var have := reserve_ammo()
	if have <= 0 and _debug_reserve():
		ammo += missing # debug builds keep the infinite reserve
	else:
		var n := mini(missing, have)
		_take_reserve(n)
		ammo += n


## The gun on one tick of `frame` (default: see _combat_frame).
func _update_gun(delta: float, frame: NetInput = null) -> void:
	var f := _combat_frame(frame)
	if med_using or equipping or attaching or quick.is_open():
		_prev_fire = f.fire_held()
		return # no shooting while using a med or swapping (a fresh fire press cancels those in their own update)
	var down := f.fire_held()
	if down and not _prev_fire:
		_semi_pending = true
	elif not down:
		_semi_pending = false
	_prev_fire = down
	if gun == null:
		return
	var server := net_role == NetRole.SERVER # a server avatar's trigger is its frame alone: no mouse on a dedicated server
	var trigger := down and (server or MouseCapture.trigger_live()) and not looting
	if (ammo <= 0 or gun_jammed()) and not switching and trigger and not _sfx_trigger_down:
		_sfx(&"empty_click") # trigger pulled on an empty or jammed gun
	_sfx_trigger_down = trigger
	if reloading:
		_reload_timer -= delta
		reload_progress = 1.0 - _reload_timer / gun.reload_time
		if _reload_timer <= 0.0:
			reloading = false
			reload_progress = 0.0
			_finish_reload()
			_sfx(&"reload_finish")
		return
	if switching:
		return
	if f.reload_pressed() and _can_reload() and not _pad_in_panel():
		_start_reload()
		return
	if down and not looting and (gun.auto or _semi_pending) and (server or MouseCapture.can_fire()) and _fire_cd <= 0.0:
		if gun_jammed():
			pass # jammed (#99): clicks above, no shot, until repaired
		elif ammo > 0:
			_fire()
		elif _can_reload():
			_start_reload()


## The carried item of the gun in hand (null with no gun, no inventory, or a debug gun that is not carried).
func gun_stack() -> ItemStack:
	return _gun_stack(gun.id) if gun != null else null


## A predicted avatar's mirrored stacks carry no durability: the server says whether the gun in hand is jammed (#814).
var server_jammed := false


## Gun in hand at 0 durability (#99).
func gun_jammed() -> bool:
	var st := gun_stack()
	return server_jammed or (st != null and st.jammed())


func _start_reload() -> void:
	_sfx(&"reload_start")
	reloading = true
	_reload_timer = gun.reload_time
	reload_progress = 0.0


func _fire() -> void:
	var worn := gun_stack()
	if worn != null and worn.max_durability > 0.0:
		worn.durability = maxf(worn.durability - 1.0, 0.0) # each shot wears 1 point (#99)
	ammo -= 1
	if ammo <= 0 and _can_reload():
		_start_reload() # empty after this shot: reload now, not on the next trigger pull
	_fire_cd = 1.0 / gun.fire_rate
	_semi_pending = false
	var spread := gun.spread_deg
	if not is_on_floor() and not on_ladder:
		spread = air_spread_deg
	elif crouching:
		spread *= crouch_spread_mult
	if worn != null:
		spread *= worn.spread_mult() # a worn gun scatters (#99)
	var offset_deg := 0.0
	if spread_provider.is_valid(): # a non-number or non-finite offset fires straight instead of a NaN bullet
		var given: Variant = spread_provider.call(spread)
		if (given is float or given is int) and is_finite(float(given)):
			offset_deg = float(given)
	else:
		offset_deg = randf_range(-spread, spread) # OFFLINE: exactly as before (N12)
	var ang := aim_angle + deg_to_rad(offset_deg)
	var dir := Vector2.from_angle(ang)
	var b := Projectile.new()
	b.setup(global_position + shoulder_local(), muzzle_global(), dir * gun.bullet_speed, gun.damage, [get_rid()])
	b.hit_mask = shot_hit_mask
	b.shooter = self
	get_parent().add_child(b)
	projectile_spawned.emit(b)
	_recoil = gun.recoil_kick
	_flash = 0.04
	if net_role != NetRole.SERVER: # a dedicated server draws nothing
		CombatFeedback.eject_casing(get_parent(), global_position + shoulder_local(), -1.0 if absf(aim_angle) > PI / 2.0 else 1.0)
	play_shot_sound(worn)
	shot_fired.emit(dir)


# --- meds (#32) ---------------------------------------------------------
# Simulation-side: the heal is applied here; the HUD only reads med_using / med_progress.

const MED_SPEED_MULT := 0.5

var med_using := false
var med_progress := 0.0 # 0..1 while using a med
var _med_stack: ItemStack
var _med_timer := 0.0


## The smallest med whose heal covers the missing HP; when none does, the largest. Null with no meds.
func best_med() -> ItemStack:
	if inventory == null:
		return null
	var missing := max_hp - hp
	var best: ItemStack = null
	for s in inventory.items():
		if s.def.heal <= 0.0:
			continue
		if best == null:
			best = s
		elif best.def.heal < missing:
			if s.def.heal > best.def.heal:
				best = s
		elif s.def.heal >= missing and s.def.heal < best.def.heal:
			best = s
	return best


## Start using `stack` (default: the best med). Refused at full HP, dead, mid-use, mid-reload, with no meds, or for
## a stack that is not a med in the bag (#182: the quick-use selection is only intent; this re-checks it).
func start_med(stack: ItemStack = null) -> bool:
	if med_using or equipping or attaching or reloading or hp <= 0.0 or hp >= max_hp:
		return false
	var m := stack if stack != null else best_med()
	if m == null or inventory == null or not inventory.items().has(m) or m.def.heal <= 0.0 or m.def.use_time <= 0.0:
		return false
	_med_stack = m
	_med_timer = m.def.use_time
	med_using = true
	med_progress = 0.0
	_sfx(&"med_start")
	return true


## Abort the use; the item is kept.
func cancel_med() -> void:
	if not med_using:
		return
	med_using = false
	med_progress = 0.0
	_med_stack = null
	_sfx(&"med_cancel")


## The med on one tick of `frame` (default: see _combat_frame): fire held, or a jump or up press, cancels it.
func _update_med(delta: float, frame: NetInput = null) -> void:
	if not med_using:
		return # a med starts from the Heal quick key's tap (_update_quick_keys, #182)
	var f := _combat_frame(frame)
	if f.fire_held() or f.jump_pressed() or f.up_pressed():
		cancel_med()
		return
	_med_timer -= delta
	med_progress = clampf(1.0 - _med_timer / _med_stack.def.use_time, 0.0, 1.0)
	if _med_timer > 0.0:
		return
	var m := _med_stack
	med_using = false
	med_progress = 0.0
	_med_stack = null
	if not inventory.items().has(m):
		return # the item left the inventory mid-use: nothing to consume or heal with
	hp = minf(hp + m.def.heal, max_hp)
	m.count -= 1
	if m.count <= 0:
		inventory.remove(m)
	else:
		inventory.changed.emit()
	items_used.emit(m.def.id, 1)
	_sfx(&"med_done")


# --- armor swap in a raid (#180) ----------------------------------------
# Simulation-side, like start_med: the swap happens here when the timer runs out, and a hit, jump or shot cancels it
# (take_damage is where damage is decided, so the interruption lives with it). The HUD only reads equipping /
# equip_progress. The bag UI sends the intent (start_equip with a stack); this re-checks everything.

## Seconds to put on or swap a piece (the owner's 2-3 s).
const EQUIP_TIME := 2.5
## Feature switch: a swap that adds or removes a pockets piece changes the bag rows, which a raid cannot do yet, so
## it is refused. Flip to false once raid bags can grow and shrink mid-raid.
const EQUIP_REFUSES_POCKETS := true

var equipping := false
var equip_progress := 0.0 # 0..1 while equipping
var _equip_stack: ItemStack
var _equip_src: Inventory ## the grid _equip_stack started in (bag or pouch): completion needs it still there
var _equip_timer := 0.0
var _equip_fire_held := false ## fire down when the equip began, or in an open panel (#773): ignore it until released


## True if `stack` (armor in the bag or in a secure pouch) could be worn right now: the replaced piece must fit in the
## bag (for a bag piece, counting the room it frees; a pouch piece frees none, #409). That the pouch is the actor's own
## is RaidIntents' check.
func can_equip(stack: ItemStack) -> bool:
	if hp <= 0.0 or armor == null or inventory == null or stack == null or not ArmorSet.fits(stack):
		return false
	var src := stack.owner_inventory
	if src == null or not (src == inventory or src.secure) or not src.items().has(stack):
		return false
	var old := armor.piece(stack.def.armor_slot)
	if EQUIP_REFUSES_POCKETS and (stack.perk == &"pockets" or (old != null and old.perk == &"pockets")):
		return false
	if old == null:
		return true
	if src != inventory: # a pouch piece frees no bag room: the old piece needs a free spot as it is
		return not inventory.find_fit(old).is_empty()
	var pos := stack.pos
	var rot := stack.rotated
	inventory.remove(stack)
	var fits := not inventory.find_fit(old).is_empty()
	inventory.place(stack, pos, rot)
	return fits


## Start wearing `stack` from the bag or a secure pouch (#409). Refused when dead, busy (med, equip, attachment swap,
## reload) or when can_equip is false (no bag room for the replaced piece).
## `frame` (default: see _combat_frame) says whether fire is already down, so that press does not cancel the equip.
func start_equip(stack: ItemStack, frame: NetInput = null) -> bool:
	if equipping or attaching or med_using or reloading or not can_equip(stack):
		return false
	_equip_stack = stack
	_equip_src = stack.owner_inventory
	_equip_timer = EQUIP_TIME
	_equip_fire_held = _combat_frame(frame).fire_held()
	equipping = true
	equip_progress = 0.0
	_sfx(&"med_start")
	return true


## Abort the equip; both pieces stay where they were.
func cancel_equip() -> void:
	if not equipping:
		return
	equipping = false
	equip_progress = 0.0
	_equip_stack = null
	_equip_src = null
	_sfx(&"med_cancel")


## The armor equip on one tick of `frame` (default: see _combat_frame): a new fire press, or a jump or up press, cancels
## it. While a panel is open (`looting`) fire is a click on it, not a shot: it counts as down since before (#773).
func _update_equip(delta: float, frame: NetInput = null) -> void:
	if not equipping:
		return
	var f := _combat_frame(frame)
	var fire := f.fire_held()
	if not fire:
		_equip_fire_held = false
	elif looting:
		_equip_fire_held = true
	if (fire and not _equip_fire_held) or f.jump_pressed() or f.up_pressed():
		cancel_equip()
		return
	_equip_timer -= delta
	equip_progress = clampf(1.0 - _equip_timer / EQUIP_TIME, 0.0, 1.0)
	if _equip_timer > 0.0:
		return
	var s := _equip_stack
	var src := _equip_src
	equipping = false
	equip_progress = 0.0
	_equip_stack = null
	_equip_src = null
	# The grids changed mid-equip (item gone or moved, no room for the old piece).
	if s == null or s.owner_inventory != src or not can_equip(s):
		_sfx(&"med_cancel")
		return
	var old := armor.take_off(s.def.armor_slot)
	s.owner_inventory.remove(s)
	if old != null:
		inventory.auto_place(old) # can_equip guaranteed the room
	armor.wear(s) # changed -> _sync_weight, so soak and weight update now
	_sfx(&"med_done")


# --- attachment swap in a raid (#380) -----------------------------------
# Built like the armor equip: simulation-side, the swap happens here when the timer runs out. While it runs the gun
# does not fire, no reload, med or throw starts; a fresh fire press, a jump or up press, damage or death cancels it with
# no change (fire already held when it started, or pressed in an open panel, does not).
# No movement penalty. The HUD reads attaching / attach_progress.
# Offline the bag UI sends RaidIntents.ATTACH (Looting.attach), which validates and calls start_attach; a networked
# server applies the same intent on its avatar. Out of a raid the stash screen uses Profile.attach / detach (instant).

## Seconds one swap takes: mount, remove or replace.
const ATTACH_TIME := 3.0
## Seconds at the start of a swap in which a jump or up press does not cancel it: pad A starts the swap and is also
## jump, and online that jump can reach the server a tick or two after the ATTACH intent (they travel on separate
## channels). A fresh fire press still cancels at once.
const ATTACH_JUMP_GRACE := 0.15

var attaching := false
var attach_progress := 0.0 # 0..1 while attaching
var _attach_gun: ItemStack
var _attach_item: ItemStack ## null = a removal
var _attach_src: Inventory ## the grid _attach_item was in at the start: the completion requires it still there
var _attach_slot: StringName = &""
var _attach_timer := 0.0
var _attach_fire_held := false ## fire down when the swap began, or in an open panel (#773): ignore it until released
var _att_keys: Array[String] = [] ## per held gun: the Attachments.key its stats were built with


## True if the swap could be done right now: `gun` is in the bag; `item` (an attachment in the bag or a secure pouch)
## fits `slot` on it, a mounted one going to the bag; or, with `item` null, `slot` holds something and the bag has room
## for it (and an extended mag's spare rounds). That the pouch is the actor's own is RaidIntents' check when the swap
## starts; the completion also requires the attachment still in the grid it started in (_attach_src).
func can_attach(gun: ItemStack, item: ItemStack, slot: StringName) -> bool:
	if hp <= 0.0 or inventory == null or gun == null or not inventory.items().has(gun):
		return false
	if item == null:
		return Attachments.can_detach(gun, slot, inventory) == Attachments.OK
	var src := item.owner_inventory
	if src == null or not (src == inventory or src.secure):
		return false
	return Attachments.can_attach(gun, item, slot, inventory) == Attachments.OK


## Starts a timed swap on `gun` (a stack in the bag): mount `item` in `slot`, or with `item` null remove what is there.
## Refused when dead, busy (a reload, med, armor equip or another swap) or when can_attach is false. `frame` (default:
## see _combat_frame) says whether fire is already down, so that press does not cancel the swap. The API the bag UI
## (through Looting.attach / RaidIntents.ATTACH) and a networked server call.
func start_attach(gun: ItemStack, item: ItemStack, slot: StringName, frame: NetInput = null) -> bool:
	if attaching or equipping or med_using or reloading or not can_attach(gun, item, slot):
		return false
	_attach_gun = gun
	_attach_item = item
	_attach_slot = slot
	_attach_src = item.owner_inventory if item != null else null
	_attach_timer = ATTACH_TIME
	_attach_fire_held = _combat_frame(frame).fire_held()
	attaching = true
	attach_progress = 0.0
	_sfx(&"med_start")
	return true


## Abort the swap; the gun and the attachment stay as they were.
func cancel_attach() -> void:
	if not attaching:
		return
	_end_attach()
	_sfx(&"med_cancel")


func _end_attach() -> void:
	attaching = false
	attach_progress = 0.0
	_attach_gun = null
	_attach_item = null
	_attach_src = null
	_attach_slot = &""


## The swap on one tick of `frame` (default: see _combat_frame): a new fire press cancels it, and so does a jump or up
## press after the first ATTACH_JUMP_GRACE s. While a panel is open (`looting`) fire is a click on it, not a shot: it
## counts as down since before (#773). On completion everything is checked again (the gun still in the bag, the
## attachment still in the very grid it started in, room for what comes off); then the swap applies in one step, or
## nothing changes.
func _update_attach(delta: float, frame: NetInput = null) -> void:
	if not attaching:
		return
	var f := _combat_frame(frame)
	var fire := f.fire_held()
	if not fire:
		_attach_fire_held = false
	elif looting:
		_attach_fire_held = true
	var grace := ATTACH_TIME - _attach_timer < ATTACH_JUMP_GRACE # the pad A that started it may also read as jump
	if (fire and not _attach_fire_held) or ((f.jump_pressed() or f.up_pressed()) and not grace):
		cancel_attach()
		return
	_attach_timer -= delta
	attach_progress = clampf(1.0 - _attach_timer / ATTACH_TIME, 0.0, 1.0)
	if _attach_timer > 0.0001: # float ticks: 30 x 0.1 s is the full 3 s
		return
	var g := _attach_gun
	var item := _attach_item
	var slot := _attach_slot
	var src := _attach_src
	_end_attach()
	# The bag changed mid-swap, or the attachment left the grid it started in (online: maybe into another player's pouch).
	if (item != null and item.owner_inventory != src) or not can_attach(g, item, slot):
		_sfx(&"med_cancel")
		return
	if item == null:
		Attachments.detach(g, slot, inventory)
	else:
		Attachments.attach(g, item, slot, inventory)
	_refresh_gun_stats()
	_sfx(&"med_done")


## Rebuilds any held gun whose mounted attachments changed (the same rule as sync_guns, for a player with no
## inventory.changed hook): new stats, the magazine count kept and cut to a smaller magazine.
func _refresh_gun_stats() -> void:
	for i in guns.size():
		var st := _gun_stack(guns[i].id)
		var k := Attachments.key(st)
		var base := GunRegistry.get_def(guns[i].id)
		if base == null or (i < _att_keys.size() and _att_keys[i] == k):
			continue
		guns[i] = Attachments.effective(base, st)
		_mags[i] = clampi(_mags[i], 0, guns[i].magazine_size)
		while _att_keys.size() <= i:
			_att_keys.append("")
		_att_keys[i] = k


# --- grenades (#42) -----------------------------------------------------
# Simulation-side: the throw consumes the thrown item here. Q (throw_grenade) throws along the aim angle; holding it
# charges the speed from 120 to 420 px/s over 0.6 s, a tap throws at 120 (#183).

## Throw one of `stack` (default: the Throw quick key's selection) along aim_angle at `speed` (default: from the aim
## point distance). Always spawns a frag Grenade for now. Refused while looting, using a med, reloading or dead, or
## with no throwable. Returns the grenade, or null.
func throw_grenade(speed := -1.0, stack: ItemStack = null) -> Grenade:
	if throw_blocked():
		return null
	var s := stack if stack != null else quick_stack(ItemDef.QUICK_THROW)
	if s == null or inventory == null or not inventory.items().has(s) or s.def.quick_category != ItemDef.QUICK_THROW:
		return null # not a throwable in the bag (#182)
	if speed < 0.0:
		speed = Grenade.MIN_SPEED # a tap (#183); a held key passes Grenade.throw_speed(hold time)
	speed = clampf(speed, Grenade.MIN_SPEED, Grenade.MAX_SPEED) # the simulation never trusts a caller's (or later a client's) strength
	s.count -= 1
	if s.count <= 0:
		inventory.remove(s)
	else:
		inventory.changed.emit()
	items_used.emit(s.def.id, 1)
	var dir := Vector2.from_angle(aim_angle)
	var g := Grenade.new()
	g.thrower = self
	get_parent().add_child(g)
	g.global_position = global_position + shoulder_local()
	g.velocity = dir * speed
	grenade_thrown.emit(g)
	return g


# --- quick-use keys (#182) ----------------------------------------------
# F (Heal), Q (Throw) and X (Use): a tap uses the selected item of the category, a hold opens its wheel (QuickSlots).
# The selection is intent only; start_med / throw_grenade re-check the stack, so consuming stays in the simulation.

var quick := QuickSlots.new()
var _wheel_mouse_origin := Vector2.ZERO


## The stack a quick key would use now: the selected item's first stack; Heal falls back to best_med() (Auto), the
## other categories to the first listed item. Null when there is none.
func quick_stack(cat: StringName) -> ItemStack:
	var id := quick.effective_id(cat, inventory)
	if id != QuickSlots.AUTO:
		return QuickSlots.stack_of(inventory, id)
	return best_med() if cat == ItemDef.QUICK_HEAL else null


## A tap on a quick key. Use has no items yet (stims later): the match arm is the hook.
func use_quick(cat: StringName) -> bool:
	match cat:
		ItemDef.QUICK_HEAL:
			return start_med(quick_stack(cat))
		ItemDef.QUICK_THROW:
			return throw_grenade(Grenade.throw_speed(quick.released_charge), quick_stack(cat)) != null # hold to charge (#183)
	return false


## True while a throw could not start or continue (the same states throw_grenade refuses): a charge in progress is cancelled.
func throw_blocked() -> bool:
	return hp <= 0.0 or looting or med_using or equipping or attaching or reloading


## The Throw key's charge, 0..1 (the HUD bar).
func throw_charge_progress() -> float:
	return clampf(quick.charge / Grenade.CHARGE_TIME, 0.0, 1.0)


func _update_quick_keys(delta: float) -> void:
	var was_open := quick.is_open()
	for cat in quick.tick(delta, self, QuickSlots.sample_keys()):
		use_quick(cat)
	if was_open and not quick.is_open() and quick.mouse_used:
		get_viewport().warp_mouse(_wheel_mouse_origin) # the cursor flicked during the pick; put it back so the aim does not jump
	if quick.is_open() and not was_open:
		_wheel_mouse_origin = get_viewport().get_mouse_position()



# --- melee (#136) ---------------------------------------------------------
# Simulation-side: the strike picks its target and applies the damage here; the input only starts the swing.
# C (melee) slashes along the aim with any gun out or none, ammo untouched. A press starts a short wind-up and a small
# lunge, then the strike hits the nearest damageable whose body centre is within MELEE_RANGE of the shoulder, inside
# the MELEE_ARC_DEG cone around the aim, with no solid tile between. A mob still on PATROL (it has not noticed you)
# takes MELEE_BACKSTAB_MULT. Quiet: only mobs within MELEE_HEAR_RADIUS hear it (a gunshot carries 480 px).

const MELEE_DAMAGE := 35.0
const MELEE_BACKSTAB_MULT := 2.0
const MELEE_COOLDOWN := 0.45
const MELEE_WINDUP := 0.08
## Shoulder to target body centre: about one tile of reach past touching a human-sized mob.
const MELEE_RANGE := 28.0
## Half-angle of the slash cone around the aim.
const MELEE_ARC_DEG := 60.0
const MELEE_LUNGE_SPEED := 150.0
const MELEE_HEAR_RADIUS := 48.0
## The slash plays at the movement-sound level (#125's -12 dB footstep trim).
const MELEE_SFX_DB := -12.0
const MELEE_SLASH_TIME := 0.12

## Emitted when a swing resolves: the node it hit (null on a miss), the damage dealt and whether it was a backstab.
signal melee_struck(target: Node, damage: float, backstab: bool)

var _melee_cd := 0.0
var _melee_windup := 0.0
var _melee_dir := Vector2.RIGHT
var _slash_left := 0.0


## Seconds until the next swing is allowed.
func melee_cooldown() -> float:
	return _melee_cd


## Start a swing along aim_angle. Refused while dead, looting, mid-swing or on cooldown. Cancels a reload or a med
## use. Returns true when the swing starts; the strike lands MELEE_WINDUP later.
func melee() -> bool:
	if hp <= 0.0 or looting or _melee_cd > 0.0 or _melee_windup > 0.0:
		return false
	cancel_med()
	cancel_equip()
	if reloading:
		reloading = false
		reload_progress = 0.0
	_melee_cd = MELEE_COOLDOWN
	_melee_windup = MELEE_WINDUP
	_melee_dir = Vector2.from_angle(aim_angle)
	if not on_ladder:
		var lx := signf(_melee_dir.x) if absf(_melee_dir.x) > 0.2 else facing
		velocity.x = lx * maxf(absf(velocity.x), MELEE_LUNGE_SPEED)
	_sfx(&"melee_slash", MELEE_SFX_DB)
	return true


## Melee on one tick of `frame` (default: see _combat_frame): steps the swing timers, and a melee press swings.
func _update_melee(delta: float, frame: NetInput = null) -> void:
	_melee_cd = maxf(_melee_cd - delta, 0.0)
	_slash_left = maxf(_slash_left - delta, 0.0)
	if _melee_windup > 0.0:
		_melee_windup -= delta
		if _melee_windup <= 0.0:
			_melee_windup = 0.0
			melee_strike(_melee_dir)
	if _combat_frame(frame).melee_pressed():
		melee()


## The target a strike along `dir` would hit right now, or null.
func melee_target(dir: Vector2) -> Node2D:
	var from := global_position + shoulder_local()
	var space := get_world_2d().direct_space_state
	var best: Node2D = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group(&"damageable"):
		var t := n as Node2D
		if t == null or t == self or not t.has_method("damage_center") or not t.has_method("take_damage"):
			continue
		if t is Mob and (t as Mob).state == Mob.State.DEAD:
			continue
		var c: Vector2 = t.call("damage_center")
		var to := c - from
		var d := to.length()
		if d > MELEE_RANGE or d >= best_d:
			continue
		if d > 0.5 and absf(dir.angle_to(to)) > deg_to_rad(MELEE_ARC_DEG):
			continue
		if not space.intersect_ray(PhysicsRayQueryParameters2D.create(from, c, Layers.WORLD)).is_empty():
			continue # a solid tile in the way
		best = t
		best_d = d
	return best


## Resolve a swing along `dir`: damage the target, then let only mobs within MELEE_HEAR_RADIUS hear it.
func melee_strike(dir: Vector2) -> Node2D:
	_slash_left = MELEE_SLASH_TIME
	var from := global_position + shoulder_local()
	var t := melee_target(dir)
	var dmg := 0.0
	var backstab := false
	if t != null:
		backstab = t is Mob and (t as Mob).state == Mob.State.PATROL # not yet noticed you (not ALERT or FIGHT)
		dmg = MELEE_DAMAGE * (MELEE_BACKSTAB_MULT if backstab else 1.0)
		var c: Vector2 = t.call("damage_center")
		t.call("take_damage", dmg, dir, c, self)
		var killed := (t is Mob and (t as Mob).state == Mob.State.DEAD) or ("hp" in t and float(t.get("hp")) <= 0.0)
		Fx.spark(get_parent(), c, -dir, Color(1, 1, 1))
		CombatFeedback.on_hit(t, c, dmg, killed, self)
	for n in get_tree().get_nodes_in_group(&"damageable"):
		if n is Mob and n != t and (n as Mob).global_position.distance_to(from) <= MELEE_HEAR_RADIUS:
			(n as Mob).hear(from)
	melee_struck.emit(t, dmg, backstab)
	return t


# --- sound (#20) ----------------------------------------------------------

const SFX_STEP_DISTANCE := 24.0 # px of ground travel per footstep
const SFX_CLIMB_STEP := 14.0 # px of climbing per ladder rung sound
const SFX_LAND_MIN_SPEED := 120.0 # slower touchdowns are silent
const SFX_CROUCH_STEP_DB := -8.0 # relative to SFX_MOVE_DB
## Trim on the player's own movement sounds (step, jump, land) so they sit under gunfire and ambience (#125).
const SFX_MOVE_DB := -12.0

var _sfx_step := 0.0
var _sfx_climb_acc := 0.0
var _sfx_trigger_down := false # fire held last tick (a pull is an up -> down edge)


## Land (louder the faster the fall) or footsteps on a distance cadence.
func _sfx_after_move(was_grounded: bool, fall_speed: float, delta: float) -> void:
	if not is_on_floor():
		return
	if not was_grounded:
		if fall_speed >= SFX_LAND_MIN_SPEED:
			var k := clampf((fall_speed - SFX_LAND_MIN_SPEED) / maxf(max_fall_speed - SFX_LAND_MIN_SPEED, 1.0), 0.0, 1.0)
			Sfx.play(&"land", SFX_MOVE_DB + lerpf(-14.0, 0.0, k))
		_sfx_step = 0.0
		return
	if absf(velocity.x) < 10.0:
		return
	_sfx_step += absf(velocity.x) * delta
	if _sfx_step >= SFX_STEP_DISTANCE:
		_sfx_step -= SFX_STEP_DISTANCE
		Sfx.play(&"step", SFX_MOVE_DB + (SFX_CROUCH_STEP_DB if crouching else 0.0))


func _sfx_climb(distance: float) -> void:
	_sfx_climb_acc += distance
	if _sfx_climb_acc >= SFX_CLIMB_STEP:
		_sfx_climb_acc -= SFX_CLIMB_STEP
		Sfx.play(&"ladder")


# --- placeholder art ------------------------------------------------------

func _draw() -> void:
	var body := Color(0.35, 0.72, 0.85)
	var dark := body.darkened(0.45)
	var h := CROUCH_SIZE.y if crouching else STAND_SIZE.y
	var o := draw_offset # a decaying reconciliation correction (networked raid); zero offline
	if o != Vector2.ZERO:
		draw_set_transform(o)
	# legs
	if crouching:
		draw_rect(Rect2(-5, -5, 10, 5), dark)
	elif on_ladder:
		var step := 2.0 if int(global_position.y / 6.0) % 2 == 0 else -2.0
		draw_rect(Rect2(-4, -8 + step, 3, 8 - step), dark)
		draw_rect(Rect2(1, -8 - step, 3, 8 + step), dark)
	else:
		var walking := _puppet_moving and _puppet_grounded if net_role == NetRole.PUPPET \
			else absf(velocity.x) > 10.0 and is_on_floor()
		var stride := sin(global_position.x * 0.25) * 2.0 if walking else 0.0
		draw_rect(Rect2(-4 + stride, -9, 3, 9), dark)
		draw_rect(Rect2(1 - stride, -9, 3, 9), dark)
	# torso + head
	var torso_top := -h + 7.0
	draw_rect(Rect2(-5, torso_top, 10, h - 7.0 - (5.0 if crouching else 9.0)), body)
	draw_rect(Rect2(-4, -h, 8, 7), Color(0.85, 0.78, 0.65))
	# visor faces the aim direction
	draw_rect(Rect2(0 if facing > 0 else -4, -h + 2, 4, 2), Color(0.1, 0.9, 1.0))

	# arm + gun, rotated toward the cursor; flipped so it is never upside down
	var flip := -1.0 if absf(aim_angle) > PI / 2.0 else 1.0
	draw_set_transform(shoulder_local() + o, aim_angle, Vector2(1, flip))
	var k := -_recoil
	draw_line(Vector2.ZERO, Vector2(6 + k, 0), dark, 2.0)
	draw_rect(Rect2(3 + k, -2, 11, 3), Color(0.25, 0.25, 0.28)) # body
	draw_rect(Rect2(6 + k, 1, 2, 3), Color(0.2, 0.2, 0.22)) # grip
	draw_rect(Rect2(14 + k, -1, 2, 1), Color(0.4, 0.4, 0.45)) # barrel
	if _flash > 0.0:
		draw_circle(Vector2(muzzle_distance + 2, -0.5), 3.0, Color(1, 0.9, 0.5))
	draw_set_transform(o)
	_draw_slash()


## Melee slash (#136): a pale arc that sweeps across the strike cone at reach, then fades.
func _draw_slash() -> void:
	if _slash_left <= 0.0:
		return
	var k := 1.0 - _slash_left / MELEE_SLASH_TIME
	var arc := deg_to_rad(MELEE_ARC_DEG)
	var flip := -1.0 if _melee_dir.x < 0.0 else 1.0
	draw_set_transform(shoulder_local(), _melee_dir.angle(), Vector2(1, flip))
	var end := -arc + 2.0 * arc * minf(k * 2.0, 1.0)
	var c := Color(0.9, 0.95, 1.0, 0.85 * (1.0 - k))
	draw_arc(Vector2.ZERO, MELEE_RANGE - 6.0, -arc, end, 10, c, 2.0)
	draw_arc(Vector2.ZERO, MELEE_RANGE - 10.0, -arc * 0.6, end * 0.6, 8, Color(c, c.a * 0.5), 1.0)
	draw_set_transform(Vector2.ZERO)


## A shove from a mob (#189, a brute's charge): horizontal speed `v.x` held for `frames` physics frames (input and
## friction cannot cancel it), and the vertical speed `v.y` applied at once. Simulation only: mobs call it server-side.
func knockback(v: Vector2, frames: int) -> void:
	_knock_vx = v.x
	_knock_frames = frames
	velocity.y = v.y
