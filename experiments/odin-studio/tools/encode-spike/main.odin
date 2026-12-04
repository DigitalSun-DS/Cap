package main

// Slice A encode spike: MF/DXVA decode -> GPU BGRA -> GPU NV12 -> hardware
// H.264 MFT through MF SinkWriter -> MP4 + AAC. Prints one JSON result line.
//
// Run: odin run tools/encode-spike -- --open <video> --out <file.mp4>
//
// The floor has no CPU video readback, no software decoder and no x264. The
// encoder is a hardware MFT filtered to the pinned adapter; on this floor the
// software H.264 MFT is not registered, so SinkWriter has no software choice.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"

import win32 "core:sys/windows"
import d3d11 "vendor:directx/d3d11"

import "../../src/ffmpeg"
import "../../src/harness"
import "../../src/mf"
import "../../src/options"

foreign import psapi "system:psapi.lib"

AUDIO_RATE :: u32(48_000)
AUDIO_CHANNELS :: u32(2)
AUDIO_BITS :: u32(16)
AUDIO_BLOCK_FRAMES :: u32(1024)
HNS :: i64(10_000_000)

PROCESS_MEMORY_COUNTERS :: struct {
	cb:                         u32,
	PageFaultCount:             u32,
	PeakWorkingSetSize:         uintptr,
	WorkingSetSize:             uintptr,
	QuotaPeakPagedPoolUsage:    uintptr,
	QuotaPagedPoolUsage:        uintptr,
	QuotaPeakNonPagedPoolUsage: uintptr,
	QuotaNonPagedPoolUsage:     uintptr,
	PagefileUsage:              uintptr,
	PeakPagefileUsage:          uintptr,
}

@(default_calling_convention = "system")
foreign psapi {
	GetProcessMemoryInfo :: proc(process: win32.HANDLE, counters: ^PROCESS_MEMORY_COUNTERS, size: u32) -> win32.BOOL ---
}

Config :: struct {
	open:    string,
	out:     string,
	width:   u32,
	height:  u32,
	seconds: f64,
	adapter: int,
	bitrate: u32,
	audio:   bool,
	zoom:    bool,
}

Stats :: struct {
	written:     u64,
	audio_write: u64,
}

