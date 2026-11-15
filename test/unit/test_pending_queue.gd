extends "res://test/support/test_case.gd"
## The pending-change queue: kept before the first send, removed once answered, resumed with the same key and exact
## body after a restart, dropped on a refusal, forgotten when the player is erased.

const PURCHASE := "POST /store/me/purchases"


func _txn(replayed: bool = false) -> Dictionary:
	return {"txn": {"id": "t-1", "kind": "purchase"}, "changes": [], "balances": [{"currency": "COINS", "amount": 960}], "items": [], "shortfall": [], "replayed": replayed}


func test_unanswered_purchase_is_kept_and_resumed_after_a_restart() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20, 2)
	check_error(r, SVError.NETWORK_ERROR, 0, "no answer")
	var key := r.idempotency_key
	check_eq(key.length(), 32, "the result names the key")
	var pending: SVResult = await c.store.get_pending()
	check_ok(pending, "get_pending")
	check_eq(data_size(pending), 1, "one change kept")
	var first_body := ""
	if data_size(pending) == 1:
		var change: Dictionary = pending.data[0]
		check_eq(change["idempotency_key"], key, "kept with its key")
		check_eq(change["kind"], "purchase", "kind")
		check_eq(change["player_id"], "p-1", "its player")
		first_body = str(change["body"])
	check(f["storage"].value_ending("pending_store_changes").contains(key), "kept in storage")

	# The next launch: same storage, the same guest, the API answers now.
	t.clear()
	t.on("POST /player-auth/device", 200, sign_in_body("p-1", clock, "device"))
	t.on(PURCHASE, 200, _txn(true))
	var next = make_client(f)
	r = await next.auth.restore()
	check(r.ok and r.data == true, "restored")
	var resumed: SVResult = await next.store.resume_pending()
	check_ok(resumed, "resume_pending")
	check_eq(data_size(resumed), 1, "one change finished")
	var sent: Array = t.sent(PURCHASE)
	if check_eq(sent.size(), 1, "sent again once"):
		check_eq(FakeTransport.header(sent[0], "Idempotency-Key"), key, "with the same key")
		check_eq(str(sent[0]["body"]), first_body, "with the exact same body")
	pending = await next.store.get_pending()
	check_eq(data_size(pending), 0, "nothing pending any more")
	check_eq(f["storage"].value_ending("pending_store_changes"), "", "the list is deleted")
	done()


func test_answered_changes_leave_the_queue() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on(PURCHASE, 201, _txn())
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	check_ok(r, "purchase")
	var pending: SVResult = await c.store.get_pending()
	check_eq(data_size(pending), 0, "a success is not kept")
	t.clear()
	t.on(PURCHASE, 409, {"error": "insufficient_funds", "message": "Not enough COINS."})
	r = await c.store.purchase("potion_small", "COINS", 20)
	check_error(r, "insufficient_funds", 409, "refused")
	pending = await c.store.get_pending()
	check_eq(data_size(pending), 0, "a refusal is not kept")
	t.clear()
	t.on(PURCHASE, 503, {"error": "busy", "message": "Busy."}, {"Retry-After": "60"})
	r = await c.store.purchase("potion_small", "COINS", 20)
	check_error(r, "busy", 503, "no wait beyond max_retry_after")
	pending = await c.store.get_pending()
	check_eq(data_size(pending), 1, "a transient failure is kept")
	done()


func test_refused_resume_is_dropped_and_reported() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "timeout")
	await c.store.purchase("sword_basic", "COINS", 250)
	await c.store.purchase("potion_small", "COINS", 20)
	var pending: SVResult = await c.store.get_pending()
	check_eq(data_size(pending), 2, "two kept")
	t.clear()
	t.on(PURCHASE, 409, {"error": "already_owned", "message": "Owned."})
	t.on(PURCHASE, 201, _txn())
	var refused := []
	var resumed: SVResult = await c.store.resume_pending(func(change, error): refused.append([change["idempotency_key"], error.code]))
	check_ok(resumed, "resume")
	check_eq(data_size(resumed), 1, "one finished")
	check_eq(refused.size(), 1, "one refused")
	if refused.size() == 1:
		check_eq(refused[0][1], "already_owned", "the refusal's code")
	pending = await c.store.get_pending()
	check_eq(data_size(pending), 0, "both left the queue")
	done()


