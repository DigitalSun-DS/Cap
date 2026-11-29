package pacing

import "core:time"

SUITE_PATH :: "src/recorder/pacing"

frames_for_span :: proc(span: time.Duration, fps: int) -> int {
	return int(time.duration_seconds(span) * f64(max(fps, 1)) + 0.5)
}

tick_due :: proc(now_ns, last_ns, interval_ns: i64) -> (due: bool, next_last_ns: i64) {
	if interval_ns <= 0 {
		return true, now_ns
	}
	if now_ns - last_ns < interval_ns {
		return false, last_ns
	}
	next := last_ns + interval_ns
	if now_ns - next >= interval_ns {
		next = now_ns
	}
	return true, next
}
