package headless

import "../harness"
import "../testargs"

project_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_project(args.open_path, args.keep_project)
	return .Done
}

cap_project_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_cap_project(args.open_path)
	return .Done
}

cap_write_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_cap_write(args.open_path)
	return .Done
}

export_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	if args.open_project != "" {
		run_export_project(args.open_project, args.name)
	} else {
		run_export(args.open_path, args.name)
	}
	return .Done
}

thumbs_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_thumbs(args.open_path)
	return .Done
}

edit_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_edit(args.open_path)
	return .Done
}

decode_ffmpeg_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_decode_ffmpeg(args.open_path)
	return .Done
}

player_engine_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_player_engine(args.open_path)
	return .Done
}

scrub_engine_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_scrub_engine(args.open_path)
	return .Done
}

preview_audio_engine_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_preview_audio_engine(args.open_path)
	return .Done
}

record_engine_runner :: proc(_: ^testargs.Args) -> harness.Runner_Result {
	run_record_engine()
	return .Done
}

multi_track_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	run_multi_track(args.open_project)
	return .Done
}

HEADLESS_RUNNERS := [?]harness.Runner_Entry {
	{"project", project_runner},
	{"cap-project", cap_project_runner},
	{"cap-write", cap_write_runner},
	{"export", export_runner},
	{"export-cut", export_runner},
	{"export-multi", export_runner},
	{"export-pad", export_runner},
	{"export-cover", export_runner},
	{"export-zoom", export_runner},
	{"thumbs", thumbs_runner},
	{"edit", edit_runner},
	{"decode-ffmpeg", decode_ffmpeg_runner},
	{"player-engine", player_engine_runner},
	{"scrub-engine", scrub_engine_runner},
	{"preview-audio-engine", preview_audio_engine_runner},
	{"record-engine", record_engine_runner},
	{"multi-track", multi_track_runner},
}

runners :: proc() -> []harness.Runner_Entry {
	return HEADLESS_RUNNERS[:]
}
