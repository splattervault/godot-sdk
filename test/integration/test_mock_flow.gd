extends "res://test/support/test_case.gd"
## Integration against the shared mock API ($SDKS/mock, README there): every studio service the Godot SDK offers, in
## the order a game uses them. Run with --integration; then run again with --restart (a new process) to check that
## the session comes back. The mock must be running (see test/run.sh).

const MockApi = preload("mock_api.gd")
const SpyTransport = preload("spy_transport.gd")
const STORAGE_DIR := "user://sv-integration"
const MARKER := "user://sv-integration-expected.json"
## The SplatterVault sign-in's own storage and marker (restored by test_mock_restart.gd).
const SV_STORAGE_DIR := "user://sv-integration-splattervault"
const SV_MARKER := "user://sv-integration-splattervault-expected.json"
const SV_START := "POST /player-auth/splattervault/activation"
const SV_POLL := "POST /player-auth/splattervault/activation/poll"

var _mock = null


func test_full_flow() -> void:
	_mock = MockApi.new(tree.root)
	if not check(await _mock.healthy(), "the mock answers at %s (start it first: see test/run.sh)" % _mock.root_url):
		return
	if _mock.private_mock:
		await _mock.control("POST", "/__mock/reset")
	FileStorage.new(STORAGE_DIR).clear_all()
	var spy := SpyTransport.new(tree.root, _mock.base_url)
	var c = make_client(_options(spy), _mock.game_id)

	# ── guest create ─────────────────────────────────────────────────────────────────────────────────────────
	var mark := spy.mark()
	var r: SVResult = await c.auth.sign_in_as_guest("Godot IT")
	if not check_ok(r, "guest create"):
		return
	check(r.data["new_player"], "a new player")
	check(r.data["renewable"] and r.data["saved_to_device"], "renewable and saved")
	check_eq(spy.since(mark, "POST /player-auth/device/new").size(), 1, "one guest made")
	var guest_id: String = c.auth.get_player_id()
	check(not guest_id.is_empty(), "a player id")

	# ── device sign-in (the next launch, same storage) ──────────────────────────────────────────────────────
	var second = make_client(_options(spy), _mock.game_id)
	mark = spy.mark()
	r = await second.auth.sign_in_with_device()
	check_ok(r, "device sign-in")
	check_eq(second.auth.get_player_id(), guest_id, "the same guest")
	check_eq(spy.since(mark, "POST /player-auth/device").size(), 1, "signed in with the stored secret")
	second.queue_free()

	# ── me ──────────────────────────────────────────────────────────────────────────────────────────────────
	r = await c.auth.get_me()
	if check_ok(r, "me"):
		check_eq(r.data["player"]["id"], guest_id, "me is the guest")
		check(c.auth.has_identity("device"), "a device identity")

	# ── player data: write, read, ifVersion conflict ─────────────────────────────────────────────────────────
	r = await c.player_data.write(c.player_data.ops().set_key("settings", {"fov": 90, "invert": false}, 0).inc("matches", 1))
	check_ok(r, "data write")
	r = await c.player_data.get_mine(["settings", "matches"])
	var settings_version := 0
	if check_ok(r, "data read"):
		var player: Dictionary = r.data.get("player", {})
		check_eq(c.player_data.value_of(player, "settings", {}).get("fov"), 90, "settings.fov")
		check_eq(c.player_data.value_of(player, "matches"), 1, "matches")
		settings_version = c.player_data.version_of(player, "settings")
		check(settings_version > 0, "a version")
	r = await c.player_data.write(c.player_data.ops().set_key("settings", {"fov": 70}, 0))
	if check_error(r, "version_conflict", 409, "ifVersion 0 on an existing key"):
		check(typeof(r.error.details) == TYPE_ARRAY, "details name the current versions")
	r = await c.player_data.write(c.player_data.ops().set_key("settings", {"fov": 70}, settings_version))
	check_ok(r, "write at the current version")
	r = await c.player_data.get_mine([], false, ["readonly"])
	if check_ok(r, "readonly store"):
		check_eq(c.player_data.value_of(r.data.get("readonly", {}), "profile.tier"), "bronze", "the seeded readonly key")

	# ── catalog + 304, game data + 304, public data ─────────────────────────────────────────────────────────
	r = await c.store.get_catalog()
	var potion_price := -1
	if check_ok(r, "catalog"):
		check(not r.not_modified, "a fresh catalog")
		check(not r.etag.is_empty(), "the catalog has an ETag")
		for item in r.data.get("items", []):
			if item.get("sku") == "potion_small":
				potion_price = int(item["prices"][0]["amount"])
	check_eq(potion_price, 20, "potion_small costs 20 COINS")
	mark = spy.mark()
	r = await c.store.get_catalog()
	check(r.ok and r.not_modified, "the second catalog read is a 304")
	var again: Array = spy.since(mark, "GET /store/catalog")
	if check_eq(again.size(), 1, "one catalog request"):
		check(not str(again[0]["if_none_match"]).is_empty(), "sent If-None-Match")
		check_eq(again[0]["status"], 304, "answered 304")
	r = await c.player_data.get_game_data()
	check(r.ok and r.data.has("motd"), "game data")
	r = await c.player_data.get_game_data()
	check(r.ok and r.not_modified, "game data 304")
	r = await c.player_data.get_public()
	check(r.ok and r.data.has("motd"), "public data")

	# ── purchase, idempotent replay, price mismatch ─────────────────────────────────────────────────────────
	r = await c.store.purchase("potion_small", "COINS", 20, 2)
	var key := r.idempotency_key
	if check_ok(r, "purchase"):
		check_eq(r.status, 201, "a new purchase is 201")
		check(r.data["replayed"] == false, "not replayed")
	r = await c.store.purchase("potion_small", "COINS", 20, 2, key)
	if check_ok(r, "the same purchase again"):
		check_eq(r.status, 200, "a replay is 200")
		check(r.data["replayed"] == true, "replayed: charged once")
	r = await c.store.purchase("sword_basic", "COINS", 1)
	check_error(r, "price_changed", 409, "price mismatch")

	# A lost answer (applied, then the connection drops): the SDK resends with the same key and gets the replay.
	var lost: int = await _mock.fault({"match": "/store/me/purchases", "method": "POST", "drop": true, "after": true, "times": 1})
	mark = spy.mark()
	r = await c.store.purchase("raffle_ticket", "COINS", 50)
	if not check_ok(r, "purchase after a lost answer"):
		return
	var sends: Array = spy.since(mark, "POST /store/me/purchases")
	if sends.size() == 2:
		check_eq(sends[0]["idempotency_key"], sends[1]["idempotency_key"], "the resend kept its key")
		check(r.data["replayed"] == true, "the resend got the first result")
	elif _mock.private_mock:
		check(false, "expected a lost answer and one resend, got: " + spy.routes_since(mark))
	else:
		print("        (note: the lost-answer fault %d was used by another client of the shared mock)" % lost)

	# Every send lost: the change stays pending and is finished by resume_pending() with the same key.
	await _mock.fault({"match": "/store/me/purchases", "method": "POST", "drop": true, "after": true, "times": 3})
	r = await c.store.purchase("potion_small", "COINS", 20)
	var pending: SVResult = await c.store.get_pending()
	if not r.ok:
		check(r.error.is_network_error(), "no answer at all")
		check_eq(data_size(pending), 1, "kept as pending")
		var resumed: SVResult = await c.store.resume_pending()
		if check_ok(resumed, "resume_pending") and check_eq(data_size(resumed), 1, "finished"):
			check(resumed.data[0]["replayed"] == true, "applied once, answered as a replay")
	pending = await c.store.get_pending()
	check_eq(data_size(pending), 0, "nothing pending")

	r = await c.store.get_mine()
	if check_ok(r, "holdings"):
		var coins := -1
		for b in r.data.get("balances", []):
			if b.get("currency") == "COINS":
				coins = int(b["amount"])
		# 1000 - 2 x 20 - 50 - 20: every change applied exactly once.
		check_eq(coins, 890, "COINS after the purchases (no double charge)")

	# ── consume ─────────────────────────────────────────────────────────────────────────────────────────────
	r = await c.store.consume_sku("potion_small", 1)
	check_ok(r, "consume by sku")
	r = await c.store.get_mine()
	var raffle := ""
	var potions := -1
	if check_ok(r, "holdings"):
		for item in r.data.get("items", []):
			if item.get("sku") == "raffle_ticket":
				raffle = str(item["instanceId"])
			elif item.get("sku") == "potion_small":
				potions = int(item["quantity"])
	check_eq(potions, 2, "3 potions bought, 1 used")
	if check(not raffle.is_empty(), "a raffle ticket"):
		r = await c.store.consume_instance(raffle)
		check_ok(r, "consume by instance")

	# ── history ─────────────────────────────────────────────────────────────────────────────────────────────
	r = await c.store.get_history()
	if check_ok(r, "history"):
		check(r.data.get("txns", []).size() >= 6, "grant, 3 purchases, 2 consumes (got %d)" % r.data.get("txns", []).size())

	# ── an email for the guest, then an email sign-in (renewable with a refresh token) ──────────────────────
	var email := "godot-it-%d@example.com" % (randi() % 1000000000)
	var password := "godot password 1"
	r = await c.auth.request_link_email_code(email)
	check_ok(r, "link code")
	r = await c.auth.add_email(email, _mock.email_code, password)
	check_ok(r, "add_email")
	check(c.auth.has_identity("email"), "an email identity")
	r = await c.auth.sign_in_with_password(email, password)
	if not check_ok(r, "email sign-in"):
		return
	check_eq(c.auth.get_player_id(), guest_id, "the same player")
	check(r.data["renewable"], "renewable")

	# ── forced token expiry → automatic refresh ─────────────────────────────────────────────────────────────
	await _mock.fault({"match": "/player-auth/me", "method": "GET", "tokenExpired": true, "times": 1})
	mark = spy.mark()
	var before_hash: String = c.auth.get_player_token().sha256_text()
	r = await c.auth.get_me()
	check_ok(r, "me after a token_expired")
	var me_sends: Array = spy.since(mark, "GET /player-auth/me")
	if me_sends.size() == 2:
		check_eq(me_sends[0]["status"], 401, "the first send was refused")
		check_eq(spy.since(mark, "POST /player-auth/refresh").size(), 1, "one refresh")
		check(c.auth.get_player_token().sha256_text() != before_hash, "a new token")
		check(me_sends[0]["auth_hash"] != me_sends[1]["auth_hash"], "resent with the new token")
	elif _mock.private_mock:
		check(false, "expected token_expired, refresh, resend; got: " + spy.routes_since(mark))
	if _mock.private_mock:
		# Every token expired at once, three requests: one refresh.
		await _mock.control("POST", "/__mock/expire-tokens")
		mark = spy.mark()
		var results := []
		var me := func(): results.append(await c.auth.get_me())
		var mine := func(): results.append(await c.store.get_mine())
		me.call()
		mine.call()
		me.call()
		check(await wait_until(func(): return results.size() == 3, 1200), "three answers")
		check_eq(spy.since(mark, "POST /player-auth/refresh").size(), 1, "single-flight refresh")
		for x in results:
			check_ok(x, "each request after the refresh")

	# ── injected 503 with Retry-After ───────────────────────────────────────────────────────────────────────
	await _mock.fault({"match": "/player-data/me", "method": "GET", "status": 503, "retryAfter": "1", "times": 1})
	mark = spy.mark()
	var started := Time.get_ticks_msec()
	r = await c.player_data.get_mine(["settings"])
	var waited := Time.get_ticks_msec() - started
	check_ok(r, "read after a 503")
	var reads: Array = spy.since(mark, "GET /player-data/me")
	if reads.size() == 2:
		check_eq(reads[0]["status"], 503, "the first read got 503")
		check(waited >= 900, "waited Retry-After (%d ms)" % waited)
	elif _mock.private_mock:
		check(false, "expected 503 then 200; got: " + spy.routes_since(mark))

	# ── leave the email sign-in stored for the second run ──────────────────────────────────────────────────
	var marker := FileAccess.open(MARKER, FileAccess.WRITE)
	if check(marker != null, "write the marker"):
		marker.store_string(JSON.stringify({"player_id": guest_id, "method": "email"}))
		marker.close()
	print("        integration: %d requests; now run again with --restart" % spy.sent.size())
	done()


