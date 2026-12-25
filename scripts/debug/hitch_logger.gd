class_name HitchLogger
extends Node
## Frame watchdog for debug builds (#121), on even with the debug gate off so normal playtests from the editor binary
## still record freezes. Autoloaded as HitchWatch. Any frame longer than THRESHOLD_MS is appended to user://hitches.log
## (SCRIPT_LOG for `godot -s` runs):
##   <timestamp> frame=<ms>ms scene=<name> run=<pid>:<mode> phases=[process=.. render=.. os=.. physics=..]
##   win=[focus=1 draw=1 mode=windowed screen=0 hz=60 vsync=1 drawn=1 change=<kind>@<ms>ms] class=<class>
##   mon=[nodes=.. objects=.. draw_calls=.. vmem=..MB] events=[...]
## (all on one line). win is the window state at the stall (change = the last focus/can_draw flip and its age; drawn =
## frames drawn since the previous frame); class is classify(): render, process, physics, os, no-draw or unknown.
## The first hitch of each log path per process is preceded by one session line (driver, method, adapter, screens).
## phases (#175) splits the frame's wall time by where the main thread was, from SceneTree and RenderingServer signals:
##   process = scripts' _process, timers, tweens, deferred calls and frees (SceneTree.process_frame to
##             frame_pre_draw);
##   render  = drawing every viewport, the GPU driver and the buffer swap / vsync wait (frame_pre_draw to
##             frame_post_draw);
##   os      = after drawing until the next frame: OS window and input events (and _input handlers), joypad polling,
##             the audio server update, the debugger and frame pacing (frame_post_draw to the next physics or process
##             step), plus the first physics step's area/body callbacks, flushed before physics_frame;
##   physics = _physics_process and the physics step (SceneTree.physics_frame to process_frame), plus multiplayer
##             polling (RPC handlers), which runs just before process_frame.
## So a long os or physics phase can still be our code: check the events and the input or network in play.
## Headless runs draw nothing (no draw signals), so render and os stay 0 and their share lands in process.
## Code resumed from an await that connected before this autoload (only a `godot -s` script's _initialize) counts
## toward the phase before it. Assumes the default single-threaded render model (with a separate render thread,
## frame_post_draw arrives deferred and os would swallow physics time).
## GL Compatibility does not count pipeline (shader) compiles in Performance, so a first-use shader compile shows up
## as a long render phase.
## run tells the game apart from headless servers and `godot -s` scripts (which default to SCRIPT_LOG).
## The events are the last HitchLog notes.

const THRESHOLD_MS := 100.0
const MacGpuFixScript := preload("res://scripts/mac_gpu_fix.gd")
enum Phase { PROCESS, RENDER, OS, PHYSICS }
const PHASE_NAMES: Array[String] = ["process", "render", "os", "physics"]
## Where `godot -s` runs (tests, perf harnesses) log by default (#175): they share user:// with the game, and their
## multi-second headless frames (a level built in one frame on a busy machine) read like game freezes in hitches.log.
const SCRIPT_LOG := "user://hitches_scripts.log"

var log_path := "user://hitches.log"
var _last_usec := 0
var _phase := Phase.OS
var _phase_usec := 0
var _spent := PackedInt64Array([0, 0, 0, 0]) # usec per Phase in the frame so far
var _run := ""
var _last_frame := {}
var _last_drawn := 0
var _was_draw := 1
var _was_focus := 1
var _change := ""
var _change_usec := 0
## Log paths that already got their session line in this process (deleting a log mid-process does not write another).
static var _session_done := {}
var _to_render := _enter.bind(Phase.RENDER)
var _to_os := _enter.bind(Phase.OS)


func _ready() -> void:
	if not OS.is_debug_build() or MacGpuFixScript.relaunching: # an exiting process's slow start is no hitch (#819)
		set_process(false)
		return
	process_mode = Node.PROCESS_MODE_ALWAYS # paused result screens still count
	_run = run_label()
	if log_path == "user://hitches.log" and _run.contains(":script "):
		log_path = SCRIPT_LOG
	var tree := get_tree()
	tree.physics_frame.connect(_enter.bind(Phase.PHYSICS))
	tree.process_frame.connect(_on_process_frame)
	RenderingServer.frame_pre_draw.connect(_to_render)
	RenderingServer.frame_post_draw.connect(_to_os)
	_last_usec = Time.get_ticks_usec()
	_phase_usec = _last_usec


