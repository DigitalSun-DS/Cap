# Editor and timeline

The editor is a local, single-source-of-truth timeline in `src/model/timeline.odin`
with the UI, preview and playback in `src/editor*.odin`. Export consumes the
shared output→source projection in `src/scene/` (`scene.segments`).

The shell is an app bar with file and track actions (open project, save, save
Cap, export, add/remove track) and the output/theme controls, a full-height
capture sidebar, a preview pane with its transport row, and the editor card. The
card holds one grouped icon toolbar (undo/redo, split/delete, timeline zoom+speed,
zoom-region actions) above a custom-raster timeline: a ruler band with alignment
guides and the playhead handle, a zoom lane, then one row per track, all the
same height. Icons come from the Lucide set in `assets/icons` (embedded with
`#load`, decoded and tinted once per theme in `src/ui_icons.odin`); every icon
button has a tooltip, and layout constants live in `src/ui_style.odin`. Each
icon imbuf asks BUI for a texture of its own (`BK_imbuf_set_stream`, the
`patches/bui` delta) instead of sharing the image atlas with preview and scrub
frames, so an atlas reset cannot leave the UI showing another image's pixels.

## Model

A project has one or more **sources** (MP4 files) and an ordered list of
**tracks**. A track is a media (video) track or an audio track and owns an
ordered clip list, a name, mute/hidden/lock state and (for audio) a gain:

```odin
Timeline_Track :: struct {
	name:   string,
	kind:   Track_Kind, // .Media or .Audio
	clips:  [dynamic]Timeline_Clip,
	muted:  bool,
	hidden: bool,
	locked: bool,
	gain:   f32,
}
```

A clip references a source and stores a half-open source range plus a playback
speed:

```odin
Timeline_Clip :: struct {
	source:     int,
	source_in:  f64, // seconds in the source
	source_out: f64, // seconds in the source
	speed:      f64, // source seconds per output second
	name:       string,
}
```

Each track is gapless: clip output positions are derived from the order inside
that track, not stored. For clip `i` on a track:

```text
duration_i = (source_out_i - source_in_i) / speed_i
start_i    = sum(duration_0 .. duration_(i-1))
source(t)  = source_in_i + (t - start_i) * speed_i
```

Tracks all start at output zero; track order is composite order for media
tracks (first media track is the bottom layer) and mix order for audio tracks.
`timeline_duration` is the longest media track. A track that ends earlier than
the program simply has no layer/audio after its end, so a shorter upper track
reveals the track below it.

A playhead is global output time. `track_at` finds the clip containing that time
on one track and returns the source time; at exactly a clip boundary the next
clip wins. The playhead, scrub and transport use the program duration (the
longest media track), while lane-local selection uses the active lane's clips.
`scene.frame_at` returns every visible media track's layer
bottom-to-top (with its `track` index), `scene.layer_for_track` selects the
active editor track and `scene.top_layer` the topmost one.
`scene.audio_at` returns the embedded audio of the primary media track plus one
track per unmuted audio track, each with its gain.

The editor draws every track as a lane with a header and edits one **active**
media track (the first media track on open, or the lane you click). Clips can be
dragged between media tracks or reordered inside one, and header drags reorder
tracks; a clip's new position is its insertion slot because the track is
gapless. The playhead and transport use the program duration (the longest media
track); the active lane is used only for lane-local clip selection. Preview
decodes the active track as the program layer and composites the visible layers
above it, bottom to top, with `src/composite`: a bounded pool of two extra MF
readers, each decoded to the output time the program frame presents
(`scene.layer_output_time`). The program layer is the active lane's layer
whenever it has a clip; without one there is no program layer and the pool
covers the stack from the top. A stack taller than the pool keeps its top
layers, and a layer under an opaque one is never decoded, so the active lane
alone costs nothing extra. Playback needs an active-lane clip at the playhead.
Export renders
the primary media track; the multi-track export render plan is the
export-polish milestone. The project model and the scene projection already carry
every track.

Transitions and fullscreen text holds are not implemented, so output offsets are
a plain running sum.

## Editing

- **Seek / scrub**: click or drag in the ruler or an empty part of a lane.
  During a drag the preview
  holds the paused player frame, then shows exact decoded frames at the drawn
  preview size; release commits one exact `player_show` seek after the player
  presents the final position. The scrub resolves the layer for the active track
  at that time, and the overlay applies the same cursor-followed zoom crop as
  playback.
