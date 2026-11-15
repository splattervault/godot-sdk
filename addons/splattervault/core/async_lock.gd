extends RefCounted
## Internal: lets one coroutine at a time through (await acquire(), then release()). Waiters queue in order; each has
## its own ticket, emitted once, and release() hands the lock straight to the next one.


class _Ticket:
	signal go


## True while someone holds the lock.
var held: bool = false

var _queue: Array = []


## Waits until the lock is free, then takes it (await it).
func acquire() -> void:
	if not held:
		held = true
		return
	var ticket := _Ticket.new()
	_queue.append(ticket)
	await ticket.go


## Frees the lock, or hands it to the next waiter (which then holds it).
func release() -> void:
	if _queue.is_empty():
		held = false
		return
	var next: _Ticket = _queue.pop_front()
	next.go.emit()