main :: proc() {
	defer harness.test_finish_process()
	config, config_ok := parse_config(os.args)
	if !config_ok {
		os.exit(2)
	}

	opts := options.from_env()
	defer options.destroy(&opts)
	ffmpeg.configure(opts.ffmpeg, opts.ffprobe, opts.encoder)

	harness.test_begin("encode-gpu", .Hardware)

	adapters, adapter_err := mf.adapter_list()
	if adapter_err != "" {
		harness.test_abort("adapters: %s", adapter_err)
		return
	}
	defer mf.adapter_list_destroy(&adapters)
	for adapter in adapters {
		harness.test_detail("adapter %d: %s vendor=0x%04x vram=%dMB", adapter.index, adapter.name, adapter.vendor_id, adapter.vram_mb)
	}
	index, name, pick_ok := pick_adapter(adapters[:], config.adapter)
	if !pick_ok {
		harness.test_abort("no hardware adapter; the floor needs a GPU with a hardware encoder")
		return
	}
	mf.configure_adapter(index)
	thread_ok, thread_err := mf.thread_init()
	if !thread_ok {
		harness.test_abort("DXVA is unavailable on adapter %d (%s): %s", index, name, thread_err)
		return
	}
	defer mf.thread_shutdown()
	harness.test_metric("adapter_index", f64(index))
	harness.test_detail("pinned adapter: %s", name)

	luid, luid_ok := mf.device_luid()
	if !luid_ok {
		harness.test_abort("the device has no DXGI adapter LUID")
		return
	}

	// The floor has no HEVC decoder extension. A hardware decoder is required;
	// the software AV1/HEVC extensions are not part of the contract.
	hevc, hevc_err := mf.encoder_choices(
		mf.MFT_CATEGORY_VIDEO_DECODER,
		mf.MFT_ENUM_FLAG_HARDWARE,
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_HEVC},
		mf.MFT_REGISTER_TYPE_INFO{},
		luid,
	)
	hevc_count := len(hevc)
	if hevc_err == "" {
		for choice in hevc {
			harness.test_detail("HEVC decoder: %s", choice.name)
		}
		mf.encoder_choices_destroy(&hevc)
	}
	harness.test_metric("hevc_decoders", f64(hevc_count))

	choices, choose_err := mf.encoder_choices(
		mf.MFT_CATEGORY_VIDEO_ENCODER,
		mf.MFT_ENUM_FLAG_ALL,
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_NV12},
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_H264},
		luid,
	)
	if choose_err != "" {
		harness.test_abort("encoder: %s", choose_err)
		return
	}
	defer mf.encoder_choices_destroy(&choices)
	hardware_count := mf.count_hardware(choices[:])
	for choice in choices {
		harness.test_detail("encoder %s hardware=%v url=%s", choice.name, choice.hardware, choice.hardware_url)
	}
	if hardware_count == 0 {
		harness.test_abort("no hardware H.264 encoder MFT for adapter %d (%s)", index, name)
		return
	}
	harness.test_metric("hardware_encoders", f64(hardware_count))
	harness.test_metric("software_encoders", f64(len(choices) - hardware_count))

	width := config.width
	if width == 0 {
		width = 1920
	}
	reader: mf.Reader
	open_ok, open_err := mf.open(&reader, config.open, width)
	if !open_ok {
		harness.test_abort("open: %s", open_err)
		return
	}
	defer mf.close(&reader)
	info := mf.info(&reader)
	width = info.Out_W
	height := info.Out_H
	if config.height != 0 {
		height = config.height
	}
	fps_n := max(info.Fps_N, 1)
	fps_d := max(info.Fps_D, 1)
	harness.test_metric("width", f64(width))
	harness.test_metric("height", f64(height))

	bitrate := config.bitrate
	if bitrate == 0 {
		bitrate = u32(f64(width) * f64(height) * 60.0 * 0.12 / 1000.0)
	}
	harness.test_metric("bitrate_kbps", f64(bitrate / 1000))

	writer: mf.Writer
	stats: Stats
	writer_ok, writer_err := mf.writer_open(&writer, config.out, width, height, fps_n, fps_d, bitrate, config.audio)
	if !writer_ok {
		harness.test_abort("sink: %s", writer_err)
		return
	}
	defer mf.writer_close(&writer)
	harness.test_metric("audio_stream", writer.has_audio ? 1 : 0)

	target: mf.Nv12_Target
	target_ok, target_err := mf.nv12_target_init(&target, info.Out_W, info.Out_H, width, height, fps_n, fps_d)
	if !target_ok {
		harness.test_abort("NV12 target: %s", target_err)
		return
	}
	defer mf.nv12_target_destroy(&target)

	last_frame := int(info.Duration * f64(fps_n) / f64(fps_d)) - 1
	if config.seconds > 0 {
		frames := int(config.seconds * f64(fps_n) / f64(fps_d))
		if frames > 0 && frames - 1 < last_frame {
			last_frame = frames - 1
		}
	}
	if last_frame < 0 {
		harness.test_abort("the source has no decodable frame")
		return
	}

	cpu_start := process_cpu_seconds()
	started := time.tick_now()
	read_ms, convert_ms, write_ms: f64
	read_max, convert_max, write_max: f64
	frame_duration := mf.writer_frame_duration(fps_n, fps_d)
	vram_peak: u64

	for frame_index in 0 ..= last_frame {
		read_started := time.tick_now()
		frame, _, _, frame_ok := mf.read_next_gpu(&reader)
		read_spent := ms_since(read_started)
		if !frame_ok {
			harness.test_abort("decode failed at frame %d", frame_index)
			return
		}
		read_ms += read_spent
		read_max = max(read_max, read_spent)

		convert_started := time.tick_now()
		converted_texture, converted := mf.nv12_target_convert(
			&target,
			frame.texture,
			zoom_crop(frame_index, last_frame, info.Out_W, info.Out_H, config.zoom),
		)
		convert_spent := ms_since(convert_started)
		convert_ms += convert_spent
		convert_max = max(convert_max, convert_spent)
		if !converted {
			harness.test_abort("RGB->NV12 failed at frame %d", frame_index)
			return
		}

		pts := i64(frame_index) * frame_duration
		write_started := time.tick_now()
		written := mf.writer_write_video(&writer, converted_texture, pts, frame_duration)
		write_spent := ms_since(write_started)
		write_ms += write_spent
		write_max = max(write_max, write_spent)
		if !written {
			harness.test_abort("sink rejected frame %d", frame_index)
			return
		}
		stats.written += 1
		vram_peak = max(vram_peak, mf.vram_used_mb())
	}

	wall_s := time.duration_seconds(time.tick_since(started))
	cpu_s := process_cpu_seconds() - cpu_start
	if writer.has_audio {
		audio_end := i64(last_frame + 1) * frame_duration
		if !write_silence(&writer, audio_end, &stats.audio_write) {
			harness.test_abort("audio mux failed")
			return
		}
	}
	if finalize_ok, finalize_err := mf.writer_finalize(&writer); !finalize_ok {
		harness.test_abort("sink finalize: %s", finalize_err)
		return
	}

	frames := u64(last_frame + 1)
	harness.test_metric("frames", f64(frames))
	harness.test_metric("sink_frames", f64(stats.written))
	harness.test_metric("wall_s", wall_s)
	harness.test_metric("cpu_s", cpu_s)
	harness.test_metric("fps", f64(frames) / max(wall_s, 0.000001))
	harness.test_metric("read_ms", read_ms / f64(frames))
	harness.test_metric("read_max_ms", read_max)
	harness.test_metric("convert_ms", convert_ms / f64(frames))
	harness.test_metric("convert_max_ms", convert_max)
	harness.test_metric("write_ms", write_ms / f64(frames))
	harness.test_metric("write_max_ms", write_max)
	harness.test_metric("vram_peak_mb", f64(vram_peak))
	harness.test_metric("peak_rss_mb", f64(process_peak_rss_mb()))
	harness.test_metric("zoom", config.zoom ? 1 : 0)
	if stats.written != frames {
		_ = harness.test_fail("sink wrote %d of %d frames", stats.written, frames)
	}

	if size, size_ok := file_size(config.out); size_ok {
		harness.test_metric("file_bytes", f64(size))
		harness.test_metric("bitrate_mbps", f64(size) * 8 / max(wall_s, 0.000001) / 1_000_000)
	} else {
		_ = harness.test_fail("the output file is missing")
	}

	// Round trip: reopen the output with the same MF/DXVA reader.
	verify: mf.Reader
	verify_ok, verify_err := mf.open(&verify, config.out, width)
	if !verify_ok {
		_ = harness.test_fail("round-trip open: %s", verify_err)
	} else {
		defer mf.close(&verify)
		decoded: u64
		for decoded < frames {
			_, _, _, frame_ok := mf.read_next_gpu(&verify)
			if !frame_ok {
				break
			}
			decoded += 1
		}
		harness.test_metric("round_trip_frames", f64(decoded))
		if decoded + 1 < frames {
			_ = harness.test_fail("round trip decoded %d of %d frames", decoded, frames)
		}
	}
	_ = harness.test_end()
}