## Sign in with SplatterVault (the device flow), the website's decisions made through the mock's controls from inside
## on_code: approve, slow_down, deny, expiry, cancel (from on_code and while waiting), renewal by refresh token, and a
## sign-in left stored for the second run (restored there). Runs after test_full_flow, with its own storage.
func test_sign_in_with_splattervault() -> void:
	_mock = MockApi.new(tree.root)
	if not check(await _mock.healthy(), "the mock answers at %s (start it first: see test/run.sh)" % _mock.root_url):
		return
	if _mock.private_mock:
		# One-second polls (the API asks for 5 s) keep the run short.
		await _mock.control("POST", "/__mock/config", {"activationInterval": 1})
	FileStorage.new(SV_STORAGE_DIR).clear_all()
	var spy := SpyTransport.new(tree.root, _mock.base_url)
	var options := _options(spy)
	options["storage"] = FileStorage.new(SV_STORAGE_DIR)
	var c = make_client(options, _mock.game_id)
	var account := "godot-it-%d" % (randi() % 1000000000)

	# ── approved on the website (from inside on_code, as a player would while the code shows) ─────────────
	var codes := []
	var mark := spy.mark()
	var r: SVResult = await c.auth.sign_in_with_splattervault(func(info):
		codes.append(info)
		await _mock.control("POST", "/__mock/activation/approve", {"userCode": info["user_code"], "accountId": account, "displayName": "Godot SV"}))
	if not check_ok(r, "sign in with SplatterVault"):
		return
	check_eq(r.data["method"], "splattervault", "method")
	check(r.data["renewable"] and r.data["saved_to_device"], "renewable and saved")
	check(r.data["new_player"], "a new player for a new account")
	check(c.auth.has_identity("splattervault"), "a splattervault identity")
	var sv_player: String = c.auth.get_player_id()
	if check_eq(codes.size(), 1, "on_code called once"):
		var info: Dictionary = codes[0]
		check(str(info.get("user_code")).length() == 9 and str(info.get("user_code")).substr(4, 1) == "-", "a XXXX-XXXX user code")
		check(str(info.get("verification_uri_complete")).ends_with(str(info.get("user_code"))), "the complete URI carries the code")
		check(not info.has("device_code") and not JSON.stringify(info).contains("svdc1_"), "never the device code")
	check_eq(spy.since(mark, SV_START).size(), 1, "one start")
	var polls: Array = spy.since(mark, SV_POLL)
	if check(polls.size() >= 1, "polled"):
		check_eq(polls[polls.size() - 1]["status"], 200, "the last poll was the approval")

	# ── the same account again: the same player (slow_down first when the mock is ours) ───────────────────
	if _mock.private_mock:
		await _mock.fault({"match": "/player-auth/splattervault/activation/poll", "method": "POST", "status": 400, "error": "slow_down", "times": 1})
	mark = spy.mark()
	var started := Time.get_ticks_msec()
	r = await c.auth.sign_in_with_splattervault(func(info):
		await _mock.control("POST", "/__mock/activation/approve", {"userCode": info["user_code"], "accountId": account}))
	var took := Time.get_ticks_msec() - started
	if check_ok(r, "signed in again"):
		check_eq(c.auth.get_player_id(), sv_player, "the same player for the same account")
		check(not r.data["new_player"], "not new")
	polls = spy.since(mark, SV_POLL)
	if _mock.private_mock and check_eq(polls.size(), 2, "slow_down, then the approval: " + spy.routes_since(mark)):
		check_eq(polls[0]["status"], 400, "the first poll was slowed down")
		check(took >= 5500, "waited 5 s more after slow_down (%d ms)" % took)

	# ── declined, expired, cancelled: each ends it, and the signed-in player stays ─────────────────────────
	r = await c.auth.sign_in_with_splattervault(func(info):
		await _mock.control("POST", "/__mock/activation/deny", {"userCode": info["user_code"]}))
	check_error(r, "access_denied", 400, "declined on the website")
	r = await c.auth.sign_in_with_splattervault(func(info):
		await _mock.control("POST", "/__mock/activation/expire", {"userCode": info["user_code"]}))
	check_error(r, "expired_token", 400, "the code ran out")
	mark = spy.mark()
	r = await c.auth.sign_in_with_splattervault(func(_info): c.auth.cancel_splattervault_sign_in())
	check_error(r, SVError.CANCELLED, 0, "cancelled from on_code")
	check_eq(spy.since(mark, SV_POLL).size(), 0, "nothing polled after a cancel")
	if _mock.private_mock:
		await _mock.control("POST", "/__mock/config", {"activationInterval": 5})
	mark = spy.mark()
	var waiting := []
	var go := func(): waiting.append(await c.auth.sign_in_with_splattervault(func(_info): pass))
	go.call()
	check(await wait_until(func(): return spy.since(mark, SV_START).size() == 1), "the code is out")
	await tree.create_timer(0.3).timeout
	var cancelled_at := Time.get_ticks_msec()
	check(c.auth.cancel_splattervault_sign_in(), "one was waiting")
	check(await wait_until(func(): return waiting.size() == 1, 120), "it answered")
	var answered_in := Time.get_ticks_msec() - cancelled_at
	if waiting.size() == 1:
		check_error(waiting[0], SVError.CANCELLED, 0, "cancelled while waiting")
	check(answered_in < 1000, "within a moment, not at the end of the wait (%d ms)" % answered_in)
	if _mock.private_mock:
		check_eq(spy.since(mark, SV_POLL).size(), 0, "no poll (the cancel came during the 5 s wait)")
		await _mock.control("POST", "/__mock/config", {"activationInterval": 1})
	check_eq(c.auth.get_player_id(), sv_player, "the SplatterVault player is still signed in")
	check_eq(c.auth.get_method(), "splattervault", "as before")

	# ── renewal: a token_expired, then the refresh token; still a SplatterVault sign-in ──────────────────────
	await _mock.fault({"match": "/player-auth/me", "method": "GET", "tokenExpired": true, "times": 1})
	mark = spy.mark()
	r = await c.auth.get_me()
	check_ok(r, "me after a token_expired")
	var me_sends: Array = spy.since(mark, "GET /player-auth/me")
	if me_sends.size() == 2:
		check_eq(spy.since(mark, "POST /player-auth/refresh").size(), 1, "one refresh")
		check(me_sends[0]["auth_hash"] != me_sends[1]["auth_hash"], "resent with the new token")
	elif _mock.private_mock:
		check(false, "expected token_expired, refresh, resend; got: " + spy.routes_since(mark))
	check_eq(c.auth.get_method(), "splattervault", "renewed as a SplatterVault sign-in")
	r = await c.auth.refresh()
	if check_ok(r, "refresh()"):
		check_eq(r.data["method"], "splattervault", "refresh() keeps the method")

	# ── the studio switches Sign in with SplatterVault off for a while: renewals paused, nothing lost ─────────
	if _mock.private_mock:
		await _mock.control("POST", "/__mock/config", {"providers": {"splattervault": false}})
		r = await c.auth.refresh()
		check_error(r, SVError.SIGN_IN_PAUSED, 403, "refresh() while switched off: sign_in_paused")
		check(c.auth.is_signed_in(), "still signed in while paused")
		await _mock.control("POST", "/__mock/config", {"providers": {"splattervault": true}})
		r = await c.auth.refresh()
		if check_ok(r, "refresh() once switched back on: the kept refresh token renews"):
			check_eq(r.data["method"], "splattervault", "still a SplatterVault sign-in")

	# ── leave the SplatterVault sign-in stored for the second run ──────────────────────────────────────────
	var marker := FileAccess.open(SV_MARKER, FileAccess.WRITE)
	if check(marker != null, "write the SplatterVault marker"):
		marker.store_string(JSON.stringify({"player_id": sv_player, "method": "splattervault"}))
		marker.close()
	if _mock.private_mock:
		await _mock.control("POST", "/__mock/config", {"activationInterval": 5})
	print("        splattervault: %d requests; restored by the --restart run" % spy.sent.size())
	done()


func _options(spy) -> Dictionary:
	return {
		"base_url": _mock.base_url,
		"storage": FileStorage.new(STORAGE_DIR),
		"transport": spy,
		"request_timeout": 15.0,
		"logger": Callable(self, "_quiet_log"),
	}
