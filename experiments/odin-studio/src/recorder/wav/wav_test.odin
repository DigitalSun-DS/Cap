package wav

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

test_temp_dir :: proc() -> string {
	base := os.get_env("CAP_TEST_DIR")
	if base == "" {
		base = os.get_env("TEMP")
	}
	if base == "" {
		base = os.get_env("TMP")
	}
	unique := time.time_to_unix_nano(time.now())
	dir := ""
	if base == "" {
		dir = fmt.aprintf("odin-studio-wav-test-%d", unique)
	} else {
		defer delete(base)
		dir = fmt.aprintf("%s/odin-studio-wav-test-%d", base, unique)
	}
	_ = os2.make_directory_all(dir)
	return dir
}

test_temp_path :: proc(name: string) -> string {
	dir := test_temp_dir()
	defer delete(dir)
	_ = os2.make_directory_all(dir)
	return filepath.join([]string{dir, name}) or_else strings.clone(name)
}

expect_tag :: proc(t: ^testing.T, buf: []u8, offset: int, want: string, label: string) {
	got := string(buf[offset : offset + 4])
	testing.expectf(t, got == want, "%s: tag %q, want %q", label, got, want)
}

read_u16 :: proc(buf: []u8, offset: int) -> u16 {
	return u16(buf[offset]) | u16(buf[offset + 1]) << 8
}

read_u32 :: proc(buf: []u8, offset: int) -> u32 {
	return u32(buf[offset]) |
		u32(buf[offset + 1]) << 8 |
		u32(buf[offset + 2]) << 16 |
		u32(buf[offset + 3]) << 24
}

@(test)
test_write_wav_header_matches_sample_count :: proc(t: ^testing.T) {
	path := test_temp_path("wav_header.wav")
	defer delete(path)
	defer os.remove(path)

	samples := []i16{0, 1000, -1000, 32767}
	err := write_wav(path, samples, 2, 48000)
	testing.expectf(t, err == nil, "write_wav failed: %v", err)

	buf, ok := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, ok, "read back failed")
	if !ok {
		return
	}

	data_size := len(samples) * 2
	testing.expectf(t, len(buf) == 44 + data_size, "file size %d, want %d", len(buf), 44 + data_size)
	expect_tag(t, buf, 0, "RIFF", "riff")
	testing.expectf(
		t,
		read_u32(buf, 4) == u32(36 + data_size),
		"riff size %d, want %d",
		read_u32(buf, 4),
		36 + data_size,
	)
	expect_tag(t, buf, 8, "WAVE", "wave")
	expect_tag(t, buf, 12, "fmt ", "fmt")
	testing.expectf(t, read_u32(buf, 16) == 16, "fmt size %d, want 16", read_u32(buf, 16))
	testing.expectf(t, read_u16(buf, 20) == 1, "format %d, want 1", read_u16(buf, 20))
	testing.expectf(t, read_u16(buf, 22) == 2, "channels %d, want 2", read_u16(buf, 22))
	testing.expectf(t, read_u32(buf, 24) == 48000, "sample rate %d, want 48000", read_u32(buf, 24))
	testing.expectf(t, read_u32(buf, 28) == 192000, "byte rate %d, want 192000", read_u32(buf, 28))
	testing.expectf(t, read_u16(buf, 32) == 4, "block align %d, want 4", read_u16(buf, 32))
	testing.expectf(t, read_u16(buf, 34) == 16, "bits %d, want 16", read_u16(buf, 34))
	expect_tag(t, buf, 36, "data", "data")
	testing.expectf(t, read_u32(buf, 40) == u32(data_size), "data size %d, want %d", read_u32(buf, 40), data_size)

	for sample, i in samples {
		got := i16(read_u16(buf, 44 + i * 2))
		testing.expectf(t, got == sample, "sample %d is %d, want %d", i, got, sample)
	}
}

@(test)
test_stream_round_trip_matches_written_samples :: proc(t: ^testing.T) {
	path := test_temp_path("wav_stream.wav")
	defer delete(path)
	defer os.remove(path)

	writer, open_err := stream_open(path, 2, 48000)
	testing.expectf(t, open_err == nil, "stream_open failed: %v", open_err)
	chunks := [3][]i16{{0, 1000}, {-1000, 32767, -32768, 5}, {42, -42}}
	for chunk in chunks {
		testing.expect(t, stream_write(&writer, chunk[:]), "a chunk write succeeds")
	}
	testing.expect(t, stream_close(&writer), "stream_close succeeds")

	samples, ok := read_i16_file(path)
	defer delete(samples)
	testing.expect(t, ok, "the streamed file reads back")
	expect_count := 0
	for chunk in chunks {
		expect_count += len(chunk)
	}
	testing.expectf(t, len(samples) == expect_count, "sample count %d, want %d", len(samples), expect_count)
	index := 0
	for chunk in chunks {
		for sample in chunk {
			testing.expectf(t, samples[index] == sample, "sample %d is %d, want %d", index, samples[index], sample)
			index += 1
		}
	}

	buf, read_ok := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, read_ok, "the raw file reads back")
	if read_ok {
		testing.expectf(t, read_u32(buf, 40) == u32(expect_count * 2), "data size %d, want %d", read_u32(buf, 40), expect_count * 2)
		testing.expectf(t, read_u32(buf, 4) == u32(36 + expect_count * 2), "riff size %d, want %d", read_u32(buf, 4), 36 + expect_count * 2)
	}
}