parse_config :: proc(argv: []string) -> (config: Config, ok: bool) {
	config = {
		out     = "encode-spike.mp4",
		seconds = 2,
		bitrate = 0,
		audio   = true,
		zoom    = true,
		adapter = -1,
	}
	for index := 1; index < len(argv); index += 1 {
		switch argv[index] {
		case "--open":
			index += 1
			if index >= len(argv) {
				return {}, false
			}
			config.open = argv[index]
		case "--out":
			index += 1
			if index >= len(argv) {
				return {}, false
			}
			config.out = argv[index]
		case "--width":
			index += 1
			config.width = u32(int_value(argv[index], 1920))
		case "--height":
			index += 1
			config.height = u32(int_value(argv[index], 1080))
		case "--seconds":
			index += 1
			config.seconds = f64_value(argv[index], 2)
		case "--bitrate":
			index += 1
			config.bitrate = u32(int_value(argv[index], 0))
		case "--adapter":
			index += 1
			config.adapter = int_value(argv[index], -1)
		case "--no-audio":
			config.audio = false
		case "--no-zoom":
			config.zoom = false
		case:
			if len(argv[index]) > 0 && argv[index][0] == '-' {
				fmt.eprintln("encode-spike: unknown argument", argv[index])
				return {}, false
			}
		}
	}
	return config, config.open != ""
}

