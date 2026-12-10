package proxy_gpu

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

import d3d11 "vendor:directx/d3d11"

import "../child"
import "../export"
import "../ffmpeg"
import "../mf"
import "../options"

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
		dir = fmt.aprintf("odin-studio-proxy-gpu-test-%d", unique)
	} else {
		defer delete(base)
		dir = fmt.aprintf("%s/odin-studio-proxy-gpu-test-%d", base, unique)
	}
	_ = os2.make_directory_all(dir)
	return dir
}

test_temp_path :: proc(dir, name: string) -> string {
	return filepath.join([]string{dir, name}) or_else name
}

@(test)
test_proxy_bitrate_quarter_bit_per_pixel_frame_clamped :: proc(t: ^testing.T) {
	testing.expect_value(t, proxy_bitrate(320, 180, 30, 1), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(1920, 1080, 60, 1), u32(31_104_000))
	testing.expect_value(t, proxy_bitrate(1920, 1080, 30000, 1001), u32(15_536_463))
	testing.expect_value(t, proxy_bitrate(3840, 2160, 240, 1), PROXY_BITRATE_MAX)
	testing.expect_value(t, proxy_bitrate(0, 180, 30, 1), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(320, 180, 0, 1), PROXY_BITRATE_MIN)
	testing.expect_value(t, proxy_bitrate(320, 180, 30, 0), PROXY_BITRATE_MIN)
}

synthesize_long_gop :: proc(path: string) -> (ok: bool, err: string) {
	mf.set_context_class(.Export)
	init_ok, init_err := mf.thread_init()
	if !init_ok {
		return false, init_err
	}
	defer mf.thread_shutdown()

	writer: mf.Writer
	writer_ok, writer_err := mf.writer_open(&writer, path, 640, 360, 30, 1, 4_000_000, false)
	if !writer_ok {
		return false, writer_err
	}
	defer mf.writer_close(&writer)

	texture, created := mf.create_output_texture(640, 360)
	if !created {
		return false, fmt.aprintf("could not create a source texture")
	}
	defer mf.destroy_output_texture(texture)

	target: mf.Nv12_Target
	target_ok, target_err := mf.nv12_target_init(&target, 640, 360, 640, 360, 30, 1)
	if !target_ok {
		return false, target_err
	}
	defer mf.nv12_target_destroy(&target)

	context_device := cast(^d3d11.IDeviceContext)mf.context_handle()
	pixels := make([]u8, 640 * 360 * 4)
	defer delete(pixels)
	frame_duration := mf.writer_frame_duration(30, 1)
	for frame in 0 ..< 30 {
		for index := 0; index < len(pixels); index += 4 {
			pixels[index + 0] = u8((frame * 7) % 256)
			pixels[index + 1] = u8(80 + frame * 3)
			pixels[index + 2] = u8((frame * 11) % 256)
			pixels[index + 3] = 255
		}
		context_device->UpdateSubresource(
			cast(^d3d11.IResource)texture,
			0,
			nil,
			rawptr(&pixels[0]),
			640 * 4,
			0,
		)
		nv12, converted := mf.nv12_target_convert(&target, texture, nil)
		if !converted {
			return false, fmt.aprintf("source RGB to NV12 conversion failed at frame %d", frame)
		}
		if !mf.writer_write_video(&writer, nv12, i64(frame) * frame_duration, frame_duration) {
			return false, fmt.aprintf("source encoder rejected frame %d", frame)
		}
	}
	if finalize_ok, finalize_err := mf.writer_finalize(&writer); !finalize_ok {
		return false, finalize_err
	}
	return true, ""
}

probe_keyframes :: proc(path: string) -> (total, keyframes: int, err: string) {
	tool := ffprobe_tool()
	args := []string{
		tool,
		"-hide_banner",
		"-loglevel", "error",
		"-select_streams", "v:0",
		"-count_frames",
		"-show_entries", "frame=key_frame",
		"-of", "csv=p=0",
		path,
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffprobe (%s) could not start: %s", tool, run_err)
		delete(run_err)
		return 0, 0, tool_err
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, 0, fmt.aprintf(
			"ffprobe (%s) failed with code %d: %s",
			tool,
			captured.state.exit_code,
			string(captured.stderr),
		)
	}
	for line in strings.split(string(captured.stdout), "\n", context.temp_allocator) {
		value := strings.trim_space(line)
		if value == "" {
			continue
		}
		total += 1
		if value == "1" {
			keyframes += 1
		}
	}
	return total, keyframes, ""
}

// Measured 33.415 dB on this synthetic source (2026-12-10); the floor is
// that measurement minus 3 dB.
PROXY_PSNR_FLOOR_DB :: f64(30.4)

ffmpeg_tool :: proc() -> string {
	if configured := os.get_env("CAP_FFMPEG"); configured != "" {
		defer delete(configured)
		return strings.clone(configured)
	}
	bundled := "C:/development/projects/cap/target/ffmpeg/bin/ffmpeg.exe"
	if os.exists(bundled) {
		return bundled
	}
	opts := options.from_env()
	defer options.destroy(&opts)
	ffmpeg.configure(opts.ffmpeg, opts.ffprobe, opts.encoder)
	return ffmpeg.ffmpeg_path()
}

