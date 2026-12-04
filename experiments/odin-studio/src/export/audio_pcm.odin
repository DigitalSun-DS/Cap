package export

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:strings"
import "core:time"

import "../child"
import "../ffmpeg"
import "../model"

// Interleaved 48 kHz stereo s16le: the SinkWriter's AAC input format. These
// must match the PCM media type in src/mf/writer.odin.
AUDIO_PCM_RATE :: 48000
AUDIO_PCM_CHANNELS :: 2
AUDIO_PCM_BYTES_PER_FRAME :: AUDIO_PCM_CHANNELS * 2

// Mixed PCM from the FFmpeg audio graph. The export host owns the encoder and
// writer; this only produces samples.
Audio_PCM :: struct {
	pipe:        child.Child,
	filter_path: string,
	opened:      bool,
}

audio_pcm_open :: proc(
	plan: ^Render_Plan,
	sources: []model.Timeline_Source,
	staging: string,
) -> (
	pcm: Audio_PCM,
	ok: bool,
	err: string,
) {
	pcm.filter_path = fmt.aprintf("%s.audio.filter.txt", staging)
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	write_audio_graph(&builder, plan, sources)
	if write_err := os2.write_entire_file(pcm.filter_path, transmute([]u8)strings.to_string(builder)); write_err != nil {
		delete(pcm.filter_path)
		return {}, false, fmt.aprintf("could not write the audio filter graph: %v", write_err)
	}

	args: [dynamic]string
	defer delete(args)
	append(&args, ffmpeg.ffmpeg_path(), "-hide_banner", "-loglevel", "error")
	for segment in plan.segments {
		append(&args, "-i", sources[segment.source].path)
	}
	for audio in plan.audio {
		append(&args, "-i", sources[audio.source].path)
	}
	label_buf: [16]u8
	label := fmt.bprintf(label_buf[:], "[%s]", audio_output_label(plan))
	append(
		&args,
		"-filter_complex_script", pcm.filter_path,
		"-map", label,
		"-vn",
		"-ac", "2",
		"-ar", "48000",
		"-f", "s16le",
		"-acodec", "pcm_s16le",
		"-",
	)
	pipe, started, spawn_err := child.spawn(args[:])
	if !started {
		defer delete(spawn_err)
		_ = os.remove(pcm.filter_path)
		delete(pcm.filter_path)
		return {}, false, fmt.aprintf("the audio mix could not start: %v", spawn_err)
	}
	pcm.pipe = pipe
	pcm.opened = true
	return pcm, true, ""
}

audio_pcm_poll :: proc(pcm: ^Audio_PCM) -> (has_data, exited: bool) {
	if !pcm.opened {
		return false, true
	}
	return child.poll(&pcm.pipe)
}

audio_pcm_read :: proc(pcm: ^Audio_PCM, dst: []u8) -> (n: int, ok: bool) {
	if !pcm.opened {
		return 0, false
	}
	return child.read(&pcm.pipe, dst)
}

audio_pcm_kill :: proc(pcm: ^Audio_PCM) {
	if pcm.opened {
		child.kill(&pcm.pipe)
	}
}

audio_pcm_wait :: proc(pcm: ^Audio_PCM, timeout := 10 * time.Second) -> (exited: bool, code: int) {
	if !pcm.opened {
		return true, 0
	}
	state, wait_err := child.wait(&pcm.pipe, timeout)
	if wait_err != nil {
		return false, 0
	}
	return state.exited, state.exit_code
}

audio_pcm_close :: proc(pcm: ^Audio_PCM) {
	if pcm.opened {
		child.close(&pcm.pipe)
		pcm.opened = false
	}
	if pcm.filter_path != "" {
		_ = os.remove(pcm.filter_path)
		delete(pcm.filter_path)
		pcm.filter_path = ""
	}
}
