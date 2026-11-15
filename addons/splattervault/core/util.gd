extends RefCounted
## Internal helpers (JSON, dates, tokens, URLs). Not part of the public API: may change in any release.

const MAX_SAFE_INT := 9007199254740991.0
const MONTHS := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


## Parses JSON text into [code][ok, value][/code]; whole numbers become [int] (see [method normalize_numbers]).
static func parse_json(text: String) -> Array:
	var json := JSON.new()
	if json.parse(text) != OK:
		return [false, null]
	return [true, normalize_numbers(json.data)]


## Godot reads every JSON number as a float: whole numbers in the exact range come back as [int], recursively.
static func normalize_numbers(value: Variant) -> Variant:
	var t := typeof(value)
	if t == TYPE_FLOAT:
		var f: float = value
		if is_finite(f) and f == floorf(f) and absf(f) <= MAX_SAFE_INT:
			return int(f)
		return f
	if t == TYPE_DICTIONARY:
		var out := {}
		var source: Dictionary = value
		for k in source:
			out[k] = normalize_numbers(source[k])
		return out
	if t == TYPE_ARRAY:
		var arr := []
		var items: Array = value
		for v in items:
			arr.append(normalize_numbers(v))
		return arr
	return value


## JSON text of [param value], keys sorted (the same value always gives the same text).
static func to_json(value: Variant) -> String:
	return JSON.stringify(value, "", true)


## A string field of a Dictionary, or [param fallback] when missing or not a string.
static func str_of(d: Variant, key: String, fallback: String = "") -> String:
	if typeof(d) != TYPE_DICTIONARY:
		return fallback
	var dict: Dictionary = d
	var v = dict.get(key)
	if typeof(v) == TYPE_STRING or typeof(v) == TYPE_STRING_NAME:
		return str(v)
	return fallback


## A Dictionary field, or an empty Dictionary.
static func dict_of(d: Variant, key: String) -> Dictionary:
	if typeof(d) != TYPE_DICTIONARY:
		return {}
	var dict: Dictionary = d
	var v = dict.get(key)
	if typeof(v) == TYPE_DICTIONARY:
		return v
	return {}


## An Array field, or an empty Array.
static func array_of(d: Variant, key: String) -> Array:
	if typeof(d) != TYPE_DICTIONARY:
		return []
	var dict: Dictionary = d
	var v = dict.get(key)
	if typeof(v) == TYPE_ARRAY:
		return v
	return []


## A number field as float, or [param fallback].
static func num_of(d: Variant, key: String, fallback: float = -1.0) -> float:
	if typeof(d) != TYPE_DICTIONARY:
		return fallback
	var dict: Dictionary = d
	var v = dict.get(key)
	if typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT:
		return float(v)
	return fallback


## The claims of a JWT, read WITHOUT checking its signature (only for its lifetime and sign-in method).
## Empty when it is not a readable JWT.
static func jwt_claims(token: String) -> Dictionary:
	var parts := token.split(".")
	if parts.size() != 3:
		return {}
	var b64: String = parts[1].replace("-", "+").replace("_", "/")
	var rem := b64.length() % 4
	if rem == 1:
		return {}
	if rem == 2:
		b64 += "=="
	elif rem == 3:
		b64 += "="
	var raw := Marshalls.base64_to_raw(b64)
	if raw.is_empty():
		return {}
	var parsed := parse_json(raw.get_string_from_utf8())
	if parsed[0] and typeof(parsed[1]) == TYPE_DICTIONARY:
		return parsed[1]
	return {}


## Unix seconds from an ISO 8601 date-time such as [code]2026-11-15T02:20:00.000Z[/code]; -1.0 when unreadable.
static func parse_iso8601(text: String) -> float:
	var re := RegEx.new()
	re.compile("^(\\d{4})-(\\d{2})-(\\d{2})[Tt ](\\d{2}):(\\d{2}):(\\d{2})(\\.\\d+)?([Zz]|[+-]\\d{2}:?\\d{2})?$")
	var m := re.search(text.strip_edges())
	if m == null:
		return -1.0
	var base := Time.get_unix_time_from_datetime_dict({
		"year": m.get_string(1).to_int(),
		"month": m.get_string(2).to_int(),
		"day": m.get_string(3).to_int(),
		"hour": m.get_string(4).to_int(),
		"minute": m.get_string(5).to_int(),
		"second": m.get_string(6).to_int(),
	})
	var seconds := float(base)
	var frac := m.get_string(7)
	if not frac.is_empty():
		seconds += ("0" + frac).to_float()
	var zone := m.get_string(8)
	if not zone.is_empty() and zone != "Z" and zone != "z":
		var digits := zone.substr(1).replace(":", "")
		var offset := digits.left(2).to_int() * 3600 + digits.right(2).to_int() * 60
		seconds -= offset if zone.begins_with("+") else -offset
	return seconds


## Unix seconds from an HTTP date such as [code]Sun, 15 Nov 2026 01:20:00 GMT[/code]; -1.0 when unreadable.
static func parse_http_date(text: String) -> float:
	var re := RegEx.new()
	re.compile("^[A-Za-z]{3}, (\\d{1,2}) ([A-Za-z]{3}) (\\d{4}) (\\d{2}):(\\d{2}):(\\d{2}) GMT$")
	var m := re.search(text.strip_edges())
	if m == null:
		return -1.0
	var month := MONTHS.find(m.get_string(2)) + 1
	if month <= 0:
		return -1.0
	return float(Time.get_unix_time_from_datetime_dict({
		"year": m.get_string(3).to_int(),
		"month": month,
		"day": m.get_string(1).to_int(),
		"hour": m.get_string(4).to_int(),
		"minute": m.get_string(5).to_int(),
		"second": m.get_string(6).to_int(),
	}))


## ISO 8601 (UTC, whole seconds) of Unix seconds.
static func iso8601(unix: float) -> String:
	return Time.get_datetime_string_from_unix_time(int(unix)) + "Z"


## [param text] made safe for a URL path segment or query value.
static func uri(text: String) -> String:
	return text.uri_encode()


## The path without its query (for log lines).
static func path_only(path: String) -> String:
	var q := path.find("?")
	return path if q < 0 else path.left(q)


## 1 to 20 digits (a Meta user id).
static func is_digits(text: String, max_length: int) -> bool:
	if text.is_empty() or text.length() > max_length:
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		if c < 48 or c > 57:
			return false
	return true


## Hex digits only, at least one.
static func is_hex(text: String) -> bool:
	if text.is_empty():
		return false
	for i in text.length():
		var c := text.unicode_at(i)
		var ok := (c >= 48 and c <= 57) or (c >= 65 and c <= 70) or (c >= 97 and c <= 102)
		if not ok:
			return false
	return true


## A new random id: 32 hex characters (128 random bits).
static func random_hex(bytes: int = 16) -> String:
	return Crypto.new().generate_random_bytes(bytes).hex_encode()
