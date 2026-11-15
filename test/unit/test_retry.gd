extends "res://test/support/test_case.gd"
## The retry rules, with a fake clock (no real waiting): which requests are repeated, how long the SDK waits, and
## that a store change keeps its Idempotency-Key and exact body on every repeat.

const ROUTE := "GET /player-data/games/42/public"


func _pipeline(transport, clock, max_attempts: int = 3):
	var policy := RetryPolicy.new()
	policy.jitter = 0.0
	policy.max_attempts = max_attempts
	var p := Pipeline.new()
	p.base_url = FakeTransport.BASE
	p.transport = transport
	p.clock = clock
	p.retry = policy
	return p


func _public_read_spec() -> Dictionary:
	return {"method": "GET", "path": "/player-data/games/42/public", "safe": true}


func test_503_then_success_waits_the_backoff() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	t.on(ROUTE, 503, {"error": "data_busy", "message": "Busy."})
	t.on(ROUTE, 200, {"data": {}})
	var r: SVResult = await _pipeline(t, clock).send(_public_read_spec(), "")
	check_ok(r, "second send succeeds")
	check_eq(t.count(ROUTE), 2, "two sends")
	check_eq(clock.delays, [0.5], "waited the first backoff")
	done()


func test_retry_after_is_honoured() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	t.on(ROUTE, 503, {"error": "data_busy", "message": "Busy."}, {"Retry-After": "2"})
	t.on(ROUTE, 200, {"data": {}})
	var r: SVResult = await _pipeline(t, clock).send(_public_read_spec(), "")
	check_ok(r, "succeeds after the wait")
	check_eq(clock.delays, [2.0], "waited Retry-After")
	done()


func test_retry_after_as_http_date() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	clock.wall = Util.parse_http_date("Sun, 15 Nov 2026 01:20:00 GMT") - 3.0
	t.on(ROUTE, 429, {"error": "rate_limited", "message": "Slow down."}, {"Retry-After": "Sun, 15 Nov 2026 01:20:00 GMT"})
	t.on(ROUTE, 200, {"data": {}})
	var r: SVResult = await _pipeline(t, clock).send(_public_read_spec(), "")
	check_ok(r, "succeeds after the date")
	check_eq(clock.delays, [3.0], "waited until the date")
	done()


func test_long_retry_after_is_not_waited_out() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	t.on(ROUTE, 429, {"error": "rate_limited", "message": "Slow down."}, {"Retry-After": "30"})
	var r: SVResult = await _pipeline(t, clock).send(_public_read_spec(), "")
	check_error(r, "rate_limited", 429, "gives up")
	check_eq(r.error.retry_after, 30.0, "the error carries Retry-After for the game")
	check_eq(t.count(ROUTE), 1, "sent once")
	check_eq(clock.delays, [], "no wait")
	done()


func test_attempts_are_capped_and_backoff_doubles() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	t.on(ROUTE, 503, {"error": "data_busy", "message": "Busy."})
	var r: SVResult = await _pipeline(t, clock, 4).send(_public_read_spec(), "")
	check_error(r, "data_busy", 503, "gives up after the last attempt")
	check_eq(t.count(ROUTE), 4, "max_attempts sends")
	check_eq(clock.delays, [0.5, 1.0, 2.0], "doubling backoff")
	done()


func test_transient_statuses_are_repeated() -> void:
	for status in [408, 429, 500, 502, 503, 504]:
		var t := FakeTransport.new()
		var clock := FakeClock.new()
		t.on(ROUTE, status, {"error": "x", "message": "Busy."})
		t.on(ROUTE, 200, {"data": {}})
		var r: SVResult = await _pipeline(t, clock).send(_public_read_spec(), "")
		check(r.ok, "%d then 200 succeeds" % status)
		check_eq(t.count(ROUTE), 2, "%d is sent again" % status)
	done()


func test_other_statuses_are_never_repeated() -> void:
	for status in [301, 302, 400, 401, 403, 404, 409, 501]:
		var t := FakeTransport.new()
		var clock := FakeClock.new()
		t.on(ROUTE, status, {"error": "x", "message": "No."})
		var r: SVResult = await _pipeline(t, clock).send(_public_read_spec(), "")
		check(not r.ok, "%d fails" % status)
		check_eq(t.count(ROUTE), 1, "%d is sent once" % status)
	done()


