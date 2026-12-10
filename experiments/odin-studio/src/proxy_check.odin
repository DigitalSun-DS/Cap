package main

import "core:fmt"
import "core:os/os2"
import "core:time"

import "harness"
import "proxy_gpu"
import "proxy_gpu/policy"
import "testargs"

proxy_quality_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	return proxy_quality_run(args, .MF, .Hardware)
}

proxy_quality_x264_runner :: proc(args: ^testargs.Args) -> harness.Runner_Result {
	return proxy_quality_run(args, .X264, .Software)
}

proxy_quality_run :: proc(
	args: ^testargs.Args,
	encoder: policy.Proxy_Encoder,
	tier: harness.Test_Tier,
) -> harness.Runner_Result {
	harness.test_begin(args.name, tier)

	dir := harness.test_path(fmt.tprintf("proxy-quality-%d", time.time_to_unix_nano(time.now())))
	defer delete(dir)
	defer os2.remove_all(dir)
	if mkdir_err := os2.make_directory_all(dir); mkdir_err != nil {
		harness.test_abort("could not create the proxy-quality dir %s: %v", dir, mkdir_err)
		return .Done
	}

	result, failure, err := proxy_gpu.run_quality_check(dir, encoder)
	if failure == .Unavailable {
		reason := err
		if reason == "" {
			reason = "no hardware H.264 encoder or ffmpeg/ffprobe is available"
		}
		harness.test_skip(reason)
		if err != "" {
			delete(err)
		}
		return .Done
	}
	if failure == .Failed {
		harness.test_abort("%s", err)
		if err != "" {
			delete(err)
		}
		return .Done
	}
	if err != "" {
		delete(err)
	}

	harness.test_metric("proxy_psnr_db", result.psnr)
	harness.test_metric("source_frames", f64(result.source_total))
	harness.test_metric("source_keyframes", f64(result.source_keys))
	harness.test_metric("proxy_frames", f64(result.proxy_total))
	harness.test_metric("proxy_keyframes", f64(result.proxy_keys))
	fmt.printf(
		"proxy-quality psnr=%.3f dB source=%d/%d proxy=%d/%d seek=%v\n",
		result.psnr,
		result.source_keys,
		result.source_total,
		result.proxy_keys,
		result.proxy_total,
		result.seek_ok,
	)
	_ = harness.test_require(
		result.source_total == 30 && result.source_keys < result.source_total,
		"the synthesized source must be long-GOP: %d keyframes of %d frames",
		result.source_keys,
		result.source_total,
	)
	_ = harness.test_require(result.staging_gone, "the staging file must be moved into place")
	_ = harness.test_require(result.progress == 1.0, "proxy generation progress must reach 1.0, got %v", result.progress)
	_ = harness.test_require(
		result.proxy_total == result.source_total && result.proxy_keys == result.proxy_total,
		"the proxy must be all-intra: %d keyframes of %d frames (source %d of %d)",
		result.proxy_keys,
		result.proxy_total,
		result.source_keys,
		result.source_total,
	)
	_ = harness.test_require(result.seek_ok, "seeking to mid-stream and decoding one proxy frame")
	harness.test_end()
	return .Done
}
