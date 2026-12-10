package composite

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"

import "base:runtime"

import "../frame_budget"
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

// A pin keeps a presented texture alive, and out of the worker's write target,
// until the UI is done sampling it. `layer` and `unpin` are UI-thread calls; the
// worker only reads the table under the mutex, so no pin lock is ever held
// across a GPU call. One UI frame pins at most one layer per slot, so the table
// is exactly FOLLOWERS: a leaked pin exhausts it and is reported, instead of
// being absorbed by slack.
PIN_CAPACITY :: FOLLOWERS

// Held textures are pinned textures the worker retired; one entry per distinct
// pinned texture, plus room for entries that were unpinned but not collected.
HELD_CAPACITY :: PIN_CAPACITY + RETIRE_CAPACITY

Hooks :: struct {
	user:            rawptr,
	thread_init:     proc() -> (bool, string),
	thread_shutdown: proc(),
	texture_create:  proc(user: rawptr, width, height: int) -> rawptr,
	texture_destroy: proc(user: rawptr, texture: rawptr, key: u64),
}

// A layer's identity in the pool. A track can hold different clips over time,
// so the track alone cannot name a slot; the clip changes at a cut. `z` is the
// frame stack index and moves when a lower track appears, so it is not part of
// the identity.
Layer_Key :: struct {
	track: int,
	clip:  int,
}

layer_key :: proc(from: scene.Layer) -> Layer_Key {
	return {track = from.track, clip = from.clip}
}

// A layer the editor wants composited, resolved to one output time. `path` is
// borrowed for the call; the service clones it when the slot's source changes.
// `priority` is the decode rank: 0 is nearest the program layer and decodes
// first, so a scarce follower slot goes to the layer a viewer sees first.
Cover :: struct {
	key:         Layer_Key,
	source:      int,
	source_time: f64,
	fps:         f64,
	src_w:       int,
	src_h:       int,
	out_w:       int,
	priority:    int,
	path:        string,
}

// A live claim on one texture. `serial` is unique per claim, so a stale or
// double unpin names no entry and is ignored.
Pin :: struct {
	serial: u64,
}

Pin_Entry :: struct {
	serial:  u64,
	texture: rawptr,
}

// The decoded frame a layer draws, on the decoder's device. `pin` must be
// released with `unpin` once the UI stops sampling `texture`.
Layer :: struct {
	identity: Layer_Key,
	texture:  rawptr,
	key:      u64,
	width:    int,
	height:   int,
	pin:      Pin,
}

Stats :: struct {
	reads:   int,
	live:    int,
	readers: int,
	budget_composite_bytes: int,
	budget_exhausted:       int,
	// Per-slot accounting, indexed like `slots`: how many frames the slot
	// delivered, the decode rank of the layer it currently serves, and the
	// texture bytes it holds in the shared budget.
	serves:            [FOLLOWERS]int,
	priority:          [FOLLOWERS]int,
	slot_budget_bytes: [FOLLOWERS]int,
	// In-flight decodes whose result was discarded because the target moved on.
	cancels: int,
}

Retired :: struct {
	texture:  rawptr,
	key:      u64,
	reserved: int,
}

Slot :: struct {
	// The request, owned by the editing thread.
	wanted:          bool,
	cover:           Cover,
	cover_frame:     int,
	request_path:    string,
	request_w:       int,
	gen:             u64,
	uncovered:       int,
	release_pending: bool,
	attempts:        int,
	retry_in:        int,
	priority:        int,
	serves:          int,
	slot_budget:     int,

	// The decode, owned by the worker thread.
	reader:          media.Source,
	opened:          bool,
	open_path:       string,
	open_source:     int,
	width:           int,
	height:          int,
	textures:        [2]rawptr,
	keys:            [2]u64,
	reserved:        [2]int,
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

	hooks:         Hooks,
	slots:         [FOLLOWERS]Slot,
	next_key:      u64,
	retired:       [RETIRE_CAPACITY]Retired,
	retired_count: int,
	held:          [HELD_CAPACITY]Retired,
	held_count:    int,
	pins:          [PIN_CAPACITY]Pin_Entry,
	next_pin:      u64,
	pin_latched:   bool,

	stat_reads:   int,
	stat_readers: int,
	stat_budget_exhausted: int,
	stat_cancels: int,

	budget:       ^frame_budget.Shared,
	local_budget: frame_budget.Shared,

	error_key: Layer_Key,
	has_error: bool,
}

