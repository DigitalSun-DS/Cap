package effect

import "core:testing"

@(test)
test_names_round_trip :: proc(t: ^testing.T) {
	ids := [?]Id{.None, .Grade, .Crossfade, .Camera}
	for id in ids {
		got, ok := id_from_name(name(id))
		testing.expect(t, ok, "a known name parses")
		testing.expect(t, got == id, "the id round-trips through its name")
	}
	_, ok := id_from_name("missing")
	testing.expect(t, !ok, "an unknown name is rejected")
}

@(test)
test_capability_covers_current_version :: proc(t: ^testing.T) {
	cap, ok := capability(.Grade)
	testing.expect(t, ok, "grade is a capability")
	testing.expect(t, cap.min_version == 1 && cap.max_version == GRADE_VERSION, "the range spans the current version")
	testing.expect(t, supported(.Grade, GRADE_VERSION), "the current version is supported")
	testing.expect(t, !supported(.Grade, 0), "version zero is not")
	testing.expect(t, !supported(.Grade, GRADE_VERSION + 1), "a newer version is not")
	testing.expect(t, supported(.None, 0), "no effect is always supported")
	_, ok = capability(.None)
	testing.expect(t, !ok, "no effect is not a capability")

	new_ids := [?]Id{.Crossfade, .Camera}
	for id in new_ids {
		info, found := capability(id)
		testing.expect(t, found, "every effect is a capability")
		testing.expect(t, info.min_version == 1 && info.max_version == 1, "the new effects start at version 1")
		testing.expect(t, supported(id, 1), "version 1 is supported")
		testing.expect(t, !supported(id, 0) && !supported(id, 2), "other versions are not")
	}
}

@(test)
test_resolve_rejects_an_unsupported_version :: proc(t: ^testing.T) {
	ref := Ref{id = .Grade, version = GRADE_VERSION + 1, params = grade_params(DEFAULT_GRADE)}
	_, ok := resolve(ref)
	testing.expect(t, !ok, "an unsupported version does not resolve")
	ref.version = GRADE_VERSION
	resolved, resolves := resolve(ref)
	testing.expect(t, resolves, "the current version resolves")
	testing.expect(t, resolved.id == .Grade, "the id survives")
}

@(test)
test_resolve_normalizes_parameters :: proc(t: ^testing.T) {
	ref := grade_ref({exposure = 100, contrast = -1, saturation = 0.5})
	testing.expect(t, ref.params[0] == GRADE_EXPOSURE_LIMIT, "exposure clamps high")
	testing.expect(t, ref.params[1] == 0, "contrast clamps low")
	testing.expect(t, ref.params[2] == 0.5, "saturation stays in range")
	resolved, ok := resolve({id = .Grade, version = GRADE_VERSION, params = {100, -1, 0.5, 0}})
	testing.expect(t, ok, "the ref resolves")
	testing.expect(t, resolved.params == ref.params, "resolve normalizes")
}

@(test)
test_grade_params_round_trip :: proc(t: ^testing.T) {
	grade := Grade{exposure = 0.5, contrast = 1.5, saturation = 0.25}
	back := grade_from_params(grade_params(grade))
	testing.expect(t, back == grade, "grade params round-trip")
}

@(test)
test_crossfade_normalizes_duration :: proc(t: ^testing.T) {
	ref := crossfade_ref({duration = 0})
	testing.expect(t, ref.params[CROSSFADE_DURATION_PARAM] == CROSSFADE_DURATION_MIN, "zero clamps to the minimum")
	ref = crossfade_ref({duration = -1})
	testing.expect(t, ref.params[CROSSFADE_DURATION_PARAM] == CROSSFADE_DURATION_MIN, "a negative duration clamps to the minimum")
	ref = crossfade_ref({duration = 100})
	testing.expect(t, ref.params[CROSSFADE_DURATION_PARAM] == CROSSFADE_DURATION_MAX, "a large duration clamps to the maximum")
	ref = crossfade_ref({duration = 1.5})
	testing.expect(t, ref.params[CROSSFADE_DURATION_PARAM] == 1.5, "a duration in range is kept")

	resolved, ok := resolve({id = .Crossfade, version = CROSSFADE_VERSION, params = {0, 0, 0, 0}})
	testing.expect(t, ok, "the crossfade resolves")
	testing.expect(t, resolved.params[CROSSFADE_DURATION_PARAM] == CROSSFADE_DURATION_MIN, "resolve normalizes the duration")
}

@(test)
test_camera_normalizes_zoom_and_centre :: proc(t: ^testing.T) {
	ref := camera_ref({zoom_start = 0.5, zoom_end = 100, centre_x = -1, centre_y = 2})
	testing.expect(t, ref.params[CAMERA_ZOOM_START_PARAM] == CAMERA_ZOOM_MIN, "zoom below one clamps up")
	testing.expect(t, ref.params[CAMERA_ZOOM_END_PARAM] == CAMERA_ZOOM_MAX, "zoom above the limit clamps down")
	testing.expect(t, ref.params[CAMERA_CENTRE_X_PARAM] == CAMERA_CENTRE_MIN, "a centre below zero clamps")
	testing.expect(t, ref.params[CAMERA_CENTRE_Y_PARAM] == CAMERA_CENTRE_MAX, "a centre above one clamps")

	ref = camera_ref({zoom_start = 2.5, zoom_end = 3, centre_x = 0.25, centre_y = 0.75})
	testing.expect(t, ref.params == Params{2.5, 3, 0.25, 0.75}, "values in range are kept")
}

@(test)
test_default_refs_use_effect_defaults :: proc(t: ^testing.T) {
	testing.expect(t, default_ref(.Crossfade).params == crossfade_params(DEFAULT_CROSSFADE), "crossfade defaults")
	testing.expect(t, default_ref(.Camera).params == camera_params(DEFAULT_CAMERA), "camera defaults")
	testing.expect(t, default_ref(.Crossfade).version == CROSSFADE_VERSION, "crossfade version")
	testing.expect(t, default_ref(.Camera).version == CAMERA_VERSION, "camera version")
}

@(test)
test_new_effect_params_round_trip :: proc(t: ^testing.T) {
	crossfade := Crossfade{duration = 2.25}
	testing.expect(t, crossfade_from_params(crossfade_params(crossfade)) == crossfade, "crossfade params round-trip")
	camera := Camera{zoom_start = 1.5, zoom_end = 4, centre_x = 0.1, centre_y = 0.9}
	testing.expect(t, camera_from_params(camera_params(camera)) == camera, "camera params round-trip")
}

@(test)
test_none_is_the_zero_effect :: proc(t: ^testing.T) {
	resolved := none()
	testing.expect(t, resolved.id == .None, "none has no id")
	testing.expect(t, resolved.params == Params{}, "none has zero params")
	ref, ok := resolve({id = .None, version = 9, params = {1, 2, 3, 4}})
	testing.expect(t, ok && ref == none(), "none resolves regardless of version")
}
