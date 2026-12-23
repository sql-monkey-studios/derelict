extends SceneTree
## RaidStats recorder tests (#473). Run: godot --headless --path . -s tests/test_raid_stats.gd
## Exits 1 on any failed check.

var _failures := 0
var _checks := 0


class Source extends Node:
	func kill_label() -> String:
		return "Gunner"


func _initialize() -> void:
	test_record_damage()
	test_record_death()
	test_set_item_lines()
	test_is_extracted_and_title()
	print("raid stats tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_record_damage() -> void:
	var s := RaidStats.new()
	check(is_equal_approx(s.damage_taken, 0.0), "damage_taken starts at 0")
	s.record_damage(10.0)
	check(is_equal_approx(s.damage_taken, 10.0), "damage_taken is 10 after one hit (got %s)" % s.damage_taken)
	s.record_damage(15.5)
	check(is_equal_approx(s.damage_taken, 25.5), "damage_taken accumulates to 25.5 (got %s)" % s.damage_taken)


func test_record_death() -> void:
	var s := RaidStats.new()
	check(s.killer == "", "killer starts empty")
	var src := Source.new()
	s.record_death(src)
	check(s.killer == RaidStats.mob_label(src), "killer is mob_label(source)")
	check(s.killer == "Gunner", "killer is the source's kill_label (got '%s')" % s.killer)
	src.free()
	var n := RaidStats.new()
	n.record_death(null)
	check(n.killer == RaidStats.UNKNOWN_SOURCE, "a null source gives the fallback label (got '%s')" % n.killer)
	check(n.killer == RaidStats.mob_label(null), "null killer matches mob_label(null)")
	var plain := Node.new()
	var p := RaidStats.new()
	p.record_death(plain)
	check(p.killer == RaidStats.UNKNOWN_SOURCE, "a source with no kill_label gives the fallback")
	plain.free()


func test_set_item_lines() -> void:
	var s := RaidStats.new()
	var lines: Array[String] = ["Scrap x2  20 cr", "Wire  5 cr"]
	var values: Array[int] = [20, 5]
	s.set_item_lines(lines, values)
	check(s.item_value == 25, "item_value is the sum of values (got %d)" % s.item_value)
	check(s.item_lines == lines, "item_lines holds the given lines")
	check(s.item_values() == values, "item_values() holds the given values")
	lines.append("Extra  99 cr")
	lines[0] = "Changed"
	values.append(99)
	values[0] = 1000
	check(s.item_lines.size() == 2 and s.item_lines[0] == "Scrap x2  20 cr", "item_lines is a copy of the caller's array")
	check(s.item_values() == ([20, 5] as Array[int]), "stored values are a copy of the caller's array")
	check(s.item_value == 25, "item_value unaffected by later caller mutation")
	var out := s.item_values()
	out.append(7)
	out[0] = 555
	check(s.item_values() == ([20, 5] as Array[int]), "mutating item_values() result changes nothing")
	var lines2: Array[String] = ["Gem  300 cr"]
	var values2: Array[int] = [300]
	s.set_item_lines(lines2, values2)
	check(s.item_value == 300, "a second call replaces item_value, not adds (got %d)" % s.item_value)
	check(s.item_lines == lines2, "a second call replaces item_lines")
	check(s.item_values() == values2, "a second call replaces the values")
	var empty_l: Array[String] = []
	var empty_v: Array[int] = []
	s.set_item_lines(empty_l, empty_v)
	check(s.item_value == 0 and s.item_lines.is_empty() and s.item_values().is_empty(), "empty input clears everything")


func test_is_extracted_and_title() -> void:
	var cases := [
		[Raid.Outcome.EXTRACTED, true, "EXTRACTED", "EXTRACTED"],
		[Raid.Outcome.MIA, false, "MISSING IN ACTION", "MIA"],
		[Raid.Outcome.KIA, false, "KILLED IN ACTION", "KIA"],
	]
	for c in cases:
		var s := RaidStats.new()
		s.finish(c[0], 10, 0, 1)
		check(s.is_extracted() == c[1], "is_extracted is %s for %s" % [c[1], c[3]])
		check(s.title() == c[2], "title for %s is '%s' (got '%s')" % [c[3], c[2], s.title()])
