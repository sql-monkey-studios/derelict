class_name NetRaid
extends Node2D
## The networked raid root (#154, design.md "Networking"): the same node name (NetRaid) on every peer, so RPC paths
## match. It holds every @rpc method (one script on both sides, so the RPC configs match), builds the Level from the
## server's seed, owns the avatars and drives the tick order. Server logic lives in NetServer, client logic in
## NetClient. Slice 2's server combat (#264): avatars shoot and take damage on the server (PvP, the N15 kit), and every
## server-to-client payload leaves through _send (N7a); N11 events go by _net_event. A client draws cosmetic bullets and
## an HP/ammo HUD (loot and doors since #267, below). Server mobs (#266): the server spawns the level's mob roster (the
## regular kinds, the captain, the stalker) through MobSpawner (Main's own spawner) under its Mobs node and runs the
## raid's seeded event (the surge); a client draws them as MobPuppets. The profile is server-owned (#155): the server
## loads it per player id, pushes it on join and after every change; a client only holds a read-only mirror and sends
## validated intents (NetIntent), never a profile, credits, items or XP. Networked loot (#267, #36 S5): each server
## avatar is armed from its server profile's loadout (the N15 kit for an empty one), the server spawns the level's crates
## and vault crates as offline (with a loot seed it rolls per raid and never sends or logs: #267 R1), and a client
## changes an inventory or a container only by sending raid intents (send_raid_intent); it mirrors its own bag and the
## contents of what it opened from the server (NetClient). Doors (#267 D2): the server and every client build the
## level's doors and vault door exactly as single player places them (_spawn_doors). The server's are simulated and
## change only through a DOOR intent or the simulation; a client's are driven by the last state it saw for each
## (NetDoors), and its predicted avatar collides against them. The client loot UI (#267 D3, build_loot_ui): the real
## LootPanel over a networked Looting session that sends every gesture as a raid intent and shows only the server's
## mirrors; quick-use meds and grenades are intents too, a grenade a server projectile. Raid rules and results (#268,
## #36 S6): the server runs one shared W3 Raid (`rules`: one clock, the zones, the power switch, the smuggler) with one
## RaidRun per avatar; the switch and the smuggler are raid intents (NetServer). Each run ends once, EXTRACTED, KIA or
## MIA (the clock), and its result is settled at the next tick (_settle): the loaner kit stripped on an extract, the
## server profile updated (resolve_raid), the RaidResultSink handed its RaidStats, and a RESULT event sent to that peer
## only; an extracted avatar leaves the world. A peer that disconnects mid-raid leaves its avatar standing in the raid
## (Q23), where the same player id can take it back within RECONNECT_WINDOW_SEC (#363). When every run has ended,
## raid_finished; a real server then disconnects its peers and exits.
## A server the raid director runs (#800, --director-link) has a NetInstance (`instance`) that changes admission, settled
## peers, saves and the raid's end (design.md "Director-mode admission"); an unlinked server is as above.
##
## Started by Boot from the launch flags (NetLaunch), or by a test that sets `config` and `standalone = false`.

## Bump when the wire format or the raid rules change; a client refuses a server with another version.
## #268 D2: a peer's RAID_STATE goes every this many snapshots outside an extract zone (20 Hz snapshots: one a second).
const STATE_EVERY := 20
const PROTOCOL_VERSION := 23 # v23 (#814): the combat own-state carries whether the gun in hand is jammed (a ninth field), which a v22 peer would refuse; v22 (#818): a UDP packet over 500 bytes travels in pieces (SmallPackets), which an older game drops, so the bump refuses it at the hello; v20 (#774): weight runs past 1 (to Player.OVERLOAD_WEIGHT) and the jump penalty is spread over that range, so a v19 client would predict another jump from the same snapshot; the bump refuses it at the hello; v19 (#494): the BEACON event (the supply drop's crate position and sound flag) and the SCREECH map-wide cue: shapes a v18 client would refuse as malformed mid-raid, so the bump refuses it at the hello; v18 (#457): the BLACKOUT event (the blackout's start and end, one bool): a new event shape a v17 client would refuse as malformed mid-raid, so the bump refuses it at the hello; v17 (#493): the ANNOUNCE event (a raid event's line, by id): a new event shape a v16 client would refuse as malformed mid-raid, so the bump refuses it at the hello; v16 (#380): a stack entry carries the attachments mounted on a gun (a seventh field) and OWN's busy bits gain BUSY_ATTACH (4), with the ATTACH raid intent: shapes a v15 peer would refuse as malformed, so the bump refuses it at the hello; v15 (#364): the raid_info carries the rooms the server's layout avoided (an eighth field), which the client assembles with so both maps match: a shape a v14 peer would refuse as malformed, so the bump refuses it at the hello; v14 (#326): the combat own-state carries the server's battery charge and swap progress (a seventh and eighth field) and the BATTERY raid intent: new shapes a v13 peer would refuse as malformed, so the bump refuses it at the hello; v13 (#269 D2): a puppet entry carries the avatar's flashlight state (a ninth field) and the combat own-state carries the local one (a sixth): new shapes a v12 peer would refuse as malformed, so the bump refuses it at the hello; v12 (#268 D2): the raid_info carries the server's remaining raid time (a seventh field) and the RAID_STATE event (the clock and the peer's own extract progress): new shapes a v11 peer would refuse, so the bump refuses it at the hello; v11 (#268, #36 S6): the RESULT event (a peer's own raid result) and the POWER and PAY raid intents: new shapes a v10 peer would refuse, so the bump refuses it at the hello; v10 (#267 D3): grenades and their blasts (the PROJ_GRENADE spawn and entry forms, the EXPLOSION event, the BLAST cue), the actor-only REFUSED event, and the MED and THROW raid intents: new event shapes a v9 client would refuse as malformed mid-raid, so the bump refuses it at the hello; still v10 after the #267 review (R1, unreleased): raid intents travel as JSON instead of var_to_bytes, and OWN adds the worn pieces' perks and the busy bits (10 fields); v9 (#267 D2): networked doors: door entries in the snapshot (index 8), the door namespace's GONE (a new snapshot shape, which a v8 client would refuse as malformed mid-raid: the bump refuses it cleanly at the hello); v8 (#267): networked loot: raid intent packets, container entries in the snapshot (index 7), the container namespace's GONE, the CONTENTS and OWN events; v7 (#266): server mobs: mob and body entries in the snapshot, namespaced GONE, mob shots (shooter namespace and projectile kind), the ACID cue, the map-wide SOUND form (the captain's BOSS_ROAR); v6 (#265): GONE, BULLET_ENTER and SOUND events, snapshots filtered by sight; v5 (#264): v3 input frames, N11 events, combat own-state in the snapshot; v4 (#156): the hello carries a login credential (Steam ticket or dev name), not an id; v3 (#155): profile push and intents
## The client's first message is a reliable custom packet (SceneMultiplayer.send_bytes, not an RPC, so the input RPC
## stays the only any_peer method): HELLO_MAGIC, the protocol version (u32), the credential kind (u8: NetAuth.KIND_*),
## the credential length (u16) and credential (a Steam auth ticket, or the dev-login name as UTF-8), then the debug token
## as UTF-8. The server derives the player id itself from the validated credential (#156); the client never names one.
## The server spawns nothing for a peer until a valid hello arrives, and disconnects one that sends a bad hello or none,
## after a one-packet reject (NetAuth.encode_reject) saying why.
const HELLO_MAGIC := 0x48
const MacGpuFixScript := preload("res://scripts/mac_gpu_fix.gd")
const MAX_HELLO_BYTES := 8 + NetAuth.MAX_TICKET_BYTES + 64
## A connected peer that has not said hello within this is disconnected.
const HELLO_TIMEOUT_SEC := 5.0
## A refused peer is sent its reject code, then disconnected this long after (so the code arrives first).
const REJECT_GRACE_SEC := 0.3
## The most players at once, enforced at the hello (#836): ENet itself has SmallPackets.MAX_LINKS slots, so a connection
## that never logs in takes no player's place.
const MAX_PEERS := 8
## #363 (Q23): a peer that dropped mid-raid gets its held avatar back when the same player id logs in again within this
## many seconds of server time (physics ticks); after it the avatar stays held until its death or the raid's end (KIA).
## The playtest server widens it to the whole raid (--net-reconnect-window, #821).
const RECONNECT_WINDOW_SEC := 120.0
## #821: wrong join codes one address may send the server within the window before every hello from it is refused.
const WRONG_TOKEN_LIMIT := 10
const WRONG_TOKEN_WINDOW_MSEC := 60000
## N1: ENet's default packet throttle interval and acceleration (ENET_PEER_PACKET_THROTTLE_INTERVAL and _ACCELERATION),
## kept when _unthrottle sets the deceleration to 0.
const THROTTLE_INTERVAL_MS := 5000
const THROTTLE_ACCELERATION := 2
## #819: how long ENet waits for a silent peer before it drops it, set on both ends (ENet's default starts giving up at
## 5 s, and a client's render can freeze for longer): a client on connecting, the server once it accepts the peer's hello,
## so a connection that never logs in does not hold its slot this long. A peer silent for less than the minimum stays.
## ENet looks only when a resend is due, each wait twice the last, so on a settled connection a peer that is really gone
## goes between the two; right after a stall ENet's round-trip estimate is inflated and it can take about 40 s. That is
## past SmallPackets.LINK_IDLE_MSEC (35 s), which matters only when all its links (MAX_LINKS, 64) are taken. The limit
## (0) is ENet's own.
const PEER_TIMEOUT_LIMIT := 0
const PEER_TIMEOUT_MIN_MSEC := 15000
const PEER_TIMEOUT_MAX_MSEC := 30000
## A client that has not joined (connected and received raid_info) within this fails.
const CONNECT_TIMEOUT_SEC := 10.0
## A peer whose Steam ticket is still being validated after this long is refused (the validator itself gives up at 8 s).
const VALIDATE_TIMEOUT_SEC := 12.0
## SERVER and headless CLIENT processes cap their frame rate so a headless process does not spin a full core.
const HEADLESS_MAX_FPS := 120
## #772: a server with --net-exit-when-empty exits this long after its last connected peer leaves.
const EMPTY_EXIT_GRACE_SEC := 1.0
## #268: once the raid has finished and nobody is choosing what to keep (#810), a real server waits this long (so every
## RESULT arrives first), disconnects its peers, and exits REJECT_GRACE_SEC later.
const RESULT_GRACE_SEC := 1.0
## #821: the exit code that tells tools/raidserver/raid.sh to start a fresh raid (--net-restart-when-done).
const RESTART_EXIT := 75
## #821: how often the server looks for its --net-stop-file.
const STOP_POLL_SEC := 1.0
## Debug autopilot: start once another avatar has been seen for this many consecutive ticks.
const AUTOPILOT_WAIT_TICKS := 30
const PLAYER_SCENE := preload("res://scenes/player.tscn")
## Bytes of the per-raid loot seed (Level.loot_seed) drawn from a crypto RNG: as many as offline's randi() gives.
const LOOT_SEED_BYTES := 4
## Client: a door entry names this client's own door node standing within this many px of the entry's position (the
## same seed-built level puts both at the same place; the margin only absorbs float rounding).
const DOOR_MATCH_PX := 0.5

signal level_ready
## Server (#268): every run has ended and every result was settled (one raid per process).
signal raid_finished
## Server (#800): the director link was lost for good; nothing is saved any more (the orphan end, exit code 3).
signal orphaned

