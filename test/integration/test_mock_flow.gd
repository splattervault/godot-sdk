extends "res://test/support/test_case.gd"
## Integration against the shared mock API ($SDKS/mock, README there): every studio service the Godot SDK offers, in
## the order a game uses them. Run with --integration; then run again with --restart (a new process) to check that
## the session comes back. The mock must be running (see test/run.sh).

const MockApi = preload("mock_api.gd")
const SpyTransport = preload("spy_transport.gd")
const STORAGE_DIR := "user://sv-integration"
const MARKER := "user://sv-integration-expected.json"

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


func _options(spy) -> Dictionary:
	return {
		"base_url": _mock.base_url,
		"storage": FileStorage.new(STORAGE_DIR),
		"transport": spy,
		"request_timeout": 15.0,
		"logger": Callable(self, "_quiet_log"),
	}