- **Clip move / reorder**: drag a clip body. A click without movement seeks to the
  clip; a drag moves the clip to the drop slot on the target lane. Drops snap to
  zero, the playhead and any other clip edge within 8 px. Only same-kind lanes
  accept a drop; a locked destination is ignored and a locked source rejects the
  drag. Moving within one track reorders it; moving to another track inserts at
  the drop slot. A real press/motion/release is covered by the `commands` row.
- **Track headers**: click a header to select the lane; a media label also makes
  it the edit lane. Drag the label to reorder tracks. The type icon and the
  right-hand icon buttons show hide (`eye`), mute (`volume`) and lock state and
  cycle an audio gain preset. **Remove
  track** removes the selected lane (not only the active edit lane). The
  active lane is highlighted; the playhead spans every lane. The header lock
  blocks trim, split, delete, speed, clip moves, removing the lane and
  reordering it; mute, hide and gain stay available.
- **Add / remove tracks**: the add-video, add-audio and remove-track icon buttons
  in the app bar. The last media lane cannot be removed, adding is capped
  at 8 media
  and 12 audio lanes, and undo/redo restores the track list and zoom regions, and
  clamps the active lane to a real media track.
- **Zoom lane**: the band above the tracks, the same height as a track row,
  shows output-time zoom regions. The add-zoom icon adds a 2 s region around the
  playhead (clamped to the timeline),
  the amount button cycles 1.5, 2, 3, 4 and 5× and shows the selected region's
  amount, the glide/instant button switches the
  spring entry for an instant cut, and the x button deletes the selected
  region. Dragging a region's left or right handle retimes that edge; dragging
  the body moves the whole span. The minimum span is 0.1 s and the span stays
  inside the timeline. Regions are sorted by start and capped at 256 by the
  model. The anchor is never picked by hand: `src/scene` derives it from the
  recorded cursor samples of the program layer. A glide keeps the region active
  for up to 0.75 s after its end while the spring decays; an instant region
  stops at its end. The scrub overlay resolves the same crop at the scrub time.
- **Trim**: drag within 10 px of a selected or unselected clip edge. The handle
  writes the source range of the active track's clip; there is no gap and later
  clips move because output offsets are derived. The minimum source span is
  0.1 s (Rust also has a zoom-dependent 20 px floor and transition clearance).
- **Split**: `S` or the Split button cuts the active track at the playhead. The
  boundary source time becomes the first clip's `source_out` and the second
  clip's `source_in`. Splits closer than the minimum span to either edge are
  rejected.
- **Delete**: `Delete`, Backspace or the Delete button removes the selected clip
  from the active lane and closes the gap (ripple delete). A lane's last clip can
  be deleted while the project still has another clip; deleting the project's
  last clip is rejected.
- **Undo / redo**: `Ctrl+Z` / `Ctrl+Shift+Z` / `Ctrl+Y` or the buttons.
  Snapshots contain the whole document - every source with its mic/system
  metadata and cursor track, every track with its clip list, name and mute/
  hidden/lock/gain state, and the zoom regions - capped at 64 entries, and live
  in `src/history` (`Stack`). An edit
  pushes its snapshot at pointer-down and clears redo only when the edit
  commits; a cancelled trim or a rejected split drops the snapshot and keeps
  redo. Playhead and selection are not restored; they are clamped to the new
  timeline. The headless `edit` runner uses the same stack.

- **Project shortcuts**: `Ctrl+S` saves, `Ctrl+E` opens the export dialog and
  `Ctrl+O` opens a recording. The same actions are on the buttons. BUI's global
  bindings only fire when no widget has focus, so the timeline also handles the
  shortcuts itself. Opening a recording/project and closing the window ask before
  discarding unsaved edits.
- **Speed**: the timeline controls set the selected clip's `speed` preset
  (0.25×, 0.5×, 1×, 1.5×, 2×, 4×, 8×). The source range is unchanged, so the
  clip's output duration becomes `(source_out - source_in) / speed`; preview
  advances its source clock at the same factor, preview audio applies it with
  `atempo`, and export uses the same timescale. At rates above the display
  cadence the player selects the nearest available frame and drops the rest.

## Preview and playback

The player fills the space between the header and the timeline card. Drag the
grip pill above the timeline to change the split: the timeline keeps an explicit
height (120 px floor) and the preview takes the rest, down to a 160 px video
floor. The timeline starts at 160 px. Track rows scale between 16 and 38 px, and
the zoom lane takes the same height as a track row; a long track list is clipped
by the timeline height rather than stretching the clip bars. The split survives
window resizes; the preview grows or shrinks with the window while the timeline
keeps its height.

