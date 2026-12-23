class_name Level
extends TileMapLayer
## The raid map, built in code so it needs no external assets; the TileSet and its textures are generated at runtime.
## By default (#35) it is a derelict assembled from hand-made room chunks (RoomLayout, `data/rooms/`), deterministic
## from layout_seed; Main rolls the seed and the rooms to avoid before the level is ready. Level.fixed() builds the old
## hand-placed 160x68 map instead, a debug layout that tests with fixed coordinates use as their fixture.

enum Layout { ASSEMBLED, FIXED, BOARDING }

const TILE := 16
## Map size in tiles, set by the last Level built (the fog, minimap and line of sight size their grids from it).
## The assembled map is 8x4 rooms of 16x9 tiles; the fixed layout is 160x68.
static var W := RoomLayout.DEFAULT_CELLS.x * RoomChunk.W
static var H := RoomLayout.DEFAULT_CELLS.y * RoomChunk.H

# Atlas coords in the generated texture.
const T_SOLID := Vector2i(0, 0)
const T_PLATFORM := Vector2i(1, 0)
const T_LADDER := Vector2i(2, 0)
const T_LADDER_TOP := Vector2i(3, 0) # one-way platform that is also a ladder

signal map_built

var layout := Layout.ASSEMBLED
## Seeds the room assembly (layout, rooms, mirroring, variants, doors, mobs). Set before the level enters the tree.
var layout_seed := 0
## Room ids to avoid (the last raid's), a soft avoid. Set before the level enters the tree.
var avoid_rooms := PackedStringArray()
## Rooms to assemble from (empty = the whole RoomLibrary) and the room grid. The guided raid (#103) narrows both.
var room_pool: Array[RoomChunk] = []
var cells := RoomLayout.DEFAULT_CELLS
## False: no paid smuggler extract on this map (the guided raid, #103).
var smuggler := true
## Boarding layout (#161): how many boarders (pirate scavengers) the shuttle interior spawns.
var boarders := 2
## Distinct room ids this map uses (empty for the fixed layout).
var room_ids := PackedStringArray()
## The assembly behind this map (null for the fixed layout).
var room_layout: RoomLayout
var is_built := false
var player_spawn := Vector2.ZERO
var enemy_spawn := Vector2.ZERO # the dummy's spot (fog captures and tests)
## Mob spawns (#6): feet positions on storey floors, two per storey.
var mob_spawns: Array[Vector2] = []
## Crawler spawns (#43): feet positions on the middle and ground storey floors.
var crawler_spawns: Array[Vector2] = []
## Scavenger spawns (#106): feet positions on `m` spots no gunner took (none on the fixed debug map).
var scav_spawns: Array[Vector2] = []
## Spitter spawns (#187): feet positions on `a` spots, spread over every floor (none on the fixed debug map).
var spitter_spawns: Array[Vector2] = []
## Brute spawns (#189): feet positions on `b` spots, at least 3 rooms from the start (none on the fixed debug map).
var brute_spawns: Array[Vector2] = []
## Crawler swarm spawns (#188): feet positions on `w` spots (at least 2 rooms from the start) and the crawler count of each (none on the fixed debug map).
var swarm_spawns: Array[Vector2] = []
var swarm_sizes: Array[int] = []
## Vent moth perches (#190): the moth's body centre when hanging, 5 px under the ceiling tile above a `v` marker (none on the fixed debug map). Not in all_mob_spawns: a flyer is no floor spot.
var moth_spawns: Array[Vector2] = []


## Every mob spawn spot (gunners, crawlers, scavengers, spitters, brutes and swarms), one entry per marker. The one place
## that lists them, so a new mob kind is added here and nowhere else.
func all_mob_spawns() -> Array[Vector2]:
	var out: Array[Vector2] = []
	for list in [mob_spawns, crawler_spawns, scav_spawns, spitter_spawns, brute_spawns, swarm_spawns]:
		out.append_array(list)
	return out
