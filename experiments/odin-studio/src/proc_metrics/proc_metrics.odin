package proc_metrics

import win32 "core:sys/windows"

PROCESS_MEMORY_COUNTERS :: struct {
	cb:                              win32.DWORD,
	page_fault_count:                win32.DWORD,
	peak_working_set_size:           win32.SIZE_T,
	working_set_size:                win32.SIZE_T,
	quota_peak_paged_pool_usage:     win32.SIZE_T,
	quota_paged_pool_usage:          win32.SIZE_T,
	quota_peak_non_paged_pool_usage: win32.SIZE_T,
	quota_non_paged_pool_usage:      win32.SIZE_T,
	pagefile_usage:                  win32.SIZE_T,
	peak_pagefile_usage:             win32.SIZE_T,
}

foreign import kernel32 "system:kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	K32GetProcessMemoryInfo :: proc(
		process: win32.HANDLE,
		counters: ^PROCESS_MEMORY_COUNTERS,
		cb: win32.DWORD,
	) -> win32.BOOL ---
}

peak_rss_mb :: proc() -> f64 {
	counters: PROCESS_MEMORY_COUNTERS
	counters.cb = u32(size_of(PROCESS_MEMORY_COUNTERS))
	if !bool(K32GetProcessMemoryInfo(win32.GetCurrentProcess(), &counters, counters.cb)) {
		return 0
	}
	return f64(counters.peak_working_set_size) / (1024 * 1024)
}

cpu_seconds :: proc() -> f64 {
	created, exited, kernel, user: win32.FILETIME
	if !bool(win32.GetProcessTimes(win32.GetCurrentProcess(), &created, &exited, &kernel, &user)) {
		return 0
	}
	return (filetime_100ns(kernel) + filetime_100ns(user)) / 10_000_000
}

filetime_100ns :: proc(ft: win32.FILETIME) -> f64 {
	return f64(u64(ft.dwLowDateTime) | u64(ft.dwHighDateTime) << 32)
}
