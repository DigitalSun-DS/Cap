package main

import "core:testing"

import "../../src/audio_graph"
import "../../src/audio_ring"
import "../../src/audio_sink"
import "../../src/app_actions"
import "../../src/cap_project"
import "../../src/capture_geometry"
import "../../src/capture_options"
import "../../src/child"
import "../../src/cli"
import "../../src/editor_state"
import "../../src/export"
import "../../src/ffmpeg"
import "../../src/harness"
import "../../src/history"
import "../../src/job"
import "../../src/media"
import "../../src/media_ffmpeg"
import "../../src/mf/format"
import "../../src/model"
import "../../src/options"
import "../../src/playback_engine"
import "../../src/player_state"
import "../../src/ppm"
import "../../src/preview_audio_engine"
import "../../src/preview_policy"
import "../../src/recorder/audio_align"
import "../../src/recorder/loop"
import "../../src/recorder/pacing"
import "../../src/recorder/queue"
import "../../src/recorder/session_engine"
import "../../src/recorder/session_state"
import "../../src/recorder/wav"
import "../../src/render_check"
import "../../src/scene"
import "../../src/scrub"
import "../../src/settings"
import "../../src/suite"
import "../../src/testargs"

SUITE_PATHS :: [?]string {
	audio_graph.SUITE_PATH,
	audio_ring.SUITE_PATH,
	audio_sink.SUITE_PATH,
	app_actions.SUITE_PATH,
	cap_project.SUITE_PATH,
	capture_geometry.SUITE_PATH,
	capture_options.SUITE_PATH,
	child.SUITE_PATH,
	cli.SUITE_PATH,
	editor_state.SUITE_PATH,
	export.SUITE_PATH,
	ffmpeg.SUITE_PATH,
	harness.SUITE_PATH,
	history.SUITE_PATH,
	job.SUITE_PATH,
	media.SUITE_PATH,
	media_ffmpeg.SUITE_PATH,
	format.SUITE_PATH,
	model.SUITE_PATH,
	options.SUITE_PATH,
	playback_engine.SUITE_PATH,
	player_state.SUITE_PATH,
	ppm.SUITE_PATH,
	preview_audio_engine.SUITE_PATH,
	preview_policy.SUITE_PATH,
	audio_align.SUITE_PATH,
	loop.SUITE_PATH,
	pacing.SUITE_PATH,
	queue.SUITE_PATH,
	session_engine.SUITE_PATH,
	session_state.SUITE_PATH,
	wav.SUITE_PATH,
	render_check.SUITE_PATH,
	scene.SUITE_PATH,
	scrub.SUITE_PATH,
	settings.SUITE_PATH,
	suite.SUITE_PATH,
	testargs.SUITE_PATH,
}

@(test)
test_suite_paths_cover_every_registered_suite :: proc(t: ^testing.T) {
	registered := 0
	for spec in harness.test_specs() {
		if spec.scope != .Package {
			continue
		}
		registered += 1
		found := false
		for path in SUITE_PATHS {
			if path == spec.package_path {
				found = true
				break
			}
		}
		testing.expectf(t, found, "the aggregate inventory is missing %s", spec.package_path)
	}
	testing.expectf(t, len(SUITE_PATHS) == registered, "the aggregate lists %d packages but the registry has %d", len(SUITE_PATHS), registered)
}

@(test)
test_suite_paths_are_unique :: proc(t: ^testing.T) {
	for path, index in SUITE_PATHS {
		for other, other_index in SUITE_PATHS {
			if index == other_index {
				continue
			}
			testing.expectf(t, path != other, "duplicate suite path %q", path)
		}
	}
}