## Extract zones: {name, rect (pixels), conditional, kind (open, conditional, smuggler, oneshot), hidden}. Conditional exits stay
## closed until the power switch is flipped.
var extracts: Array[Dictionary] = []
var power_switch_pos := Vector2.ZERO
## Loot crate spots (#5): feet positions on floors, spread over the three storeys.
var crate_spawns: Array[Vector2] = []
## Seeds every crate and mob body (LootTable.seed_for(loot_seed, index)). Main rolls it per raid.
var loot_seed := 0
## Dark raid (#61): Main tints the world (Darkness) and gives the player a flashlight. The derelict is dark.
var dark := true
## Door spots (#45): feet positions, each in a 1x3-tile gap in a wall at a room boundary on the middle or ground
## storey. The tiles of a door's gap are air, so the reachability test treats doors as open. Main spawns a Door at each.
var door_spawns: Array[Vector2] = []
## Dim red emergency light positions (#61), marking the exits, the shaft and the power switch.
var emergency_lights: Array[Vector2] = []
## The infested captain's lair (#34): the boss room's pixel rect (empty when the map has none, as the fixed layout),
## the captain's spawn (feet) and the lair's crawler vents (feet).
var lair_rect := Rect2()
var boss_spawn := Vector2.ZERO
var vent_spawns: Array[Vector2] = []
## The captain's vault (#93): its room rect (empty when the map has none), the locked door (feet) and the crate spots (feet).
var vault_rect := Rect2()
var vault_door_spawn := Vector2.ZERO
var vault_crate_spawns: Array[Vector2] = []


## The fixed hand-placed debug layout.
static func fixed() -> Level:
	var l := Level.new()
	l.layout = Layout.FIXED
	return l


func _ready() -> void:
	HitchLog.note("level build")
	tile_set = _build_tileset()
	_build_map()
	_light_faces()
	update_internals()
	is_built = true
	HitchLog.note("level built")
	map_built.emit()


## True when this map has a boss lair (every assembled map does).
func has_vault() -> bool:
	return vault_rect.has_area()


## True when this map has a boss lair (every assembled map does).
func has_lair() -> bool:
	return lair_rect.has_area()


## Size of the playable area in pixels.
func world_rect() -> Rect2:
	return Rect2(Vector2.ZERO, Vector2(W * TILE, H * TILE))


func is_ladder_at(global_pos: Vector2) -> bool:
	var data := get_cell_tile_data(local_to_map(to_local(global_pos)))
	return data != null and data.get_custom_data("ladder")


func is_platform_at(global_pos: Vector2) -> bool:
	var coords := get_cell_atlas_coords(local_to_map(to_local(global_pos)))
	return coords == T_PLATFORM or coords == T_LADDER_TOP


## X centre of the tile column containing global_pos.
func column_center_x(global_pos: Vector2) -> float:
	var cell := local_to_map(to_local(global_pos))
	return to_global(map_to_local(cell)).x


# --- map --------------------------------------------------------------------

func _build_map() -> void:
	clear()
	if layout == Layout.FIXED:
		_build_fixed()
	elif layout == Layout.BOARDING:
		_build_boarding()
	else:
		_build_assembled()


