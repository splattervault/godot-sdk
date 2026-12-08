extends "res://test/support/test_case.gd"
## Error mapping: answer shapes, Retry-After, SDK codes, transient statuses; JSON and date helpers.


func test_studio_error_body() -> void:
	var body := JSON.stringify({"error": "version_conflict", "message": "Someone changed it.", "details": [{"store": "player", "key": "a", "version": 3.0}]})
	var e = Pipeline.error_from_response(409, {}, body, 0.0)
	check_eq(e.status, 409, "status")
	check_eq(e.code, "version_conflict", "code")
	check_eq(e.message, "Someone changed it.", "message")
	check_eq(typeof(e.details), TYPE_ARRAY, "details is an Array")
	if typeof(e.details) == TYPE_ARRAY and e.details.size() == 1:
		check_eq(typeof(e.details[0]["version"]), TYPE_INT, "whole JSON numbers come back as int")
		check_eq(e.details[0]["version"], 3, "details version")
	check(e.is_code("version_conflict"), "is_code")
	check(not e.is_transient(), "a 409 is not transient")
	check_eq(e.retry_after, -1.0, "no Retry-After")
	done()


func test_slow_down_interval_is_read() -> void:
	# Sign in with SplatterVault's slow_down names the new interval next to error and message (an older form: in
	# details); every other answer has none.
	var e = Pipeline.error_from_response(400, {}, JSON.stringify({"error": "slow_down", "message": "m", "interval": 15}), 0.0)
	check_eq(e.interval, 15.0, "top-level interval")
	e = Pipeline.error_from_response(400, {}, JSON.stringify({"error": "slow_down", "message": "m", "details": {"interval": 20}}), 0.0)
	check_eq(e.interval, 20.0, "interval in details")
	e = Pipeline.error_from_response(400, {}, JSON.stringify({"error": "slow_down", "message": "m", "interval": "soon"}), 0.0)
	check_eq(e.interval, -1.0, "not a number: none")
	e = Pipeline.error_from_response(400, {}, JSON.stringify({"error": "authorization_pending", "message": "m"}), 0.0)
	check_eq(e.interval, -1.0, "none named")
	check_eq(SVError.new(0, "x", "").interval, -1.0, "an SDK error has none")
	done()


func test_framework_error_body_has_no_code() -> void:
	var body := JSON.stringify({"name": "NOT_FOUND", "message": "Resource \"/rest/x\" not found", "status": 404, "errors": []})
	var e = Pipeline.error_from_response(404, {}, body, 0.0)
	check_eq(e.code, "", "no error code")
	check_eq(e.error_name, "NOT_FOUND", "error_name")
	check_eq(typeof(e.errors), TYPE_ARRAY, "errors kept")
	check(not e.message.is_empty(), "message kept")
	done()


func test_redirects_are_refused_and_never_followed() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	t.on("GET /player-data/games/42/public", 302, "", {"Location": "https://elsewhere.example/steal"})
	var r: SVResult = await c.player_data.get_public()
	check_error(r, SVError.REDIRECT_REFUSED, 302, "a 302 is refused")
	check_eq(t.count("GET /player-data/games/42/public"), 1, "never repeated")
	t.clear()
	t.fail("GET /player-data/games/42/public", "redirect")
	r = await c.player_data.get_public()
	check_error(r, SVError.REDIRECT_REFUSED, 0, "a redirect HTTPRequest stopped at is refused")
	check_eq(t.count("GET /player-data/games/42/public"), 1, "never repeated")
	var mapped := HttpTransport.response_from(HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED, 301, PackedStringArray(), PackedByteArray())
	check_eq(mapped["failure"], "redirect", "RESULT_REDIRECT_LIMIT_REACHED is a refused redirect")
	check_eq(mapped["status"], 301, "with its status")
	var timeout := HttpTransport.response_from(HTTPRequest.RESULT_TIMEOUT, 0, PackedStringArray(), PackedByteArray())
	check_eq(timeout["failure"], "timeout", "RESULT_TIMEOUT")
	var answered := HttpTransport.response_from(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(["ETag: W/\"x\""]), "{}".to_utf8_buffer())
	check(answered["status"] == 200 and answered["failure"] == "" and answered["headers"].get("etag") == "W/\"x\"", "a success")
	check_eq(HttpTransport.new().max_redirects, 0, "the transport never follows redirects")
	done()


func test_non_json_body_is_never_quoted() -> void:
	var e = Pipeline.error_from_response(502, {}, "<html>Bad gateway token=abc</html>", 0.0)
	check_eq(e.code, "", "no code")
	check_eq(e.message, "HTTP 502", "default message")
	check(not e.message.contains("abc"), "the body is not quoted")
	check(e.is_transient(), "a 502 is transient")
	done()