init :: proc(
	service: ^Service,
	readers: [FOLLOWERS]media.Source,
	hooks: Hooks,
	budget: ^frame_budget.Shared = nil,
) {
	service.hooks = hooks
	if budget != nil {
		service.budget = budget
	} else {
		service.local_budget = frame_budget.shared_init_default()
	}
	for index in 0 ..< FOLLOWERS {
		service.slots[index].reader = readers[index]
		service.slots[index].presented_frame = -1
		service.slots[index].priority = -1
	}
}

// A nil budget means the service's own ledger. Never store &local_budget in
// service.budget: a copied Service would then point at the old copy.
budget_of :: proc(service: ^Service) -> ^frame_budget.Shared {
	if service.budget != nil {
		return service.budget
	}
	return &service.local_budget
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
	stale_pins := 0
	for entry in service.pins {
		if entry.serial != 0 {
			stale_pins += 1
		}
	}
	if stale_pins > 0 || service.held_count > 0 {
		// A pin outlived the UI that owned it. Destroying the texture could be
		// a use-after-free, so report and leak it instead of blocking.
		fmt.eprintf(
			"composite: shutdown with %d unreleased pin(s) and %d held texture(s)\n",
			stale_pins,
			service.held_count,
		)
	}
	// `next_pin` stays monotonic across shutdown so a retained stale token
	// cannot alias a pin issued after re-init.
	service.pins = {}
	service.pin_latched = false
	service.held = {}
	service.held_count = 0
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
	service.error_key = {}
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
			if service.slots[index].wanted && service.slots[index].cover.key == cover.key {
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
		key_changed := slot.cover.key != cover.key
		reader_changed := slot.cover.source != cover.source || path_changed
		retarget := !slot.wanted || key_changed || reader_changed
		resized := !retarget && cover.out_w > 0 && slot.request_w > 0 &&
			preview_policy.width_step(slot.request_w, cover.out_w)
		target := retarget || resized || slot.cover_frame != frame
		if path_changed {
			if slot.request_path != "" {
				delete(slot.request_path)
			}
			slot.request_path = strings.clone(cover.path)
		}
		if retarget || target {
			if retarget {
				// A cut can land on the same frame index. Keep the presented
				// pair when only the key moved; open_slot and retire_frames
				// clear it when the reader or texture pair actually changes.
				if !slot.wanted || reader_changed {
					slot.valid = false
				}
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
		if retarget || resized || slot.request_w <= 0 {
			slot.request_w = cover.out_w
		}
		slot.wanted = true
		slot.cover = cover
		slot.cover.path = ""
		slot.priority = cover.priority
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
			slot.priority = -1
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
			slot.priority = -1
		}
		slot.release_pending = true
		slot.uncovered = 0
		slot.attempts = 0
		slot.retry_in = 0
		slot.failed = false
	}
	service.has_error = false
	service.error_key = {}
	sync.cond_broadcast(&service.cond)
	sync.unlock(&service.mutex)
}

layer :: proc(service: ^Service, key: Layer_Key) -> (layer: Layer, ok: bool) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if !slot.wanted || !slot.valid || slot.cover.key != key {
			continue
		}
		texture := slot.textures[slot.front]
		if texture == nil || slot.width <= 0 || slot.height <= 0 {
			continue
		}
		pin, pinned := pin_locked(service, texture)
		if !pinned {
			// Handing out an unpinned texture would reintroduce the hidden
			// lifetime dependency, so refuse to draw rather than risk it. A
			// leaked pin is the only way to get here; latch it for the UI.
			service.pin_latched = true
			return {}, false
		}
		return {
			identity = key,
			texture  = texture,
			key      = slot.keys[slot.front],
			width    = slot.width,
			height   = slot.height,
			pin      = pin,
		}, true
	}
	return {}, false
}

pin_locked :: proc(service: ^Service, texture: rawptr) -> (Pin, bool) {
	for &entry in service.pins {
		if entry.serial != 0 {
			continue
		}
		service.next_pin += 1
		entry = {serial = service.next_pin, texture = texture}
		return {serial = service.next_pin}, true
	}
	return {}, false
}

// Releases one claim taken by `layer`. UI thread only. A stale or double unpin
// names no live entry and returns false without touching another pin.
unpin :: proc(service: ^Service, pin: Pin) -> bool {
	if pin.serial == 0 {
		return false
	}
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	for &entry in service.pins {
		if entry.serial != pin.serial {
			continue
		}
		entry = {}
		sync.cond_broadcast(&service.cond)
		return true
	}
	return false
}

// True once a `layer` call found no free pin. It latches until shutdown: the
// status path reports a leaked pin even if a later frame recovers.
pin_exhausted :: proc(service: ^Service) -> bool {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	return service.pin_latched
}

