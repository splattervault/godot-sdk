extends "res://test/support/test_case.gd"
## Player data: the ops builder, version conflicts, and the ETag cache of game and public data.


func test_ops_builder_refuses_bad_ops() -> void:
	var f := fakes()
	var c = make_client(f)
	var ops = c.player_data.ops()
	ops.set_key("ok", 1).set_key("sv.reserved", 1)
	check(not ops.get_error().is_empty(), "sv. keys are reserved")
	check_eq(ops.size(), 1, "the bad op was not added")
	ops = c.player_data.ops().set_key("a", null)
	check(not ops.get_error().is_empty(), "null is not a value")
	ops = c.player_data.ops().set_key("a", RefCounted.new())
	check(not ops.get_error().is_empty(), "an Object is not JSON")
	ops = c.player_data.ops().inc("a", 1, "", 10, 5)
	check(not ops.get_error().is_empty(), "min above max")
	ops = c.player_data.ops()
	for i in 26:
		ops.inc("k%d" % i, 1)
	check_eq(ops.size(), 25, "at most 25 ops")
	check(not ops.get_error().is_empty(), "the 26th is refused")
	var r: SVResult = await c.player_data.write(ops)
	check_error(r, SVError.INVALID_ARGUMENT, 0, "a set with a bad op is not sent")
	r = await c.player_data.write(c.player_data.ops())
	check_error(r, SVError.INVALID_ARGUMENT, 0, "an empty set is not sent")
	check_eq(f["transport"].requests.size(), 0, "nothing sent")
	check(c.player_data.ops().set_key("a", 1, 0).inc("b", 1, "", null, null, 4).all_have_if_version(), "all if_version")
	check(not c.player_data.ops().set_key("a", 1, 0).inc("b", 1).all_have_if_version(), "not all if_version")
	for good in ["a", "A9_", "x.y:z-1", "_lead"]:
		check(c.player_data.ops().is_valid_key(good), "valid key " + good)
	for bad in ["", ".a", "-a", "a b", "__proto__", "SV.x", "k".repeat(129), "é"]:
		check(not c.player_data.ops().is_valid_key(bad), "invalid key " + bad)
	done()


func test_version_conflict_carries_the_current_versions() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"])
	t.on("PATCH /player-data/me", 409, {"error": "version_conflict", "message": "Changed meanwhile.", "details": [{"store": "player", "key": "settings", "version": 4}]})
	var r: SVResult = await c.player_data.write(c.player_data.ops().set_key("settings", {"fov": 90}, 3))
	if not check_error(r, "version_conflict", 409, "conflict"):
		return
	if check_eq(typeof(r.error.details), TYPE_ARRAY, "details is the list of current versions"):
		check_eq(r.error.details[0]["version"], 4, "current version")
	check(not r.error.outcome_unknown, "a conflict on the first send is a plain conflict")
	check_eq(t.count("PATCH /player-data/me"), 1, "a conflict is not repeated")
	done()


func test_read_helpers() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"])
	t.on("GET /player-data/me", 200, {"data": {"player": {"settings": {"value": {"fov": 90}, "version": 3, "updatedAt": "2026-11-15T00:00:00.000Z"}}, "readonly": {}}})
	var r: SVResult = await c.player_data.get_mine()
	if not check_ok(r, "get_mine"):
		return
	var player: Dictionary = r.data["player"]
	check_eq(c.player_data.version_of(player, "settings"), 3, "version_of")
	check_eq(c.player_data.version_of(player, "missing"), 0, "version_of a missing key is 0")
	check_eq(c.player_data.value_of(player, "settings"), {"fov": 90}, "value_of")
	check_eq(c.player_data.value_of(player, "missing", "dflt"), "dflt", "value_of fallback")
	done()


func test_game_data_etag_cache() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"])
	t.on("GET /player-data/game", 200, {"data": {"motd": {"value": "hi", "version": 1, "updatedAt": "2026-11-15T00:00:00.000Z"}}}, {"ETag": "W/\"pd-abc\""})
	t.on("GET /player-data/game", 304, null, {"ETag": "W/\"pd-abc\""})
	var r: SVResult = await c.player_data.get_game_data()
	check_ok(r, "first read")
	check(not r.not_modified, "fresh")
	check_eq(r.etag, "W/\"pd-abc\"", "etag")
	var first = r.data
	r = await c.player_data.get_game_data()
	if not check_ok(r, "second read"):
		return
	check(r.not_modified, "not_modified")
	check_eq(r.data, first, "the kept copy")
	var sent: Array = t.sent("GET /player-data/game")
	if check_eq(sent.size(), 2, "two requests"):
		check_eq(FakeTransport.header(sent[0], "If-None-Match"), "", "no If-None-Match the first time")
		check_eq(FakeTransport.header(sent[1], "If-None-Match"), "W/\"pd-abc\"", "If-None-Match the second time")
	# The kept copy is a copy: changing what was handed out changes nothing.
	r.data["motd"]["value"] = "changed"
	r = await c.player_data.get_game_data()
	if check_ok(r, "third read"):
		check_eq(r.data["motd"]["value"], "hi", "the cache is not shared with callers")
	done()


func test_public_data_is_cached_and_anonymous() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	t.on("GET /player-data/games/org_K/public", 200, {"data": {"motd": {"value": "x", "version": 1, "updatedAt": "z"}}}, {"ETag": "W/\"e1\""})
	t.on("GET /player-data/games/org_K/public", 304)
	var r: SVResult = await c.player_data.get_public("org_K", ["motd"])
	check_ok(r, "public data before sign-in")
	r = await c.player_data.get_public("org_K", ["motd"])
	check(r.ok and r.not_modified, "304 answers the kept copy")
	var sent: Array = t.sent("GET /player-data/games/org_K/public")
	if check_eq(sent.size(), 2, "two requests"):
		check_eq(sent[1]["path"], "/player-data/games/org_K/public?keys=motd", "keys query")
		check_eq(FakeTransport.header(sent[1], "Authorization"), "", "no credential")
	done()


func test_inc_options_form() -> void:
	var f := fakes()
	var c = make_client(f)
	var positional: Dictionary = c.player_data.ops().inc("coins", 5, "gold", 0, 999, 3).to_body()
	var named: Dictionary = c.player_data.ops().inc("coins", 5, {"field": "gold", "min": 0, "max": 999, "if_version": 3}).to_body()
	check_eq(named, positional, "the options form builds the same op")
	var only_version = c.player_data.ops().inc("coins", 1, {"if_version": 2})
	check_eq(only_version.to_body()["ops"][0], {"op": "inc", "store": "player", "key": "coins", "by": 1, "ifVersion": 2}, "any subset of the options")
	check(only_version.all_have_if_version(), "if_version from the options counts")
	check(c.player_data.ops().inc("coins", 1).get_error().is_empty(), "no options at all")
	check(not c.player_data.ops().inc("coins", 1, {"maximum": 5}).get_error().is_empty(), "an unknown option is refused")
	check(not c.player_data.ops().inc("coins", 1, {"min": "0"}).get_error().is_empty(), "min must be an int")
	check(not c.player_data.ops().inc("coins", 1, {"if_version": "3"}).get_error().is_empty(), "if_version must be an int")
	check(not c.player_data.ops().inc("coins", 1, 7).get_error().is_empty(), "the third argument is a field or the options")
	done()
