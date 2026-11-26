# Capture sources

The recorder has three source kinds: display, window and area. All produce a
constant-size BGRA stream for the encoder; the source only decides where the
pixels come from.

## Source model

`recorder.Source` (`src/recorder/source.odin`) carries the kind plus the
selection:

- **Display** — a flat DXGI output index.
- **Window** — an HWND and `follow_window`. Follow mode captures the window's
  own surface with Windows Graphics Capture; the alternative captures the
  screen rectangle the window occupied, using DXGI Desktop Duplication.
- **Area** — a virtual-screen rectangle. It is clipped to the display with the
  largest intersection and converted to output-local coordinates.

Display and window enumeration use DXGI and Win32 respectively. Window capture
size comes from the WGC item, not `GetWindowRect`: the item includes the
invisible resize borders and can be a few pixels larger than the visible frame.
All output dimensions are made even for H.264.

## Display and area: DXGI Desktop Duplication

`src/recorder/capture.odin` selects the adapter/output, creates a D3D11 device
and an `IDXGIOutputDuplication`, then copies only the crop rectangle from the
staging texture. For an area this is a fixed crop; for a window region it is
recomputed from `DwmGetWindowAttribute(DWMWA_EXTENDED_FRAME_BOUNDS)` every
frame so the recording follows a moving window.

The mouse cursor is not part of a Desktop Duplication frame. `src/recorder/cursor.odin`
composites it with GDI's `DrawIconEx` into a small DIB that is seeded from and
copied back into the frame. This handles the cursor mask, alpha and hotspot
without a per-pixel implementation.

## Window: Windows Graphics Capture

`src/recorder/wgc.odin` hand-binds the WGC COM interfaces and uses a
free-threaded `Direct3D11CaptureFramePool`, polling `TryGetNextFrame` from the
capture worker. It does not need a DispatcherQueue or an event handler.

- `IGraphicsCaptureItemInterop::CreateForWindow` creates the item.
- Cursor capture is enabled through `IGraphicsCaptureSession2`; the yellow
  capture border is disabled through `IGraphicsCaptureSession3` where Windows
  supports it.
- Each frame's `IDirect3DSurface` is queried for `IDirect3DDxgiInterfaceAccess`
  and the underlying `ID3D11Texture2D`, copied to a staging texture and read
  back.
- WGC only delivers frames when the window content changes. The CFR loop
  repeats the last frame, so a static window still produces a constant-rate
  stream.
- A closed or minimized window ends the capture with a note; the video already
  recorded is kept.
- The output size is fixed at the initial item size. If the window is resized,
  WGC content and DXGI crops are scaled to fit that size with centred black bars,
  so the recording keeps its dimensions. Follow mode tracks moves automatically;
  region mode tracks the rectangle.

If WGC is unavailable, follow mode reports an error rather than silently
recording something else. Turning **Follow window** off uses the DXGI region
path, which only sees what is on screen.

## Area selection overlay

`src/area_select.odin` is a modal layered window over the entire virtual
screen. It keeps the desktop live and applies per-pixel alpha: the area outside
the drag is dimmed, the selection is transparent, and the border/handles and
live size label are opaque. It uses the virtual-screen physical coordinates
returned by `GetSystemMetrics`, so the result maps directly to Desktop
Duplication and WGC pixels.

Mouse capture owns the drag; Escape, right-click, window close and a
click-without-drag cancel. The overlay runs a nested Win32 message loop on the
BUI UI thread and returns to BUI when the window is destroyed.

## Encoder and pacing

`src/recorder/encoder.odin` pipes raw BGRA frames to FFmpeg. It probes and
prefers `h264_nvenc`, then `h264_qsv`, `h264_amf`, `h264_mf`, and finally
`libx264`. Hardware encoders are chosen once per process and reported in the UI.
Quality is a maximum output height; FFmpeg scales only when the source is
larger. Keyframes are emitted every second so paused seeks and final scrub
commits decode at most one second of video. The output carries a 1:1 sample
aspect ratio (`setsar=1`) and uses `+faststart`; Media Foundation reads these
files without a remux step.

The capture loop is constant-rate. If a write stalls, it duplicates the last
frame up to three times to keep the video clock close to wall-clock time; a
long stall still drops frames. A bounded producer/consumer queue is the next
step if sustained encoder backpressure appears.

Audio is captured with miniaudio, written as a WAV next to the recording and
muxed into AAC on stop. The microphone is 48 kHz mono; optional **System audio**
records the default output endpoint through WASAPI loopback at 48 kHz stereo and
runs a silent playback keepalive so packets flow during silence. Both devices
start before the first video frame. At stop the buffers are averaged into stereo
(matching Cap's `amix` normalization), trimmed to the video frame count, and
muxed as stereo AAC. `-shortest` is deliberately not used, so an audio buffer
that reaches its limit does not truncate the video. Each buffer is currently
capped at ten minutes in memory, and loopback uses the default output only.

## Headless checks

```powershell
.\.build\cap-studio.exe --list-sources
.\.build\cap-studio.exe --record-test --record-seconds 2
.\.build\cap-studio.exe --record-test --record-window "Notepad" --record-seconds 2
.\.build\cap-studio.exe --record-test --record-window-region "Notepad" --record-seconds 2
.\.build\cap-studio.exe --record-test --record-area 100 100 800 600 --record-seconds 2
.\.build\cap-studio.exe --record-test --record-fps 120 --no-mic --record-seconds 2
.\.build\cap-studio.exe --record-test --record-seconds 3 --system-audio
.\.build\cap-studio.exe --system-audio-test
.\.build\cap-studio.exe --area-test
```

The `tools/wgc_probe` and `tools/area_probe` programs are the isolated spikes
used to verify the two Win32 pieces before they were integrated.

## Current limits

- One monitor at a time; an area that spans monitors is clipped to the display
  with the largest overlap.
- WGC window capture needs Windows 10 1903 or newer and an allowed screen
  capture policy.
- Window resizes are scaled to the initial output size as part of capture, with
  DXGI cursors composited before the scale.
- Cursor capture in window mode is WGC's; display/area use the GDI composite.
  Cursor effects and click metadata are not recorded.
- System audio records the default output endpoint only; there is no per-app or
  device picker, no timestamp-based A/V offset, and camera capture is absent.
