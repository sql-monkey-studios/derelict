class_name Grenade
extends Node2D
## Frag grenade (#42): a bouncing throwable that explodes 2.0 s after the throw.
## Simulation only: flight, damage and the mob alert run here (a headless server too); the sound, burst, shake
## and ping are presentation. Flight is a custom kinematic arc (semi-implicit Euler, a point ray per step against
## solid tiles) so it is deterministic: tests drive step(delta) directly. It collides with world tiles only, so
## one-way platforms are ignored.

## Emitted where it goes off, just before the blast's damage (#267 D3: a networked server announces the explosion).
signal detonated(at: Vector2)

const MASK_WORLD := Layers.WORLD
const FUSE := 2.0
const RESTITUTION := 0.4
const MIN_SPEED := 120.0
const MAX_SPEED := 420.0 # a full charge (#183): at 60 degrees the apex is ~110 px, over a 4-tile (64 px) wall
## Seconds of holding the Throw key to reach MAX_SPEED (#183); a tap throws at MIN_SPEED.
const CHARGE_TIME := 0.6
const RADIUS := 48.0
const DAMAGE_CENTRE := 80.0
const DAMAGE_EDGE := 10.0
const ALERT_RADIUS := 200.0
const SHAKE := 6.0
const SKIN := 2.0 # kept this far off a surface after a bounce
const GROUP := &"damageable"

@export var gravity := 600.0

var velocity := Vector2.ZERO
var age := 0.0
var exploded := false
## The avatar that threw it, or null: a melee mob shrugs off a blast whose thrower is out of its reach (#775).
var thrower: Player = null


## Throw speed after holding the Throw key for `held` seconds (#183): MIN_SPEED at 0, rising linearly to MAX_SPEED at
## CHARGE_TIME, clamped. The cursor distance no longer matters.
static func throw_speed(held: float) -> float:
	return lerpf(MIN_SPEED, MAX_SPEED, clampf(held / CHARGE_TIME, 0.0, 1.0))


## Name on the raid summary (#139).
func kill_label() -> String:
	return "Grenade"


func _ready() -> void:
	FogOfWar.register(self)


func fog_sample_points() -> PackedVector2Array:
	return PackedVector2Array([global_position])


func _physics_process(delta: float) -> void:
	step(delta)
	queue_redraw()


## Advance one tick: gravity, move, bounce off solid tiles, explode when the fuse ends.
func step(delta: float) -> void:
	if exploded:
		return
	age += delta
	var moved := advance(get_world_2d().direct_space_state, global_position, velocity, gravity, delta)
	global_position = moved[0]
	velocity = moved[1]
	if age >= FUSE:
		exploded = true
		detonated.emit(global_position)
		explode(get_parent(), global_position, null, self)
		queue_free()


## One tick of the flight from `from` at `vel` in `space`: gravity, move, bounce off solid tiles. [position, velocity].
## Shared by the grenade and a networked client's cosmetic copy (#267 D3), so both arcs bounce the same way.
static func advance(space: PhysicsDirectSpaceState2D, from: Vector2, vel: Vector2, grav: float, delta: float) -> Array:
	var v := vel
	v.y += grav * delta
	var q := PhysicsRayQueryParameters2D.create(from, from + v * delta, MASK_WORLD)
	var hit := space.intersect_ray(q)
	var at := from
	if hit.is_empty():
		at = from + v * delta
	else:
		var n: Vector2 = hit.normal
		at = (hit.position as Vector2) + n * SKIN
		var vn := v.dot(n)
		if vn < 0.0:
			v -= (1.0 + RESTITUTION) * vn * n # the normal part flips and shrinks to 0.4; the slide is kept
	return [at, v]


## Blast at `at` in `world_node`'s world: sound, burst, shake and ping, then damage and alert.
## `camera` defaults to the viewport's current camera (a GameCamera), for the shake.
## source: the grenade itself, so the killed player's summary can say what did it (#139).
static func explode(world_node: Node, at: Vector2, camera: GameCamera = null, source: Node = null) -> void:
	effects(world_node, at, camera)
	var space: PhysicsDirectSpaceState2D = world_node.get_world_2d().direct_space_state
	for n in world_node.get_tree().get_nodes_in_group(GROUP):
		if n is Mob and (n as Mob).global_position.distance_to(at) <= ALERT_RADIUS:
			(n as Mob).hear(at) # sound ignores cover
			(n as Mob).stir() # L13
	for n in world_node.get_tree().get_nodes_in_group(GROUP):
		var t := n as Node2D
		if t == null or not t.is_inside_tree() or t.get_world_2d() != world_node.get_world_2d():
			continue
		var c: Vector2 = t.call("damage_center")
		var d := at.distance_to(c)
		if d > RADIUS:
			continue
		var q := PhysicsRayQueryParameters2D.create(at, c, MASK_WORLD)
		if not space.intersect_ray(q).is_empty():
			continue # full tile cover
		var dmg := lerpf(DAMAGE_CENTRE, DAMAGE_EDGE, d / RADIUS)
		t.call("take_blast_damage" if t.has_method("take_blast_damage") else "take_damage", dmg, (c - at).normalized(), at, source) # armored mobs soak blasts less (#189)


## The blast's presentation only (sound, burst, ping, shake): explode() runs it before the damage, and a networked client
## plays it for the server's EXPLOSION event (#267 D3).
static func effects(world_node: Node, at: Vector2, camera: GameCamera = null) -> void:
	Sfx.play_at(&"explosion", at)
	Fx.burst(world_node, at, Color(1.0, 0.65, 0.2), 40)
	Fx.ping(world_node, at, RADIUS)
	if camera == null and world_node.get_viewport() != null:
		camera = world_node.get_viewport().get_camera_2d() as GameCamera
	CombatFeedback.shake(camera, SHAKE)


func _draw() -> void:
	paint(self, age)


## The grenade as drawn at `age` seconds after the throw (the fuse lamp blinks), on `canvas` (#267 D3: the cosmetic too).
static func paint(canvas: CanvasItem, p_age: float) -> void:
	canvas.draw_circle(Vector2.ZERO, 3.0, Color(0.25, 0.4, 0.2))
	if fmod(p_age, 0.4) < 0.1:
		canvas.draw_circle(Vector2(0, -3), 1.0, Color(1.0, 0.3, 0.2))