Each source keeps a `BKVideo` handle for metadata (duration and size), but the
preview is drawn by one custom BUI node (`player.odin`), not by BUI's video
widget. The node supplies the MF/DXVA reader adapter and the frame draw;
`src/playback_engine` owns the worker, the open/seek/read pump and the frame
queues, and `src/composite` owns the pooled decoders for the layers above the
program layer. `scene.frame_at` returns the visible media layers bottom-to-top;
`editor_player_layer`, `editor_show_time` and `editor_scrub_to` consume that
plan instead of re-deriving the mapping.
`scene.segments` maps the primary media track to clip ranges for export, and a
parity test samples both projections at segment boundaries and midpoints.

Playback:

The per-frame plan (pause reason, prepare candidate, audio start, playhead step,
cut action and the resolved clip span) is `editor_state.tick_plan`, and
`editor_state.duration_decision` owns the adopt/wait/error branches for a
source's duration; `timeline_frame` only applies both and owns the player/audio
calls.

1. `editor_play_from` starts the player at the mapped source time and prepares
   the audio session.
2. The worker decodes sequentially into five preallocated slots (one presenting,
   four queued) at up to 1280x720. `player_state.Queue` owns the order, free list,
   presenting slot and drain accounting; the worker only reads and writes the
   slot buffers. Each slot also owns a BGRA8 texture on the decoder's D3D11
   device; the player draws the presenting slot's texture, so the frame never
   goes through ARGB on the playback path.
3. A QPC clock advances at clip speed and is corrected toward the audio device
   position; large jumps above 150 ms snap, while normal audio callback
   quantization is filtered. The UI selects the newest frame at
   or before the clock plus a 12 ms lead and drops frames older than 2.5 frame
   intervals.
4. `editor.playhead` follows the audio position; at `source_out` the next clip
   is selected. Contiguous same-source cuts reuse the open reader and the audio
   session. For a source-changing cut the editor prepares a second audio session
   in the inactive slot and stages a second reader (`player_stage`) about 2.5 s
   before the boundary. At the cut `preview_audio_activate_pending` flips the
   callback to the prebuffered ring without stopping the device, and
   `player_switch` swaps the staged reader and queues its predecoded frame, so
   the first new frame lands ~8 ms after the boundary and cut audio stays within
   ~10 ms. `CAP_PLAYER_STAGE=0` disables reader staging for diagnosis; edits
   made inside the preparation window fall back to reopening the reader. The
   player only compares the follow target against timestamps
   valid for the current reader, so a source change cannot trigger a stale
   rewind/seek storm. A seek keeps its last frame on screen but marks that frame
   stale; it is excluded from the follow feedback until a frame from the new
   position is presented. Without that mark, replaying from an earlier position
   compared the new target against the old frame and requested a seek on every
   UI frame, discarding each decoded result.
5. The node draws through BUI's GPU raster and requests display-paced frames.
   The draw is offset by the node origin, so the frame is centered in the
   preview instead of landing at the raster's top-left. If the audio track is
   exhausted, the same clock drives the playhead. Playback pauses when the
   window loses focus, so switching to another app cannot leave audio and video
   running behind it; **F9** also pauses while the editor has focus. While the
   player is running, the window callback drains pending mouse, keyboard and
   focus messages so BUI's posted render frames cannot keep them queued until
   playback ends.

The preview measured 59.9 fps with zero dropped frames over 60 s on the
1080p60 fixture (frame intervals 16.7/17.2/20.9 ms p50/p95/p99, A/V lag ~8 ms).
The GPU renderer is required; BUI's CPU raster is not used for playback.

Scrubbing uses a `src/scrub` service over the same `media.Source` port; the JPEG
filmstrip stays for trim previews and the timeline, not for the scrub overlay.
The drag, exact-frame acceptance and release-settlement decisions live in
`editor_state.Scrub_Session`; `editor*.odin` applies them:

1. the filmstrip is generated per source in the background for trim drags and
   as the first coarse frame when a drag starts;
2. `decode.odin` supplies one warm Media Foundation source reader per source.
   A D3D11 device manager enables DXVA, the reader outputs RGB32 at the drawn
   preview size (capped at 1280x720), and a target read decodes only the
   requested frame into a cached BGRA8 texture on the same device. `src/scrub`
   caches those textures and the overlay draws the pinned one through
   `BUI_PIXMAP_TEXTURE`. There is no ARGB readback and no FFmpeg scrub fallback:
   if MF or DXVA is unavailable, or a sample is not DXGI-backed, the source is
   reported as unsupported. Exact frames always use Media Foundation;