func test_sign_in_problems_keep_the_change() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on(PURCHASE, 401, {"error": "token_invalid", "message": "No."})
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	check_error(r, "token_invalid", 401, "token_invalid")
	var next = make_client(f)
	await sign_in_guest(next, t, clock, "p-1")
	var pending: SVResult = await next.store.get_pending()
	check_eq(data_size(pending), 1, "kept for the same player")
	done()


func test_queue_is_per_player_and_erase_forgets_only_that_player() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1", 3600.0, "svpd1_first")
	t.fail(PURCHASE, "network")
	await c.store.purchase("potion_small", "COINS", 20)
	# Another player on this device (an email sign-in) also has an unanswered change.
	await sign_in_email(c, t, clock, "p-2")
	await c.store.purchase("potion_small", "COINS", 20)
	var pending: SVResult = await c.store.get_pending()
	check_eq(data_size(pending), 1, "only the signed-in player's changes are listed")
	if data_size(pending) == 1:
		check_eq(pending.data[0]["player_id"], "p-2", "p-2's change")
	t.on("DELETE /player-auth/me", 204)
	var erased: SVResult = await c.auth.erase_me()
	check_ok(erased, "erase p-2")
	var list := Util.parse_json(f["storage"].value_ending("pending_store_changes"))
	if check(list[0], "the list is still readable"):
		check_eq(list[1].size(), 1, "p-1's change stays")
		if list[1].size() == 1:
			check_eq(list[1][0]["player_id"], "p-1", "it is p-1's")
	done()


