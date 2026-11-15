extends "res://test/support/test_case.gd"
## Sign-in, renewal (single-flight), sign_in_required, restore and sign-out, against the fake API and clock.


func test_first_launch_makes_one_guest_even_with_two_callers() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	t.frames = 2
	var c = make_client(f)
	t.on("POST /player-auth/device/new", 200, sign_in_body("p-1", clock, "device", 3600.0, {"deviceSecret": "svpd1_one"}))
	t.on("POST /player-auth/device", 200, sign_in_body("p-1", clock, "device"))
	var results := []
	var go := func(): results.append(await c.auth.sign_in_as_guest())
	go.call()
	go.call()
	var finished: bool = await wait_until(func(): return results.size() == 2)
	check(finished, "both callers answered")
	check_eq(t.count("POST /player-auth/device/new"), 1, "ONE guest made")
	check_eq(t.count("POST /player-auth/device"), 0, "no second sign-in")
	for r in results:
		check_ok(r, "each caller got the sign-in")
	check_eq(c.auth.get_player_id(), "p-1", "player id")
	check_eq(c.auth.get_method(), "device", "method")
	done()


func test_next_launch_signs_the_same_guest_in() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	# The next launch: a new node over the same storage.
	var again = make_client(f)
	var r: SVResult = await again.auth.restore()
	check_ok(r, "restore")
	check(r.data == true, "restored")
	check_eq(again.auth.get_player_id(), "p-1", "the same guest")
	check_eq(t.count("POST /player-auth/device/new"), 1, "no new guest")
	check_eq(t.count("POST /player-auth/device"), 1, "signed in with the device secret")
	r = await again.auth.sign_in_as_guest()
	check_ok(r, "sign_in_as_guest on a device with a guest")
	check_eq(t.count("POST /player-auth/device/new"), 1, "still one guest")
	r = await again.auth.create_guest()
	check_error(r, SVError.INVALID_ARGUMENT, 0, "create_guest refuses to replace a guest by default")
	done()


func test_token_is_renewed_before_it_runs_out() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	# 300 s token: renewed 120 s before its end (less 5 s of margin), so from 175 s on.
	await sign_in_guest(c, t, clock, "p-1", 300.0)
	t.on("GET /player-auth/me", 200, profile_body("p-1"))
	clock.advance(100.0)
	var r: SVResult = await c.auth.get_me()
	check_ok(r, "me")
	check_eq(t.count("POST /player-auth/device"), 0, "not renewed early")
	clock.advance(80.0)
	r = await c.auth.get_me()
	check_ok(r, "me after 180 s")
	check_eq(t.count("POST /player-auth/device"), 1, "renewed ahead of expiry with the device secret")
	var me: Array = t.sent("GET /player-auth/me")
	check(me.size() == 2 and FakeTransport.header(me[0], "Authorization") != FakeTransport.header(me[1], "Authorization"), "the new token is used")
	done()


func test_token_expired_is_renewed_once_and_resent() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on("GET /player-auth/me", 401, {"error": "token_expired", "message": "Token expired"})
	t.on("GET /player-auth/me", 200, profile_body("p-1"))
	var r: SVResult = await c.auth.get_me()
	check_ok(r, "me succeeds after renewal")
	check_eq(t.count("GET /player-auth/me"), 2, "sent twice")
	check_eq(t.count("POST /player-auth/device"), 1, "renewed once")
	done()


func test_concurrent_requests_share_one_refresh() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_first")
	t.frames = 3
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-e", clock, "email", 3600.0, {"refreshToken": "svpr1_second", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.on("GET /player-auth/me", 200, profile_body("p-e", ["email"]))
	t.on("GET /store/me", 200, {"player": {"id": "p-e"}, "balances": [], "items": []})
	clock.advance(4000.0)
	var results := []
	var me := func(): results.append(await c.auth.get_me())
	var mine := func(): results.append(await c.store.get_mine())
	me.call()
	mine.call()
	me.call()
	var finished: bool = await wait_until(func(): return results.size() == 3)
	check(finished, "all three answered")
	check_eq(t.count("POST /player-auth/refresh"), 1, "ONE refresh for three requests")
	for r in results:
		check_ok(r, "each request succeeded")
	var refresh: Array = t.sent("POST /player-auth/refresh")
	if refresh.size() == 1:
		check(refresh[0]["json"].get("refreshToken") == "svpr1_first", "the stored refresh token was sent")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_second"), "the new refresh token is saved")
	done()


