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

foreign import mfreadwrite "system:mfreadwrite.lib"
foreign import psapi "system:psapi.lib"

IMFSinkWriter :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFSinkWriter_VTable,
}
IMFSinkWriter_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	AddStream:           proc "system" (this: ^IMFSinkWriter, target: ^mf.IMFMediaType, index: ^u32) -> mf.HRESULT,
	SetInputMediaType:   proc "system" (this: ^IMFSinkWriter, index: u32, input: ^mf.IMFMediaType, parameters: ^mf.IMFAttributes) -> mf.HRESULT,
	BeginWriting:        proc "system" (this: ^IMFSinkWriter) -> mf.HRESULT,
	WriteSample:         proc "system" (this: ^IMFSinkWriter, index: u32, sample: ^mf.IMFSample) -> mf.HRESULT,
	SendStreamTick:      proc "system" (this: ^IMFSinkWriter, index: u32, timestamp: i64) -> mf.HRESULT,
	PlaceMarker:         proc "system" (this: ^IMFSinkWriter, index: u32, marker_context: rawptr) -> mf.HRESULT,
	NotifyEndOfSegment:  proc "system" (this: ^IMFSinkWriter, index: u32) -> mf.HRESULT,
	Flush:               proc "system" (this: ^IMFSinkWriter, index: u32) -> mf.HRESULT,
	Finalize:            proc "system" (this: ^IMFSinkWriter) -> mf.HRESULT,
	GetServiceForStream: proc "system" (this: ^IMFSinkWriter, index: u32, service: ^mf.GUID, riid: ^mf.GUID, out: ^rawptr) -> mf.HRESULT,
	GetStatistics:       proc "system" (this: ^IMFSinkWriter, index: u32, stats: rawptr) -> mf.HRESULT,
}

@(default_calling_convention = "system")
foreign mfreadwrite {
	MFCreateSinkWriterFromURL :: proc(url: win32.LPCWSTR, stream: rawptr, attributes: ^mf.IMFAttributes, writer: ^^IMFSinkWriter) -> mf.HRESULT ---
}

