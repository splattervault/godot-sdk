class_name SplatterVaultStorage
extends RefCounted
## Where the SDK keeps refresh tokens, the guest's device secret, the last sign-in and unanswered store changes.
## This base keeps them in memory only (lost when the game quits); the default is [SplatterVaultFileStorage].
## Pass your own (option [code]storage[/code] of [code]configure()[/code]) by extending this script, for example to
## use a platform keystore plugin.[br][br]
## Contract: [method read] answers [code][true, value][/code] ([code]""[/code] when nothing is stored) or
## [code][false, ""][/code] when the value exists but cannot be read: the SDK then never treats it as "nothing
## stored". [method write] and [method remove] answer whether they succeeded. All three are synchronous.

var _values: Dictionary = {}


## The value stored under [param key]: [code][true, value][/code], [code][true, ""][/code] when there is none, or
## [code][false, ""][/code] when it cannot be read.
func read(key: String) -> Array:
	return [true, str(_values.get(key, ""))]


## Stores [param value] under [param key]. False when it could not be stored.
func write(key: String, value: String) -> bool:
	_values[key] = value
	return true


## Deletes [param key] (true when it is gone, also when there was nothing).
func remove(key: String) -> bool:
	_values.erase(key)
	return true
