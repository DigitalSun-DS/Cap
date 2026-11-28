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