3. requests are latest-wins. The MF reader keeps a one-sample look-ahead and
   writes only the requested frame; `src/scrub` caches textures by source and
   frame number, and a request
   within 20 frames of the reader
   position decodes forward instead of seeking. A decode that was superseded
   while in flight is still delivered: the UI now shows the newest decoded frame
   even when the pointer has moved past it, so a fast seek-heavy drag keeps
   updating instead of freezing until it stops. There is no FFmpeg scrub
   fallback; an unsupported source produces no exact frame;
4. the exact-frame overlay is a custom node that draws the pinned BGRA8 texture
   with `BUI_PIXMAP_TEXTURE`. It never touches the shared image atlas and never
   calls `BK_node_set_imbuf`, so a drag frame causes no whole-window relayout and
   no atlas reset. The scrub cache owns the texture; the overlay holds a pin
   until the next frame replaces it, and `BUI_image_forget` frees the previous
   key. The filmstrip image node stays underneath as the
   drag-start placeholder but is never alternated with exact frames on the same
   node (that swap was the flicker);
5. on release the overlay holds the last exact frame until the player presents
   the seeked frame (250 ms bound), so the pre-drag player frame cannot flash
   before the final position. While the overlay is visible the player node is
   hidden, so a scrub cannot show a small stale player frame at the top-left
   behind the overlay.

`BK_node_set_image_source` is intentionally not used for exact frames: each new
path is a new BUI image-cache entry with an asynchronous fill, so the node draws
nothing until the decode lands. `CAP_PREVIEW_WIDTH` overrides the 1280x720
preview decode cap.

Preview audio is separate from the player's video path. `preview_audio.odin`
opens a miniaudio playback device through the `src/audio_sink` port (48 kHz,
stereo, signed 16-bit) and runs one FFmpeg graph per playback run, mixing up to
three tracks: embedded source audio, the Cap microphone track and the Cap system
track. Each track gets `atempo`, `adelay`, per-track gain and silence fill; the
mix is `amix` + `apad` + `atrim`. A worker fills a two-second ring buffer per
session and the device callback consumes the active one. The device position
(minus its period latency, both from the sink port) is the playback master: the
editor playhead follows it, while the player advances a smooth QPC clock and
corrects it toward that position. Playback falls back to the same clock when the
source has no audio. Contiguous clips from the same source at the same speed
share one audio session, so those cuts are gapless; other cuts prepare the next
graph in the inactive session slot and swap at the boundary without stopping the
device. Device choices are enumerated with miniaudio and persisted in
`%APPDATA%\CapOdin\settings.json`.

`--audio-test` measures the audio clock against wall time. `--av-sync-test`
plays through the real editor loop and covers play, pause/resume and, when the
timeline contains a source-changing cut, playback across that boundary. It
ignores documented settle windows after restart or cut, reports audio-clock and
video-follow error per phase, and reports the cut gap separately rather than
failing on it. On this laptop the play phase stayed within 5.6–7.3 ms audio
clock and 13.3 ms video follow; pause measured 5.2–9.2 ms audio and 13.3 ms
video; the cut measured 5.8–9.9 ms audio and 10.0 ms video. The reported gap is
41–55 ms because the probe samples at 25 ms and arms before the boundary; cut
timing shows the swap itself at 0.0 ms. Both test limits are 50 ms.
`CAP_CUT_TIMING=1` prints timestamped marks for the UI, audio preparation,
session activation, reader staging, the reader switch and the first presented
frame. `CAP_PLAYER_STAGE=0` disables the staged reader so the fallback path can
be compared.

The clock and frame-selection rules live in `src/model/playback.odin` and are
unit tested without a GPU. The defaults can be swept from one build:
`CAP_PLAYER_LEAD_MS` (12), `CAP_PLAYER_STALE_FRAMES` (2.5),
`CAP_PLAYER_SNAP_MS` (150), `CAP_PLAYER_CORRECTION` (0.08),
`CAP_PLAYER_LATE_MS` (250), `CAP_PLAYER_REWIND_MS` (500) and
`CAP_PLAYER_START_BACKOFF_MS` (50). `src/playback_engine` owns the device work
loop and the reader port, so `odin test src/playback_engine` drives the same
pump with a scripted reader; `src/player.odin` keeps the MF adapter and the
readback paths.

## Project files

The app saves a single JSON file (`.capodin.json`) next to whatever location the
user chooses:

