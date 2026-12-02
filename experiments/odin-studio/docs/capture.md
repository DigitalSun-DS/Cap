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
size comes from the WGC item, not `GetWindowRect`. The item follows the DWM
extended frame bounds, so it is a few pixels smaller than the window rect: a
1794x753 window rect produced a 1784x748 item. The process is per-monitor DPI
aware v2, so window items and virtual-screen rectangles are in physical pixels.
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

The display can power down while the desktop keeps composing. Desktop
Duplication then returns black frames or fails with `E_ACCESSDENIED`, so the
capture path wakes the display before duplicating; that HRESULT means the display
is off or a secure desktop is active, not a recoverable frame gap.
`DXGI_ERROR_ACCESS_LOST` and `DXGI_ERROR_NOT_CURRENTLY_AVAILABLE` are
recoverable: the duplication is recreated, and the D3D11 device too if a second
attempt still fails. DRM-protected content is masked out of the duplicated
surface; the frame info reports `ProtectedContentMaskedOut`.

## Window: Windows Graphics Capture

`src/recorder/wgc.odin` hand-binds the WGC COM interfaces and uses a
free-threaded `Direct3D11CaptureFramePool`, polling `TryGetNextFrame` from the
capture worker. It does not need a DispatcherQueue or an event handler. A
non-free-threaded pool also works without a `DispatcherQueue`, but the recorder
uses only the free-threaded path.

- `IGraphicsCaptureItemInterop::CreateForWindow` creates the item.
- Cursor capture is enabled through `IGraphicsCaptureSession2`. The cursor is
  only drawn when it is over the captured window. The yellow capture border is
  disabled through `IGraphicsCaptureSession3` where Windows supports it;
  disabling it needs the `graphicsCaptureWithoutBorder` capability, and without
  that capability the call fails, often with `E_ACCESSDENIED`, so capture
  continues with the system border.
- Each frame's `IDirect3DSurface` is queried for `IDirect3DDxgiInterfaceAccess`
  and the underlying `ID3D11Texture2D`, copied to a staging texture and read
  back. WGC may pad the texture beyond the frame's `ContentSize`; only the
  `ContentSize` rows are copied, so the packed BGRA frame is exactly that size.
- WGC only delivers frames when the window content changes. The CFR loop
  repeats the last frame, so a static window still produces a constant-rate
  stream.
- A closed or minimized window ends the capture with a note; a window that stays
  minimized or off-screen may never produce frames. The video already recorded is
  kept.
- The output size is fixed at the initial item size. If the window is resized,
  WGC content and DXGI crops are scaled to fit that size with centred black bars,
  so the recording keeps its dimensions. Follow mode tracks moves automatically;
  region mode tracks the rectangle.

If WGC is unavailable, follow mode reports an error rather than silently
recording something else. Turning **Follow window** off uses the DXGI region
path, which only sees what is on screen.

## Area selection overlay

`src/area_select.odin` is a modal layered window over the entire virtual
screen. Its rect policy lives in `src/capture_geometry` (corner-handle hit,
label placement and clamping, drag normalization/clipping, the 8x8 cancel and
the origin translation); the app file keeps the window, DIB paint, label text
and message loop. It keeps the desktop live and applies per-pixel alpha: the area outside
the drag is dimmed, the selection is transparent, and the border/handles and
live size label are opaque. It uses the virtual-screen physical coordinates
returned by `GetSystemMetrics`, so the result maps directly to Desktop
Duplication and WGC pixels.

Mouse capture owns the drag; Escape, right-click, window close and a
click-without-drag cancel. A drag shorter than 8x8 pixels is a cancel. The drag
is normalized, so dragging up or left produces the same rectangle. The overlay
runs a nested Win32 message loop on the BUI UI thread and returns to BUI when the
window is destroyed.

The overlay draws a 2 px accent border, white corner handles and a fixed 15 px
size label into a premultiplied BGRA DIB. The label is small on high-DPI
displays; selection geometry is still physical pixels. Windows hit-tests a
layered window against its alpha channel, so the transparent selection passes
clicks through. The first press lands on the dimmed area because nothing is
selected yet, and mouse capture keeps the rest of the drag; there is no second
selection inside an existing one.

Escape needs focus. The overlay raises and focuses itself after showing, but
Windows can refuse a foreground steal when it is opened from a background
context; right-click and click-without-drag cancel do not depend on focus. The
window is destroyed before the rectangle is printed, but DWM composes
asynchronously, so a recorder that grabs a frame immediately can catch one dimmed
frame. Let the overlay disappear before the first capture. The 2 px border is
drawn inside the reported rectangle, so the full area is available once it is
gone.

## Cursor track

The cursor is still burned into the frame, but a recording also keeps a
timestamped cursor track for the zoom milestone. `src/recorder/cursor_track.odin`
samples once per delivered capture frame: `GetCursorInfo` gives the screen point and
the frame's real rectangle maps it to normalized 0..1 coordinates (DXGI crop plus
output origin, or the WGC window bounds). A point outside the captured rectangle
by more than 2% is skipped. Button presses come from `GetAsyncKeyState`'s
press-since-last-call bit, so a press between two frames is not lost.