int_value :: proc(text: string, fallback: int) -> int {
	value, ok := strconv.parse_int(text)
	if !ok {
		return fallback
	}
	return int(value)
}

f64_value :: proc(text: string, fallback: f64) -> f64 {
	value, ok := strconv.parse_f64(text)
	if !ok {
		return fallback
	}
	return value
}

pick_adapter :: proc(adapters: []mf.Adapter_Info, requested: int) -> (index: int, name: string, ok: bool) {
	if requested >= 0 {
		for adapter in adapters {
			if adapter.index == requested {
				return adapter.index, adapter.name, !adapter.software
			}
		}
		return -1, "", false
	}
	for adapter in adapters {
		if !adapter.software && adapter.vendor_id == 0x10DE {
			return adapter.index, adapter.name, true
		}
	}
	for adapter in adapters {
		if !adapter.software {
			return adapter.index, adapter.name, true
		}
	}
	return -1, "", false
}

zoom_crop :: proc(index, last_frame: int, width, height: u32, enabled: bool) -> Maybe(d3d11.RECT) {
	if !enabled || width < 8 || height < 8 {
		return nil
	}
	progress := f64(index) / f64(max(last_frame, 1))
	scale := 1.0 + 0.25 * progress
	crop_w := u32(f64(width) / scale) & ~u32(1)
	crop_h := u32(f64(height) / scale) & ~u32(1)
	x := (width - crop_w) / 2
	y := (height - crop_h) / 2
	return d3d11.RECT {
		left = i32(x),
		top = i32(y),
		right = i32(x + crop_w),
		bottom = i32(y + crop_h),
	}
}

ms_since :: proc(start: time.Tick) -> f64 {
	return time.duration_seconds(time.tick_since(start)) * 1000
}

process_cpu_seconds :: proc() -> f64 {
	creation, exit_time, kernel, user: win32.FILETIME
	if !win32.GetProcessTimes(win32.GetCurrentProcess(), &creation, &exit_time, &kernel, &user) {
		return 0
	}
	kernel_100ns := u64(kernel.dwLowDateTime) | u64(kernel.dwHighDateTime) << 32
	user_100ns := u64(user.dwLowDateTime) | u64(user.dwHighDateTime) << 32
	return f64(kernel_100ns + user_100ns) / 1e7
}

process_peak_rss_mb :: proc() -> u64 {
	counters: PROCESS_MEMORY_COUNTERS
	counters.cb = u32(size_of(PROCESS_MEMORY_COUNTERS))
	if !GetProcessMemoryInfo(win32.GetCurrentProcess(), &counters, counters.cb) {
		return 0
	}
	return u64(counters.PeakWorkingSetSize) / (1024 * 1024)
}

file_size :: proc(path: string) -> (size: i64, ok: bool) {
	info, err := os.stat(path, context.temp_allocator)
	if err != nil {
		return 0, false
	}
	return info.size, true
}

write_silence :: proc(writer: ^mf.Writer, end: i64, writes: ^u64) -> bool {
	if !writer.has_audio {
		return false
	}
	bytes_per_frame := u32(AUDIO_CHANNELS * AUDIO_BITS / 8)
	chunk_bytes := AUDIO_BLOCK_FRAMES * bytes_per_frame
	duration := i64(HNS) * i64(AUDIO_BLOCK_FRAMES) / i64(AUDIO_RATE)
	silence := make([]u8, int(chunk_bytes))
	defer delete(silence)
	pts := i64(0)
	for pts < end {
		if !mf.writer_write_audio(writer, silence, pts, duration) {
			return false
		}
		writes^ += 1
		pts += duration
	}
	return true
}