```json
{
  "version": 3,
  "name": "capture-20261126-190343",
  "sources": [
    {
      "path": "C:\\Users\\me\\Videos\\Cap Odin\\capture-20261126-190343.mp4",
      "duration": 6.0,
      "width": 1920,
      "height": 1080,
      "fps": 30,
      "hasAudio": true,
      "audioState": "present"
    }
  ],
  "tracks": [
    {
      "kind": "media",
      "name": "Video 1",
      "gain": 1,
      "clips": [
        { "recordingSegment": 0, "timescale": 1.0, "start": 0.0, "end": 3.0 },
        { "recordingSegment": 0, "timescale": 1.0, "start": 3.0, "end": 6.0 }
      ]
    },
    {
      "kind": "audio",
      "name": "Music",
      "gain": 0.8,
      "clips": [
        { "recordingSegment": 0, "timescale": 1.0, "start": 0.0, "end": 6.0 }
      ]
    }
  ],
  "zoomRegions": [
    { "start": 1.2, "end": 3.7, "amount": 2.0 },
    { "start": 4.5, "end": 5.4, "amount": 1.6, "instant": true }
  ]
}
```

`kind` is `media` or `audio`; `name` and `gain` are always written, and
`muted`/`hidden`/`locked` appear when set. Every track's `clips` use the same
`recordingSegment`/`timescale`/`start`/`end`/`name` shape. `hasAudio` stays for
older readers; `audioState` is `present` or `absent` and is omitted when the
source has not been probed. A file without `audioState` reads `hasAudio: true`
as present and `hasAudio: false` as unprobed. `version` 1 files
with a flat top-level `clips` list still load: they migrate into one media track
named `Video 1`, and the original file is never rewritten by the load. Version 2
files load as v3 with no zoom regions. A project with no clips on any track, or
with no media track, is rejected.

Zoom regions are timeline-level output seconds. `amount` clamps to 1.0–5.0;
`instant` is optional and defaults to the spring glide. Times are clamped to at
least 100 ms and to the timeline duration when a project loads, the list is
sorted by start, and more than 256 regions is rejected on save or load. Clamp
and auto generation enforce the same cap before a save can see it. `src/scene`
generates the Cap-style
regions from a recording's clicks, and `auto_zoom_regions_for_track` maps those
source-time clicks through a media track's clip speeds into output time; its
final-second and end-clamp rules use that track's duration, not a longer
neighbouring lane.

Paths are absolute. Relative source paths are resolved against the project file
when loading. Sources may also carry `micPath`, `micStart`, `micDuration`,
`micGain` and the matching `system*` fields; they are optional, so pre-audio
projects still load. `cursorSamples` (`[[time, x, y], ...]`) and `cursorClicks`
(`[[time, button], ...]`) are optional too: times are source seconds and
positions are frame fractions. A recording opened directly loads them from
`<stem>.cursor.json` through `project_io.attach_recording_cursor`, and opening a
project fills a source that has no inline cursor arrays from the same sidecar.
The project embeds the same arrays so trims, splits and retimes never rewrite
them.
Saving writes a `.tmp` file and atomically renames it over the destination.
Loading fails rather than silently dropping missing media. Load and save check
the fields they enforce - source path and metadata, duplicate source paths,
track counts and a media track, total clip count, clip source index plus raw
range and speed (`timescale` at least 0.01), gain on every track, and zoom
count/span/amount - and reject the file instead of clamping a corrupt one; the
JSON is validated before the builders sanitize it. A track's JSON `gain` of 0
means the default 1 (mute is a separate flag). A probe-pending source
`duration: 0` is clamped to the probed duration on open, not rejected.
`track_clamp` still expands a clip shorter than `MIN_CLIP_SECONDS` on open.
After an edit, a project that already has a path is autosaved in the background
once it has been idle for two seconds; the status line stays quiet for autosaves
unless a retry is still failing. A Cap import has no `.capodin.json` path, so it
never autosaves over Cap files.

This is an Odin-only schema. It is shaped like the Rust timeline
(`recordingSegment`, `timescale`, `start`, `end`, derived output) but is not a
Cap `project-config.json`.

### Cap projects

**Open project** also accepts a Rust Cap project directory:

```text
<project>/recording-meta.json
<project>/project-config.json        (optional)
<project>/content/segments/segment-0/display.mp4
```

The loader accepts the directory, its `recording-meta.json`, or its
`project-config.json`; the file dialog selects one of the two JSON files.
`cap_project_detect` only accepts a directory that actually contains
`recording-meta.json`.

`recording-meta.json` supplies the project name (`pretty_name`) and recording
segments. The current multi-segment form reads each segment's `display` path and
`fps`; the legacy `SingleSegment` form reads the top-level `display` as one
segment. Instant recordings (top-level `fps`/`sample_rate` and no segments) are
rejected.