probe_psnr :: proc(proxy, source: string) -> (f64, string) {
	tool := ffmpeg_tool()
	filter := "[0:v]scale=320:180:flags=bicubic,settb=1/30,setpts=N[p];[1:v]scale=320:180:flags=bicubic,settb=1/30,setpts=N[r];[p][r]psnr"
	args := []string{
		tool,
		"-hide_banner",
		"-loglevel", "info",
		"-i", proxy,
		"-i", source,
		"-an",
		"-filter_complex", filter,
		"-f", "null",
		"-",
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		tool_err := fmt.aprintf("ffmpeg (%s) could not start: %s", tool, run_err)
		delete(run_err)
		return 0, tool_err
	}
	if !captured.state.exited || captured.state.exit_code != 0 {
		return 0, fmt.aprintf(
			"ffmpeg (%s) psnr failed with code %d: %s",
			tool,
			captured.state.exit_code,
			string(captured.stderr),
		)
	}
	output := string(captured.stderr)
	index := strings.index(output, "average:")
	if index < 0 {
		return 0, fmt.aprintf("ffmpeg (%s) psnr output had no average: %s", tool, output)
	}
	rest := strings.trim_left_space(output[index + len("average:"):])
	if strings.has_prefix(rest, "inf") {
		return 999.0, ""
	}
	end := strings.index(rest, " ")
	token := rest if end < 0 else rest[:end]
	value, parsed := strconv.parse_f64(token)
	if !parsed {
		return 0, fmt.aprintf("ffmpeg (%s) psnr average %q did not parse", tool, token)
	}
	return value, ""
}

ffprobe_tool :: proc() -> string {
	if configured := os.get_env("CAP_FFPROBE"); configured != "" {
		defer delete(configured)
		return strings.clone(configured)
	}
	bundled := "C:/development/projects/cap/target/ffmpeg/bin/ffprobe.exe"
	if os.exists(bundled) {
		return bundled
	}
	opts := options.from_env()
	defer options.destroy(&opts)
	ffmpeg.configure(opts.ffmpeg, opts.ffprobe, opts.encoder)
	return ffmpeg.ffprobe_path()
}

seek_and_decode :: proc(path: string) -> bool {
	mf.set_context_class(.Export)
	init_ok, _ := mf.thread_init()
	if !init_ok {
		return false
	}
	defer mf.thread_shutdown()

	reader: mf.Reader
	open_ok, _ := mf.open(&reader, path, 320)
	if !open_ok {
		return false
	}
	defer mf.close(&reader)
	info := mf.info(&reader)
	if info.Out_W != 320 || info.Out_H != 180 {
		return false
	}
	if !mf.seek(&reader, 0.5) {
		return false
	}
	_, _, _, frame_ok := mf.read_next_gpu(&reader)
	return frame_ok
}

@(test)
test_proxy_generate_writes_an_all_intra_proxy :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer delete(dir)
	defer os2.remove_all(dir)

	source := test_temp_path(dir, "source-640x360.mp4")
	defer delete(source)
	proxy := test_temp_path(dir, "source-640x360.proxy.mp4")
	defer delete(proxy)
	staging := strings.concatenate({proxy, ".partial.mp4"})
	defer delete(staging)

	synth_ok, synth_err := synthesize_long_gop(source)
	synth_failed := !testing.expectf(t, synth_ok, "synthesize a long-GOP source: %s", synth_err)
	if synth_err != "" {
		delete(synth_err)
	}
	if synth_failed {
		return
	}

	source_total, source_keys, source_probe_err := probe_keyframes(source)
	source_probe_failed := !testing.expectf(t, source_probe_err == "", "probe the source: %s", source_probe_err)
	if source_probe_err != "" {
		delete(source_probe_err)
	}
	if source_probe_failed {
		return
	}
	testing.expectf(
		t,
		source_total == 30 && source_keys < source_total,
		"the synthesized source must be long-GOP: %d keyframes of %d frames",
		source_keys,
		source_total,
	)

	control: export.Render_Control
	gen_ok, gen_err := generate(source, proxy, staging, 320, 180, 30, 1, 0, &control)
	gen_failed := !testing.expectf(
		t,
		gen_ok,
		"generate the proxy (a hardware H.264 encoder is required): %s",
		gen_err,
	)
	if gen_err != "" {
		delete(gen_err)
	}
	if gen_failed {
		return
	}
	testing.expectf(t, !os.exists(staging), "the staging file must be moved into place")
	testing.expect_value(t, export.control_progress(&control), 1.0)

	proxy_total, proxy_keys, proxy_probe_err := probe_keyframes(proxy)
	proxy_probe_failed := !testing.expectf(t, proxy_probe_err == "", "probe the proxy: %s", proxy_probe_err)
	if proxy_probe_err != "" {
		delete(proxy_probe_err)
	}
	if proxy_probe_failed {
		return
	}
	testing.expectf(
		t,
		proxy_total == source_total && proxy_keys == proxy_total,
		"the proxy must be all-intra: %d keyframes of %d frames (source %d of %d)",
		proxy_keys,
		proxy_total,
		source_keys,
		source_total,
	)

	psnr, psnr_err := probe_psnr(proxy, source)
	psnr_probe_failed := !testing.expectf(t, psnr_err == "", "probe proxy PSNR: %s", psnr_err)
	if psnr_err != "" {
		delete(psnr_err)
	}
	if psnr_probe_failed {
		return
	}
	fmt.printf("proxy PSNR %.3f dB (floor %.3f dB)\n", psnr, PROXY_PSNR_FLOOR_DB)
	testing.expectf(
		t,
		psnr >= PROXY_PSNR_FLOOR_DB,
		"proxy PSNR %.2f dB is below the %.2f dB floor",
		psnr,
		PROXY_PSNR_FLOOR_DB,
	)

	testing.expect(t, seek_and_decode(proxy), "seeking to mid-stream and decoding one proxy frame")
}
