extends "res://test/support/test_case.gd"
## Sign in with SplatterVault (the device flow): the code handed to the game, polling at the API's interval
## (slow_down, transient failures, Retry-After, the code's end), access_denied, cancel, a newer sign-in, the session
## count, and the refresh token kept, renewed and restored like an email sign-in. Against the fake API and clock.

const START := "POST /player-auth/splattervault/activation"
const POLL := "POST /player-auth/splattervault/activation/poll"
const DEVICE_CODE := "svdc1_AV1Wx5tXaJOXcGeQXOHod6bHnOWqUTxjmoSJGlcPkZw"
const USER_CODE := "BCDF-GHJK"


## A fake clock whose waits take process frames (4 per second waited, at least one), so the test can act while the
## flow waits between polls, and see how soon it notices.
class FrameClock extends "res://test/support/fake_clock.gd":
	func delay(seconds: float) -> void:
		delays.append(seconds)
		var frames := maxi(1, int(seconds * 4.0))
		for _i in frames:
			advance(seconds / float(frames))
			await (Engine.get_main_loop() as SceneTree).process_frame


func _start_body(expires_in: int = 600, interval: int = 5) -> Dictionary:
	return {
		"deviceCode": DEVICE_CODE,
		"userCode": USER_CODE,
		"verificationUri": "https://splattervault.com/activate",
		"verificationUriComplete": "https://splattervault.com/activate?code=" + USER_CODE,
		"expiresIn": expires_in,
		"interval": interval,
	}


func _approved(clock, player_id: String = "p-sv", refresh_token: String = "svpr1_sv-1") -> Dictionary:
	var extra := {"refreshToken": refresh_token, "refreshExpiresAt": Util.iso8601(float(clock.now()) + 2592000.0)}
	return sign_in_body(player_id, clock, "splattervault", 3600.0, extra)


## Not static: Godot 4.2 cannot call a static function from a lambda that uses nothing else of the script.
func _refusal(code: String, extra: Dictionary = {}) -> Dictionary:
	var body := {"error": code, "message": code}
	body.merge(extra, true)
	return body


## Records the monotonic time of every poll, then answers the queued answers in order (the last one repeats).
func _poll_script(t, clock, answers: Array, times: Array) -> void:
	var queue := answers.duplicate()
	t.handle(POLL, func(_request):
		times.append(float(clock.mono_time))
		if queue.size() > 1:
			return queue.pop_front()
		return queue[0])


static func _gaps(times: Array, from: float) -> Array:
	var out := []
	var previous := from
	for x in times:
		out.append(float(x) - previous)
		previous = float(x)
	return out


func test_happy_path_hands_out_the_code_and_signs_in_renewably() -> void:
	var f := fakes()
	var logs := []
	f["logger"] = func(level: String, message: String): logs.append(level + " " + message)
	f["debug_logging"] = true
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	var begun: float = clock.mono_time
	var began_wall: float = clock.now()
	t.on(START, 200, _start_body())
	var times := []
	_poll_script(t, clock, [[400, _refusal("authorization_pending")], [400, _refusal("authorization_pending")], [200, _approved(clock)]], times)
	var codes := []
	var seen := []
	c.auth.signed_in.connect(func(result): seen.append(result))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(info): codes.append(info))
	if not check_ok(r, "signed in"):
		return
	check_eq(r.data["method"], "splattervault", "method")
	check(r.data["renewable"] and r.data["saved_to_device"], "renewable and saved")
	check_eq(c.auth.get_method(), c.auth.SPLATTERVAULT, "get_method")
	check_eq(c.auth.get_player_id(), "p-sv", "player")
	check_eq(seen.size(), 1, "signed_in once")
	if check_eq(codes.size(), 1, "on_code called once"):
		var info: Dictionary = codes[0]
		check_eq(info.get("user_code"), USER_CODE, "user_code")
		check_eq(info.get("verification_uri"), "https://splattervault.com/activate", "verification_uri")
		check_eq(info.get("verification_uri_complete"), "https://splattervault.com/activate?code=" + USER_CODE, "verification_uri_complete")
		check_eq(info.get("expires_in"), 600, "expires_in")
		check_eq(info.get("expires_at"), began_wall + 600.0, "expires_at on this device's clock")
		check_eq(info.get("interval"), 5, "interval")
		check(not JSON.stringify(info).contains("svdc1_"), "the device code is never handed to the game")
	check_eq(_gaps(times, begun), [5.0, 5.0, 5.0], "polled every 5 s")
	var start: Array = t.sent(START)
	if check_eq(start.size(), 1, "one start"):
		check_eq(start[0]["json"].get("gameId"), 42, "start names the game")
		check_eq(FakeTransport.header(start[0], "Authorization"), "", "no credential")
	var polls: Array = t.sent(POLL)
	for p in polls:
		check(p["json"].get("deviceCode") == DEVICE_CODE and p["json"].get("gameId") == 42, "every poll sends the device code and the game")
		check_eq(FakeTransport.header(p, "Authorization"), "", "no credential on a poll")
	var stored: String = f["storage"].value_ending("refresh_token")
	check(stored.contains("svpr1_sv-1") and stored.contains("p-sv"), "the refresh token is stored with its player")
	check(f["storage"].value_ending("last_sign_in").contains("splattervault"), "last sign-in: splattervault")
	for k in f["storage"].keys_ending(""):
		check(not str(f["storage"].value_ending(str(k))).contains("svdc1_"), "the device code is never stored (%s)" % str(k))
	for line in logs:
		check(not str(line).contains("svdc1_"), "the device code is never logged")
	var method: SVResult = c.auth.get_last_sign_in_method()
	check_eq(method.data, "splattervault", "get_last_sign_in_method")
	done()