pinned_locked :: proc(service: ^Service, texture: rawptr) -> bool {
	if texture == nil {
		return false
	}
	for entry in service.pins {
		if entry.serial != 0 && entry.texture == texture {
			return true
		}
	}
	return false
}

// The layer that could not be decoded and has no GPU frame. The editor reports
// it; preview keeps the frames it has and never falls back to software.
failed :: proc(service: ^Service) -> (key: Layer_Key, ok: bool) {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	return service.error_key, service.has_error
}

// Counters for a measurement window. `readers` is live state, not a counter,
// and is never reset.
reset_stats :: proc(service: ^Service) {
	sync.lock(&service.mutex)
	service.stat_reads = 0
	service.stat_cancels = 0
	for index in 0 ..< FOLLOWERS {
		service.slots[index].serves = 0
	}
	sync.unlock(&service.mutex)
}

stats :: proc(service: ^Service) -> Stats {
	sync.lock(&service.mutex)
	defer sync.unlock(&service.mutex)
	live := 0
	result: Stats
	for slot, index in service.slots {
		if slot.valid {
			live += 1
		}
		result.serves[index] = slot.serves
		result.priority[index] = slot.priority
		result.slot_budget_bytes[index] = slot.slot_budget
	}
	result.reads = service.stat_reads
	result.live = live
	result.readers = service.stat_readers
	result.budget_composite_bytes = frame_budget.shared_usage(budget_of(service), .Composite)
	result.budget_exhausted = sync.atomic_load(&service.stat_budget_exhausted)
	result.cancels = service.stat_cancels
	return result
}

// The decode order for one frame. Rank 0 is the topmost drawable layer: it is
// drawn last and is the most visible, so it always gets a slot. The remaining
// ranks go nearest the program, the layer that blends first with the program.
// `order` receives layer indices up to its length; `visible` is how many
// drawable layers the frame has, so a layer that got no slot can be reported.
scrub_order :: proc(frame: scene.Frame, program_track: int, order: []int) -> (ranked, visible: int) {
	count := clamp(frame.count, 0, scene.MAX_LAYERS)
	start := scene.visible_start(frame, program_track)
	program_z, _ := scene.layer_index_for_track(frame, program_track)
	indices: [scene.MAX_LAYERS]int
	for index := start; index < count; index += 1 {
		if index == program_z {
			continue
		}
		indices[visible] = index
		visible += 1
	}
	if visible == 0 || len(order) == 0 {
		return 0, visible
	}
	order[ranked] = indices[visible - 1]
	ranked += 1
	for index in 0 ..< visible - 1 {
		if ranked >= len(order) {
			break
		}
		order[ranked] = indices[index]
		ranked += 1
	}
	return
}

cover_of :: proc(timeline: ^model.Timeline, stack_layer: scene.Layer) -> (Cover, bool) {
	if stack_layer.source < 0 || stack_layer.source >= len(timeline.sources) {
		return {}, false
	}
	source := timeline.sources[stack_layer.source]
	if source.proxy_path == "" {
		return {}, false
	}
	return {
		key         = layer_key(stack_layer),
		source      = stack_layer.source,
		source_time = stack_layer.source_time,
		fps         = source.fps > 0 ? f64(source.fps) : 30,
		src_w       = source.proxy_w,
		src_h       = source.proxy_h,
		path        = source.proxy_path,
	}, true
}