## The boarding map (#161): one chunk, the shuttle interior. The first `boarders` `m` spots get a scavenger; there are
## no other spawns, crates, doors, lair or vault, and no power switch (Raid builds none in a boarding).
func _build_boarding() -> void:
	var room := RoomChunk.parse(FileAccess.get_file_as_string(Boarding.SHUTTLE_PATH))
	W = room.width()
	H = room.height()
	room_layout = null
	room_ids = PackedStringArray()
	for y in H:
		for x in W:
			var c := Vector2i(x, y)
			match room.at(x, y):
				"#":
					set_cell(c, 0, T_SOLID)
				"-":
					set_cell(c, 0, T_LADDER_TOP if room.at(x, y + 1) == "H" else T_PLATFORM)
				"H":
					set_cell(c, 0, T_LADDER)
	var p := room.cells_of("P")
	player_spawn = _feet(p[0])
	power_switch_pos = Vector2.ZERO
	var spots := _all_feet(room.cells_of("m"))
	spots.resize(mini(boarders, spots.size()))
	scav_spawns = spots
	mob_spawns = []
	crawler_spawns = []
	spitter_spawns = []
	brute_spawns = []
	swarm_spawns = []
	swarm_sizes = []
	moth_spawns = []
	crate_spawns = []
	door_spawns = []
	vent_spawns = []
	lair_rect = Rect2()
	vault_rect = Rect2()
	vault_crate_spawns = []
	enemy_spawn = scav_spawns[0] if not scav_spawns.is_empty() else player_spawn
	emergency_lights = []
	for t in room.cells_of("L"):
		emergency_lights.append(Vector2(t) * TILE + Vector2(TILE, TILE) / 2.0)
	var xs := room.cells_of("X")
	extracts = []
	if not xs.is_empty():
		var first := xs[0]
		extracts.append({"name": Boarding.COCKPIT,
			"rect": Rect2(Vector2(first.x, first.y - 2) * TILE, Vector2(xs.size(), 3) * TILE),
			"conditional": true, "kind": "conditional", "hidden": false})


func _build_assembled() -> void:
	var pool := room_pool if not room_pool.is_empty() else RoomLibrary.all()
	var l := RoomLayout.assemble(layout_seed, pool, cells, avoid_rooms, smuggler)
	room_layout = l
	room_ids = l.room_ids()
	W = l.w
	H = l.h
	for y in H:
		for x in W:
			var c := Vector2i(x, y)
			match l.tile(x, y):
				"#":
					set_cell(c, 0, T_SOLID)
				"-":
					set_cell(c, 0, T_LADDER_TOP if l.tile(x, y + 1) == "H" else T_PLATFORM)
				"H":
					set_cell(c, 0, T_LADDER)
	player_spawn = _feet(l.spawn)
	power_switch_pos = _feet(l.switch)
	mob_spawns = _all_feet(l.mobs)
	crawler_spawns = _all_feet(l.crawlers)
	scav_spawns = _all_feet(l.scavs)
	spitter_spawns = _all_feet(l.spitters)
	brute_spawns = _all_feet(l.brutes)
	swarm_spawns = _all_feet(l.swarms)
	swarm_sizes = l.swarm_sizes.duplicate()
	moth_spawns = []
	for t in l.moths:
		moth_spawns.append(Vector2(t.x * TILE + TILE / 2.0, t.y * TILE + VentMoth.PERCH_HITBOX.y / 2.0))
	crate_spawns = _all_feet(l.crates)
	door_spawns = _all_feet(l.doors)
	enemy_spawn = mob_spawns[0] if not mob_spawns.is_empty() else player_spawn
	lair_rect = Rect2()
	vent_spawns = []
	if l.boss.x >= 0:
		var room_px := Vector2(RoomChunk.W, RoomChunk.H) * TILE
		lair_rect = Rect2(Vector2(l.lair_cell) * room_px, room_px)
		boss_spawn = _feet(l.boss)
		vent_spawns = _all_feet(l.vents)
	vault_rect = Rect2()
	vault_crate_spawns = []
	if l.vault_door.x >= 0:
		var vault_px := Vector2(RoomChunk.W, RoomChunk.H) * TILE
		vault_rect = Rect2(Vector2(l.vault_cell) * vault_px, vault_px)
		vault_door_spawn = _feet(l.vault_door)
		vault_crate_spawns = _all_feet(l.vault_crates)
	emergency_lights = []
	for t in l.lights:
		emergency_lights.append(Vector2(t) * TILE + Vector2(TILE, TILE) / 2.0)
	extracts = []
	for e in l.extracts:
		var r: Rect2i = e.tiles
		extracts.append({"name": e.name, "rect": Rect2(Vector2(r.position) * TILE, Vector2(r.size) * TILE),
			"conditional": e.conditional, "kind": e.kind, "hidden": e.hidden})


