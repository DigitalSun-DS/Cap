package main

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

SPAWN_OWNER_SUFFIX :: "src/child/child.odin"
EXEC_OWNER_SUFFIX :: "src/suite/suite.odin"
READ_DIR_OWNER_SUFFIX :: "src/suite/report.odin"
SCAN_SELF_SUFFIX :: "tools/test-all/invariants_test.odin"

find_src_root :: proc() -> string {
	for candidate in ([]string{"src", "../../src"}) {
		probe := filepath.join({candidate, "testargs"})
		exists := os.exists(probe)
		delete(probe)
		if exists {
			return candidate
		}
	}
	return ""
}

normalized :: proc(path: string) -> string {
	result, _ := strings.replace_all(path, "\\", "/", context.temp_allocator)
	return result
}

scan_source_dir :: proc(t: ^testing.T, dir: string) {
	handle, open_err := os.open(dir)
	if open_err != nil {
		testing.expectf(t, false, "could not open %s", dir)
		return
	}
	defer os.close(handle)
	entries, read_err := os.read_dir(handle, -1)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s", dir)
		return
	}
	defer {
		for entry in entries {
			delete(entry.fullpath)
		}
		delete(entries)
	}

	for entry in entries {
		if entry.is_dir {
			if entry.name == "lib" || entry.name == "vendor" || strings.has_prefix(entry.name, ".") {
				continue
			}
			scan_source_dir(t, entry.fullpath)
			continue
		}
		if !strings.has_suffix(entry.name, ".odin") {
			continue
		}
		data, read_ok := os.read_entire_file(entry.fullpath, context.allocator)
		if !read_ok {
			testing.expectf(t, false, "could not read %s", entry.fullpath)
			continue
		}
		text := string(data)
		path := normalized(entry.fullpath)
		if strings.has_suffix(path, SCAN_SELF_SUFFIX) {
			delete(data)
			continue
		}
		if strings.contains(text, "os2.process_start") && !strings.has_suffix(path, SPAWN_OWNER_SUFFIX) {
			testing.expectf(
				t,
				false,
				"%s creates a process directly; use child.spawn or child.start_desc",
				path,
			)
		}
		if strings.contains(text, "os2.process_exec") && !strings.has_suffix(path, EXEC_OWNER_SUFFIX) {
			testing.expectf(
				t,
				false,
				"%s runs a process directly; use child.run_capture",
				path,
			)
		}
		if strings.contains(text, "os.open(") &&
		   !strings.has_suffix(path, READ_DIR_OWNER_SUFFIX) &&
		   !strings.has_suffix(entry.name, "_test.odin") {
			testing.expectf(
				t,
				false,
				"%s opens a file with core:os (inheritable); use os2.write_entire_file or a non-inheritable handle",
				path,
			)
		}
		if (strings.contains(text, "os.write_entire_file") ||
			   strings.contains(text, "os.write_entire_file_or_err")) &&
		   !strings.has_suffix(entry.name, "_test.odin") {
			testing.expectf(
				t,
				false,
				"%s writes a file with core:os (inheritable); use os2.write_entire_file",
				path,
			)
		}
		delete(data)
	}
}

@(test)
test_process_creation_and_inheritable_opens_have_one_owner :: proc(t: ^testing.T) {
	root := find_src_root()
	testing.expectf(t, root != "", "could not locate the src tree from the test working directory")
	if root == "" {
		return
	}
	studio := filepath.dir(root)
	defer delete(studio)
	scan_source_dir(t, studio)
}