// The bounded layer list for one output time: the layers above the program
// layer, which the player does not decode. Playback keeps the topmost layers and
// drops the lower one first. `nearest_first` is the scrub policy: the topmost
// drawable layer always gets a slot, the rest go nearest the program, and
// `missing` reports a drawable layer that got no slot.
plan :: proc(
	timeline: ^model.Timeline,
	frame: scene.Frame,
	program_track: int,
	covers: ^[FOLLOWERS]Cover,
	nearest_first := false,
	missing: ^int = nil,
) -> int {
	if timeline == nil || frame.count <= 0 {
		if missing != nil {
			missing^ = 0
		}
		return 0
	}
	count := 0
	if nearest_first {
		order: [scene.MAX_LAYERS]int
		ranked, visible := scrub_order(frame, program_track, order[:FOLLOWERS])
		for index in 0 ..< ranked {
			stack_layer := frame.layers[order[index]]
			if cover, ok := cover_of(timeline, stack_layer); ok {
				cover.priority = count
				covers[count] = cover
				count += 1
			}
		}
		if missing != nil {
			missing^ = visible - count
		}
		return count
	}
	program_z, _ := scene.layer_index_for_track(frame, program_track)
	for index := frame.count - 1; index > program_z && count < FOLLOWERS; index -= 1 {
		stack_layer := frame.layers[index]
		if stack_layer.track == program_track {
			continue
		}
		if cover, ok := cover_of(timeline, stack_layer); ok {
			cover.priority = count
			covers[count] = cover
			count += 1
		}
	}
	if missing != nil {
		missing^ = 0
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
	order: [FOLLOWERS]int
	sync.lock(&service.mutex)
	for index in 0 ..< FOLLOWERS {
		order[index] = index
	}
	for i in 1 ..< FOLLOWERS {
		value := order[i]
		j := i
		for j > 0 && rank_before(service.slots[value].priority, service.slots[order[j - 1]].priority) {
			order[j] = order[j - 1]
			j -= 1
		}
		order[j] = value
	}
	sync.unlock(&service.mutex)
	for index in order {
		_ = step(service, index)
	}
}

// Lower rank decodes first; an unranked slot (-1) sorts last.
rank_before :: proc(a, b: int) -> bool {
	return (a < 0 ? max(int) : a) < (b < 0 ? max(int) : b)
}

any_pending_locked :: proc(service: ^Service) -> bool {
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if slot.release_pending {
			return true
		}
		// A pinned write target is not pending: the worker sleeps until the
		// UI unpins and broadcasts instead of spinning on a blocked step.
		if due_locked(slot) && !pinned_locked(service, slot.textures[1 - slot.front]) {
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
		slot.open_path != slot.request_path || slot.presented_frame != slot.cover_frame ||
		(slot.request_w > 0 && slot.width != slot.request_w)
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
	request_w := slot.request_w
	gen := slot.gen
	back := 1 - slot.front
	if pinned_locked(service, slot.textures[back]) {
		// Never decode over a texture the UI is sampling; retry once it unpins.
		sync.unlock(&service.mutex)
		return false
	}
	reopen := !slot.opened || slot.open_source != cover.source ||
		slot.open_path != slot.request_path || slot.width <= 0 ||
		(request_w > 0 && slot.width != request_w)
	path := reopen && slot.request_path != "" ? strings.clone(slot.request_path) : ""
	sync.unlock(&service.mutex)
	defer if path != "" {
		delete(path)
	}

	if reopen {
		if !open_slot(service, slot, path, cover, request_w) {
			mark_failed(service, slot, cover.key)
			return false
		}
	}

	texture := slot.textures[back]
	pts, _, ok := read_at(slot, cover.source_time, texture)
	if !ok {
		mark_failed(service, slot, cover.key)
		return false
	}
	sync.lock(&service.mutex)
	if slot.gen == gen && slot.wanted && slot.cover.key == cover.key {
		slot.front = back
		slot.presented = f64(pts) / 1e7
		slot.presented_frame = cover_frame
		slot.valid = true
		slot.failed = false
		slot.attempts = 0
		slot.retry_in = 0
		slot.serves += 1
		service.stat_reads += 1
		refresh_error_locked(service)
		sync.unlock(&service.mutex)
		return true
	}
	service.stat_cancels += 1
	sync.unlock(&service.mutex)
	return false
}

// Reports the layer while retries remain and latches only the frame that keeps
// failing. The previous texture stays drawable through a transient failure.
mark_failed :: proc(service: ^Service, slot: ^Slot, key: Layer_Key) {
	sync.lock(&service.mutex)
	slot.attempts += 1
	service.has_error = true
	service.error_key = key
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
	service.error_key = {}
	for index in 0 ..< FOLLOWERS {
		slot := &service.slots[index]
		if slot.failed || slot.attempts > 0 {
			service.has_error = true
			service.error_key = slot.cover.key
			return
		}
	}
}

open_slot :: proc(service: ^Service, slot: ^Slot, path: string, cover: Cover, requested: int) -> bool {
	close_reader(service, slot)
	if path == "" || slot.reader.open == nil || slot.reader.read_at_texture == nil {
		return false
	}
	width := requested
	if width <= 0 {
		width = preview_policy.width_for(cover.src_w, cover.src_h, 0)
	}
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
		bytes := info.out_w * info.out_h * size_of(u32)
		for index in 0 ..< 2 {
			if !frame_budget.shared_reserve(budget_of(service), .Composite, bytes).admitted {
				sync.atomic_add(&service.stat_budget_exhausted, 1)
				retire_frames(service, slot)
				media.close_source(&slot.reader)
				return false
			}
			texture := service.hooks.texture_create(service.hooks.user, info.out_w, info.out_h)
			if texture == nil {
				frame_budget.shared_release(budget_of(service), .Composite, bytes)
				retire_frames(service, slot)
				media.close_source(&slot.reader)
				return false
			}
			slot.textures[index] = texture
			slot.keys[index] = keys + u64(index)
			slot.reserved[index] = bytes
		}
	}
	slot.opened = true
	slot.open_path = strings.clone(path)
	slot.open_source = cover.source
	slot.presented_frame = -1
	slot.valid = false
	slot.failed = false
	sync.lock(&service.mutex)
	slot.width = info.out_w
	slot.height = info.out_h
	slot.slot_budget = slot.reserved[0] + slot.reserved[1]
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
		entry := Retired{texture = texture, key = slot.keys[index], reserved = slot.reserved[index]}
		if pinned_locked(service, texture) {
			// The pin owns the texture now; hold it until a collect runs after
			// the unpin. Held entries do not consume retire capacity.
			if service.held_count < len(service.held) {
				service.held[service.held_count] = entry
				service.held_count += 1
			} else {
				fmt.eprintln("composite: pinned retire overflow; leaking a texture")
			}
		} else {
			for service.retired_count >= RETIRE_CAPACITY &&
			   !bool(sync.atomic_load(&service.stop)) {
				sync.cond_wait(&service.cond, &service.mutex)
			}
			if service.retired_count < RETIRE_CAPACITY {
				service.retired[service.retired_count] = entry
				service.retired_count += 1
			} else {
				// Shutdown with a full queue: the UI can no longer collect, so
				// leak loudly rather than deadlock the worker.
				fmt.eprintln("composite: retire queue full at shutdown; leaking a texture")
			}
		}
		slot.textures[index] = nil
		slot.keys[index] = 0
		slot.reserved[index] = 0
	}
	slot.width = 0
	slot.height = 0
	slot.slot_budget = 0
	slot.front = 0
	slot.valid = false
	sync.unlock(&service.mutex)
}