@(test)
test_stream_header_patches_at_the_frame_boundary :: proc(t: ^testing.T) {
	path := test_temp_path("wav_stream_patch.wav")
	defer delete(path)
	defer os.remove(path)

	writer, open_err := stream_open(path, 1, 48000)
	testing.expectf(t, open_err == nil, "stream_open failed: %v", open_err)

	chunk := make([]i16, 40000)
	defer delete(chunk)
	for _, i in chunk {
		chunk[i] = i16(i % 1000)
	}
	testing.expect(t, stream_write(&writer, chunk[:]), "the first chunk writes")
	testing.expect(t, stream_write(&writer, chunk[:]), "the chunk crossing the patch boundary writes")

	buf, read_ok := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, read_ok, "the open file reads back")
	if read_ok {
		testing.expectf(t, read_u32(buf, 40) == 80000 * 2, "patched data size %d, want %d", read_u32(buf, 40), 80000 * 2)
	}

	mid_samples, mid_ok := read_i16_file(path)
	defer delete(mid_samples)
	testing.expect(t, mid_ok, "the half-written file reads back by file length")
	testing.expectf(t, len(mid_samples) == 80000, "mid-record sample count %d, want 80000", len(mid_samples))

	tail := make([]i16, 10000)
	defer delete(tail)
	for _, i in tail {
		tail[i] = -i16(i % 777)
	}
	testing.expect(t, stream_write(&writer, tail[:]), "the tail chunk writes")
	testing.expect(t, stream_close(&writer), "stream_close succeeds")

	samples, ok := read_i16_file(path)
	defer delete(samples)
	testing.expect(t, ok, "the closed file reads back")
	testing.expectf(t, len(samples) == 90000, "final sample count %d, want 90000", len(samples))
	if ok && len(samples) == 90000 {
		testing.expect(t, samples[0] == chunk[0] && samples[79999] == chunk[39999], "the patched region round-trips")
		testing.expect(t, samples[80000] == tail[0] && samples[89999] == tail[9999], "the tail round-trips")
	}
}

@(test)
test_read_i16_file_rejects_bad_headers :: proc(t: ^testing.T) {
	for case_index in 0 ..< 3 {
		path := test_temp_path(fmt.tprintf("wav_bad_%d.wav", case_index))
		defer delete(path)
		defer os.remove(path)
		buf := make([]u8, HEADER_SIZE)
		defer delete(buf)
		channels: u16 = 1
		rate: u32 = 48000
		switch case_index {
		case 0:
			channels = 3
		case 1:
			rate = 0
		case 2:
			put_u16(buf, 34, 8)
		}
		wav_header(buf, channels, rate, 0)
		if case_index == 2 {
			put_u16(buf, 34, 8)
		}
		testing.expectf(t, os2.write_entire_file(path, buf) == nil, "the bad header writes")
		samples, ok := read_i16_file(path)
		defer delete(samples)
		testing.expectf(t, !ok && samples == nil, "case %d is rejected", case_index)
	}
}

@(test)
test_write_wav_empty_samples_keeps_header :: proc(t: ^testing.T) {
	path := test_temp_path("wav_empty.wav")
	defer delete(path)
	defer os.remove(path)

	samples: []i16
	err := write_wav(path, samples, 1, 48000)
	testing.expectf(t, err == nil, "write_wav failed: %v", err)

	buf, ok := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, ok, "read back failed")
	if !ok {
		return
	}

	testing.expectf(t, len(buf) == 44, "file size %d, want 44", len(buf))
	expect_tag(t, buf, 0, "RIFF", "riff")
	testing.expectf(t, read_u32(buf, 4) == 36, "riff size %d, want 36", read_u32(buf, 4))
	expect_tag(t, buf, 8, "WAVE", "wave")
	expect_tag(t, buf, 12, "fmt ", "fmt")
	testing.expectf(t, read_u32(buf, 16) == 16, "fmt size %d, want 16", read_u32(buf, 16))
	testing.expectf(t, read_u16(buf, 22) == 1, "channels %d, want 1", read_u16(buf, 22))
	testing.expectf(t, read_u32(buf, 24) == 48000, "sample rate %d, want 48000", read_u32(buf, 24))
	testing.expectf(t, read_u32(buf, 28) == 96000, "byte rate %d, want 96000", read_u32(buf, 28))
	testing.expectf(t, read_u16(buf, 32) == 2, "block align %d, want 2", read_u16(buf, 32))
	expect_tag(t, buf, 36, "data", "data")
	testing.expectf(t, read_u32(buf, 40) == 0, "data size %d, want 0", read_u32(buf, 40))
}
