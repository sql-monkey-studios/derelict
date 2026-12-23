class_name CombatFeedback
extends RefCounted
## Combat feedback (#31): hit and kill markers, damage numbers, hurt vignette, screen shake, shell casings.
## Presentation only: it decides no damage, loot or AI. Static state, ticked by the HUD (tick) so it is testable
## without wall-clock time. Any damageable works: Projectile calls on_hit() for whatever it damages.

const HIT_TIME := 0.15
const KILL_TIME := 0.3
const VIGNETTE_TIME := 0.35
const VIGNETTE_MAX := 0.4
const VIGNETTE_PER_DAMAGE := 0.02 # 10 damage = 0.2
const HURT_SHAKE := 4.0
const MAX_CASINGS := 30
const HIT_COLOR := Color.WHITE
const KILL_COLOR := Color.YELLOW

## Where the shake setting is saved (tests point this elsewhere).
static var settings_path := "user://settings.cfg"
static var shake_enabled := true
## Screen-shake intensity 0..1 (settings menu, #108) and the damage-number toggle.
static var shake_scale := 1.0
static var damage_numbers := true

static var _hit_left := 0.0
static var _kill_left := 0.0
static var _vig_start := 0.0
static var _vig_left := 0.0
static var _casings: Array = [] # of Casing


static func reset() -> void:
	_hit_left = 0.0
	_kill_left = 0.0
	_vig_start = 0.0
	_vig_left = 0.0
	_casings.clear()


## Called by anything that damages a target. Only the player's own bullets give feedback.
static func on_hit(target: Object, at: Vector2, damage: float, killed: bool, shooter: Object) -> void:
	if shooter == null or not (shooter is Player):
		return
	if target != null and target.has_method("shrugs") and target.call("shrugs", shooter):
		return # a hit that did nothing (#775) is not reported as one
	show_hit(killed)
	var parent: Node = (target as Node).get_parent() if target is Node else null
	if parent == null:
		parent = (shooter as Node).get_parent()
	if damage_numbers and parent != null and FogOfWar.point_in_sight(at, parent):
		Fx.number(parent, at + Vector2(0, -8), damage, KILL_COLOR if killed else HIT_COLOR)


static func show_hit(killed: bool) -> void:
	if killed:
		_kill_left = KILL_TIME
	else:
		_hit_left = HIT_TIME


static func hit_marker_active() -> bool:
	return _hit_left > 0.0


static func kill_marker_active() -> bool:
	return _kill_left > 0.0


## Advances marker and vignette timers (called by the HUD every frame).
static func tick(delta: float) -> void:
	_hit_left = maxf(_hit_left - delta, 0.0)
	_kill_left = maxf(_kill_left - delta, 0.0)
	_vig_left = maxf(_vig_left - delta, 0.0)


static func vignette_alpha() -> float:
	return _vig_start * _vig_left / VIGNETTE_TIME


## Hurt vignette + big shake when the player takes damage.
static func watch_player(player: Player, camera: GameCamera) -> void:
	player.damaged.connect(func(amount: float) -> void:
		_vig_start = minf(amount * VIGNETTE_PER_DAMAGE, VIGNETTE_MAX)
		_vig_left = VIGNETTE_TIME
		shake(camera, HURT_SHAKE))


## Adds camera shake unless the player turned shake off.
static func shake(camera: GameCamera, amount: float) -> void:
	if shake_enabled and camera != null and shake_scale > 0.0:
		camera.add_shake(amount * shake_scale)


static func toggle_shake() -> bool:
	shake_enabled = not shake_enabled
	save_settings()
	return shake_enabled


static func shake_label() -> String:
	return "SCREEN SHAKE " + ("ON" if shake_enabled else "OFF")


static func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.load(settings_path) # keep any other sections
	cfg.set_value("video", "screen_shake", shake_enabled)
	HitchLog.note("settings save")
	cfg.save(settings_path)


static func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(settings_path) == OK:
		shake_enabled = Sfx.bool_or(cfg.get_value("video", "screen_shake", true), true)


## Ejects a shell casing sideways (away from `facing`) and up; at most MAX_CASINGS live (the oldest goes first).
static func eject_casing(parent: Node, at: Vector2, facing: float) -> void:
	casing_count()
	while _casings.size() >= MAX_CASINGS:
		var old: Variant = _casings.pop_front()
		if is_instance_valid(old):
			(old as Casing).queue_free()
	var c := Casing.new()
	c.velocity = Vector2(-signf(facing) * randf_range(30.0, 70.0), -randf_range(70.0, 120.0))
	FogOfWar.register(c)
	parent.add_child(c)
	c.global_position = at
	_casings.append(c)


## Live casings (drops freed ones).
static func casing_count() -> int:
	_casings = _casings.filter(func(c: Variant) -> bool: return is_instance_valid(c) and not c.is_queued_for_deletion())
	return _casings.size()
