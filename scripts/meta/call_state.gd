class_name CallState
extends Node
## Reads the running game for a joined dev call (#778) and queues its events on a CallLink: `scene`, `round_start`,
## `round_end` and `snapshot` (`join` and `leave` come from the pause menu, with read()'s state). Read-only: it polls
## the current scene and listens for the raid's end; it never changes a raid, an avatar or the net code. The state is
## game state only: no player id, server address, file path or free text, within the hub's limits (16 keys, numbers,
## booleans and short strings).

const POLL_S := 0.5
const SNAPSHOT_MS := 30000
## The hub's MAX_STATE_STRING and MAX_VERSION.
const MAX_VALUE := 80
const MAX_BUILD := 40

var link: CallLink
## Test seam: returns the scene to read; unset = the tree's current scene.
var scene_provider := Callable()

var _session := -1
var _scene_id := 0
## The Raid (offline) or NetClient (online) whose round has been seen, by instance id.
var _raid_id := 0
var _last_state := {}
var _snapshot_ms := 0


func _ready() -> void:
	var timer := Timer.new()
	timer.wait_time = POLL_S
	timer.autostart = true
	timer.ignore_time_scale = true
	timer.timeout.connect(poll)
	add_child(timer)


## The build both the batch and the state name: the project's version, or "dev" when unset.
static func build() -> String:
	var v := str(ProjectSettings.get_setting("application/config/version", ""))
	return "dev" if v.is_empty() or v.contains("://") else v.left(MAX_BUILD)


## True while `scene` is a raid of an online match this client is still in (the server has let it in, no result yet).
static func in_online_round(scene: Node) -> bool:
	var net := scene as NetRaid
	return net != null and net.client != null and net.client.result == null


## The state of `scene` (null = between scenes: the build alone).
static func read(scene: Node) -> Dictionary:
	var out := {"build": build()}
	if scene == null:
		return out
	if not scene.scene_file_path.is_empty(): # a scene built in code has no file
		out["scene"] = scene.scene_file_path.get_file().get_basename()
	if scene is Main:
		_read_offline(scene as Main, out)
	elif scene is NetRaid:
		_read_net(scene as NetRaid, out)
	elif scene is SpaceMap and (scene as SpaceMap).ship != null:
		out["speed"] = roundi((scene as SpaceMap).ship.velocity.length())
	for key: String in out.keys():
		if out[key] is String:
			if (out[key] as String).contains("://"):
				out.erase(key)
			else:
				out[key] = (out[key] as String).left(MAX_VALUE)
	return out


static func _read_offline(main: Main, out: Dictionary) -> void:
	out["mode"] = "boarding" if main.boarding else ("tutorial" if main.guided else "offline")
	_read_avatar(main.player, out)
	var raid := main.get_node_or_null("Raid") as Raid
	if raid == null:
		return
	out["time_left"] = ceili(raid.time_left)
	out["kills"] = raid.kills
	if raid.is_over():
		_read_result(raid.stats, out)


static func _read_net(net: NetRaid, out: Dictionary) -> void:
	out["mode"] = "net"
	var client := net.client
	if client == null:
		return
	_read_avatar(client.local, out)
	if client.time_left >= 0.0:
		out["time_left"] = ceili(client.time_left)
	if client.result != null: # the client learns its kills only with the server's result
		_read_result(client.result, out)


static func _read_avatar(player: Player, out: Dictionary) -> void:
	if player == null or not is_instance_valid(player):
		return
	out["hp"] = ceili(player.hp)
	if player.gun != null:
		out["weapon"] = String(player.gun.id)
		out["ammo"] = player.ammo
	# Carried / capacity (1 = at the limit, up to Player.OVERLOAD_WEIGHT): the client has this, not the kilograms.
	out["weight"] = snappedf(player.weight, 0.01)


static func _read_result(stats: RaidStats, out: Dictionary) -> void:
	out["result"] = {Raid.Outcome.EXTRACTED: "extracted", Raid.Outcome.MIA: "mia", Raid.Outcome.KIA: "kia"}.get(stats.outcome, "")
	out["kills"] = stats.total_kills()
	out["value"] = stats.item_value
	if stats.outcome == Raid.Outcome.KIA:
		out["hp"] = 0 # online the avatar's last snapshot can still say full health
	if not stats.exit_name.is_empty():
		out["exit"] = stats.exit_name
	if not stats.killer.is_empty():
		out["killer"] = stats.killer


## Called by the timer (and by tests).
func poll() -> void:
	if link == null or not link.is_joined():
		return
	var scene := _scene()
	if scene == null:
		return
	var now := link.now_ms()
	var new_scene := false
	if link.session_id() != _session: # just joined: the join event already named this scene
		_session = link.session_id()
		_scene_id = scene.get_instance_id()
		_raid_id = 0
		_last_state = read(scene)
		_snapshot_ms = now
	elif scene.get_instance_id() != _scene_id:
		_scene_id = scene.get_instance_id()
		new_scene = true
		_queue("scene", read(scene), false)
	_watch_raid(scene)
	if new_scene:
		link.send_now() # the wire contract (TD3): not at the next tick; after the round, so both go in one batch
	if now - _snapshot_ms >= SNAPSHOT_MS:
		_snapshot_ms = now
		var state := read(scene)
		if _without_clock(state) != _without_clock(_last_state):
			_queue("snapshot", state, false)


## The state minus the raid clock: it runs every tick, so on its own it is no change worth a snapshot.
static func _without_clock(state: Dictionary) -> Dictionary:
	var out := state.duplicate()
	out.erase("time_left")
	return out


func _scene() -> Node:
	return scene_provider.call() if scene_provider.is_valid() else get_tree().current_scene


func _queue(kind: String, state: Dictionary, flush: bool) -> void:
	_last_state = state
	link.queue_event(kind, state, flush)


## A raid seen for the first time starts a round and is listened to for its end. Online the round starts once the
## client exists (the server has let us in).
func _watch_raid(scene: Node) -> void:
	var source: Object = null
	var ended: Signal
	var over := false
	if scene is Main:
		var raid := scene.get_node_or_null("Raid") as Raid
		if raid != null:
			source = raid
			ended = raid.ended
			over = raid.is_over()
	elif scene is NetRaid and (scene as NetRaid).client != null:
		var client := (scene as NetRaid).client
		source = client
		ended = client.result_received
		over = client.result != null
	if source == null or source.get_instance_id() == _raid_id:
		return
	_raid_id = source.get_instance_id()
	if over:
		return
	_queue("round_start", read(scene), false)
	if not ended.is_connected(_on_round_end): # still connected after a rejoin
		ended.connect(_on_round_end)


## Raid.ended (the outcome) or NetClient.result_received (the stats): the state is read after it, result included.
func _on_round_end(_result: Variant) -> void:
	if link != null:
		_queue("round_end", read(_scene()), true)
