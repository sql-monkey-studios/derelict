extends SceneTree
## ExtractZone state transitions and labels (#609), built via setup() with no Raid.
## Run: godot --headless --path . -s tests/test_extract_zone.gd

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_conditional_open_and_labels()
	test_seal_blocks_open()
	test_breach()
	test_breach_beats_sealed_label()
	test_extract_seconds()
	test_has_player_drops_freed_body()
	print("extract zone tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_zone(kind: String, conditional := false) -> ExtractZone:
	var z := ExtractZone.new()
	z.setup("zone", Rect2(0, 0, 32, 32), conditional, kind)
	root.add_child(z)
	return z


func test_conditional_open_and_labels() -> void:
	var z := make_zone("conditional", true)
	check(not z.is_open, "conditional zone starts closed")
	check(z.label() == "zone (NO POWER)", "closed conditional label says NO POWER (got '%s')" % z.label())
	z.open()
	check(z.is_open, "open() opens a conditional zone")
	check(z.label() == "EXTRACT: zone", "open conditional label is EXTRACT: zone (got '%s')" % z.label())
	z.free()


func test_seal_blocks_open() -> void:
	var z := make_zone("oneshot")
	check(z.is_open, "oneshot zone starts open")
	z.seal()
	check(z.sealed and not z.is_open, "seal() closes the zone")
	check(z.label() == "SEALED", "sealed label is SEALED (got '%s')" % z.label())
	z.open()
	check(not z.is_open, "open() after seal() leaves the zone closed")
	z.free()


func test_breach() -> void:
	var z := make_zone("open")
	z.progress = 0.6
	z.breach()
	check(z.breached, "breach() sets breached")
	check(not z.is_open, "breach() closes the zone")
	check(z.progress == 0.0, "breach() zeroes progress")
	check(z.label().ends_with("(BREACHED)"), "breached label ends (BREACHED) (got '%s')" % z.label())
	z.open()
	check(not z.is_open, "open() after breach() leaves the zone closed")
	z.free()


func test_breach_beats_sealed_label() -> void:
	var z := make_zone("oneshot")
	z.seal()
	z.breach()
	check(z.label().ends_with("(BREACHED)"), "breached beats sealed in label order (got '%s')" % z.label())
	z.free()


func test_extract_seconds() -> void:
	var open_z := make_zone("open")
	var smuggler := make_zone("smuggler")
	check(open_z.extract_seconds(5.0) == 5.0, "open zone extract_seconds returns base")
	check(smuggler.extract_seconds(5.0) == 0.0, "smuggler extract_seconds is 0.0")
	open_z.free()
	smuggler.free()


func test_has_player_drops_freed_body() -> void:
	var z := make_zone("open")
	var p: Player = PLAYER_SCENE.instantiate()
	z._on_body(p, true)
	check(z.has_player(), "tracked player is reported by has_player()")
	check(z.has_player(p), "has_player(p) true for the tracked player")
	p.free()
	check(not z.has_player(), "has_player() false after the body is freed")
	z.free()
