package main

import "core:testing"

import "../../src/harness"

PACKAGES :: [?]string {
	"src/model",
	"src/editor_state",
	"src/scene",
	"src/player_state",
	"src/options",
	"src/cli",
	"src/ffmpeg",
	"src/export",
	"src/cap_project",
	"src/settings",
	"src/history",
	"src/harness",
	"src/audio_graph",
	"src/preview_policy",
	"src/capture_options",
	"src/recorder/audio_align",
	"src/recorder/pacing",
	"src/recorder/queue",
	"src/recorder/wav",
}

@(test)
test_packages_covers_every_registered_suite :: proc(t: ^testing.T) {
	registered := 0
	for spec in harness.test_specs() {
		if spec.scope != .Package {
			continue
		}
		registered += 1
		found := false
		for path in PACKAGES {
			if path == spec.package_path {
				found = true
				break
			}
		}
		testing.expectf(t, found, "the aggregate inventory is missing %s", spec.package_path)
	}
	testing.expectf(t, len(PACKAGES) == registered, "the aggregate lists %d packages but the registry has %d", len(PACKAGES), registered)
}