func test_slow_down_adds_five_seconds_or_the_longer_interval_the_api_names() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	var begun: float = clock.mono_time
	t.on(START, 200, _start_body())
	var times := []
	_poll_script(t, clock, [
		[400, _refusal("authorization_pending")],
		[400, _refusal("slow_down")],  # 5 -> 10
		[400, _refusal("authorization_pending")],
		[400, _refusal("slow_down", {"interval": 15})],  # 15 (= 10 + 5)
		[400, _refusal("slow_down", {"interval": 30})],  # 30: longer than 15 + 5, as the API asks
		[400, _refusal("slow_down", {"details": {"interval": 10}})],  # 35: never shorter than + 5
		[200, _approved(clock)],
	], times)
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in after slowing down")
	check_eq(_gaps(times, begun), [5.0, 5.0, 10.0, 10.0, 15.0, 30.0, 35.0], "5 s more after each slow_down, or the API's longer interval")
	done()


func test_access_denied_ends_it_and_changes_nothing() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-guest")
	t.on(START, 200, _start_body())
	var times := []
	_poll_script(t, clock, [[400, _refusal("authorization_pending")], [400, _refusal("access_denied")]], times)
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, "access_denied", 400, "declined")
	check_eq(t.count(POLL), 2, "no poll after the refusal")
	check_eq(c.auth.get_player_id(), "p-guest", "the guest stays signed in")
	check_eq(f["storage"].value_ending("refresh_token"), "", "nothing stored")
	check(f["storage"].value_ending("last_sign_in").contains("device"), "the last sign-in is still the guest")
	done()


func test_expired_code_ends_it_from_the_api_or_at_its_end() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	var times := []
	_poll_script(t, clock, [[400, _refusal("expired_token")]], times)
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, "expired_token", 400, "the API said the code expired")
	check_eq(t.count(POLL), 1, "one poll")
	# The code runs out on this device's clock: no poll that would land at its end (the API could only answer
	# slow_down); the call answers at the end.
	t.clear()
	var begun: float = clock.mono_time
	t.on(START, 200, _start_body(12, 5))
	times.clear()
	_poll_script(t, clock, [[400, _refusal("authorization_pending")]], times)
	r = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, "expired_token", 0, "stopped at the code's end")
	check_eq(_gaps(times, begun), [5.0, 5.0], "polls at 5 and 10 s, none at 12 s")
	check_eq(float(clock.mono_time) - begun, 12.0, "answered at the code's end")
	check(not c.auth.is_signed_in(), "nobody signed in")
	# A Retry-After that reaches past the code's end: no more polls either.
	t.clear()
	begun = clock.mono_time
	t.on(START, 200, _start_body(30, 5))
	times.clear()
	_poll_script(t, clock, [[429, _refusal("rate_limited"), {"Retry-After": "60"}]], times)
	r = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, "expired_token", 0, "stopped at the code's end")
	check_eq(_gaps(times, begun), [5.0], "one poll; Retry-After 60 outlasts the code")
	check_eq(float(clock.mono_time) - begun, 30.0, "answered at the code's end")
	done()


