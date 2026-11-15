class_name SplatterVaultStore
extends RefCounted
## The studio store for the signed-in player ([code]/rest/store/*[/code]): catalog, balances and items, history,
## buying with virtual currency, using items up, and the Meta Quest purchase check. Reach it as
## [code]SplatterVault.store[/code].
##
## [b]Idempotency.[/b] Every change gets an Idempotency-Key when the player commits to it (32 random hex characters,
## or yours), and that same key on every retry, so the API applies it once. The key and the exact request are kept
## in storage ([code]user://[/code]) until the API answers; if the game quits or loses its connection first,
## [method resume_pending] sends them again (call it after sign-in). A repeat of a change that already happened
## answers [code]replayed: true[/code] and is a success.

const SVError = preload("core/error.gd")
const SVResult = preload("core/result.gd")
const Util = preload("core/util.gd")
const EtagCache = preload("core/etag_cache.gd")
const SingleFlight = preload("core/single_flight.gd")

## The most of one item a single purchase buys.
const MAX_PURCHASE_QUANTITY := 100
## Error code (status 0, nothing sent for this change): the Idempotency-Key belongs to another change that is being
## sent or is kept unanswered (finish it with resume_pending(), or discard_pending(key)). The kept change is untouched.
const CHANGE_IN_PROGRESS := "change_in_progress"
const PENDING_ITEM := "pending_store_changes"

var _ctx = null
var _auth = null
var _cache := EtagCache.new()
## The sends in flight, by player and Idempotency-Key ("<player>\n<key>"): one send per change at a time.
var _in_flight: Dictionary = {}


## One send of a change; callers that ask for the same change meanwhile wait for its answer.
class _Flight:
	signal finished(result)
	## The exact body being sent.
	var body: String = ""
var _resume_flight := SingleFlight.new()


func _init(ctx, auth) -> void:
	_ctx = ctx
	_auth = auth


## Internal: forgets the kept answers (a new configure()).
func _reset() -> void:
	_cache.clear()


## Active currencies and items with prices, and what this player may buy or use up. Kept with its ETag (when the
## API sends one) and asked again with [code]If-None-Match[/code]: a 304 answers the kept copy
## ([code]not_modified[/code] true). [code]data[/code]:
## [code]{ settings: { playerPurchases, playerConsume }, currencies: [...], items: [{ sku, name, kind, prices,
## purchasable, consumable, ... }] }[/code].
func get_catalog() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var path := "/store/catalog"
	return await _cache.fetch(_auth.get_player_id() + "|" + path, path, Callable(_auth, "_send_as_player"), "")


## The player's balances and items. [code]data[/code]: [code]{ player: { id }, balances: [{ currency, amount }],
## items: [{ instanceId, sku, quantity, custom, acquiredAt }] }[/code].
func get_mine() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	return _ctx.pipeline.require_object(await _auth._send_as_player({"method": "GET", "path": "/store/me", "safe": true}))


