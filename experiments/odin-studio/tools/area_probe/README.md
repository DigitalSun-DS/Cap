# Area selection overlay probe

Standalone Win32-only Odin probe for a screen-recorder style area selector:
a borderless, topmost, per-pixel-alpha overlay covering the whole virtual
screen. The desktop stays live; everything outside the drag rectangle is
dimmed, the selection itself is a transparent hole with a 2 px accent border,
corner handles and a live `W x H` label.

Nothing is captured. The selected rectangle is reported on stdout in
virtual-screen physical pixels.

## Files

- `main.odin` — the probe (package `main`, no BUI or other project code).
- `test.ps1` — builds the probe, drives it with `PostMessageW`, captures the
  verification screenshot with `System.Drawing`, and checks stdout/exit codes.

## Build

From `experiments/odin-studio`:

```powershell
odin build tools/area_probe -out:.build/area-probe.exe -extra-linker-flags:"gdi32.lib user32.lib"
```

Tested with `odin.exe version dev-2025-12-nightly:6ef91e2` on Windows 11 x64.
`user32.lib`/`gdi32.lib` are also declared with `foreign import` in the source;
the extra linker flags are harmless duplicates.

## Run

```powershell
.\.build\area-probe.exe
```

Controls:

- left-drag in any direction to select; release wins;
- `Esc`, right-click, `WM_CLOSE`, or a click/short drag (< 8x8) cancels.

Output contract (stdout, exactly one line):

- selection: `AREA <x> <y> <w> <h>` and exit code `0`;
- cancel: `CANCELLED` and exit code `1`;
- setup failure (window/DIB/DC creation): diagnostics on stderr and exit code `2`.

`x`/`y` are the top-left corner in virtual-screen physical pixels; `w`/`h` are
the size. The drag is normalized, so dragging up/left works. Diagnostics
(`virtual screen: ...`, `UpdateLayeredWindow failed`) go to stderr only.

## Test

From `experiments/odin-studio`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\area_probe\test.ps1
```

Add `-SkipBuild` to reuse the existing binary. The script:

1. captures a baseline screenshot of the virtual screen;
2. launches the probe, checks the window covers the virtual screen and has
   `WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED`;
3. posts `WM_LBUTTONDOWN` at (100,100) and `WM_MOUSEMOVE` to (900,600);
4. captures `.build/area-probe.png` while the overlay is still up;
5. checks the accent border at (500,100), a white corner handle at (100,100),
   unchanged luminance inside the selection, and ~50 % luminance outside;
6. posts `WM_LBUTTONUP` and checks stdout/exit code;
7. repeats for a reverse drag, `Esc`, right-click, click-without-drag and a 5x5
   undersized drag;
8. kills any leftover `area-probe` process.

Artifacts:

- `experiments/odin-studio/.build/area-probe.exe`
- `experiments/odin-studio/.build/area-probe.png` (overlay screenshot)
- `experiments/odin-studio/.build/area-probe-baseline.png`
- `experiments/odin-studio/.build/area-probe-test.log`

## Observed output

Run on 2026-11-26, single `1920x1080` display at 100 % scaling (virtual screen
`0,0 1920x1080`):

```
area_probe verification 2026-11-26T12:21:41
building C:\development\projects\cap\experiments\odin-studio\.build\area-probe.exe
PASS: odin build
PASS: probe binary exists
virtual screen: 0,0 1920x1080
baseline luma: inside=35.35 outside=58.74 full=19.44
--- drag selection run ---
PASS: window covers the virtual screen
PASS: WS_EX_TOPMOST is set
PASS: WS_EX_LAYERED is set
PASS: WS_EX_TOOLWINDOW is set
PASS: screenshot has virtual screen size
PASS: 2px accent border is visible at (500,100), got (74,158,255)
PASS: corner handle is visible at (100,100), got (255,255,255)
overlay luma: inside=35.35 outside=28.27 full=11.92
PASS: selection interior shows the live desktop unmodified (actual=1.00)
PASS: outside selection is dimmed to about half, ratio=0.48
PASS: screenshot is not black
stdout: 'AREA 100 100 800 500'
exit code: 0
stderr: virtual screen: 0,0 1920x1080
PASS: drag reports AREA 100 100 800 500
PASS: drag exits with code 0
--- reverse drag run ---
stdout: 'AREA 100 100 800 500'
PASS: reverse drag normalizes to AREA 100 100 800 500
PASS: reverse drag exits with code 0
--- escape cancel run ---
stdout: 'CANCELLED'
PASS: Escape prints CANCELLED
PASS: Escape exits with code 1
--- right click cancel run ---
stdout: 'CANCELLED'
PASS: right click prints CANCELLED
PASS: right click exits with code 1
--- click without drag cancel run ---
stdout: 'CANCELLED'
PASS: click without drag prints CANCELLED
PASS: click without drag exits with code 1
--- undersized drag cancel run ---
stdout: 'CANCELLED'
PASS: 5x5 drag prints CANCELLED
PASS: 5x5 drag exits with code 1
screenshot: C:\development\projects\cap\experiments\odin-studio\.build\area-probe.png
baseline:   C:\development\projects\cap\experiments\odin-studio\.build\area-probe-baseline.png
ALL CHECKS PASSED
```

The screenshot shows the live desktop dimmed to ~50 % outside the drag
rectangle, the selected terminal text at full brightness inside, the 2 px
`#4A9EFF` border, white corner handles, and the `800 x 500` label above the
selection. The pixel checks are deterministic: the border reads exactly
`(74,158,255)` and the handle exactly `(255,255,255)`.

