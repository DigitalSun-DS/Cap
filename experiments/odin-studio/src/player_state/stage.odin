package player_state

STAGE_TOLERANCE :: 0.05

stage_matches :: proc(
	ready: bool,
	staged_path, path: string,
	staged_target, target, tolerance: f64,
) -> bool {
	return ready && staged_path == path && abs(staged_target - target) < tolerance
}
