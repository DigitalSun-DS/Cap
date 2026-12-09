package context_owner

// Decides who owns a shared, non-preemptive resource next. Waiters are grouped
// by class; the highest class wins, but a class that has been passed over for
// `aging` turns preempts the order so no class starves. Within a class the
// oldest ticket wins. The holder is never preempted: the policy only chooses on
// release, which keeps the serialized critical section intact.

SUITE_PATH :: "src/mf/context_owner"

Class :: enum u8 {
	Program,
	Composite,
	Scrub,
	Export,
}

CLASS_COUNT :: 4

DEFAULT_AGING :: 8

Ticket :: struct {
	class:      Class,
	seq:        u64,
	generation: u64,
}

Policy :: struct {
	aging:      int,
	waiters:    [CLASS_COUNT]int,
	skipped:    [CLASS_COUNT]int,
	grants:     [CLASS_COUNT]u64,
	head:       [CLASS_COUNT]u64,
	active:     bool,
	owner:      Class,
	turn:       Class,
	has_turn:   bool,
	generation: u64,
}

init :: proc(aging := DEFAULT_AGING) -> Policy {
	return {aging = max(aging, 0)}
}

// Drops every outstanding ticket. A waiter from the previous generation can
// never take the resource, even if the caller's device-loss latch is cleared
// later (shutdown) - otherwise a reset head would strand it forever.
reset :: proc(p: ^Policy) {
	next := p.generation + 1
	aging := p.aging
	p^ = init(aging)
	p.generation = next
}

stale :: proc(p: ^Policy, ticket: Ticket) -> bool {
	return ticket.generation != p.generation
}

waiter_count :: proc(p: ^Policy, class: Class) -> int {
	return p.waiters[class]
}

grants :: proc(p: ^Policy, class: Class) -> u64 {
	return p.grants[class]
}

owner :: proc(p: ^Policy) -> (class: Class, held: bool) {
	return p.owner, p.active
}

// Registers a waiter and returns its FIFO ticket. Every ticket is eventually
// taken or invalidated by a reset; there is no per-waiter cancel path.
enter :: proc(p: ^Policy, class: Class) -> Ticket {
	ticket := Ticket {
		class      = class,
		seq        = p.head[class] + u64(p.waiters[class]),
		generation = p.generation,
	}
	p.waiters[class] += 1
	return ticket
}

// A waiter may take the resource only when its generation is current, nobody
// holds it, it is the oldest ticket of its class, and either no turn is
// pending or the turn is its class.
can_take :: proc(p: ^Policy, ticket: Ticket) -> bool {
	if stale(p, ticket) {
		return false
	}
	if p.active {
		return false
	}
	if ticket.seq != p.head[ticket.class] {
		return false
	}
	if p.has_turn && p.turn != ticket.class {
		return false
	}
	return true
}

take :: proc(p: ^Policy, ticket: Ticket) -> bool {
	if !can_take(p, ticket) {
		return false
	}
	p.active = true
	p.owner = ticket.class
	p.grants[ticket.class] += 1
	p.head[ticket.class] += 1
	p.waiters[ticket.class] -= 1
	p.has_turn = false
	return true
}

// Releases the resource held by `class` and chooses the next turn from the
// current waiters. A release from a class that does not hold it is ignored.
release :: proc(p: ^Policy, class: Class) {
	if !p.active || p.owner != class {
		return
	}
	p.active = false
	choose(p)
}

choose :: proc(p: ^Policy) {
	any := false
	for rank in 0 ..< CLASS_COUNT {
		if p.waiters[rank] > 0 {
			any = true
			break
		}
	}
	if !any {
		p.has_turn = false
		return
	}
	best := Class.Program
	for rank in 0 ..< CLASS_COUNT {
		class := Class(rank)
		if p.waiters[class] > 0 {
			best = class
			break
		}
	}
	for rank := CLASS_COUNT - 1; rank >= 0; rank -= 1 {
		class := Class(rank)
		if p.waiters[class] == 0 {
			continue
		}
		if p.aging > 0 && p.skipped[class] >= p.aging {
			best = class
			break
		}
	}
	for rank in 0 ..< CLASS_COUNT {
		class := Class(rank)
		if p.waiters[class] == 0 {
			continue
		}
		if class == best {
			p.skipped[class] = 0
		} else {
			p.skipped[class] += 1
		}
	}
	p.turn = best
	p.has_turn = true
}
