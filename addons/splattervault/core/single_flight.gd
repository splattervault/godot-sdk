extends RefCounted
## Internal: one operation in flight at a time. Callers that arrive while it runs wait for it and get its value.
## Every run has its own ticket (and signal), emitted once: a waiter that starts a new run while being resumed never
## sees a second wake-up.


class _Ticket:
	signal done(value)


## True while an operation runs.
var running: bool = false

var _ticket: _Ticket = null


## Runs [param operation] (a Callable, awaited) unless one is already running, and answers its value.
func run(operation: Callable) -> Variant:
	if running and _ticket != null:
		var waiting: _Ticket = _ticket
		return await waiting.done
	running = true
	var ticket := _Ticket.new()
	_ticket = ticket
	var value = await operation.call()
	running = false
	_ticket = null
	ticket.done.emit(value)
	return value
