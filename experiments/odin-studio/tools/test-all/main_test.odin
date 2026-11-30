package main

import "core:testing"

import "../../src/harness"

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
