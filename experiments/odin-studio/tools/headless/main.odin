package main

import "core:fmt"
import "core:os"

import "../../src/cli"
import "../../src/ffmpeg"
import "../../src/harness"
import "../../src/headless"
import "../../src/options"
import "../../src/suite"

validate_registry :: proc() -> bool {
	ok := true
	for spec in harness.test_specs() {
		if spec.scope != .Headless {
			continue
		}
		if config, _ := harness.config_for(spec.name); config.variant_of != "" {
			continue
		}
		found := false
		for entry in headless.runners() {
			if entry.name == spec.name {
				found = true
			}
		}
		if !found {
			fmt.eprintf("registry: %s is scope headless but has no headless runner\n", spec.name)
			ok = false
		}
	}
	for entry in headless.runners() {
		if _, known := harness.test_spec_by_name(entry.name); !known {
			fmt.eprintf("registry: headless runner %s has no registry row\n", entry.name)
			ok = false
		}
	}
	return ok
}

main :: proc() {
	defer harness.test_finish_process()

	opts := options.from_env()
	defer options.destroy(&opts)
	ffmpeg.configure(opts.ffmpeg, opts.ffprobe, opts.encoder)
	headless.configure({bits_per_pixel = opts.export_bpp})

	parsed := cli.parse(os.args)
	if !harness.set_gates(parsed.args.gates[:parsed.args.gate_count]) {
		os.exit(2)
	}
	switch parsed.command {
	case .List_Tests:
		if !validate_registry() {
			os.exit(2)
		}
		if parsed.json {
			if !harness.test_list_json(1, &parsed.args) {
				os.exit(2)
			}
		} else {
			harness.test_list(1, parsed.args.list_all)
			fmt.println()
			fmt.println("this binary runs tier 0-1 only; the app binary covers tier 2")
		}
	case .Run_Suite:
		if !suite.run({args = &parsed.args, scopes = .Headless, exe = os.args[0]}) {
			os.exit(1)
		}
	case .Run_Test:
		for entry in headless.runners() {
			if entry.name == parsed.args.name {
				_ = entry.run(&parsed.args)
				return
			}
		}
		spec, known := harness.test_spec_by_name(parsed.args.name)
		switch {
		case known && spec.scope == .App:
			fmt.eprintf("cap-studio-headless: %s needs the app binary (window, GPU, audio device or encoder)\n", parsed.args.name)
		case known && spec.scope == .Package:
			fmt.eprintf("cap-studio-headless: %s is a package suite; run: odin test %s\n", parsed.args.name, spec.package_path)
		case known:
			fmt.eprintf("cap-studio-headless: %s is not wired into this binary\n", parsed.args.name)
		case:
			fmt.eprintf("cap-studio-headless: %s is unknown; run --list-tests\n", parsed.args.name)
		}
		os.exit(2)
	case .Select_Area, .Set_Output, .Set_Mic, .Set_System:
		fmt.eprintln("cap-studio-headless: this command needs the app binary")
		os.exit(2)
	case .Ui:
		fmt.eprintln("cap-studio-headless: pass --test <name>, --run-suite or --list-tests")
		os.exit(2)
	}
}
