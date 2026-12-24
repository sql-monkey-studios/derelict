class_name LocalProcessLauncher
extends InstanceLauncher
## Runs raid instances as child processes on this host (#799, plan 81 L1). It only ever checks or kills pids it created.
## The director-link flags and the log file are added with the instance link (plan 81 C2).

var executable := OS.get_executable_path()
var bind := "127.0.0.1"
var _children := {} # pid -> true
var _exit_codes := {} # pid -> code, once seen to have ended: the OS is not asked about it again


## The command line of one instance. Never holds a secret.
func args_for(spec: Dictionary) -> PackedStringArray:
	var args := PackedStringArray(["--headless"])
	if OS.has_feature("editor"):
		args.append_array(["--path", ProjectSettings.globalize_path("res://")])
	args.append_array(["--server", "--port", str(spec["port"]), "--bind", bind])
	return args


func launch(spec: Dictionary) -> int:
	var pid := _spawn(args_for(spec))
	if pid > 0:
		_children[pid] = true
		_exit_codes.erase(pid) # the OS may hand out an ended child's pid again
	return pid


## The OS call that creates the process, overridden by tests.
func _spawn(args: PackedStringArray) -> int:
	return OS.create_process(executable, args)


func is_running(pid: int) -> bool:
	if not _children.has(pid) or _exit_codes.has(pid):
		return false
	if OS.is_process_running(pid):
		return true
	_exit_codes[pid] = OS.get_process_exit_code(pid)
	return false


## Meaningful once is_running(pid) is false. -1 for a child this launcher killed.
func exit_code(pid: int) -> int:
	return _exit_codes.get(pid, -1)


func kill(pid: int) -> void:
	if is_running(pid):
		OS.kill(pid)
		_exit_codes[pid] = -1
