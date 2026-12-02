package composite

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"

import "base:runtime"

import "../media"
import "../model"
import "../preview_policy"
import "../scene"

SUITE_PATH :: "src/composite"

// Bounded decoder pool for the layers the program player does not decode. A
// taller stack keeps its top FOLLOWERS layers: a lower layer is only visible
// through a transparent one above it, so it is the one to drop.
FOLLOWERS :: 2

// BUI keys its GPU image cache by pixmap key and the player allocates from 1,
// so compositor textures live above the player's range.
KEY_BASE :: u64(1) << 48

// An uncovered slot keeps its decoder across a cut or a one-frame fallback and
// releases it after this many publishes.
IDLE_TICKS :: 3

// A target that still fails after these attempts latches until the frame or
// the layer changes. The backoff is one publish per attempt.
RETRY_LIMIT :: 3

// A texture is retired from the worker and destroyed by the UI thread, which
// may be rasterizing it right now. A slot retires at most two per publish, so
// the queue covers every follower between collections; the worker waits for
// space rather than freeing early.
RETIRE_CAPACITY :: FOLLOWERS * 4

Hooks :: struct {
	user:            rawptr,
	thread_init:     proc() -> (bool, string),
	thread_shutdown: proc(),
	texture_create:  proc(user: rawptr, width, height: int) -> rawptr,
	texture_destroy: proc(user: rawptr, texture: rawptr, key: u64),
}

// A layer the editor wants composited, resolved to one output time. `path` is
// borrowed for the call; the service clones it when the slot's source changes.
Cover :: struct {
	track:       int,
	source:      int,
	source_time: f64,
	fps:         f64,
	opacity:     f32,
	src_w:       int,
	src_h:       int,
	path:        string,
}

// The decoded frame a layer draws, on the decoder's device.
Layer :: struct {
	track:   int,
	texture: rawptr,
	key:     u64,
	width:   int,
	height:  int,
	opacity: f32,
}

Stats :: struct {
	reads:   int,
	live:    int,
	readers: int,
}

Retired :: struct {
	texture: rawptr,
	key:     u64,
}

Slot :: struct {
	// The request, owned by the editing thread.
	wanted:          bool,
	cover:           Cover,
	cover_frame:     int,
	request_path:    string,
	gen:             u64,
	uncovered:       int,
	release_pending: bool,
	attempts:        int,
	retry_in:        int,

	// The decode, owned by the worker thread.
	reader:          media.Source,
	opened:          bool,
	open_path:       string,
	open_source:     int,
	width:           int,
	height:          int,
	textures:        [2]rawptr,
	keys:            [2]u64,
	front:           int,
	presented:       f64,
	presented_frame: int,
	valid:           bool,
	failed:          bool,
}

Service :: struct {
	mutex:   sync.Mutex,
	cond:    sync.Cond,
	thread:  ^thread.Thread,
	running: b32,
	stop:    b32,

	preview_width: int,
	hooks:         Hooks,
	slots:         [FOLLOWERS]Slot,
	next_key:      u64,
	retired:       [RETIRE_CAPACITY]Retired,
	retired_count: int,

	stat_reads:   int,
	stat_readers: int,

	error_track: int,
	has_error:   bool,
}

init :: proc(
	service: ^Service,
	preview_width: int,
	readers: [FOLLOWERS]media.Source,
	hooks: Hooks,
) {
	service.preview_width = preview_width
	service.hooks = hooks
	for index in 0 ..< FOLLOWERS {
		service.slots[index].reader = readers[index]
		service.slots[index].presented_frame = -1
	}
}

start :: proc(service: ^Service) -> bool {
	if bool(sync.atomic_load(&service.running)) {
		return true
	}
	sync.atomic_store(&service.stop, false)
	sync.atomic_store(&service.running, true)
	service.thread = thread.create(worker)
	if service.thread == nil {
		sync.atomic_store(&service.running, false)
		return false
	}
	service.thread.data = rawptr(service)
	thread.start(service.thread)
	return true
}

