extends "res://test/support/test_case.gd"
## Storage: the encrypted user:// files, and how auth treats storage that cannot read, write or read back.

var _dir: String = ""


func before_each() -> void:
	_dir = "user://sv-unit-storage-%d" % randi()


func after_each() -> void:
	if not _dir.is_empty():
		FileStorage.new(_dir).clear_all()
		DirAccess.remove_absolute(_dir)
	await super.after_each()


func test_memory_storage_round_trip() -> void:
	var s := MemoryStorage.new()
	check_eq(s.read("k"), [true, ""], "nothing stored")
	check(s.write("k", "v"), "write")
	check_eq(s.read("k"), [true, "v"], "read back")
	check(s.remove("k"), "remove")
	check_eq(s.read("k"), [true, ""], "gone")
	done()


func test_file_storage_round_trip_and_encryption() -> void:
	var s := FileStorage.new(_dir)
	check_eq(s.read("sv4.abc.refresh_token"), [true, ""], "nothing stored")
	var secret := "svpd1_" + "Q".repeat(43)
	check(s.write("sv4.abc.device_secret", secret), "write")
	check_eq(s.read("sv4.abc.device_secret"), [true, secret], "read back")
	# Another instance (the next launch) reads it with the same salt and device id.
	check_eq(FileStorage.new(_dir).read("sv4.abc.device_secret"), [true, secret], "read by the next launch")
	# The file on disk does not hold the value in plain text.
	var dir := DirAccess.open(_dir)
	var found_plain := false
	var data_files := 0
	for name in dir.get_files():
		var file_name: String = name
		if not file_name.ends_with(".dat"):
			continue
		data_files += 1
		var raw := FileAccess.get_file_as_bytes(_dir.path_join(file_name))
		if raw.get_string_from_ascii().contains("QQQQQQQQ"):
			found_plain = true
	check_eq(data_files, 1, "one file per value")
	check(not found_plain, "the value is not in plain text")
	check(s.remove("sv4.abc.device_secret"), "remove")
	check_eq(s.read("sv4.abc.device_secret"), [true, ""], "gone")
	done()


func test_file_from_another_install_is_unreadable_not_missing() -> void:
	var s := FileStorage.new(_dir)
	check(s.write("k", "value"), "write")
	# A new salt (another install, or files copied from another device): the old file no longer decrypts.
	var w := FileAccess.open(_dir.path_join(FileStorage.SALT_FILE), FileAccess.WRITE)
	w.store_string("f".repeat(64))
	w.close()
	check_eq(FileStorage.new(_dir).read("k"), [false, ""], "unreadable, never \"nothing stored\"")
	done()


func test_complete_temp_file_is_used() -> void:
	var s := FileStorage.new(_dir)
	check(s.write("k", "first"), "write")
	var path := _dir.path_join("k".sha256_text().left(32) + ".dat")
	check(DirAccess.rename_absolute(path, path + ".tmp") == OK, "simulate a write cut before its rename")
	check_eq(FileStorage.new(_dir).read("k"), [true, "first"], "the finished temp file is read")
	done()


func test_unreadable_storage_never_makes_a_second_guest() -> void:
	var f := fakes()
	var t = f["transport"]
	var storage = f["storage"]
	storage.fail_reads = true
	var c = make_client(f)
	var failures_seen := []
	c.auth.storage_failed.connect(func(info): failures_seen.append(info))
	t.on("POST /player-auth/device/new", 200, sign_in_body("p-new", f["clock"], "device", 3600.0, {"deviceSecret": "svpd1_x"}))
	var r: SVResult = await c.auth.sign_in_as_guest()
	check_error(r, SVError.STORAGE_UNREADABLE, 0, "storage_unreadable")
	check_eq(t.count("POST /player-auth/device/new"), 0, "no new guest was made")
	check(failures_seen.size() >= 1, "storage_failed emitted")
	if failures_seen.size() >= 1:
		check_eq(failures_seen[0]["operation"], "read", "a read failed")
		check(not failures_seen[0].has("value"), "the signal never carries a value")
	r = await c.auth.restore()
	check_error(r, SVError.STORAGE_UNREADABLE, 0, "restore says unreadable, not signed out")
	# The way out: replace the guest on purpose.
	storage.fail_reads = false
	storage.unreadable_keys = {}
	r = await c.auth.create_guest("", true)
	check_ok(r, "create_guest(replace) works")
	done()


func test_secrets_are_saved_with_their_player_and_never_handed_out() -> void:
	var f := fakes()
	var t = f["transport"]
	var storage = f["storage"]
	var c = make_client(f)
	var r: SVResult = await sign_in_guest(c, t, f["clock"], "p-7")
	if not r.ok:
		return
	check(r.data["saved_to_device"], "saved")
	check(r.data["renewable"], "renewable")
	check(not r.data.has("deviceSecret") and not r.data.has("refreshToken") and not r.data.has("token"), "the result holds no secret")
	var stored := Util.parse_json(storage.value_ending("device_secret"))
	check(stored[0], "the device record is JSON")
	if stored[0]:
		check_eq(stored[1].get("player"), "p-7", "the secret is tied to its player")
		check(stored[1].get("secret") == "svpd1_guest-secret", "the secret")
	var last := Util.parse_json(storage.value_ending("last_sign_in"))
	if check(last[0], "last sign-in recorded"):
		check_eq(last[1].get("method"), "device", "last method")
	r = await sign_in_email(c, t, f["clock"], "p-8")
	var refresh := Util.parse_json(storage.value_ending("refresh_token"))
	if check(refresh[0], "refresh token stored"):
		check_eq(refresh[1].get("player"), "p-8", "the refresh token is tied to its player")
	if r.ok:
		check(not r.data.has("refreshToken"), "the email result holds no refresh token")
	done()


