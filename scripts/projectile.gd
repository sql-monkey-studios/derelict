class_name Projectile
extends Node2D
## Visible, fast bullet. Ray-steps each physics frame so it never tunnels.
## Passes through one-way platforms (mask: world + enemies only).
## Mob bullets (#6) set hit_mask to world + player, so they pass through mobs.
## A ray that starts inside a body hits it (#13), for every shooter; the shooter itself is excluded by RID.

## Emitted once as the bullet goes: `hit` true when it struck something that took the hit (only then can it mark),
## false when its life ran out or the hit was shrugged off (#775). The server sends it out as an N11 hit or despawn
## event (#264).
signal ended(hit: bool)

const HIT_MASK := Layers.WORLD | Layers.ENEMY

var hit_mask := HIT_MASK

var velocity := Vector2.ZERO
var damage := 10.0
var max_life := 1.0
var tracer_length := 22.0
var color := Color(1.0, 0.92, 0.55)
## Who fired it; combat feedback only reacts to the player's own bullets.
var shooter: Node = null

var _life := 0.0
var _last := Vector2.ZERO # where the previous ray step ended
var _travelled := 0.0
var _exclude: Array[RID] = []


## origin: where the shot leaves the body (shoulder); muzzle: where it appears.
## The first ray step covers origin -> muzzle so you cannot shoot through a wall
## you are pressed against.
func setup(origin: Vector2, muzzle: Vector2, vel: Vector2, dmg: float, exclude: Array[RID]) -> void:
	_last = origin
	position = muzzle
	velocity = vel
	damage = dmg
	_exclude = exclude


func _ready() -> void:
	FogOfWar.register(self)


func _physics_process(delta: float) -> void:
	_life += delta
	if _life > max_life:
		ended.emit(false)
		queue_free()
		return
	var to := global_position + velocity * delta
	var q := PhysicsRayQueryParameters2D.create(_last, to, hit_mask, _exclude)
	q.hit_from_inside = true # a shot fired from inside a body hits it (#13)
	var hit := get_world_2d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		var at: Vector2 = hit.position
		var normal: Vector2 = hit.normal
		if normal == Vector2.ZERO:
			normal = -velocity.normalized() # inside hits report no normal
		var collider: Object = hit.collider
		var shrugged := false
		if collider != null and collider.has_method("take_damage"):
			var src: Node = shooter if is_instance_valid(shooter) else null # the shooter may have died mid-flight
			shrugged = collider.has_method("shrugs") and collider.call("shrugs", src)
			collider.call("take_damage", damage, velocity.normalized(), at, src)
			var killed := collider.is_queued_for_deletion() or (collider.get("hp") != null and float(collider.get("hp")) <= 0.0)
			CombatFeedback.on_hit(collider, at, damage, killed, src)
			if shrugged:
				Fx.spark(get_parent(), at, normal) # sparks off as from a wall
			else:
				Fx.spark(get_parent(), at, normal, Color(1, 0.4, 0.3))
		else:
			Fx.spark(get_parent(), at, normal)
			Sfx.play_at(&"impact_wall", at + normal * 3.0) # judged where the spark is (W3)
		ended.emit(not shrugged)
		queue_free()
		return
	_travelled += global_position.distance_to(to)
	global_position = to
	_last = to
	queue_redraw()


func _draw() -> void:
	var dir := velocity.normalized()
	var tl := minf(tracer_length, _travelled + 4.0)
	var tail := color
	tail.a = 0.0
	draw_polyline_colors(PackedVector2Array([-dir * tl, Vector2.ZERO]), PackedColorArray([tail, color]), 1.0)
	draw_rect(Rect2(Vector2(-1, -1), Vector2(2, 2)), Color.WHITE)
