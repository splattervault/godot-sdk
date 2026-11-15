extends SceneTree
## The test runner. From the repository root:
##   godot --headless --path . --script res://test/run_tests.gd -- --unit
##   godot --headless --path . --script res://test/run_tests.gd -- --integration   (the mock must be running)
##   godot --headless --path . --script res://test/run_tests.gd -- --restart       (second run of the integration)
## Add --filter=<text> to run only tests whose "path:name" contains it. The exit code is the number of failed tests
## (at most 125); 124 means the run timed out.

const UNIT_DIR := "res://test/unit"
const SELFTEST_DIR := "res://test/selftest"
const INTEGRATION_MAIN := "res://test/integration/test_mock_flow.gd"
const INTEGRATION_RESTART := "res://test/integration/test_mock_restart.gd"
const RUN_TIMEOUT_SECONDS := 900.0


func _initialize() -> void:
	# The root enters the tree after _initialize() returns: wait one frame before adding nodes.
	await process_frame
	create_timer(RUN_TIMEOUT_SECONDS).timeout.connect(_on_timeout)
	var mode := "unit"
	var filter := ""
	for a in OS.get_cmdline_user_args():
		var arg: String = a
		if arg == "--unit":
			mode = "unit"
		elif arg == "--integration":
			mode = "integration"
		elif arg == "--restart":
			mode = "restart"
		elif arg == "--all":
			mode = "all"
		elif arg == "--selftest":
			mode = "selftest"
		elif arg.begins_with("--filter="):
			filter = arg.substr("--filter=".length())
	var scripts := []
	if mode == "unit" or mode == "all":
		scripts.append_array(_list_tests(UNIT_DIR))
	if mode == "integration" or mode == "all":
		scripts.append(INTEGRATION_MAIN)
	if mode == "restart":
		scripts.append(INTEGRATION_RESTART)
	if mode == "selftest":
		scripts.append_array(_list_tests(SELFTEST_DIR))

	print("SplatterVault Godot SDK tests (%s) on Godot %s" % [mode, Engine.get_version_info().get("string", "?")])
	var passed := 0
	var failed := 0
	for path in scripts:
		var suite_script = load(path)
		if suite_script == null or not suite_script.can_instantiate():
			print("FAIL  %s: the script does not load (see the errors above)" % path)
			failed += 1
			continue
		var suite = suite_script.new()
		suite.tree = self
		for test_name in _test_names(suite):
			var full := "%s:%s" % [str(path).get_file(), test_name]
			if not filter.is_empty() and not full.contains(filter):
				continue
			suite.failures = []
			suite.finished = false
			await suite.before_each()
			var started := Time.get_ticks_msec()
			await suite.call(test_name)
			if not suite.finished:
				# A runtime error stops the test function (Godot prints SCRIPT ERROR and carries on): never a pass.
				suite.failures.append("the test stopped before its end (a script error? see SCRIPT ERROR above)")
			await suite.after_each()
			# Let freed nodes go before the next test.
			await process_frame
			var ms := Time.get_ticks_msec() - started
			var problems: Array = suite.failures
			if problems.is_empty():
				passed += 1
				print("ok    %s (%d ms)" % [full, ms])
			else:
				failed += 1
				print("FAIL  %s (%d ms)" % [full, ms])
				for p in problems:
					print("        - " + str(p))
	print("%d passed, %d failed" % [passed, failed])
	quit(mini(failed, 125))


func _list_tests(dir_path: String) -> Array:
	var out := []
	var dir := DirAccess.open(dir_path)
	if dir == null:
		print("FAIL  cannot open " + dir_path)
		return out
	for f in dir.get_files():
		var file: String = f
		if file.begins_with("test_") and file.ends_with(".gd"):
			out.append(dir_path.path_join(file))
	out.sort()
	return out


func _test_names(suite: Object) -> Array:
	var names := []
	for m in suite.get_method_list():
		var method_name := str(m.get("name", ""))
		if method_name.begins_with("test_") and not names.has(method_name):
			names.append(method_name)
	names.sort()
	return names


func _on_timeout() -> void:
	print("FAIL  the run took longer than %d s" % int(RUN_TIMEOUT_SECONDS))
	quit(124)
