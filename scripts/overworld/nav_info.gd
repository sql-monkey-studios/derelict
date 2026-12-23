class_name NavInfo
extends RefCounted
## Overworld navigation numbers (#203): distance and fuel cost from the ship to every dock in the sector. Pure data,
## shared by the edge markers (NavMarkers) and the sector map (NavMap).

## Display scale: one "km" on the HUD is this many sector pixels.
const PX_PER_KM := 100.0


## Fuel needed to cruise `dist` px to a dock point (the last DOCK_RADIUS is free: you dock from inside it), rounded
## up. A straight burn at top speed; a real trip can differ a little (turning, coasting).
static func fuel_cost(dist: float) -> int:
	return ceili(maxf(0.0, dist - Sector.DOCK_RADIUS) * ShipState.FUEL_PER_SEC / ShipState.MAX_SPEED)


static func km(dist: float) -> int:
	return roundi(dist / PX_PER_KM)


## One entry per dock in Sector, in Sector order: id, title, kind, position, distance (px from `from`), km, fuel.
static func entries(from: Vector2) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for d in Sector.docks():
		var dist := from.distance_to(d.position)
		out.append({
			"id": d.id,
			"title": d.title,
			"kind": d.kind,
			"position": d.position,
			"distance": dist,
			"km": km(dist),
			"fuel": fuel_cost(dist),
			"extracts": Profile.current.extract_count(d.id) if Profile.current != null else 0,
		})
	return out


## Time estimate on a derelict's planet card (#414): the design's raid length, a placeholder until per-planet values.
const RAID_TIME := "Raid: 8-15 min"


## Third map line of a derelict (#414): "Extracted 2 times  Raid: 8-15 min"; empty for the hub.
static func card_line(kind: StringName, extracts: int) -> String:
	if kind != Sector.DERELICT:
		return ""
	return "Extracted %d %s  %s" % [extracts, "time" if extracts == 1 else "times", RAID_TIME]


## "17 km  fuel 20": the second line of a marker and of a map row.
static func detail(e: Dictionary) -> String:
	return "%d km  fuel %d" % [e.km, e.fuel]


static func dock_color(kind: StringName) -> Color:
	return Color(0.3, 0.8, 1.0) if kind == Sector.HUB else Color(0.9, 0.5, 0.3)


## Titles of the raid docks, for the first-undock hint.
static func derelict_titles() -> PackedStringArray:
	var out := PackedStringArray()
	for d in Sector.docks():
		if d.kind == Sector.DERELICT:
			out.append(d.title)
	return out


## The 640x360 viewport every overworld label has to fit.
const VIEW := Vector2(640, 360)
const FONT_SIZE := 8
## Text colour for a dock the tank cannot reach.
const LOW_COLOR := Color(0.95, 0.35, 0.3)


## Pixel width of the widest line of `text` in the project's pixel font.
static func text_width(text: String, size := FONT_SIZE) -> float:
	var w := 0.0
	for line in text.split("\n"):
		w = maxf(w, ThemeDB.fallback_font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x)
	return w
