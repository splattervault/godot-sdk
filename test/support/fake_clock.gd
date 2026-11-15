extends "res://addons/splattervault/core/clock.gd"
## A clock the tests move by hand. delay() does not wait: it records the wait and moves both clocks.

var wall: float = 1800000000.0
var mono_time: float = 1000.0
## Every wait asked for, in seconds.
var delays: Array = []


func now() -> float:
	return wall


func mono() -> float:
	return mono_time


func delay(seconds: float) -> void:
	delays.append(seconds)
	advance(seconds)


## Moves both clocks forward.
func advance(seconds: float) -> void:
	wall += seconds
	mono_time += seconds
