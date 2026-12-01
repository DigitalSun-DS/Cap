package jsonfile

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:strings"
import "core:testing"

Payload :: struct {
	name: string `json:"name"`,
}

test_base :: proc() -> string {
	base := os.get_env("CAP_TEST_DIR")
	if base == "" {
		base = os.get_env("TEMP")
	}
	if base == "" {
		base = strings.clone(".")
	}
	return base
}

test_root :: proc(t: ^testing.T, name: string) -> string {
	base := test_base()
	defer delete(base)
	root := fmt.aprintf("%s/jsonfile-%s", base, name)
	_ = os2.remove_all(root)
	if err := os2.make_directory_all(root); err != nil {
		testing.expectf(t, false, "could not create %s: %v", root, err)
	}
	return root
}

dispose_root :: proc(root: string) {
	_ = os2.remove_all(root)
	delete(root)
}

@(test)
test_write_atomic_replaces_an_existing_file :: proc(t: ^testing.T) {
	root := test_root(t, "replace")
	defer dispose_root(root)

	path := fmt.aprintf("%s/value.json", root)
	defer delete(path)
	if err := os2.write_entire_file_from_string(path, "stale"); err != nil {
		testing.expectf(t, false, "could not seed %s: %v", path, err)
		return
	}

	ok, err := write_atomic(path, Payload{name = "fresh"})
	if !testing.expectf(t, ok, "write_atomic failed: %s", err) {
		return
	}

	data, read_ok := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, read_ok, "the written file is readable")
	text := string(data)
	testing.expect(t, strings.contains(text, `"fresh"`), "the new value is written")
	testing.expect(t, !strings.contains(text, "stale"), "the old content is replaced")
	testing.expect(t, !os.exists(fmt.tprintf("%s.tmp", path)), "no temp file is left")
}

@(test)
test_write_atomic_removes_the_temp_when_the_rename_fails :: proc(t: ^testing.T) {
	root := test_root(t, "rename-failure")
	defer dispose_root(root)

	target := fmt.aprintf("%s/target", root)
	defer delete(target)
	if err := os2.make_directory_all(target); err != nil {
		testing.expectf(t, false, "could not create %s: %v", target, err)
		return
	}

	ok, err := write_atomic(target, Payload{name = "fresh"})
	testing.expect(t, !ok, "replacing a directory fails")
	testing.expect(t, err != "", "the failure is reported")
	testing.expect(t, !os.exists(fmt.tprintf("%s.tmp", target)), "the temp file is removed")
	testing.expect(t, os.is_dir(target), "the target directory is untouched")
}
