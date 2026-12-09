package mf

import "core:testing"

@(test)
test_clean_point_ignored_when_seek_info_exists :: proc(t: ^testing.T) {
	testing.expect(
		t,
		!clean_point_is_keyframe(true, 1),
		"a decoder clean point is not container truth when seek info exists",
	)
	testing.expect(t, !clean_point_is_keyframe(true, 0), "no clean point with seek info")
}

@(test)
test_clean_point_honored_without_seek_info :: proc(t: ^testing.T) {
	testing.expect(
		t,
		clean_point_is_keyframe(false, 1),
		"without seek info a clean point marks a keyframe",
	)
	testing.expect(t, !clean_point_is_keyframe(false, 0), "a zero clean point is not a keyframe")
}

@(test)
test_gop_probe_cache_containment :: proc(t: ^testing.T) {
	testing.expect(t, gop_probe_cached(100, 200, true, 100), "the low bound is inside")
	testing.expect(t, gop_probe_cached(100, 200, true, 199), "just below the high bound is inside")
	testing.expect(t, !gop_probe_cached(100, 200, true, 200), "the high bound is exclusive")
	testing.expect(t, !gop_probe_cached(100, 200, true, 99), "below the low bound is outside")
	testing.expect(t, !gop_probe_cached(100, 200, false, 150), "an invalid cache never contains")
}

@(test)
test_propvariant_time_only_reads_i8 :: proc(t: ^testing.T) {
	value := PROPVARIANT{vt = VT_I8}
	value.value.hVal = 12345
	ts, ok := propvariant_time(value)
	testing.expect(t, ok)
	testing.expect_value(t, ts, i64(12345))

	empty := PROPVARIANT{}
	_, found := propvariant_time(empty)
	testing.expect(t, !found, "an empty variant carries no time")
}