func test_ended_sign_in_asks_the_game_once_then_sends_nothing() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_old")
	var required := []
	c.auth.sign_in_required.connect(func(info): required.append(info))
	t.on("POST /player-auth/refresh", 401, {"error": "refresh_invalid", "message": "Sign in again."})
	t.on("GET /player-auth/me", 401, {"error": "token_expired", "message": "Token expired"})
	clock.advance(4000.0)
	var r: SVResult = await c.auth.get_me()
	check_error(r, "token_expired", 401, "the request fails")
	check_eq(required.size(), 1, "sign_in_required once")
	if required.size() == 1:
		check_eq(required[0]["reason"], "refresh_invalid", "reason")
		check_eq(required[0]["method"], "email", "method")
	check_eq(f["storage"].value_ending("refresh_token"), "", "the dead refresh token is deleted")
	var sent_before: int = t.requests.size()
	r = await c.auth.get_me()
	check_error(r, "token_expired", 0, "a dead token is not sent again")
	check_eq(t.requests.size(), sent_before, "nothing sent")
	check_eq(required.size(), 1, "not asked twice")
	done()


func test_reauthenticate_signs_in_again_and_resends() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	# Two answers: each Steam sign-in gets its own token.
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	var r: SVResult = await c.auth.sign_in_with_steam("deadbeef")
	check_ok(r, "steam sign-in")
	var asked := []
	c.auth.reauthenticate = func(info):
		asked.append(info)
		var again: SVResult = await c.auth.sign_in_with_steam("beefdead")
		return again.ok
	t.on("GET /player-auth/me", 401, {"error": "token_expired", "message": "Token expired"})
	t.on("GET /player-auth/me", 200, profile_body("p-s", ["steam"]))
	r = await c.auth.get_me()
	check_ok(r, "the request went through with the new token")
	check_eq(asked.size(), 1, "reauthenticate called once")
	check_eq(t.count("POST /player-auth/steam"), 2, "a fresh Steam sign-in")
	if asked.size() == 1:
		check_eq(asked[0]["reason"], "token_expired", "reason")
	done()


func test_token_invalid_ends_the_session() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	var events := []
	c.auth.signed_out.connect(func(): events.append("signed_out"))
	c.auth.sign_in_required.connect(func(info): events.append(info["reason"]))
	t.on("GET /player-auth/me", 401, {"error": "token_invalid", "message": "Not valid."})
	var r: SVResult = await c.auth.get_me()
	check_error(r, "token_invalid", 401, "token_invalid")
	check(not c.auth.is_signed_in(), "signed out")
	check_eq(events, ["signed_out", "token_invalid"], "signals")
	done()


func test_restore_rules() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	# Nothing stored: false.
	var r: SVResult = await c.auth.restore()
	check(r.ok and r.data == false, "nothing to restore")
	# An email sign-in comes back with its refresh token.
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_a")
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-e", clock, "email", 3600.0, {"refreshToken": "svpr1_b", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	var next = make_client(f)
	r = await next.auth.restore()
	check(r.ok and r.data == true, "email restored")
	check_eq(next.auth.get_method(), "email", "as email")
	check_eq(t.count("POST /player-auth/refresh"), 1, "with one refresh")
	# A platform sign-in is never restored by itself (it needs a fresh proof), even with a guest stored.
	await sign_in_guest(next, t, clock, "p-g")
	t.on("POST /player-auth/meta", 200, sign_in_body("p-m", clock, "meta"))
	r = await next.auth.sign_in_with_meta("123", "n")
	check_ok(r, "meta")
	var third = make_client(f)
	r = await third.auth.restore()
	check(r.ok and r.data == false, "meta is not restored")
	var method: SVResult = await third.auth.get_last_sign_in_method()
	check_eq(method.data, "meta", "the game learns to sign in with Meta")
	# Offline is an error, never "signed out".
	r = await next.auth.sign_in_as_guest()
	check_ok(r, "back to the guest")
	t.clear()
	t.fail("POST /player-auth/device", "network")
	var fourth = make_client(f)
	r = await fourth.auth.restore()
	check_error(r, SVError.NETWORK_ERROR, 0, "offline restore is a network error")
	done()


