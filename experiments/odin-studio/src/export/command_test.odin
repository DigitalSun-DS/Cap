package export

import "core:testing"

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
