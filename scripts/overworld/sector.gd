class_name Sector
extends RefCounted
## The one sector of overworld slice 1 (#157): the hub station and two derelicts as dockable points.

const HUB := &"hub"
const DERELICT := &"derelict"
const DOCK_RADIUS := 48.0
const SIZE := Vector2(4000, 3000)
## Where a ship appears relative to a dock point when it leaves it.
const UNDOCK_OFFSET := Vector2(0, 80)
## Pirates never chase a player this close to the hub (#161, D5).
const HUB_SAFE_RADIUS := 300.0


class Dock:
	var id: StringName
	var title: String
	var kind: StringName
	var position: Vector2

	func _init(p_id: StringName, p_title: String, p_kind: StringName, p_pos: Vector2) -> void:
		id = p_id
		title = p_title
		kind = p_kind
		position = p_pos


static func docks() -> Array[Dock]:
	return [
		Dock.new(&"hub", "Hub Station", HUB, Vector2(1000, 1500)),
		Dock.new(&"derelict_a", "Derelict Freighter", DERELICT, Vector2(2600, 700)),
		Dock.new(&"derelict_b", "Derelict Cruiser", DERELICT, Vector2(3200, 2400)),
	]


## Where roaming pirates live (#161): each at least 900 px from every dock, so a roaming pirate never sits on a dock.
static func pirate_anchors() -> Array[Vector2]:
	return [Vector2(1700, 300), Vector2(3400, 1300), Vector2(1900, 2600)]


static func dock_by_id(id: StringName) -> Dock:
	for d in docks():
		if d.id == id:
			return d
	return null


## The dock point within reach of a ship at `at`, nearest first; null when none.
static func nearest_dock(at: Vector2) -> Dock:
	var best: Dock = null
	var best_d := DOCK_RADIUS
	for d in docks():
		var dist := at.distance_to(d.position)
		if dist <= best_d:
			best = d
			best_d = dist
	return best
