package scene

import "../model"

// The program track is the first visible media track with clips: the lowest
// visible media track index. Selection is an editing concern and never changes
// the rendered frame, the zoom anchor or the program audio mapping.
program_track :: proc(timeline: ^model.Timeline) -> (track: int, ok: bool) {
	if timeline == nil {
		return -1, false
	}
	for &entry, index in timeline.tracks {
		if entry.kind == .Media && !entry.hidden && len(entry.clips) > 0 {
			return index, true
		}
	}
	return -1, false
}
