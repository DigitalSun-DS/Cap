package export

import "core:testing"

import "../model"

@(test)
test_command_prefers_cancel_then_empty :: proc(t: ^testing.T) {
	testing.expect_value(t, command(true, 0), Command.Cancel)
	testing.expect_value(t, command(true, 3), Command.Cancel)
	testing.expect_value(t, command(false, 0), Command.Empty)
	testing.expect_value(t, command(false, 3), Command.Choose_Path)
}

@(test)
test_default_name_uses_the_project_or_a_fallback :: proc(t: ^testing.T) {
	named := default_name("trip")
	defer delete(named)
	testing.expect_value(t, named, "export-trip.mp4")

	fallback := default_name("")
	defer delete(fallback)
	testing.expect_value(t, fallback, "export-timeline.mp4")
}

@(test)
test_output_path_appends_only_a_missing_extension :: proc(t: ^testing.T) {
	kept := output_path("C:/out/clip.mp4")
	defer delete(kept)
	testing.expect_value(t, kept, "C:/out/clip.mp4")

	added := output_path("C:/out/clip")
	defer delete(added)
	testing.expect_value(t, added, "C:/out/clip.mp4")

	dotted := output_path("C:/out/clip.v2")
	defer delete(dotted)
	testing.expect_value(t, dotted, "C:/out/clip.v2.mp4")
}

@(test)
test_frame_name_uses_the_project_and_milliseconds :: proc(t: ^testing.T) {
	named := frame_name("trip", 1.5)
	defer delete(named)
	testing.expect_value(t, named, "trip-frame-1.500.png")

	fallback := frame_name("", 0)
	defer delete(fallback)
	testing.expect_value(t, fallback, "timeline-frame-0.000.png")
}

@(test)
test_frame_output_path_appends_only_a_missing_extension :: proc(t: ^testing.T) {
	kept := frame_output_path("C:/out/frame.png")
	defer delete(kept)
	testing.expect_value(t, kept, "C:/out/frame.png")

	upper := frame_output_path("C:/out/frame.PNG")
	defer delete(upper)
	testing.expect_value(t, upper, "C:/out/frame.PNG")

	added := frame_output_path("C:/out/frame")
	defer delete(added)
	testing.expect_value(t, added, "C:/out/frame.png")
}

@(test)
test_snap_project_time_uses_the_program_grid_for_the_name :: proc(t: ^testing.T) {
	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	_ = model.timeline_add_source(&timeline, "a.mp4", 4, 320, 180, 30, .Present)
	track := model.timeline_track(&timeline, model.timeline_add_track(&timeline, .Media))
	_ = model.track_add_clip(track, 0, 0, 2, 1)

	testing.expect(t, abs(snap_project_time(&timeline, 1.02) - 1.0) < 1e-9, "1.02 floors to 1.000")
	testing.expect(t, abs(snap_project_time(&timeline, 0.9999) - 29.0 / 30.0) < 1e-9, "0.9999 floors to 29/30")

	named := frame_name_for(&timeline, "trip", 1.02)
	defer delete(named)
	testing.expect_value(t, named, "trip-frame-1.000.png")
}
