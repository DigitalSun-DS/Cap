package frame_budget

import "core:sync"

// One shared reservation ledger for the frame producers, ordered by what the
// user is looking at. An owner reserves bytes for a resource it actually holds
// and releases them when that resource is destroyed.
//
// Program is never denied: a dropped program frame is a visible stall, so its
// reservation commits even over the limit. Every other class is admitted only
// inside its cap and the remaining budget; a denial changes nothing. Caps give
// Program and Composite their floors, while Scrub and Export are elastic in the
// remainder. This is a ledger, not an eviction engine: it never frees a
// resource for another owner.

SUITE_PATH :: "src/frame_budget"

Priority :: enum u8 {
	Program,
	Composite,
	Scrub,
	Export,
	// Speculative forward reads: admitted only from what the higher classes
	// leave, and dropped rather than evicting a requested frame.
	Prefetch,
}

PRIORITY_COUNT :: 5

PROGRAM_CAPACITY :: 64 << 20
COMPOSITE_CAPACITY :: 64 << 20
SCRUB_CAPACITY :: 96 << 20
EXPORT_CAPACITY :: 64 << 20
PREFETCH_CAPACITY :: 32 << 20
DEFAULT_LIMIT :: PROGRAM_CAPACITY + COMPOSITE_CAPACITY + SCRUB_CAPACITY + EXPORT_CAPACITY + PREFETCH_CAPACITY

Config :: struct {
	limit: int,
	// Zero means uncapped. A cap keeps one class from consuming the whole
	// budget and so leaves a floor for the classes below it.
	caps: [PRIORITY_COUNT]int,
}

State :: struct {
	config: Config,
	used:   [PRIORITY_COUNT]int,
	total:  int,
}

// The outcome of one reservation. A denial changes no accounting.
Decision :: struct {
	admitted:    bool,
	over_budget: bool,
}

default_config :: proc() -> Config {
	config: Config
	config.limit = DEFAULT_LIMIT
	config.caps[Priority.Program] = PROGRAM_CAPACITY
	config.caps[Priority.Composite] = COMPOSITE_CAPACITY
	config.caps[Priority.Scrub] = SCRUB_CAPACITY
	config.caps[Priority.Export] = EXPORT_CAPACITY
	config.caps[Priority.Prefetch] = PREFETCH_CAPACITY
	return config
}

init :: proc(config: Config) -> State {
	return {config = valid_config(config)}
}

init_default :: proc() -> State {
	return init(default_config())
}

valid_config :: proc(config: Config) -> Config {
	result := config
	result.limit = max(result.limit, 0)
	for index in 0 ..< PRIORITY_COUNT {
		result.caps[index] = max(result.caps[index], 0)
	}
	return result
}

limit :: proc(state: ^State) -> int {
	return state.config.limit
}

usage :: proc(state: ^State, priority: Priority) -> int {
	return state.used[priority]
}

total_usage :: proc(state: ^State) -> int {
	return state.total
}

over_budget :: proc(state: ^State) -> bool {
	return state.total > state.config.limit
}

add_bytes :: proc(a, b: int) -> int {
	if b > 0 && a > max(int) - b {
		return max(int)
	}
	if b < 0 && a < min(int) - b {
		return min(int)
	}
	return a + b
}

// Program always succeeds through commit. A lower class is admitted only when
// its cap and the remaining budget allow it; otherwise it is denied and the
// ledger is unchanged.
reserve :: proc(state: ^State, priority: Priority, bytes: int) -> Decision {
	size := max(bytes, 0)
	if size == 0 {
		return {admitted = true, over_budget = over_budget(state)}
	}
	if priority == .Program {
		return commit(state, priority, size)
	}
	cap := state.config.caps[priority]
	if cap > 0 && add_bytes(state.used[priority], size) > cap {
		return {}
	}
	if add_bytes(state.total, size) > state.config.limit {
		return {}
	}
	state.used[priority] = add_bytes(state.used[priority], size)
	state.total = add_bytes(state.total, size)
	return {admitted = true, over_budget = over_budget(state)}
}

// Adds bytes even when the budget cannot admit them. The owner uses it when it
// must hold a resource (a program frame, or a pinned cache entry that cannot be
// evicted); the over-budget state is reported, never hidden.
commit :: proc(state: ^State, priority: Priority, bytes: int) -> Decision {
	size := max(bytes, 0)
	state.used[priority] = add_bytes(state.used[priority], size)
	state.total = add_bytes(state.total, size)
	return {admitted = true, over_budget = over_budget(state)}
}

// Returns bytes to the ledger. A release larger than the class usage is clamped
// so accounting cannot go negative.
release :: proc(state: ^State, priority: Priority, bytes: int) {
	size := clamp(bytes, 0, state.used[priority])
	state.used[priority] -= size
	state.total = max(state.total - size, 0)
}

reset :: proc(state: ^State) {
	state.used = {}
	state.total = 0
}

// Shared is the process-wide admission point. The app creates one and passes the
// pointer to every owner; tests create their own instance so tier-0 packages
// stay isolated. Owners must not store a pointer to their own embedded ledger:
// a copied owner would then point at the old copy.
Shared :: struct {
	mutex: sync.Mutex,
	state: State,
}

shared_init :: proc(config: Config) -> Shared {
	return {state = init(config)}
}

shared_init_default :: proc() -> Shared {
	return shared_init(default_config())
}

shared_reserve :: proc(shared: ^Shared, priority: Priority, bytes: int) -> Decision {
	sync.lock(&shared.mutex)
	defer sync.unlock(&shared.mutex)
	return reserve(&shared.state, priority, bytes)
}

shared_commit :: proc(shared: ^Shared, priority: Priority, bytes: int) -> Decision {
	sync.lock(&shared.mutex)
	defer sync.unlock(&shared.mutex)
	return commit(&shared.state, priority, bytes)
}

shared_release :: proc(shared: ^Shared, priority: Priority, bytes: int) {
	sync.lock(&shared.mutex)
	defer sync.unlock(&shared.mutex)
	release(&shared.state, priority, bytes)
}

shared_usage :: proc(shared: ^Shared, priority: Priority) -> int {
	sync.lock(&shared.mutex)
	defer sync.unlock(&shared.mutex)
	return shared.state.used[priority]
}

shared_total :: proc(shared: ^Shared) -> int {
	sync.lock(&shared.mutex)
	defer sync.unlock(&shared.mutex)
	return shared.state.total
}

shared_limit :: proc(shared: ^Shared) -> int {
	sync.lock(&shared.mutex)
	defer sync.unlock(&shared.mutex)
	return shared.state.config.limit
}
