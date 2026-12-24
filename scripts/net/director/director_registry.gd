class_name DirectorRegistry
extends RefCounted
## The raid director's files (#799, plan 81 L6/L7): instances.json, link_secret and the instance logs' ids. It fails
## closed: a registry that cannot be read, or is missing while the secret exists, is "broken", never "fresh".

const FRESH := "fresh"
const READABLE := "ok"
const BROKEN := "broken"

var dir: String


func _init(p_dir: String = "user://director") -> void:
	# A real path: through user://, listing a directory under a symlinked home silently lists another one, which
	# would let an instance id be reused.
	dir = ProjectSettings.globalize_path(p_dir)
	DirAccess.make_dir_recursive_absolute(dir.path_join("logs"))


func path() -> String:
	return dir.path_join("instances.json")


func secret_path() -> String:
	return dir.path_join("link_secret")


## {state: FRESH|READABLE|BROKEN, next_id: int, instances: Array of {id, port, pool, launched, pid}}. next_id is never below
## one past the highest logs/instance_<n>.log.
func read() -> Dictionary:
	var main := path()
	var file := main if FileAccess.file_exists(main) else main + ".tmp"
	var result := {"state": BROKEN, "next_id": 1, "instances": []}
	if FileAccess.file_exists(file):
		var json := JSON.new()
		if json.parse(FileAccess.get_file_as_string(file)) == Error.OK and _valid(json.data):
			result["state"] = READABLE
			result["next_id"] = int(json.data["next_id"])
			for e: Dictionary in json.data["instances"]:
				result["instances"].append({"id": int(e["id"]), "port": int(e["port"]), "pool": str(e["pool"]),
						"launched": float(e.get("launched", 0.0)), "pid": int(e.get("pid", -1))})
	elif not FileAccess.file_exists(secret_path()):
		result["state"] = FRESH
	result["next_id"] = maxi(result["next_id"], _highest_log_id() + 1)
	return result


func _valid(data: Variant) -> bool:
	if not (data is Dictionary and data.get("next_id") is float and data.get("instances") is Array):
		return false
	for e: Variant in data["instances"]:
		if not (e is Dictionary and e.has_all(["id", "port", "pool"])):
			return false
	return true


## Write to a .tmp file, flush, then rename over the registry.
func write(next_id: int, instances: Array) -> bool:
	var tmp := path() + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify({"next_id": next_id, "instances": instances}))
	f.flush()
	f.close()
	return DirAccess.rename_absolute(tmp, path()) == Error.OK


## The link secret, created once (32 random bytes, hex) and read back on every later start; a file that does not hold
## one is replaced. "" when it cannot be written. Never log it.
func ensure_secret() -> String:
	var secret := _read_secret()
	if secret != "":
		return secret
	var tmp := secret_path() + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return ""
	# Before the secret is in it. Windows has no unix permissions: the error is ignored.
	FileAccess.set_unix_permissions(tmp, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
	f.store_string(Crypto.new().generate_random_bytes(32).hex_encode())
	f.flush()
	f.close()
	if DirAccess.rename_absolute(tmp, secret_path()) != Error.OK:
		return ""
	return _read_secret()


## The stored secret, or "" when there is none that reads as 64 hex characters.
func _read_secret() -> String:
	if not FileAccess.file_exists(secret_path()):
		return ""
	var text := FileAccess.get_file_as_string(secret_path()).strip_edges()
	return text if text.length() == 64 and text.is_valid_hex_number() else ""


func _highest_log_id() -> int:
	var highest := 0
	for file in DirAccess.get_files_at(dir.path_join("logs")):
		if file.begins_with("instance_") and file.ends_with(".log"):
			highest = maxi(highest, file.trim_prefix("instance_").trim_suffix(".log").to_int())
	return highest
