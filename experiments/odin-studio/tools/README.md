# Tools

`headless/` is the tier 0-1 entry point. It is a second `main` package over
`src/harness` and `src/headless` that links no BUI, no win32 and no `src/lib`, so
it builds and runs on a clean checkout with only Odin and FFmpeg.

`test-all/main_test.odin` imports every pure package and lists its `SUITE_PATH`
so `odin test tools/test-all -all-packages` runs every `@(test)` suite in one
build; a missing import or registry row fails the suite. `scripts/check.ps1`
uses it for the default tier 0 pass; use `-Only <package>` when you need one
suite in isolation.

Build it from `experiments/odin-studio`:

```powershell
powershell -NoProfile -File build.ps1 -Headless -Release
```

Run one case or list the inventory:

```powershell
.\.build\cap-studio-headless.exe --list-tests
.\.build\cap-studio-headless.exe --test export --open .build\fixtures\tiny-320x180-30.mp4
```

The standalone hardware probes were retired. Their WGC, desktop duplication,
cursor and audio checks now live in the registry cases in
`src/harness/harness.odin` and are scheduled by `scripts/check.ps1`; the area
overlay is exercised by the app's `--area-test` and `--record-area`.
