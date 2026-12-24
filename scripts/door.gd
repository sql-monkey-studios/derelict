class_name Door
extends StaticBody2D
## Door (#45): 1 tile wide and 3 tall, origin at its feet (bottom centre). Closed, it sits on the world layer like a
## solid tile, so it blocks movement, bullets, mob sight and the fog's sight rays. toggle() slides the panel over
## SLIDE_TIME and changes the collision only when the slide finishes. Opening or closing plays a positional sound
## that alerts every mob within HEAR_RADIUS (except whoever toggled it). Simulation side; it is drawn under the fog,
## so it is a world feature, dimmed and remembered with the terrain.

const GROUP := &"doors"
const SIZE := Vector2(16, 48)
const SLIDE_TIME := 0.25
## E reaches a door within this distance of the player's feet (Looting.OPEN_RANGE, the same as a container).
const INTERACT_RANGE := 24.0
const HEAR_RADIUS := 120.0

## True once the open slide has finished: the door no longer collides.
var is_open := false
## Where the door is sliding to (set at once by toggle()).
var target_open := false
## True once a brute has smashed it (#189): permanently open, never closes.
var broken := false
## Entity id (#259): a player's door intent names the door by it. Unique in this process, never saved.
var uid := 0
static var _next_uid := 0
## #267 D2: true on a networked client, where the server's state drives the door (apply_net_state): its own slide then
## only animates the panel and never changes the collision. False offline and on the server.
var net_driven := false

var _t := 0.0 # panel slide, 0 closed .. 1 open
var _occluder: LightOccluder2D # blocks light while the door is closed (#96)


func _init() -> void:
	_next_uid += 1
	uid = _next_uid
	collision_layer = Layers.WORLD
	collision_mask = 0
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = SIZE
	shape.shape = box
	shape.position = Vector2(0, -SIZE.y / 2.0)
	add_child(shape)
	_occluder = LightOccluder2D.new()
	var poly := OccluderPolygon2D.new()
	poly.polygon = PackedVector2Array([Vector2(-SIZE.x / 2.0, -SIZE.y), Vector2(SIZE.x / 2.0, -SIZE.y),
		Vector2(SIZE.x / 2.0, 0), Vector2(-SIZE.x / 2.0, 0)])
	_occluder.occluder = poly
	add_child(_occluder)
	add_to_group(GROUP)


## Places a door at every level.door_spawns spot.
static func spawn_all(level: Level) -> Array[Door]:
	var out: Array[Door] = []
	for at in level.door_spawns:
		var d := Door.new()
		level.add_child(d)
		d.global_position = at
		out.append(d)
	return out


## True when a body with its feet at `at` in `world` can reach this door with E (raid intent reach, #259).
func in_reach(at: Vector2, world: World2D) -> bool:
	return is_inside_tree() and get_world_2d() == world and global_position.distance_to(at) <= INTERACT_RANGE


## True when a player's door intent asking for `want_open` would change something (#259): a broken door never moves
## and asking for the side it is already sliding to is a repeat. VaultDoor overrides it.
func accepts_intent(want_open: bool) -> bool:
	return not broken and want_open != target_open


func centre_global() -> Vector2:
	return global_position + Vector2(0, -SIZE.y / 2.0)


## Corners of the door while it blocks sight, for the fog's sight polygon (LineOfSight extra corners); else empty.
func sight_corners() -> PackedVector2Array:
	if collision_layer == 0:
		return PackedVector2Array()
	var p := global_position
	var h := SIZE.x / 2.0
	return PackedVector2Array([p + Vector2(-h, 0), p + Vector2(h, 0), p + Vector2(-h, -SIZE.y), p + Vector2(h, -SIZE.y)])


## Destroys the door (#189): it is open for good, at once, and nothing closes it again. Returns false when it cannot be
## broken (VaultDoor overrides it). A brute's charge or walk calls it, in the simulation. Loud like a toggle: every mob
## within HEAR_RADIUS except `by` hears it.
func break_open(by: Node = null) -> bool:
	if broken:
		return true
	broken = true
	target_open = true
	is_open = true
	_t = 1.0
	collision_layer = 0
	_occluder.visible = false
	var at := centre_global()
	Sfx.play_at(&"impact_wall", at)
	Sfx.play_at(&"door_open", at)
	for n in get_tree().get_nodes_in_group(&"damageable"):
		var m := n as Mob
		if m != null and m != by and m.global_position.distance_to(at) <= HEAR_RADIUS:
			m.hear(at)
			if not (by is Mob):
				m.stir() # L13: only a door a player used; patrolling mobs open doors all raid long
	queue_redraw()
	return true