`project-config.json` supplies `timeline.segments`. Each entry maps
positionally to `recording-meta.json` segments through `recordingSegment`, and
its output duration is `(end - start) / timescale`. A missing, null, or invalid
`timescale` reads as 1. Transitions are ignored, so clips load at their full
ranges and play without transition shortening. If the config file, its
`timeline`, or its `segments` list is missing or empty, one clip per recording
segment is synthesized from 0 to the probed display duration at timescale 1.
A segment whose duration cannot be probed is skipped; if no clips remain, the
open fails.

Media paths are project-relative with either slash style. An absolute path is
used as-is when it exists; otherwise, if it contains `content/` or `content\`,
the suffix from `content/` is re-rooted at the selected project. A missing
display file fails the open with its resolved path. Each used display file is
probed with FFmpeg for duration, size, fps and embedded audio. The metadata fps
takes precedence when it is greater than zero, otherwise the probed fps is used.
Display `start_time` is not applied; sources are read from 0. Identical display
paths share one timeline source.

Opening a Cap project is non-destructive. The timeline is replaced in memory
and `project_path` stays empty, so **Save** prompts for a new `.capodin.json`
instead of writing `recording-meta.json` or `project-config.json`. Transitions,
camera, cursor, separate microphone/system audio, keyboard, zoom, text,
fullscreen holds and the remaining Cap tracks are deliberately ignored. Export
therefore uses display video and its embedded audio only; missing audio is
filled with silence.

```powershell
.\.build\cap-studio.exe --cap-project-test --open "C:\path\to\cap-project"
```

`--cap-project-test` loads the project and prints its name, source count, clip
count and duration.

### Writing Cap projects

**Save Cap…** in the app bar opens a directory picker and writes:

```text
<chosen>/<sanitized project name>.cap/
  recording-meta.json
  project-config.json
  content/segments/segment-0/display.mp4
  content/segments/segment-1/display.mp4 ...
```

Only sources used by at least one clip are written. Recording segments are
renumbered in source order, and every timeline clip is written with the new
`recordingSegment`, its `speed` as `timescale`, and its exact source range as
`start`/`end`; clip order is unchanged. Unused sources are dropped. Each
segment directory gets its source media as `display.mp4`: a hardlink is tried
first, then a full copy when the hardlink cannot be created (for example across
volumes or filesystems). A hardlink shares storage with the original recording,
so editing the original in place also changes the project. JSON is staged with
a `.tmp` file and an atomic rename
after the media is in place, so a failed write does not leave
`recording-meta.json` pointing at missing media.

`recording-meta.json` keeps the display metadata (`fps`, `start_time` 0) and
adds `mic` only when the source has an embedded audio stream:

```json
{
  "platform": "Windows",
  "pretty_name": "Odin project",
  "sharing": null,
  "segments": [
    {
      "display": {
        "path": "content/segments/segment-0/display.mp4",
        "fps": 30,
        "start_time": 0.0
      },
      "mic": {
        "path": "content/segments/segment-0/display.mp4",
        "start_time": 0.0
      }
    }
  ],
  "status": { "status": "Complete" }
}
```

`project-config.json` writes the clip list and one empty alignment entry per
recording segment:

```json
{
  "timeline": {
    "segments": [
      { "recordingSegment": 0, "timescale": 1.0, "start": 0.0, "end": 3.0 },
      { "recordingSegment": 0, "timescale": 1.0, "start": 3.0, "end": 6.0, "name": "tail" }
    ],
    "zoomSegments": []
  },
  "clips": [
    {
      "index": 0,
      "offsets": { "camera": 0.0, "mic": 0.0, "system_audio": 0.0 },
      "offsetsAutoCalculated": true
    }
  ],
  "clipAlignmentVersion": 1,
  "screenMotionBlur": 1.0
}
```

A clip name is written only when non-empty; a missing `name` is accepted by the
loader and Cap. The display name is trimmed, path separators and
`\ / : * ? " < > |` become `_`, and it is capped at 100 UTF-8 bytes (falling
back to `Cap Odin project`). The writer refuses empty names, empty timelines,
missing source media and a directory that already contains
`recording-meta.json` or `project-config.json` before creating anything. A
source without a probed fps is written as 30.

Caveats: audio is not split out. A muxed recording points both `display.path`
and `mic.path` at the same `display.mp4`, which Cap's readers accept but is
off-spec. Camera, system audio, cursor, keyboard, `cursors`, `upload`,
transitions, holds, zoom and the other Cap tracks are omitted. The writer
produces display-only projects; opening one reproduces the same clip order,
source ranges and durations (plus the embedded muxed audio).

## Export

The app export command runs the GPU export host in a child process pinned to
the discrete adapter (`src/export_gpu`, `--export-gpu-child`); the separate
process is required because the preview process already owns a D3D11 device on
the display adapter. The FFmpeg graph described in this section is the CPU path
that still backs the headless export rows.