func test_sign_out_ends_the_email_sign_in() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_gone")
	t.on("POST /player-auth/sign-out", 204)
	var signed_out := []
	c.auth.signed_out.connect(func(): signed_out.append(true))
	var r: SVResult = await c.auth.sign_out()
	check_ok(r, "sign_out")
	check(not c.auth.is_signed_in(), "nobody signed in")
	check_eq(signed_out.size(), 1, "signed_out emitted")
	var sent: Array = t.sent("POST /player-auth/sign-out")
	if check_eq(sent.size(), 1, "the server sign-out was sent"):
		check(sent[0]["json"].get("refreshToken") == "svpr1_gone", "with the refresh token")
	check_eq(f["storage"].value_ending("refresh_token"), "", "the refresh token is deleted")
	var next = make_client(f)
	r = await next.auth.restore()
	check(r.ok and r.data == false, "nothing restored after sign-out")
	done()


func test_studio_token_is_checked_first_and_clock_corrected() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	# The API's clock is 1000 s ahead of this device.
	var server_now: float = clock.now() + 1000.0
	var token := Jwt.make({"sub": "p-studio", "iat": int(server_now), "exp": int(server_now + 600.0), "amr": ["studio"]})
	var date := Time.get_datetime_string_from_unix_time(int(server_now))
	t.on("GET /player-auth/me", 401, {"error": "token_invalid", "message": "No."})
	var r: SVResult = await c.auth.sign_in_with_studio_token(token)
	check_error(r, "token_invalid", 401, "a refused token")
	check(not c.auth.is_signed_in(), "nothing changed")
	t.clear()
	t.on("GET /player-auth/me", 200, profile_body("p-studio", ["studio"]), {"Date": _http_date(server_now)})
	r = await c.auth.sign_in_with_studio_token(token)
	check_ok(r, "studio token accepted")
	check(date.length() > 0, "date")
	check_eq(c.auth.get_method(), "studio", "method from amr")
	check_eq(c.auth.get_player_id(), "p-studio", "player")
	var expiry: float = c.auth.get_token_expires_at_unix()
	check(absf(expiry - (clock.now() + 600.0)) < 2.0, "expiry corrected to this device's clock (got %f)" % (expiry - clock.now()))
	var me: Array = t.sent("GET /player-auth/me")
	if me.size() == 1:
		check(FakeTransport.header(me[0], "Authorization") == "Bearer " + token, "checked with that token")
	done()


func test_erase_forgets_this_players_secrets() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on("DELETE /player-auth/me", 204)
	var r: SVResult = await c.auth.erase_me()
	check_ok(r, "erase")
	check(not c.auth.is_signed_in(), "signed out")
	check_eq(f["storage"].value_ending("device_secret"), "", "the guest secret is forgotten")
	var has: SVResult = await c.auth.has_guest_on_device()
	check(has.ok and has.data == false, "no guest on the device")
	var next = make_client(f)
	r = await next.auth.restore()
	check(r.ok and r.data == false, "nothing restored")
	done()


func test_unlink_device_forgets_the_secret_and_remove_email_falls_back() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on("DELETE /player-auth/link/device", 200, profile_body("p-1", ["email"]))
	var r: SVResult = await c.auth.unlink("device")
	check_ok(r, "unlink device")
	check_eq(f["storage"].value_ending("device_secret"), "", "the secret is forgotten")
	r = await c.auth.unlink("email")
	check_error(r, SVError.INVALID_ARGUMENT, 0, "email has its own call")
	t.on("POST /player-auth/link/email/remove", 404, {"name": "NOT_FOUND", "message": "Resource not found", "status": 404, "errors": []})
	t.on("DELETE /player-auth/link/email", 200, profile_body("p-1", ["device"]))
	r = await c.auth.remove_email("hunter2hunter2")
	check_ok(r, "remove_email through the older route")
	var old: Array = t.sent("DELETE /player-auth/link/email")
	if check_eq(old.size(), 1, "the older form was sent once"):
		check(old[0]["json"].has("currentPassword"), "with the same body")
	done()


func test_change_password_keeps_this_device_signed_in() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_before")
	t.on("PUT /player-auth/me/password", 200, {"refreshToken": "svpr1_after", "refreshExpiresAt": "2027-01-01T00:00:00Z"})
	var r: SVResult = await c.auth.change_password("old password", "new password!")
	check_ok(r, "change_password")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_after"), "the new refresh token is saved")
	check_eq(t.count("POST /player-auth/refresh"), 0, "no refresh needed")
	done()