func test_network_failures_are_repeated_for_safe_calls() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	t.fail(ROUTE, "network")
	t.fail(ROUTE, "timeout")
	t.on(ROUTE, 200, {"data": {}})
	var r: SVResult = await _pipeline(t, clock).send(_public_read_spec(), "")
	check_ok(r, "third send succeeds")
	check_eq(t.count(ROUTE), 3, "three sends")
	done()


func test_unsafe_calls_are_never_repeated() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	t.on("POST /player-auth/device/new", 503, {"error": "player_sign_in_disabled", "message": "Off."})
	var spec := {"method": "POST", "path": "/player-auth/device/new", "body": {"gameId": 42}, "safe": false}
	var r: SVResult = await _pipeline(t, clock).send(spec, "")
	check_error(r, "player_sign_in_disabled", 503, "fails at once")
	check_eq(t.count("POST /player-auth/device/new"), 1, "sent once")
	t.clear()
	t.fail("POST /player-auth/device/new", "network")
	r = await _pipeline(t, clock).send(spec, "")
	check_error(r, SVError.NETWORK_ERROR, 0, "network error at once")
	check_eq(t.count("POST /player-auth/device/new"), 1, "a sign-in is never resent")
	done()


func test_retry_window_stops_resends() -> void:
	var t := FakeTransport.new()
	var clock := FakeClock.new()
	t.on("POST /player-auth/refresh", 503, {"error": "player_sign_in_disabled", "message": "Off."}, {"Retry-After": "10"})
	var spec := {"method": "POST", "path": "/player-auth/refresh", "body": {"refreshToken": "svpr1_x"}, "safe": true, "retry_window": 25.0}
	var r: SVResult = await _pipeline(t, clock, 10).send(spec, "")
	check(not r.ok, "gives up")
	# Sends at 0 s and 10 s and 20 s; a fourth at 30 s would be outside the 25 s window.
	check_eq(t.count("POST /player-auth/refresh"), 3, "three sends inside the window")
	check_eq(clock.delays, [10.0, 10.0], "two waits")
	done()


func test_backoff_and_jitter() -> void:
	var policy := RetryPolicy.new()
	policy.jitter = 0.0
	check_eq(policy.backoff(1), 0.5, "1st")
	check_eq(policy.backoff(2), 1.0, "2nd")
	check_eq(policy.backoff(3), 2.0, "3rd")
	check_eq(policy.backoff(4), 4.0, "4th")
	check_eq(policy.backoff(6), 4.0, "capped")
	policy.jitter = 1.0
	policy.rng.seed = 1234
	for attempt in [1, 2, 3, 4]:
		var full := minf(0.5 * pow(2.0, float(attempt - 1)), 4.0)
		var wait := policy.backoff(attempt)
		check(wait >= full / 2.0 - 0.0001 and wait <= full + 0.0001, "jittered wait %f within [%f, %f]" % [wait, full / 2.0, full])
	check_eq(policy.retry_delay(SVError.new(400, "bad_request", ""), 1), -1.0, "4xx never")
	check_eq(policy.retry_delay(SVError.new(503, "x", "", 1.5), 1), 1.5, "Retry-After as is")
	check_eq(policy.retry_delay(SVError.new(503, "x", ""), 3), -1.0, "last attempt")
	done()


func test_purchase_resends_keep_key_and_body() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock)
	t.on("POST /store/me/purchases", 503, {"error": "internal_busy", "message": "Busy."})
	t.fail("POST /store/me/purchases", "network")
	t.on("POST /store/me/purchases", 201, {"txn": {"id": "t1", "kind": "purchase"}, "changes": [], "balances": [], "items": [], "shortfall": [], "replayed": false})
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20, 2)
	check_ok(r, "purchase succeeds on the third send")
	var sends: Array = t.sent("POST /store/me/purchases")
	check_eq(sends.size(), 3, "three sends")
	if sends.size() == 3:
		var key := FakeTransport.header(sends[0], "Idempotency-Key")
		check_eq(key.length(), 32, "a 32-character key")
		check(FakeTransport.header(sends[1], "Idempotency-Key") == key and FakeTransport.header(sends[2], "Idempotency-Key") == key, "the same key on every send")
		check(str(sends[1]["body"]) == str(sends[0]["body"]) and str(sends[2]["body"]) == str(sends[0]["body"]), "the same body on every send")
		check_eq(r.idempotency_key, key, "the result names the key")
	done()