func test_transient_failures_back_off_and_honour_retry_after() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	var begun: float = clock.mono_time
	t.on(START, 200, _start_body())
	var times := []
	_poll_script(t, clock, ["network", [503, _refusal("player_sign_in_disabled"), {"Retry-After": "30"}], [400, _refusal("authorization_pending")], [200, _approved(clock)]], times)
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in after transient failures")
	check_eq(_gaps(times, begun), [5.0, 10.0, 30.0, 5.0], "doubled after no answer, Retry-After when longer, the interval again after an answer")
	check_eq(t.count(POLL), 4, "each poll sent once: the pipeline never repeats it")
	# Failures in a row: 10, 20, 40, then at most 60 s.
	t.clear()
	begun = clock.mono_time
	t.on(START, 200, _start_body())
	times.clear()
	_poll_script(t, clock, ["network", "timeout", [502, null], [504, null], [500, _refusal("internal_error")], [400, _refusal("authorization_pending")], [200, _approved(clock)]], times)
	r = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in after five failures in a row")
	check_eq(_gaps(times, begun), [5.0, 10.0, 20.0, 40.0, 60.0, 60.0, 5.0], "doubling, at most 60 s, back to the interval")
	# Never shorter than a long interval.
	t.clear()
	begun = clock.mono_time
	t.on(START, 200, _start_body(600, 90))
	times.clear()
	_poll_script(t, clock, ["network", [200, _approved(clock)]], times)
	r = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	check_eq(_gaps(times, begun), [90.0, 90.0], "a 90 s interval stays 90 s")
	# The first request is never sent again by itself (the game can ask for a new code).
	t.clear()
	t.fail(START, "network")
	r = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, SVError.NETWORK_ERROR, 0, "no answer to the start")
	check_eq(t.count(START), 1, "the start was sent once")
	check_eq(t.count(POLL), 0, "nothing polled")
	done()


func test_start_refusals_bad_answers_and_arguments() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	var r: SVResult = await c.auth.sign_in_with_splattervault(Callable())
	check_error(r, SVError.INVALID_ARGUMENT, 0, "on_code is required")
	check_eq(t.requests.size(), 0, "nothing sent")
	t.on(START, 404, _refusal("provider_not_enabled"))
	r = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, "provider_not_enabled", 404, "turned off for the game")
	t.clear()
	var no_code := _start_body()
	no_code.erase("deviceCode")
	t.on(START, 200, no_code)
	var codes := []
	r = await c.auth.sign_in_with_splattervault(func(info): codes.append(info))
	check_error(r, SVError.INVALID_RESPONSE, 200, "an answer without a device code")
	check_eq(codes.size(), 0, "no code shown")
	check_eq(t.count(POLL), 0, "nothing polled")
	var unconfigured: Client = Client.new()
	r = await unconfigured.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, SVError.NOT_CONFIGURED, 0, "configure() first")
	unconfigured.queue_free()
	check(not c.auth.cancel_splattervault_sign_in(), "nothing to cancel")
	done()


func test_cancel_from_on_code_sends_no_poll() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	var cancelled := []
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): cancelled.append(c.auth.cancel_splattervault_sign_in()))
	check_error(r, SVError.CANCELLED, 0, "cancelled")
	check_eq(cancelled, [true], "cancel found it running")
	check_eq(t.count(POLL), 0, "no poll")
	check(not c.auth.is_signed_in(), "nobody signed in")
	done()


