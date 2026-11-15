class_name SplatterVaultPlayerData
extends RefCounted
## Player data ([code]/rest/player-data/*[/code]): the signed-in player's own stores and the game's public data.
## Reach it as [code]SplatterVault.player_data[/code]. Every value comes as an entry
## [code]{ value, version, updatedAt }[/code]; pass [code]version[/code] back as [code]if_version[/code] to write only
## when nobody changed the key meanwhile.

const SVError = preload("core/error.gd")
const SVResult = preload("core/result.gd")
const Util = preload("core/util.gd")
const EtagCache = preload("core/etag_cache.gd")
const DataOps = preload("data_ops.gd")

## The most keys one read may name.
const MAX_READ_KEYS := 100

var _ctx = null
var _auth = null
var _cache := EtagCache.new()


func _init(ctx, auth) -> void:
	_ctx = ctx
	_auth = auth


## Internal: forgets the kept answers (a new configure()).
func _reset() -> void:
	_cache.clear()


## A new, empty set of ops for [method write] (see [SplatterVaultDataOps]).
func ops():
	return DataOps.new()


## The signed-in player's [code]player[/code] and [code]readonly[/code] stores (or only [param stores]), every key
## or only [param keys] (an Array of at most 100); [param keys_only] leaves values out. [code]data[/code]:
## [code]{ "player": { key: { value, version, updatedAt } }, "readonly": { ... } }[/code].
func get_mine(keys: Array = [], keys_only: bool = false, stores: Array = []) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var query := PackedStringArray()
	if not stores.is_empty():
		var names := PackedStringArray()
		for s in stores:
			var store_name := str(s)
			if store_name != "player" and store_name != "readonly":
				return _invalid("A player reads only the player and readonly stores.")
			names.append(store_name)
		query.append("stores=" + ",".join(names))
	var key_param := _keys_param(keys)
	if key_param == "!":
		return _invalid("A read names at most %d keys, each 1 to 128 letters, digits, _ . : -." % MAX_READ_KEYS)
	if not key_param.is_empty():
		query.append(key_param)
	if keys_only:
		query.append("keysOnly=true")
	var path := "/player-data/me" + ("?" + "&".join(query) if not query.is_empty() else "")
	var r: SVResult = await _auth._send_as_player({"method": "GET", "path": path, "safe": true})
	r = _ctx.pipeline.require_object(r)
	if not r.ok:
		return r
	var out: SVResult = SVResult.new(true, Util.dict_of(r.data, "data"), null, r.status)
	out.headers = r.headers
	return out


## Applies [param data_ops] (a [SplatterVaultDataOps] from [method ops]) to the player's [code]player[/code] store, all or
## nothing. 30 writes a minute per player. [code]data[/code]: [code]{ "results": [{ store, key, version, value? }] }[/code].
## A [code]version_conflict[/code] carries the current versions in [code]error.details[/code].[br][br]
## Data writes have no Idempotency-Key. The SDK sends one again by itself only when every op has
## [code]if_version[/code], and only after an answer that proves nothing was applied (408, 429, 503, or an expired
## token renewed). After no answer, 500, 502 or 504 (or a [code]version_conflict[/code] after more than one send) the
## outcome is unknown: [code]error.outcome_unknown[/code] is true. Read the keys again before writing again: if a
## key's version moved and its value is yours, the write applied.
func write(data_ops) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if data_ops == null or not data_ops.has_method("to_body"):
		return _invalid("Pass the ops of SplatterVault.player_data.ops().")
	if not str(data_ops.get_error()).is_empty():
		return _invalid(str(data_ops.get_error()))
	if int(data_ops.size()) == 0:
		return _invalid("Add at least one op.")
	var spec := {
		"method": "PATCH",
		"path": "/player-data/me",
		"body": data_ops.to_body(),
		"safe": bool(data_ops.all_have_if_version()),
		"proven_only": true,
	}
	var r: SVResult = await _auth._send_as_player(spec)
	if not r.ok:
		var e := r.error
		var no_answer := e.is_network_error() or e.status == 500 or e.status == 502 or e.status == 504
		var resent_conflict := e.is_code("version_conflict") and r.attempts > 1
		e.outcome_unknown = no_answer or resent_conflict
		return r
	return _ctx.pipeline.require_object(r)


## The game's [code]public[/code] data, as the signed-in player. The SDK keeps the last answer and its ETag and asks
## with [code]If-None-Match[/code]: when nothing changed the API answers 304 and the kept copy is returned
## ([code]not_modified[/code] true). Changes reach players within about 30 seconds; don't poll.
## [code]data[/code]: [code]{ key: { value, version, updatedAt } }[/code].
func get_game_data(keys: Array = []) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var key_param := _keys_param(keys)
	if key_param == "!":
		return _invalid("A read names at most %d keys, each 1 to 128 letters, digits, _ . : -." % MAX_READ_KEYS)
	var path := "/player-data/game" + ("?" + key_param if not key_param.is_empty() else "")
	return await _cache.fetch(_auth.get_player_id() + "|" + path, path, Callable(_auth, "_send_as_player"), "data")


## A game's [code]public[/code] data with no credential (before sign-in, a launcher): [param game] is a game id or
## Game Key, default this game. A missing game and one without player data get the same [code]game_not_found[/code].
## 120 a minute per address; cached up to 30 seconds by the API. ETag-cached like [method get_game_data].
func get_public(game: String = "", keys: Array = []) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var name := game
	if name.is_empty():
		name = str(_ctx.game_id) if int(_ctx.game_id) > 0 else str(_ctx.game_key)
	if name.is_empty():
		return _invalid("Name the game.")
	var key_param := _keys_param(keys)
	if key_param == "!":
		return _invalid("A read names at most %d keys, each 1 to 128 letters, digits, _ . : -." % MAX_READ_KEYS)
	var path := "/player-data/games/" + Util.uri(name) + "/public" + ("?" + key_param if not key_param.is_empty() else "")
	return await _cache.fetch("public|" + path, path, _send_public, "data")


## The [code]version[/code] of [param key] in a store of [method get_mine] (for example
## [code]version_of(r.data.player, "settings")[/code]), or 0 when the key does not exist (if_version 0 = "must not
## exist yet").
static func version_of(store: Dictionary, key: String) -> int:
	var entry = store.get(key)
	if typeof(entry) != TYPE_DICTIONARY:
		return 0
	return int(Util.num_of(entry, "version", 0.0))


## The [code]value[/code] of [param key] in a store, or [param fallback].
static func value_of(store: Dictionary, key: String, fallback: Variant = null) -> Variant:
	var entry = store.get(key)
	if typeof(entry) != TYPE_DICTIONARY:
		return fallback
	var d: Dictionary = entry
	return d.get("value", fallback)


func _send_public(spec: Dictionary) -> SVResult:
	return await _ctx.pipeline.send(spec, "")


## "keys=a,b" (distinct, URL-encoded), "" for none, "!" when invalid.
static func _keys_param(keys: Array) -> String:
	if keys.is_empty():
		return ""
	var seen := {}
	var list := PackedStringArray()
	for k in keys:
		var key := str(k)
		if seen.has(key):
			continue
		if not DataOps.is_valid_key(key):
			return "!"
		seen[key] = true
		list.append(Util.uri(key))
	if list.size() > MAX_READ_KEYS:
		return "!"
	return "keys=" + ",".join(list)


static func _invalid(message: String) -> SVResult:
	return SVResult.new(false, null, SVError.new(0, SVError.INVALID_ARGUMENT, message))