## NetLaunch.parse() result; read from the command line in _ready when empty.
var config := {}
## False in the in-process test harness: never quit the SceneTree, never touch Engine settings.
var standalone := true
## Tests set this to spy on the scene changes (leave to menu, login or connection failure); invalid = switch the real scene.
var scene_changer := Callable()
## A test sets this so a headless standalone client shows the failure screen instead of exiting.
var fail_screen_headless := false
## Server (#268 D2): per peer id, the snapshots counted for RAID_STATE and whether its last one was in a zone.
var _state_n := {}
var _state_zone := {}
## Client with a display (or a test): the server's clock and extract progress (#268 D2), the result screen once the
## server's RESULT arrives, and whether the player left it (signal `left`).
var raid_hud: NetRaidHud
var summary: RaidSummary
## A test (standalone false) can ask for the result screen as a display client would. Read only in a debug build: a
## release client opens it only with a display.
var show_summary := false
signal left
var mode := NetLaunch.Mode.OFFLINE
var level: Level
var server: NetServer
var client: NetClient
var my_id := 0
var connected := false
## Client: the server dropped the link; a result screen opened after that cannot reconcile (#787).
var _server_lost := false
var avatars_node: Node2D
var camera: GameCamera
## Client: the line-of-sight fog on the predicted avatar (#265 D2): presentation only, the server's relevant() stays the authority.
var fog: FogOfWar
## Client: the HP/ammo HUD layer (build_hud); null on the server and in a headless client.
var hud: CanvasLayer
## Client (#269 D2, build_presentation): the darkness tint, its shadow budget, the ambience, the minimap and the pause menu
## the presentation built (null on the server, in a headless client a test has not given them, and the tint on a lit level).
var tint: CanvasModulate
var shadow_budget: ShadowBudget
var ambience: Ambience
var minimap: Minimap
var pause_menu: PauseMenu
var presentation_built := false
## Client (#267 D3, build_loot_ui): the networked loot session and the loot panel over it (and their layer); null on the
## server and in a headless client a test has not given one.
var looting: Looting
var loot_panel: LootPanel
var loot_layer: CanvasLayer
var report: FileAccess
var autopilot_phase := "wait"
var _autopilot_left := 0
var _peer_seen_ticks := 0
var _connect_timer := 0.0
## Server (#772, debug builds, --net-exit-when-empty): seconds left with nobody connected before it quits; 0 = off.
var _empty_left := 0.0
## Server (#821, debug builds, --net-idle-exit): the limit, and the seconds left with no logged-in player; 0 = off.
var _idle_limit := 0.0
var _idle_left := 0.0
## Server (#821, debug builds, --net-stop-file): the file that voids the raid ("" = off).
var _stop_file := ""
var _stop_poll := 0.0
## Server (#821): the raid was voided; nothing steps, settles or saves any more.
var voided := false
var _reconnect_window := RECONNECT_WINDOW_SEC
var _wrong_tokens := {} # address -> the times (msec) of its wrong join codes within the window
## The exit code last asked for (-1 = none). A harness server (standalone false) records it and does not quit.
var requested_exit := -1
## Client (#821): false in a release build. Tests set it false to run a release client's rules.
var debug_build := OS.is_debug_build()
## Client (#821): the "Starting the server..." layer of a playtest join, until raid_info arrives.
var _starting: CanvasLayer
## Client (#772): a dev join is waiting for its server; the connect timeout has not started.
var _awaiting_dev_server := false
## Client (#772): DevServer.pid before this join looked for a server; a different pid later means this join started it.
var _dev_pid_before := -1
## The version a client announces. Tests set a stale one to prove the server refuses it; production never changes it.
var hello_version := PROTOCOL_VERSION
## Server: connected peers that have not yet sent a valid hello (peer id -> seconds waiting). They have no avatar.
var _unaccepted := {}
## Server (#836): each logged-in transport id -> the relay's port ENet sees it on, so its place there can be freed.
var _relay_ports := {}
## Server: peers refused (bad or mismatched hello, no hello in time, or a login that failed).
var refused := 0
## Server (#800): the director link's side of this raid; null on an unlinked server.
var instance: NetInstance
## Server: every player's profile, keyed by player id (#155).
var profiles := ProfileStore.new()
## Server: checks Steam tickets (#156). Null = SteamWebValidator.from_env at start_server; tests set a stub first.
var auth: AuthValidator
## Server: peers whose Steam ticket is being validated (peer id -> seconds validating). They have no avatar and are not timed out
## (the validator bounds its own wait).
var _validating := {}
## Client: supplies the Steam ticket (a Callable returning PackedByteArray); invalid (the default) = SteamTicket.fetch. Tests set a stub.
var ticket_provider := Callable()
## Client: the reject code of a failed login ("" while none), and its signal.
var login_error := ""
signal login_failed(code: String)
var _credential: Array = []
const LOGIN_FAILED_SCENE := "res://scenes/login_failed.tscn"
const MENU_SCENE := "res://scenes/boot.tscn"
## Client: the server's profile as last pushed (a read-only mirror: save() never writes). Null until the first push.
var profile: Profile
var profiles_received := 0
## Server, tests only: keep every payload _send sends in the peer's N7a outbox (NetServer.Peer.outbox). Read only in a
## debug build; a release build never records.
var capture_outbox := false
## Server, tests only: spawn the level's mobs (#266). The in-process tests of the avatar-only slices (S2, S3) and of
## login and the profile turn it off before start_server, so their scenarios stay about avatars. Read only in a debug
## build: a release server always spawns its mobs.
var spawn_mobs := true
## Server, tests only: the loot seed to use instead of the per-raid roll (start_server), so a test's crates and bodies
## hold known loot; -1 (the default) rolls. Read only in a debug build: a release server always rolls its own.
var test_loot_seed := -1
## Server: the parent of every mob and of every projectile a mob fires (null with no mobs).
var mobs_node: Node2D
## Server: the raid's seeded event (#107; #266 D3, #327: the surge, hull breach and supply drop act), ticked with the
## server.
var events: RaidEvents
## Server (#457): whether the blackout is running, as last sent (set only by `_on_blackout_changed`).
var blackout_on := false
## Server (#494): where the supply drop's crate landed (Vector2.INF before a drop); what a joiner is told.
var beacon_at := Vector2.INF
## Client (#494): the one beacon light, built on the server's BEACON event and kept for the raid, as offline's is.
var client_beacon: PointLight2D
## Client (#327): the level's extract zones as this client builds them (display only; _build_client_zones).
var client_zones: Array[ExtractZone] = []
## Client (#327): the index into client_zones (and level.extracts) the hull breach closes, or -1.
var client_breach := -1
## #267 D2: the level's doors, the vault door first (single player's spawn order): the server's simulated ones, or a
## client's own nodes driven by the server's state.
var doors: Array[Door] = []
## Server (#268): the shared raid (Raid.setup_server): its clock, zones, power switch and smuggler, one run per avatar.
var rules: Raid
## Server (#268): receives each avatar's RaidStats once, when its result is settled. Tests set a recording sink.
var result_sink: RaidResultSink = LogResultSink.new()
## Server, tests only: the raid's length in seconds instead of Raid.duration_for (0 = off), like --net-raid-duration.
## Read only in a debug build; the real clock still runs and still ends the raid.
var test_raid_duration := 0.0
## Server, tests only (#269): mobs never target an avatar, like --net-mob-ignore-peers. Read only in a debug build.
var test_mob_ignore_peers := false
## Client, debug builds only (#269): the autopilot that plays this client (hunt and route), null when off.
var pilot: NetAutopilot
## Server (#268): raid_finished has gone out.
var raid_over := false
## Server (#810): the longest a finished raid waits for players still choosing what to keep. Tests shorten it.
var reconcile_max_sec := NetInstance.RECONCILE_MAX_SEC
## Tests (standalone false) set this so the raid's end runs _end_process, as a real server's does.
var test_ends := false
## Server (#810): seconds left of that wait (-1 = the raid is not ending), and of RESULT_GRACE_SEC with nobody choosing.
var _end_left := -1.0
var _end_grace := 0.0
## Server (#268): runs that ended and whose results are not settled yet (settled at the next tick).
var _ended_runs: Array[RaidRun] = []
## Server (#268): extracted avatars, out of the tree (freed with this node).
var _out_of_world: Array[Player] = []
## Server (#268 F2, T1): every player id that has had a run in this raid (player id -> true), set at its join. One run
## per player per raid: a hello naming one is refused ("played"), even after its peer is gone. Per process: the next
## raid starts empty.
var _had_run := {}


func _ready() -> void:
	name = "NetRaid"
	if MacGpuFixScript.relaunching: # this process is quitting: start no server or connection, run no frame (#819)
		process_mode = Node.PROCESS_MODE_DISABLED
		return
	if config.is_empty():
		config = NetLaunch.current()
	mode = config.mode
	if standalone and OS.is_debug_build() and float(config.quit_after) > 0.0:
		get_tree().create_timer(float(config.quit_after), true, false, true).timeout.connect(_quit.bind(0))
	if standalone and (mode == NetLaunch.Mode.SERVER or DisplayServer.get_name() == "headless"):
		Engine.max_fps = HEADLESS_MAX_FPS
	var err := OK
	if mode == NetLaunch.Mode.SERVER:
		err = start_server(config.bind, config.port, config.seed)
	elif mode == NetLaunch.Mode.CLIENT:
		if OS.is_debug_build() and config.get("dev_server", false): # #772: a dev join starts the server if none answers
			_awaiting_dev_server = true
			var waiting := _waiting_layer("Starting local server...")
			_dev_pid_before = DevServer.pid
			await DevServer.ensure(get_tree(), config.port, self)
			if not is_inside_tree():
				return
			waiting.queue_free()
			_awaiting_dev_server = false
		if _is_playtest():
			_starting = _waiting_layer(PlaytestScreen.STARTING)
		err = start_client(config.host, config.port)
	if err != OK:
		if login_error.is_empty(): # a missing login credential is reported (and handled) by _login_failed instead
			print("NET: could not start (%s)" % error_string(err))
			if mode == NetLaunch.Mode.CLIENT:
				_connection_failed.call_deferred() # no network, or no such host: say so and go back to the title
			else:
				_quit(1)


## A line of text on its own screen-space layer (as the HUD is), for a client with nothing else to draw yet.
func _waiting_layer(line: String) -> CanvasLayer:
	var layer := CanvasLayer.new()
	var text := Label.new()
	text.text = line
	text.position = Vector2(16, 16)
	layer.add_child(text)
	add_child(layer)
	return layer


func _mp() -> SceneMultiplayer:
	return multiplayer as SceneMultiplayer


# --- server -----------------------------------------------------------------

func start_server(bind: String, port: int, seed_value: int) -> Error:
	mode = NetLaunch.Mode.SERVER
	var hosted := SmallPackets.host(bind, port, SmallPackets.MAX_LINKS) # #818: no UDP packet over 512 bytes
	if hosted[1] != OK:
		return hosted[1]
	_mp().server_relay = false
	multiplayer.multiplayer_peer = hosted[0]
	server = NetServer.new(self)
	server.mobs_ignore_peers = OS.is_debug_build() and (test_mob_ignore_peers or bool(config.get("mob_ignore_peers", false)))
	if auth == null:
		var web := SteamWebValidator.from_env(self)
		if not web.is_configured():
			print("NET: steam login is not configured (set %s and %s); every Steam ticket is refused"
				% [SteamWebValidator.ENV_APP_ID, SteamWebValidator.ENV_KEY])
		auth = web
	_build_level(seed_value if seed_value >= 0 else randi() & 0x7fffffff, profiles.known_last_rooms())
	server.raid_seed = level.layout_seed
	# #267 R1: a fresh loot roll every raid, as Main's randi() offline, but from a crypto RNG: the layout seed is public
	# (raid_info), so a predictable loot seed would let a client derive every container's contents. Never sent or
	# logged.
	level.loot_seed = Crypto.new().generate_random_bytes(LOOT_SEED_BYTES).decode_u32(0)
	if OS.is_debug_build() and test_loot_seed >= 0:
		level.loot_seed = test_loot_seed
	_spawn_crates()
	_spawn_doors()
	var duration := _raid_duration()
	if spawn_mobs or not OS.is_debug_build():
		_spawn_mobs(duration)
	_spawn_events(duration)
	_start_rules(duration)
	events.begin_server(rules.zones) # a hull breach is in effect from tick 0 (#327)
	multiplayer.peer_connected.connect(_on_peer_connected)
	_mp().peer_packet.connect(_on_peer_packet)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	print("NET: server listening on %s:%d seed %d" % [bind, port, level.layout_seed])
	if int(config.get("director_link", 0)) > 0: # #800: the director alone decides when this instance ends (L12)
		instance = NetInstance.new(self, port, config)
		profiles.save_gate = instance.may_save
		rules.keep_open = true
		if OS.is_debug_build() and float(config.get("reconnect_window", 0.0)) > 0.0:
			_reconnect_window = float(config.reconnect_window)
	elif OS.is_debug_build():
		_empty_left = float(config.get("exit_when_empty", 0.0))
		_idle_limit = float(config.get("idle_exit", 0.0))
		_idle_left = _idle_limit
		var window := float(config.get("reconnect_window", 0.0))
		if window > 0.0:
			_reconnect_window = window
		_stop_file = str(config.get("stop_file", ""))
	return OK