func _exit_tree() -> void:
	if RenderingServer.frame_pre_draw.is_connected(_to_render):
		RenderingServer.frame_pre_draw.disconnect(_to_render)
		RenderingServer.frame_post_draw.disconnect(_to_os)


## A frame runs process, render, os, then the next step's physics; process_frame closes one frame and opens the next.
func _on_process_frame() -> void:
	frame_at(Time.get_ticks_usec())


## Closes the frame at `now` (usec); tests pass a fake time. Fills last_frame() before the phase reset.
func frame_at(now: int) -> void:
	_close_phase(now)
	var ms := (now - _last_usec) / 1000.0 # wall time between frames, not the clamped delta
	_last_usec = now
	var phases := phase_ms()
	var win := _sample_window(now)
	if ms > THRESHOLD_MS:
		win.merge(window_state(), true) # the slower getters only for a hitch
		win["change"] = win_change(now)
	_last_frame = {"ms": ms, "phases": phases, "win": win, "class": classify(phases, win)}
	if ms > THRESHOLD_MS:
		record_frame(ms, phases, win)
	_spent.fill(0)
	_phase = Phase.PROCESS


## The frame just closed: {ms, phases, win, class}. Set for every frame before the phase counters reset, so a
## process_frame listener connected after this autoload reads the phases here (phase_ms() is already reset by then).
func last_frame() -> Dictionary:
	return _last_frame


## Cheap per-frame window sampling: focus and can_draw flips (remembered with their time) and frames drawn.
func _sample_window(now: int) -> Dictionary:
	var draw := 1 if DisplayServer.window_can_draw() else 0
	var focus := 1 if DisplayServer.window_is_focused() else 0
	if draw != _was_draw:
		_change = "shown" if draw == 1 else "hidden"
		_change_usec = now
	elif focus != _was_focus:
		_change = "focused" if focus == 1 else "unfocused"
		_change_usec = now
	_was_draw = draw
	_was_focus = focus
	var drawn := Engine.get_frames_drawn()
	var d := {"focus": focus, "draw": draw, "drawn": drawn - _last_drawn}
	_last_drawn = drawn
	return d


func win_change(now: int) -> String:
	return "none" if _change == "" else "%s@%dms" % [_change, (now - _change_usec) / 1000]


func _enter(phase: Phase) -> void:
	_close_phase(Time.get_ticks_usec())
	_phase = phase


func _close_phase(now: int) -> void:
	_spent[_phase] += now - _phase_usec
	_phase_usec = now


## Milliseconds spent in each phase of the frame being closed, by name.
func phase_ms() -> Dictionary:
	var d := {}
	for i in PHASE_NAMES.size():
		d[PHASE_NAMES[i]] = _spent[i] / 1000.0
	return d


## Logs the frame when it is over the threshold; returns whether it did. Tests call this with a fake time.
## phases maps a phase name to its ms (phase_ms()); empty when unknown.
## win is the window state (keys as in window_state(), plus drawn and change); sampled now when empty.
func record_frame(ms: float, phases := {}, win := {}) -> bool:
	if ms <= THRESHOLD_MS:
		return false
	if win.is_empty():
		win = window_state()
	var tree := get_tree()
	var scene: Node = tree.current_scene if tree != null else null
	var parts: Array[String] = []
	for p in PHASE_NAMES:
		if phases.has(p):
			parts.append("%s=%.1f" % [p, phases[p]])
	var line := "%s frame=%.1fms scene=%s run=%s phases=[%s] win=[%s] class=%s mon=[%s] events=[%s]" % [
		Time.get_datetime_string_from_system(), ms, scene.name if scene != null else "none",
		_run if _run != "" else run_label(), ", ".join(parts), format_win(win), classify(phases, win), monitors(),
		", ".join(HitchLog.recent())]
	var f := FileAccess.open(log_path, FileAccess.READ_WRITE if FileAccess.file_exists(log_path) else FileAccess.WRITE)
	if f == null:
		return false
	f.seek_end()
	if not _session_done.has(log_path):
		_session_done[log_path] = true
		f.store_line("%s %s run=%s" % [Time.get_datetime_string_from_system(), session_line(), _run if _run != "" else run_label()])
	f.store_line(line)
	f.close()
	return true