func test_retry_after_seconds_and_dates() -> void:
	check_eq(Pipeline.parse_retry_after("3", 0.0), 3.0, "seconds")
	check_eq(Pipeline.parse_retry_after(" 0 ", 0.0), 0.0, "zero")
	check_eq(Pipeline.parse_retry_after("-4", 0.0), -1.0, "negative is ignored")
	check_eq(Pipeline.parse_retry_after("soon", 0.0), -1.0, "garbage is ignored")
	check_eq(Pipeline.parse_retry_after("", 0.0), -1.0, "absent")
	check_eq(Pipeline.parse_retry_after("999999", 0.0), 86400.0, "capped at a day")
	var at := Util.parse_http_date("Sun, 15 Nov 2026 01:20:00 GMT")
	check(at > 0.0, "HTTP date parses")
	check_eq(Pipeline.parse_retry_after("Sun, 15 Nov 2026 01:20:00 GMT", at - 5.0), 5.0, "HTTP date in 5 s")
	check_eq(Pipeline.parse_retry_after("Sun, 15 Nov 2026 01:20:00 GMT", at + 5.0), 0.0, "HTTP date in the past")
	var e = Pipeline.error_from_response(429, {"retry-after": "7"}, JSON.stringify({"error": "rate_limited", "message": "Slow down."}), 0.0)
	check_eq(e.retry_after, 7.0, "error carries Retry-After")
	check(e.has_retry_after(), "has_retry_after")
	done()


func test_transient_statuses() -> void:
	# The cross-SDK rule: no answer, 408, 429, 500, 502, 503, 504.
	for status in [408, 429, 500, 502, 503, 504]:
		check(SVError.new(status, "x", "").is_transient(), "%d is transient" % status)
	for status in [301, 302, 304, 400, 401, 403, 404, 409, 413, 422, 501]:
		check(not SVError.new(status, "x", "").is_transient(), "%d is not transient" % status)
	for status in [408, 429, 503]:
		check(SVError.is_proven_unapplied_status(status), "%d proves nothing was applied" % status)
	for status in [0, 500, 502, 504]:
		check(not SVError.is_proven_unapplied_status(status), "%d does not prove it" % status)
	check(SVError.new(0, SVError.NETWORK_ERROR, "").is_transient(), "network error is transient")
	check(SVError.new(0, SVError.TIMEOUT, "").is_network_error(), "timeout is a network error")
	check(not SVError.new(0, SVError.NOT_SIGNED_IN, "").is_transient(), "not_signed_in is not transient")
	done()


func test_transport_failures_become_sdk_codes() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	t.fail("GET /player-data/games/42/public", "timeout")
	var r: SVResult = await c.player_data.get_public()
	check_error(r, SVError.TIMEOUT, 0, "timeout")
	t.clear()
	t.fail("GET /player-data/games/42/public", "network")
	r = await c.player_data.get_public()
	check_error(r, SVError.NETWORK_ERROR, 0, "network")
	done()


func test_unreadable_success_body_is_invalid_response() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	t.on("GET /player-data/games/42/public", 200, "not json {")
	var r: SVResult = await c.player_data.get_public()
	check_error(r, SVError.INVALID_RESPONSE, 200, "invalid_response keeps the status")
	done()


func test_calls_before_configure_fail_cleanly() -> void:
	var c: Client = Client.new()
	tree.root.add_child(c)
	_clients.append(c)
	var r: SVResult = await c.auth.get_me()
	check_error(r, SVError.NOT_CONFIGURED, 0, "get_me before configure")
	r = await c.store.get_catalog()
	check_error(r, SVError.NOT_CONFIGURED, 0, "catalog before configure")
	check(not c.auth.is_signed_in(), "nobody signed in")
	done()


func test_player_routes_need_a_player() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	var r: SVResult = await c.store.get_mine()
	check_error(r, SVError.NOT_SIGNED_IN, 0, "store.get_mine without a player")
	check_eq(t.requests.size(), 0, "nothing was sent")
	done()


func test_json_numbers_and_dates() -> void:
	var parsed := Util.parse_json("{\"a\": 1, \"b\": 1.5, \"c\": [2, {\"d\": 3}], \"e\": 9007199254740993}")
	check(parsed[0], "parses")
	var v: Dictionary = parsed[1]
	check_eq(typeof(v["a"]), TYPE_INT, "1 is an int")
	check_eq(typeof(v["b"]), TYPE_FLOAT, "1.5 stays a float")
	check_eq(typeof(v["c"][0]), TYPE_INT, "nested int")
	check_eq(typeof(v["c"][1]["d"]), TYPE_INT, "nested dict int")
	check_eq(typeof(v["e"]), TYPE_FLOAT, "beyond 2^53 stays a float")
	var noon := Time.get_unix_time_from_datetime_dict({"year": 2026, "month": 11, "day": 15, "hour": 2, "minute": 20, "second": 0})
	check_eq(Util.parse_iso8601("2026-11-15T02:20:00.000Z"), float(noon), "ISO 8601 with Z")
	check_eq(Util.parse_iso8601("2026-11-15T03:20:00+01:00"), float(noon), "ISO 8601 with an offset")
	check_eq(Util.parse_iso8601("2026-11-15T02:20:00.500Z"), float(noon) + 0.5, "fractions")
	check_eq(Util.parse_iso8601("yesterday"), -1.0, "garbage")
	check_eq(Util.iso8601(float(noon)), "2026-11-15T02:20:00Z", "back to ISO 8601")
	var token := Jwt.make({"sub": "p-1", "iat": 100, "exp": 400, "amr": ["steam"]})
	var claims := Util.jwt_claims(token)
	check_eq(Util.str_of(claims, "sub"), "p-1", "jwt sub")
	check_eq(claims.get("exp"), 400, "jwt exp")
	check(Util.jwt_claims("not-a-jwt").is_empty(), "not a jwt")
	done()