// Frees the queued textures on the thread that owns the raster. A pinned entry
// stays held and is destroyed by a later collect after its unpin.
collect_retired :: proc(service: ^Service) {
	batch: [HELD_CAPACITY + RETIRE_CAPACITY]Retired
	count := 0
	sync.lock(&service.mutex)
	for index in 0 ..< service.retired_count {
		collect_add(batch[:], &count, service.retired[index])
	}
	service.retired = {}
	service.retired_count = 0
	kept := 0
	for index in 0 ..< service.held_count {
		entry := service.held[index]
		if pinned_locked(service, entry.texture) {
			service.held[kept] = entry
			kept += 1
			continue
		}
		collect_add(batch[:], &count, entry)
	}
	service.held_count = kept
	sync.cond_broadcast(&service.cond)
	sync.unlock(&service.mutex)
	for index in 0 ..< count {
		if service.hooks.texture_destroy != nil {
			service.hooks.texture_destroy(service.hooks.user, batch[index].texture, batch[index].key)
		}
		if batch[index].reserved > 0 {
			frame_budget.shared_release(budget_of(service), .Composite, batch[index].reserved)
		}
	}
}

// Bounded by construction, but a guard keeps a bookkeeping bug a loud leak
// instead of a stack overwrite.
collect_add :: proc(batch: []Retired, count: ^int, entry: Retired) {
	if count^ >= len(batch) {
		fmt.eprintln("composite: collect overflow; leaking a texture")
		return
	}
	batch[count^] = entry
	count^ += 1
}

destroy_frames :: proc(service: ^Service, slot: ^Slot) {
	pending: [2]Retired
	count := 0
	sync.lock(&service.mutex)
	for index in 0 ..< 2 {
		texture := slot.textures[index]
		if texture == nil {
			continue
		}
		if pinned_locked(service, texture) {
			// Shutdown is the last owner; a live pin here is a bug, not a
			// reason to free something the UI may still sample. `shutdown`
			// reports it once after this pass.
		} else {
			pending[count] = {texture = texture, key = slot.keys[index], reserved = slot.reserved[index]}
			count += 1
		}
		slot.textures[index] = nil
		slot.keys[index] = 0
		slot.reserved[index] = 0
	}
	sync.unlock(&service.mutex)
	for index in 0 ..< count {
		if service.hooks.texture_destroy != nil {
			service.hooks.texture_destroy(service.hooks.user, pending[index].texture, pending[index].key)
		}
		if pending[index].reserved > 0 {
			frame_budget.shared_release(budget_of(service), .Composite, pending[index].reserved)
		}
	}
	slot.width = 0
	slot.height = 0
	slot.slot_budget = 0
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