## Feet position (bottom centre) of a standing tile.
func _feet(t: Vector2i) -> Vector2:
	return Vector2(t.x * TILE + TILE / 2.0, (t.y + 1) * TILE)


func _all_feet(tiles: Array[Vector2i]) -> Array[Vector2]:
	var out: Array[Vector2] = []
	for t in tiles:
		out.append(_feet(t))
	return out


func _build_fixed() -> void:
	W = 160 # 4 screens of 40 tiles
	H = 68 # 3 screens of 22.5 tiles, rounded up
	# Shell
	_solid(0, 0, W, 2)
	_solid(0, H - 2, W, 2)
	_solid(0, 0, 2, H)
	_solid(W - 2, 0, 2, H)

	# Storey floors: A (top storey floor) rows 22-23, B (middle) rows 44-45, ground row 66.
	_solid(2, 22, W - 4, 2)
	_solid(2, 44, W - 4, 2)

	# Vertical shaft x 118..123, walls at 116-117 and 124-125 below floor A,
	# with doorways into the middle and ground storeys.
	for x in [116, 117, 124, 125]:
		_vline_solid(x, 24, 36)
		_vline_solid(x, 46, 58)
	_clear(118, 22, 6, 2)
	_clear(118, 44, 6, 2)
	_platform(118, 22, 6)
	_platform(118, 44, 6)
	_shaft_steps(66, 44)
	_shaft_steps(44, 22)

	# Ladders through the floors.
	_ladder(40, 22, 43)
	_ladder(96, 44, 65)

	# Top storey (rows 2-21)
	# Free-standing platforms: each rise is at most 3 tiles and each gap at most 3 columns, so an
	# empty-bag jump (about 4.8 tiles) clears them comfortably (#58).
	_platform(10, 19, 9)
	_platform(22, 16, 7)
	_platform(50, 19, 11)
	_platform(64, 16, 7)
	_solid(82, 20, 2, 2) # stair up to the cover block
	_solid(84, 18, 2, 4) # stair up to the cover block
	_solid(86, 16, 4, 6) # cover block
	_solid(90, 20, 2, 2) # east stair back down from the cover block
	_solid(92, 18, 2, 4) # east stair back down from the cover block
	_solid(98, 20, 2, 2) # stair up to the low step
	_solid(100, 19, 4, 3) # low step
	_solid(104, 20, 2, 2) # east stair back down from the low step
	_platform(130, 19, 11)
	_platform(144, 16, 6)

	# Middle storey (rows 24-43)
	_platform(8, 41, 9)
	_platform(20, 38, 9)
	_solid(70, 24, 2, 14) # hanging wall, walk under it
	_platform(55, 41, 11)
	_platform(76, 41, 8)
	_solid(104, 24, 7, 19) # crouch tunnel: only row 43 is open
	_platform(134, 41, 8)
	_platform(144, 38, 8)

	# Ground storey (rows 46-65)
	_platform(12, 63, 9)
	_platform(24, 60, 9)
	_platform(36, 57, 7)
	_solid(54, 64, 2, 2) # stair up to the step
	_solid(56, 63, 4, 3) # step
	_solid(60, 64, 2, 2) # east stair back down from the step
	_solid(64, 64, 2, 2) # stair up to the tall step
	_solid(66, 62, 3, 4) # tall step (each rise within the max-weight jump)
	_solid(69, 64, 2, 2) # east stair back down from the tall step
	_platform(130, 63, 9)
	_platform(142, 60, 9)
	_solid(150, 62, 8, 4)

	# Doors (#45) at room boundaries: each wall stops 3 tiles above its floor, leaving a 1-tile-wide door gap.
	_vline_solid(48, 46, 62) # ground storey: splits the spawn rooms from the steps
	for x in [116, 117]:
		_vline_solid(x, 59, 62) # ground storey: the shaft's west doorway narrowed to 3 tiles
	_vline_solid(70, 38, 40) # middle storey: the hanging wall becomes a room wall
	for x in [124, 125]:
		_vline_solid(x, 37, 40) # middle storey: the shaft's east doorway narrowed to 3 tiles
	door_spawns = [
		Vector2(48 * TILE + 8, 66 * TILE),
		Vector2(116 * TILE + 8, 66 * TILE),
		Vector2(70 * TILE + 8, 44 * TILE),
		Vector2(125 * TILE + 8, 44 * TILE),
	]

	player_spawn = Vector2(6 * TILE + 8, 66 * TILE)
	enemy_spawn = Vector2(32 * TILE + 8, 66 * TILE)
	mob_spawns = [
		Vector2(60 * TILE + 8, 22 * TILE), # top storey, by the power switch
		Vector2(132 * TILE + 8, 22 * TILE), # top storey, east of the shaft
		Vector2(30 * TILE + 8, 44 * TILE), # middle storey, west
		Vector2(140 * TILE + 8, 44 * TILE), # middle storey, east of the crouch tunnel
		Vector2(90 * TILE + 8, 66 * TILE), # ground storey, east of the tall step
		Vector2(140 * TILE + 8, 66 * TILE), # ground storey, east of the shaft
	]

	crawler_spawns = [
		Vector2(48 * TILE + 8, 44 * TILE), # middle storey, between the west platforms and the hanging wall
		Vector2(128 * TILE + 8, 44 * TILE), # middle storey, east of the shaft
		Vector2(100 * TILE + 8, 66 * TILE), # ground storey, between the ladder and the shaft
	]

	# Extracts: 3 fixed exits (one per storey) + 1 conditional lift.
	extracts = [
		{"name": "GROUND EAST", "rect": _zone(76, 66, 8), "conditional": false, "kind": "open", "hidden": false},
		{"name": "MID WEST", "rect": _zone(3, 44, 4), "conditional": false, "kind": "open", "hidden": false},
		{"name": "ROOF EAST", "rect": _zone(150, 22, 8), "conditional": false, "kind": "open", "hidden": false},
		{"name": "SERVICE LIFT", "rect": _zone(106, 66, 8), "conditional": true, "kind": "conditional", "hidden": false},
	]
	power_switch_pos = Vector2(64 * TILE + 8, 22 * TILE) # top storey, powers the lift
	emergency_lights = [
		Vector2(80 * TILE, 63 * TILE), # over GROUND EAST
		Vector2(5 * TILE, 41 * TILE), # over MID WEST
		Vector2(154 * TILE, 19 * TILE), # over ROOF EAST
		Vector2(110 * TILE, 63 * TILE), # over the SERVICE LIFT
		Vector2(64 * TILE + 8, 19 * TILE), # by the power switch
		Vector2(121 * TILE, 30 * TILE), # in the shaft
	]
	crate_spawns = [
		Vector2(14 * TILE + 8, 22 * TILE), # top storey, west
		Vector2(56 * TILE + 8, 19 * TILE), # top storey, on the long platform
		Vector2(140 * TILE + 8, 22 * TILE), # top storey, east of the shaft
		Vector2(12 * TILE + 8, 44 * TILE), # middle storey, by the west exit
		Vector2(60 * TILE + 8, 41 * TILE), # middle storey, on the platform
		Vector2(150 * TILE + 8, 44 * TILE), # middle storey, far east
		Vector2(39 * TILE + 8, 57 * TILE), # ground storey, on the high platform
		Vector2(154 * TILE + 8, 62 * TILE), # ground storey, on the east block
	]


