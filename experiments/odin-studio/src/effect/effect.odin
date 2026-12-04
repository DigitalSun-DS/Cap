package effect

SUITE_PATH :: "src/effect"

MAX_PARAMS :: 4

Id :: enum u16 {
	None,
	Grade,
}

Params :: [MAX_PARAMS]f32

Ref :: struct {
	id:      Id,
	version: u32,
	params:  Params,
}

Capability :: struct {
	id:          Id,
	min_version: u32,
	max_version: u32,
}

GRADE_VERSION :: u32(1)

Grade :: struct {
	exposure:   f32,
	contrast:   f32,
	saturation: f32,
}

DEFAULT_GRADE :: Grade {
	exposure   = 0,
	contrast   = 1,
	saturation = 1,
}

GRADE_EXPOSURE_LIMIT :: f32(4)
GRADE_CONTRAST_LIMIT :: f32(4)
GRADE_SATURATION_LIMIT :: f32(4)

GRADE_EXPOSURE_PARAM :: 0
GRADE_CONTRAST_PARAM :: 1
GRADE_SATURATION_PARAM :: 2

CAPABILITIES :: [1]Capability {
	{id = .Grade, min_version = 1, max_version = GRADE_VERSION},
}

none :: proc() -> Ref {
	return {id = .None}
}

name :: proc(id: Id) -> string {
	switch id {
	case .Grade:
		return "grade"
	case .None:
	}
	return "none"
}

id_from_name :: proc(value: string) -> (Id, bool) {
	switch value {
	case "", "none":
		return .None, true
	case "grade":
		return .Grade, true
	}
	return .None, false
}

capability :: proc(id: Id) -> (Capability, bool) {
	for cap in CAPABILITIES {
		if cap.id == id {
			return cap, true
		}
	}
	return {}, false
}

default_params :: proc(id: Id) -> Params {
	switch id {
	case .Grade:
		return grade_params(DEFAULT_GRADE)
	case .None:
	}
	return {}
}

default_ref :: proc(id: Id) -> Ref {
	cap, ok := capability(id)
	if !ok {
		return none()
	}
	return {id = id, version = cap.min_version, params = default_params(id)}
}

supported :: proc(id: Id, ref_version: u32) -> bool {
	if id == .None {
		return true
	}
	cap, ok := capability(id)
	if !ok {
		return false
	}
	return ref_version >= cap.min_version && ref_version <= cap.max_version
}

resolve :: proc(ref: Ref) -> (resolved: Ref, ok: bool) {
	if ref.id == .None {
		return none(), true
	}
	if !supported(ref.id, ref.version) {
		return ref, false
	}
	return normalize(ref), true
}

normalize :: proc(ref: Ref) -> Ref {
	out := ref
	switch ref.id {
	case .Grade:
		out.params = grade_params(grade_normalize(grade_from_params(ref.params)))
	case .None:
		out = none()
	}
	return out
}

grade_from_params :: proc(params: Params) -> Grade {
	return {exposure = params[0], contrast = params[1], saturation = params[2]}
}

grade_params :: proc(grade: Grade) -> Params {
	return {grade.exposure, grade.contrast, grade.saturation, 0}
}

grade_normalize :: proc(grade: Grade) -> Grade {
	return {
		exposure = clamp(grade.exposure, -GRADE_EXPOSURE_LIMIT, GRADE_EXPOSURE_LIMIT),
		contrast = clamp(grade.contrast, 0, GRADE_CONTRAST_LIMIT),
		saturation = clamp(grade.saturation, 0, GRADE_SATURATION_LIMIT),
	}
}

grade_ref :: proc(grade: Grade) -> Ref {
	return {
		id = .Grade,
		version = GRADE_VERSION,
		params = grade_params(grade_normalize(grade)),
	}
}