## "<pid>:game", "<pid>:headless", or "<pid>:script <path>" for a `godot -s` run (tests, perf harnesses).
static func run_label() -> String:
	var args := OS.get_cmdline_args()
	for i in args.size():
		if (args[i] == "-s" or args[i] == "--script") and i + 1 < args.size():
			return "%d:script %s" % [OS.get_process_id(), args[i + 1]]
	return "%d:%s" % [OS.get_process_id(), "headless" if DisplayServer.get_name() == "headless" else "game"]


## Engine counters worth seeing next to a slow frame: scene size, object churn, draw calls and video memory.
static func monitors() -> String:
	return "nodes=%d objects=%d draw_calls=%d vmem=%.0fMB" % [
		Performance.get_monitor(Performance.OBJECT_NODE_COUNT), Performance.get_monitor(Performance.OBJECT_COUNT),
		Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0]


## One line naming the renderer: driver, method, adapter, vendor, type, API version and screen count.
static func session_line() -> String:
	return "session driver=%s method=%s adapter=%s vendor=%s type=%d api=%s screens=%d" % [
		RenderingServer.get_current_rendering_driver_name(), RenderingServer.get_current_rendering_method(),
		RenderingServer.get_video_adapter_name(), RenderingServer.get_video_adapter_vendor(),
		RenderingServer.get_video_adapter_type(), RenderingServer.get_video_adapter_api_version(),
		DisplayServer.get_screen_count()]


const MODE_NAMES: Array[String] = ["windowed", "minimized", "maximized", "fullscreen", "exclusive-fullscreen"]


## The main window's state now: focus, draw (can_draw), mode, screen, hz (screen refresh rate) and vsync mode.
static func window_state() -> Dictionary:
	var mode := DisplayServer.window_get_mode()
	var screen := DisplayServer.window_get_current_screen()
	return {
		"focus": 1 if DisplayServer.window_is_focused() else 0,
		"draw": 1 if DisplayServer.window_can_draw() else 0,
		"mode": MODE_NAMES[mode] if mode >= 0 and mode < MODE_NAMES.size() else str(mode),
		"screen": screen,
		"hz": roundi(DisplayServer.screen_get_refresh_rate(screen)),
		"vsync": DisplayServer.window_get_vsync_mode(),
	}


## "focus=1 draw=1 mode=windowed ..." in a fixed key order, skipping keys the state lacks.
static func format_win(win: Dictionary) -> String:
	var parts: Array[String] = []
	for k in ["focus", "draw", "mode", "screen", "hz", "vsync", "drawn", "change"]:
		if win.has(k):
			parts.append("%s=%s" % [k, win[k]])
	return " ".join(parts)


## What a stall was: no-draw (the window could not draw: draw=0, or no frame drawn while the main thread waited on the OS, and
## no render phase; never on a headless display), else the dominant phase (render, process, physics, os), or unknown without phases.
static func classify(phases: Dictionary, win: Dictionary) -> String:
	if phases.is_empty():
		return "unknown"
	var top := ""
	var best := 0.0
	for p in PHASE_NAMES:
		if float(phases.get(p, 0.0)) > best:
			best = float(phases[p])
			top = p
	if DisplayServer.get_name() != "headless" and float(phases.get("render", 0.0)) <= 0.0:
		# draw=0 is the window being unable to draw. drawn=0 alone only counts when the main thread was waiting on the
		# OS (or no phase explains the frame): a process or physics stall with no draw is a real code stall.
		if int(win.get("draw", 1)) == 0 or (int(win.get("drawn", 1)) == 0 and (top == "os" or top == "")):
			return "no-draw"
	return top if top != "" else "unknown"