shutdown :: proc(service: ^Service) {
	if bool(sync.atomic_load(&service.running)) {
		// A worker blocked on retire space must be able to drain before it can
		// observe the stop flag and join.
		collect_retired(service)
		sync.atomic_store(&service.stop, true)
		sync.lock(&service.mutex)
		sync.cond_broadcast(&service.cond)
		sync.unlock(&service.mutex)
		if service.thread != nil {
			thread.join(service.thread)
			thread.destroy(service.thread)
			service.thread = nil
		}
		sync.atomic_store(&service.running, false)
	}
	collect_retired(service)
	for index in 0 ..< FOLLOWERS {
		close_reader(service, &service.slots[index])
		destroy_frames(service, &service.slots[index])
	}
	sync.lock(&service.mutex)
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if slot.request_path != "" {
			delete(slot.request_path)
		}
		if slot.open_path != "" {
			delete(slot.open_path)
		}
	}
	service.slots = {}
	service.retired_count = 0
	service.has_error = false
	service.error_track = -1
	sync.unlock(&service.mutex)
}

// Publishes the layers the composite needs this tick. Nothing is decoded while
// a slot is uncovered, so a single visible track costs no extra decoder.
update :: proc(service: ^Service, covers: []Cover) {
	sync.lock(&service.mutex)
	used: [FOLLOWERS]bool
	changed := false
	for cover in covers {
		if cover.path == "" {
			continue
		}
		slot_index := -1
		for index in 0 ..< FOLLOWERS {
			if used[index] {
				continue
			}
			if service.slots[index].wanted && service.slots[index].cover.track == cover.track {
				slot_index = index
				break
			}
		}
		if slot_index < 0 {
			for index in 0 ..< FOLLOWERS {
				if !used[index] {
					slot_index = index
					break
				}
			}
		}
		if slot_index < 0 {
			break
		}
		used[slot_index] = true
		slot := &service.slots[slot_index]
		frame := preview_policy.frame_index(cover.source_time, cover.fps)
		path_changed := slot.request_path != cover.path
		retarget := !slot.wanted || slot.cover.track != cover.track ||
			slot.cover.source != cover.source || path_changed
		target := retarget || slot.cover_frame != frame
		if path_changed {
			if slot.request_path != "" {
				delete(slot.request_path)
			}
			slot.request_path = strings.clone(cover.path)
		}
		if retarget || target {
			if retarget {
				// A different layer may present the same frame index; never let
				// the previous track's texture stand in for the new cover.
				slot.valid = false
				slot.presented_frame = -1
			}
			// The failed frame is behind us: a new target earns a fresh attempt.
			slot.failed = false
			slot.attempts = 0
			slot.retry_in = 0
			refresh_error_locked(service)
		}
		if target {
			slot.gen += 1
			changed = true
		}
		slot.wanted = true
		slot.cover = cover
		slot.cover.path = ""
		slot.cover_frame = frame
		slot.uncovered = 0
		slot.release_pending = false
	}
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if used[index] {
			if slot.retry_in > 0 {
				slot.retry_in -= 1
				if slot.retry_in == 0 {
					changed = true
				}
			}
			continue
		}
		if slot.wanted {
			slot.wanted = false
			slot.gen += 1
			changed = true
		}
		if slot.attempts != 0 || slot.failed {
			slot.attempts = 0
			slot.retry_in = 0
			slot.failed = false
			refresh_error_locked(service)
		}
		if slot.uncovered < IDLE_TICKS {
			slot.uncovered += 1
		}
		if slot.uncovered >= IDLE_TICKS && !slot.release_pending &&
		   (slot.opened || slot.textures[0] != nil || slot.textures[1] != nil) {
			slot.release_pending = true
			changed = true
		}
	}
	if changed {
		sync.cond_broadcast(&service.cond)
	}
	sync.unlock(&service.mutex)
}

// Drops every slot. The worker closes the readers and retires the textures; the
// UI destroys them on its next publish.
release_all :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if slot.wanted {
			slot.wanted = false
			slot.gen += 1
		}
		slot.release_pending = true
		slot.uncovered = 0
		slot.attempts = 0
		slot.retry_in = 0
		slot.failed = false
	}
	service.has_error = false
	service.error_track = -1
	sync.cond_broadcast(&service.cond)
	sync.unlock(&service.mutex)
}

layer :: proc(service: ^Service, track: int) -> (layer: Layer, ok: bool) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if !slot.wanted || !slot.valid || slot.cover.track != track {
			continue
		}
		texture := slot.textures[slot.front]
		if texture == nil || slot.width <= 0 || slot.height <= 0 {
			continue
		}
		return {
			track   = track,
			texture = texture,
			key     = slot.keys[slot.front],
			width   = slot.width,
			height  = slot.height,
			opacity = slot.cover.opacity,
		}, true
	}
	return {}, false
}