func test_cancel_while_waiting_answers_within_a_moment() -> void:
	var f := fakes()
	f["clock"] = FrameClock.new()
	var t = f["transport"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	var results := []
	var go := func(): results.append(await c.auth.sign_in_with_splattervault(func(_info): pass))
	go.call()
	check(await wait_until(func(): return t.count(POLL) >= 1), "it polls")
	var polls: int = t.count(POLL)
	check(c.auth.cancel_splattervault_sign_in(), "one was running")
	check(await wait_until(func(): return results.size() == 1, 3), "answered within a few frames (not after the 5 s wait)")
	if results.size() == 1:
		check_error(results[0], SVError.CANCELLED, 0, "cancelled")
	check_eq(t.count(POLL), polls, "no poll after the cancel")
	check(not c.auth.cancel_splattervault_sign_in(), "nothing left to cancel")
	done()


func test_an_approval_that_arrives_after_a_cancel_is_ended_on_the_server() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on("POST /player-auth/sign-out", 204)
	t.handle(POLL, func(_request):
		c.auth.cancel_splattervault_sign_in()
		return [200, _approved(clock, "p-sv", "svpr1_unused")])
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, SVError.CANCELLED, 0, "cancelled")
	check(not c.auth.is_signed_in(), "the approval is not used")
	check_eq(f["storage"].value_ending("refresh_token"), "", "nor stored")
	var ended: Array = t.sent("POST /player-auth/sign-out")
	if check_eq(ended.size(), 1, "its refresh token was ended on the server"):
		check(ended[0]["json"].get("refreshToken") == "svpr1_unused", "that one")
	done()


func test_a_game_sign_in_or_sign_out_meanwhile_supersedes_it() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on("POST /player-auth/steam", 200, sign_in_body("p-steam", clock, "steam"))
	t.handle(POLL, func(_request):
		# The game signs a Steam player in while the player is on the website.
		c.auth.sign_in_with_steam("deadbeef")
		return [200, _approved(clock, "p-sv", "svpr1_late")])
	t.on("POST /player-auth/sign-out", 204)
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, SVError.SUPERSEDED, 0, "the newer sign-in wins")
	check(await wait_until(func(): return c.auth.get_player_id() == "p-steam"), "the Steam player is signed in")
	check_eq(f["storage"].value_ending("refresh_token"), "", "the late approval is not stored")
	check(t.sent("POST /player-auth/sign-out").size() == 1, "and ended on the server")
	# A sign-out while it waits ends it too.
	t.clear()
	t.on(START, 200, _start_body())
	t.on("POST /player-auth/sign-out", 204)
	t.handle(POLL, func(_request):
		c.auth.sign_out()
		return [400, _refusal("authorization_pending")])
	r = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_error(r, SVError.SUPERSEDED, 0, "a sign-out ends it")
	check(not c.auth.is_signed_in(), "signed out")
	# A newer call ends the older one.
	t.clear()
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	var first := []
	var second := []
	var c2 = make_client(_frame_fakes(t, f["storage"]))
	var go_first := func(): first.append(await c2.auth.sign_in_with_splattervault(func(_info): pass))
	go_first.call()
	check(await wait_until(func(): return t.count(POLL) >= 1), "the first one polls")
	t.on(POLL, 200, _approved(clock, "p-sv2", "svpr1_second"))
	var go_second := func(): second.append(await c2.auth.sign_in_with_splattervault(func(_info): pass))
	go_second.call()
	check(await wait_until(func(): return first.size() == 1 and second.size() == 1), "both answered")
	if first.size() == 1 and second.size() == 1:
		check_error(first[0], SVError.SUPERSEDED, 0, "the older call ends")
		check_ok(second[0], "the newer call signs in")
	check_eq(c2.auth.get_player_id(), "p-sv2", "the newer call's player")
	done()


func _frame_fakes(transport, storage) -> Dictionary:
	var policy := RetryPolicy.new()
	policy.jitter = 0.0
	return {"base_url": FakeTransport.BASE, "transport": transport, "clock": FrameClock.new(), "storage": storage, "retry_policy": policy, "logger": Callable(self, "_quiet_log")}


func test_the_player_signed_in_meanwhile_keeps_renewing_until_approval() -> void:
	var f := fakes()
	f["clock"] = FrameClock.new()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	# An email player whose 300 s token is due for renewal while the player approves on the website.
	await sign_in_email(c, t, clock, "p-email", 300.0, "svpr1_email-1")
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-email", clock, "email", 300.0, {"refreshToken": "svpr1_email-2", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.on("GET /player-auth/me", 200, profile_body("p-email", ["email"]))
	t.on("POST /player-auth/sign-out", 204)
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	t.on(POLL, 200, _approved(clock))
	t.route_frames = {"POST /player-auth/refresh": 8}
	clock.advance(200.0)
	var during := []
	var me := func(): during.append(await c.auth.get_me())
	me.call()
	check_eq(t.count("POST /player-auth/refresh"), 1, "the renewal is on its way when the flow starts")
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "approved")
	if check_eq(during.size(), 1, "the request made while waiting answered"):
		check_ok(during[0], "the email player's request went through, renewed")
	check_eq(t.count("POST /player-auth/refresh"), 1, "renewed once")
	check_eq(t.count("POST /player-auth/sign-out"), 0, "that renewal was kept (not dropped as late, its token not ended)")
	check_eq(c.auth.get_player_id(), "p-sv", "the approved player then replaced the email player")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_sv-1"), "the new refresh token is stored")
	done()


