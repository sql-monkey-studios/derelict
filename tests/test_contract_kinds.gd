extends SceneTree
## Headless contract kinds/sources tests (#548). Run: godot --headless --path . -s tests/test_contract_kinds.gd
## Data rules only. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_exactly_four_ea_kinds()
	test_post_ea_excluded()
	test_names_non_empty_and_unique()
	test_sources()
	test_kill_targets()
	print("contract kinds tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func test_exactly_four_ea_kinds() -> void:
	var ea := ContractKinds.ea_kinds()
	_check(ea.size() == 4, "exactly four EA kinds")
	_check(ea.has(ContractKinds.Kind.FETCH), "fetch is EA")
	_check(ea.has(ContractKinds.Kind.KILL), "kill is EA")
	_check(ea.has(ContractKinds.Kind.TIMED_DELIVERY), "timed delivery is EA")
	_check(ea.has(ContractKinds.Kind.BOUNTY), "bounty is EA")


func test_post_ea_excluded() -> void:
	_check(not ContractKinds.is_ea(ContractKinds.Kind.SMUGGLING), "smuggling not EA")
	_check(not ContractKinds.is_ea(ContractKinds.Kind.PASSENGER), "passenger not EA")
	_check(not ContractKinds.ea_kinds().has(ContractKinds.Kind.SMUGGLING), "ea_kinds excludes smuggling")
	_check(not ContractKinds.ea_kinds().has(ContractKinds.Kind.PASSENGER), "ea_kinds excludes passenger")
	_check(ContractKinds.is_ea(ContractKinds.Kind.FETCH), "is_ea true for fetch")


func test_names_non_empty_and_unique() -> void:
	var seen := {}
	for k in ContractKinds.Kind.values():
		var n := ContractKinds.kind_name(k)
		_check(n != "", "kind %d has a name" % k)
		_check(not seen.has(n), "kind name %s unique" % n)
		seen[n] = true
	_check(ContractKinds.kind_name(ContractKinds.Kind.TIMED_DELIVERY) == "timed_delivery", "timed delivery name")


func test_sources() -> void:
	var s := ContractKinds.sources()
	_check(s.size() == 2, "two sources")
	_check(s.has(ContractKinds.Source.HUB_BOARD), "hub board source")
	_check(s.has(ContractKinds.Source.TOWN), "town source")


func test_kill_targets() -> void:
	var t := ContractKinds.kill_targets()
	_check(t.size() == 2, "two kill targets")
	_check(t.has(&"boss"), "boss target")
	_check(t.has(&"npc_pirate"), "npc_pirate target")