// The track whose layer could not be decoded and has no GPU frame. The editor
// reports it; preview keeps the frames it has and never falls back to software.
failed :: proc(service: ^Service) -> (track: int, ok: bool) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	return service.error_track, service.has_error
}

// Counters for a measurement window. `readers` is live state, not a counter,
// and is never reset.
reset_stats :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	service.stat_reads = 0
	sync.unlock(&service.mutex)
}

stats :: proc(service: ^Service) -> Stats {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	live := 0
	for slot in service.slots {
		if slot.valid {
			live += 1
		}
	}
	return {
		reads   = service.stat_reads,
		live    = live,
		readers = service.stat_readers,
	}
}

// The bounded layer list for one output time: the layers above the program
// layer, which the player does not decode. A layer below the program is only
// visible through a transparent layer above it, and no layer is transparent
// until transitions exist, so the pool never spends a decoder on one.
plan :: proc(
	timeline: ^model.Timeline,
	frame: scene.Frame,
	program_track: int,
	covers: ^[FOLLOWERS]Cover,
) -> int {
	if timeline == nil || frame.count <= 0 {
		return 0
	}
	program_z := -1
	for index in 0 ..< frame.count {
		if frame.layers[index].track == program_track {
			program_z = index
		}
	}
	count := 0
	for index := frame.count - 1; index > program_z && count < FOLLOWERS; index -= 1 {
		layer := frame.layers[index]
		if layer.track == program_track || layer.source < 0 ||
		   layer.source >= len(timeline.sources) {
			continue
		}
		source := timeline.sources[layer.source]
		if source.path == "" {
			continue
		}
		covers[count] = {
			track       = layer.track,
			source      = layer.source,
			source_time = layer.source_time,
			fps         = source.fps > 0 ? f64(source.fps) : 30,
			opacity     = layer.opacity,
			src_w       = source.width,
			src_h       = source.height,
			path        = source.path,
		}
		count += 1
	}
	return count
}

// One resolved draw, bottom-to-top. The program layer is drawn by the player's
// own source; every other drawable layer carries the pooled frame.
Draw :: struct {
	layer:   scene.Layer,
	decoded: Layer,
	program: bool,
}

// The draw list for one published frame, resolved bottom to top with one pool
// probe per layer. A fully opaque drawable layer hides everything under it, so
// the list starts there; with every opacity at 1 that is a single full-frame
// blit. A layer with no program picture and no pooled frame is skipped.
draw_plan :: proc(
	service: ^Service,
	frame: scene.Frame,
	program_track: int,
	draws: ^[scene.MAX_LAYERS]Draw,
) -> (count: int, ok: bool) {
	for index in 0 ..< frame.count {
		frame_layer := frame.layers[index]
		draw := Draw {
			layer = frame_layer,
		}
		if frame_layer.track == program_track {
			draw.program = true
		} else if decoded, has_layer := layer(service, frame_layer.track); has_layer {
			draw.decoded = decoded
		} else {
			continue
		}
		draws[count] = draw
		count += 1
	}
	if count == 0 {
		return 0, false
	}
	start := 0
	for index := count - 1; index >= 0; index -= 1 {
		if draws[index].layer.opacity >= 1 {
			start = index
			break
		}
	}
	if start > 0 {
		for index := start; index < count; index += 1 {
			draws[index - start] = draws[index]
		}
		count -= start
	}
	return count, true
}

// ---------------------------------------------------------------------------
// Worker

worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	service := cast(^Service)t.data
	if service == nil {
		return
	}
	thread_ready := false
	if service.hooks.thread_init != nil {
		ok, err := service.hooks.thread_init()
		if ok {
			thread_ready = true
		} else if err != "" {
			delete(err)
		}
	}
	defer if thread_ready && service.hooks.thread_shutdown != nil {
		service.hooks.thread_shutdown()
	}
	for !bool(sync.atomic_load(&service.stop)) {
		sync.lock(&service.mutex)
		for !bool(sync.atomic_load(&service.stop)) && !any_pending_locked(service) {
			sync.cond_wait(&service.cond, &service.mutex)
		}
		stopped := bool(sync.atomic_load(&service.stop))
		sync.unlock(&service.mutex)
		if stopped {
			break
		}
		pump(service)
	}
	// The readers must be released before the thread's shutdown hook. Textures
	// stay queued for the UI thread, which is the only thread that destroys one.
	for index in 0 ..< FOLLOWERS {
		close_reader(service, &service.slots[index])
		retire_frames(service, &service.slots[index])
	}
}

