package jsonfile

import "core:encoding/json"
import "core:fmt"
import "core:os/os2"

SUITE_PATH :: "src/jsonfile"

write_atomic :: proc(
	path: string,
	value: any,
	options := json.Marshal_Options{pretty = true},
) -> (
	ok: bool,
	err: string,
) {
	data, marshal_err := json.marshal(value, options)
	if marshal_err != nil {
		return false, fmt.tprintf("JSON: %v", marshal_err)
	}
	defer delete(data)

	temporary := fmt.aprintf("%s.tmp", path)
	defer delete(temporary)
	if write_err := os2.write_entire_file(temporary, data); write_err != nil {
		_ = os2.remove(temporary)
		return false, fmt.tprintf("could not write %s: %v", temporary, write_err)
	}
	if rename_err := os2.rename(temporary, path); rename_err != nil {
		_ = os2.remove(temporary)
		return false, fmt.tprintf("could not replace %s: %v", path, rename_err)
	}
	return true, ""
}