func test_email_code_flow_and_profile_updates() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on("POST /player-auth/email/code", 202, {"expiresInSeconds": 600, "resendAfterSeconds": 60})
	var r: SVResult = await c.auth.request_email_code("a@example.com")
	if not check_ok(r, "code requested"):
		return
	check_eq(r.data.get("resendAfterSeconds"), 60, "resendAfterSeconds")
	var extra := {"refreshToken": "svpr1_e", "refreshExpiresAt": "2027-01-01T00:00:00Z"}
	var answer := sign_in_body("p-e", clock, "email", 3600.0, extra)
	answer["player"]["newPlayer"] = true
	t.on("POST /player-auth/email/code/verify", 200, answer)
	var seen := []
	c.auth.signed_in.connect(func(result): seen.append(result))
	r = await c.auth.verify_email_code("a@example.com", "12345678", "a new password", "Ada")
	if not check_ok(r, "verified"):
		return
	check(r.data["new_player"], "a new player")
	check(r.data["renewable"], "renewable")
	check_eq(seen.size(), 1, "signed_in emitted")
	var verify: Array = t.sent("POST /player-auth/email/code/verify")
	if verify.size() == 1:
		var body: Dictionary = verify[0]["json"]
		check(body.has("password") and body.get("displayName") == "Ada" and body.get("code") == "12345678", "verify body")
	t.on("GET /player-auth/me", 200, profile_body("p-e", ["email", "steam"]))
	r = await c.auth.get_me()
	check_ok(r, "me")
	check(c.auth.has_identity("steam"), "identities updated from the profile")
	done()


static func _http_date(unix: float) -> String:
	var d := Time.get_datetime_dict_from_unix_time(int(unix))
	var days := ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
	var months := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
	return "%s, %02d %s %04d %02d:%02d:%02d GMT" % [days[int(d["weekday"])], int(d["day"]), months[int(d["month"]) - 1], int(d["year"]), int(d["hour"]), int(d["minute"]), int(d["second"])]


func test_sign_out_during_a_refresh_wins() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_old")
	t.frames = 3
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-e", clock, "email", 3600.0, {"refreshToken": "svpr1_new", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.on("POST /player-auth/sign-out", 204)
	t.on("GET /player-auth/me", 200, profile_body("p-e", ["email"]))
	clock.advance(4000.0)
	var results := []
	var me := func(): results.append(await c.auth.get_me())
	me.call()  # starts a refresh, still waiting for its answer
	check_eq(t.count("POST /player-auth/refresh"), 1, "the refresh is out")
	await c.auth.sign_out()
	check(await wait_until(func(): return results.size() == 1 and t.count("POST /player-auth/sign-out") == 2), "the refresh answered and its new token was ended")
	check(not c.auth.is_signed_in(), "the sign-out stays: the late refresh did not sign the player back in")
	if results.size() == 1:
		check_error(results[0], SVError.NOT_SIGNED_IN, 0, "the waiting request is not sent")
	check_eq(f["storage"].value_ending("refresh_token"), "", "no refresh token kept")
	var ended := []
	for request in t.sent("POST /player-auth/sign-out"):
		ended.append(str(request["json"].get("refreshToken")))
	check(ended.has("svpr1_old") and ended.has("svpr1_new"), "both refresh tokens were ended on the server")
	var next = make_client(f)
	var r: SVResult = await next.auth.restore()
	check(r.ok and r.data == false, "the next launch restores nobody")
	done()


func test_requests_during_reauthenticate_wait_for_it() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	var r: SVResult = await c.auth.sign_in_with_steam("deadbeef")
	check_ok(r, "steam sign-in")
	t.frames = 2
	var asked := []
	c.auth.reauthenticate = func(info):
		asked.append(info)
		var again: SVResult = await c.auth.sign_in_with_steam("beefdead")
		return again.ok
	t.on("GET /player-auth/me", 401, {"error": "token_expired", "message": "Token expired"})
	t.on("GET /player-auth/me", 200, profile_body("p-s", ["steam"]))
	var results := []
	var me := func(): results.append(await c.auth.get_me())
	me.call()
	check(await wait_until(func(): return asked.size() == 1), "reauthenticate was called")
	# A request made while the game signs the player in again waits for it.
	me.call()
	check(await wait_until(func(): return results.size() == 2), "both answered")
	for x in results:
		check_ok(x, "each request went through with the new token")
	check_eq(asked.size(), 1, "reauthenticate called once")
	done()


