package ffmpeg

import "core:os"
import "core:path/filepath"
import "core:strings"

import "../child"

SUITE_PATH :: "src/ffmpeg"

FRAGMENTED_MOVFLAGS :: "+frag_keyframe+empty_moov+default_base_moof"
FASTSTART_MOVFLAGS :: "+faststart"
// 0.5s fragments match the capture GOP cadence (fps/2), so a killed encode
// still ends on a playable fragment boundary.
FRAG_DURATION_US :: 500_000
FRAG_DURATION_ARG :: "500000"

append_fragmented_flags :: proc(args: ^[dynamic]string) {
	append(args, "-movflags", FRAGMENTED_MOVFLAGS, "-frag_duration", FRAG_DURATION_ARG)
}

append_faststart_flags :: proc(args: ^[dynamic]string) {
	append(args, "-movflags", FASTSTART_MOVFLAGS)
}

Encoder_Kind :: enum u8 {
	Auto,
	NVENC,
	QSV,
	AMF,
	MF,
	X264,
}

encoder_kind_name :: proc(kind: Encoder_Kind) -> string {
	switch kind {
	case .NVENC:
		return "NVENC"
	case .QSV:
		return "Quick Sync"
	case .AMF:
		return "AMF"
	case .MF:
		return "Media Foundation"
	case .X264:
		return "x264"
	case .Auto:
		return "auto"
	}
	return "unknown"
}

encoder_kind_from_name :: proc(name: string) -> Encoder_Kind {
	lowered := strings.to_lower(name)
	defer delete(lowered)
	switch lowered {
	case "nvenc", "h264_nvenc":
		return .NVENC
	case "qsv", "h264_qsv":
		return .QSV
	case "amf", "h264_amf":
		return .AMF
	case "mf", "h264_mf":
		return .MF
	case "x264", "libx264":
		return .X264
	}
	return .Auto
}

ffmpeg_tool: string
ffprobe_tool: string
encoder_override: string

configure :: proc(ffmpeg_path, ffprobe_path, encoder_name: string) {
	ffmpeg_tool = ffmpeg_path
	ffprobe_tool = ffprobe_path
	encoder_override = encoder_name
}

tool_path_resolved :: proc(configured, exe_name, bare_name: string) -> (path: string, owned: bool) {
	if configured != "" {
		return configured, false
	}
	exe_dir := filepath.dir(os.args[0])
	candidates := [?]string{
		filepath.join([]string{exe_dir, exe_name}) or_else "",
		filepath.join([]string{exe_dir, "..", "..", "..", "target", "ffmpeg", "bin", exe_name}) or_else "",
	}
	delete(exe_dir)
	for candidate in candidates {
		if candidate != "" && os.exists(candidate) {
			return candidate, true
		}
		if candidate != "" {
			delete(candidate)
		}
	}
	return bare_name, false
}

ffmpeg_path :: proc() -> string {
	path, _ := tool_path_resolved(ffmpeg_tool, "ffmpeg.exe", "ffmpeg")
	return path
}

ffmpeg_path_owned :: proc() -> string {
	path, owned := tool_path_resolved(ffmpeg_tool, "ffmpeg.exe", "ffmpeg")
	cloned := strings.clone(path)
	if owned {
		delete(path)
	}
	return cloned
}

ffprobe_path :: proc() -> string {
	path, _ := tool_path_resolved(ffprobe_tool, "ffprobe.exe", "ffprobe")
	return path
}

ffprobe_path_owned :: proc() -> string {
	path, owned := tool_path_resolved(ffprobe_tool, "ffprobe.exe", "ffprobe")
	cloned := strings.clone(path)
	if owned {
		delete(path)
	}
	return cloned
}

encoder_codec_name :: proc(kind: Encoder_Kind) -> string {
	switch kind {
	case .NVENC:
		return "h264_nvenc"
	case .QSV:
		return "h264_qsv"
	case .AMF:
		return "h264_amf"
	case .MF:
		return "h264_mf"
	case .X264:
		return "libx264"
	case .Auto:
		return "libx264"
	}
	return "libx264"
}

encoder_probe :: proc(kind: Encoder_Kind) -> bool {
	if kind == .Auto {
		return false
	}
	args := []string{
		ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-f", "lavfi",
		"-i", "nullsrc=s=256x144:r=30",
		"-frames:v", "2",
		"-c:v", encoder_codec_name(kind),
		"-f", "null",
		"-",
	}
	captured, run_err := child.run_capture(args)
	defer delete(captured.stdout)
	defer delete(captured.stderr)
	if run_err != "" {
		return false
	}
	return captured.state.exited && captured.state.exit_code == 0
}

capture_encoder_kind :: proc(kind: Encoder_Kind) -> bool {
	switch kind {
	case .NVENC, .QSV, .AMF:
		return true
	case .Auto, .MF, .X264:
		return false
	}
	return false
}

encoder_pick_capture :: proc() -> (kind: Encoder_Kind, ok: bool) {
	@(static) picked: Encoder_Kind
	@(static) found: bool
	@(static) known: bool
	if known {
		return picked, found
	}
	known = true

	if encoder_override != "" {
		override_kind := encoder_kind_from_name(encoder_override)
		if capture_encoder_kind(override_kind) && encoder_probe(override_kind) {
			picked = override_kind
			found = true
		}
		return picked, found
	}

	for candidate in ([]Encoder_Kind{.NVENC, .QSV, .AMF}) {
		if encoder_probe(candidate) {
			picked = candidate
			found = true
			return picked, found
		}
	}
	return picked, found
}