// One worker pass. Tests drive it directly so a slot release or a retry does
// not depend on thread scheduling.
pump :: proc(service: ^Service) {
	for index in 0 ..< FOLLOWERS {
		release_slot(service, index)
	}
	for index in 0 ..< FOLLOWERS {
		_ = step(service, index)
	}
}

any_pending_locked :: proc(service: ^Service) -> bool {
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if slot.release_pending || due_locked(slot) {
			return true
		}
	}
	return false
}

due_locked :: proc(slot: ^Slot) -> bool {
	if !slot.wanted || slot.failed || slot.retry_in > 0 || slot.request_path == "" {
		return false
	}
	return !slot.valid || !slot.opened || slot.open_source != slot.cover.source ||
		slot.open_path != slot.request_path || slot.presented_frame != slot.cover_frame
}

// Decodes one covered layer's frame for its current target. The newest frame
// wins: a request published while a read was in flight discards the result.
step :: proc(service: ^Service, index: int) -> bool {
	slot := &service.slots[index]

	sync.lock(&service.mutex)
	if !due_locked(slot) {
		sync.unlock(&service.mutex)
		return false
	}
	cover := slot.cover
	cover_frame := slot.cover_frame
	gen := slot.gen
	back := 1 - slot.front
	reopen := !slot.opened || slot.open_source != cover.source ||
		slot.open_path != slot.request_path || slot.width <= 0
	path := reopen && slot.request_path != "" ? strings.clone(slot.request_path) : ""
	sync.unlock(&service.mutex)
	defer if path != "" {
		delete(path)
	}

	if reopen {
		if !open_slot(service, slot, path, cover) {
			mark_failed(service, slot, cover.track)
			return false
		}
	}

	texture := slot.textures[back]
	pts, _, ok := read_at(slot, cover.source_time, texture)
	if !ok {
		mark_failed(service, slot, cover.track)
		return false
	}
	sync.lock(&service.mutex)
	if slot.gen == gen && slot.wanted && slot.cover.track == cover.track {
		slot.front = back
		slot.presented = f64(pts) / 1e7
		slot.presented_frame = cover_frame
		slot.valid = true
		slot.failed = false
		slot.attempts = 0
		slot.retry_in = 0
		service.stat_reads += 1
		refresh_error_locked(service)
		sync.unlock(&service.mutex)
		return true
	}
	sync.unlock(&service.mutex)
	return false
}

// Reports the layer while retries remain and latches only the frame that keeps
// failing. The previous texture stays drawable through a transient failure.
mark_failed :: proc(service: ^Service, slot: ^Slot, track: int) {
	sync.lock(&service.mutex)
	slot.attempts += 1
	service.has_error = true
	service.error_track = track
	if slot.attempts >= RETRY_LIMIT {
		slot.failed = true
		slot.valid = false
	} else {
		slot.retry_in = slot.attempts
	}
	sync.unlock(&service.mutex)
}

refresh_error_locked :: proc(service: ^Service) {
	service.has_error = false
	service.error_track = -1
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if slot.failed || slot.attempts > 0 {
			service.has_error = true
			service.error_track = slot.cover.track
			return
		}
	}
}