func test_renewal_never_resends_as_another_player() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on("GET /store/me", 401, {"error": "token_expired", "message": "Token expired"})
	t.on("GET /store/me", 200, {"player": {"id": "p-2"}, "balances": [], "items": []})
	# The guest renewal is slow; an email sign-in of another player finishes first.
	t.route_frames = {"POST /player-auth/device": 12, "POST /player-auth/email/password": 1}
	var results := []
	var mine := func(): results.append(await c.store.get_mine())
	mine.call()
	check(await wait_until(func(): return t.count("POST /player-auth/device") == 1), "the guest renewal is out")
	await sign_in_email(c, t, clock, "p-2")
	check(await wait_until(func(): return results.size() == 1), "the first request answered")
	if results.size() == 1:
		check_error(results[0], SVError.PLAYER_CHANGED, 0, "not resent as the other player")
	check_eq(c.auth.get_player_id(), "p-2", "the newer sign-in stays")
	check_eq(t.count("GET /store/me"), 1, "the request was sent once, as p-1")
	done()


func test_sign_out_during_restore_wins() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	# The next launch: restore() signs the guest in with its device secret, slowly; the game signs out meanwhile.
	var next = make_client(f)
	t.route_frames = {"POST /player-auth/device": 6}
	var results := []
	var restore := func(): results.append(await next.auth.restore())
	restore.call()
	check(await wait_until(func(): return t.count("POST /player-auth/device") == 1), "the restore is out")
	await next.auth.sign_out()
	check(await wait_until(func(): return results.size() == 1), "restore answered")
	check(not next.auth.is_signed_in(), "the late answer did not sign the guest back in")
	if results.size() == 1:
		check(results[0].ok and results[0].data == false, "restore says nobody is signed in")
	var later = make_client(f)
	var r: SVResult = await later.auth.restore()
	check(r.ok and r.data == false, "the sign-out stays on the next launch")
	done()


func test_late_email_restore_answer_is_signed_out_on_the_server() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_a")
	var next = make_client(f)
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-e", clock, "email", 3600.0, {"refreshToken": "svpr1_b", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.on("POST /player-auth/sign-out", 204)
	t.route_frames = {"POST /player-auth/refresh": 6}
	var results := []
	var restore := func(): results.append(await next.auth.restore())
	restore.call()
	check(await wait_until(func(): return t.count("POST /player-auth/refresh") == 1), "the restore's refresh is out")
	# Another player signs in on this device before the answer arrives.
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	var steam: SVResult = await next.auth.sign_in_with_steam("deadbeef")
	check_ok(steam, "steam sign-in")
	check(await wait_until(func(): return results.size() == 1 and t.sent("POST /player-auth/sign-out").size() >= 2), "answered and cleaned up")
	check_eq(next.auth.get_player_id(), "p-s", "the newer sign-in stays")
	var ended := []
	for request in t.sent("POST /player-auth/sign-out"):
		ended.append(str(request["json"].get("refreshToken")))
	check(ended.has("svpr1_b"), "the late answer's refresh token was ended on the server")
	check(not f["storage"].value_ending("refresh_token").contains("svpr1_b"), "and never stored")
	done()


func test_late_401_after_sign_out_asks_nobody() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	var asked := []
	var required := []
	c.auth.reauthenticate = func(info):
		asked.append(info)
		return false
	c.auth.sign_in_required.connect(func(info): required.append(info))
	t.on("GET /store/me", 401, {"error": "token_expired", "message": "Token expired"})
	t.route_frames = {"GET /store/me": 5}
	var results := []
	var mine := func(): results.append(await c.store.get_mine())
	mine.call()
	check(await wait_until(func(): return t.count("GET /store/me") == 1), "the request is out")
	await c.auth.sign_out()
	var device_sign_ins: int = t.count("POST /player-auth/device")
	check(await wait_until(func(): return results.size() == 1), "its 401 came back")
	check(not c.auth.is_signed_in(), "still signed out")
	check_eq(t.count("POST /player-auth/device"), device_sign_ins, "the guest was not signed back in")
	check_eq(asked.size(), 0, "reauthenticate was not called")
	check_eq(required.size(), 0, "no sign_in_required")
	done()


