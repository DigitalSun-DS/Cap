package playback_engine

import "core:testing"

@(test)
test_audio_start_due_not_presented :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(false, 1, 1, 1, 0.1, false, AUDIO_START), "no presented frame is not ready")
	testing.expect(t, audio_start_due(false, 1, 1, 1, 0.6, false, AUDIO_START), "max wait still fires")
}

@(test)
test_audio_start_due_stale_pts :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(true, 1.0, 2.0, 1.0, 0.1, false, AUDIO_START), "stale pts is not ready")
	testing.expect(t, audio_start_due(true, 1.0, 2.0, 1.0, 0.6, false, AUDIO_START), "max wait overrides stale pts")
}

@(test)
test_audio_start_due_underrun :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 0.1, 0.1, false, AUDIO_START), "an underrun waits")
	testing.expect(t, audio_start_due(true, 1.0, 1.0, AUDIO_START.prebuffer, 0.1, false, AUDIO_START), "a full prebuffer starts")
}

@(test)
test_audio_start_due_eof :: proc(t: ^testing.T) {
	testing.expect(t, audio_start_due(true, 1.0, 1.0, 0, 0.1, true, AUDIO_START), "eof bypasses the prebuffer")
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 0, 0.01, true, AUDIO_START), "eof still waits for min elapsed")
}

@(test)
test_audio_start_due_early_ready :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 1.0, 0.01, false, AUDIO_START), "a ready start waits for min elapsed")
	testing.expect(t, !audio_start_due(true, 1.0, 1.0, 1.0, AUDIO_START.min_elapsed, false, AUDIO_START), "min elapsed is exclusive")
}

@(test)
test_audio_start_due_min_elapsed :: proc(t: ^testing.T) {
	testing.expect(t, audio_start_due(true, 1.0, 1.0, 1.0, 0.06, false, AUDIO_START), "min elapsed starts")
}

@(test)
test_audio_start_due_max_wait :: proc(t: ^testing.T) {
	testing.expect(t, !audio_start_due(false, 0, 0, 0, AUDIO_START.max_wait, false, AUDIO_START), "max wait is exclusive")
	testing.expect(t, audio_start_due(false, 0, 0, 0, 0.51, false, AUDIO_START), "max wait starts regardless")
}