open_slot :: proc(service: ^Service, slot: ^Slot, path: string, cover: Cover) -> bool {
	close_reader(service, slot)
	if path == "" || slot.reader.open == nil || slot.reader.read_at_texture == nil {
		return false
	}
	width := preview_policy.width_for(cover.src_w, cover.src_h, service.preview_width)
	opened, open_err := slot.reader.open(slot.reader.data, path, u32(max(width, 2)))
	if !opened {
		if text := media.error_text(&open_err); text != "" {
			fmt.eprintln("composite: cannot open a preview layer:", text)
		}
		return false
	}
	info := slot.reader.info != nil ? slot.reader.info(slot.reader.data) : media.Info{}
	if info.out_w <= 0 || info.out_h <= 0 {
		media.close_source(&slot.reader)
		return false
	}
	if service.hooks.texture_create == nil || service.hooks.texture_destroy == nil {
		media.close_source(&slot.reader)
		return false
	}
	// A source change reuses the pair: destroying it here would free a texture
	// the renderer may still be sampling this frame, so the old pair is retired
	// to the UI thread instead.
	if slot.textures[0] == nil || slot.width != info.out_w || slot.height != info.out_h {
		retire_frames(service, slot)
		keys := alloc_keys(service, 2)
		for index in 0 ..< 2 {
			texture := service.hooks.texture_create(service.hooks.user, info.out_w, info.out_h)
			if texture == nil {
				retire_frames(service, slot)
				media.close_source(&slot.reader)
				return false
			}
			slot.textures[index] = texture
			slot.keys[index] = keys + u64(index)
		}
	}
	slot.opened = true
	slot.open_path = strings.clone(path)
	slot.open_source = cover.source
	slot.width = info.out_w
	slot.height = info.out_h
	slot.presented_frame = -1
	slot.valid = false
	slot.failed = false
	sync.lock(&service.mutex)
	service.stat_readers += 1
	sync.unlock(&service.mutex)
	return true
}

close_reader :: proc(service: ^Service, slot: ^Slot) {
	if slot.opened {
		media.close_source(&slot.reader)
		slot.opened = false
		sync.lock(&service.mutex)
		service.stat_readers -= 1
		sync.unlock(&service.mutex)
	}
	if slot.open_path != "" {
		delete(slot.open_path)
		slot.open_path = ""
	}
	slot.open_source = -1
	slot.presented = 0
	slot.presented_frame = -1
	slot.valid = false
}

release_slot :: proc(service: ^Service, index: int) {
	slot := &service.slots[index]
	sync.lock(&service.mutex)
	pending := slot.release_pending
	slot.release_pending = false
	sync.unlock(&service.mutex)
	if !pending {
		return
	}
	close_reader(service, slot)
	retire_frames(service, slot)
}

// Hands the slot's textures to the UI thread. Only the worker may call this
// while it runs; shutdown destroys a leftover pair after the worker is joined.
retire_frames :: proc(service: ^Service, slot: ^Slot) {
	sync.lock(&service.mutex)
	for index in 0 ..< 2 {
		texture := slot.textures[index]
		if texture == nil {
			continue
		}
		for service.retired_count >= RETIRE_CAPACITY {
			sync.cond_wait(&service.cond, &service.mutex)
		}
		service.retired[service.retired_count] = {
			texture = texture,
			key     = slot.keys[index],
		}
		service.retired_count += 1
		slot.textures[index] = nil
		slot.keys[index] = 0
	}
	slot.width = 0
	slot.height = 0
	slot.front = 0
	slot.valid = false
	sync.unlock(&service.mutex)
}

// Frees the queued textures on the thread that owns the raster.
collect_retired :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	count := service.retired_count
	entries := service.retired
	service.retired = {}
	service.retired_count = 0
	sync.cond_broadcast(&service.cond)
	sync.unlock(&service.mutex)
	for index in 0 ..< count {
		if service.hooks.texture_destroy != nil {
			service.hooks.texture_destroy(service.hooks.user, entries[index].texture, entries[index].key)
		}
	}
}

destroy_frames :: proc(service: ^Service, slot: ^Slot) {
	for index in 0 ..< 2 {
		if slot.textures[index] != nil && service.hooks.texture_destroy != nil {
			service.hooks.texture_destroy(service.hooks.user, slot.textures[index], slot.keys[index])
		}
		slot.textures[index] = nil
		slot.keys[index] = 0
	}
	slot.width = 0
	slot.height = 0
	slot.front = 0
}

alloc_keys :: proc(service: ^Service, count: int) -> u64 {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	service.next_key += u64(count)
	return KEY_BASE + service.next_key - u64(count)
}

read_at :: proc(slot: ^Slot, seconds: f64, texture: rawptr) -> (pts, dur: i64, ok: bool) {
	if texture == nil || slot.reader.read_at_texture == nil {
		return 0, 0, false
	}
	return slot.reader.read_at_texture(slot.reader.data, max(seconds, 0), nil, texture)
}
