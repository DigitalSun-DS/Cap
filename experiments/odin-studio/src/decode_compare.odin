package main

import "core:fmt"
import "core:math"
import "core:os/os2"

import "export"
import "ffmpeg"
import "harness"
import "mf"
import "preview_policy"

DECODE_COMPARE_MAX_RMSE :: 0.06
DECODE_COMPARE_FRACTIONS := [5]f64{0.0, 0.05, 0.25, 0.5, 0.9}

decode_compare_ffmpeg_frame :: proc(path: string, at: f64, out_w: int) -> (rgb: []u8, ok: bool) {
	seconds: [32]u8
	seconds_text := fmt.bprintf(seconds[:], "%.6f", at)
	filter := fmt.aprintf("scale=%d:-2", out_w)
	defer delete(filter)
	args := []string{
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-ss", seconds_text,
		"-i", path,
		"-an", "-sn", "-dn",
		"-frames:v", "1",
		"-vf", filter,
		"-f", "rawvideo",
		"-pix_fmt", "rgb24",
		"-",
	}

	read_end, write_end, pipe_err := os2.pipe()
	if pipe_err != nil {
		fmt.eprintln("decode-compare: ffmpeg pipe:", pipe_err)
		return nil, false
	}
	process: os2.Process
	{
		defer os2.close(write_end)
		process, pipe_err = os2.process_start({command = args, stdout = write_end})
	}
	if pipe_err != nil {
		_ = os2.close(read_end)
		fmt.eprintln("decode-compare: ffmpeg start:", pipe_err)
		return nil, false
	}

	pixels: [dynamic]u8
	chunk: [64 * 1024]u8
	for {
		n, read_err := os2.read(read_end, chunk[:])
		if n > 0 {
			append(&pixels, ..chunk[:n])
		}
		if n <= 0 || read_err != nil {
			break
		}
	}
	_ = os2.close(read_end)
	state, wait_err := os2.process_wait(process)
	_ = os2.process_close(process)
	if wait_err != nil {
		fmt.eprintln("decode-compare: ffmpeg wait:", wait_err)
		delete(pixels)
		return nil, false
	}
	if !state.exited || state.exit_code != 0 {
		fmt.eprintln("decode-compare: ffmpeg exited", state.exit_code, "at", at)
		delete(pixels)
		return nil, false
	}
	return pixels[:], true
}

decode_compare_test :: proc(path: string) {
	harness.test_begin("decode-compare", .Hardware)
	if path == "" {
		harness.test_abort("pass --open <video>")
		return
	}

	thread_ok, thread_err := mf.thread_init()
	if !thread_ok {
		if thread_err != "" {
			harness.test_abort("Media Foundation unavailable: %s", thread_err)
			delete(thread_err)
		} else {
			harness.test_abort("Media Foundation unavailable")
		}
		return
	}
	defer mf.thread_shutdown()

	_, src_w, src_h, _, _, _ := export.probe_media(path)
	compare_w := preview_policy.width_for(src_w, src_h, preview_width_cap)

	reader: mf.Reader
	opened, open_err := mf.open(&reader, path, u32(compare_w))
	if !opened {
		if open_err != "" {
			harness.test_abort("Media Foundation hardware decode unavailable: %s", open_err)
			delete(open_err)
		} else {
			harness.test_abort("Media Foundation hardware decode unavailable")
		}
		harness.test_detail("this check validates the hardware scrub path; no fallback is attempted")
		return
	}
	defer mf.close(&reader)

	info := mf.info(&reader)
	if info.Fps_N == 0 || info.Fps_D == 0 {
		harness.test_abort("the source has no frame rate")
		return
	}
	fps := f64(info.Fps_N) / f64(info.Fps_D)
	if info.Duration <= 0 {
		harness.test_abort("the source has no duration")
		return
	}
	mf_out_w := int(info.Out_W)
	mf_out_h := int(info.Out_H)
	if mf_out_w <= 0 || mf_out_h <= 0 {
		harness.test_abort("Media Foundation returned no output size")
		return
	}
	frame_bytes := mf_out_w * mf_out_h * 3
	last_frame := max(int(info.Duration * fps) - 1, 0)
	worst_rmse := 0.0

	for fraction in DECODE_COMPARE_FRACTIONS {
		frame := int(f64(last_frame) * fraction)
		// mf.read_frame returns the frame held at or before the target, while
		// FFmpeg's -ss lands on the frame start, so the same frame number needs
		// timestamps half a frame apart.
		mf_at := (f64(frame) + 0.5) / fps
		ffmpeg_at := f64(frame) / fps

		mf_rgb, _, mf_ok := mf.read_frame(&reader, mf_at)
		if !mf_ok {
			harness.test_abort("Media Foundation decode failed at frame %d", frame)
			return
		}
		ffmpeg_rgb, ffmpeg_ok := decode_compare_ffmpeg_frame(path, ffmpeg_at, compare_w)
		if !ffmpeg_ok {
			harness.test_abort("FFmpeg decode failed at frame %d", frame)
			return
		}

		if len(mf_rgb) != frame_bytes || len(ffmpeg_rgb) != frame_bytes {
			harness.test_abort(
				"frame size mismatch mf %d ffmpeg %d expected %d",
				len(mf_rgb),
				len(ffmpeg_rgb),
				frame_bytes,
			)
			delete(ffmpeg_rgb)
			return
		}

		sum_squared := 0.0
		for value, index in mf_rgb {
			diff := f64(value) - f64(ffmpeg_rgb[index])
			sum_squared += diff * diff
		}
		delete(ffmpeg_rgb)

		rmse_bytes := math.sqrt(sum_squared / f64(frame_bytes))
		rmse := rmse_bytes / 255.0
		worst_rmse = max(worst_rmse, rmse)
		if rmse_bytes > 0 {
			psnr := 20 * math.log10(255.0 / rmse_bytes)
			fmt.printf(
				"decode-compare frame %d at %.3f rmse %.4f psnr %.1f\n",
				frame,
				ffmpeg_at,
				rmse,
				psnr,
			)
		} else {
			fmt.printf("decode-compare frame %d at %.3f rmse 0.0000 psnr inf\n", frame, ffmpeg_at)
		}
	}

	harness.test_metric("rmse", worst_rmse)
	harness.test_metric("allowance", DECODE_COMPARE_MAX_RMSE)
	fmt.printf(
		"decode-compare worst rmse %.4f allowance %.2f\n",
		worst_rmse,
		DECODE_COMPARE_MAX_RMSE,
	)
	if worst_rmse > DECODE_COMPARE_MAX_RMSE {
		harness.test_abort("RMSE above allowance %.4f", worst_rmse)
		return
	}
	fmt.println("decode-compare ok")
	harness.test_end()
}
