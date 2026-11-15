class_name SplatterVaultDataOps
extends RefCounted
## Ops for one player-data write ([code]SplatterVault.player_data.write(ops)[/code]), applied all or nothing, in
## order. Players write only their [code]player[/code] store. At most 25 ops. Make one with
## [code]SplatterVault.player_data.ops()[/code]:
## [codeblock]
## var ops = SplatterVault.player_data.ops() \
##     .set_key("settings", {"fov": 90}, version_of_settings) \
##     .delete_key("tutorial") \
##     .inc("matches", 1)
## var r = await SplatterVault.player_data.write(ops)
## [/codeblock]
## [code]if_version[/code]: the key must still be at that version (0: must not exist yet), else nothing is written
## and the answer is [code]version_conflict[/code] with the current versions in [code]error.details[/code]. -1 (the
## default) means no check. The API has no Idempotency-Key for data writes, so the SDK repeats a failed write by
## itself only when EVERY op has [code]if_version[/code] (a repeat of a write that did land then answers
## [code]version_conflict[/code] instead of writing twice: read again to see it).[br][br]
## A bad op (an invalid key, a null value, too many ops) is not added; [method get_error] says why, and
## [code]write()[/code] refuses the whole set ([code]invalid_argument[/code]) without sending it.

## The most ops one player write may hold.
const MAX_OPS := 25
const PLAYER_STORE := "player"

var _ops: Array = []
var _error: String = ""


## The number of ops.
func size() -> int:
	return _ops.size()


## Why an op was refused (the first one), or empty.
func get_error() -> String:
	return _error


## Every op carries [code]if_version[/code] (and so may be repeated safely).
func all_have_if_version() -> bool:
	if _ops.is_empty():
		return false
	for op in _ops:
		var d: Dictionary = op
		if not d.has("ifVersion"):
			return false
	return true


## Stores [param value] (any JSON value but null: delete the key instead) under [param key]. Returns this
## builder.
func set_key(key: String, value: Variant, if_version: int = -1):
	if value == null:
		return _refuse("null is not a value: delete the key instead.")
	if not is_json_value(value):
		return _refuse("The value of %s is not JSON (Dictionaries, Arrays, Strings, numbers, booleans only)." % key)
	var op := _op("set", key, if_version)
	if op.is_empty():
		return self
	op["value"] = value
	return _add(op)


## Deletes [param key] (its version still goes up). Returns this builder.
func delete_key(key: String, if_version: int = -1):
	var op := _op("delete", key, if_version)
	if op.is_empty():
		return self
	return _add(op)


## Adds [param by] (negative to subtract) to a whole-number value (a missing one counts as 0), or to its
## whole-number field. The answer holds the new value. Returns this builder. Two forms:
## [codeblock]
## ops.inc("coins", 5, {"field": "gold", "min": 0, "max": 999, "if_version": 3})  # options, any subset
## ops.inc("coins", 5, "gold", 0, 999, 3)                                          # positional
## [/codeblock]
## [code]field[/code]: a whole-number field of the value instead of the value itself. [code]min[/code] /
## [code]max[/code] (ints, or null for none): the result must stay within them ([code]out_of_range[/code] otherwise).
## [code]if_version[/code]: as in [method set_key] (-1 or absent: no check).
func inc(key: String, by: int, field_or_options = "", min_value: Variant = null, max_value: Variant = null, if_version: int = -1):
	var field := ""
	if typeof(field_or_options) == TYPE_DICTIONARY:
		var options: Dictionary = field_or_options
		for option in options:
			if not ["field", "min", "max", "if_version"].has(option):
				return _refuse("inc() takes the options field, min, max and if_version (not %s)." % str(option))
		if options.has("field") and typeof(options["field"]) != TYPE_STRING:
			return _refuse("field must be a String.")
		if options.has("if_version") and typeof(options["if_version"]) != TYPE_INT:
			return _refuse("if_version must be an int.")
		field = str(options.get("field", ""))
		min_value = options.get("min")
		max_value = options.get("max")
		if_version = int(options.get("if_version", -1))
	elif typeof(field_or_options) == TYPE_STRING or typeof(field_or_options) == TYPE_STRING_NAME:
		field = str(field_or_options)
	else:
		return _refuse("The third argument of inc() is a field (String) or the options (Dictionary).")
	if min_value != null and typeof(min_value) != TYPE_INT:
		return _refuse("min_value must be an int or null.")
	if max_value != null and typeof(max_value) != TYPE_INT:
		return _refuse("max_value must be an int or null.")
	if min_value != null and max_value != null and int(min_value) > int(max_value):
		return _refuse("min_value must not be above max_value.")
	if not field.is_empty() and not is_valid_key(field):
		return _refuse("Not a valid field: " + field)
	var op := _op("inc", key, if_version)
	if op.is_empty():
		return self
	op["by"] = by
	if not field.is_empty():
		op["field"] = field
	if min_value != null:
		op["min"] = int(min_value)
	if max_value != null:
		op["max"] = int(max_value)
	return _add(op)