## Zone rect standing on the floor whose top row is floor_row: w tiles wide, 3 tall.
func _zone(x: int, floor_row: int, w: int) -> Rect2:
	return Rect2(x * TILE, (floor_row - 3) * TILE, w * TILE, 3 * TILE)


func _solid(x: int, y: int, w: int, h: int) -> void:
	for cx in range(x, x + w):
		for cy in range(y, y + h):
			set_cell(Vector2i(cx, cy), 0, T_SOLID)


func _clear(x: int, y: int, w: int, h: int) -> void:
	for cx in range(x, x + w):
		for cy in range(y, y + h):
			erase_cell(Vector2i(cx, cy))


func _vline_solid(x: int, y0: int, y1: int) -> void:
	_solid(x, y0, 1, y1 - y0 + 1)


func _platform(x: int, y: int, w: int) -> void:
	for cx in range(x, x + w):
		set_cell(Vector2i(cx, y), 0, T_PLATFORM)


## Ladder in column x: a one-way ladder-top at y_top, rungs down to y_bottom.
func _ladder(x: int, y_top: int, y_bottom: int) -> void:
	set_cell(Vector2i(x, y_top), 0, T_LADDER_TOP)
	for cy in range(y_top + 1, y_bottom + 1):
		set_cell(Vector2i(x, cy), 0, T_LADDER)


