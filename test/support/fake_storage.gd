extends "res://addons/splattervault/core/storage.gd"
## In-memory storage with switches that make reads, writes or deletes fail.

var fail_reads: bool = false
var fail_writes: bool = false
var fail_deletes: bool = false
## Keys whose reads fail (even when fail_reads is false).
var unreadable_keys: Dictionary = {}
## Reads answer this instead of what was written (for the read-back check), when set.
var tamper_reads_with: String = ""


func read(key: String) -> Array:
	if fail_reads or unreadable_keys.has(key):
		return [false, ""]
	if not tamper_reads_with.is_empty() and _values.has(key):
		return [true, tamper_reads_with]
	return super.read(key)


func write(key: String, value: String) -> bool:
	if fail_writes:
		return false
	return super.write(key, value)


func remove(key: String) -> bool:
	if fail_deletes:
		return false
	return super.remove(key)


## Every stored key ending with [param suffix] (the SDK prefixes keys).
func keys_ending(suffix: String) -> Array:
	var out := []
	for k in _values:
		if str(k).ends_with(suffix):
			out.append(k)
	return out


## The stored value of the key ending with [param suffix], or "".
func value_ending(suffix: String) -> String:
	for k in _values:
		if str(k).ends_with(suffix):
			return str(_values[k])
	return ""