## The player's store history, newest first, 50 a page; pass the previous page's [code]next[/code] as
## [param before] for older ones. [code]data[/code]: [code]{ txns: [...], next }[/code] ([code]next[/code] null at the
## end).
func get_history(before: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var path := "/store/me/history" + ("" if before.is_empty() else "?before=" + Util.uri(before))
	return _ctx.pipeline.require_object(await _auth._send_as_player({"method": "GET", "path": path, "safe": true}))


## Buys [param quantity] (1 to 100) of [param sku] with [param currency]. [param expected_price] is the unit price
## the player saw: a changed price is refused ([code]price_changed[/code]). Pass [param idempotency_key] to name the
## purchase yourself; by default a new key is made. [code]data[/code]:
## [code]{ txn, changes, balances, items, shortfall, replayed }[/code]; [code]idempotency_key[/code] (on the result and
## on its error) holds the key.[br][br]
## [b]Retry buttons:[/b] when [code]r.error.pending[/code] is true (no answer, 408, 429, 5xx, a token problem) the
## purchase is still kept and may already have gone through. Offer to FINISH it: call [method resume_pending], or call
## this again with [code]r.error.idempotency_key[/code]. Never call it again without the key: that would be a second
## purchase.
func purchase(sku: String, currency: String, expected_price: int, quantity: int = 1, idempotency_key: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if sku.is_empty() or currency.is_empty():
		return _invalid("sku and currency are required.")
	if expected_price < 0:
		return _invalid("expected_price is 0 or more.")
	if quantity < 1 or quantity > MAX_PURCHASE_QUANTITY:
		return _invalid("quantity is 1 to %d." % MAX_PURCHASE_QUANTITY)
	var body := {"sku": sku, "currency": currency, "quantity": quantity, "expectedPrice": expected_price}
	return await _change("purchase", "/store/me/purchases", body, idempotency_key)


## Uses up a held item: a one-of-a-kind copy, or [param quantity] of a stack (-1: all of a unique item).
func consume_instance(instance_id: String, quantity: int = -1, idempotency_key: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if instance_id.is_empty():
		return _invalid("instance_id is required.")
	if quantity == 0 or quantity < -1:
		return _invalid("quantity is 1 or more (or -1).")
	var body := {"instanceId": instance_id}
	if quantity > 0:
		body["quantity"] = quantity
	return await _change("consume", "/store/me/consume", body, idempotency_key)


## Uses up [param quantity] of [param sku], oldest first.
func consume_sku(sku: String, quantity: int, idempotency_key: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if sku.is_empty():
		return _invalid("sku is required.")
	if quantity < 1:
		return _invalid("quantity is 1 or more.")
	return await _change("consume", "/store/me/consume", {"sku": sku, "quantity": quantity}, idempotency_key)


## Asks Meta for the player's Quest purchases and grants each mapped one once. Call it after a purchase and when the
## game starts; at most 6 a minute per player. Never repeated by the SDK (each check asks Meta).
## [code]meta_not_linked[/code]: the player has no Meta sign-in for the app. [code]data[/code]:
## [code]{ granted, alreadyGranted, unmapped, consumePending }[/code].
func sync_meta_purchases(app_id: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var body := {}
	if not app_id.is_empty():
		body["appId"] = app_id
	var spec := {"method": "POST", "path": "/store/me/platform-purchases/meta", "body": body, "safe": false}
	return _ctx.pipeline.require_object(await _auth._send_as_player(spec))


## Store changes of the signed-in player that have not been answered yet ([code]data[/code]: an Array of
## [code]{ idempotency_key, kind, path, body, player_id, created_at }[/code]). [code]storage_unreadable[/code] when
## storage cannot tell.
## [b]Synchronous[/b] (storage only, no request): it answers at once; awaiting it is harmless.
func get_pending() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var loaded := _load_pending()
	if not loaded.ok:
		return loaded
	var player: String = _auth.get_player_id()
	var mine := []
	if not player.is_empty():
		for change in loaded.data:
			if Util.str_of(change, "player_id") == player:
				mine.append(change)
	return SVResult.new(true, mine)


## Sends the signed-in player's unanswered changes again, each with its own key and exact request. [code]data[/code]
## is an Array of the answered ones' results; a refused one (for example [code]insufficient_funds[/code]) is dropped
## and reported to [param on_refused] ([code]func(change: Dictionary, error: SplatterVaultError)[/code]); one that
## still gets no answer stays pending. Changes being sent right now are skipped (that send decides them), and a call
## made while another resume runs returns at once with no results (that resume finishes the changes): resuming from
## inside [code]auth.reauthenticate[/code] never waits for itself.
func resume_pending(on_refused: Callable = Callable()) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if _resume_flight.running:
		return SVResult.new(true, [])
	return await _resume_flight.run(_resume_core.bind(on_refused))


## Forgets an unanswered change of the signed-in player (it may still have happened: check the history). With nobody
## signed in, the change with that key of any player. When the kept list cannot be read (for example files copied
## from another device), the whole list is deleted: nothing in it could be finished anyway.
## [b]Synchronous[/b] (storage only, no request): it answers at once; awaiting it is harmless.
func discard_pending(idempotency_key: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var player: String = _auth.get_player_id()
	return SVResult.new(true, _update_pending(_remove_from.bind(idempotency_key, player), true))


## Forgets every kept change of every player, without reading them (the way out of an unreadable list).
## [b]Synchronous[/b] (storage only, no request): it answers at once; awaiting it is harmless.
func discard_all_pending() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	return SVResult.new(true, _delete_pending_list())


func _resume_core(on_refused: Callable) -> SVResult:
	var pending := get_pending()
	if not pending.ok:
		return pending
	var player: String = _auth.get_player_id()
	var results := []
	for change in pending.data:
		var key := Util.str_of(change, "idempotency_key")
		# Right before each send: still this change's player (another sign-in mid-resume would charge the wrong player:
		# stop, the rest stays pending), and still kept (a concurrent call may have finished it).
		if player.is_empty() or _auth.get_player_id() != player or Util.str_of(change, "player_id") != player:
			break
		if _in_flight.has(_flight_key(player, key)) or not _is_kept(key, player):
			continue
		var r: SVResult = await _send_change(change, true, true)
		if r.ok:
			results.append(r.data)
		elif r.error.is_code(SVError.PLAYER_CHANGED):
			break
		elif not _stays_pending(r, true) and on_refused.is_valid():
			on_refused.call(change, r.error)
	return SVResult.new(true, results)


static func _flight_key(player: String, key: String) -> String:
	return player + "\n" + key


## The kept change [param key] of [param player], or empty (also when the list cannot be read).
func _kept_change(player: String, key: String) -> Dictionary:
	var loaded := _load_pending()
	if not loaded.ok:
		return {}
	for change in loaded.data:
		if Util.str_of(change, "idempotency_key") == key and Util.str_of(change, "player_id") == player:
			return change
	return {}


## A change refused locally because its key belongs to another change (in flight or kept unanswered): nothing was sent
## for it (so it is not pending and its outcome is known: not applied), and the kept change is untouched.
static func _key_in_use(key: String, message: String) -> SVResult:
	var e: SVError = SVError.new(0, CHANGE_IN_PROGRESS, message)
	e.outcome_unknown = false
	e.pending = false
	e.idempotency_key = key
	var r: SVResult = SVResult.new(false, null, e)
	r.idempotency_key = key
	return r


## The change [param key] of [param player] is still in the kept list (false when the list cannot be read).
func _is_kept(key: String, player: String) -> bool:
	var loaded := _load_pending()
	if not loaded.ok:
		return false
	for change in loaded.data:
		if Util.str_of(change, "idempotency_key") == key and Util.str_of(change, "player_id") == player:
			return true
	return false


## True for a key the API accepts: 1 to 128 visible ASCII characters.
static func is_valid_idempotency_key(key: String) -> bool:
	if key.is_empty() or key.length() > 128:
		return false
	for i in key.length():
		var c := key.unicode_at(i)
		if c < 33 or c > 126:
			return false
	return true


## A new Idempotency-Key: 32 random hex characters.
static func new_idempotency_key() -> String:
	return Util.random_hex(16)


# ─── internals ──────────────────────────────────────────────────────────────────────────────────────────────────

func _change(kind: String, path: String, body: Dictionary, idempotency_key: String) -> SVResult:
	var key := idempotency_key if not idempotency_key.is_empty() else new_idempotency_key()
	if not is_valid_idempotency_key(key):
		return _invalid("An Idempotency-Key is 1 to 128 visible ASCII characters.")
	var player: String = _auth.get_player_id()
	if player.is_empty():
		return SVResult.new(false, null, SVError.new(0, SVError.NOT_SIGNED_IN, ""))
	var change := {
		"idempotency_key": key,
		"kind": kind,
		"path": path,
		"body": Util.to_json(body),
		"player_id": player,
		"created_at": Util.iso8601(float(_ctx.clock.now())),
	}
	var body_text: String = change["body"]
	# One send per player and key at a time: the same change already being sent (by resume_pending() or an earlier
	# call) is joined, never sent twice at once.
	var flight: _Flight = _in_flight.get(_flight_key(player, key))
	if flight != null:
		if flight.body == body_text:
			var joined: SVResult = await flight.finished
			return joined
		return _key_in_use(key, "A different change with this Idempotency-Key is being sent; nothing was sent.")
	# A kept change with this key is either this same change again (a Retry: send it as a resend) or another one,
	# which a new change must never overwrite.
	var earlier := _kept_change(player, key)
	if not earlier.is_empty() and Util.str_of(earlier, "body") != body_text:
		return _key_in_use(key, "This Idempotency-Key is kept for a different unanswered change; nothing was sent.")
	# Kept BEFORE the first send: a crash or a lost answer can then be finished with the same key. When storage fails
	# the change is still sent (with its key, so this call's own retries stay safe); it just cannot be finished after
	# a restart (storage_failed was emitted).
	if not earlier.is_empty():
		return await _send_change(earlier, true, true)
	var kept := _update_pending(_replace_in.bind(change), false)
	return await _send_change(change, kept)


## Sends one change with its key; removes it from the kept list once answered. [param resent]: it was sent before (a
## resume), so the API may still be applying an earlier send.
func _send_change(change: Dictionary, kept: bool, resent: bool = false) -> SVResult:
	var key := Util.str_of(change, "idempotency_key")
	var player := Util.str_of(change, "player_id")
	var spec := {
		"method": "POST",
		"path": Util.str_of(change, "path"),
		"body_text": Util.str_of(change, "body"),
		# Safe: every repeat carries the same key, so the API applies the change once.
		"safe": true,
		"headers": {"Idempotency-Key": key},
		# Sent only with this change's player's token: never charged to someone else.
		"expected_player": player,
	}
	var flight_key := _flight_key(player, key)
	var flight := _Flight.new()
	flight.body = Util.str_of(change, "body")
	_in_flight[flight_key] = flight
	var r: SVResult = await _send_and_settle(spec, kept, resent, key, player)
	_in_flight.erase(flight_key)
	flight.finished.emit(r)
	return r


## Sends and answers; keeps or drops the kept entry by the answer.
func _send_and_settle(spec: Dictionary, kept: bool, resent: bool, key: String, player: String) -> SVResult:
	var r: SVResult = await _auth._send_as_player(spec)
	var attempts := r.attempts
	r = _ctx.pipeline.require_object(r)
	r.idempotency_key = key
	r.attempts = attempts
	if not r.ok:
		var e := r.error
		e.idempotency_key = key
		var stays := _stays_pending(r, resent)
		# Answered with a refusal: nothing changed, nothing to finish. No answer (or one the SDK could not read), a
		# busy server, a token problem: send it again later with resume_pending() or this key.
		if kept and not stays:
			_update_pending(_remove_from.bind(key, player), false)
		e.pending = kept and stays
		var no_answer := e.is_network_error() or e.status == 500 or e.status == 502 or e.status == 504
		e.outcome_unknown = no_answer or (e.is_code("idempotency_conflict") and stays)
		return r
	if kept:
		_update_pending(_remove_from.bind(key, player), false)
	return r


## No answer, a transient or server-side one, an unreadable answer, or a sign-in problem (the change was not looked
## at): send it again later with the same key. So is idempotency_conflict for a change that was sent before (a resume,
## or a retry within the call): the API answers it while an earlier send with that key is still being applied, and
## the SDK always resends the exact same request, so it is never a different change.
static func _stays_pending(r: SVResult, resent: bool) -> bool:
	var e := r.error
	if e == null:
		return false
	if e.is_code("idempotency_conflict") and (resent or r.attempts > 1):
		return true
	if e.is_code(SVError.REDIRECT_REFUSED):
		return true  # the API never saw it
	return e.status == 0 or e.is_transient() or e.status == 401 or e.status >= 500 or e.is_code(SVError.INVALID_RESPONSE)


## Replaces the kept change with the same key AND player (another player's change with that key stays).
func _replace_in(list: Array, change: Dictionary) -> void:
	_remove_from(list, Util.str_of(change, "idempotency_key"), Util.str_of(change, "player_id"))
	list.append(change)


## Removes the change [param key] of [param player] ("" = of any player). Keys and ids compare case-sensitively.
func _remove_from(list: Array, key: String, player: String) -> void:
	for i in range(list.size() - 1, -1, -1):
		var same_key := Util.str_of(list[i], "idempotency_key") == key
		var same_player := player.is_empty() or Util.str_of(list[i], "player_id") == player
		if same_key and same_player:
			list.remove_at(i)


## Internal (the player was erased): drops every kept change of [param player_id]; an unreadable list is deleted.
func _forget_pending_for_player(player_id: String) -> void:
	_update_pending(_remove_player.bind(player_id), true)


func _remove_player(list: Array, player_id: String) -> void:
	for i in range(list.size() - 1, -1, -1):
		if Util.str_of(list[i], "player_id") == player_id:
			list.remove_at(i)


func _pending_key() -> String:
	return str(_ctx.prefix) + "pending_store_changes"


## The kept changes. Unreadable storage is storage_unreadable: kept changes are then never overwritten by a shorter
## list.
func _load_pending() -> SVResult:
	var got: Array = _ctx.storage.read(_pending_key())
	if not bool(got[0]):
		_auth._raise_storage_failed(PENDING_ITEM, "read")
		return _auth._unreadable(PENDING_ITEM)
	var text := str(got[1])
	if text.is_empty():
		return SVResult.new(true, [])
	var parsed := Util.parse_json(text)
	if not parsed[0] or typeof(parsed[1]) != TYPE_ARRAY:
		_auth._raise_storage_failed(PENDING_ITEM, "read")
		return _auth._unreadable(PENDING_ITEM)
	return SVResult.new(true, parsed[1])


## Changes the kept list with [param mutate] (Callable(list: Array)). False (and nothing written) when it cannot be
## read or saved; with [param delete_if_unreadable] (only for removals) an unreadable list is deleted instead.
func _update_pending(mutate: Callable, delete_if_unreadable: bool) -> bool:
	var loaded := _load_pending()
	if not loaded.ok:
		return delete_if_unreadable and _delete_pending_list()
	var list: Array = loaded.data
	mutate.call(list)
	var ok: bool
	if list.is_empty():
		ok = _ctx.storage.remove(_pending_key())
		if not ok:
			_auth._raise_storage_failed(PENDING_ITEM, "delete")
	else:
		ok = _ctx.storage.write(_pending_key(), Util.to_json(list))
		if not ok:
			_auth._raise_storage_failed(PENDING_ITEM, "write")
	return ok


func _delete_pending_list() -> bool:
	var ok: bool = _ctx.storage.remove(_pending_key())
	if not ok:
		_auth._raise_storage_failed(PENDING_ITEM, "delete")
	return ok


static func _invalid(message: String) -> SVResult:
	return SVResult.new(false, null, SVError.new(0, SVError.INVALID_ARGUMENT, message))
