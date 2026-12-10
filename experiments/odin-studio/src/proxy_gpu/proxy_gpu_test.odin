package proxy_gpu

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:testing"
import "core:time"

import "policy"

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

@(test)
test_proxy_generate_writes_an_all_intra_proxy :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer delete(dir)
	defer os2.remove_all(dir)

	result, failure, err := run_quality_check(dir, .MF)
	run_failed := !testing.expectf(t, failure == .None, "run the proxy quality check: %s", err)
	if err != "" {
		delete(err)
	}
	if run_failed {
		return
	}
	testing.expectf(
		t,
		result.source_total == 30 && result.source_keys < result.source_total,
		"the synthesized source must be long-GOP: %d keyframes of %d frames",
		result.source_keys,
		result.source_total,
	)
	testing.expectf(t, result.staging_gone, "the staging file must be moved into place")
	testing.expect_value(t, result.progress, 1.0)
	testing.expectf(
		t,
		result.proxy_total == result.source_total && result.proxy_keys == result.proxy_total,
		"the proxy must be all-intra: %d keyframes of %d frames (source %d of %d)",
		result.proxy_keys,
		result.proxy_total,
		result.source_keys,
		result.source_total,
	)
	fmt.printf("proxy PSNR %.3f dB (floor %.3f dB)\n", result.psnr, policy.PROXY_PSNR_FLOOR_DB)
	testing.expectf(
		t,
		result.psnr >= policy.PROXY_PSNR_FLOOR_DB,
		"proxy PSNR %.2f dB is below the %.2f dB floor",
		result.psnr,
		policy.PROXY_PSNR_FLOOR_DB,
	)
	testing.expect(t, result.seek_ok, "seeking to mid-stream and decoding one proxy frame")
}

@(test)
test_proxy_generate_x264_writes_an_all_intra_proxy :: proc(t: ^testing.T) {
	dir := test_temp_dir()
	defer delete(dir)
	defer os2.remove_all(dir)

	result, failure, err := run_quality_check(dir, .X264)
	if failure == .Unavailable {
		fmt.printf("proxy x264 quality check unavailable: %s\n", err)
		if err != "" {
			delete(err)
		}
		return
	}
	run_failed := !testing.expectf(t, failure == .None, "run the x264 proxy quality check: %s", err)
	if err != "" {
		delete(err)
	}
	if run_failed {
		return
	}
	testing.expectf(
		t,
		result.source_total == 30 && result.source_keys < result.source_total,
		"the synthesized source must be long-GOP: %d keyframes of %d frames",
		result.source_keys,
		result.source_total,
	)
	testing.expectf(t, result.staging_gone, "the staging file must be moved into place")
	testing.expect_value(t, result.progress, 1.0)
	testing.expectf(
		t,
		result.proxy_total == result.source_total && result.proxy_keys == result.proxy_total,
		"the proxy must be all-intra: %d keyframes of %d frames (source %d of %d)",
		result.proxy_keys,
		result.proxy_total,
		result.source_keys,
		result.source_total,
	)
	fmt.printf("proxy x264 PSNR %.3f dB (floor %.3f dB)\n", result.psnr, policy.PROXY_PSNR_FLOOR_DB_X264)
	testing.expectf(
		t,
		result.psnr >= policy.PROXY_PSNR_FLOOR_DB_X264,
		"proxy x264 PSNR %.2f dB is below the %.2f dB floor",
		result.psnr,
		policy.PROXY_PSNR_FLOOR_DB_X264,
	)
	testing.expect(t, result.seek_ok, "seeking to mid-stream and decoding one proxy frame")
}
