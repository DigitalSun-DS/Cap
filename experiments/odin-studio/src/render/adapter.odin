package render

import "core:strings"

Adapter :: struct {
	index:     int,
	name:      string,
	vendor_id: u32,
	vram_mb:   u64,
	software:  bool,
}

Preference :: enum {
	Auto,
	Integrated,
	Discrete,
}

preference_from_name :: proc(name: string) -> Preference {
	switch {
	case strings.equal_fold(name, "integrated"):
		return .Integrated
	case strings.equal_fold(name, "discrete"):
		return .Discrete
	}
	return .Auto
}

preference_name :: proc(preference: Preference) -> string {
	#partial switch preference {
	case .Integrated:
		return "integrated"
	case .Discrete:
		return "discrete"
	}
	return "auto"
}

DISCRETE_VRAM_MB :: u64(1024)

choose_adapter :: proc(adapters: []Adapter, preference: Preference) -> (index: int, ok: bool) {
	switch preference {
	case .Discrete:
		best := -1
		best_vram: u64
		for adapter in adapters {
			if adapter.software || adapter.vram_mb < DISCRETE_VRAM_MB {
				continue
			}
			if best < 0 || adapter.vram_mb > best_vram {
				best = adapter.index
				best_vram = adapter.vram_mb
			}
		}
		if best >= 0 {
			return best, true
		}
		return 0, false
	case .Integrated:
		smallest := -1
		smallest_vram: u64
		for adapter in adapters {
			if adapter.software || adapter.vram_mb >= DISCRETE_VRAM_MB {
				continue
			}
			if smallest < 0 || adapter.vram_mb < smallest_vram {
				smallest = adapter.index
				smallest_vram = adapter.vram_mb
			}
		}
		if smallest >= 0 {
			return smallest, true
		}
		return 0, false
	case .Auto:
		return first_hardware(adapters)
	}
	return 0, false
}

first_hardware :: proc(adapters: []Adapter) -> (index: int, ok: bool) {
	for adapter in adapters {
		if !adapter.software {
			return adapter.index, true
		}
	}
	return 0, false
}

Resolution :: enum {
	Auto,
	Matched,
	Unmatched,
}

resolve_adapter_index :: proc(adapters: []Adapter, stored: string) -> (index: int, resolution: Resolution) {
	if !selection_is_explicit(stored) {
		if i, ok := choose_adapter(adapters, .Auto); ok {
			return i, .Auto
		}
		return -1, .Auto
	}
	if len(adapters) == 0 {
		return -1, .Unmatched
	}
	for adapter in adapters {
		if adapter.software {
			continue
		}
		if strings.equal_fold(adapter.name, stored) {
			return adapter.index, .Matched
		}
	}
	preference := preference_from_name(stored)
	if preference != .Auto {
		if i, ok := choose_adapter(adapters, preference); ok {
			return i, .Matched
		}
	}
	return -1, .Unmatched
}

selection_is_explicit :: proc(stored: string) -> bool {
	if stored == "" {
		return false
	}
	return !strings.equal_fold(stored, "auto")
}

POOL_BUDGET_BYTES :: u64(512 * 1024 * 1024)
POOL_MAX_FREE :: 8

Pool_State :: struct {
	free_bytes: u64,
	free_count: int,
}

pool_keep :: proc(state: Pool_State, bytes: u64) -> bool {
	if bytes == 0 || bytes > POOL_BUDGET_BYTES {
		return false
	}
	if state.free_count >= POOL_MAX_FREE {
		return false
	}
	return state.free_bytes + bytes <= POOL_BUDGET_BYTES
}

pool_bytes :: proc(width, height: int) -> u64 {
	if width <= 0 || height <= 0 {
		return 0
	}
	return u64(width) * u64(height) * 4
}