func test_data_write_is_repeated_only_with_if_version() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock)
	t.on("PATCH /player-data/me", 503, {"error": "data_busy", "message": "Busy."}, {"Retry-After": "1"})
	var r: SVResult = await c.player_data.write(c.player_data.ops().set_key("a", 1).set_key("b", 2, 0))
	check_error(r, "data_busy", 503, "a write without if_version on every op fails at once")
	check_eq(t.count("PATCH /player-data/me"), 1, "sent once")
	t.clear()
	t.on("PATCH /player-data/me", 503, {"error": "data_busy", "message": "Busy."}, {"Retry-After": "1"})
	t.on("PATCH /player-data/me", 200, {"results": [{"store": "player", "key": "a", "version": 1}]})
	r = await c.player_data.write(c.player_data.ops().set_key("a", 1, 0))
	check_ok(r, "an all-if_version write is repeated")
	check_eq(t.count("PATCH /player-data/me"), 2, "sent twice")
	done()


func test_meta_purchase_sync_is_never_repeated() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock)
	t.on("POST /store/me/platform-purchases/meta", 503, {"error": "provider_unavailable", "message": "Meta is down."})
	var r: SVResult = await c.store.sync_meta_purchases()
	check(not r.ok, "fails")
	check_eq(t.count("POST /store/me/platform-purchases/meta"), 1, "sent once")
	done()


func test_if_version_write_outcome_unknown_rule() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock)
	var write := func(): return await c.player_data.write(c.player_data.ops().set_key("a", 1, 0))
	# Answers that prove nothing was applied: sent again.
	for status in [408, 429, 503]:
		t.clear()
		t.on("PATCH /player-data/me", status, {"error": "busy", "message": "Busy."}, {"Retry-After": "1"})
		t.on("PATCH /player-data/me", 200, {"results": [{"store": "player", "key": "a", "version": 1}]})
		var r: SVResult = await write.call()
		check(r.ok, "%d then 200: sent again" % status)
		check_eq(t.count("PATCH /player-data/me"), 2, "%d: two sends" % status)
	# No answer, 500, 502, 504: maybe applied. Not sent again; outcome_unknown.
	for status in [500, 502, 504]:
		t.clear()
		t.on("PATCH /player-data/me", status, {"error": "x", "message": "Failed."})
		var r: SVResult = await write.call()
		if check_error(r, "x", status, "%d fails" % status):
			check(r.error.outcome_unknown, "%d: outcome unknown" % status)
		check_eq(t.count("PATCH /player-data/me"), 1, "%d: sent once" % status)
	for kind in ["network", "timeout"]:
		t.clear()
		t.fail("PATCH /player-data/me", kind)
		var r: SVResult = await write.call()
		if check(not r.ok, kind + " fails"):
			check(r.error.outcome_unknown, kind + ": outcome unknown")
		check_eq(t.count("PATCH /player-data/me"), 1, kind + ": sent once")
	# A version_conflict after a resend: an earlier send may have applied it.
	t.clear()
	t.on("PATCH /player-data/me", 503, {"error": "data_busy", "message": "Busy."}, {"Retry-After": "1"})
	t.on("PATCH /player-data/me", 409, {"error": "version_conflict", "message": "Changed.", "details": [{"store": "player", "key": "a", "version": 1}]})
	var resent: SVResult = await write.call()
	if check_error(resent, "version_conflict", 409, "conflict after a resend"):
		check(resent.error.outcome_unknown, "a conflict after a resend is outcome unknown, never a plain conflict")
	# A write without if_version that gets no answer: also unknown.
	t.clear()
	t.fail("PATCH /player-data/me", "network")
	var plain: SVResult = await c.player_data.write(c.player_data.ops().inc("b", 1))
	if check(not plain.ok, "fails"):
		check(plain.error.outcome_unknown, "no answer: outcome unknown")
	done()
