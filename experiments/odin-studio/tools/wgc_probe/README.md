# wgc_probe

Standalone Odin probe for **Windows Graphics Capture (WGC)** of a single top-level
window. No C++, no extra runtime library: WinRT is called through its raw COM
vtables from `Windows.Graphics.Capture.h`, and the only imports are
`WindowsApp.lib` plus `d3d11.lib`/`dxgi.lib` (already pulled in by the DirectX
vendor bindings).

It proves the following end to end:

- find a visible top-level window whose title contains `Notepad` (launch
  `notepad.exe` if none exists)
- create a `GraphicsCaptureItem` via `IGraphicsCaptureItemInterop::CreateForWindow`
- create a **free-threaded** `Direct3D11CaptureFramePool` at the item size with
  `B8G8R8A8UIntNormalized` and 2 buffers
- start a capture session, enable cursor capture, try to disable the capture border
- poll `TryGetNextFrame` for ~2 seconds, copy every frame texture into a staging
  texture, map it and pack the `ContentSize` rows (BGRA, `RowPitch` handled)
- write the first non-black frame as an uncompressed 24-bit BMP and report
  non-black pixel statistics
- release everything in reverse order and `RoUninitialize`

## Build

From `experiments/odin-studio`:

```powershell
odin build tools/wgc_probe -out:.build/wgc-probe.exe -extra-linker-flags:"WindowsApp.lib"
```

## Run

From `experiments/odin-studio` (the probe writes `.build/wgc-probe.bmp` relative
to the working directory):

```powershell
.\.build\wgc-probe.exe
```

To force the non-free-threaded fallback (exercises
`IDirect3D11CaptureFramePoolStatics::Create` instead of `CreateFreeThreaded` and
reports its HRESULT):

```powershell
.\.build\wgc-probe.exe fallback
```

## Observed output

Windows 11, SDK 10.0.26100.0, Odin dev-2025-12-nightly. Notepad was not running,
so the probe launched it. The frame pool path was the preferred free-threaded
one and every optional interface was available:

```
wgc_probe: Windows Graphics Capture top-level window probe
dpi awareness (per-monitor v2): true
RoInitialize(MULTITHREADED): 0x00000000 (S_OK)
notepad windows found before launch: 0
no Notepad window, launching notepad.exe
launched notepad.exe pid=39804
target window: hwnd=0x1C0458 title="Notepad" class="Notepad" rect=1794x753 minimized=false
d3d11 device: driver=HARDWARE feature_level=_11_0 hr=0x00000000
winrt IDirect3DDevice: ok
item: size=1784x748 display_name="Notepad"
frame pool: CreateFreeThreaded ok (2 buffers, B8G8R8A8UIntNormalized)
session: cursor capture enabled (IGraphicsCaptureSession2)
session: border disabled (IGraphicsCaptureSession3)
StartCapture: ok, polling for frames
stimulus: repainting child hwnd=0xF0750 to exercise sustained frame delivery
frame 1: texture=1784x748 content=1784x748 nonblack=100.00% avg_rgb=38.1/38.1/38.1 max=244 copy_ms=3.015
wrote first non-black frame to .build/wgc-probe.bmp
frame 2: texture=1784x748 content=1784x748 nonblack=100.00% avg_rgb=51.3/51.3/51.3 max=255 copy_ms=1.416
frame 3: texture=1784x748 content=1784x748 nonblack=100.00% avg_rgb=52.7/52.7/52.7 max=255 copy_ms=1.712

---- summary ----
item_size: 1784x748
texture_size: 1784x748
content_size: 1784x748
frames_received: 42
polls: 120 (no_frame=78)
stimulus_repaints: 31
copy_errors: 0
elapsed_ms: 2003.481
first_frame_ms: 8.051
avg_fps: 20.964
free_threaded_pool: true
copy_ms_total: 32.372
bmp: .build/wgc-probe.bmp (1784x748, 24-bit, from frame 1)
bmp_nonblack: 1334384/1334432 = 100.00% (threshold >8), avg_rgb=38.1/38.1/38.1 max_channel=244
first_frame_nonblack: 100.00%
failures: none
-----------------
closing launched notepad.exe
closed probe-launched notepad pid=39804
done
```

`.build/wgc-probe.bmp` is a real capture of the Notepad window (dark theme
window chrome and client area, 1784x748). In runs where the pointer was over the
captured window, the mouse cursor was also visible in the BMP (right edge,
middle height), confirming `put_IsCursorCaptureEnabled(true)` took effect. The
48 sub-threshold pixels in the 1,334,432-pixel frame are the window's rounded
corners/edge antialiasing.

Fallback path (run with `fallback`):

```
frame pool: skipping CreateFreeThreaded (fallback requested)
frame pool: fallback Create ok (no DispatcherQueue; hr=0x00000000)
...
frames_received: 44
free_threaded_pool: false
failures: none
```

A static window delivers noticeably fewer frames (one run without any stimulus
received 19 frames in 2 s). WGC only produces frames when the window's
composition updates, so the probe repaints the text child (`RDW_INVALIDATE |
RDW_UPDATENOW`) every 50 ms when it launched Notepad itself. That is a redraw
only; no document text is inserted or modified. An existing user Notepad is
never stimulated.

## Caveats

- **Minimized windows**: restored with `ShowWindow(SW_RESTORE)` before capture.
  A window that stays minimized/off-screen may never produce frames.
- **Occlusion**: WGC captures the window surface rather than the screen, so
  another window covering it should not blank the frame (unlike desktop
  duplication). This was not explicitly exercised by the probe.
- **Border**: `IGraphicsCaptureSession3::put_IsBorderRequired(false)` is attempted
  and its HRESULT is reported. On builds where the app lacks the
  `graphicsCaptureWithoutBorder` capability this fails (often `E_ACCESSDENIED`);
  capture continues with the system border. On this machine it succeeded.
- **Cursor**: enabled through `IGraphicsCaptureSession2` (the cursor is only
  drawn when it is over the captured window). If the interface is unavailable the
  HRESULT is reported and capture continues without it.
- **Resize**: the frame pool is created once at the item size and is not
  recreated. Staging texture and packed buffer do adapt to a changed
  `ContentSize`/texture size, but a live resize should be handled by calling
  `Recreate` on the pool (and recreating the session) in a real recorder.
- **ContentSize vs texture size**: WGC may pad the texture. The probe reports
  both and copies only `ContentSize` rows; the packed BGRA buffer is exactly
  `ContentSize`.
- **Notepad on Windows 11** is single-instance and can restore previously open
  tabs when launched. The probe never edits a document; it only repaints the
  text child, closes the window it launched (`WM_CLOSE`), and falls back to
  `TerminateProcess` if the window does not close within 3 s. An existing visible
  Notepad window is captured as-is: it is never repainted or closed by the probe.
- **DPI**: the process is per-monitor DPI aware v2, so the item size is in
  physical pixels. The item is usually a few pixels smaller than
  `GetWindowRect` (DWM extended frame bounds) — e.g. 1794x753 window rect gave a
  1784x748 capture item.
- **Requirements**: `CreateFreeThreaded` needs Windows 10 2004+; the fallback
  path was also verified working on this machine without a `DispatcherQueue`.
  `RoInitialize(RO_INIT_MULTITHREADED)` is called on the probe thread and
  `S_FALSE` is treated as success.
- All HRESULT failures are printed as `0x%08X` (both inline and in the final
  `failures:` list). The probe exits non-zero if it cannot find a window, create
  the D3D11 device/WinRT device, create the capture item or pool, or start the
  session.
