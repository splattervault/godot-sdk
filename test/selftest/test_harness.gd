extends "res://test/support/test_case.gd"
## Checks the harness itself (run.sh runs it with --selftest and expects exactly one failure): a test that a runtime
## error stops midway must count as failed, never as passed.


func test_a_passing_test() -> void:
	check(true, "nothing to check")
	done()


func test_a_runtime_error_midway_is_a_failure() -> void:
	var missing = null
	# A runtime error: Godot prints SCRIPT ERROR, stops this function and carries on. done() is never reached.
	missing.size()
	done()
