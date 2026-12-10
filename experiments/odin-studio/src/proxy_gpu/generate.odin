package proxy_gpu

import "core:fmt"
import "core:os/os2"

import dxgi "vendor:directx/dxgi"

import "../export"
import "../mf"
import "policy"

generate :: proc(
	source_path, proxy_path, staging_path: string,
	width, height: int,
	fps_n, fps_d: u32,
	adapter_luid: u64,
	control: ^export.Render_Control,
) -> (ok: bool, err: string) {
	if source_path == "" || proxy_path == "" || staging_path == "" {
		return false, fmt.aprintf("proxy generation needs a source, proxy and staging path")
	}
	if width <= 0 || height <= 0 || width % 2 != 0 || height % 2 != 0 {
		return false, fmt.aprintf("proxy generation needs even dimensions, got %dx%d", width, height)
	}
	if export.control_cancelled(control) {
		return false, fmt.aprintf("proxy generation cancelled")
	}

	mf.set_context_class(.Export)
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		return false, fmt.aprintf("%s", init_err)
	}
	defer mf.thread_shutdown()

	luid := dxgi.LUID{HighPart = i32(u32(adapter_luid >> 32)), LowPart = u32(adapter_luid)}
	if adapter_luid == 0 {
		device_luid, device_ok := mf.device_luid()
		if !device_ok {
			return false, fmt.aprintf("the opened device has no DXGI adapter LUID")
		}
		luid = device_luid
	}
	choices, choices_err := mf.encoder_choices(
		mf.MFT_CATEGORY_VIDEO_ENCODER,
		mf.MFT_ENUM_FLAG_ALL,
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_NV12},
		mf.MFT_REGISTER_TYPE_INFO{guidMajorType = mf.MFMediaType_Video, guidSubtype = mf.MFVideoFormat_H264},
		luid,
	)
	if choices_err != "" {
		return false, fmt.aprintf("%s", choices_err)
	}
	hardware := mf.count_hardware(choices[:])
	mf.encoder_choices_destroy(&choices)
	if hardware == 0 {
		return false, fmt.aprintf(
			"no hardware H.264 encoder on adapter (luid %d:%d)",
			luid.HighPart,
			luid.LowPart,
		)
	}

	_ = os2.remove(staging_path)
	completed := false
	defer {
		if !completed {
			_ = os2.remove(staging_path)
		}
	}

	reader: mf.Reader
	reader_ok, reader_err := mf.open(&reader, source_path, u32(width))
	if !reader_ok {
		return false, fmt.aprintf("%s", reader_err)
	}
	defer mf.close(&reader)

	info := mf.info(&reader)
	rate_n := fps_n
	rate_d := fps_d
	if rate_n == 0 || rate_d == 0 {
		rate_n = max(info.Fps_N, 1)
		rate_d = max(info.Fps_D, 1)
	}
	total := 0
	if info.Duration > 0 {
		total = int(info.Duration * f64(rate_n) / f64(rate_d))
	}

	bitrate := policy.proxy_bitrate(width, height, rate_n, rate_d)
	writer: mf.Writer
	writer_ok, writer_err := mf.writer_open_all_intra(
		&writer,
		staging_path,
		u32(width),
		u32(height),
		rate_n,
		rate_d,
		bitrate,
		false,
	)
	if !writer_ok {
		return false, fmt.aprintf("%s", writer_err)
	}
	defer mf.writer_close(&writer)

	target: mf.Nv12_Target
	target_ok, target_err := mf.nv12_target_init(
		&target,
		info.Out_W,
		info.Out_H,
		u32(width),
		u32(height),
		rate_n,
		rate_d,
	)
	if !target_ok {
		return false, fmt.aprintf("%s", target_err)
	}
	defer mf.nv12_target_destroy(&target)

	frame_duration := mf.writer_frame_duration(rate_n, rate_d)
	frames := 0
	for {
		if export.control_cancelled(control) {
			return false, fmt.aprintf("proxy generation cancelled")
		}
		frame, _, _, frame_ok := mf.read_next_gpu(&reader)
		if !frame_ok {
			break
		}
		nv12, converted := mf.nv12_target_convert(&target, frame.texture, nil)
		if !converted {
			return false, fmt.aprintf("the RGB to NV12 conversion failed at frame %d", frames)
		}
		if !mf.writer_write_video(&writer, nv12, i64(frames) * frame_duration, frame_duration) {
			return false, fmt.aprintf("the hardware encoder rejected frame %d", frames)
		}
		frames += 1
		if total > 0 {
			export.control_set_progress(control, f64(frames) / f64(total))
		} else if frames % 30 == 0 {
			export.control_set_progress(control, 0)
		}
	}
	if reader.error {
		return false, fmt.aprintf("decoding %s failed at frame %d", source_path, frames)
	}
	if frames == 0 {
		return false, fmt.aprintf("the source %s has no decodable frame", source_path)
	}

	if finalize_ok, finalize_err := mf.writer_finalize(&writer); !finalize_ok {
		return false, fmt.aprintf("%s", finalize_err)
	}
	mf.writer_close(&writer)
	if size_info, stat_err := os2.stat(staging_path, context.temp_allocator); stat_err != nil || size_info.size <= 0 {
		return false, fmt.aprintf("proxy generation wrote an empty file at %s", staging_path)
	}
	if export.control_cancelled(control) {
		return false, fmt.aprintf("proxy generation cancelled")
	}
	_ = os2.remove(proxy_path)
	if rename_err := os2.rename(staging_path, proxy_path); rename_err != nil {
		return false, fmt.aprintf("could not move the proxy into place: %v", rename_err)
	}
	completed = true
	export.control_set_progress(control, 1)
	return true, ""
}
