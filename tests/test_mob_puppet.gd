extends SceneTree
## Headless MobPuppet tests (#675): the hit flash on an HP drop (and not on an equal or higher HP), the fog sample points
## of a live puppet vs a dead one, and that every NetMobs kind (live and dead) runs _draw. Run:
## godot --headless --path . -s tests/test_mob_puppet.gd
## Exits 1 on any failure.
##
## Name no project class_name in this file: load() the scripts in _initialize, after the first frame (#797). Godot 4.6.2
## can segfault while exiting (exit 139, after every check passed) when a -s script makes the engine compile the mob
## classes before it has finished starting up, which a compile-time class reference or a load() in _init does. A script
## that only read MobPuppet.FLASH_SEC and quit crashed in more than half of its runs under load; one that load()ed the
## same scripts after the first frame never crashed in 120.

var _failures := 0
var _checks := 0
var _draws := 0
## MobPuppet and NetMobs, loaded at run time (see the note above).
var Puppet: GDScript
var Mobs: GDScript


func _initialize() -> void:
	await process_frame
	Puppet = load("res://scripts/net/mob_puppet.gd")
	Mobs = load("res://scripts/net/net_mobs.gd")
	if Puppet == null or not Puppet.can_instantiate() or Mobs == null or not Mobs.can_instantiate():
		printerr("FAIL: mob_puppet.gd and net_mobs.gd load")
		quit(1)
		return
	test_hit_flash()
	test_fog_points()
	await test_every_kind_draws()
	print("mob puppet tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func entry(hp: float, anim := 0, facing := 1) -> Dictionary:
	return {"hp": hp, "anim": anim, "facing": facing}


func test_hit_flash() -> void:
	var p = Puppet.new()
	p.apply(entry(1.0))
	check(p._flash == 0.0, "the first state at full HP does not flash")
	p.apply(entry(1.0))
	check(p._flash == 0.0, "an equal HP does not flash")
	p.apply(entry(0.6))
	check(is_equal_approx(p._flash, Puppet.FLASH_SEC), "a lower HP flashes for FLASH_SEC")
	check(is_equal_approx(p.hp, 0.6), "apply stores the new HP")
	p._flash = 0.0
	p.apply(entry(0.9))
	check(p._flash == 0.0, "a higher HP (a heal) does not flash")
	p.apply(entry(0.9 - 0.0005))
	check(p._flash == 0.0, "an HP drop under the 0.001 jitter margin does not flash")
	p.apply(entry(0.5, 2, -1))
	check(p._flash > 0.0 and p.anim == 2 and p.facing == -1.0, "apply takes anim and facing along with the flash")
	p._process(Puppet.FLASH_SEC + 0.01)
	check(p._flash <= 0.0, "the flash runs out after FLASH_SEC")
	p.free()


func test_fog_points() -> void:
	var at := Vector2(100, 200)
	for k in range(Mobs.Kind.GUNNER, Mobs.KIND_MAX + 1):
		var p = Puppet.new()
		p.kind = k
		p.position = at
		var live = p.fog_sample_points()
		check(live == Mobs.sample_points(k, at) and live.size() > 0, "live kind %d reports its NetMobs sample points" % k)
		p.dead = true
		var body = p.fog_sample_points()
		check(body == Mobs.body_points(at), "dead kind %d reports the body points" % k)
		p.free()
	var s = Puppet.new()
	s.kind = Mobs.Kind.STALKER
	s.position = at
	var c = Puppet.new()
	c.kind = Mobs.Kind.CRAWLER
	c.position = at
	check(s.fog_sample_points() != c.fog_sample_points(), "kinds differ in their sample points (the kind is used)")
	check(c.fog_sample_points() != Mobs.body_points(at), "a live crawler's points are not a body's")
	s.free()
	c.free()


func test_every_kind_draws() -> void:
	for k in range(Mobs.Kind.GUNNER, Mobs.KIND_MAX + 1):
		for dead in [false, true]:
			for facing in [1, -1]:
				var p = Puppet.new()
				p.kind = k
				p.dead = dead
				p.apply(entry(0.5, 1, facing))
				p.draw.connect(func(): _draws += 1)
				root.add_child(p)
				var before := _draws
				await process_frame
				await process_frame
				check(_draws > before, "kind %d dead=%s facing=%d runs _draw" % [k, dead, facing])
				p.queue_free()
	# a flashing puppet and a captain at each phase's HP also draw
	for hp in [1.0, 0.6, 0.3, 0.05]:
		var c = Puppet.new()
		c.kind = Mobs.Kind.CAPTAIN
		c.apply(entry(hp))
		c.draw.connect(func(): _draws += 1)
		root.add_child(c)
		var before := _draws
		await process_frame
		await process_frame
		check(_draws > before, "captain at hp %.2f draws" % hp)
		c.queue_free()
	var f = Puppet.new()
	f.kind = Mobs.Kind.STALKER
	f.apply(entry(1.0))
	f.apply(entry(0.2))
	f.draw.connect(func(): _draws += 1)
	root.add_child(f)
	var b := _draws
	await process_frame
	await process_frame
	check(_draws > b, "a flashing stalker draws")
	f.queue_free()
