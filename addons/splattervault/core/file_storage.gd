class_name SplatterVaultFileStorage
extends "storage.gd"
## The default storage: one file per value under [member directory] ([code]user://splattervault[/code]), each
## written with [method FileAccess.open_encrypted_with_pass].[br][br]
## [b]This is obfuscation, not a hardware keystore.[/b] Godot has no keychain API: the password is derived from
## [method OS.get_unique_id] and a random per-install salt kept in plain text next to the files, so anything that
## can read this game's [code]user://[/code] folder on this device can also decrypt them. It keeps secrets out of
## plain-text saves, backups copied to another device (the files then stop decrypting) and casual reading. A keystore
## (Android Keystore, iOS Keychain) needs a native plugin: pass one as the [code]storage[/code] option.[br][br]
## A file that exists but does not decrypt (another device, a reinstalled OS, a damaged file) reads as unreadable,
## never as "nothing stored", so the SDK will not make a new guest over the old one by mistake.

const Util = preload("util.gd")
const SALT_FILE := "install.salt"

## Where the files live.
var directory: String = "user://splattervault"

var _password: String = ""


func _init(p_directory: String = "user://splattervault") -> void:
	directory = p_directory


func read(key: String) -> Array:
	var path := _path_for(key)
	var temps := _temps_for(path)
	if temps.is_empty():
		if not FileAccess.file_exists(path):
			return [true, ""]
		if not _ensure_password():
			return [false, ""]
		var only := _read_file(path, key)
		return [only[0], only[1]]
	# Writes cut short leave temporary files (on Windows Godot's rename deletes the old file, then moves): the newest
	# value that decrypts wins and is finished now; temp files that do not decrypt were never finished and are dropped.
	if not _ensure_password():
		return [false, ""]
	var best: Array = []
	var best_path := ""
	if FileAccess.file_exists(path):
		var current := _read_file(path, key)
		if current[0]:
			best = current
			best_path = path
	for temp in temps:
		var candidate := _read_file(temp, key)
		if not candidate[0]:
			DirAccess.remove_absolute(temp)
			continue
		if best.is_empty() or float(candidate[2]) > float(best[2]):
			best = candidate
			best_path = temp
	if best.is_empty():
		# Nothing that decrypts: unreadable when a value file exists, else nothing was ever finished.
		return [false, ""] if FileAccess.file_exists(path) else [true, ""]
	if best_path != path and DirAccess.rename_absolute(best_path, path) != OK:
		return [false, ""]
	for temp in temps:
		if temp != best_path and FileAccess.file_exists(temp):
			DirAccess.remove_absolute(temp)
	return [true, best[1]]


## [ok, value, written_at] of one encrypted file; ok false when it does not decrypt, is damaged or belongs to another
## key. written_at is 0 for files written before it was recorded.
func _read_file(path: String, key: String) -> Array:
	var f := FileAccess.open_encrypted_with_pass(path, FileAccess.READ, _password)
	if f == null:
		return [false, "", 0.0]
	var text := f.get_as_text()
	f.close()
	var parsed := Util.parse_json(text)
	if not parsed[0] or typeof(parsed[1]) != TYPE_DICTIONARY:
		return [false, "", 0.0]
	var envelope: Dictionary = parsed[1]
	if Util.str_of(envelope, "key") != key:
		return [false, "", 0.0]
	return [true, Util.str_of(envelope, "value"), maxf(0.0, Util.num_of(envelope, "at", 0.0))]


func write(key: String, value: String) -> bool:
	if not _ensure_password():
		return false
	var path := _path_for(key)
	# A temp name of its own per write: two writers (two game processes) never share one.
	var temp := _temp_path_for(path)
	var f := FileAccess.open_encrypted_with_pass(temp, FileAccess.WRITE, _password)
	if f == null:
		return false
	f.store_string(Util.to_json({"v": 1, "key": key, "value": value, "at": Time.get_unix_time_from_system()}))
	f.close()
	# Rename over the old file (never delete it first ourselves): on Linux, Android and macOS that is atomic; on Windows
	# Godot deletes then moves, and read() finishes a write cut in between from the temp file.
	if DirAccess.rename_absolute(temp, path) != OK:
		DirAccess.remove_absolute(temp)
		return false
	return true


## Deletes the value and every temporary file of it.
func remove(key: String) -> bool:
	var path := _path_for(key)
	var ok := true
	if FileAccess.file_exists(path) and DirAccess.remove_absolute(path) != OK:
		ok = false
	for temp in _temps_for(path):
		if DirAccess.remove_absolute(temp) != OK:
			ok = false
	return ok


## A new temporary path for a write of [param path]: "<value file>.<random>.tmp".
func _temp_path_for(path: String) -> String:
	return path + "." + Util.random_hex(6) + ".tmp"


## The temporary files left next to [param path] ("<value file>.<anything>.tmp", the older "<value file>.tmp" too).
func _temps_for(path: String) -> Array:
	var out := []
	var dir := DirAccess.open(directory)
	if dir == null:
		return out
	var base := path.get_file() + "."
	for name in dir.get_files():
		var file_name: String = name
		if file_name.begins_with(base) and file_name.ends_with(".tmp"):
			out.append(directory.path_join(file_name))
	return out


## Deletes every file of this storage, the salt too (tests, "reset this device").
func clear_all() -> bool:
	_password = ""
	var dir := DirAccess.open(directory)
	if dir == null:
		return true
	var ok := true
	for file in dir.get_files():
		if dir.remove(file) != OK:
			ok = false
	return ok


func _path_for(key: String) -> String:
	return directory.path_join(key.sha256_text().left(32) + ".dat")


## The files' password: SHA-256 of this device's id and the install's salt (made on first use).
func _ensure_password() -> bool:
	if not _password.is_empty():
		return true
	if not DirAccess.dir_exists_absolute(directory) and DirAccess.make_dir_recursive_absolute(directory) != OK:
		return false
	var salt_path := directory.path_join(SALT_FILE)
	var salt := ""
	if FileAccess.file_exists(salt_path):
		var f := FileAccess.open(salt_path, FileAccess.READ)
		if f == null:
			return false
		salt = f.get_as_text().strip_edges()
		f.close()
	if salt.length() < 32:
		# First use (or a damaged salt: the old files then read as unreadable, never as "nothing stored").
		salt = Util.random_hex(32)
		var w := FileAccess.open(salt_path, FileAccess.WRITE)
		if w == null:
			return false
		w.store_string(salt)
		w.close()
	# OS.get_unique_id() is not available on the Web (it prints an error there): the salt alone is used.
	var device := "" if OS.has_feature("web") else OS.get_unique_id()
	_password = ("splattervault-storage-v1|" + device + "|" + salt).sha256_text()
	return true
