package effect

import "core:testing"

@(test)
test_names_round_trip :: proc(t: ^testing.T) {
	ids := [?]Id{.None, .Grade}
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
test_none_is_the_zero_effect :: proc(t: ^testing.T) {
	resolved := none()
	testing.expect(t, resolved.id == .None, "none has no id")
	testing.expect(t, resolved.params == Params{}, "none has zero params")
	ref, ok := resolve({id = .None, version = 9, params = {1, 2, 3, 4}})
	testing.expect(t, ok && ref == none(), "none resolves regardless of version")
}
