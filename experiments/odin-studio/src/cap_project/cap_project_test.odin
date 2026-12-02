package cap_project

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import "../model"

test_root :: proc(t: ^testing.T) -> string {
	env_base := os.get_env("CAP_TEST_DIR")
	if env_base == "" {
		env_base = os.get_env("TEMP")
	}
	defer delete(env_base)
	base := env_base
	if base == "" {
		base = "."
	}
	root := fmt.aprintf("%s/cap-project-test-%d", base, time.time_to_unix_nano(time.now()))
	if err := os2.make_directory_all(root); err != nil {
		testing.expectf(t, false, "could not create %s: %v", root, err)
	}
	return root
}

dispose_root :: proc(root: string) {
	_ = os2.remove_all(root)
	delete(root)
}

write_file :: proc(t: ^testing.T, path, text: string) {
	dir := filepath.dir(path, context.temp_allocator)
	if dir != "" {
		_ = os2.make_directory_all(dir)
	}
	if !os.write_entire_file(path, transmute([]u8)text) {
		testing.expectf(t, false, "could not write %s", path)
	}
}

@(test)
test_audio_gain_applies_mute_and_decibels :: proc(t: ^testing.T) {
	testing.expect(t, cap_audio_gain(true, 0) == 0, "mute silences the track")
	testing.expect(t, cap_audio_gain(false, 0) == 1, "0 dB is unity")
	testing.expect(t, abs(cap_audio_gain(false, -6) - 0.501187) < 1e-4, "-6 dB halves the level")
	testing.expect(t, abs(cap_audio_gain(false, 6) - 1.995262) < 1e-4, "+6 dB doubles the level")
}

@(test)
test_sanitize_name_replaces_reserved_characters :: proc(t: ^testing.T) {
	clean := cap_project_sanitize_name(`  a/b\c:d*e?f"g<h>i|j  `)
	defer delete(clean)
	testing.expect(t, clean == "a_b_c_d_e_f_g_h_i_j", "reserved characters become underscores")

	blank := cap_project_sanitize_name("   ")
	defer delete(blank)
	testing.expect(t, blank == CAP_DEFAULT_NAME, "a blank name falls back to the default")

	empty := cap_project_sanitize_name("")
	defer delete(empty)
	testing.expect(t, empty == CAP_DEFAULT_NAME, "an empty name falls back to the default")
}

@(test)
test_sanitize_name_caps_the_byte_length :: proc(t: ^testing.T) {
	buffer: [400]u8
	for index in 0 ..< len(buffer) {
		buffer[index] = 'a'
	}
	clean := cap_project_sanitize_name(string(buffer[:]))
	defer delete(clean)
	testing.expect(t, len(clean) == CAP_NAME_MAX_BYTES, "the name uses the whole budget")
}

@(test)
test_content_suffix_finds_a_cap_content_path :: proc(t: ^testing.T) {
	suffix, found := cap_content_suffix("content/segments/segment-0/display.mp4")
	testing.expect(t, found, "a relative content path is found")
	testing.expect(t, suffix == "content/segments/segment-0/display.mp4", "the suffix starts at content")

	suffix, found = cap_content_suffix("/home/user/recording/content/segments/segment-0/display.mp4")
	testing.expect(t, found, "an absolute content path is found")
	testing.expect(t, suffix == "content/segments/segment-0/display.mp4", "the absolute prefix is dropped")

	_, found = cap_content_suffix("mycontent/segments/display.mp4")
	testing.expect(t, !found, "content must be a path component")
	_, found = cap_content_suffix("contentx/segments/display.mp4")
	testing.expect(t, !found, "content must end at a separator")
}

