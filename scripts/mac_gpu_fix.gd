extends Node
## macOS with an AMD GPU (#819): ANGLE's Metal backend stalls for seconds waiting on the GPU mid-draw, and
## ANGLE_FEATURE_OVERRIDES_ENABLED removes the wait only if set before ANGLE starts, which is before any script runs.
## So the game sets it and relaunches its own binary once. Listed first in [autoload] to act before anything else.
## The process the caller started exits at once; `-- --no-mac-gpu-fix` (exported: `++ --no-mac-gpu-fix`) keeps it.

const MARKER := "--mac-gpu-fix" ## user arg of the relaunched process; on its own it rules out a relaunch loop
const OPT_OUT := "--no-mac-gpu-fix" ## user arg: never relaunch
const LOG_PATH := "user://logs/godot.log" ## the engine's default log, which the child takes over
const ENV := "ANGLE_FEATURE_OVERRIDES_ENABLED" ## colon-separated feature list
const FEATURE := "useShadowBuffersWhenAppropriate"
## Engine flags a relaunch cannot carry and whose loss would break the run.
const UNCARRIED: Array[String] = ["--log-file", "--write-movie", "--main-pack", "--quit", "--quit-after"]

## True in the process that has started its replacement and is about to quit: it starts nothing (Boot, NetRaid), logs
## no hitch and leaves the window alone.
static var relaunching := false


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var env := OS.get_environment(ENV)
	if args.has(MARKER):
		DisplayServer.window_move_to_foreground()
		if env.split(":").has(FEATURE):
			print("Mac AMD fix on: ANGLE shadow buffers (#819)")
		return
	if not should_relaunch(OS.get_name(), RenderingServer.get_current_rendering_driver_name(),
			RenderingServer.get_video_adapter_vendor(), RenderingServer.get_video_adapter_name(),
			DisplayServer.get_name(), get_tree().get_script() != null, EngineDebugger.is_active(), args, env):
		return
	# Scripts never see engine flags, so ask ps for them.
	var command_line := []
	OS.execute("/bin/ps", ["-ww", "-o", "args=", "-p", str(OS.get_process_id())], command_line)
	if has_uncarried_flag("".join(command_line)):
		print("Mac AMD fix off: an engine flag of this run cannot be carried to a relaunch (#819)")
		return
	OS.set_environment(ENV, env_with_fix(env))
	var log_file := ProjectSettings.globalize_path(LOG_PATH)
	if OS.create_process(OS.get_executable_path(), relaunch_args(OS.get_cmdline_args(), args, log_file)) > 0:
		relaunching = true
		block_profile_writes()
		get_tree().quit()
	else:
		push_warning("Mac AMD fix: could not relaunch; running without it (#819)")


## The exiting process may still run a scene named on the command line: it gets a blank profile that never writes, so it
## cannot race its replacement over the real one.
static func block_profile_writes() -> void:
	Profile.current = Profile.new()
	Profile.current.read_only = true


## True only for a windowed game on an AMD Mac, on ANGLE, that does not have the feature yet. `custom_loop` is a
## `godot -s` run, whose script path cannot be recovered for a relaunch.
static func should_relaunch(os_name: String, driver: String, vendor: String, adapter: String, display: String,
		custom_loop: bool, debugger: bool, user_args: PackedStringArray, env_value: String) -> bool:
	return os_name == "macOS" and driver == "opengl3_angle" and ("AMD" in vendor or "AMD" in adapter) \
			and display != "headless" and not custom_loop and not debugger \
			and not user_args.has(MARKER) and not user_args.has(OPT_OUT) and not env_value.split(":").has(FEATURE)


static func env_with_fix(env_value: String) -> String:
	return FEATURE if env_value.is_empty() else env_value + ":" + FEATURE


## Looks only at what precedes `--` / `++`: the rest is the game's own.
static func has_uncarried_flag(command_line: String) -> bool:
	for word in command_line.strip_edges().split(" "):
		if word == "--" or word == "++":
			return false
		if UNCARRIED.has(word):
			return true
	return false


## Scripts see the game's own flags and a scene path, but not engine flags (--path, --resolution): those are lost.
## The child is given `log_file` because the engine rotates its logs at each start unless told --log-file, and two
## starts per launch would keep half the history and could overwrite the last session's log with this one's.
static func relaunch_args(cmdline_args: PackedStringArray, user_args: PackedStringArray,
		log_file: String) -> PackedStringArray:
	var args := cmdline_args.duplicate()
	if not log_file.is_empty():
		args.append_array(PackedStringArray(["--log-file", log_file]))
	args.append("++")
	args.append_array(user_args)
	args.append(MARKER)
	return args