func test_discard_and_unreadable_list() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var storage = f["storage"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	var key := r.idempotency_key
	var discarded: SVResult = await c.store.discard_pending(key)
	check(discarded.ok and discarded.data == true, "discarded")
	var pending: SVResult = await c.store.get_pending()
	check_eq(data_size(pending), 0, "gone")
	await c.store.purchase("potion_small", "COINS", 20)
	var list_key: String = storage.keys_ending("pending_store_changes")[0]
	storage.unreadable_keys = {list_key: true}
	pending = await c.store.get_pending()
	check_error(pending, SVError.STORAGE_UNREADABLE, 0, "an unreadable list is never an empty one")
	# A change made now is still sent (with its key), just not kept.
	t.clear()
	t.on(PURCHASE, 201, _txn())
	r = await c.store.purchase("potion_small", "COINS", 20)
	check_ok(r, "sent anyway")
	var all_gone: SVResult = await c.store.discard_all_pending()
	check(all_gone.ok, "discard_all_pending")
	storage.unreadable_keys = {}
	pending = await c.store.get_pending()
	check(pending.ok and data_size(pending) == 0, "the unreadable list was deleted")
	done()


func test_conflict_on_a_resent_change_stays_pending() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	await c.store.purchase("potion_small", "COINS", 20)
	t.clear()
	# The API is still applying the earlier send with this key: a resend is refused with idempotency_conflict.
	t.on(PURCHASE, 409, {"error": "idempotency_conflict", "message": "In use."})
	var resumed: SVResult = await c.store.resume_pending(func(_change, _error): check(false, "not a refusal"))
	check(resumed.ok and data_size(resumed) == 0, "nothing finished yet")
	var pending: SVResult = await c.store.get_pending()
	check_eq(data_size(pending), 1, "the change stays pending")
	# A first send answered idempotency_conflict (a key the game reused for another change) is a refusal.
	t.clear()
	t.on(PURCHASE, 409, {"error": "idempotency_conflict", "message": "Used for another request."})
	var r: SVResult = await c.store.purchase("sword_basic", "COINS", 250, 1, "reused-key")
	check_error(r, "idempotency_conflict", 409, "refused")
	pending = await c.store.get_pending()
	check_eq(data_size(pending), 1, "only the earlier change is pending")
	done()


## The kept list (all players), straight from storage.
func _kept(f) -> Array:
	var parsed := Util.parse_json(f["storage"].value_ending("pending_store_changes"))
	if not parsed[0] or typeof(parsed[1]) != TYPE_ARRAY:
		return []
	return parsed[1]


func _kept_for(f, player: String) -> Array:
	var out := []
	for change in _kept(f):
		if Util.str_of(change, "player_id") == player:
			out.append(change)
	return out


func test_resume_stops_when_another_player_signs_in() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	await c.store.purchase("potion_small", "COINS", 20)
	await c.store.purchase("sword_basic", "COINS", 250)
	check_eq(_kept_for(f, "p-1").size(), 2, "two kept for p-1")
	t.clear()
	t.on(PURCHASE, 201, _txn())
	t.route_frames = {PURCHASE: 6}
	var results := []
	var resume := func(): results.append(await c.store.resume_pending())
	resume.call()
	check(await wait_until(func(): return t.count(PURCHASE) == 1), "the first change is out (as p-1)")
	# Player p-2 signs in while p-1's first change waits for its answer.
	await sign_in_email(c, t, clock, "p-2")
	check(await wait_until(func(): return results.size() == 1), "resume answered")
	check_eq(t.count(PURCHASE), 1, "p-1's second change was NOT sent with p-2's token")
	check_eq(_kept_for(f, "p-1").size(), 1, "it stays pending for p-1")
	check_eq(_kept_for(f, "p-2").size(), 0, "nothing was made for p-2")
	done()


func test_a_change_is_sent_only_as_its_player() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	var spec := {"method": "GET", "path": "/store/me", "safe": true, "expected_player": "P-1"}
	var r: SVResult = await c.auth._send_as_player(spec)
	check_error(r, SVError.PLAYER_CHANGED, 0, "ids compare case-sensitively: P-1 is not p-1")
	check_eq(t.count("GET /store/me"), 0, "nothing sent")
	done()


func test_the_same_key_of_two_players_stays_apart() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	await c.store.purchase("potion_small", "COINS", 20, 1, "shared-key")
	await sign_in_email(c, t, clock, "p-2")
	await c.store.purchase("potion_small", "COINS", 20, 1, "shared-key")
	check_eq(_kept(f).size(), 2, "one change per player, same key")
	t.clear()
	t.on(PURCHASE, 201, _txn())
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20, 1, "shared-key")
	check_ok(r, "p-2's change answered")
	check_eq(_kept_for(f, "p-2").size(), 0, "p-2's change left the list")
	check_eq(_kept_for(f, "p-1").size(), 1, "p-1's change with the same key stays")
	var discarded: SVResult = await c.store.discard_pending("shared-key")
	check(discarded.ok, "discard as p-2")
	check_eq(_kept_for(f, "p-1").size(), 1, "discarding as p-2 leaves p-1's change")
	done()


func test_resume_skips_a_change_finished_meanwhile() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	await c.store.purchase("potion_small", "COINS", 20)
	var second: SVResult = await c.store.purchase("sword_basic", "COINS", 250)
	t.clear()
	t.on(PURCHASE, 201, _txn())
	t.route_frames = {PURCHASE: 4}
	var results := []
	var resume := func(): results.append(await c.store.resume_pending())
	resume.call()
	check(await wait_until(func(): return t.count(PURCHASE) == 1), "the first change is out")
	# The game gives up on the second change while the first one is being sent.
	await c.store.discard_pending(second.idempotency_key)
	check(await wait_until(func(): return results.size() == 1), "resume answered")
	check_eq(t.count(PURCHASE), 1, "the discarded change was not sent")
	check_eq(_kept(f).size(), 0, "nothing left")
	done()


