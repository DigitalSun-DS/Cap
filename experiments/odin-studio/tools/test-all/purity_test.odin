package main

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

PURE_FORBIDDEN_PREFIXES := [?]string {
	"bui",
	"core:sys/",
	"vendor:",
}

// `child` creates the process pipes, so it must clear the inherit flag on the
// end the parent keeps; that needs the Win32 handle API.
PURE_IMPORT_EXCEPTIONS := [?]struct {
	suite:       string,
	import_path: string,
} {
	{"child", "core:sys/windows"},
}

pure_suite_names :: proc() -> [dynamic]string {
	names := make([dynamic]string, 0, len(SUITE_PATHS))
	for path in SUITE_PATHS {
		append(&names, path[strings.index(path, "src/") + 4:])
	}
	return names
}

pure_import_target :: proc(suite, import_path: string) -> (string, bool) {
	if index := strings.index(import_path, "src/"); index >= 0 {
		return import_path[index + 4:], true
	}
	trimmed := import_path
	base := suite
	for strings.has_prefix(trimmed, "../") {
		trimmed = trimmed[3:]
		if index := strings.last_index(base, "/"); index >= 0 {
			base = base[:index]
		} else {
			base = ""
		}
	}
	if strings.has_prefix(trimmed, "./") {
		trimmed = trimmed[2:]
	}
	if base == "" || base == "." {
		return trimmed, true
	}
	return strings.concatenate({base, "/", trimmed}, context.temp_allocator), true
}

pure_import_lines :: proc(dir: string) -> (lines: [dynamic]string, ok: bool) {
	handle, open_err := os.open(dir)
	if open_err != nil {
		return nil, false
	}
	defer os.close(handle)

	entries, read_err := os.read_dir(handle, -1)
	if read_err != nil {
		return nil, false
	}
	defer {
		for entry in entries {
			delete(entry.fullpath)
		}
		delete(entries)
	}

	lines = make([dynamic]string)
	for entry in entries {
		if entry.is_dir || !strings.has_suffix(entry.name, ".odin") {
			continue
		}
		path := filepath.join({dir, entry.name}, context.allocator) or_else ""
		if path == "" {
			continue
		}
		data, read_ok := os.read_entire_file(path, context.allocator)
		delete(path)
		if !read_ok {
			continue
		}
		for line in strings.split_lines(string(data), context.temp_allocator) {
			trimmed := strings.trim_space(line)
			if !strings.has_prefix(trimmed, "import ") {
				continue
			}
			rest := trimmed[len("import "):]
			start := strings.index(rest, "\"")
			if start < 0 {
				continue
			}
			end := strings.index(rest[start + 1:], "\"")
			if end < 0 {
				continue
			}
			append(
				&lines,
				strings.concatenate(
					{entry.name, ": ", rest[start + 1:][:end]},
					context.allocator,
				),
			)
		}
		delete(data)
	}
	return lines, true
}

free_import_lines :: proc(lines: [dynamic]string) {
	for line in lines {
		delete(line)
	}
	delete(lines)
}

@(test)
test_pure_packages_import_only_pure_packages :: proc(t: ^testing.T) {
	root := find_src_root()
	if root == "" {
		testing.fail_now(t, "could not locate the src tree from the test working directory")
	}

	pure := pure_suite_names()
	defer delete(pure)
	for name in pure {
		dir := filepath.join({root, name}, context.temp_allocator)
		lines, ok := pure_import_lines(dir)
		if !ok {
			testing.expectf(t, false, "could not read the pure package %s", name)
			continue
		}
		defer free_import_lines(lines)
		for line in lines {
			colon := strings.index(line, ": ")
			import_path := line[colon + 2:]
			forbidden := false
			for prefix in PURE_FORBIDDEN_PREFIXES {
				if strings.has_prefix(import_path, prefix) {
					forbidden = true
					break
				}
			}
			if forbidden {
				for exception in PURE_IMPORT_EXCEPTIONS {
					if exception.suite == name && exception.import_path == import_path {
						forbidden = false
						break
					}
				}
			}
			if forbidden {
				testing.expectf(
					t,
					false,
					"pure package %s: %s imports %s, which is not allowed in tier 0",
					name,
					line[:colon],
					import_path,
				)
				continue
			}
			if strings.has_prefix(import_path, "core:") || strings.has_prefix(import_path, "base:") {
				continue
			}
			target, has_target := pure_import_target(name, import_path)
			if !has_target {
				continue
			}
			found := false
			for candidate in pure {
				if candidate == target {
					found = true
					break
				}
			}
			testing.expectf(
				t,
				found,
				"pure package %s: %s imports %s, which has no pure suite",
				name,
				line[:colon],
				import_path,
			)
		}
	}
}
