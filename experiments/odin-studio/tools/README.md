# Probes

Small standalone programs used to validate pieces of the recorder without the
app. Build each from `experiments/odin-studio` with:

```powershell
C:\development\tools\odin\odin.exe build tools/<name> -out:tools/<name>/<name>.exe -debug
```

- `capture_probe` — DXGI Desktop Duplication: captures 90 frames of the primary
  output, writes `out/frame0.bmp`, `out/frames.bgra` and `out/meta.txt`.
  It creates a small moving topmost window so a static desktop still produces
  frames, and wakes the display before duplicating.
- `mic_probe` — miniaudio capture: 3 s at 48 kHz mono s16 to `out/mic_probe.wav`.
  Prints device names, peak and RMS.
