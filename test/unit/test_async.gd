extends "res://test/support/test_case.gd"
## The single-flight and lock helpers: shared results, FIFO hand-over, and no double wake-up when a waiter starts a
## new run while it is being resumed.

const SingleFlight = preload("res://addons/splattervault/core/single_flight.gd")
const AsyncLock = preload("res://addons/splattervault/core/async_lock.gd")


func _slow(value: int) -> int:
	await tree.process_frame
	await tree.process_frame
	return value


func _quick(value: int) -> int:
	return value


func test_single_flight_shares_one_run() -> void:
	var sf := SingleFlight.new()
	var runs := []
	var op := func():
		runs.append(1)
		return await _slow(7)
	var results := []
	var go := func(): results.append(await sf.run(op))
	go.call()
	go.call()
	go.call()
	check(await wait_until(func(): return results.size() == 3), "three answers")
	check_eq(runs.size(), 1, "one run")
	check_eq(results, [7, 7, 7], "the same value")
	check(not sf.running, "idle again")
	done()


func test_waiter_starting_a_new_run_inside_the_wake_up() -> void:
	var sf := SingleFlight.new()
	var results := []
	# Bound outside the lambdas: Godot 4.2 resolves a method Callable named inside a lambda against a null self.
	var slow_one := _slow.bind(1)
	var quick_two := _quick.bind(2)
	var first := func(): results.append(["first", await sf.run(slow_one)])
	var chained := func():
		var a = await sf.run(slow_one)
		results.append(["chained-a", a])
		var b = await sf.run(quick_two)
		results.append(["chained-b", b])
	first.call()
	chained.call()
	check(await wait_until(func(): return results.size() == 3), "every caller answered once")
	await tree.process_frame
	check_eq(results.size(), 3, "nobody was woken twice")
	check(results.has(["first", 1]) and results.has(["chained-a", 1]) and results.has(["chained-b", 2]), "each got its own run's value: %s" % str(results))
	done()


func test_lock_hands_over_in_order() -> void:
	var lock := AsyncLock.new()
	var order := []
	var work := func(name: String, slow: bool):
		await lock.acquire()
		order.append(name + ">")
		if slow:
			await tree.process_frame
		order.append("<" + name)
		lock.release()
	work.call("a", true)
	work.call("b", false)
	work.call("c", true)
	check(await wait_until(func(): return order.size() == 6), "all three ran")
	check_eq(order, ["a>", "<a", "b>", "<b", "c>", "<c"], "one at a time, in order")
	check(not lock.held, "free again")
	done()