## The request body: [code]{ "ops": [ ... ] }[/code] (a copy).
func to_body() -> Dictionary:
	return {"ops": _ops.duplicate(true)}


## 1 to 128 letters, digits and _ . : - (starting with a letter, digit or _); [code]sv.[/code] and
## [code]__proto__[/code] are reserved.
static func is_valid_key(key: String) -> bool:
	if key.is_empty() or key.length() > 128:
		return false
	if key == "__proto__" or key.to_lower().begins_with("sv."):
		return false
	for i in key.length():
		var c := key.unicode_at(i)
		var letter_or_digit := (c >= 97 and c <= 122) or (c >= 65 and c <= 90) or (c >= 48 and c <= 57) or c == 95
		var punctuation: bool = i > 0 and (c == 46 or c == 58 or c == 45)
		if not letter_or_digit and not punctuation:
			return false
	return true


## True for what JSON can hold: null, bool, int, float, String, and Arrays/Dictionaries (String keys) of those.
static func is_json_value(value: Variant) -> bool:
	var t := typeof(value)
	if t == TYPE_NIL or t == TYPE_BOOL or t == TYPE_INT or t == TYPE_STRING or t == TYPE_STRING_NAME:
		return true
	if t == TYPE_FLOAT:
		return is_finite(float(value))
	if t == TYPE_ARRAY or t == TYPE_PACKED_STRING_ARRAY or t == TYPE_PACKED_INT32_ARRAY or t == TYPE_PACKED_INT64_ARRAY or t == TYPE_PACKED_FLOAT32_ARRAY or t == TYPE_PACKED_FLOAT64_ARRAY:
		for v in value:
			if not is_json_value(v):
				return false
		return true
	if t == TYPE_DICTIONARY:
		var d: Dictionary = value
		for k in d:
			if typeof(k) != TYPE_STRING and typeof(k) != TYPE_STRING_NAME:
				return false
			if not is_json_value(d[k]):
				return false
		return true
	return false


func _op(name: String, key: String, if_version: int) -> Dictionary:
	if not is_valid_key(key):
		_refuse("Keys are 1 to 128 letters, digits, _ . : - (not starting with . : -); sv. and __proto__ are reserved: " + key)
		return {}
	if if_version < -1:
		_refuse("if_version is 0 or more (or -1 for no check).")
		return {}
	var op := {"op": name, "store": PLAYER_STORE, "key": key}
	if if_version >= 0:
		op["ifVersion"] = if_version
	return op


func _add(op: Dictionary):
	if _ops.size() >= MAX_OPS:
		return _refuse("A player write holds at most %d ops." % MAX_OPS)
	_ops.append(op)
	return self


func _refuse(why: String):
	if _error.is_empty():
		_error = why
	return self
