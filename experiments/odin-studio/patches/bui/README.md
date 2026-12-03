# BUI patches

`vendor/bui` stays a clean submodule. `build.ps1` creates a throwaway git
worktree of the pinned commit under `.build/bui-src/<key>`, applies every
`*.patch` here in name order, and builds BUI from that tree. The lib cache key
is the BUI commit plus a hash of these patches, so a patch change forces a
rebuild and `-OdinOnly` refuses stale libs.

`0001-host-device-external-texture.patch` adds:

- `BUI_gpu_set_device(device, context)`: draw on the host's Direct3D 11 device
  and immediate context instead of creating one. The host keeps its reference.
- `BUI_raster_gpu_device(raster)`: the device a host texture must be created on.
- `BUI_PIXMAP_TEXTURE`: a `BuiPixmap` whose `px` is a host
  `ID3D11Texture2D` on that device. It is sampled in place, so a decoder can
  update the texture per frame with no upload and no CPU readback. The host
  keeps the texture alive while it is drawn; the backend holds its own
  reference while the texture is registered.

Scope: Direct3D 11 on Windows. The GL backend keeps the API linkable but has no
host-texture path (`BUI_gpu_set_device` is a no-op and `BUI_PIXMAP_TEXTURE`
draws nothing); a GL host would need the same wrap path in `gpu_gl.c`. A future
Direct3D 12 implementation can fill the two new `BuiGpuOps` entries
(`tex_wrap`, `native_device`).

`0002-imbuf-stream.patch` adds `BK_imbuf_set_stream(ib, stream)`: a small image
keeps a GPU texture of its own instead of sharing BUI's RGBA image atlas, which
large preview/scrub images can reset. It also raises `BUI_GPU_BIG_MAX` from 32
to 128 so a screen of icon textures plus the player and scrub streams fit. The
app uses it for every Lucide icon (see `src/ui_icons.odin`), which keeps icons
stable across theme rebuilds and atlas churn.

The app uses it from `src/player.odin`: MF/DXVA decodes into an array slice,
`VideoProcessorBlt` converts that slice into a BGRA8 slot texture on the shared
device, and the player's BUI node samples the slot texture. The
`BUI_PIXMAP_ARGB` path stays for the FFmpeg fallback.
