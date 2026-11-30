package export

import "core:fmt"
import "core:strings"

DEFAULT_OUTPUT_STEM :: "timeline"

Command :: enum u8 {
	Cancel,
	Empty,
	Choose_Path,
}

command :: proc(running: bool, clip_count: int) -> Command {
	if running {
		return .Cancel
	}
	if clip_count <= 0 {
		return .Empty
	}
	return .Choose_Path
}

default_name :: proc(project_name: string) -> string {
	stem := project_name
	if stem == "" {
		stem = DEFAULT_OUTPUT_STEM
	}
	return fmt.aprintf("export-%s.mp4", stem)
}

output_path :: proc(chosen: string) -> string {
	if strings.has_suffix(chosen, ".mp4") {
		return strings.clone(chosen)
	}
	return fmt.aprintf("%s.mp4", chosen)
}