## Staggered one-way steps inside the shaft from floor_row up to top_row.
## 3-tile spacing: reachable when light, not when heavily loaded.
func _shaft_steps(floor_row: int, top_row: int) -> void:
	var left := true
	var r := floor_row - 3
	while r > top_row + 1:
		_platform(118 if left else 121, r, 3)
		left = not left
		r -= 3


# --- tileset ----------------------------------------------------------------

## Bits of a solid cell's open sides, for its lit-face alternative (#117).
const OPEN_N := 1
const OPEN_E := 2
const OPEN_S := 4
const OPEN_W := 8


## The occluder of a solid tile whose `open_sides` face open air: the full tile, pulled in by FACE_DEPTH on each open
## side. Sides against another solid tile stay flush, so a wall of tiles still has no gap for light to leak through.
static func face_occluder(open_sides: int) -> PackedVector2Array:
	var h := TILE / 2.0
	var k := float(LightTuning.FACE_DEPTH)
	var l := -h + (k if open_sides & OPEN_W != 0 else 0.0)
	var r := h - (k if open_sides & OPEN_E != 0 else 0.0)
	var t := -h + (k if open_sides & OPEN_N != 0 else 0.0)
	var b := h - (k if open_sides & OPEN_S != 0 else 0.0)
	return PackedVector2Array([Vector2(l, t), Vector2(r, t), Vector2(r, b), Vector2(l, b)])


## Which sides of the cell at `c` face something that is not a solid tile. Off the map counts as solid.
func open_sides_at(c: Vector2i) -> int:
	var bits := 0
	for side in [[Vector2i.UP, OPEN_N], [Vector2i.RIGHT, OPEN_E], [Vector2i.DOWN, OPEN_S], [Vector2i.LEFT, OPEN_W]]:
		var n: Vector2i = c + side[0]
		var inside := n.x >= 0 and n.y >= 0 and n.x < W and n.y < H
		if inside and get_cell_atlas_coords(n) != T_SOLID:
			bits |= side[1]
	return bits


## Gives every solid cell the alternative whose occluder leaves its open faces lit (#117).
func _light_faces() -> void:
	for c in get_used_cells():
		if get_cell_atlas_coords(c) == T_SOLID:
			set_cell(c, 0, T_SOLID, open_sides_at(c))