## Server (#266, #36 S4): the level's mob roster, spawned by MobSpawner exactly as single player's Main spawns it (same
## level seeds, indices and order): the regular kinds (D1), then the captain when the level has a lair and the stalker
## on the same raid-chance roll (D3), all under the Mobs node. Every mob (the captain's vent crawlers and the surge's
## crawlers too) and every projectile a mob fires is handed to the server as it enters the tree (_on_mobs_child). The
## captain's map-wide roars go out as map-wide cues (NetServer.map_wide_cue). The raid's seeded event runs beside it
## (_spawn_events); its surge spawns under this Mobs node.
func _spawn_mobs(duration: float) -> void:
	mobs_node = Node2D.new()
	mobs_node.name = "Mobs"
	add_child(mobs_node)
	mobs_node.child_entered_tree.connect(_on_mobs_child)
	var none: Array[Player] = [] # no avatar yet: NetServer.add_peer adds each to every live mob
	MobSpawner.spawn_regular(mobs_node, level, none)
	var captain := MobSpawner.spawn_captain(mobs_node, level, none)
	if captain != null: # offline every captain sound is map-wide; only its roars go out, and with no position (N7a)
		captain.phase_changed.connect(func(_phase: int) -> void: server.map_wide_cue(NetEvent.BOSS_ROAR))
		captain.died.connect(func(_at: Vector2) -> void: server.map_wide_cue(NetEvent.BOSS_ROAR))
	MobSpawner.spawn_stalker(mobs_node, level, none)


## Server (#327): the raid's seeded event, whether or not the server spawned mobs (the harness's mobless servers still get a
## hull breach and a supply drop). Its surge needs the mobs: with none it spawns nothing.
func _spawn_events(duration: float) -> void:
	events = RaidEvents.new()
	events.name = "RaidEvents"
	add_child(events)
	events.setup_server(level, duration, surge_origin)
	if mobs_node != null:
		var none: Array[Player] = []
		events.surge_spawned.connect(func(at: Array) -> void: MobSpawner.spawn_surge(mobs_node, level, at, none))
	events.announced_line.connect(_send_line)
	events.blackout_changed.connect(_on_blackout_changed)
	events.screeched.connect(func() -> void: server.map_wide_cue(NetEvent.SCREECH))
	events.supply_dropped.connect(_on_supply_dropped)


## Server (#457): the blackout's start or end goes out once per change, to every live peer
## (NetServer.blackout_event). A repeated value (a forced blackout during one) sends nothing.
func _on_blackout_changed(active: bool) -> void:
	if server == null or active == blackout_on:
		return
	blackout_on = active
	server.blackout_event(active)


## Server (#494): the drop's crate was placed: record where and send the beacon, with its sound, to every live peer.
func _on_supply_dropped(at: Vector2) -> void:
	if server == null:
		return
	beacon_at = at
	server.beacon_event(at)


## Server (#494): a peer that enters or reattaches after the drop is told where the beacon is, with no sound, right
## after its raid_info. Nothing is sent before a drop.
func _send_beacon_state(entity_id: int) -> void:
	if beacon_at != Vector2.INF and server != null:
		_send(entity_id, &"event", NetEvent.beacon(server.tick, beacon_at, false))


## Client (#494): the server's beacon: build offline's light over the crate, or move the one already built (a second
## event never adds a second light). Built in any client, lit level or not, as offline builds it. A debug forced
## second drop moves the one light to the newest crate, where offline leaves both lights.
func _on_beacon(at: Vector2) -> void:
	if is_instance_valid(client_beacon):
		client_beacon.global_position = at + RaidEvents.BEACON_OFFSET
	else:
		client_beacon = RaidEvents.make_beacon(level, at)


## Server (#457): a peer that enters or reattaches during a blackout is told it is on, right after its raid_info
## (a state, not a one-shot). `entity_id` is the avatar's id, which `_send` resolves to its Peer.
func _send_blackout_state(entity_id: int) -> void:
	if blackout_on and server != null:
		_send(entity_id, &"event", NetEvent.blackout(server.tick, true))


## Server (#493): a line that fires now goes to every remote peer in the raid that has not extracted or finished its run
## (a held, disconnected avatar has no link). A line that fired before a peer entered is never replayed to it,
## outside the standing line.
func _send_line(line: int) -> void:
	if server == null:
		return
	for id: int in server.peers:
		var p: NetServer.Peer = server.peers[id]
		var live := p.remote and p.in_raid and not p.disconnected and not p.kia and not p.extracted
		if live and (p.run == null or not p.run.is_over()):
			_send(id, &"event", NetEvent.announce(server.tick, line))


## Client (#457): the server's blackout is on or off: hide or show the level's emergency lights and drop or restore the
## Ambience drone. Display only: the only writer of `client.blackout` is the BLACKOUT event.
func _apply_blackout(on: bool) -> void:
	if tint != null:
		RaidEvents.show_lights(tint.get_meta("lights"), not on)
	if ambience != null:
		ambience.blackout = on


## Server (#268): the raid's length: Raid.duration_for(level), unless a debug build's --net-raid-duration (or a test's
## test_raid_duration) overrides it.
func _raid_duration() -> float:
	var d := Raid.duration_for(level)
	if OS.is_debug_build():
		var o := test_raid_duration if test_raid_duration > 0.0 else float(config.get("raid_duration", 0.0))
		if o > 0.0:
			d = o
	return d


## Server (#268): the shared raid, on the built level, with the server's events. Its clock starts
## now; every avatar that joins gets a run (NetServer.add_peer).
func _start_rules(duration: float) -> void:
	rules = Raid.new()
	rules.name = "Raid"
	rules.setup_server(level, events, duration)
	add_child(rules)
	rules.run_ended.connect(func(r: RaidRun) -> void: _ended_runs.append(r))


## Server (#267): the level's crates and vault crates, spawned and filled exactly as single player's Main does (Looting's
## spawners, the level's loot seed, rolled in start_server, and indices). The doors come with _spawn_doors.
func _spawn_crates() -> void:
	var spawner := Looting.new()
	spawner.spawn_crates(level)
	spawner.spawn_vault_crates(level)
	spawner.free()


## Server and client (#267 D2): the level's vault door and doors, placed exactly as single player's Main places them
## (VaultDoor.spawn, then Door.spawn_all), all closed. The server simulates its own; a client's are driven by the server's
## state (Door.net_driven), so their collision only changes with the state it last saw.
func _spawn_doors() -> void:
	doors.clear()
	var vault := VaultDoor.spawn(level)
	if vault != null:
		doors.append(vault)
	doors.append_array(Door.spawn_all(level))
	if not is_server():
		for d in doors:
			d.net_driven = true


## Client (#327): the level's extract zones, built from the same level as the server's, with the hull breach's zone marked
## BREACHED. Display only: the index is derived from the seed (RaidEvents.breach_zone_index) as the server's is, and the
## server alone decides extraction.
## Only the breached zone, when not hidden, stays visible: the client cannot know power, payment, seal or reveal
## state of the others, so they are not drawn. Idempotent.
func _build_client_zones() -> void:
	for old in client_zones:
		if is_instance_valid(old):
			old.get_parent().remove_child(old)
			old.queue_free()
	client_zones.clear()
	for e in level.extracts:
		var z := ExtractZone.new()
		z.setup(e.name, e.rect, e.conditional, e.get("kind", ""), e.get("hidden", false))
		z.set_process(false)
		z.visible = false
		level.add_child(z)
		client_zones.append(z)
	client_breach = RaidEvents.breach_zone_index(level.layout_seed, client_zones)
	if client_breach >= 0:
		var b := client_zones[client_breach]
		b.breach()
		if not b.concealed:
			b.visible = true
			b.set_process(true)


## Client (#267 D2): this client's own door node standing at `at` (a door entry's position), or null.
func local_door_at(at: Vector2) -> Door:
	for d in doors:
		if is_instance_valid(d) and d.global_position.distance_to(at) < DOOR_MATCH_PX:
			return d
	return null


## Server: the point the surge's spots are chosen around (single player: its one player): the first live avatar in join
## order, or the level's player spawn while none is live.
func surge_origin() -> Vector2:
	for p: NetServer.Peer in server.peers.values():
		if not p.kia and p.avatar != null and p.avatar.is_inside_tree():
			return p.avatar.global_position
	return level.player_spawn


func _on_mobs_child(n: Node) -> void:
	if n is Mob:
		(n as Mob).stir_enabled = true # L13: online raids only
		server.add_mob(n as Mob)
	elif n is Projectile and (n as Projectile).shooter is Mob:
		server.add_mob_projectile(n as Projectile)


func _on_peer_connected(id: int) -> void:
	if not is_server():
		return
	_unthrottle(id)
	_unaccepted[id] = 0.0 # no avatar and no raid_info until the peer's hello checks out


## N1: ENet's packet throttle off for peer `id` (deceleration 0, so it stays at PACKET_THROTTLE_SCALE). ENet's default
## throttle lowers itself on round-trip jitter alone, not loss, and then discards that share of the peer's unreliable
## packets at the sender: a burst of reliable events (a firefight) on a jittery link could starve its snapshots
## entirely. The configuration is sent to the client too, so its input packets are never throttled either.
func _unthrottle(id: int) -> void:
	var enp := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	var pp := enp.get_peer(id) if enp != null else null
	if pp != null:
		pp.throttle_configure(THROTTLE_INTERVAL_MS, THROTTLE_ACCELERATION, 0)


## #819: this end's patience with peer `id` (the server: each client; a client: the server, id 1). PEER_TIMEOUT_*.
func _set_timeout(id: int) -> void:
	var enp := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	var pp := enp.get_peer(id) if enp != null else null
	if pp != null:
		pp.set_timeout(PEER_TIMEOUT_LIMIT, PEER_TIMEOUT_MIN_MSEC, PEER_TIMEOUT_MAX_MSEC)


## Server: transport peer `net`'s login is accepted, before anything is sent to it: ENet's long timeout (#819: only an
## accepted peer gets it), and no login budget at the relay (#836, SmallPackets.MAX_BYTES_BEFORE_LOGIN).
func _accept_login(net: int) -> void:
	_set_timeout(net)
	var enp := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if enp != null and net in multiplayer.get_peers():
		_relay_ports[net] = enp.get_peer(net).get_remote_port()
		SmallPackets.accept(enp, _relay_ports[net])


