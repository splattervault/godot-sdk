class_name SplatterVaultClock
extends RefCounted
## The SDK's clocks and waits. Replace it (option [code]clock[/code] of [code]configure()[/code]) to test time:
## extend this script and override the three functions.


## Wall-clock time, Unix seconds. Compared only with the API's times (Retry-After dates, Date headers, expiry).
func now() -> float:
	return Time.get_unix_time_from_system()


## Monotonic seconds since some fixed moment (a time sync never moves it): resend windows and elapsed times.
func mono() -> float:
	return Time.get_ticks_usec() / 1000000.0


## Waits [param seconds] (await it). Uses a SceneTree timer, so it needs the game's SceneTree.
func delay(seconds: float) -> void:
	if seconds <= 0.0:
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	await tree.create_timer(seconds, true, false, true).timeout