`src/cursor` owns the policy and the file shape. A stationary cursor keeps one
sample per 0.1 s; a move keeps one once it reaches 0.0005 of the frame. Presses
within 10 ms collapse, the first sample never reports a click, and the track is
capped at 200,000 samples (the oldest quarter is dropped when it fills). Names
and JSON conversion live there so the recorder and the model cannot drift.

The sidecar is `<recording stem>.cursor.json` next to the MP4:

```json
{
  "version": 1,
  "cursorSamples": [[0.5, 0.25, 0.5], [0.533, 0.251, 0.5]],
  "cursorClicks": [[0.7, 0]]
}
```

Times are source seconds (millisecond precision) and positions are frame
fractions; button 0/1/2 is left/right/middle. The stop sequence writes it after
the final MP4 is in place, and a sidecar failure only adds a recording note. The
project embeds the same arrays per source as optional `cursorSamples` and
`cursorClicks` fields. Because both are source-time, trim, split and retime do
not rewrite them: a clip's source window selects the samples that belong to it.
A source without the fields simply has no cursor data.

Both hooks are the standard Windows polling APIs: a non-elevated recorder does
not observe input in an elevated window, and injected input is not
distinguished from a real click.

## Encoder and pacing

`src/recorder/encoder.odin` pipes raw BGRA frames to FFmpeg. Capture requires a
hardware encoder: it probes `h264_nvenc`, then `h264_qsv`, then `h264_amf`, and
fails with a clear error when none is available. `h264_mf` and `libx264` are not
accepted for capture (MF can resolve to a software MFT; x264 is export/
diagnostic only). The hardware encoder is chosen once per process and reported in
the UI.
Quality is a maximum output height; FFmpeg scales only when the source is
larger. Keyframes are emitted every second so paused seeks and final scrub
commits decode at most one second of video. The output carries a 1:1 sample
aspect ratio (`setsar=1`) and uses `+faststart`; Media Foundation reads these
files without a remux step.

The capture loop is constant-rate. Due frames are copied into a bounded queue
(`src/recorder/queue/frame_queue.odin`): four ready slots plus two buffers owned
by the encoder worker, allocated once per session. Capture never waits on the
encoder; when the pool is exhausted the oldest ready frame is evicted and
counted as a drop. A separate encoder worker claims output ticks from the
elapsed session time, writes the next queued frame, and repeats the last
encoded frame for late ticks. The decisions live in `src/recorder/loop`:
`capture_step` and `encoder_step` own the tick claim, eviction and repeat over a
frame-source and frame-sink port, while the two workers only poll, sleep and
call the steps. Seven tier-0 tests and the tier-1 `record-engine` row drive the
same steps with synthetic frames. An encoder stall therefore freezes the last
presented frame and evicts queued frames, but keeps the CFR frame count and
duration. `CAP_RECORD_ENCODER_STALL_MS` injects one stall before the first
write for the headless record test; it is off by default. `--record-test` prints
captured/encoded frames, queue drops and the microphone/system start offsets.

Measured at 1080p, 30 fps, NVENC: a 10 s baseline captured 299 and encoded 300
frames with zero drops; a 30 s run with one 1000 ms stall captured 889 and
encoded 900 frames with 30 drops. Both files measured exactly 300/300 and
900/900 frames at 10.000/30.000 s.

Audio is captured with miniaudio, written as a WAV next to the recording and
muxed into AAC on stop. The microphone is 48 kHz mono; optional **System audio**
records the selected output endpoint through WASAPI loopback at 48 kHz stereo and
runs a silent playback keepalive so packets flow during silence. Each callback
stores the first sample's QPC offset from the session device-start tick. At stop,
the later-starting stream gets leading silence (or the earlier one is trimmed)
before mixing, so microphone and loopback stay aligned relative to the CFR video
clock; callback quantization is one WASAPI period (~10 ms). Both devices start
before the first video frame. The buffers are averaged into stereo (matching
Cap's `amix` normalization), trimmed to the encoded video frame count, and muxed
as stereo AAC. `-shortest` is deliberately not used, so an audio buffer that
reaches its limit does not truncate the video. Each buffer is currently capped
at ten minutes in memory; system audio records one selected endpoint, with no
per-app capture. The microphone uses the selected capture device, or the system
default when enumeration flags none. No capture devices or zero captured samples
means the device is unavailable, muted or access is denied.

## Headless checks

The full command catalogue is in [`../README.md`](../README.md). `--record-test`
prints captured/encoded frames, queue drops and the microphone/system start
offsets; `CAP_RECORD_ENCODER_STALL_MS` injects one stall before the first write.
Capture and audio behaviour is covered by the `record`, `mic`, `list-sources` and
`list-audio-devices` registry cases; the standalone hardware probes were
retired.

## Current limits

The canonical lists are [`../README.md`](../README.md) for user-facing limits and
[`../plan.md`](../plan.md) for engineering limits.