## A custom packet from a peer: the hello (accept the peer, or refuse it before anything spawns), or, once accepted, a
## profile intent (#155) or a raid intent (#267).
func _on_peer_packet(id: int, bytes: PackedByteArray) -> void:
	if not is_server():
		return
	var entity := server.entity_of(id) # #363: a live link's avatar (the entity id may differ from the transport id)
	if voided:
		return
	if entity != 0:
		_on_intent_packet(entity, bytes)
		return
	if not _unaccepted.has(id):
		return # a peer that is neither waiting nor accepted
	_unaccepted.erase(id)
	var hello := decode_hello(bytes)
	if hello.is_empty():
		_refuse_peer(id, "bad hello", "bad_hello")
		return
	if int(hello[0]) != PROTOCOL_VERSION:
		_refuse_peer(id, "protocol mismatch (client %d, server %d)" % [int(hello[0]), PROTOCOL_VERSION], "version")
		return
	var token: String = config.get("token", "") if OS.is_debug_build() else ""
	if not token.is_empty() and not _token_accepted(_address_of(id), str(hello[3]) == token):
		_refuse_peer(id, "token mismatch", "token")
		return
	# The player id (#156) is derived here, from a credential the server checks; a client never names its own id.
	var credential: PackedByteArray = hello[2]
	var player_id := ""
	if int(hello[1]) == NetAuth.KIND_DEV:
		var dev := NetAuth.dev_login(credential.get_string_from_utf8(), bool(config.get("allow_dev_login", false)),
			OS.is_debug_build())
		if not dev.ok:
			_refuse_peer(id, "dev login refused (%s)" % dev.error, str(dev.error))
			return
		player_id = dev.player_id
	elif int(hello[1]) == NetAuth.KIND_STEAM:
		_validating[id] = 0.0
		var res: Dictionary = await _validate_ticket(credential)
		if not _validating.has(id) or voided:
			return # the peer left while Steam was being asked
		_validating.erase(id)
		if not res.ok:
			_refuse_peer(id, "steam login refused (%s)" % res.error, str(res.error))
			return
		player_id = NetAuth.steam_player_id(res.get("steam_id", ""))
	else:
		_refuse_peer(id, "bad hello (credential kind)", "bad_hello")
		return
	if not ProfileStore.valid_id(player_id):
		_refuse_peer(id, "bad player id", "bad_hello")
		return
	var held: NetServer.Peer = null
	for other: NetServer.Peer in server.peers.values():
		if other.player_id == player_id: # #485: the first match decides, never dictionary order
			if not other.disconnected:
				_refuse_peer(id, "player id in use", "in_use")
				return
			held = other
			break
	if server.links.size() >= MAX_PEERS: # #836: before a held avatar is given back or a profile is touched
		_refuse_peer(id, "the raid is full", "full")
		return
	if held != null: # #363 (Q23): the same login within the window gets its avatar back; identity is the validated id only
		if raid_over or (rules != null and rules.time_left <= 0.0): # #485: after the end this is a late join, not a settled run
			_refuse_peer(id, "the raid is over", "raid_over")
			return
		if instance != null and instance.refuses_reattach():
			_refuse_peer(id, "the director link is gone for good", "no_seat")
			return
		if not _reattachable(held):
			_refuse_peer(id, "player already had a run in this raid", "played")
			return
		if server.peers.has(id) or server.links.has(id): # ENet reissued another avatar's id: a retry gets another one
			_refuse_peer(id, "transport id is an avatar's id", "in_use")
			return
		_reattach(held, id)
		return
	if _had_run.has(player_id): # #268 F2 (T1): one run per player per raid; a settled player cannot come back for its body
		_refuse_peer(id, "player already had a run in this raid", "played")
		return
	if raid_over or (rules != null and rules.time_left <= 0.0): # #268 F2 (T4): a late joiner would only go MIA at once
		_refuse_peer(id, "the raid is over", "raid_over")
		return
	if server.peers.has(id): # #363: ENet reissued a held avatar's id to a new peer; a retry gets another one
		_refuse_peer(id, "transport id is a held avatar's id", "in_use")
		return
	if instance != null: # #800: after every other check and before the profile opens (a refusal touches no file)
		var no := instance.refusal(player_id)
		if not no.is_empty():
			_refuse_peer(id, "no seat" if no == "no_seat" else "the raid is full", no)
			return
	print("NET: login accepted for peer %d (%s)" % [id, "debug" if int(hello[1]) == NetAuth.KIND_DEV else "steam"])
	var opened := profiles.open(player_id, true)
	if opened != null:
		# #268 F2 (T5): Profile's own crash guard, as offline (Main, Boot): a raid this server (or an earlier one) left
		# unsettled is resolved as a death first, then this raid is marked started and saved, so a mid-raid save (the
		# smuggler's fee) followed by a server crash cannot bank the raid bag. Every settled result clears the mark.
		opened.resolve_abandoned_raid()
		opened.mark_raid_started()
	var as_joined := opened.to_dict().duplicate(true) if opened != null else {} # #821: before the kit below
	var lent := opened != null and opened.loadout.items().is_empty()
	# #267: armed from this server profile before it enters the tree; its loadout is the raid inventory (loot lands here).
	var avatar := _spawn_avatar(id, Player.NetRole.SERVER, opened)
	server.add_peer(id, avatar, true, opened)
	_accept_login(id)
	var p: NetServer.Peer = server.peers[id]
	p.player_id = player_id
	p.as_joined = as_joined
	_had_run[player_id] = true
	if instance != null:
		instance.joined(player_id)
	if lent: # #268, the owner's loaner rule: the kit placed into an empty loadout is lent, and an extract takes it back
		for s in opened.loadout.items():
			p.loaner[s.uid] = true
			p.loaned[s.def.id] = int(p.loaned.get(s.def.id, 0)) + s.count
		for s in p.pouch.items(): # #268 F2 (T2): what the pouch held before the raid is the player's own, never stripped
			p.pre_raid[s.def.id] = int(p.pre_raid.get(s.def.id, 0)) + s.count
		avatar.items_used.connect(_on_items_used.bind(id))
	if opened != null:
		var saved := _death_pouch_rows(p) # what mark_raid_started just saved
		p.saved_pouch = _pouch_key(saved)
		p.saved_units = _pouch_units(saved)
	_send(id, &"raid_info", [PROTOCOL_VERSION, level.layout_seed, id, server.tick, level.room_ids, token,
		rules.time_left if rules != null else 0.0, level.avoid_rooms]) # the clock as it stands now: a late joiner starts right
	var standing := events.standing_line() if events != null else 0 # #493: first entry only; _reattach sends none
	if standing != 0:
		_send(id, &"event", NetEvent.announce(server.tick, standing))
	_send_blackout_state(id)
	_send_beacon_state(id)
	push_profile(id)


## Server (#821): whether a hello's join code is taken. An address that sent WRONG_TOKEN_LIMIT wrong ones within the
## window is refused even with the right one, so the code cannot be guessed at packet speed.
func _token_accepted(address: String, right: bool) -> bool:
	return token_gate(_wrong_tokens, address, right)


## The same limit for any front end (the raid director's too, #801). `wrong` is the caller's address -> times record.
static func token_gate(wrong: Dictionary, address: String, right: bool) -> bool:
	var now := Time.get_ticks_msec()
	var recent: Array = wrong.get(address, []).filter(func(t: int) -> bool: return now - t < WRONG_TOKEN_WINDOW_MSEC)
	if recent.size() >= WRONG_TOKEN_LIMIT:
		wrong[address] = recent
		return false
	if not right:
		recent.append(now)
		wrong[address] = recent
		if recent.size() == WRONG_TOKEN_LIMIT:
			print("NET: too many wrong join codes from %s; refusing it for a minute" % address)
	return right


func _address_of(id: int) -> String:
	var enet := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if enet == null or enet.get_peer(id) == null:
		return ""
	return SmallPackets.remote_ip(enet, enet.get_peer(id).get_remote_port()) # ENet itself only sees the relay (#818)


## #363 (P3, P6): a held (disconnected) avatar may be taken back: still in the raid, not dead, extracted or settled, and
## inside the reconnect window (RECONNECT_WINDOW_SEC unless widened; server ticks, inclusive) of its drop.
func _reattachable(p: NetServer.Peer) -> bool:
	if instance != null and instance.was_kicked(p.id):
		return false
	if not p.disconnected or not p.in_raid or p.kia or p.extracted or p.run == null or p.run.is_over():
		return false
	return server.tick - p.disconnected_tick <= int(_reconnect_window * Engine.physics_ticks_per_second)


## #363: transport peer `net` takes over the held avatar `p` (NetServer.reattach), told as on a first join (raid_info with
## the entity id, the clock as it stands, the profile). No profile open, no abandoned-raid resolve, no new avatar or loan
## (P7): this is the same run.
func _reattach(p: NetServer.Peer, net: int) -> void:
	server.reattach(p.id, net)
	_accept_login(net)
	_state_n.erase(p.id)
	_state_zone.erase(p.id)
	print("NET: peer %d reattached to its avatar" % net)
	var token: String = config.get("token", "") if OS.is_debug_build() else ""
	_send(p.id, &"raid_info", [PROTOCOL_VERSION, level.layout_seed, p.id, server.tick, level.room_ids, token,
		rules.time_left if rules != null else 0.0, level.avoid_rooms])
	_send_blackout_state(p.id)
	_send_beacon_state(p.id)
	push_profile(p.id)
	if instance != null:
		instance.peer_reattached(p)


## An accepted peer's intent. A raid intent (#267, NetIntent.RAID_MAGIC) is queued for the next server tick
## (NetServer.receive_raid_intent). A profile intent is validated, applied to its server-side profile, and the profile
## pushed back (also on a rejection, so the client's mirror snaps back to the server's truth).
func _on_intent_packet(id: int, bytes: PackedByteArray) -> void:
	if not bytes.is_empty() and bytes[0] == NetIntent.RAID_MAGIC:
		server.receive_raid_intent(id, bytes)
		return
	var throttled0 := server.intents_throttled
	server.receive_intent(id, bytes)
	if server.intents_throttled == throttled0: # a throttled packet gets no push-back
		push_profile(id)


## Send `id` its profile as the server holds it (reliable, authority-only RPC).
func push_profile(id: int) -> void:
	var p: NetServer.Peer = server.peers.get(id)
	if p == null or p.profile == null or not p.remote:
		return
	if instance != null and not p.in_raid and p.profile.dirty:
		return # #800: a result or choice that is not saved yet is not shown
	_send(id, &"profile", p.profile.to_dict())


## N7a: the one way a server-to-client payload leaves, for every kind: &"snapshot", &"event" (N11), &"raid_info",
## &"profile", and (#267) &"contents" and &"own", the loot payloads (NetLoot), which go by the N11 event RPC as CONTENTS
## and OWN events, and (#268) &"result", the peer's own raid result (a RESULT event). In a debug build with capture_outbox set, it first records [server tick, kind, deep copy] in the peer's
## outbox; in any debug build a snapshot's size also goes into the run's size record (NetServer.note_snapshot, S4.5). A
## peer with no network behind it (a test avatar) gets nothing.
func _send(id: int, kind: StringName, payload: Variant) -> void:
	var p: NetServer.Peer = server.peers.get(id) if server != null else null
	if p != null and not p.remote:
		return
	var mp := multiplayer.multiplayer_peer
	if mp == null or mp.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	if OS.is_debug_build() and p != null:
		if kind == &"snapshot":
			server.note_snapshot(payload)
		if capture_outbox:
			server.record_outbox(p, kind, payload)
	var net := p.net_id if p != null else id # #363: the avatar's current transport id
	match kind:
		&"snapshot":
			_net_snapshot.rpc_id(net, payload)
		&"event", &"contents", &"own", &"result", &"raid_state":
			_net_event.rpc_id(net, payload)
		&"raid_info":
			_net_raid_info.rpc_id(net, payload)
		&"profile":
			_net_profile.rpc_id(net, payload)
		_:
			push_error("NetRaid._send: unknown kind %s" % kind)


## Server-side raid result for peer `id` (#155): `kind` is &"extract", &"death" or &"mia" (MIA is the death rule). Applies
## Profile.apply_extract / apply_death with the avatar's raid inventory, awards XP from a SERVER-side amount (an extract
## is worth Profile.extract_xp of the bag unless `xp` >= 0 overrides it; a death or MIA awards nothing unless `xp` > 0),
## saves, ends the raid (the peer is no longer in_raid, so trading intents are accepted) and pushes the profile. No
## network message reaches this: the server's raid rules call it when a run ends (_settle, #268).
func resolve_raid(id: int, kind: StringName, xp := -1) -> bool:
	var p: NetServer.Peer = server.peers.get(id) if server != null else null
	if p == null or p.profile == null or kind not in [&"extract", &"death", &"mia"]:
		return false
	_apply_result(p, kind, xp)
	p.in_raid = false
	push_profile(id)
	return true


## Apply a raid result to `p`'s profile (resolve_raid). A death or MIA clears the loadout in place (apply_death), which
## is the avatar's bag: a KIA's body was already built by moving the stacks into its own inventory (NetServer._on_died),
## so the body keeps them.
func _apply_result(p: NetServer.Peer, kind: StringName, xp: int) -> void:
	if p.avatar != null and is_instance_valid(p.avatar):
		p.profile.battery_charge = p.avatar.battery.charge # #326: the charge a raider leaves with, as main.gd saves it offline
	p.profile.last_rooms = level.room_ids.duplicate() # #364: as RoomHistory offline; the apply_* below saves it
	if kind == &"extract":
		var earned := Profile.extract_xp(p.raid_inventory) if xp < 0 else xp
		p.profile.apply_extract(p.raid_inventory)
		p.profile.award_xp(earned)
	else:
		p.profile.apply_death(p.raid_inventory)
		if xp > 0:
			p.profile.award_xp(xp)
	p.raid_inventory = p.profile.loadout # a death clears it in place; an extract leaves the emptied loadout


static func encode_hello(version: int, token: String, kind := NetAuth.KIND_DEV, credential := PackedByteArray()) -> PackedByteArray:
	var b := PackedByteArray([HELLO_MAGIC, 0, 0, 0, 0, kind, 0, 0])
	b.encode_u32(1, version)
	b.encode_u16(6, credential.size())
	b.append_array(credential)
	b.append_array(token.to_utf8_buffer())
	return b