func test_attempts_count_both_sends_around_a_renewal() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on(PURCHASE, 401, {"error": "token_expired", "message": "Token expired"})
	# The API is still applying the first send when the resend arrives.
	t.on(PURCHASE, 409, {"error": "idempotency_conflict", "message": "In use."})
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	check_error(r, "idempotency_conflict", 409, "the resend's answer")
	check_eq(r.attempts, 2, "both sends counted")
	check_eq(_kept_for(f, "p-1").size(), 1, "the change stays pending: it may still be applied")
	done()


func test_failed_change_names_its_key_and_a_retry_with_it_is_the_same_change() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "timeout")
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20, 2)
	check_error(r, SVError.TIMEOUT, 0, "no answer")
	check_eq(r.error.idempotency_key.length(), 32, "the error names the key")
	check_eq(r.error.idempotency_key, r.idempotency_key, "the same key on the result")
	var first_body := ""
	for request in t.sent(PURCHASE):
		first_body = str(request["body"])
	t.clear()
	t.on(PURCHASE, 200, _txn(true))
	# A "Retry" button: the same purchase with the same key.
	var again: SVResult = await c.store.purchase("potion_small", "COINS", 20, 2, r.error.idempotency_key)
	check_ok(again, "retried")
	var sent: Array = t.sent(PURCHASE)
	if check_eq(sent.size(), 1, "sent once"):
		check_eq(FakeTransport.header(sent[0], "Idempotency-Key"), r.error.idempotency_key, "the same key")
		check_eq(str(sent[0]["body"]), first_body, "byte-identical body")
	check_eq(_kept_for(f, "p-1").size(), 0, "one kept change, now finished")
	done()


func test_the_same_change_twice_at_once_is_sent_once() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on(PURCHASE, 201, _txn())
	t.route_frames = {PURCHASE: 4}
	var results := []
	var buy := func(): results.append(await c.store.purchase("potion_small", "COINS", 20, 1, "one-key"))
	buy.call()
	buy.call()  # a double tap: the same change while the first send is out
	check(await wait_until(func(): return results.size() == 2), "both answered")
	check_eq(t.count(PURCHASE), 1, "sent once")
	for r in results:
		check_ok(r, "each caller gets the answer")
	check_eq(_kept(f).size(), 0, "nothing left")
	done()


func test_a_retry_while_resume_sends_it_joins_that_send() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	var failed: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	var key := failed.idempotency_key
	t.clear()
	t.on(PURCHASE, 200, _txn(true))
	t.route_frames = {PURCHASE: 4}
	var results := []
	var resume := func(): results.append(await c.store.resume_pending())
	resume.call()
	check(await wait_until(func(): return t.count(PURCHASE) == 1), "resume is sending it")
	var retry: SVResult = await c.store.purchase("potion_small", "COINS", 20, 1, key)
	check_ok(retry, "the Retry got the same answer")
	check(await wait_until(func(): return results.size() == 1), "resume answered")
	check_eq(t.count(PURCHASE), 1, "never sent twice at once")
	check_eq(_kept(f).size(), 0, "finished")
	done()