func _build_tileset() -> TileSet:
	var ts := TileSet.new()
	ts.tile_size = Vector2i(TILE, TILE)
	ts.add_physics_layer()
	ts.set_physics_layer_collision_layer(0, Layers.WORLD)
	ts.set_physics_layer_collision_mask(0, 0)
	ts.add_physics_layer()
	ts.set_physics_layer_collision_layer(1, Layers.PLATFORM)
	ts.set_physics_layer_collision_mask(1, 0)
	ts.add_occlusion_layer() # solid tiles cast shadows (#96); platforms and ladders don't
	ts.set_occlusion_layer_light_mask(0, 1)
	ts.add_custom_data_layer()
	ts.set_custom_data_layer_name(0, "ladder")
	ts.set_custom_data_layer_type(0, TYPE_BOOL)

	var src := TileSetAtlasSource.new()
	src.texture = ImageTexture.create_from_image(_build_atlas_image())
	src.texture_region_size = Vector2i(TILE, TILE)
	ts.add_source(src, 0)
	for c in [T_SOLID, T_PLATFORM, T_LADDER, T_LADDER_TOP]:
		src.create_tile(c)

	var h := TILE / 2.0
	var full := PackedVector2Array([Vector2(-h, -h), Vector2(h, -h), Vector2(h, h), Vector2(-h, h)])
	var top := PackedVector2Array([Vector2(-h, -h), Vector2(h, -h), Vector2(h, -h + 4), Vector2(-h, -h + 4)])

	var solid := src.get_tile_data(T_SOLID, 0)
	solid.add_collision_polygon(0)
	solid.set_collision_polygon_points(0, 0, full)
	var occ := OccluderPolygon2D.new()
	occ.polygon = full
	solid.set_occluder(0, occ)
	# Lit faces (#117): alternatives 1..15 of T_SOLID are the same tile with its occluder pulled in by
	# LightTuning.FACE_DEPTH on each side that faces open air (bit 1 N, 2 E, 4 S, 8 W). _light_faces picks one per cell.
	for open_sides in range(1, 16):
		var alt := src.create_alternative_tile(T_SOLID, open_sides)
		var d := src.get_tile_data(T_SOLID, alt)
		d.add_collision_polygon(0)
		d.set_collision_polygon_points(0, 0, full)
		var inset := OccluderPolygon2D.new()
		inset.polygon = face_occluder(open_sides)
		d.set_occluder(0, inset)

	for c in [T_PLATFORM, T_LADDER_TOP]:
		var d := src.get_tile_data(c, 0)
		d.add_collision_polygon(1)
		d.set_collision_polygon_points(1, 0, top)
		d.set_collision_polygon_one_way(1, 0, true)

	src.get_tile_data(T_LADDER, 0).set_custom_data("ladder", true)
	src.get_tile_data(T_LADDER_TOP, 0).set_custom_data("ladder", true)
	return ts


func _build_atlas_image() -> Image:
	var img := Image.create_empty(TILE * 4, TILE, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var rng := RandomNumberGenerator.new()
	rng.seed = 7

	# Solid: dark alien metal with bevel and rivets.
	var base := Color(0.22, 0.24, 0.30)
	for x in TILE:
		for y in TILE:
			var c := base.darkened(rng.randf() * 0.08)
			if y == 0 or x == 0:
				c = base.lightened(0.25)
			elif y == TILE - 1 or x == TILE - 1:
				c = base.darkened(0.35)
			img.set_pixel(x, y, c)
	for p in [Vector2i(3, 3), Vector2i(12, 3), Vector2i(3, 12), Vector2i(12, 12)]:
		img.set_pixelv(p, base.lightened(0.4))

	# Platform: grated walkway with struts.
	var plat := Color(0.55, 0.50, 0.38)
	_platform_pixels(img, TILE, plat)

	# Ladder rails and rungs.
	_ladder_pixels(img, TILE * 2)

	# Ladder top: ladder + walkway.
	_ladder_pixels(img, TILE * 3)
	_platform_pixels(img, TILE * 3, plat)
	return img


func _platform_pixels(img: Image, ox: int, c: Color) -> void:
	for x in TILE:
		img.set_pixel(ox + x, 0, c.lightened(0.3))
		img.set_pixel(ox + x, 1, c if x % 3 != 0 else c.darkened(0.4))
		img.set_pixel(ox + x, 2, c if x % 3 != 0 else c.darkened(0.4))
		img.set_pixel(ox + x, 3, c.darkened(0.3))
	for y in range(4, 8):
		img.set_pixel(ox + 2, y, c.darkened(0.45))
		img.set_pixel(ox + 13, y, c.darkened(0.45))


func _ladder_pixels(img: Image, ox: int) -> void:
	var rail := Color(0.75, 0.62, 0.25)
	for y in TILE:
		img.set_pixel(ox + 3, y, rail)
		img.set_pixel(ox + 12, y, rail.darkened(0.3))
		if y % 4 == 2:
			for x in range(4, 12):
				img.set_pixel(ox + x, y, rail.darkened(0.15))