## [version, kind, credential bytes, token] from a hello packet, or [] when it is malformed (wrong magic, size or
## credential length).
static func decode_hello(b: PackedByteArray) -> Array:
	if b.size() < 8 or b.size() > MAX_HELLO_BYTES or b[0] != HELLO_MAGIC:
		return []
	var cred_len := int(b.decode_u16(6))
	if 8 + cred_len > b.size():
		return []
	return [int(b.decode_u32(1)), int(b[5]), b.slice(8, 8 + cred_len), b.slice(8 + cred_len).get_string_from_utf8()]


## Validate a Steam ticket with the server's validator (never throws: no validator = unavailable). `await` it.
func _validate_ticket(ticket: PackedByteArray) -> Dictionary:
	if auth == null or ticket.is_empty() or ticket.size() > NetAuth.MAX_TICKET_BYTES:
		return {"ok": false, "steam_id": "", "error": "unavailable" if auth == null else "invalid_ticket"}
	var res: Variant = await auth.validate(ticket)
	if typeof(res) != TYPE_DICTIONARY or not bool(res.get("ok", false)):
		return {"ok": false, "steam_id": "", "error": str(res.get("error", "invalid_ticket")) if typeof(res) == TYPE_DICTIONARY else "unavailable"}
	return res


## Refuse `id`: tell it why (a reject code, so the client can show a message), then disconnect. `why` is the server log
## line and never holds a credential.
func _refuse_peer(id: int, why: String, code := "") -> void:
	_unaccepted.erase(id)
	_validating.erase(id)
	# #363, #485: no live transport link behind this id (the connection already dropped; ENet may since have reissued the
	# id to nobody, or it is a held avatar's old id): there is nothing to tell or disconnect, so no log line and no count.
	if is_inside_tree() and not id in multiplayer.get_peers():
		return
	refused += 1
	print("NET: refused peer %d (%s)" % [id, why])
	if code.is_empty() or not is_inside_tree():
		_mp().disconnect_peer(id)
		return
	# The reject must reach the client before the link drops, or it only sees a bare disconnect: send it, give it a moment,
	# then disconnect (the client closes its side on receiving it). The peer has no avatar and its packets are ignored meanwhile.
	_mp().send_bytes(NetAuth.encode_reject(code), id, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)
	get_tree().create_timer(REJECT_GRACE_SEC, true, false, true).timeout.connect(func() -> void:
		var peer := multiplayer.multiplayer_peer
		if peer != null and id in multiplayer.get_peers():
			_mp().disconnect_peer(id))


func _on_peer_disconnected(id: int) -> void:
	if not is_server():
		return
	_unaccepted.erase(id)
	_validating.erase(id)
	# #836: a player that logged in is gone (drop_peer comes here too), so its relay place is freed now. Never one that
	# did not: that place stays counted against its address until it goes silent, so connecting and leaving passes no cap.
	if _relay_ports.has(id):
		var enp := multiplayer.multiplayer_peer as ENetMultiplayerPeer
		if enp != null:
			SmallPackets.release(enp, _relay_ports[id])
		_relay_ports.erase(id)
	var entity := server.entity_of(id) # #363: a drop for a transport id with no live link touches no avatar
	if entity == 0:
		return
	server.links.erase(id)
	var gone: NetServer.Peer = server.peers.get(entity)
	if gone == null or gone.disconnected:
		return
	if gone.looting != null and is_instance_valid(gone.looting):
		gone.looting.release_hold() # #267 R1: as at death, a held stack goes back (its grid, bag or pouch) first
	if gone.in_raid:
		# Q23 (#268): the avatar stays in the raid, in the world and killable, standing still with no input; the peer and
		# its open profile stay until its result (KIA at its death, or KIA when the clock ends), and nothing is sent to
		# it. The same player id may take it back (#363, reattach) until the reconnect window after this tick ends.
		gone.disconnected = true
		gone.disconnected_tick = server.tick
		if gone.run != null:
			gone.run.progress_frozen = true # a disconnected avatar never extracts (Q23): it stays until killed or the clock ends
		gone.remote = false
		gone.net_id = 0 # #485: no transport link while held (nothing is sent: remote is false); a reattach sets the new one
		gone.buffer.clear()
		gone.raid_queue.clear()
		gone.held = gone.held.neutral()
		gone.empty_streak = NetServer.HELD_DECAY_TICKS
		print("NET: peer %d left mid-raid; its avatar stays in the raid" % id)
		if instance != null:
			instance.peer_held(gone)
		return
	if instance != null and instance.holds(gone): # #800: its profile stays open until it is saved
		gone.disconnected = true
		gone.remote = false
		gone.net_id = 0
		return
	_close_peer(gone)


## The peer goes: its profile closes and its avatar leaves.
func _close_peer(p: NetServer.Peer) -> void:
	if p.profile != null:
		profiles.close(p.player_id)
	_state_n.erase(p.id)
	_state_zone.erase(p.id)
	var avatar := server.remove_peer(p.id)
	if avatar != null:
		_out_of_world.erase(avatar)
		avatar.queue_free()
	if instance != null and p.profile != null:
		instance.peer_closed(p.id, p.player_id)


## #800: disconnect a connected peer (a settled one, or a kick). SceneMultiplayer emits no peer_disconnected for a
## server's own disconnect, so the server's handling runs here.
func drop_peer(p: NetServer.Peer) -> void:
	var net := p.net_id
	if net in multiplayer.get_peers():
		_mp().disconnect_peer(net)
	_on_peer_disconnected(net)


func is_server() -> bool:
	return mode == NetLaunch.Mode.SERVER


# --- client -----------------------------------------------------------------

func start_client(host: String, port: int) -> Error:
	mode = NetLaunch.Mode.CLIENT
	_credential = _login_credential()
	if _credential.is_empty():
		login_error = "no_steam" # no Steam ticket and no debug login: say so instead of connecting
		_login_failed.call_deferred("no_steam")
		return ERR_UNAUTHORIZED
	var joining := SmallPackets.join(host, port) # #818: no UDP packet over 512 bytes
	if joining[1] != OK:
		return joining[1]
	_mp().server_relay = false
	multiplayer.multiplayer_peer = joining[0]
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_connection_failed)
	multiplayer.server_disconnected.connect(_server_disconnected)
	_mp().peer_packet.connect(_on_server_packet)
	return OK


func _on_connected_to_server() -> void:
	connected = true
	if OS.is_debug_build(): # #818: the soak check tells a join with no map from a server it could not reach
		print("NET: connected to the server")
	_set_timeout(1)
	_send_hello()


func _connection_failed() -> void:
	if not login_error.is_empty():
		return
	print("NET: connection failed")
	_fail_to_title("Could not connect to the server.", 1, PlaytestJoin.TITLE_NO_JOIN)


func _server_disconnected() -> void:
	if not login_error.is_empty():
		return # a login failure already handled this (message + back to the title)
	print("NET: disconnected")
	_server_lost = true
	if summary != null:
		summary.connection_lost() # the result screen is up: stay on it until Continue, with no stash-full step (#787)
		return
	_fail_to_title("The connection to the server was lost.", 0, PlaytestJoin.TITLE_LOST)


func _process(delta: float) -> void:
	if is_server():
		for id: int in _unaccepted.keys():
			_unaccepted[id] += delta
			if _unaccepted[id] >= HELLO_TIMEOUT_SEC:
				_refuse_peer(id, "no hello", "timeout")
		for id: int in _validating.keys():
			_validating[id] += delta
			if _validating[id] >= VALIDATE_TIMEOUT_SEC:
				_refuse_peer(id, "steam validation timed out", "unavailable")
		if _empty_left > 0.0:
			_count_empty(delta)
		_count_idle(delta)
		_count_end(delta)
		_poll_stop_file(delta)
		return
	if mode != NetLaunch.Mode.CLIENT or client != null or _awaiting_dev_server or multiplayer.multiplayer_peer == null:
		return
	_connect_timer += delta
	if _connect_timer >= CONNECT_TIMEOUT_SEC + (VALIDATE_TIMEOUT_SEC + 2.0 if connected else 0.0): # connected: the server may be asking Steam
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
		_connection_failed()


## Server (#772): the wait for a first peer, then EMPTY_EXIT_GRACE_SEC after the last connected one leaves. It counts
## links, so a disconnected player's held avatar does not keep the server up; a DevServer probe never becomes a peer.
func _count_empty(delta: float) -> void:
	if not multiplayer.get_peers().is_empty():
		_empty_left = EMPTY_EXIT_GRACE_SEC
		return
	_empty_left -= delta
	if _empty_left <= 0.0:
		print("NET: nobody connected; exiting")
		_quit(0)


## Server (#821): quit after _idle_limit with no logged-in player, from the start and after the last one leaves. It
## counts accepted players (server.links), so a connection that never logs in does not keep the machine on. A finished
## or voided raid has its own way out.
func _count_idle(delta: float) -> void:
	if _idle_limit <= 0.0 or raid_over or voided:
		return
	if not server.links.is_empty():
		_idle_left = _idle_limit
		return
	_idle_left -= delta
	if _idle_left <= 0.0:
		_idle_limit = 0.0
		print("NET: no player logged in; exiting")
		_quit(0)


func _poll_stop_file(delta: float) -> void:
	if _stop_file.is_empty() or voided:
		return
	_stop_poll += delta
	if _stop_poll < STOP_POLL_SEC:
		return
	_stop_poll = 0.0
	if FileAccess.file_exists(_stop_file):
		void_raid()


## Server (#821): the raid never happened (an update or a time limit stops the machine). Every unsettled player's
## profile file is written back as it was right after they joined, raid mark cleared (no death, no loot), held avatars
## included; the cached profile then refuses every later save. Everyone is disconnected and the process quits 0.
func void_raid() -> void:
	if voided or server == null:
		return
	voided = true
	_ended_runs.clear()
	for p: NetServer.Peer in server.peers.values():
		if p.profile == null or not p.in_raid or p.as_joined.is_empty():
			continue
		var back := Profile.from_dict(p.as_joined)
		if back != null:
			back.path = p.profile.path
			back.volatile = p.profile.volatile
			back.raid_in_progress = false
			back.save_gate = p.profile.save_gate # #800: a director-mode server writes only while its gate is open
		if back == null or not back.save():
			push_warning("NET: could not restore the profile of %s" % p.player_id)
		p.profile.read_only = true
	for p: NetServer.Peer in server.peers.values():
		p.remote = false # nothing more is sent to anyone
	print("NET: raid voided; stopping")
	_disconnect_and_quit(0)


## Client (#821): a session the player started with "Join online". Only PlaytestJoin.config marks one, in-game.
func _is_playtest() -> bool:
	return bool(config.get("playtest", false))


## Client (#821): whether the debug login and token are sent: a debug build, or a playtest session. The server alone
## decides whether to accept them (a release server never does).
func sends_debug_login() -> bool:
	return debug_build or _is_playtest()


## The token this client sends and expects back ("" when it sends none).
func _client_token() -> String:
	return str(config.get("token", "")) if sends_debug_login() else ""


## The login credential for the hello: the dev login (sends_debug_login) as [KIND_DEV, name bytes], else the Steam
## auth ticket as [KIND_STEAM, ticket]; empty when neither exists (Steam not running). A release build sends a dev
## login only for a playtest session, whatever the flags say.
func _login_credential() -> Array:
	var dev := str(config.get("dev_login", ""))
	if sends_debug_login() and not dev.is_empty():
		return [NetAuth.KIND_DEV, dev.to_utf8_buffer()]
	var ticket: PackedByteArray = ticket_provider.call() if ticket_provider.is_valid() else SteamTicket.fetch()
	if ticket.is_empty() or ticket.size() > NetAuth.MAX_TICKET_BYTES:
		return []
	return [NetAuth.KIND_STEAM, ticket]


