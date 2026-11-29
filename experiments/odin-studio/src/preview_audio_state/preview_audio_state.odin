package preview_audio_state

SUITE_PATH :: "src/preview_audio_state"

SLOTS :: 2
NONE :: -1
MIN_ACTIVATION_BUFFERED :: 0.01

valid_slot :: proc(slot: int) -> bool {
	return slot >= 0 && slot < SLOTS
}

inactive_slot :: proc(active: int) -> (slot: int, ok: bool) {
	if !valid_slot(active) {
		return NONE, false
	}
	return SLOTS - 1 - active, true
}

activation_ready :: proc(has_worker: bool, buffered: f64, eof: bool) -> bool {
	return has_worker && (buffered > MIN_ACTIVATION_BUFFERED || eof)
}

activate :: proc(
	active, pending: int,
	has_worker: bool,
	buffered: f64,
	eof: bool,
) -> (
	old, next: int,
	ok: bool,
) {
	if !valid_slot(active) || !valid_slot(pending) || active == pending {
		return NONE, active, false
	}
	if !activation_ready(has_worker, buffered, eof) {
		return NONE, active, false
	}
	return active, pending, true
}

position :: proc(
	base_output: f64,
	read_frame: u64,
	latency_frames: u64,
	signed_latency: bool,
	rate: f64,
) -> f64 {
	if rate <= 0 {
		return base_output
	}
	if signed_latency {
		return base_output + (f64(read_frame) - f64(latency_frames)) / rate
	}
	read := read_frame
	if read > latency_frames {
		read -= latency_frames
	} else {
		read = 0
	}
	return base_output + f64(read) / rate
}
