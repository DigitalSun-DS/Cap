package main

import "core:os"
import "core:path/filepath"
import "core:strings"

timeline_test :: proc() {
	test_begin("timeline", .Software)

	media := test_path("timeline-test-media.mp4")
	defer delete(media)
	project_file := test_path("timeline-test.capodin.json")
	defer delete(project_file)

	if !test_require(os.write_entire_file(media, []u8{0}), "could not create %s", media) {
		test_end()
		return
	}
	defer os.remove(media)
	defer os.remove(project_file)

	timeline: Timeline
	defer timeline_clear(&timeline)
	source := timeline_add_source(&timeline, media, 10, 1920, 1080, 30, true)
	_ = timeline_add_clip(&timeline, source, 1, 5, 1)

	ok := true
	ok &= test_require(abs(timeline_duration(&timeline) - 4) < 1e-9, "initial duration")
	index, source_time := timeline_at(&timeline, 2)
	ok &= test_require(index == 0 && abs(source_time - 3) < 1e-9, "initial lookup")

	new_index, split := timeline_split(&timeline, 1.5)
	ok &= test_require(split && new_index == 1, "split")
	ok &= test_require(abs(timeline.clips[0].source_in - 1) < 1e-9, "split left in")
	ok &= test_require(abs(timeline.clips[0].source_out - 2.5) < 1e-9, "split left out")
	ok &= test_require(abs(timeline.clips[1].source_in - 2.5) < 1e-9, "split right in")
	ok &= test_require(abs(timeline.clips[1].source_out - 5) < 1e-9, "split right out")
	ok &= test_require(abs(timeline_duration(&timeline) - 4) < 1e-9, "duration after split")

	_ = timeline_trim_start(&timeline, 0, 1.5)
	ok &= test_require(abs(timeline_duration(&timeline) - 3.5) < 1e-9, "duration after trim start")
	_ = timeline_trim_end(&timeline, 1, 4)
	ok &= test_require(abs(timeline_duration(&timeline) - 2.5) < 1e-9, "duration after trim end")

	index, source_time = timeline_at(&timeline, 1.25)
	ok &= test_require(index == 1 && abs(source_time - 2.75) < 1e-9, "lookup after trims")

	ok &= test_require(timeline_delete(&timeline, 0), "delete first clip")
	ok &= test_require(len(timeline.clips) == 1, "one clip after delete")
	ok &= test_require(abs(timeline.clips[0].source_in - 2.5) < 1e-9, "survivor source_in")

	timeline.sources[0].mic = {
		path     = strings.clone(media),
		duration = 2.5,
		start    = -0.25,
		gain     = 0.5,
	}
	timeline.sources[0].system = {
		path     = strings.clone(media),
		duration = 1.5,
		start    = 0.125,
		gain     = 0,
	}

	saved, save_err := project_save(project_file, &timeline, "timeline-test")
	if !test_require(saved, "save: %s", save_err) {
		test_end()
		return
	}

	loaded, name, loaded_ok, load_err := project_load(project_file)
	defer timeline_clear(&loaded)
	defer delete(name)
	if !test_require(loaded_ok, "load: %s", load_err) {
		test_end()
		return
	}

	ok &= test_require(name == "timeline-test", "project name")
	ok &= test_require(len(loaded.sources) == 1, "project source count")
	ok &= test_require(len(loaded.clips) == 1, "project clip count")
	ok &= test_require(abs(timeline_duration(&loaded) - 1.5) < 1e-9, "project duration")
	ok &= test_require(filepath.base(loaded.sources[0].mic.path) == "timeline-test-media.mp4", "mic path")
	ok &= test_require(abs(loaded.sources[0].mic.duration - 2.5) < 1e-9, "mic duration")
	ok &= test_require(abs(loaded.sources[0].mic.start + 0.25) < 1e-9, "mic start")
	ok &= test_require(abs(f64(loaded.sources[0].mic.gain) - 0.5) < 1e-9, "mic gain")
	ok &= test_require(abs(loaded.sources[0].system.duration - 1.5) < 1e-9, "system duration")
	ok &= test_require(abs(loaded.sources[0].system.start - 0.125) < 1e-9, "system start")
	ok &= test_require(abs(f64(loaded.sources[0].system.gain)) < 1e-9, "system gain")

	loaded.clips[0].speed = 2
	ok &= test_require(abs(timeline_duration(&loaded) - 0.75) < 1e-9, "sped-up duration")
	index, source_time = timeline_at(&loaded, 0.375)
	ok &= test_require(index == 0 && abs(source_time - 3.25) < 1e-9, "sped-up lookup")

	test_metric("clips", f64(len(loaded.clips)))
	test_metric("duration_s", timeline_duration(&loaded))
	if !ok {
		test_detail("timeline-test assertions failed")
	}
	test_end()
}