func test_a_different_change_with_a_key_in_use_is_refused_locally() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.fail(PURCHASE, "network")
	var failed: SVResult = await c.store.purchase("potion_small", "COINS", 20, 1, "busy-key")
	check_error(failed, SVError.NETWORK_ERROR, 0, "kept unanswered")
	var sent_before: int = t.count(PURCHASE)
	# The game reuses the key for another change while the first one is still unanswered.
	var other: SVResult = await c.store.purchase("sword_basic", "COINS", 250, 1, "busy-key")
	if check_error(other, "change_in_progress", 0, "refused locally"):
		check(not other.error.outcome_unknown, "nothing was sent for it: known not applied")
		check(not other.error.pending, "and not kept")
		check_eq(other.error.idempotency_key, "busy-key", "names the key")
	check_eq(t.count(PURCHASE), sent_before, "nothing sent")
	var kept := _kept_for(f, "p-1")
	if check_eq(kept.size(), 1, "the kept change is untouched"):
		check(str(kept[0]["body"]).contains("potion_small"), "still the first change")
	# While it is being sent, a different change with that key is refused the same way.
	t.clear()
	t.on(PURCHASE, 201, _txn())
	t.route_frames = {PURCHASE: 4}
	var results := []
	var resume := func(): results.append(await c.store.resume_pending())
	resume.call()
	check(await wait_until(func(): return t.count(PURCHASE) == 1), "resume is sending it")
	other = await c.store.purchase("sword_basic", "COINS", 250, 1, "busy-key")
	check_error(other, "change_in_progress", 0, "refused while in flight")
	check(await wait_until(func(): return results.size() == 1), "resume answered")
	check_eq(t.count(PURCHASE), 1, "only the first change was sent")
	done()


func test_resume_inside_reauthenticate_does_not_wait_for_itself() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	await c.auth.sign_in_with_steam("deadbeef")
	t.fail(PURCHASE, "network")
	await c.store.purchase("potion_small", "COINS", 20)
	t.clear()
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	t.on(PURCHASE, 401, {"error": "token_expired", "message": "Token expired"})
	t.on(PURCHASE, 200, _txn(true))
	var inner := []
	# The README's advice: after signing in again, resume. Here it runs inside reauthenticate, during a resume.
	c.auth.reauthenticate = func(_info):
		inner.append(await c.store.resume_pending())
		var again: SVResult = await c.auth.sign_in_with_steam("beefdead")
		return again.ok
	var results := []
	var resume := func(): results.append(await c.store.resume_pending())
	resume.call()
	check(await wait_until(func(): return results.size() == 1, 300), "the resume finished (no deadlock)")
	if results.size() == 1:
		check(results[0].ok and data_size(results[0]) == 1, "the kept purchase was finished")
	if check_eq(inner.size(), 1, "the inner resume returned"):
		check(inner[0].ok and data_size(inner[0]) == 0, "at once, with nothing (the running resume finishes it)")
	check_eq(_kept(f).size(), 0, "nothing left")
	done()


func test_errors_say_whether_the_change_is_kept() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	for status in [408, 429, 503]:
		t.clear()
		t.on(PURCHASE, status, {"error": "busy", "message": "Busy."}, {"Retry-After": "60"})
		var r: SVResult = await c.store.purchase("potion_small", "COINS", 20)
		if check(not r.ok, "%d fails" % status):
			check(r.error.pending, "%d: still kept (offer Finish, not Buy)" % status)
			check(not r.error.outcome_unknown, "%d proves nothing was applied" % status)
			check_eq(r.error.idempotency_key, r.idempotency_key, "%d: the key" % status)
			await c.store.discard_pending(r.error.idempotency_key)
	t.clear()
	t.fail(PURCHASE, "network")
	var lost: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	if check(not lost.ok, "no answer"):
		check(lost.error.pending and lost.error.outcome_unknown, "kept, outcome unknown")
		await c.store.discard_pending(lost.error.idempotency_key)
	t.clear()
	t.on(PURCHASE, 409, {"error": "insufficient_funds", "message": "Not enough."})
	var refused: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	if check(not refused.ok, "refused"):
		check(not refused.error.pending and not refused.error.outcome_unknown, "a refusal is not kept")
	# A change that storage could not keep is not pending, even without an answer.
	f["storage"].fail_writes = true
	t.clear()
	t.fail(PURCHASE, "network")
	var unkept: SVResult = await c.store.purchase("potion_small", "COINS", 20)
	if check(not unkept.ok, "no answer"):
		check(not unkept.error.pending, "not kept: storage failed")
		check(unkept.error.outcome_unknown, "outcome unknown")
	f["storage"].fail_writes = false
	check_eq(_kept(f).size(), 0, "nothing kept")
	done()
