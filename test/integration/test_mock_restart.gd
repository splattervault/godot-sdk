extends "res://test/support/test_case.gd"
## The second run of the integration (a new process): the email sign-in and the SplatterVault sign-in left by
## test_mock_flow.gd come back with restore(), then sign-out ends them. Run with --restart after --integration.

const MockApi = preload("mock_api.gd")
const SpyTransport = preload("spy_transport.gd")
const STORAGE_DIR := "user://sv-integration"
const MARKER := "user://sv-integration-expected.json"
const SV_STORAGE_DIR := "user://sv-integration-splattervault"
const SV_MARKER := "user://sv-integration-splattervault-expected.json"


func test_restart_restores_the_session_then_signs_out() -> void:
	var mock = MockApi.new(tree.root)
	if not check(await mock.healthy(), "the mock answers at %s" % mock.root_url):
		return
	if not check(FileAccess.file_exists(MARKER), "run --integration first (no marker from the first run)"):
		return
	var expected = JSON.parse_string(FileAccess.get_file_as_string(MARKER))
	if not check(typeof(expected) == TYPE_DICTIONARY, "the marker is readable"):
		return
	var spy := SpyTransport.new(tree.root, mock.base_url)
	var options := {"base_url": mock.base_url, "storage": FileStorage.new(STORAGE_DIR), "transport": spy, "logger": Callable(self, "_quiet_log")}
	var c = make_client(options, mock.game_id)

	var method: SVResult = await c.auth.get_last_sign_in_method()
	check_eq(method.data, "email", "the last sign-in was the email one")
	var mark := spy.mark()
	var r: SVResult = await c.auth.restore()
	if not check_ok(r, "restore"):
		return
	check(r.data == true, "restored without asking the player")
	check_eq(c.auth.get_player_id(), str(expected.get("player_id")), "the same player as the first run")
	check_eq(c.auth.get_method(), "email", "as the email sign-in")
	check_eq(spy.since(mark, "POST /player-auth/refresh").size(), 1, "with its stored refresh token")
	r = await c.auth.get_me()
	check_ok(r, "me after the restart")
	var resumed: SVResult = await c.store.resume_pending()
	check(resumed.ok and data_size(resumed) == 0, "nothing was left pending")

	mark = spy.mark()
	r = await c.auth.sign_out()
	check_ok(r, "sign out")
	check(not c.auth.is_signed_in(), "nobody signed in")
	check_eq(spy.since(mark, "POST /player-auth/sign-out").size(), 1, "the server sign-out was sent")
	if spy.since(mark, "POST /player-auth/sign-out").size() == 1:
		check_eq(spy.since(mark, "POST /player-auth/sign-out")[0]["status"], 204, "204")
	r = await c.auth.restore()
	check(r.ok and r.data == false, "a signed-out device restores nobody")
	var next = make_client(options, mock.game_id)
	r = await next.auth.restore()
	check(r.ok and r.data == false, "also on the next launch")
	# The guest secret stays (sign_out() keeps it unless asked): the guest can still come back.
	var has: SVResult = await next.auth.has_guest_on_device()
	check(has.ok and has.data == true, "the guest secret stayed")

	FileStorage.new(STORAGE_DIR).clear_all()
	DirAccess.remove_absolute(MARKER)
	done()


func test_restart_restores_the_splattervault_sign_in() -> void:
	var mock = MockApi.new(tree.root)
	if not check(await mock.healthy(), "the mock answers at %s" % mock.root_url):
		return
	if not check(FileAccess.file_exists(SV_MARKER), "run --integration first (no SplatterVault marker from the first run)"):
		return
	var expected = JSON.parse_string(FileAccess.get_file_as_string(SV_MARKER))
	if not check(typeof(expected) == TYPE_DICTIONARY, "the marker is readable"):
		return
	var spy := SpyTransport.new(tree.root, mock.base_url)
	var options := {"base_url": mock.base_url, "storage": FileStorage.new(SV_STORAGE_DIR), "transport": spy, "logger": Callable(self, "_quiet_log")}
	var c = make_client(options, mock.game_id)

	var method: SVResult = await c.auth.get_last_sign_in_method()
	check_eq(method.data, "splattervault", "the last sign-in was the SplatterVault one")
	var mark := spy.mark()
	var r: SVResult = await c.auth.restore()
	if not check_ok(r, "restore"):
		return
	check(r.data == true, "restored without asking the player")
	check_eq(c.auth.get_player_id(), str(expected.get("player_id")), "the same player as the first run")
	check_eq(c.auth.get_method(), "splattervault", "as a SplatterVault sign-in")
	check_eq(spy.since(mark, "POST /player-auth/refresh").size(), 1, "with its stored refresh token")
	check_eq(spy.since(mark, "POST /player-auth/splattervault/activation").size(), 0, "no new code")
	r = await c.auth.get_me()
	if check_ok(r, "me after the restart"):
		check(c.auth.has_identity("splattervault"), "the splattervault identity")

	mark = spy.mark()
	r = await c.auth.sign_out()
	check_ok(r, "sign out")
	check_eq(spy.since(mark, "POST /player-auth/sign-out").size(), 1, "the server sign-out was sent")
	var next = make_client(options, mock.game_id)
	r = await next.auth.restore()
	check(r.ok and r.data == false, "a signed-out device restores nobody")

	FileStorage.new(SV_STORAGE_DIR).clear_all()
	DirAccess.remove_absolute(SV_MARKER)
	done()
