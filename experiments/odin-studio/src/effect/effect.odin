package effect

SUITE_PATH :: "src/effect"

MAX_PARAMS :: 4

Id :: enum u16 {
	None,
	Grade,
	Crossfade,
	Camera,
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

CROSSFADE_VERSION :: u32(1)
CAMERA_VERSION :: u32(1)

Crossfade :: struct {
	duration: f32,
}

DEFAULT_CROSSFADE :: Crossfade {
	duration = 0.5,
}

CROSSFADE_DURATION_MIN :: f32(0.05)
CROSSFADE_DURATION_MAX :: f32(10)

CROSSFADE_DURATION_PARAM :: 0

Camera :: struct {
	zoom_start: f32,
	zoom_end:   f32,
	centre_x:   f32,
	centre_y:   f32,
}

DEFAULT_CAMERA :: Camera {
	zoom_start = 1,
	zoom_end   = 1,
	centre_x   = 0.5,
	centre_y   = 0.5,
}

CAMERA_ZOOM_MIN :: f32(1)
CAMERA_ZOOM_MAX :: f32(8)
CAMERA_CENTRE_MIN :: f32(0)
CAMERA_CENTRE_MAX :: f32(1)

CAMERA_ZOOM_START_PARAM :: 0
CAMERA_ZOOM_END_PARAM :: 1
CAMERA_CENTRE_X_PARAM :: 2
CAMERA_CENTRE_Y_PARAM :: 3

CAPABILITIES :: [3]Capability {
	{id = .Grade, min_version = 1, max_version = GRADE_VERSION},
	{id = .Crossfade, min_version = 1, max_version = CROSSFADE_VERSION},
	{id = .Camera, min_version = 1, max_version = CAMERA_VERSION},
}

none :: proc() -> Ref {
	return {id = .None}
}

name :: proc(id: Id) -> string {
	switch id {
	case .Grade:
		return "grade"
	case .Crossfade:
		return "crossfade"
	case .Camera:
		return "camera"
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
	case "crossfade":
		return .Crossfade, true
	case "camera":
		return .Camera, true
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
	case .Crossfade:
		return crossfade_params(DEFAULT_CROSSFADE)
	case .Camera:
		return camera_params(DEFAULT_CAMERA)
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
	case .Crossfade:
		out.params = crossfade_params(crossfade_normalize(crossfade_from_params(ref.params)))
	case .Camera:
		out.params = camera_params(camera_normalize(camera_from_params(ref.params)))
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

crossfade_from_params :: proc(params: Params) -> Crossfade {
	return {duration = params[CROSSFADE_DURATION_PARAM]}
}

crossfade_params :: proc(crossfade: Crossfade) -> Params {
	return {crossfade.duration, 0, 0, 0}
}

crossfade_normalize :: proc(crossfade: Crossfade) -> Crossfade {
	return {duration = clamp(crossfade.duration, CROSSFADE_DURATION_MIN, CROSSFADE_DURATION_MAX)}
}

crossfade_ref :: proc(crossfade: Crossfade) -> Ref {
	return {
		id = .Crossfade,
		version = CROSSFADE_VERSION,
		params = crossfade_params(crossfade_normalize(crossfade)),
	}
}

camera_from_params :: proc(params: Params) -> Camera {
	return {
		zoom_start = params[CAMERA_ZOOM_START_PARAM],
		zoom_end   = params[CAMERA_ZOOM_END_PARAM],
		centre_x   = params[CAMERA_CENTRE_X_PARAM],
		centre_y   = params[CAMERA_CENTRE_Y_PARAM],
	}
}

camera_params :: proc(camera: Camera) -> Params {
	return {camera.zoom_start, camera.zoom_end, camera.centre_x, camera.centre_y}
}

camera_normalize :: proc(camera: Camera) -> Camera {
	return {
		zoom_start = clamp(camera.zoom_start, CAMERA_ZOOM_MIN, CAMERA_ZOOM_MAX),
		zoom_end   = clamp(camera.zoom_end, CAMERA_ZOOM_MIN, CAMERA_ZOOM_MAX),
		centre_x   = clamp(camera.centre_x, CAMERA_CENTRE_MIN, CAMERA_CENTRE_MAX),
		centre_y   = clamp(camera.centre_y, CAMERA_CENTRE_MIN, CAMERA_CENTRE_MAX),
	}
}

camera_ref :: proc(camera: Camera) -> Ref {
	return {
		id = .Camera,
		version = CAMERA_VERSION,
		params = camera_params(camera_normalize(camera)),
	}
}
