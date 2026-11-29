package player_state

STAGE_TOLERANCE :: 0.05

stage_matches :: proc(
	ready: bool,
	staged_path, path: string,
	staged_target, target, tolerance: f64,
) -> bool {
	return ready && staged_path == path && abs(staged_target - target) < tolerance
}

stage_request_matches :: proc(
	requesting: bool,
	request_path, path: string,
	request_target, target, tolerance: f64,
) -> bool {
	return stage_matches(requesting, request_path, path, request_target, target, tolerance)
}
