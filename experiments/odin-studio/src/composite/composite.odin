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

Hooks :: struct {
	thread_init:     proc() -> (bool, string),
	thread_shutdown: proc(),
	texture_create:  proc(width, height: int) -> rawptr,
	texture_destroy: proc(texture: rawptr, key: u64),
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
	requests: int,
	opens:    int,
	reads:    int,
	errors:   int,
	live:     int,
	readers:  int,
}

Slot :: struct {
	// The request, owned by the editing thread.
	wanted:       bool,
	cover:        Cover,
	cover_frame:  int,
	request_path: string,
	gen:          u64,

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
	readers:       [FOLLOWERS]media.Source,
	slots:         [FOLLOWERS]Slot,
	next_key:      u64,
	generation:    u64,

	stat_requests: int,
	stat_opens:    int,
	stat_reads:    int,
	stat_errors:   int,
	stat_readers:  int,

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
	service.readers = readers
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
	for index in 0 ..< FOLLOWERS {
		close_reader(service, &service.slots[index])
		close_frames(service, &service.slots[index])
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
	service.generation += 1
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
		if !slot.wanted || slot.cover.track != cover.track ||
		   slot.cover.source != cover.source || slot.request_path != cover.path ||
		   slot.cover_frame != frame {
			changed = true
		}
		if slot.request_path != cover.path {
			if slot.request_path != "" {
				delete(slot.request_path)
			}
			slot.request_path = strings.clone(cover.path)
		}
		if !slot.wanted || slot.cover.track != cover.track || slot.cover.source != cover.source {
			// A different layer may present the same frame index; never let the
			// previous track's texture stand in for the new cover.
			slot.failed = false
			slot.valid = false
			slot.presented_frame = -1
		}
		slot.wanted = true
		slot.cover = cover
		slot.cover.path = ""
		slot.cover_frame = frame
	}
	for index in 0 ..< FOLLOWERS {
		if used[index] {
			continue
		}
		if service.slots[index].wanted {
			changed = true
			service.slots[index].wanted = false
		}
	}
	if changed {
		service.generation += 1
		for index in 0 ..< FOLLOWERS {
			service.slots[index].gen = service.generation
		}
	}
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
		requests = service.stat_requests,
		opens    = service.stat_opens,
		reads    = service.stat_reads,
		errors   = service.stat_errors,
		live     = live,
		readers  = service.stat_readers,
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
		for !bool(sync.atomic_load(&service.stop)) && !any_due_locked(service) {
			sync.cond_wait(&service.cond, &service.mutex)
		}
		stopped := bool(sync.atomic_load(&service.stop))
		sync.unlock(&service.mutex)
		if stopped {
			break
		}
		for index in 0 ..< FOLLOWERS {
			_ = step(service, index)
		}
	}
	for index in 0 ..< FOLLOWERS {
		close_reader(service, &service.slots[index])
		close_frames(service, &service.slots[index])
	}
}

any_due_locked :: proc(service: ^Service) -> bool {
	for index in 0 ..< FOLLOWERS {
		if due_locked(&service.slots[index]) {
			return true
		}
	}
	return false
}

due_locked :: proc(slot: ^Slot) -> bool {
	if !slot.wanted || slot.failed || slot.request_path == "" {
		return false
	}
	frame := preview_policy.frame_index(slot.cover.source_time, slot.cover.fps)
	return !slot.valid || !slot.opened || slot.open_source != slot.cover.source ||
		slot.open_path != slot.request_path || slot.presented_frame != frame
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
	gen := slot.gen
	back := 1 - slot.front
	reopen := !slot.opened || slot.open_source != cover.source ||
		slot.open_path != slot.request_path || slot.width <= 0
	path := reopen && slot.request_path != "" ? strings.clone(slot.request_path) : ""
	service.stat_requests += 1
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
		slot.presented_frame = preview_policy.frame_index(cover.source_time, cover.fps)
		slot.valid = true
		slot.failed = false
		service.stat_reads += 1
		sync.unlock(&service.mutex)
		return true
	}
	sync.unlock(&service.mutex)
	return false
}

mark_failed :: proc(service: ^Service, slot: ^Slot, track: int) {
	sync.lock(&service.mutex)
	slot.failed = true
	slot.valid = false
	service.stat_errors += 1
	if !service.has_error {
		service.has_error = true
		service.error_track = track
	}
	sync.unlock(&service.mutex)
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
	// the renderer may still be sampling this frame.
	if slot.textures[0] == nil || slot.width != info.out_w || slot.height != info.out_h {
		close_frames(service, slot)
		keys := alloc_keys(service, 2)
		for index in 0 ..< 2 {
			texture := service.hooks.texture_create(info.out_w, info.out_h)
			if texture == nil {
				close_frames(service, slot)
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
	service.stat_opens += 1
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

close_frames :: proc(service: ^Service, slot: ^Slot) {
	for index in 0 ..< 2 {
		if slot.textures[index] != nil && service.hooks.texture_destroy != nil {
			service.hooks.texture_destroy(slot.textures[index], slot.keys[index])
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