## Implementation notes

- `SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2)` runs before any window
  or metric query.
- The window is created at
  `GetSystemMetrics(SM_XVIRTUALSCREEN/SM_YVIRTUALSCREEN/SM_CXVIRTUALSCREEN/SM_CYVIRTUALSCREEN)`
  with `WS_POPUP` and `WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED`.
- Rendering is a 32-bit top-down `BI_RGB` DIB section selected into a memory DC
  and pushed with `UpdateLayeredWindow(..., ULW_ALPHA)`. Pixels are
  premultiplied BGRA: `0x80000000` (black, 50 % alpha) outside, `0` (fully
  transparent) inside, `0xFF4A9EFF` (accent) on the 2 px border, white corner
  handles. The label background is `0xEB000000`.
- Mouse moves repaint only the union of the old and new selection plus label
  and handle margins, then call `UpdateLayeredWindow` again. The screen is
  never read.
- GDI text (Segoe UI, 15 px, antialiased) is drawn into the DIB for the label,
  then the label pixels are converted to premultiplied alpha from their
  luminance. This is why the text has clean edges despite GDI ignoring the
  alpha channel.
- The drag is stored in client pixels relative to the overlay, which starts at
  the virtual-screen origin; the virtual origin is added when printing the
  result.
- Result paths destroy the window (synchronously) before printing, so the
  overlay is gone by the time the caller reads stdout.

## Caveats

- **Verified on one display only.** The test machine is a single
  `1920x1080` monitor at 100 % scaling. The virtual-screen origin math covers
  negative-origin layouts, but multiple monitors and mixed-DPI scaling have
  not been exercised. Validate on the target hardware.
- **Fixed-size label.** The `W x H` label uses a fixed 15 px font and is not
  rescaled per monitor, so it looks small on high-DPI displays. Selection
  geometry is still physical pixels.
- **Esc needs focus.** The overlay calls `SetForegroundWindow`/`SetFocus` after
  showing. Windows may refuse a foreground steal when the process is launched
  from a background context; in that case `Esc` may not arrive until the
  overlay is clicked. Right-click and click-without-drag cancellation do not
  depend on focus. In the real app, open the overlay from the foreground UI to
  get focus.
- **Layered hit testing.** Windows hit-tests layered windows against the alpha
  channel, so the fully transparent interior can pass mouse input through.
  The first press always lands on the 50 % dimmed area (nothing is selected
  yet), and `SetCapture` keeps the rest of the drag. The probe is one-shot and
  does not support starting a new selection inside an existing selection.
- **Live desktop, not a screenshot.** The interior is a real hole; the probe
  never reads the screen. On a secure desktop (UAC), a lock screen, or over
  exclusive fullscreen content the overlay may not be visible or interactive.
  HDR and color-managed displays were not tested.
- **Capture race.** The overlay destroys its window before printing, but DWM
  composes asynchronously. A recorder that starts capturing on the same
  `AREA` line could catch one dimmed frame; allow the overlay to disappear
  (or flush DWM) before grabbing the first frame. The 2 px border is drawn
  inside the reported rectangle, so once the overlay is gone the full selected
  area is available with no uncovered 2 px edge.
- **Topmost is not exclusive.** Another topmost window can cover the overlay.
  The probe raises itself on creation but does not fight for Z-order.
- **Screenshot method.** `test.ps1` captures with GDI `BitBlt` and
  `CAPTUREBLT` because `Graphics.CopyFromScreen`'s enum validation rejects the
  combined flag. On systems without DWM composition the layered window may be
  missing from such a capture.