## Starts sliding the other way. `by` (the player or a mob) does not hear its own door. A broken door never moves.
func toggle(by: Node = null) -> void:
	if broken:
		return
	target_open = not target_open
	var at := centre_global()
	Sfx.play_at(&"door_open" if target_open else &"door_close", at)
	for n in get_tree().get_nodes_in_group(&"damageable"):
		var m := n as Mob
		if m != null and m != by and m.global_position.distance_to(at) <= HEAR_RADIUS:
			m.hear(at)
			if not (by is Mob):
				m.stir() # L13: only a door a player used; patrolling mobs open doors all raid long


## Opens a door that is closed or closing; a no-op if it is already open or opening.
func open(by: Node = null) -> void:
	if not target_open:
		toggle(by)


func _physics_process(delta: float) -> void:
	var goal := 1.0 if target_open else 0.0
	if _t == goal:
		return
	_t = move_toward(_t, goal, delta / SLIDE_TIME)
	if _t == goal and not net_driven:
		_finish_slide()
	queue_redraw()


## #267 D2: a networked client's door takes the state the server last sent for it (NetDoors.apply): `open` is the
## collision (closed, it collides and blocks the fog's sight, so the predicted avatar meets it), `target` where the panel
## slides, `smashed` a brute broke it. Plays nothing and alerts no mob: the server's simulation did that.
func apply_net_state(open: bool, target: bool, smashed: bool) -> void:
	net_driven = true
	if smashed and not broken:
		broken = true
		_t = 1.0
	is_open = open
	target_open = target
	collision_layer = 0 if open else Layers.WORLD
	_occluder.visible = not open
	queue_redraw()


func _finish_slide() -> void:
	if target_open:
		is_open = true
		collision_layer = 0
		_occluder.visible = false
		return
	if _overlapping():
		target_open = true # something stands in the doorway: slide back open
		return
	is_open = false
	collision_layer = Layers.WORLD
	_occluder.visible = true


## True when a player or mob body stands in the doorway.
func _overlapping() -> bool:
	var q := PhysicsShapeQueryParameters2D.new()
	var box := RectangleShape2D.new()
	box.size = SIZE - Vector2(2, 2)
	q.shape = box
	q.transform = Transform2D(0.0, centre_global())
	q.collision_mask = Layers.PLAYER | 8 # the player and mobs (enemies layer)
	q.exclude = [get_rid()]
	return not get_world_2d().direct_space_state.intersect_shape(q, 1).is_empty()


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	var top := -SIZE.y
	var frame := Color(0.16, 0.17, 0.21)
	draw_rect(Rect2(-SIZE.x / 2.0, top - 2, SIZE.x, 2), frame) # lintel
	if broken: # a bent stub of the panel hangs from the lintel, and scrap lies in the doorway
		var scrap := Color(0.34, 0.36, 0.42).darkened(0.25)
		draw_rect(Rect2(-SIZE.x / 2.0 + 1, top, 4, 9), scrap)
		draw_rect(Rect2(SIZE.x / 2.0 - 5, top, 3, 5), scrap)
		draw_rect(Rect2(-6, -2, 5, 2), scrap)
		draw_rect(Rect2(2, -3, 4, 3), scrap.darkened(0.2))
		return
	var h := SIZE.y * (1.0 - _t) # the panel slides up into the lintel
	if h <= 0.0:
		return
	var panel := Color(0.34, 0.36, 0.42)
	draw_rect(Rect2(-SIZE.x / 2.0 + 1, top, SIZE.x - 2, h), panel)
	draw_rect(Rect2(-SIZE.x / 2.0 + 1, top, 1, h), panel.lightened(0.2))
	draw_rect(Rect2(SIZE.x / 2.0 - 2, top, 1, h), panel.darkened(0.35))
	for y in range(4, int(h), 8): # amber hazard stripes on the leading edge
		draw_rect(Rect2(-4, top + h - y, 8, 2), Color(0.75, 0.55, 0.15))
