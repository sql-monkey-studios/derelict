class_name DevServer
extends RefCounted
## The headless server a debug build's dev join starts when none answers (#772, design.md "Networking" N8). It exits on
## its own once nobody is connected to it (--net-exit-when-empty), so it does not outlive a client that crashes, and a
## second window that joined it keeps playing. Only a server this game started is ever stopped from here.

const HOST := "127.0.0.1"
const PROBE_SEC := 0.5
## The probe before starting a server waits longer: a busy server must not get a second one started beside it.
const FIRST_PROBE_SEC := 2.0
## How long a started server waits for its first peer before it exits.
const EMPTY_EXIT_SEC := 60
const LOG_PATH := "user://dev_server.log"
## How long a started server may take to answer before the client stops waiting and connects (its own 10 s follow).
const BOOT_SEC := 30.0

## Test seam for process creation: called with (executable, arguments), returns the pid (-1 = failed). Invalid (the
## default) = OS.create_process.
static var spawner := Callable()
## The pid of the server this game started, -1 when none.
static var pid := -1


## Returns once a server answers on `port`, having started one if none did. It gives up after BOOT_SEC, or when the
## started process exits; the client's connect timeout then reports the failure. Nothing is started if `owner`, the node
## that asked, was freed or left the tree during the probe.
static func ensure(tree: SceneTree, port: int, owner: Node) -> void:
	if await answers(tree, port, FIRST_PROBE_SEC):
		print("DevServer: joining the server already running on port %d" % port) # it may be running older code
		return
	if not is_instance_valid(owner) or not owner.is_inside_tree():
		return
	stop() # one of ours that no longer answers
	var exe := OS.get_executable_path()
	var args := command(port)
	var started: int = spawner.call(exe, args) if spawner.is_valid() else OS.create_process(exe, args)
	pid = started
	var until := Time.get_ticks_msec() + int(BOOT_SEC * 1000.0)
	while started > 0 and OS.is_process_running(started) and Time.get_ticks_msec() < until:
		if await answers(tree, port) or pid != started: # answered, or stopped meanwhile (the client left)
			return
	push_warning("DevServer: the local server did not answer on port %d; see %s" % [port, LOG_PATH])


## The arguments that run a server from this same executable.
static func command(port: int) -> PackedStringArray:
	var args := PackedStringArray(["--headless"])
	if OS.has_feature("editor"): # running from the project: an exported binary carries its own
		args.append_array(["--path", ProjectSettings.globalize_path("res://")])
	args.append_array(["--log-file", ProjectSettings.globalize_path(LOG_PATH), "--",
		"--server", "--bind", HOST, "--port", str(port), "--allow-dev-login", "--net-exit-when-empty", str(EMPTY_EXIT_SEC)])
	return args


## True when an ENet server answers on `host`:`port` (default 127.0.0.1) within `wait` seconds. Not a UDP bind test: Windows lets that bind
## succeed while a server is bound to `*`. The probe connects with data 0, which a Godot server resets without making a
## peer of it.
static func answers(tree: SceneTree, port: int, wait := PROBE_SEC, host := HOST) -> bool:
	var probe := ENetConnection.new()
	if probe.create_host(1) != OK:
		return false
	var found := false
	if probe.connect_to_host(host, port) != null:
		var until := Time.get_ticks_msec() + int(wait * 1000.0)
		while not found:
			# Read before looking at the clock: one long frame must not hide a reply already waiting.
			found = probe.service(0)[0] == ENetConnection.EVENT_CONNECT
			if found or Time.get_ticks_msec() >= until:
				break
			await tree.process_frame
	if found:
		probe.flush() # the server's side of the handshake completes, so it drops the probe now
	probe.destroy()
	return found


## Kill the server this game started, if it is still running.
static func stop() -> void:
	if pid > 0 and OS.is_process_running(pid):
		OS.kill(pid)
	pid = -1
