package ffmpeg

import "core:testing"

@(test)
test_parse_media_reads_video_and_audio :: proc(t: ^testing.T) {
	report := "codec_type=video\nwidth=1920\nheight=1080\navg_frame_rate=30000/1001\ncodec_type=audio\navg_frame_rate=0/0\nduration=12.500000\n"
	media, parse_err := parse_media(report)
	testing.expect(t, parse_err == .None, "a complete report parses")
	testing.expectf(
		t,
		media.width == 1920 && media.height == 1080,
		"size: %dx%d",
		media.width,
		media.height,
	)
	testing.expectf(t, media.fps == 30, "fps: %d", media.fps)
	testing.expectf(t, abs(media.duration - 12.5) < 1e-6, "duration: %v", media.duration)
	testing.expect(t, media.has_audio, "the audio stream is present")
}

@(test)
test_parse_media_video_only_has_no_audio :: proc(t: ^testing.T) {
	report := "codec_type=video\nwidth=96\nheight=54\navg_frame_rate=10/1\nduration=2.000000\n"
	media, parse_err := parse_media(report)
	testing.expect(t, parse_err == .None, "a video-only report parses")
	testing.expectf(
		t,
		media.width == 96 && media.height == 54,
		"size: %dx%d",
		media.width,
		media.height,
	)
	testing.expectf(t, media.fps == 10, "fps: %d", media.fps)
	testing.expectf(t, abs(media.duration - 2) < 1e-6, "duration: %v", media.duration)
	testing.expect(t, !media.has_audio, "a missing audio stream is not an error")
}

@(test)
test_parse_media_audio_only_has_no_video :: proc(t: ^testing.T) {
	report := "codec_type=audio\navg_frame_rate=0/0\nduration=1.000000\n"
	media, parse_err := parse_media(report)
	testing.expect(t, parse_err == .No_Video, "an audio-only report has no video")
	testing.expect(t, media.has_audio, "the audio stream is present")
	testing.expectf(t, abs(media.duration - 1) < 1e-6, "duration: %v", media.duration)
}

@(test)
test_parse_media_rejects_empty_and_malformed :: proc(t: ^testing.T) {
	for report in ([]string{"", "   \n", "garbage", "codec_name=h264\nwidth=N/A\nheight=54\n"}) {
		_, parse_err := parse_media(report)
		testing.expectf(t, parse_err == .No_Video, "%q has no video size", report)
	}

	for report in ([]string{
		"codec_type=video\nwidth=96\nheight=54\navg_frame_rate=10/1\n",
		"codec_type=video\nwidth=96\nheight=54\navg_frame_rate=10/1\nduration=0.000000\n",
		"codec_type=video\nwidth=96\nheight=54\navg_frame_rate=10/1\nduration=abc\n",
	}) {
		_, parse_err := parse_media(report)
		testing.expectf(t, parse_err == .No_Duration, "%q has no valid duration", report)
	}
}