func test_a_splattervault_sign_in_renews_and_stays_splattervault() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_sv-1"))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	# Its token runs out: the SDK renews it with the stored refresh token, and it stays a SplatterVault sign-in.
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-sv", clock, "splattervault", 3600.0, {"refreshToken": "svpr1_sv-2", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.on("GET /player-auth/me", 200, profile_body("p-sv", ["splattervault"]))
	clock.advance(4000.0)
	r = await c.auth.get_me()
	check_ok(r, "me after the renewal")
	var sent: Array = t.sent("POST /player-auth/refresh")
	if check_eq(sent.size(), 1, "one refresh"):
		check(sent[0]["json"].get("refreshToken") == "svpr1_sv-1", "with the stored refresh token")
	check_eq(c.auth.get_method(), "splattervault", "still a SplatterVault sign-in")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_sv-2"), "the rotated refresh token is stored")
	check(f["storage"].value_ending("last_sign_in").contains("splattervault"), "last sign-in still splattervault")
	# refresh() now; an answer without amr keeps the method being renewed.
	var bare := Jwt.make({"sub": "p-sv", "iat": int(clock.now()), "exp": int(clock.now()) + 3600})
	t.on("POST /player-auth/refresh", 200, {"token": bare, "expiresAt": Util.iso8601(float(clock.now()) + 3600.0),
		"player": {"id": "p-sv", "displayName": null, "createdAt": "2026-11-15T00:00:00.000Z", "newPlayer": false},
		"identities": [], "refreshToken": "svpr1_sv-3", "refreshExpiresAt": "2027-01-01T00:00:00Z"})
	r = await c.auth.refresh()
	check_ok(r, "refresh()")
	if r.ok:
		check_eq(r.data["method"], "splattervault", "refresh() keeps the method")
	# refresh_invalid (the player disconnected the game on the website) ends it like an email sign-in.
	var required := []
	c.auth.sign_in_required.connect(func(info): required.append(info))
	t.clear()
	t.on("POST /player-auth/refresh", 401, _refusal("refresh_invalid"))
	t.on("GET /player-auth/me", 401, _refusal("token_expired"))
	clock.advance(4000.0)
	r = await c.auth.get_me()
	check_error(r, "token_expired", 401, "the request fails")
	if check_eq(required.size(), 1, "sign_in_required once"):
		check_eq(required[0]["reason"], "refresh_invalid", "reason")
		check_eq(required[0]["method"], "splattervault", "method: sign in with SplatterVault again")
	check_eq(f["storage"].value_ending("refresh_token"), "", "the dead refresh token is deleted")
	done()


