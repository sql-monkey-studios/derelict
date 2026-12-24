extends Node
## macOS with an AMD GPU (#819): ANGLE's Metal backend stalls for seconds waiting on the GPU mid-draw, and
## ANGLE_FEATURE_OVERRIDES_ENABLED removes the wait only if set before ANGLE starts, which is before any script runs.
## So the game sets it and relaunches its own binary once. Listed first in [autoload] to act before anything else.

const MARKER := "--mac-gpu-fix" ## user arg of the relaunched process; on its own it rules out a relaunch loop
const ENV := "ANGLE_FEATURE_OVERRIDES_ENABLED" ## colon-separated feature list
const FEATURE := "useShadowBuffersWhenAppropriate"

## True in the process that has started its replacement and is about to quit: Boot starts nothing in it.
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
	OS.set_environment(ENV, env_with_fix(env))
	if OS.create_process(OS.get_executable_path(), relaunch_args(OS.get_cmdline_args(), args)) > 0:
		relaunching = true
		get_tree().quit()
	else:
		push_warning("Mac AMD fix: could not relaunch; running without it (#819)")


## True only for a windowed game on an AMD Mac, on ANGLE, that does not have the feature yet. `custom_loop` is a
## `godot -s` run, whose script path cannot be recovered for a relaunch.
static func should_relaunch(os_name: String, driver: String, vendor: String, adapter: String, display: String,
		custom_loop: bool, debugger: bool, user_args: PackedStringArray, env_value: String) -> bool:
	return os_name == "macOS" and driver == "opengl3_angle" and ("AMD" in vendor or "AMD" in adapter) \
			and display != "headless" and not custom_loop and not debugger \
			and not user_args.has(MARKER) and not env_value.split(":").has(FEATURE)


static func env_with_fix(env_value: String) -> String:
	return FEATURE if env_value.is_empty() else env_value + ":" + FEATURE


## Scripts see the game's own flags and a scene path, but not engine flags (--path, --resolution): those are lost.
static func relaunch_args(cmdline_args: PackedStringArray, user_args: PackedStringArray) -> PackedStringArray:
	var args := cmdline_args.duplicate()
	args.append("++")
	args.append_array(user_args)
	args.append(MARKER)
	return args
