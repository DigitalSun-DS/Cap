package main

import "core:fmt"
import "core:os"

import "../../src/harness"
import "../../src/headless"

FLAGS :: [?]struct {
	flag: string,
	name: string,
} {
	{"--project-test", "project"},
	{"--cap-project-test", "cap-project"},
	{"--cap-write-test", "cap-write"},
	{"--export-test", "export"},
	{"--thumbs-test", "thumbs"},
}

TIER_ONE :: [?]string {"project", "cap-project", "cap-write", "export", "thumbs"}

main :: proc() {
	defer harness.test_finish_process()

	list_tests := false
	json_output := false
	test_name := ""
	for arg in os.args {
		if arg == "--list-tests" {
			list_tests = true
		}
		if arg == "--json" {
			json_output = true
		}
		for entry in FLAGS {
			if arg == entry.flag {
				test_name = entry.name
			}
		}
	}

	if list_tests {
		if json_output {
			harness.test_list_json(1)
		} else {
			harness.test_list(1)
			fmt.println()
			fmt.println("this binary runs tier 0-1 only; the app binary covers tier 2")
		}
		return
	}

	open_path := ""
	open_project_path := ""
	keep_project := false
	for index := 1; index < len(os.args); index += 1 {
		arg := os.args[index]
		if arg == "--open" && index + 1 < len(os.args) {
			open_path = os.args[index + 1]
			index += 1
		} else if arg == "--open-project" && index + 1 < len(os.args) {
			open_project_path = os.args[index + 1]
			index += 1
		} else if arg == "--test" && index + 1 < len(os.args) {
			test_name = os.args[index + 1]
			index += 1
		} else if arg == "--keep-project" {
			keep_project = true
		}
	}

	switch test_name {
	case "project":
		headless.run_project(open_path, keep_project)
	case "cap-project":
		headless.run_cap_project(open_path)
	case "cap-write":
		headless.run_cap_write(open_path)
	case "export":
		if open_project_path != "" {
			headless.run_export_project(open_project_path)
		} else {
			headless.run_export(open_path)
		}
	case "thumbs":
		headless.run_thumbs(open_path)
	case "":
		fmt.eprintln("cap-studio-headless: pass --test <name> or --list-tests")
		os.exit(2)
	case:
		known := false
		for name in TIER_ONE {
			if name == test_name {
				known = true
			}
		}
		if known {
			fmt.eprintf("cap-studio-headless: %s is not wired into this binary\n", test_name)
		} else {
			fmt.eprintf("cap-studio-headless: %s needs the app binary (window, GPU, audio device or encoder)\n", test_name)
		}
		os.exit(2)
	}
}
