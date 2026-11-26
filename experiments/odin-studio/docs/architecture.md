# Architecture and scope

The spike replaces the Rust + GPUI desktop shell with an Odin + BUI shell. The
long-term goal is a full Odin implementation of the local Studio: capture,
editing and local export. No server, account or cloud path exists in this app.

## Verified building blocks

| Need | Odin today | Plan |
|---|---|---|
| UI | BUI C kit, hand-bound | `src/bui` grows as widgets are needed |
| Display capture | `vendor:directx/dxgi` ships `IDXGIOutputDuplication`; `d3d11` has `CreateDevice` | Desktop Duplication, GPU texture readback |
| Mic | `vendor:miniaudio` has capture devices | WASAPI through miniaudio |
| COM | `core:sys/windows` has `CoInitializeEx`, `CoCreateInstance`, `IUnknown` | shared COM helper for MF/WGC |
| GPU compositing | `vendor:directx/d3d11` | camera bubble and editor preview |
| Encode / mux | no Odin bindings | start with bundled `ffmpeg.exe` rawvideo pipe, then libav bindings |
| Camera | no Media Foundation bindings | hand-bind `IMFSourceReader` (phase 3) |
| Window capture | no WinRT/WGC bindings | Display Duplication crop + `PrintWindow` fallback first |

## Phases

1. **Shell (done)** — BUI window, demo capture/settings controls, theme switch,
   headless smoke and screenshot modes.
2. **Capture to MP4 (done)** — Desktop Duplication at the selected frame rate,
   BGRA piped to FFmpeg `libx264`, mic mix through a WAV mux pass, CFR pacing.
   Quality-based scaling and output presets are next.
3. **Camera** — Media Foundation source reader; composite the camera bubble in
   D3D11.
4. **Projects and editor** — timeline model, BUI custom canvas, preview through a
   D3D11 compositor; open/save local projects. First slice done: one-clip
   timeline with preview, CFR seek/zoom and playback. Trimming, multi-clip
   projects and save/open are next.
5. **Export and shell polish** — offline renderer, export presets, settings,
   permissions, tray, hotkeys.

## Project format

Cap's existing `project-config.json` is the reference. Reusing it keeps old
Studio recordings openable during the transition; a cleaner format can replace
it once the editor model is stable.

## Risks

- BUI is pre-1.0 and its C API may change between releases. The binding is a
  thin subset and the submodule is pinned; upgrades need a `BK_version()` check
  and a scan of BUI's `CHANGELOG.md` "C API changes".
- The static kit links Blender-derived C++ objects. The build uses the MSVC
  static CRT (`/MT`) and Odin adds `libcpmt.lib`; keep those in sync.
- Media Foundation and Windows Graphics Capture bindings are hand-written. They
  are the largest unknown after the UI, not the UI itself.
- GPL/AGPL applies to the whole linked app.