@(test)
test_resolve_media_handles_relative_and_absolute_paths :: proc(t: ^testing.T) {
	root := test_root(t)
	defer dispose_root(root)

	display := filepath.join([]string{root, "content", "segments", "segment-0", "display.mp4"}, context.temp_allocator) or_else ""
	write_file(t, display, "video")

	resolved, ok := cap_resolve_media(root, "content/segments/segment-0/display.mp4")
	testing.expect(t, ok, "a relative media path resolves")
	testing.expect(
		t,
		filepath.clean(resolved, context.temp_allocator) == filepath.clean(display, context.temp_allocator),
		"the relative path resolves under the project root",
	)

	_, ok = cap_resolve_media(root, filepath.join([]string{root, "elsewhere.mp4"}, context.temp_allocator) or_else "")
	testing.expect(t, !ok, "a missing absolute path does not resolve")

	_, ok = cap_resolve_media(root, "content/segments/segment-9/missing.mp4")
	testing.expect(t, !ok, "a missing relative path does not resolve")
}

@(test)
test_project_root_accepts_the_directory_or_meta_file :: proc(t: ^testing.T) {
	root := test_root(t)
	defer dispose_root(root)

	testing.expect(t, !cap_project_detect(root), "an empty directory is not a Cap project")

	meta_path := filepath.join([]string{root, CAP_META_FILE}, context.temp_allocator) or_else ""
	write_file(t, meta_path, "{}")

	detected, ok := cap_project_root(root)
	testing.expect(
		t,
		ok && filepath.clean(detected, context.temp_allocator) == filepath.clean(root, context.temp_allocator),
		"the project directory roots itself",
	)
	detected, ok = cap_project_root(meta_path)
	testing.expect(
		t,
		ok && filepath.clean(detected, context.temp_allocator) == filepath.clean(root, context.temp_allocator),
		"the meta file roots at its directory",
	)
}

@(test)
test_write_json_round_trips :: proc(t: ^testing.T) {
	root := test_root(t)
	defer dispose_root(root)

	path := filepath.join([]string{root, "value.json"}, context.temp_allocator) or_else ""
	ok, err := cap_write_json(path, Cap_Status{status = "ok"})
	testing.expectf(t, ok, "write failed: %s", err)

	data, read := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, read, "the written file is readable")
	loaded: Cap_Status
	unmarshal_err := json.unmarshal(data, &loaded, json.DEFAULT_SPECIFICATION, context.temp_allocator)
	testing.expect(t, unmarshal_err == nil, "the written file parses")
	testing.expect(t, loaded.status == "ok", "the written value round trips")
}

@(test)
test_write_refuses_an_existing_project :: proc(t: ^testing.T) {
	root := test_root(t)
	defer dispose_root(root)

	write_file(t, filepath.join([]string{root, CAP_META_FILE}, context.temp_allocator) or_else "", "{}")
	source := filepath.join([]string{root, "source.mp4"}, context.temp_allocator) or_else ""
	write_file(t, source, "video")

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	index := model.timeline_add_source(&timeline, source, 10, 1920, 1080, 30, .Absent)
	track := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), index, 0, 5, 1)

	ok, err := cap_project_write(root, &timeline, "again")
	testing.expect(t, !ok, "writing over a Cap project is refused")
	testing.expect(t, strings.contains(err, "already contains"), "the refusal explains why")
	testing.expect(t, os.is_file(source), "the existing media is untouched")
}

@(test)
test_write_rejects_an_empty_timeline :: proc(t: ^testing.T) {
	root := test_root(t)
	defer dispose_root(root)

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	ok, err := cap_project_write(root, &timeline, "empty")
	testing.expect(t, !ok, "an empty timeline is refused")
	testing.expect(t, strings.contains(err, "no clips"), "the refusal names the empty timeline")
}

@(test)
test_write_rejects_a_missing_source_file :: proc(t: ^testing.T) {
	root := test_root(t)
	defer dispose_root(root)

	timeline: model.Timeline
	defer model.timeline_clear(&timeline)
	missing := filepath.join([]string{root, "missing.mp4"}, context.temp_allocator) or_else ""
	index := model.timeline_add_source(&timeline, missing, 10, 1920, 1080, 30, .Absent)
	track := model.timeline_add_track(&timeline, .Media)
	_ = model.track_add_clip(model.timeline_track(&timeline, track), index, 0, 5, 1)

	ok, err := cap_project_write(root, &timeline, "missing")
	testing.expect(t, !ok, "a missing source is refused")
	testing.expect(t, strings.contains(err, "missing media"), "the refusal names the missing media")
}