func test_second_refresh_attempt_stops_after_a_newer_sign_in() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_a")
	t.on("POST /player-auth/refresh", 401, {"error": "refresh_invalid", "message": "Sign in again."})
	t.route_frames = {"POST /player-auth/refresh": 5}
	clock.advance(4000.0)
	var results := []
	var me := func(): results.append(await c.auth.get_me())
	me.call()
	check(await wait_until(func(): return t.count("POST /player-auth/refresh") == 1), "the refresh is out")
	# Another player signs in before the refusal arrives.
	t.on("POST /player-auth/email/code/verify", 200, sign_in_body("p-x", clock, "email", 3600.0, {"refreshToken": "svpr1_x", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	var other: SVResult = await c.auth.verify_email_code("x@example.com", "12345678")
	check_ok(other, "p-x signed in")
	check(await wait_until(func(): return results.size() == 1), "the old request answered")
	check_eq(t.count("POST /player-auth/refresh"), 1, "the newer sign-in's refresh token was not spent")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_x"), "nor deleted")
	check_eq(c.auth.get_player_id(), "p-x", "p-x stays signed in")
	done()


func test_a_game_sign_in_drops_a_renewal_that_answers_after_it_started() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1", 300.0)
	t.on("GET /player-auth/me", 200, profile_body("p-1"))
	t.on("POST /player-auth/email/password", 200, sign_in_body("p-e", clock, "email", 3600.0, {"refreshToken": "svpr1_e", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.route_frames = {"POST /player-auth/device": 4, "POST /player-auth/email/password": 8}
	clock.advance(180.0)  # the guest token is due for renewal
	var results := []
	var me := func(): results.append(await c.auth.get_me())
	me.call()
	check(await wait_until(func(): return t.count("POST /player-auth/device") == 1), "the guest renewal is out")
	var seen := []
	c.auth.signed_in.connect(func(result): seen.append(result["method"]))
	var signed: SVResult = await c.auth.sign_in_with_password("e@example.com", "a long password")
	check_ok(signed, "the game's sign-in")
	check(await wait_until(func(): return results.size() == 1), "the request answered")
	check_eq(seen, ["email"], "the renewal that answered during the sign-in was dropped")
	check_eq(c.auth.get_player_id(), "p-e", "the game's sign-in stands")
	done()


func test_erase_keeps_a_player_who_signed_in_during_it() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	t.on("DELETE /player-auth/me", 204)
	t.route_frames = {"DELETE /player-auth/me": 5}
	var results := []
	var erase := func(): results.append(await c.auth.erase_me())
	erase.call()
	check(await wait_until(func(): return t.count("DELETE /player-auth/me") == 1), "the erase is out")
	await sign_in_email(c, t, clock, "p-2", 3600.0, "svpr1_2")
	check(await wait_until(func(): return results.size() == 1), "the erase answered")
	check_eq(c.auth.get_player_id(), "p-2", "p-2 stays signed in")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_2"), "p-2's refresh token is kept")
	check(f["storage"].value_ending("last_sign_in").contains("p-2"), "p-2 is the last sign-in")
	check_eq(f["storage"].value_ending("device_secret"), "", "p-1's guest secret is forgotten")
	done()


func test_password_change_grant_is_not_kept_for_another_player() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_before")
	t.on("PUT /player-auth/me/password", 200, {"refreshToken": "svpr1_grant", "refreshExpiresAt": "2027-01-01T00:00:00Z"})
	t.on("POST /player-auth/sign-out", 204)
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	t.route_frames = {"PUT /player-auth/me/password": 5}
	var results := []
	var change := func(): results.append(await c.auth.change_password("old password", "new password!"))
	change.call()
	check(await wait_until(func(): return t.count("PUT /player-auth/me/password") == 1), "the change is out")
	await c.auth.sign_in_with_steam("deadbeef")
	check(await wait_until(func(): return results.size() == 1), "answered")
	check(not f["storage"].value_ending("refresh_token").contains("svpr1_grant"), "the grant is not stored for p-s")
	var ended := []
	for request in t.sent("POST /player-auth/sign-out"):
		ended.append(str(request["json"].get("refreshToken")))
	check(ended.has("svpr1_grant"), "it was ended on the server")
	check_eq(c.auth.get_player_id(), "p-s", "p-s stays signed in")
	done()


func test_storage_only_calls_answer_at_once() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	var sent: int = t.requests.size()
	# No await needed (and awaiting is harmless): these read storage only.
	var method: SVResult = c.auth.get_last_sign_in_method()
	check(method.ok and method.data == "device", "get_last_sign_in_method without await")
	var awaited: SVResult = await c.auth.get_last_sign_in_method()
	check(awaited.ok and awaited.data == "device", "and with await")
	var has: SVResult = c.auth.has_guest_on_device()
	check(has.ok and has.data == true, "has_guest_on_device without await")
	var pending: SVResult = c.store.get_pending()
	check(pending.ok and data_size(pending) == 0, "get_pending without await")
	check_eq(t.requests.size(), sent, "nothing sent")
	done()