`src/export/` renders the program media track overlaid by the visible upper
media layers in one FFmpeg `filter_complex`. `plan_build` takes the program
segments from `scene.track_segments` over the first media track (the same
projection preview samples with `frame_at`), projects every visible media track
above it, and adds one entry per clip of every unmuted audio track. It then
opens one input per segment and builds:

```text
[k:v]trim=start=<in>:end=<out>,setpts=PTS-STARTPTS,
     scale=W:H:force_original_aspect_ratio=decrease,
     pad=W:H:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[vk]
[k:a]atrim=start=<in>:end=<out>,asetpts=PTS-STARTPTS,
     aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,atempo=<chain>[ak]
[v0][a0][v1][a1]...concat=n=N:v=1:a=1[vprog][aout]
```

Each upper layer segment is scaled and padded like a program segment, shifted to
its output start and overlaid over the running base, enabled only over its span:

```text
[k:v]trim=start=<in>:end=<out>,setpts=PTS-STARTPTS+<output_start>/TB,
     scale=W:H:force_original_aspect_ratio=decrease,
     pad=W:H:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p[lk]
[base][lk]overlay=eof_action=pass:enable='between(t,<start>,<end>)'[vout]
```

The chain starts at `[vprog]` and ends at `[vout]`. Hidden tracks contribute no
layer, and a layer fully covered by opaque layers above it is dropped, matching
preview's topmost-opaque draw rule; all media layers are opaque today. The first
visible media track is the program (preview's program layer), and the program
track stays as the base because its embedded audio feeds the concat and it fills
gaps where an upper track ends early. Export runs to the longest visible media
track: when an upper track outlasts the program, the base is padded with black
and the program audio with silence to that end. A visible upper track that
cannot project every clip, or more than `MAX_PLAN_LAYER_SEGMENTS` layer segments,
fails the export instead of being dropped silently.

Sources without audio get an `anullsrc` segment of the clip's output duration,
so the export always has an AAC track. Audible audio tracks are added after the
segments as their own inputs and mixed over the program audio at the track gain:

```text
[k:a]atrim=start=<in>:end=<out>,asetpts=PTS-STARTPTS,aresample=48000,
     aformat=sample_fmts=fltp:channel_layouts=stereo,atempo=<chain>,
     volume=<gain>,adelay=<output_start ms>:all=1[mk]
[aout][m0][m1]...amix=inputs=N:duration=first:dropout_transition=0:normalize=0,
     apad=whole_dur=T,atrim=0:T[aoutmix]
```

`normalize=0` keeps the absolute gains, and `duration=first` holds the mix to
the program audio's length, so a late or short audio track is padded with
silence rather than stretching the export. The start offset must be real
silence samples: `amix` reads every input from its first sample and ignores a
shifted start PTS. A project with no audible audio
track maps `[aout]` directly and never emits `amix`, so the straight-cut graph
is unchanged.

- Output size comes from the first clip's source, rounded to even dimensions.
- Output fps comes from the first source when known and is forced with
  `-fps_mode cfr`.
- `speed != 1` uses an `atempo` chain (0.5–2.0 factors). Every audio segment is
  normalized to 48 kHz FLTP stereo before `concat`.
- Encoding uses the same hardware selection as recording
  (NVENC → QSV → AMF → MF → x264) with export-quality settings. `CAP_EXPORT_BPP`
  switches to a bits-per-pixel bitrate target, matching Rust's Social/Web
  presets.
- The UI snapshots the timeline and runs the export on a worker thread. The
  worker saves the snapshot to `<output>.partial.capodin.json` and spawns this
  executable with `--export-gpu-child`; the child renders and encodes on the
  GPU, prints `progress <0..1>` lines and removes its staging on cancel or
  failure.
- The worker parses those lines into the mutex-protected control, so the timer
  shows `Exporting… N%` and the UI thread never blocks on the child. Clicking
  Export while a job is running writes one byte to the child's stdin; the child
  cancels its render and exits, and the worker kills it after 10 s if it does
  not. The status becomes `Export cancelled` with the button back at `Export…`.
- The CPU path below is kept for the headless export rows: FFmpeg runs with
  `-progress pipe:1 -nostats`; the worker reads the progress stream and reports
  `out_time_us` against the timeline's total output duration.
- Both paths write `<output>.partial.mp4` and rename it into place on success,
  so a cancelled or failed export leaves neither the destination nor the
  staging file.

This is not the Rust renderer, which composites every output frame through the
editor pipeline. It is equivalent for straight cuts at speed 1 plus opaque upper
layers, applies the cursor-follow zoom and mixes the audio tracks. It renders
the program media track, overlays the visible upper media layers and crops the
composed picture per zoom region. Preview consumes the same plan: the player
resolves the region at the published output time and samples
`zoom_source_rect` through the same `BUI_raster_image` call, one source-rect
blit per layer; export splits the composed stream into constant-viewport chunks
because FFmpeg cannot resize a crop mid-stream. The shared
`scene.track_segments`
projection keeps the output→source mapping aligned with preview; preview
composites the upper media tracks with `src/composite`, and export overlays the
same layer plan through FFmpeg.

## Headless checks

The full command catalogue is in [`../README.md`](../README.md); these are the
editor-relevant cases.

`odin test src/cursor` covers the capture sampler policy, the track bounds and
clamp, the sidecar path and the JSON round trip. `odin test src/model` covers
the pure per-track math, track removal/reorder,
clip take/insert/move, project schema v3 (v1/v2 migration), the
audio-only-project rejection and the playback clock/frame-selection rules.
`odin test src/editor_state` covers timeline view math, the multi-lane layout
and surface hit test, header zones, snapping, clip/track drag sessions, trim
deltas and presets (on the active track), the input-to-action mapping (press,
motion, release, wheel and every key binding), the trim/scrub sessions, the zoom
lane hit test and edge/body drag session, the
playing tick plan (pause, prepare, audio start, playhead step and cut selection)
and playback cut decisions, without a window. `odin test src/editor_core` pins
the commit/history and selection/playhead clamps, the load-path track and active
source, the waiting-duration rule, the split/delete/speed/history guards with
their fixed messages, the track add/remove/reorder, clip-move and
locked-track guards with the active-track clamp, and the zoom add span/amount
cycle. `odin test src/scene` pins the
output-time layer plan (bottom-to-top, hidden tracks skipped), the program-track
audio mapping (embedded, mic/system and audio tracks with gain/mute) and
`track_segments`/export segments, plus the zoom regions: Cap-style click
padding/merge/free-space placement, the cursor-cluster anchor resolver
(`scale`, `centre`, `viewport`) with spring and instant modes, the active-region
selection and the source-pixel crop rect. `odin test
src/player_state` pins queue
selection, draining and stage matching, and `odin test src/preview_audio_engine`
pins the session pump, audio slot activation and position, with a fake reader
and a fake sink. `preview-audio-engine` at tier 1 runs the same pump over the
real FFmpeg reader.
`odin test src/export` pins the render plan (program segments, audio-track
placement and the probe-decided mix), the filter graph for normal, speed and
missing-audio clips plus the audio mix, the `atempo` chains and rate parsing,
and the zoom scan (active spans, even in-frame crops, the two-frame minimum and
the passthrough fast path) with its `[vcomp]` stage, with no FFmpeg or GPU.
`src/cap_project`,
`src/settings` and `src/history` cover the format, persistence and undo/redo
boundaries at tier 0. `--test <name>` runs one
registered case in the app binary; `--list-tests --json` is the
machine-readable registry (flag, tier, scope, package, JSON contract and
media source kind), and `cap-studio-headless.exe` runs the tier 0-1 subset
without BUI. `--project-test` probes a real MP4, saves and reloads a project.
`--edit-test` runs a trim, split, delete, undo and redo sequence plus a project
round trip without opening a window. `--render-test` rasterizes the empty,
timeline, zoom, trim and tracks scenes offscreen and compares them with
`goldens/render/*.png`; `-UpdateGoldens` records a deliberate change.
`--cap-project-test` loads a Cap project directory. `--cap-write-test` builds two
clips from an MP4 (0–1 s and 2–3 s when it is long enough, otherwise two halves),
writes and inspects a temporary Cap project,
reloads it with `cap_project_load`, probes the placed media with ffprobe, prints
the JSON, name, source count, clip count, duration and source-range survival, and
removes the fixture. `--export-test` runs the worker and probes the produced MP4;
with `--open-project` it exports that saved timeline instead of building one from
a video, which is also how mixed-audio silence fill is checked.
`--rate-test` opens the window, plays the clip at `--rate-speed` (default 2×)
and logs the source time and playhead every 500 ms; the source time should advance
at the requested multiple of wall time until the clip ends. `--scrub-benchmark`
drives the exact-frame worker through five regions, waits for each requested
frame, and prints seek, median, p95, request/restart/seek counts and the decoder
(`mf` or `ffmpeg`); it measures decode-ready frames, not UI composition. See
[`performance.md`](performance.md) for the Rust comparison.