MFMediaType_Audio := mf.GUID{0x73647561, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFAudioFormat_PCM := mf.GUID{0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFAudioFormat_AAC := mf.GUID{0x00001610, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MF_SINK_WRITER_D3D_MANAGER := mf.GUID{0xEC822DA2, 0xE1E9, 0x4B29, {0xA0, 0xD8, 0x56, 0x3C, 0x71, 0x9F, 0x52, 0x69}}
MF_SINK_WRITER_DISABLE_THROTTLING := mf.GUID{0x08B845D8, 0x2B74, 0x4AFE, {0x9D, 0x53, 0xBE, 0x16, 0xD2, 0xD5, 0xAE, 0x4F}}
MF_MT_AUDIO_BLOCK_ALIGNMENT := mf.GUID{0x322DE230, 0x9EEB, 0x43BD, {0xAB, 0x7A, 0xFF, 0x41, 0x22, 0x51, 0x54, 0x1D}}
MF_MT_AUDIO_NUM_CHANNELS := mf.GUID{0x37E48BF5, 0x645E, 0x4C5B, {0x89, 0xDE, 0xAD, 0xA9, 0xE2, 0x9B, 0x69, 0x6A}}
MF_MT_AUDIO_SAMPLES_PER_SECOND := mf.GUID{0x5FAEEAE7, 0x0290, 0x4C31, {0x9E, 0x8A, 0xC5, 0x34, 0xF6, 0x8D, 0x9D, 0xBA}}
MF_MT_AUDIO_BITS_PER_SAMPLE := mf.GUID{0xF2DEB57F, 0x40FA, 0x4764, {0xAA, 0x33, 0xED, 0x4F, 0x2D, 0x1F, 0xF6, 0x69}}
MF_MT_AUDIO_AVG_BYTES_PER_SECOND := mf.GUID{0x1AAB75C8, 0xCFEF, 0x451C, {0xAB, 0x95, 0xAC, 0x03, 0x4B, 0x8E, 0x17, 0x31}}
MF_MT_AAC_PAYLOAD_TYPE := mf.GUID{0xBFBABE79, 0x7434, 0x4D1C, {0x94, 0xF0, 0x72, 0xA3, 0xB9, 0xE1, 0x71, 0x88}}
MF_MT_AAC_AUDIO_PROFILE_LEVEL_INDICATION := mf.GUID{0x7632F0E6, 0x9538, 0x4D61, {0xAC, 0xDA, 0xEA, 0x29, 0xC8, 0xC1, 0x44, 0x56}}

AAC_LC_PROFILE :: u32(0x29)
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

Sink :: struct {
	writer:      ^IMFSinkWriter,
	video_index: u32,
	audio_index: u32,
	has_audio:   bool,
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

	sink: Sink
	sink_ok, sink_err := sink_open(&sink, config.out, width, height, fps_n, fps_d, bitrate, config.audio)
	if !sink_ok {
		harness.test_abort("sink: %s", sink_err)
		return
	}
	defer sink_close(&sink)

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
	frame_duration := i64(HNS) * i64(fps_d) / i64(fps_n)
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
		sample, sample_ok := mf.dxgi_sample(converted_texture, pts, frame_duration)
		if !sample_ok {
			harness.test_abort("DXGI sample failed at frame %d", frame_index)
			return
		}
		write_started := time.tick_now()
		written := mf.succeeded_hr(sink.writer->WriteSample(sink.video_index, sample))
		write_spent := ms_since(write_started)
		sample->Release()
		write_ms += write_spent
		write_max = max(write_max, write_spent)
		if !written {
			harness.test_abort("sink rejected frame %d", frame_index)
			return
		}
		sink.written += 1
		vram_peak = max(vram_peak, mf.vram_used_mb())
	}

	wall_s := time.duration_seconds(time.tick_since(started))
	cpu_s := process_cpu_seconds() - cpu_start
	if sink.has_audio {
		audio_end := i64(last_frame + 1) * frame_duration
		if !sink_write_silence(&sink, audio_end) {
			harness.test_abort("audio mux failed")
			return
		}
	}
	if !sink_finalize(&sink) {
		harness.test_abort("sink finalize failed")
		return
	}

	frames := u64(last_frame + 1)
	harness.test_metric("frames", f64(frames))
	harness.test_metric("sink_frames", f64(sink.written))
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
	if sink.written != frames {
		_ = harness.test_fail("sink wrote %d of %d frames", sink.written, frames)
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

sink_open :: proc(
	sink: ^Sink,
	path: string,
	width, height, fps_n, fps_d, bitrate: u32,
	with_audio: bool,
) -> (ok: bool, err: string) {
	attributes: ^mf.IMFAttributes
	if !mf.succeeded_hr(mf.MFCreateAttributes(&attributes, 4)) {
		return false, "MFCreateAttributes failed"
	}
	defer attributes->Release()
	_ = attributes->SetUINT32(&mf.MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, 1)
	_ = attributes->SetUINT32(&MF_SINK_WRITER_DISABLE_THROTTLING, 1)
	if mf.device_manager_handle() != nil {
		_ = attributes->SetUnknown(&MF_SINK_WRITER_D3D_MANAGER, cast(^win32.IUnknown)mf.device_manager_handle())
	}

	url := win32.utf8_to_wstring(path)
	writer: ^IMFSinkWriter
	hr := MFCreateSinkWriterFromURL(url, nil, attributes, &writer)
	if !mf.succeeded_hr(hr) || writer == nil {
		return false, fmt.aprintf("MFCreateSinkWriterFromURL 0x%08x", u32(hr))
	}
	sink.writer = writer

	output := mf.video_media_type(&mf.MFVideoFormat_H264, width, height, fps_n, fps_d, bitrate, mf.H264_PROFILE_HIGH)
	if output == nil {
		sink_close(sink)
		return false, "H.264 output type failed"
	}
	defer output->Release()
	hr = writer->AddStream(output, &sink.video_index)
	if !mf.succeeded_hr(hr) {
		sink_close(sink)
		return false, fmt.aprintf("AddStream video 0x%08x", u32(hr))
	}
	input := mf.video_media_type(&mf.MFVideoFormat_NV12, width, height, fps_n, fps_d, 0, 0)
	if input == nil {
		sink_close(sink)
		return false, "NV12 input type failed"
	}
	defer input->Release()
	hr = writer->SetInputMediaType(sink.video_index, input, nil)
	if !mf.succeeded_hr(hr) {
		sink_close(sink)
		return false, fmt.aprintf("SetInputMediaType NV12 0x%08x", u32(hr))
	}

	if with_audio {
		aac := audio_type(&MFAudioFormat_AAC, true)
		if aac == nil {
			sink.has_audio = false
		} else {
			defer aac->Release()
			hr = writer->AddStream(aac, &sink.audio_index)
			if !mf.succeeded_hr(hr) {
				sink.has_audio = false
				harness.test_detail("audio stream unavailable 0x%08x", u32(hr))
			} else {
				pcm := audio_type(&MFAudioFormat_PCM, false)
				if pcm == nil {
					sink.has_audio = false
				} else {
					defer pcm->Release()
					hr = writer->SetInputMediaType(sink.audio_index, pcm, nil)
					if !mf.succeeded_hr(hr) {
						sink.has_audio = false
						harness.test_detail("audio input unavailable 0x%08x", u32(hr))
					} else {
						sink.has_audio = true
					}
				}
			}
		}
	}
	harness.test_metric("audio_stream", sink.has_audio ? 1 : 0)

	hr = writer->BeginWriting()
	if !mf.succeeded_hr(hr) {
		sink_close(sink)
		return false, fmt.aprintf("BeginWriting 0x%08x", u32(hr))
	}
	return true, ""
}

audio_type :: proc(subtype: ^mf.GUID, encoded: bool) -> ^mf.IMFMediaType {
	media_type: ^mf.IMFMediaType
	if !mf.succeeded_hr(mf.MFCreateMediaType(&media_type)) {
		return nil
	}
	_ = media_type->SetGUID(&mf.MF_MT_MAJOR_TYPE, &MFMediaType_Audio)
	_ = media_type->SetGUID(&mf.MF_MT_SUBTYPE, subtype)
	_ = media_type->SetUINT32(&MF_MT_AUDIO_NUM_CHANNELS, AUDIO_CHANNELS)
	_ = media_type->SetUINT32(&MF_MT_AUDIO_SAMPLES_PER_SECOND, AUDIO_RATE)
	block_alignment := AUDIO_CHANNELS * AUDIO_BITS / 8
	if encoded {
		_ = media_type->SetUINT32(&MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 24_000)
		_ = media_type->SetUINT32(&MF_MT_AAC_PAYLOAD_TYPE, 0)
		_ = media_type->SetUINT32(&MF_MT_AAC_AUDIO_PROFILE_LEVEL_INDICATION, AAC_LC_PROFILE)
	} else {
		_ = media_type->SetUINT32(&MF_MT_AUDIO_BITS_PER_SAMPLE, AUDIO_BITS)
		_ = media_type->SetUINT32(&MF_MT_AUDIO_BLOCK_ALIGNMENT, block_alignment)
		_ = media_type->SetUINT32(&MF_MT_AUDIO_AVG_BYTES_PER_SECOND, AUDIO_RATE * block_alignment)
	}
	return media_type
}

sink_write_silence :: proc(sink: ^Sink, end: i64) -> bool {
	if sink.writer == nil || !sink.has_audio {
		return false
	}
	bytes_per_frame := u32(AUDIO_CHANNELS * AUDIO_BITS / 8)
	chunk_bytes := AUDIO_BLOCK_FRAMES * bytes_per_frame
	duration := i64(HNS) * i64(AUDIO_BLOCK_FRAMES) / i64(AUDIO_RATE)
	pts := i64(0)
	for pts < end {
		buffer: ^mf.IMFMediaBuffer
		if !mf.succeeded_hr(mf.MFCreateMemoryBuffer(chunk_bytes, &buffer)) || buffer == nil {
			return false
		}
		locked: [^]u8
		max_length: u32
		current: u32
		if mf.succeeded_hr(buffer->Lock(&locked, &max_length, &current)) {
			for i in 0 ..< int(chunk_bytes) {
				locked[i] = 0
			}
			_ = buffer->Unlock()
			_ = buffer->SetCurrentLength(chunk_bytes)
		}
		sample: ^mf.IMFSample
		if !mf.succeeded_hr(mf.MFCreateSample(&sample)) || sample == nil {
			buffer->Release()
			return false
		}
		_ = sample->AddBuffer(buffer)
		buffer->Release()
		_ = sample->SetSampleTime(pts)
		_ = sample->SetSampleDuration(duration)
		if !mf.succeeded_hr(sink.writer->WriteSample(sink.audio_index, sample)) {
			sample->Release()
			return false
		}
		sink.audio_write += 1
		sample->Release()
		pts += duration
	}
	return true
}

sink_finalize :: proc(sink: ^Sink) -> bool {
	if sink.writer == nil {
		return false
	}
	hr := sink.writer->Finalize()
	return mf.succeeded_hr(hr)
}

sink_close :: proc(sink: ^Sink) {
	if sink.writer != nil {
		_ = sink.writer->Release()
		sink.writer = nil
	}
	sink^ = {}
}