func _send_hello() -> void:
	_mp().send_bytes(encode_hello(hello_version, _client_token(), int(_credential[0]), _credential[1]), 1,
		MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


## Client: a packet from the server. Only a login reject is expected (the server's data goes by RPC).
func _on_server_packet(_id: int, bytes: PackedByteArray) -> void:
	var code := NetAuth.decode_reject(bytes)
	if not code.is_empty() and client == null:
		login_error = code
		_login_failed(code)


## Client: the server could not be reached or was lost. A client with a display (a dev join from the menu) says why and goes
## back to the title route as _login_failed does, rather than quitting the game; a headless client just exits with `code`.
## A playtest session (#821) always goes to the failure screen.
func _fail_to_title(message: String, code: int, title: String) -> void:
	if not _is_playtest() and (not standalone or _headless_exit()):
		_quit(code)
		return
	_show_failure(title, message)


func _headless_exit() -> bool:
	return DisplayServer.get_name() == "headless" and not fail_screen_headless


## Client: close the link and open the failure screen with `title` and `message` (with Join again after a playtest).
func _show_failure(title: String, message: String) -> void:
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	NetLaunch.net_disabled = true
	NetLaunch.login_title = title
	NetLaunch.login_error = message
	NetLaunch.rejoin = _is_playtest()
	_change_scene(LOGIN_FAILED_SCENE)


## Scene changes go through this so a test can intercept them; the default switches the real scene.
func _change_scene(path: String) -> void:
	if scene_changer.is_valid():
		scene_changer.call(path)
	else:
		get_tree().change_scene_to_file(path)


## Client: the login did not work. Say why and go back to the title (single-player) route; a headless client just exits.
## A playtest session (#821) says it in the player's words, and a refused code is asked for again.
func _login_failed(code: String) -> void:
	var message := PlaytestJoin.reject_message(code) if _is_playtest() else NetAuth.message_for(code)
	print("NET: login failed: %s" % message)
	login_failed.emit(code)
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	if _is_playtest():
		PlaytestJoin.ask_again = code == "token"
	else:
		if not standalone:
			return
		if _headless_exit():
			_quit(1)
			return
	_show_failure(PlaytestJoin.reject_title(code), message)


## Client: send a profile intent (NetIntent.sell / move / buy) to the server. Never a profile, credits, items or XP.
func send_intent(bytes: PackedByteArray) -> void:
	var peer := multiplayer.multiplayer_peer
	if peer == null or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	_mp().send_bytes(bytes, 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)


## Client (#267): send one raid intent (a RaidIntents Dictionary: an action, ids, grid names, cells) to the server on the
## reliable intent channel. The server validates and applies it on its own tick; the client's bag and any open container
## change only when the server's OWN and CONTENTS events say so.
func send_raid_intent(intent: Dictionary) -> void:
	var peer := multiplayer.multiplayer_peer
	if peer == null or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	_mp().send_bytes(NetIntent.encode_raid(intent), 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE, 0)
	if client != null:
		client.note_raid_intent(intent) # #793: the attachment swap's jump grace counts from this send


## Client (#268 D2): the interact key, with no container or door to take it: ask the server to flip the power switch, or
## to pay the smuggler, when the avatar stands at one (NetClient.rule_intent). True when an intent was sent. The server
## decides; nothing changes here until its mirrors say so.
func send_rule_intent() -> bool:
	if client == null:
		return false
	var intent := client.rule_intent()
	if intent.is_empty():
		return false
	send_raid_intent(intent)
	return true


## Client (#268 D2): the server's RESULT arrived. With a display, open the single-player result screen on it (a
## headless client has none). The server already saved: nothing is written locally.
func _on_result_received(stats: RaidStats) -> void:
	if OS.is_debug_build(): # #269: the process test reads each client's own outcome from its log
		print("NET: my result %s, extract %s, killer %s" % [stats.title(),
			stats.exit_name if not stats.exit_name.is_empty() else "-", stats.killer if not stats.killer.is_empty() else "-"])
	if not (standalone and DisplayServer.get_name() != "headless") and not (show_summary and OS.is_debug_build()):
		return
	if summary != null:
		return
	MouseCapture.end_raid()
	summary = RaidSummary.new()
	summary.online = true # every server limits the stash-full step (#801, #810)
	add_child(summary)
	summary.setup(stats)
	summary.continued.connect(leave_to_menu)
	if _is_playtest():
		summary.add_join_again(join_again)
	_wire_reconcile() # #689: the server's overflow, if any, opens the reconcile step; the choices go back as intents


## Client (#689): the result screen asks the SERVER to keep, drop or leave behind overflow; it changes nothing locally and
## shows only the profile the server pushes back.
func _wire_reconcile() -> void:
	summary.on_keep = func(inv: String, cell: Vector2i) -> void: send_intent(NetIntent.keep(inv, cell))
	summary.on_discard = func(inv: String, cell: Vector2i) -> void: send_intent(NetIntent.discard(inv, cell))
	summary.on_leave_all = func() -> void: send_intent(NetIntent.leave_overflow())
	if _server_lost:
		summary.connection_lost()
	if profile != null:
		summary.sync_reconcile(profile)


## Client (#268 D2): the result screen's Continue. Disconnects cleanly (no local profile write: the server saved) and goes
## back to the title route, as the offline result returns to the hub. A test (standalone false) only gets `left`.
func leave_to_menu() -> void:
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	left.emit()
	if not standalone:
		return
	NetLaunch.net_disabled = true # Boot then ignores the net flags and starts single-player (the title route)
	NetLaunch.login_error = ""
	_change_scene(MENU_SCENE)


## Client (#821): the result screen's Join again. Leaves this raid and opens the join screen, which waits a moment
## before it probes (the server may be starting a fresh raid).
func join_again() -> void:
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	NetLaunch.net_disabled = true
	PlaytestJoin.rejoin = true
	_change_scene(PlaytestJoin.SCENE)


## Client: keep the server's profile as a read-only mirror. A malformed one disconnects, like a malformed snapshot.
func _on_profile(data: Variant) -> void:
	var p: Profile = null
	if typeof(data) == TYPE_DICTIONARY:
		p = Profile.from_dict(data)
	if p == null:
		_refuse("NET: malformed profile")
		return
	p.read_only = true
	profile = p
	profiles_received += 1
	if summary != null and summary.on_keep.is_valid():
		summary.sync_reconcile(p) # the server's answer to a keep / discard / leave (#689)


## True when `info` is a well-formed raid_info: [version: int, seed: int, peer id: int, tick: int, room ids, token: String, time left: float, avoided room ids].
static func _valid_raid_info(info: Variant) -> bool:
	if typeof(info) != TYPE_ARRAY or (info as Array).size() != 8:
		return false
	if not _string_list(info[7]) or info[7].size() > ProfileStore.MAX_AVOID_ROOMS or not Array(info[7]).all(ProfileStore.valid_id):
		return false # the avoid list is capped and holds only room ids (#411)
	if typeof(info[6]) != TYPE_FLOAT or not is_finite(float(info[6])) or float(info[6]) < 0.0:
		return false
	for i in 4:
		if typeof(info[i]) != TYPE_INT:
			return false
	if typeof(info[5]) != TYPE_STRING:
		return false
	return _string_list(info[4])


## True when `v` is a packed string array or an array of strings.
static func _string_list(v: Variant) -> bool:
	if typeof(v) == TYPE_PACKED_STRING_ARRAY:
		return true
	if typeof(v) != TYPE_ARRAY:
		return false
	for s: Variant in v:
		if typeof(s) != TYPE_STRING:
			return false
	return true


func _on_raid_info(info: Variant) -> void:
	if client != null:
		return # already joined: a duplicate raid_info is a no-op
	if not _valid_raid_info(info):
		_refuse("NET: malformed raid_info")
		return
	if int(info[0]) != PROTOCOL_VERSION:
		_refuse("NET: protocol mismatch", PlaytestJoin.OTHER_VERSION)
		return
	var token := _client_token()
	if not token.is_empty() and str(info[5]) != token:
		_refuse("NET: token mismatch", PlaytestJoin.WRONG_CODE, PlaytestJoin.TITLE_WRONG_CODE)
		return
	_build_level(int(info[1]), PackedStringArray(info[7]))
	if PackedStringArray(info[4]) != level.room_ids:
		_refuse("NET: map mismatch", PlaytestJoin.OTHER_MAP)
		return
	if _starting != null:
		_starting.queue_free()
		_starting = null
	_spawn_doors()
	_build_client_zones()
	my_id = int(info[2])
	var avatar := _spawn_avatar(my_id, Player.NetRole.PREDICTED)
	client = NetClient.new(self, avatar)
	client.time_left = float(info[6])
	client.result_received.connect(_on_result_received)
	client.beacon_received.connect(_on_beacon)
	if standalone and DisplayServer.get_name() != "headless":
		camera = GameCamera.new()
		camera.target_path = avatar.get_path()
		add_child(camera)
		camera.apply_limits(level.world_rect())
		camera.make_current()
		build_hud()
		build_fog()
		build_loot_ui()
		build_presentation()
		client.quick_keys = true # F / Q (and their wheels) send MED / THROW intents
	if OS.is_debug_build() and not str(config.get("report", "")).is_empty():
		report = FileAccess.open(config.report, FileAccess.WRITE)
	if OS.is_debug_build() and int(config.get("autopilot_ticks", 0)) > 0:
		_autopilot_left = config.autopilot_ticks
		client.input_override = NetInput.new()
	if OS.is_debug_build() and (bool(config.get("hunt", false)) or not str(config.get("route", "")).is_empty()):
		start_autopilot(str(config.get("route", "")), bool(config.get("hunt", false)))
	print("NET: joined as peer %d seed %d" % [my_id, level.layout_seed])
	level_ready.emit()


## Client with a display (or a test): the line-of-sight fog on the predicted avatar (W5), its view clamped to the
## server's N13 sight rect so it never shows what the server would not send. Presentation only. Idempotent; never on the
## server. Not built in a headless client: its per-tick sight cast would only slow the in-process harness.
func build_fog() -> void:
	if client == null or fog != null:
		return
	var avatar := client.local
	fog = FogOfWar.new()
	fog.view_clamp = func() -> Rect2: return NetServer.sight_rect(avatar)
	fog.setup(level, avatar, camera)
	add_child(fog)


## Client with a display (or a test): the HP bar, weapon bar and battery gauge (#326) bound to the local avatar, which
## the snapshots' own combat state overwrites. Idempotent; never on the server. No minimap, feedback or darkness yet (S7).
func build_hud() -> void:
	if client == null or hud != null:
		return
	hud = CanvasLayer.new()
	hud.name = "NetHud"
	add_child(hud)
	var hb := HealthBar.new()
	hb.player = client.local
	hud.add_child(hb)
	var wb := WeaponBar.new()
	wb.player = client.local
	hud.add_child(wb)
	var bg := BatteryGauge.new() # #326: the flashlight state and the server's charge, read from the local avatar's battery
	bg.player = client.local
	hud.add_child(bg)
	raid_hud = NetRaidHud.new() # the server's clock and this avatar's own extract progress (#268 D2)
	raid_hud.client = client
	hud.add_child(raid_hud)


## Client with a display (or a test): the loot UI (#267 D3). A Looting session in networked mode (its intents go to
## send_raid_intent, never applied here; its player is the predicted avatar, which only positions the E key's nearest
## container or door) and the real LootPanel over it, on its own layer. NetClient hands the session the server's mirrors
## whenever they change and draws the containers in sight as view nodes for it. Idempotent; never on the server. Not
## built in a headless client unless a test calls it.
func build_loot_ui() -> void:
	if client == null or looting != null:
		return
	looting = Looting.new()
	looting.name = "NetLooting"
	looting.setup(client.local)
	looting.net_send = send_raid_intent
	looting.net_views = client.container_views
	looting.net_doors = client.door_uids
	looting.net_rules = send_rule_intent # E with no container or door: POWER / PAY (#268 D2)
	add_child(looting)
	loot_layer = CanvasLayer.new()
	loot_layer.name = "NetLoot"
	add_child(loot_layer)
	loot_panel = LootPanel.new()
	loot_panel.setup(looting, client.local)
	loot_layer.add_child(loot_panel)
	client.loot = looting
	client.sync_container_views()
	client.sync_loot_view()


## Client with a display (or a test): the rest of the single-player presentation (#269 D2, #36 S7), built from the offline
## pieces and presentation only. Darkness and the lights (Darkness, ShadowBudget) with a Flashlight on the local avatar and
## on every puppet (its on/off is the entry's flashlight bit); Ambience; the Minimap in the net HUD layer (no client Raid:
## an extract shows open when it is not conditional); combat feedback (CombatFeedback: shot shake and a casing per
## predicted shot, the hurt vignette and shake from DAMAGE, a hit marker on this client's own strikes) drawn by the net
## HUD; and a PauseMenu in its networked mode. Idempotent; never on the server. Not built in a headless client unless a
## test calls it. The blackout follows the server's BLACKOUT event (_apply_blackout). Left out: LairLights and
## StalkerDread (no client captain or stalker node), damage numbers (the server sends the shooter no amount).
func build_presentation() -> void:
	if client == null or presentation_built:
		return
	presentation_built = true
	build_hud()
	var avatar: Player = client.local
	CombatFeedback.load_settings()
	Ambience.load_settings()
	tint = Darkness.apply(self, level) # null on a lit level
	if tint != null:
		shadow_budget = ShadowBudget.new() # #121: only the nearest emergency lights keep shadows
		shadow_budget.name = "ShadowBudget"
		shadow_budget.setup(tint.get_meta("lights"), avatar)
		add_child(shadow_budget)
		avatar.add_child(Flashlight.new())
		for p: Player in client.puppets.values():
			p.add_child(Flashlight.new())
		ambience = Ambience.new()
		ambience.name = "Ambience"
		ambience.setup(level, avatar, tint.get_meta("lights"))
		add_child(ambience)
	client.blackout_changed.connect(_apply_blackout)
	_apply_blackout(client.blackout) # a presentation built mid-blackout starts dark
	minimap = Minimap.new()
	minimap.setup(level, avatar, fog, null)
	if client_breach >= 0:
		minimap.set_breached([client_breach] as Array[int])
	hud.add_child(minimap)
	CombatFeedback.watch_player(avatar, camera) # the hurt vignette and shake, from the DAMAGE event's damaged signal
	avatar.shot_fired.connect(func(dir: Vector2) -> void:
		CombatFeedback.shake(camera, 1.2)
		CombatFeedback.eject_casing(avatars_node, avatar.global_position + avatar.shoulder_local(), -1.0 if absf(dir.angle()) > PI / 2.0 else 1.0))
	client.presenting = true
	raid_hud.presenting = true
	pause_menu = PauseMenu.new() # Esc menu: the raid goes on under it, there is no restart (the server owns the raid)
	pause_menu.net = self
	add_child(pause_menu)


## Client: the server sent something this game cannot go on from. A playtest session (#821, a checkout that differs
## from the server) says so on the failure screen; any other client quits.
func _refuse(msg: String, shown := PlaytestJoin.UNREADABLE, title := PlaytestJoin.TITLE_VERSIONS) -> void:
	print(msg)
	if _is_playtest():
		if login_error.is_empty(): # the first refusal is the one shown
			login_error = "refused"
			_show_failure(title, shown)
		return
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	_quit(1)


func send_input(packet: Array) -> void:
	var peer := multiplayer.multiplayer_peer
	if peer == null or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	_net_input.rpc_id(1, packet)


func _on_snapshot(s: Variant) -> void:
	if client == null:
		return # before raid_info: nothing to apply it to
	if not client.store_snapshot(s):
		_refuse("NET: malformed snapshot")


## Client: an N11 event. Type- and shape-checked; a malformed one disconnects, like a malformed snapshot.
func _on_event(ev: Variant) -> void:
	if client == null:
		return # before raid_info: nothing to apply it to
	if not client.store_event(ev):
		_refuse("NET: malformed event")


func spawn_puppet(id: int) -> Player:
	var p := _spawn_avatar(id, Player.NetRole.PUPPET)
	if tint != null:
		p.add_child(Flashlight.new()) # its cone follows the entry's flashlight bit (#269); the puppet's battery never ticks
	FogOfWar.register(p) # hidden by this client's fog while out of its avatar's sight
	return p


## Client: a presentation-only mob (or body) node (#266 D2), hidden by this client's fog while out of sight.
func spawn_mob_puppet(kind: int, dead: bool) -> MobPuppet:
	var p := MobPuppet.new()
	p.kind = kind
	p.dead = dead
	FogOfWar.register(p)
	avatars_node.add_child(p)
	return p


func remove_puppet(p: Player) -> void:
	p.queue_free()


# --- RPCs (the only @rpc methods; only _net_input is any_peer) -----------------

## Client -> server: one input packet. Untyped so every malformed payload reaches validation and is counted.
@rpc("any_peer", "call_remote", "unreliable_ordered")
func _net_input(packet: Variant) -> void:
	if not multiplayer.is_server() or server == null:
		return
	var entity := server.entity_of(multiplayer.get_remote_sender_id()) # #363: only a live link is an avatar
	if entity == 0:
		server.ignored += 1
		return
	server.receive(entity, packet)


@rpc("authority", "call_remote", "reliable")
func _net_raid_info(info: Variant) -> void:
	if multiplayer.is_server():
		return
	_on_raid_info(info)


## Server -> client: the player's profile (join, and after every intent or raid result). authority, so a client cannot call it.
@rpc("authority", "call_remote", "reliable")
func _net_profile(data: Variant) -> void:
	if multiplayer.is_server():
		return
	_on_profile(data)


@rpc("authority", "call_remote", "unreliable_ordered")
func _net_snapshot(s: Variant) -> void:
	if multiplayer.is_server():
		return
	_on_snapshot(s)


## Server -> client: one N11 event (NetEvent). authority, so a client cannot call it.
@rpc("authority", "call_remote", "reliable")
func _net_event(ev: Variant) -> void:
	if multiplayer.is_server():
		return
	_on_event(ev)


# --- tick ---------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if instance != null:
		instance.tick() # before anything can save: the link, its gate and its messages
	if voided:
		return
	if server != null:
		if events != null:
			events.tick(delta) # before the step, so a surge's crawlers are recorded on the tick they appear
		if server.step(delta):
			for id: int in server.peers:
				var p: NetServer.Peer = server.peers[id]
				if p.remote and not p.extracted:
					_send(id, &"snapshot", server.snapshot_for(id))
					_send_raid_state(p)
		if instance == null:
			_save_pouches() # before _tick_rules: an extract must not bank an item its giver's file still holds
		else:
			instance.save_deferred() # the same pass, then whatever a shut gate deferred
		_tick_rules(delta)
	elif client != null:
		_autopilot()
		if client.input_override == null:
			client.local.update_local_aim()
		if client.quick_keys:
			client.tick_quick_keys(delta)
		client.tick(delta)
		_report_tick()


## Server (#268 D2): the raid clock and this peer's own extract progress, with a snapshot: every snapshot while its
## avatar stands in an open zone (and once more as it leaves), else once a second to keep the client's clock right.
func _send_raid_state(p: NetServer.Peer) -> void:
	if rules == null or p.run == null or p.run.is_over():
		return
	var z := p.run.current_zone
	var n: int = int(_state_n.get(p.id, 0)) + 1
	_state_n[p.id] = n
	var was: bool = _state_zone.get(p.id, false)
	if z == null and not was and n % STATE_EVERY != 0:
		return
	_state_zone[p.id] = z != null
	_send(p.id, &"raid_state", NetEvent.raid_state(server.tick, rules.time_left, p.run.extract_progress if z != null else 0.0,
		rules.extract_time, z.zone_name if z != null else "", z.kind if z != null else ""))


## Server (#806): save each raider's profile when what a death would leave in its pouch has changed, so a server crash
## cannot bring back a stack that has left the pouch (and may since have been banked by another player). The files that
## lost units are written first: a crash between two writes must lose a stack, not copy it. Every other mid-raid field
## in that file is wiped by Profile.resolve_abandoned_raid. A failed save is tried again next tick. False when one
## failed. #800: an in-raid profile with a refused save is written here (never a plain save), and a run whose result is
## waiting for the gate writes the in-raid record taken before it was applied.
func _save_pouches() -> bool:
	var changed := []
	for p: NetServer.Peer in server.peers.values():
		if p.profile == null:
			continue
		var file := p.profile
		var rows := []
		if p.in_raid:
			rows = _death_pouch_rows(p)
		else:
			var record := instance.loss_record(p.id) if instance != null else []
			if record.is_empty():
				continue
			file = record[0]
			rows = record[1]
		var key := _pouch_key(rows)
		if key != p.saved_pouch or (instance != null and p.in_raid and file.dirty):
			var units := _pouch_units(rows)
			changed.append([units - p.saved_units, p, rows, key, units, file])
	changed.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var ok := true
	for c: Array in changed:
		var p: NetServer.Peer = c[1]
		if (c[5] as Profile).save(c[2]):
			p.saved_pouch = c[3]
			p.saved_units = c[4]
		else:
			ok = false
			push_warning("NET: pouch save failed for %s; retrying" % p.player_id)
			if instance != null:
				break # director mode (P1): nothing after a failed write, or a gainer's file could be written first
	return ok


## Server (#806): the pouch a death right now would keep, as save rows: its stacks and one the hand took from it, put
## back as release would, minus the loaner kit parked there (as _strip_loaner's `pouch_only`).
func _death_pouch_rows(p: NetServer.Peer) -> Array:
	var rows := []
	var uids := [] # the stack behind each row, for the loaner preference
	for s in p.pouch.items():
		rows.append(Profile.write_row(s))
		uids.append(s.uid)
	var hand: StackCursor = p.looting.hold if p.looting != null and is_instance_valid(p.looting) else null
	if hand != null and hand.held != null and hand.origin == p.pouch:
		_release_into_rows(rows, uids, p.pouch, hand)
	var carried := {} # item id -> units
	for row: Dictionary in rows:
		carried[row["id"]] = int(carried.get(row["id"], 0)) + int(row["count"])
	for id: StringName in p.loaned:
		var owed := mini(int(p.loaned[id]), int(carried.get(str(id), 0)) - int(p.pre_raid.get(id, 0)))
		for i in rows.size():
			if owed > 0 and rows[i]["id"] == str(id) and p.loaner.has(uids[i]):
				var n := mini(owed, int(rows[i]["count"]))
				rows[i]["count"] -= n
				owed -= n
	return rows.filter(func(row: Dictionary) -> bool: return row["count"] > 0)


## Put `hand`'s held stack into `rows` as StackCursor.release would into `pouch`: on its origin cell if free, else onto
## same-item stacks with room, else the first fit. With no cell free at all (a swap left none) the rest is not written.
func _release_into_rows(rows: Array, uids: Array, pouch: Inventory, hand: StackCursor) -> void:
	var held := hand.held
	var units := held.count
	var at := {}
	if hand.origin_pos.x >= 0 and pouch.can_place(held, hand.origin_pos, hand.origin_rot):
		at = {"pos": hand.origin_pos, "rotated": hand.origin_rot}
	else:
		for row: Dictionary in rows:
			if units > 0 and held.def.stackable and row["id"] == str(held.def.id) and row.get("scav", false) == held.scav:
				var n := mini(units, held.def.stack_limit() - int(row["count"]))
				row["count"] += n
				units -= n
		at = pouch.find_fit(held)
	if units <= 0 or at.is_empty():
		return
	var back := Profile.write_row(held)
	back["count"] = units
	back["x"] = at.pos.x
	back["y"] = at.pos.y
	back["rot"] = at.rotated
	rows.append(back)
	uids.append(held.uid)


static func _pouch_units(rows: Array) -> int:
	var n := 0
	for row: Dictionary in rows:
		n += int(row["count"])
	return n


## The rows' contents, ignoring where each stack sits (a move inside the pouch needs no save).
static func _pouch_key(rows: Array) -> String:
	var parts: Array[String] = []
	for row: Dictionary in rows:
		var bare := row.duplicate()
		for field in ["x", "y", "rot"]:
			bare.erase(field)
		parts.append(JSON.stringify(bare))
	parts.sort()
	return "\n".join(parts)


## Server (#268): one tick of the shared raid, after the server step: a disconnected or silent peer's run makes no extract
## progress (Q23, #819); once the clock is out, a disconnected avatar still in the raid ends KIA (Q23) before the raid's
## own sweep makes every other unfinished run MIA; then every run that ended is settled, and the raid's end checked.
func _tick_rules(delta: float) -> void:
	if rules == null:
		return
	for p: NetServer.Peer in server.peers.values():
		if p.run != null:
			p.run.progress_frozen = p.disconnected or p.idle_ticks >= NetServer.SILENT_EXTRACT_TICKS
	if rules.time_left <= 0.0:
		for p: NetServer.Peer in server.peers.values():
			if p.disconnected and not p.run.is_over():
				p.run.end_disconnected()
	rules.step(delta)
	while not _ended_runs.is_empty():
		_settle(_ended_runs.pop_front())
	_check_raid_over()


## Server (#268): settle run `r`'s result, once, in order: the peer's raid session closes (_close_session: the hand's
## stack goes back, F2's T3); on an extract the loaner kit is stripped (_strip_loaner), and the run's items and XP are
## what is banked (the bag; Profile.extract_xp of it plus the run's kill XP); resolve_raid applies it to the server
## profile and saves (unless a caller already resolved it);
## the sink receives the RaidStats; the peer, and only it, gets a RESULT event. Then an extracted avatar leaves the
## world, and a disconnected peer's profile closes and the peer goes.
func _settle(r: RaidRun) -> void:
	var p: NetServer.Peer = null
	for q: NetServer.Peer in server.peers.values():
		if q.run == r:
			p = q
			break
	if p == null:
		return # its peer was removed before its run ended (a test calling resolve_raid, then disconnecting)
	var xp := r.kill_xp
	_close_session(p)
	var record := instance.before_result(p) if instance != null else [] # #800: before the strip and the result
	if r.outcome == Raid.Outcome.EXTRACTED:
		_strip_loaner(p)
		var carried: Array[ItemStack] = []
		carried.append_array(p.avatar.inventory.items())
		r.stats.record_items(carried)
		xp += Profile.extract_xp(p.avatar.inventory)
	else:
		_strip_loaner(p, true) # a KIA or MIA keeps the pouch, so the kit must not ride out in it (#268 D2)
	r.xp_earned = xp
	r.stats.xp_gained = xp
	if p.profile != null and p.in_raid:
		var before := p.profile.level()
		var kind: StringName = {Raid.Outcome.EXTRACTED: &"extract", Raid.Outcome.KIA: &"death"}.get(r.outcome, &"mia")
		resolve_raid(p.id, kind, xp)
		r.level_after = p.profile.level()
		r.levels_gained = r.level_after - before
		r.stats.level_after = r.level_after
		r.stats.levels_gained = r.levels_gained
	if result_sink != null:
		result_sink.receive(p.player_id, r.stats)
	if instance == null:
		_send(p.id, &"result", NetEvent.result(server.tick, r.stats))
	if r.outcome == Raid.Outcome.EXTRACTED:
		_leave_world(p)
	if instance != null:
		instance.settle(p, r.stats, record) # #800: RESULT only once the profile is saved
	elif p.disconnected:
		_close_peer(p)


## Server (#268 F2, T3): a run ended, so the peer's raid session ends with it: the hand's stack goes back (its grid, the
## bag or the pouch) before any strip or death rule reads them, the open container and the bag close, and queued raid
## intents are dropped (NetServer.receive_raid_intent refuses any more: the run is over).
func _close_session(p: NetServer.Peer) -> void:
	p.raid_queue.clear()
	var lt := p.looting
	if lt == null or not is_instance_valid(lt):
		return
	lt.release_hold()
	lt._leave_container()
	lt._leave_bag()
	p.own_dirty = true


## Server (#268): the loaner kit units used up in the raid (Player.items_used: a reload's ammo, a med, a throw) are drawn
## off the loan first (Peer.loaned), so an extract never takes back units that were spent, nor looted ones in their place.
func _on_items_used(item_id: StringName, units: int, id: int) -> void:
	var p: NetServer.Peer = server.peers.get(id) if server != null else null
	if p == null or not p.loaned.has(item_id):
		return
	p.loaned[item_id] = maxi(0, int(p.loaned[item_id]) - units)


## Server (#268), the owner's loaner rule, counted per item so splitting or merging stacks cannot dodge it: on an extract,
## the units still on loan (Peer.loaned: item id -> units, drawn down as kit units were used: _on_items_used) are removed
## from what the avatar carries (the bag, the pouch, worn armor; the hand was released into them first), wherever they
## sit, stacks that still carry a kit uid (Peer.loaner) first, then any stack of that item. Never more than the units
## carried beyond what the pouch held before the raid (Peer.pre_raid), so the player's own pouch stacks and looted units of
## the same item bank. `pouch_only` (a KIA or MIA; a recorded deviation, owner sign-off pending) takes only pouch stacks
## that still carry a kit uid, bounded the same way: the kit parked in the pouch does not survive a death.
func _strip_loaner(p: NetServer.Peer, pouch_only := false) -> void:
	if p.loaned.is_empty():
		return
	var invs: Array = [p.pouch] if pouch_only else [p.avatar.inventory, p.pouch]
	var armor := p.avatar.armor if not pouch_only else null
	for id: StringName in p.loaned:
		var carried := 0
		for inv: Inventory in invs:
			if inv != null:
				carried += inv.count_of(id)
		if armor != null:
			for w in armor.pieces():
				if w.def.id == id:
					carried += w.count
		var owed := mini(int(p.loaned[id]), carried - int(p.pre_raid.get(id, 0)))
		for kit_first: bool in ([true] if pouch_only else [true, false]):
			for inv: Inventory in invs:
				if inv == null:
					continue
				for s in inv.items():
					if owed <= 0:
						break
					if s.def.id == id and p.loaner.has(s.uid) == kit_first:
						owed = _take_units(inv, s, owed)
			if armor != null:
				for slot in ArmorSet.SLOTS:
					var w := armor.piece(slot)
					if owed > 0 and w != null and w.def.id == id and p.loaner.has(w.uid) == kit_first:
						armor.take_off(slot)
						owed -= w.count


## Remove up to `n` units of stack `s` from `inv`; returns how many of the `n` are still to remove.
func _take_units(inv: Inventory, s: ItemStack, n: int) -> int:
	if s.count <= n:
		inv.remove(s)
		return n - s.count
	inv.split_stack(s, n) # the units go with the discarded piece
	return 0


## Server (#268): an extracted avatar leaves play as a KIA one does (never stepped, relevant to nobody, so each viewer
## that knew it gets a normal GONE at its next snapshot; not damageable, no collision) and leaves the tree (a mob drops
## a target that left), with no body. Its peer stays connected until the process ends.
func _leave_world(p: NetServer.Peer) -> void:
	p.extracted = true
	p.kia = true
	var av := p.avatar
	av.remove_from_group(&"damageable")
	av.collision_layer = 0
	av.collision_mask = 0
	if av.is_inside_tree():
		av.get_parent().remove_child(av)
	_out_of_world.append(av)


## Server (#268): once every run has ended (or the clock ran out with no run) and every result is settled, emit
## raid_finished, once. A real server (standalone) then ends once nobody is choosing what to keep (_count_end); the
## in-process harness (standalone false) does not.
func _check_raid_over() -> void:
	if raid_over or rules == null:
		return
	if instance != null: # #800 (L12): an open instance
		instance.check_end()
		return
	if not (rules.is_finished() or (rules.time_left <= 0.0 and rules.runs.is_empty())):
		return
	raid_over = true
	print("NET: raid finished (%d runs)" % rules.runs.size())
	raid_finished.emit()
	if standalone or test_ends:
		_end_left = reconcile_max_sec
		_end_grace = RESULT_GRACE_SEC


## Server (#810): a finished raid ends RESULT_GRACE_SEC after the last connected player with a full stash has chosen what
## to keep (at once when nobody has to), and at the latest reconcile_max_sec after it finished. What is still unchosen
## then is left behind when that profile is next opened (Profile.resolve_abandoned_raid).
func _count_end(delta: float) -> void:
	if _end_left < 0.0 or voided:
		return
	_end_left -= delta
	_end_grace = RESULT_GRACE_SEC if _anyone_choosing() else _end_grace - delta
	if _end_left <= 0.0 or _end_grace <= 0.0:
		_end_left = -1.0
		_end_process()


func _anyone_choosing() -> bool:
	return server.peers.values().any(func(p: NetServer.Peer) -> bool:
		return not p.disconnected and p.profile != null and p.profile.overflow_pending)


func _end_process() -> void:
	if voided:
		return
	var restart := instance == null and OS.is_debug_build() and bool(config.get("restart_when_done", false))
	if server.links.is_empty() and not _had_run.is_empty():
		restart = false # everyone who played has gone: nobody is waiting for another raid, so the machine stops
	_disconnect_and_quit(RESTART_EXIT if restart else 0)


func _disconnect_and_quit(code: int) -> void:
	for id: int in multiplayer.get_peers():
		_mp().disconnect_peer(id)
	get_tree().create_timer(REJECT_GRACE_SEC, true, false, true).timeout.connect(_quit.bind(code))


## Client, debug builds only (#269): play this client with the autopilot (hunt, then the route file at `route_path`, or
## either alone). It writes only the input frame (NetAutopilot). False when the route file cannot be read.
func start_autopilot(route_path: String, hunt: bool) -> bool:
	if not OS.is_debug_build() or client == null:
		return false
	var route := {}
	if not route_path.is_empty():
		route = NetAutopilot.load_route(route_path)
		if route.is_empty():
			print("NET: autopilot route %s is missing or not a route" % route_path)
			return false
	pilot = NetAutopilot.new()
	pilot.setup(self, hunt, route)
	client.input_override = NetInput.new()
	return true


func _autopilot() -> void:
	if pilot != null:
		pilot.tick()
		return
	if not OS.is_debug_build() or int(config.get("autopilot_ticks", 0)) <= 0:
		return
	match autopilot_phase:
		"wait":
			_peer_seen_ticks = _peer_seen_ticks + 1 if client.puppets.size() >= 1 else 0
			if _peer_seen_ticks >= AUTOPILOT_WAIT_TICKS:
				autopilot_phase = "run"
				client.input_override.move_x = 1.0
				_autopilot_left -= 1 # this tick is the first of the run
		"run":
			if _autopilot_left <= 0:
				autopilot_phase = "done"
				client.input_override.move_x = 0.0
			else:
				_autopilot_left -= 1


var _reported_tick := -1


## Debug hook: one line per snapshot reconciled: its tick, the autopilot phase, this peer's own reconciled position
## and every puppet's drawn position.
func _report_tick() -> void:
	if report == null or client.reconciled_tick == _reported_tick:
		return
	_reported_tick = client.reconciled_tick
	var line := "tick=%d id=%d phase=%s self=%.3f,%.3f" % [_reported_tick, my_id, autopilot_phase,
		client.local.global_position.x, client.local.global_position.y]
	for id: int in client.puppets:
		var p: Player = client.puppets[id]
		line += " peer%d=%.3f,%.3f" % [id, p.global_position.x, p.global_position.y]
	report.store_line(line)
	report.flush()


# --- shared -------------------------------------------------------------------

func _build_level(seed_value: int, avoid := PackedStringArray()) -> void:
	level = Level.new()
	level.name = "Level"
	level.layout_seed = seed_value
	level.avoid_rooms = avoid
	level.smuggler = true
	add_child(level)
	avatars_node = Node2D.new()
	avatars_node.name = "Avatars"
	add_child(avatars_node)


func _spawn_avatar(id: int, role: Player.NetRole, profile: Profile = null) -> Player:
	var p := PLAYER_SCENE.instantiate() as Player
	p.name = "P%d_%d" % [id, role]
	p.net_role = role
	if role == Player.NetRole.SERVER:
		NetServer.arm_avatar(p, profile) # #267: the server profile's loadout (the N15 kit when empty), before _ready
		p.battery.fitted = level.dark # #326: the drain runs where a client adds a Flashlight (dark raids); no node here to fit it
		p.battery.debug_free = false # and the debug free spare never reaches a server avatar
	else: # PREDICTED and PUPPET start with the kit's gun; a PREDICTED avatar's follow its OWN mirror's bag (#267)
		p.equip([GunRegistry.get_def(NetServer.KIT_GUN)])
	avatars_node.add_child(p)
	p.set_level(level)
	p.global_position = level.player_spawn
	return p


func _quit(code: int) -> void:
	requested_exit = code
	if report != null:
		report.flush()
	if standalone:
		get_tree().quit(code)


func _exit_tree() -> void:
	if instance != null:
		instance.close()
	# #772: a client that never got through stops the server it started, and only that one. Once connected, the server
	# exits on its own when nobody is left (--net-exit-when-empty), so another window in it keeps playing.
	if config.get("dev_server", false) and not connected and DevServer.pid != _dev_pid_before:
		DevServer.stop()
	if report != null:
		report.close()
		report = null
	for av in _out_of_world:
		if is_instance_valid(av):
			av.free()
	_out_of_world.clear()
