package ffmpeg

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

import "../child"

SUITE_PATH :: "src/ffmpeg"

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

ffmpeg_path :: proc() -> string {
	if ffmpeg_tool != "" {
		return ffmpeg_tool
	}

	exe_dir := filepath.dir(os.args[0])
	candidates := [?]string{
		filepath.join([]string{exe_dir, "ffmpeg.exe"}) or_else "",
		filepath.join([]string{exe_dir, "..", "..", "..", "target", "ffmpeg", "bin", "ffmpeg.exe"}) or_else "",
	}
	for candidate in candidates {
		if candidate != "" && os.exists(candidate) {
			return candidate
		}
	}
	return "ffmpeg"
}

ffprobe_path :: proc() -> string {
	if ffprobe_tool != "" {
		return ffprobe_tool
	}

	exe_dir := filepath.dir(os.args[0])
	candidates := [?]string{
		filepath.join([]string{exe_dir, "ffprobe.exe"}) or_else "",
		filepath.join([]string{exe_dir, "..", "..", "..", "target", "ffmpeg", "bin", "ffprobe.exe"}) or_else "",
	}
	for candidate in candidates {
		if candidate != "" && os.exists(candidate) {
			return candidate
		}
	}
	return "ffprobe"
}

encoder_export_nvenc := []string{"-c:v", "h264_nvenc", "-preset", "p5", "-rc", "vbr", "-cq", "20", "-b:v", "0"}
encoder_export_qsv := []string{"-c:v", "h264_qsv", "-preset", "medium", "-global_quality", "20"}
encoder_export_amf := []string{"-c:v", "h264_amf", "-quality", "balanced", "-rc", "cqp", "-qp_i", "20", "-qp_p", "22"}
encoder_export_mf := []string{"-c:v", "h264_mf", "-rate_control", "quality", "-quality", "80"}
encoder_export_x264 := []string{"-c:v", "libx264", "-preset", "medium", "-crf", "18"}

encoder_export_args :: proc(kind: Encoder_Kind) -> []string {
	switch kind {
	case .NVENC:
		return encoder_export_nvenc
	case .QSV:
		return encoder_export_qsv
	case .AMF:
		return encoder_export_amf
	case .MF:
		return encoder_export_mf
	case .X264, .Auto:
		return encoder_export_x264
	}
	return encoder_export_x264
}

Encoder_Export_Args :: struct {
	values: [dynamic]string,
	owned:  [dynamic]string,
}

encoder_export_args_destroy :: proc(args: ^Encoder_Export_Args) {
	delete(args.values)
	for text in args.owned {
		delete(text)
	}
	delete(args.owned)
}

encoder_export_bitrate_args :: proc(kind: Encoder_Kind, bitrate: int) -> (out: Encoder_Export_Args) {
	target := max(bitrate, 100_000)
	max_rate := target * 3 / 2
	buffer := target * 2
	target_text := fmt.aprintf("%d", target)
	max_text := fmt.aprintf("%d", max_rate)
	buffer_text := fmt.aprintf("%d", buffer)
	append(&out.owned, target_text, max_text, buffer_text)
	switch kind {
	case .NVENC:
		append(
			&out.values,
			"-c:v", "h264_nvenc",
			"-preset", "p4",
			"-tune", "hq",
			"-rc", "vbr",
			"-spatial-aq", "1",
			"-temporal-aq", "1",
			"-b_ref_mode", "middle",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	case .QSV:
		append(
			&out.values,
			"-c:v", "h264_qsv",
			"-preset", "medium",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	case .AMF:
		append(
			&out.values,
			"-c:v", "h264_amf",
			"-quality", "quality",
			"-rc", "vbr_peak",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	case .MF:
		append(&out.values, "-c:v", "h264_mf", "-rate_control", "quality", "-quality", "80")
	case .X264, .Auto:
		append(
			&out.values,
			"-c:v", "libx264",
			"-preset", "medium",
			"-b:v", target_text,
			"-maxrate", max_text,
			"-bufsize", buffer_text,
		)
	}
	return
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

encoder_pick :: proc() -> Encoder_Kind {
	@(static) picked: Encoder_Kind
	@(static) known: bool
	if known {
		return picked
	}
	known = true

	if encoder_override != "" {
		k := encoder_kind_from_name(encoder_override)
		if k != .Auto && encoder_probe(k) {
			picked = k
			return picked
		}
	}

	for candidate in ([]Encoder_Kind{.NVENC, .QSV, .AMF, .MF, .X264}) {
		if encoder_probe(candidate) {
			picked = candidate
			return picked
		}
	}
	picked = .X264
	return picked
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