func test_device_secret_that_does_not_read_back_is_reported() -> void:
	var f := fakes()
	var t = f["transport"]
	var storage = f["storage"]
	storage.tamper_reads_with = "{\"secret\":\"something else\"}"
	var c = make_client(f)
	var failures_seen := []
	c.auth.storage_failed.connect(func(info): failures_seen.append(info))
	t.on("POST /player-auth/device/new", 200, sign_in_body("p-1", f["clock"], "device", 3600.0, {"deviceSecret": "svpd1_new"}))
	var r: SVResult = await c.auth.create_guest()
	check_ok(r, "the guest is signed in")
	if r.ok:
		check(not r.data["saved_to_device"], "saved_to_device is false")
		check(not r.data["renewable"], "not renewable after a restart")
	check(failures_seen.size() >= 1, "storage_failed emitted")
	storage.tamper_reads_with = ""
	r = await c.auth.retry_saving_secrets()
	check_ok(r, "retry_saving_secrets")
	check(r.data == true, "saved now")
	done()


func test_failed_refresh_token_write_keeps_the_session_in_memory() -> void:
	var f := fakes()
	var t = f["transport"]
	var storage = f["storage"]
	var c = make_client(f)
	storage.fail_writes = true
	var r: SVResult = await sign_in_email(c, t, f["clock"])
	check_ok(r, "signed in")
	if r.ok:
		check(not r.data["saved_to_device"], "not saved")
	check(c.auth.is_signed_in(), "signed in for this run")
	done()


func test_leftover_complete_temp_wins_over_the_old_file() -> void:
	var s := FileStorage.new(_dir)
	var path := _dir.path_join("k".sha256_text().left(32) + ".dat")
	check(s.write("k", "old"), "write old")
	check(DirAccess.rename_absolute(path, path + ".save") == OK, "keep the old file aside")
	await tree.create_timer(0.05).timeout  # the new value is written strictly later
	check(s.write("k", "new"), "write new")
	check(DirAccess.rename_absolute(path, path + ".a1b2c3.tmp") == OK, "leave the new value as a finished temp file")
	check(DirAccess.rename_absolute(path + ".save", path) == OK, "the old file back in place")
	check_eq(FileStorage.new(_dir).read("k"), [true, "new"], "the newest finished value wins")
	check(FileStorage.new(_dir)._temps_for(path).is_empty(), "the write was finished (no temp left)")
	check_eq(FileStorage.new(_dir).read("k"), [true, "new"], "and stays")
	done()


func test_every_write_has_its_own_temp_name() -> void:
	var s := FileStorage.new(_dir)
	var path := _dir.path_join("k".sha256_text().left(32) + ".dat")
	var a := s._temp_path_for(path)
	var b := s._temp_path_for(path)
	check(a != b, "two writes, two temp names")
	check(a.begins_with(path + ".") and a.ends_with(".tmp"), "named after the value file")
	# Two writers cut short at different moments: the newest finished value wins, every temp is cleaned up.
	check(s.write("k", "first"), "write")
	check(DirAccess.rename_absolute(path, a) == OK, "writer A left its temp")
	await tree.create_timer(0.05).timeout
	check(s.write("k", "second"), "write")
	check(DirAccess.rename_absolute(path, b) == OK, "writer B left its temp")
	check_eq(FileStorage.new(_dir).read("k"), [true, "second"], "the newest")
	check(not FileAccess.file_exists(a) and not FileAccess.file_exists(b), "both temps gone")
	check(s.write("k", "third") and s._temps_for(path).is_empty(), "a normal write leaves no temp")
	done()


func test_unfinished_temp_is_dropped() -> void:
	var s := FileStorage.new(_dir)
	var path := _dir.path_join("k".sha256_text().left(32) + ".dat")
	check(s.write("k", "kept"), "write")
	var w := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	w.store_string("half a file")
	w.close()
	check_eq(FileStorage.new(_dir).read("k"), [true, "kept"], "the finished file is read")
	check(not FileAccess.file_exists(path + ".tmp"), "the unfinished temp file is gone")
	# A damaged file that exists is unreadable, never "nothing stored".
	var d := FileAccess.open(path, FileAccess.WRITE)
	d.store_string("damaged")
	d.close()
	check_eq(FileStorage.new(_dir).read("k"), [false, ""], "unreadable")
	done()


func test_sign_out_and_erase_leave_no_temp_files() -> void:
	var f := fakes()
	f["storage"] = FileStorage.new(_dir)
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	var prefix := "sv4." + Client.default_storage_namespace(FakeTransport.BASE, GAME_ID, "").sha256_text().left(16) + "."
	var refresh_path := _dir.path_join((prefix + "refresh_token").sha256_text().left(32) + ".dat")
	var device_path := _dir.path_join((prefix + "device_secret").sha256_text().left(32) + ".dat")
	await sign_in_guest(c, t, clock, "p-1")
	await sign_in_email(c, t, clock, "p-1")
	check(FileAccess.file_exists(refresh_path), "the refresh token file")
	for p in [refresh_path + ".tmp", device_path + ".tmp"]:
		var w := FileAccess.open(p, FileAccess.WRITE)
		w.store_string("stray")
		w.close()
	t.on("POST /player-auth/sign-out", 204)
	await c.auth.sign_out()
	check(not FileAccess.file_exists(refresh_path) and not FileAccess.file_exists(refresh_path + ".tmp"), "sign-out leaves no refresh token file, temp included")
	await sign_in_guest(c, t, clock, "p-1")
	t.on("DELETE /player-auth/me", 204)
	await c.auth.erase_me()
	check(not FileAccess.file_exists(device_path) and not FileAccess.file_exists(device_path + ".tmp"), "erase leaves no guest secret file, temp included")
	done()