func test_restore_brings_a_splattervault_sign_in_back() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_sv-1"))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-sv", clock, "splattervault", 3600.0, {"refreshToken": "svpr1_sv-2", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	# The next launch.
	var next = make_client(f)
	var method: SVResult = next.auth.get_last_sign_in_method()
	check_eq(method.data, "splattervault", "the last sign-in method")
	r = await next.auth.restore()
	check(r.ok and r.data == true, "restored")
	check_eq(next.auth.get_method(), "splattervault", "as a SplatterVault sign-in")
	check_eq(next.auth.get_player_id(), "p-sv", "the same player")
	check_eq(t.count("POST /player-auth/refresh"), 1, "with one refresh")
	# A stored refresh token of another player is never used, whatever the method.
	f["storage"].write(f["storage"].keys_ending("refresh_token")[0], JSON.stringify({"v": 1, "token": "svpr1_other", "player": "p-other"}))
	var third = make_client(f)
	r = await third.auth.restore()
	check(r.ok and r.data == false, "another player's refresh token is not restored")
	check_eq(t.count("POST /player-auth/refresh"), 1, "nothing sent")
	# Signed out: nothing restored.
	t.on("POST /player-auth/sign-out", 204)
	await next.auth.sign_out()
	var fourth = make_client(f)
	r = await fourth.auth.restore()
	check(r.ok and r.data == false, "nothing after a sign-out")
	done()


func test_email_refresh_and_restore_are_unchanged() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_e-1")
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-e", clock, "email", 3600.0, {"refreshToken": "svpr1_e-2", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	var r: SVResult = await c.auth.refresh()
	if check_ok(r, "refresh"):
		check_eq(r.data["method"], "email", "an email sign-in stays email")
	var next = make_client(f)
	r = await next.auth.restore()
	check(r.ok and r.data == true, "restored")
	check_eq(next.auth.get_method(), "email", "as email")
	check(f["storage"].value_ending("last_sign_in").contains("email"), "last sign-in email")
	done()


func test_unlink_splattervault_is_sent_and_ends_this_devices_sign_in() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_sv-1"))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	# The player linked Steam meanwhile, then drops the SplatterVault link from inside the game (as the API allows).
	t.on("DELETE /player-auth/link/splattervault", 200, profile_body("p-sv", ["steam"]))
	r = await c.auth.unlink("splattervault")
	check_ok(r, "unlinked")
	var sent: Array = t.sent("DELETE /player-auth/link/splattervault")
	if check_eq(sent.size(), 1, "sent once"):
		check_eq(FakeTransport.header(sent[0], "Authorization").begins_with("Bearer "), true, "as the player")
	check_eq(f["storage"].value_ending("refresh_token"), "", "the refresh token the API just ended is deleted")
	check(c.auth.is_signed_in(), "the player token stays until it runs out")
	# Its last way in: the API refuses, and nothing changes here.
	var g := fakes()
	var t2 = g["transport"]
	var c2 = make_client(g)
	t2.on(START, 200, _start_body())
	t2.on(POLL, 200, _approved(g["clock"], "p-sv", "svpr1_sv-2"))
	await c2.auth.sign_in_with_splattervault(func(_info): pass)
	t2.on("DELETE /player-auth/link/splattervault", 409, _refusal("last_identity"))
	r = await c2.auth.unlink("splattervault")
	check_error(r, "last_identity", 409, "the only way in")
	check(g["storage"].value_ending("refresh_token").contains("svpr1_sv-2"), "the refresh token stays")
	# An email sign-in keeps its refresh token when the SplatterVault link goes.
	var h := fakes()
	var t3 = h["transport"]
	var c3 = make_client(h)
	await sign_in_email(c3, t3, h["clock"], "p-e", 3600.0, "svpr1_e-1")
	t3.on("DELETE /player-auth/link/splattervault", 200, profile_body("p-e", ["email"]))
	r = await c3.auth.unlink("splattervault")
	check_ok(r, "unlinked from an email sign-in")
	check(h["storage"].value_ending("refresh_token").contains("svpr1_e-1"), "the email refresh token stays")
	done()


func test_remove_email_ends_a_splattervault_sign_ins_refresh_token_too() -> void:
	# The API revokes every refresh session of the player when the email goes (SplatterVault ones too).
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_sv-1"))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	t.on("POST /player-auth/link/email/remove", 200, profile_body("p-sv", ["splattervault"]))
	r = await c.auth.remove_email("correct horse")
	check_ok(r, "email removed")
	check_eq(f["storage"].value_ending("refresh_token"), "", "the refresh token is deleted")
	done()


func test_cancel_while_a_request_is_on_its_way_answers_at_once() -> void:
	# The poll is on its way (a slow connection): the call answers cancelled at once; the late approval is not used
	# and is ended on the server.
	var f := fakes()
	f["clock"] = FrameClock.new()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_late"))
	t.on("POST /player-auth/sign-out", 204)
	t.route_frames = {POLL: 40}
	var results := []
	var go := func(): results.append(await c.auth.sign_in_with_splattervault(func(_info): pass))
	go.call()
	check(await wait_until(func(): return t.count(POLL) == 1), "a poll is on its way")
	check(c.auth.cancel_splattervault_sign_in(), "one was running")
	if check_eq(results.size(), 1, "answered at once, before the poll's answer"):
		check_error(results[0], SVError.CANCELLED, 0, "cancelled")
	check(await wait_until(func(): return t.count("POST /player-auth/sign-out") == 1, 120), "the late approval is ended on the server")
	var ended: Array = t.sent("POST /player-auth/sign-out")
	if ended.size() == 1:
		check_eq(ended[0]["json"].get("refreshToken"), "svpr1_late", "that one")
	check(not c.auth.is_signed_in(), "nobody signed in")
	check_eq(f["storage"].value_ending("refresh_token"), "", "nothing stored")
	check_eq(t.count(POLL), 1, "no poll after the cancel")
	# The start is on its way: answered at once too; no code is shown and nothing is polled.
	t.clear()
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	t.route_frames = {START: 40}
	results.clear()
	var shown := []
	var go2 := func(): results.append(await c.auth.sign_in_with_splattervault(func(info): shown.append(info)))
	go2.call()
	check(await wait_until(func(): return t.count(START) == 1), "the start is on its way")
	check(c.auth.cancel_splattervault_sign_in(), "one was running")
	if check_eq(results.size(), 1, "answered at once"):
		check_error(results[0], SVError.CANCELLED, 0, "cancelled")
	await wait_until(func(): return false, 50)
	check_eq(shown.size(), 0, "the code that arrived late is not shown")
	check_eq(t.count(POLL), 0, "nothing polled")
	# A newer call while the older one's poll is on its way: the older answers superseded at once.
	t.clear()
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	t.route_frames = {POLL: 40}
	var first := []
	var go3 := func(): first.append(await c.auth.sign_in_with_splattervault(func(_info): pass))
	go3.call()
	check(await wait_until(func(): return t.count(POLL) == 1), "the first one's poll is on its way")
	var go4 := func(): await c.auth.sign_in_with_splattervault(func(_info): pass)
	go4.call()
	if check_eq(first.size(), 1, "the older call answered at once"):
		check_error(first[0], SVError.SUPERSEDED, 0, "superseded")
	c.auth.cancel_splattervault_sign_in()
	# Let the abandoned poll answer before the next test (nothing uses it).
	await wait_until(func(): return false, 45)
	check(not c.auth.is_signed_in(), "nobody signed in")
	done()


## Shows the code; the test frees it while the start is on its way.
class CodeShower extends Node:
	var shown: Array = []

	func show_code(info: Dictionary) -> void:
		shown.append(info)


func test_on_code_freed_while_the_start_is_on_its_way_ends_it() -> void:
	var f := fakes()
	f["clock"] = FrameClock.new()
	var t = f["transport"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	t.route_frames = {START: 4}
	var shower := CodeShower.new()
	var results := []
	var go := func(): results.append(await c.auth.sign_in_with_splattervault(Callable(shower, "show_code")))
	go.call()
	shower.queue_free()  # gone at the end of this frame, before the start answers
	check(await wait_until(func(): return results.size() == 1), "answered")
	if results.size() == 1:
		check_error(results[0], SVError.CANCELLED, 0, "nobody can show the code")
	check_eq(t.count(POLL), 0, "nothing polled")
	done()


func test_remove_email_keeps_the_refresh_token_of_a_player_who_signed_in_meanwhile() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_sv-1"))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	var extra := {"refreshToken": "svpr1_b", "refreshExpiresAt": Util.iso8601(float(clock.now()) + 2592000.0)}
	t.on("POST /player-auth/email/password", 200, sign_in_body("p-b", clock, "email", 3600.0, extra))
	t.handle("POST /player-auth/link/email/remove", func(_request):
		# Another player signs in on this device while the removal is on its way.
		c.auth.sign_in_with_password("b@example.com", "correct horse")
		return [200, profile_body("p-sv", ["splattervault"])])
	r = await c.auth.remove_email("correct horse")
	check_ok(r, "email removed")
	check_eq(c.auth.get_player_id(), "p-b", "the other player is signed in")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_b"), "and keeps their refresh token")
	done()


func test_a_call_started_by_a_superseded_handler_is_the_one_that_runs() -> void:
	# The game restarts the sign-in when an older call answers superseded: that restart happens inside the newer
	# call. The call started last runs (and can be cancelled); no orphan keeps polling.
	var f := fakes()
	f["clock"] = FrameClock.new()
	var t = f["transport"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 400, _refusal("authorization_pending"))
	var first := []
	var restarted := []
	var go := func():
		var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
		first.append(r)
		if not r.ok and r.error.code == SVError.SUPERSEDED and restarted.is_empty():
			restarted.append(await c.auth.sign_in_with_splattervault(func(_info): pass))
	go.call()
	check(await wait_until(func(): return t.count(START) == 1), "the first call started")
	var second := []
	var go2 := func(): second.append(await c.auth.sign_in_with_splattervault(func(_info): pass))
	go2.call()
	check_eq(first.size(), 1, "the first call answered")
	if check_eq(second.size(), 1, "the second call answered at once"):
		check_error(second[0], SVError.SUPERSEDED, 0, "overtaken by the handler's restart")
	check(c.auth.cancel_splattervault_sign_in(), "the handler's restart is the one running")
	if check_eq(restarted.size(), 1, "and it answered the cancel"):
		check_error(restarted[0], SVError.CANCELLED, 0, "cancelled")
	var polls: int = t.count(POLL)
	await wait_until(func(): return false, 60)
	check_eq(t.count(POLL), polls, "no orphan keeps polling")
	check_eq(t.count(START), 2, "the second call never started (it was overtaken first)")
	done()


const PAUSED_MESSAGE := "Sign in with SplatterVault is paused for this game. Try again later."


func test_sign_in_paused_is_not_final_and_renews_once_resumed() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_sv-1"))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	var required := []
	c.auth.sign_in_required.connect(func(info): required.append(info))
	var signed_out := []
	c.auth.signed_out.connect(func(): signed_out.append(true))
	# The studio switched Sign in with SplatterVault off for now: renewals are paused (403), the sign-in is kept.
	t.on("POST /player-auth/refresh", 403, _refusal("sign_in_paused", {"message": PAUSED_MESSAGE}))
	t.on("GET /player-auth/me", 200, profile_body("p-sv", ["splattervault"]))
	r = await c.auth.refresh()
	check_error(r, SVError.SIGN_IN_PAUSED, 403, "refresh(): paused")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_sv-1"), "the refresh token is kept")
	check(c.auth.is_signed_in(), "still signed in")
	# Due for renewal, not yet expired: the request goes through with the current token.
	clock.advance(3540.0)
	r = await c.auth.get_me()
	check_ok(r, "a request due for renewal still works")
	# Expired while paused: the request fails with sign_in_paused; nothing dropped, the game not told to sign in again.
	clock.advance(300.0)
	r = await c.auth.get_me()
	check_error(r, SVError.SIGN_IN_PAUSED, 403, "after expiry: paused")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_sv-1"), "still kept")
	check_eq(required.size(), 0, "no sign_in_required")
	check_eq(signed_out.size(), 0, "not signed out")
	check(f["storage"].value_ending("last_sign_in").contains("splattervault"), "last sign-in kept")
	# Switched back on: the same refresh token renews.
	t.clear()
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-sv", clock, "splattervault", 3600.0, {"refreshToken": "svpr1_sv-2", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.on("GET /player-auth/me", 200, profile_body("p-sv", ["splattervault"]))
	r = await c.auth.get_me()
	check_ok(r, "resumed")
	var sent: Array = t.sent("POST /player-auth/refresh")
	if check_eq(sent.size(), 1, "one refresh"):
		check_eq(sent[0]["json"].get("refreshToken"), "svpr1_sv-1", "with the kept refresh token")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_sv-2"), "the rotated token is stored")
	check_eq(c.auth.get_method(), "splattervault", "still a SplatterVault sign-in")
	check_eq(required.size(), 0, "still no sign_in_required")
	done()


func test_sign_in_paused_at_restore_keeps_the_refresh_token() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on(START, 200, _start_body())
	t.on(POLL, 200, _approved(clock, "p-sv", "svpr1_sv-1"))
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(_info): pass)
	check_ok(r, "signed in")
	t.on("POST /player-auth/refresh", 403, _refusal("sign_in_paused", {"message": PAUSED_MESSAGE}))
	var next = make_client(f)
	r = await next.auth.restore()
	check_error(r, SVError.SIGN_IN_PAUSED, 403, "restore: paused")
	check(not next.auth.is_signed_in(), "not signed in yet")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_sv-1"), "the refresh token is kept")
	check_eq(next.auth.get_last_sign_in_method().data, "splattervault", "the last sign-in is kept")
	t.clear()
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-sv", clock, "splattervault", 3600.0, {"refreshToken": "svpr1_sv-2", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	r = await next.auth.restore()
	check(r.ok and r.data == true, "restored once switched back on")
	check_eq(next.auth.get_method(), "splattervault", "as a SplatterVault sign-in")
	done()
