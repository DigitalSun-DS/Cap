package scrub_bench

import "core:fmt"
import "core:slice"
import "core:thread"
import "core:time"

import "../harness"
import "../preview_policy"
import "../scrub"

SUITE_PATH :: "src/scrub_bench"

REGION_FRACTIONS := [5]f64{0.02, 0.17, 0.5, 0.83, 0.98}

// A drag sample at or above this latency is a retention miss (a seek and a
// window refill) rather than a hit. The backward distribution is bimodal, so
// the miss count and mean make p95 readable as "one miss" instead of a
// regression.
MISS_MS :: 50.0

// A source whose first PTS is not zero (for example a stream starting on
// frame 5) still warms up: the first decodable frame is accepted when it is
// within this many frames of the requested start.
WARMUP_TOLERANCE_FRAMES :: 60

Direction :: enum u8 {
	Forward,
	Backward,
}

// How a request relates to the one before it. A drag step of at most
// `step_frames` is a small move; a region seek or retarget is a jump. Warmup and
// the anchor after a nonzero start PTS are their own class so the jump
// percentiles only hold real seeks.
Request_Class :: enum u8 {
	Forward_Small,
	Backward_Small,
	Jump,
	Warmup,
}

classify :: proc(previous_frame, current_frame, step_frames: int) -> Request_Class {
	delta := current_frame - previous_frame
	if step_frames > 0 {
		if delta > 0 && delta <= step_frames {
			return .Forward_Small
		}
		if delta < 0 && -delta <= step_frames {
			return .Backward_Small
		}
	}
	return .Jump
}

// How a request is classified regardless of the previous frame.
Request_Kind :: enum u8 {
	Auto,
	Jump,
	Warmup,
}

CLASS_PREFIX := [Request_Class]string {
	.Forward_Small  = "fwd_small",
	.Backward_Small = "back_small",
	.Jump           = "jump",
	.Warmup         = "warmup",
}

// Derived from the enum-indexed tables so a new class or field cannot leave a
// stale count behind.
CLASS_COUNT :: len(CLASS_PREFIX)

// One class's per-request latency samples and the sum of what its requests cost.
Class_Stats :: struct {
	count:         int,
	latency_ms:    [dynamic]f64,
	misses:        int,
	frames:        int,
	reader_seeks:  int,
	retain_serves: int,
	retain_misses: int,
	retain_miss_first_gop:   int,
	retain_miss_gop_evicted: int,
	retain_miss_unknown_gop: int,
	retain_miss_gop_held:    int,
	restarts:      int,
	seek_ns:       i64,
	read_ns:       i64,
	copy_ns:       i64,
	lock_ns:       i64,
	blit_ns:       i64,
	gpu_ns:        i64,
	serve_copy_ns: i64,
	push_copy_ns:  i64,
}

// The cumulative counters one request can move. `session_generation` counts
// decoder opens and is monotonic; a change across a request means the
// reader-owned counters restarted.
Snapshot :: struct {
	reader_seeks:       int,
	decoded_frames:     int,
	retain_serves:      int,
	retain_misses:      int,
	retain_miss_first_gop:   int,
	retain_miss_gop_evicted: int,
	retain_miss_unknown_gop: int,
	retain_miss_gop_held:    int,
	completed:          int,
	session_generation: int,
	seek_ns:            i64,
	read_ns:            i64,
	copy_ns:            i64,
	lock_ns:            i64,
	blit_ns:            i64,
	gpu_ns:             i64,
	serve_copy_ns:      i64,
	push_copy_ns:       i64,
}

snapshot :: proc(service: ^scrub.Service) -> Snapshot {
	stats := scrub.stats(service)
	return {
		reader_seeks = stats.reader_seeks,
		decoded_frames = stats.decoded_frames,
		retain_serves = stats.retain_serves,
		retain_misses = stats.retain_misses,
		retain_miss_first_gop = stats.retain_miss_first_gop,
		retain_miss_gop_evicted = stats.retain_miss_gop_evicted,
		retain_miss_unknown_gop = stats.retain_miss_unknown_gop,
		retain_miss_gop_held = stats.retain_miss_gop_held,
		completed = stats.completed,
		session_generation = stats.restarts,
		seek_ns = stats.seek_ns,
		read_ns = stats.read_ns,
		copy_ns = stats.retain_copy_ns,
		lock_ns = stats.retain_lock_ns,
		blit_ns = stats.blit_ns,
		gpu_ns = stats.retain_gpu_ns,
		serve_copy_ns = stats.retain_serve_copy_ns,
		push_copy_ns = stats.retain_push_copy_ns,
	}
}

delta :: proc(current, previous: $T) -> T {
	return current >= previous ? current - previous : current
}

// A reader reopen restarts its counters. The generation change is the signal;
// the delta then counts only the new session, so the undercount shows up in
// counter_resets instead of hiding in a negative.
reset_delta :: proc(current, previous: $T, reset: bool) -> T {
	return reset ? current : delta(current, previous)
}

COUNTER_WAIT :: 2 * time.Second

Instrument :: struct {
	step_frames:    int,
	previous_frame: int,
	has_previous:   bool,
	issued:         int,
	counter_lag:    int,
	counter_resets: int,
	classes:        [CLASS_COUNT]Class_Stats,
	// Metric names must outlive the call that records them (harness keeps the
	// slice), so they live in static storage for the run.
	metric_names:   [CLASS_COUNT][METRIC_FIELD_COUNT][48]u8,
}

// finish_step publishes the reader counters after the take; wait for this
// request's completion so the after-snapshot cannot attribute them to the next.
wait_completed :: proc(service: ^scrub.Service, target: int) -> bool {
	started := time.tick_now()
	for scrub.stats(service).completed < target {
		if time.tick_since(started) >= COUNTER_WAIT {
			return false
		}
		thread.yield()
	}
	return true
}

record_request :: proc(
	inst: ^Instrument,
	service: ^scrub.Service,
	frame: int,
	kind: Request_Kind,
	latency_ms: f64,
	before: Snapshot,
) {
	if !wait_completed(service, inst.issued) {
		inst.counter_lag += 1
	}
	after := snapshot(service)
	reset := after.session_generation != before.session_generation
	if reset {
		inst.counter_resets += 1
	}
	class := Request_Class.Jump
	switch kind {
	case .Jump:
		class = .Jump
	case .Warmup:
		class = .Warmup
	case .Auto:
		if inst.has_previous {
			class = classify(inst.previous_frame, frame, inst.step_frames)
		}
	}
	stats := &inst.classes[int(class)]
	stats.count += 1
	append(&stats.latency_ms, latency_ms)
	if latency_ms >= MISS_MS {
		stats.misses += 1
	}
	stats.frames += reset_delta(after.decoded_frames, before.decoded_frames, reset)
	stats.reader_seeks += reset_delta(after.reader_seeks, before.reader_seeks, reset)
	stats.retain_serves += reset_delta(after.retain_serves, before.retain_serves, reset)
	stats.retain_misses += reset_delta(after.retain_misses, before.retain_misses, reset)
	stats.retain_miss_first_gop += reset_delta(after.retain_miss_first_gop, before.retain_miss_first_gop, reset)
	stats.retain_miss_gop_evicted += reset_delta(after.retain_miss_gop_evicted, before.retain_miss_gop_evicted, reset)
	stats.retain_miss_unknown_gop += reset_delta(after.retain_miss_unknown_gop, before.retain_miss_unknown_gop, reset)
	stats.retain_miss_gop_held += reset_delta(after.retain_miss_gop_held, before.retain_miss_gop_held, reset)
	stats.restarts += delta(after.session_generation, before.session_generation)
	stats.seek_ns += reset_delta(after.seek_ns, before.seek_ns, reset)
	stats.read_ns += reset_delta(after.read_ns, before.read_ns, reset)
	stats.copy_ns += reset_delta(after.copy_ns, before.copy_ns, reset)
	stats.lock_ns += reset_delta(after.lock_ns, before.lock_ns, reset)
	stats.blit_ns += reset_delta(after.blit_ns, before.blit_ns, reset)
	stats.gpu_ns += reset_delta(after.gpu_ns, before.gpu_ns, reset)
	stats.serve_copy_ns += reset_delta(after.serve_copy_ns, before.serve_copy_ns, reset)
	stats.push_copy_ns += reset_delta(after.push_copy_ns, before.push_copy_ns, reset)
	inst.previous_frame = frame
	inst.has_previous = true
}

Metric_Field :: enum u8 {
	Count,
	P50_Ms,
	P95_Ms,
	P99_Ms,
	Max_Ms,
	Misses,
	Frames,
	Reader_Seeks,
	Retain_Serves,
	Retain_Misses,
	Retain_Miss_First_Gop,
	Retain_Miss_Gop_Evicted,
	Retain_Miss_Unknown_Gop,
	Retain_Miss_Gop_Held,
	Seek_Ms,
	Copy_Ms,
	Read_Ms,
	Lock_Ms,
	Blit_Ms,
	Restarts,
	Gpu_Ms,
	Wait_Ms,
	Serve_Copy_Ms,
	Push_Copy_Ms,
}

METRIC_SUFFIX := [Metric_Field]string {
	.Count         = "_count",
	.P50_Ms        = "_p50_ms",
	.P95_Ms        = "_p95_ms",
	.P99_Ms        = "_p99_ms",
	.Max_Ms        = "_max_ms",
	.Misses        = "_misses",
	.Frames        = "_frames",
	.Reader_Seeks  = "_reader_seeks",
	.Retain_Serves = "_retain_serves",
	.Retain_Misses = "_retain_misses",
	.Retain_Miss_First_Gop   = "_retain_miss_first_gop",
	.Retain_Miss_Gop_Evicted = "_retain_miss_gop_evicted",
	.Retain_Miss_Unknown_Gop = "_retain_miss_unknown_gop",
	.Retain_Miss_Gop_Held = "_retain_miss_gop_held",
	.Seek_Ms       = "_seek_ms",
	.Copy_Ms       = "_copy_ms",
	.Read_Ms       = "_read_ms",
	.Lock_Ms       = "_lock_ms",
	.Blit_Ms       = "_blit_ms",
	.Restarts      = "_restarts",
	.Gpu_Ms        = "_gpu_ms",
	.Wait_Ms       = "_copy_wait_ms",
	.Serve_Copy_Ms = "_serve_copy_ms",
	.Push_Copy_Ms  = "_push_copy_ms",
}

METRIC_FIELD_COUNT :: len(METRIC_SUFFIX)

metric_name :: proc(inst: ^Instrument, class: Request_Class, field: Metric_Field) -> string {
	buf := &inst.metric_names[int(class)][int(field)]
	return fmt.bprintf(buf[:], "%s%s", CLASS_PREFIX[class], METRIC_SUFFIX[field])
}

emit_class :: proc(inst: ^Instrument, class: Request_Class, stats: ^Class_Stats) {
	slice.sort(stats.latency_ms[:])
	p50 := percentile(stats.latency_ms[:], 0.5)
	p95 := percentile(stats.latency_ms[:], 0.95)
	p99 := percentile(stats.latency_ms[:], 0.99)
	max_ms := 0.0
	if len(stats.latency_ms) > 0 {
		max_ms = stats.latency_ms[len(stats.latency_ms) - 1]
	}
	harness.test_metric(metric_name(inst, class, .Count), f64(stats.count))
	harness.test_metric(metric_name(inst, class, .P50_Ms), p50)
	harness.test_metric(metric_name(inst, class, .P95_Ms), p95)
	harness.test_metric(metric_name(inst, class, .P99_Ms), p99)
	harness.test_metric(metric_name(inst, class, .Max_Ms), max_ms)
	harness.test_metric(metric_name(inst, class, .Misses), f64(stats.misses))
	harness.test_metric(metric_name(inst, class, .Frames), f64(stats.frames))
	harness.test_metric(metric_name(inst, class, .Reader_Seeks), f64(stats.reader_seeks))
	harness.test_metric(metric_name(inst, class, .Retain_Serves), f64(stats.retain_serves))
	harness.test_metric(metric_name(inst, class, .Retain_Misses), f64(stats.retain_misses))
	harness.test_metric(metric_name(inst, class, .Retain_Miss_First_Gop), f64(stats.retain_miss_first_gop))
	harness.test_metric(metric_name(inst, class, .Retain_Miss_Gop_Evicted), f64(stats.retain_miss_gop_evicted))
	harness.test_metric(metric_name(inst, class, .Retain_Miss_Unknown_Gop), f64(stats.retain_miss_unknown_gop))
	harness.test_metric(metric_name(inst, class, .Retain_Miss_Gop_Held), f64(stats.retain_miss_gop_held))
	harness.test_metric(metric_name(inst, class, .Seek_Ms), f64(stats.seek_ns) / 1e6)
	harness.test_metric(metric_name(inst, class, .Copy_Ms), f64(stats.copy_ns) / 1e6)
	harness.test_metric(metric_name(inst, class, .Read_Ms), f64(stats.read_ns) / 1e6)
	harness.test_metric(metric_name(inst, class, .Lock_Ms), f64(stats.lock_ns) / 1e6)
	harness.test_metric(metric_name(inst, class, .Blit_Ms), f64(stats.blit_ns) / 1e6)
	harness.test_metric(metric_name(inst, class, .Restarts), f64(stats.restarts))
	gpu_ms := f64(stats.gpu_ns) / 1e6
	copy_ms := f64(stats.copy_ns) / 1e6
	wait_ms := max(copy_ms - gpu_ms, 0)
	harness.test_metric(metric_name(inst, class, .Gpu_Ms), gpu_ms)
	harness.test_metric(metric_name(inst, class, .Wait_Ms), wait_ms)
	harness.test_metric(metric_name(inst, class, .Serve_Copy_Ms), f64(stats.serve_copy_ns) / 1e6)
	harness.test_metric(metric_name(inst, class, .Push_Copy_Ms), f64(stats.push_copy_ns) / 1e6)
	fmt.printf(
		"scrub-benchmark class=%s count=%d p50Ms=%.2f p95Ms=%.2f p99Ms=%.2f maxMs=%.1f misses=%d frames=%d readerSeeks=%d retainServes=%d retainMisses=%d retainMissFirstGop=%d retainMissGopEvicted=%d retainMissUnknownGop=%d retainMissHeldFrames=%d seekMs=%.1f readMs=%.1f copyMs=%.1f gpuMs=%.1f copyWaitMs=%.1f serveCopyMs=%.1f pushCopyMs=%.1f lockMs=%.1f blitMs=%.1f restarts=%d\n",
		CLASS_PREFIX[class],
		stats.count,
		p50,
		p95,
		p99,
		max_ms,
		stats.misses,
		stats.frames,
		stats.reader_seeks,
		stats.retain_serves,
		stats.retain_misses,
		stats.retain_miss_first_gop,
		stats.retain_miss_gop_evicted,
		stats.retain_miss_unknown_gop,
		stats.retain_miss_gop_held,
		f64(stats.seek_ns) / 1e6,
		f64(stats.read_ns) / 1e6,
		copy_ms,
		gpu_ms,
		wait_ms,
		f64(stats.serve_copy_ns) / 1e6,
		f64(stats.push_copy_ns) / 1e6,
		f64(stats.lock_ns) / 1e6,
		f64(stats.blit_ns) / 1e6,
		stats.restarts,
	)
}

percentile :: proc(values: []f64, fraction: f64) -> f64 {
	if len(values) == 0 {
		return 0
	}
	index := int(fraction * f64(len(values) - 1) + 0.5)
	return values[clamp(index, 0, len(values) - 1)]
}

drag_frames :: proc(steps, step_frames: int) -> int {
	return steps * step_frames
}

expected_requests :: proc(steps: int) -> int {
	return len(REGION_FRACTIONS) * (steps + 1) + 1
}

drag_fits :: proc(last_frame, frames: int) -> bool {
	return frames <= last_frame
}

region_start :: proc(last_frame, frames: int, fraction: f64) -> int {
	return min(int(f64(last_frame) * fraction), last_frame - frames)
}

// Where a region's drag begins. A backward drag needs `frames` of room below it.
region_origin :: proc(last_frame, frames: int, fraction: f64, direction: Direction) -> int {
	start := region_start(last_frame, frames, fraction)
	if direction == .Backward {
		return max(start, frames)
	}
	return start
}

drag_frame :: proc(start, step, step_frames: int, direction: Direction) -> int {
	delta := step * step_frames
	return direction == .Backward ? start - delta : start + delta
}

direction_name :: proc(direction: Direction) -> string {
	return direction == .Backward ? "backward" : "forward"
}

policy_direction :: proc(direction: Direction) -> preview_policy.Scrub_Direction {
	return direction == .Backward ? .Backward : .Forward
}

// Pace_Schedule spaces bench requests at a pointer's display cadence. Slot `i`
// is due at `start_ns + i*interval_ns`; when the worker falls behind, the newest
// due slot wins and the older ones are coalesced away so a slow frame never
// leaves a backlog of stale requests. interval_ns <= 0 keeps the back-to-back
// behavior.
Pace_Schedule :: struct {
	interval_ns: i64,
	start_ns:    i64,
	next:        int,
}

Pace_Decision :: struct {
	slot:    int,
	wait_ns: i64,
	skipped: int,
}

// pace_decide picks the slot to issue at `now_ns` among `total` slots, injecting
// time so the schedule is testable without a clock. ok is false once every slot
// has been issued.
pace_decide :: proc(schedule: ^Pace_Schedule, now_ns: i64, total: int) -> (decision: Pace_Decision, ok: bool) {
	if schedule.next >= total {
		return {}, false
	}
	if schedule.interval_ns <= 0 {
		decision.slot = schedule.next
		schedule.next += 1
		return decision, true
	}
	elapsed := now_ns - schedule.start_ns
	due := elapsed <= 0 ? 0 : int(elapsed / schedule.interval_ns)
	newest := clamp(due, schedule.next, total - 1)
	decision.slot = newest
	decision.skipped = newest - schedule.next
	if newest == schedule.next && due < schedule.next {
		decision.wait_ns = schedule.start_ns + i64(newest) * schedule.interval_ns - now_ns
	}
	schedule.next = newest + 1
	return decision, true
}

frame_ready :: proc(requested, ready, tolerance: int) -> bool {
	return ready >= requested && ready <= requested + max(tolerance, 0)
}

Frame_Size :: struct {
	width:  int,
	height: int,
}

output_height :: proc(width, src_w, src_h: int) -> int {
	if width <= 0 || src_w <= 0 || src_h <= 0 {
		return 0
	}
	return max(((width * src_h) / src_w) &~ 1, 2)
}

output_size :: proc(measured: Frame_Size, out_w, src_w, src_h: int) -> Frame_Size {
	if measured.width > 0 && measured.height > 0 {
		return measured
	}
	return {out_w, output_height(out_w, src_w, src_h)}
}

backend_name :: proc(stats: scrub.Stats) -> string {
	if stats.has_session {
		return stats.hardware ? "mf" : "ffmpeg"
	}
	if stats.has_backend {
		return stats.last_hardware ? "mf" : "ffmpeg"
	}
	return "none"
}

wait_frame :: proc(
	service: ^scrub.Service,
	path: string,
	frame: int,
	fps: f64,
	last_frame: int,
	out_w: int,
	tolerance := 1,
	direction: preview_policy.Scrub_Direction = .None,
	inst: ^Instrument = nil,
	kind: Request_Kind = .Auto,
) -> (
	milliseconds: f64,
	size: Frame_Size,
	ready_frame: int,
	ok: bool,
) {
	started := time.now()
	expected := f64(frame) / fps
	request_at := min(expected + 0.5 / fps, f64(last_frame) / fps)
	before: Snapshot
	if inst != nil {
		before = snapshot(service)
		inst.issued += 1
	}
	scrub.request(service, 0, path, request_at, fps, out_w, direction)
	deadline := time.now()
	for time.since(deadline) < 20 * time.Second {
		if !scrub.wait(service, 20 * time.Second) {
			break
		}
		taken, source, ready_at, ready := scrub.take(service)
		// MF may return the first sample after the target; one frame of overshoot
		// is still that seek. Warmup widens the tolerance for a nonzero start PTS.
		actual := preview_policy.frame_index(ready_at, fps)
		if ready && source == 0 && frame_ready(frame, actual, tolerance) {
			elapsed := time.duration_milliseconds(time.since(started))
			size = {taken.width, taken.height}
			scrub.release(service)
			if inst != nil {
				record_request(inst, service, frame, kind, elapsed, before)
			}
			return elapsed, size, actual, true
		}
		scrub.release(service)
	}
	fmt.eprintln("bench_wait_frame missed", frame, "at", expected)
	return 0, {}, 0, false
}

run :: proc(
	service: ^scrub.Service,
	path: string,
	duration: f64,
	width: int,
	height: int,
	fps: f64,
	last_frame: int,
	out_w: int,
	steps: int,
	step_frames: int,
	direction: Direction,
	pace_ms: f64,
) {
	rate := preview_policy.rate(fps)
	frames := drag_frames(steps, step_frames)
	if !drag_fits(last_frame, frames) {
		harness.test_abort("a %d-frame drag does not fit in this %.2fs source", frames, duration)
		return
	}
	inst := Instrument{step_frames = step_frames}
	defer {
		for &class_stats in inst.classes {
			delete(class_stats.latency_ms)
		}
	}
	_, measured_size, origin, warm := wait_frame(
		service,
		path,
		0,
		rate,
		last_frame,
		out_w,
		WARMUP_TOLERANCE_FRAMES,
		.None,
		&inst,
		.Warmup,
	)
	if !warm {
		harness.test_abort("the first frame did not decode")
		return
	}
	// A nonzero first PTS is the only reason to widen the warmup tolerance.
	// Anchor on that frame and keep every later request strict; a source that
	// starts at zero keeps the exact previous frame numbering.
	base := 0
	if origin > 1 {
		if _, _, _, anchored := wait_frame(service, path, origin, rate, last_frame, out_w, 1, .None, &inst, .Warmup); !anchored {
			harness.test_abort("the first frame did not decode")
			return
		}
		base = origin
	}
	usable_last := last_frame - base
	if !drag_fits(usable_last, frames) {
		harness.test_abort("a %d-frame drag does not fit after the start offset", frames)
		return
	}
	out := output_size(measured_size, out_w, width, height)

	fmt.printf(
		"scrub-benchmark input %dx%d %dfps duration=%.3f steps=%d stepFrames=%d direction=%s outW=%d outH=%d paceMs=%.2f\n",
		width,
		height,
		int(rate),
		duration,
		steps,
		step_frames,
		direction_name(direction),
		out.width,
		out.height,
		pace_ms,
	)

	pace_ns := i64(pace_ms * f64(time.Millisecond))
	coalesced := 0
	drag: [dynamic]f64
	defer delete(drag)
	seek_times: [len(REGION_FRACTIONS)]f64
	max_seek := 0.0
	for fraction, region_index in REGION_FRACTIONS {
		start := region_origin(usable_last, frames, fraction, direction) + base
		seek_ms, _, _, seek_ok := wait_frame(service, path, start, rate, last_frame, out_w, 1, .None, &inst, .Jump)
		if !seek_ok {
			harness.test_abort("a region seek did not decode")
			return
		}
		seek_times[region_index] = seek_ms
		max_seek = max(max_seek, seek_ms)
		region: [dynamic]f64
		defer delete(region)
		origin := time.tick_now()
		schedule := Pace_Schedule {
			interval_ns = pace_ns,
			start_ns    = 0,
		}
		for {
			decision, due := pace_decide(&schedule, i64(time.tick_since(origin)), steps)
			if !due {
				break
			}
			if decision.wait_ns > 0 {
				time.sleep(time.Duration(decision.wait_ns))
			}
			coalesced += decision.skipped
			step := decision.slot + 1
			frame := drag_frame(start, step, step_frames, direction)
			ms, _, _, ready := wait_frame(service, path, frame, rate, last_frame, out_w, 1, policy_direction(direction), &inst)
			if !ready {
				harness.test_abort("drag frame %d (step %d) did not decode", frame, step)
				return
			}
			append(&region, ms)
			append(&drag, ms)
		}
		slice.sort(region[:])
		fmt.printf(
			"scrub-benchmark region at=%.3f seekMs=%.1f medianMs=%.2f p95Ms=%.1f\n",
			f64(start) / rate,
			seek_ms,
			percentile(region[:], 0.5),
			percentile(region[:], 0.95),
		)
	}

	first_seek := seek_times[0]
	slice.sort(seek_times[:])
	seek_median := percentile(seek_times[:], 0.5)
	slice.sort(drag[:])
	drag_max := 0.0
	if len(drag) > 0 {
		drag_max = drag[len(drag) - 1]
	}
	stats := scrub.stats(service)
	backend := backend_name(stats)
	median := percentile(drag[:], 0.5)
	p95 := percentile(drag[:], 0.95)
	required_requests := expected_requests(steps) - coalesced
	_ = harness.test_require(
		stats.requests >= required_requests,
		"the drag issued %d requests, expected at least %d",
		stats.requests,
		required_requests,
	)
	_ = harness.test_require(
		backend != "none",
		"no decoder backend served the drag (requests=%d seeks=%d)",
		stats.requests,
		stats.seeks,
	)
	_ = harness.test_require(
		out.width > 0 && out.height > 0,
		"the drag produced an empty output size %dx%d",
		out.width,
		out.height,
	)
	if direction == .Backward {
		harness.test_metric("bench_backward", 1)
		harness.test_metric("drag_back_p95_ms", p95)
		harness.test_metric("drag_back_p50_ms", percentile(drag[:], 0.5))
		harness.test_metric("drag_back_p99_ms", percentile(drag[:], 0.99))
		harness.test_metric("drag_back_max_ms", drag_max)
		harness.test_metric("seek_back_median_ms", seek_median)
		harness.test_metric("first_seek_back_ms", first_seek)
		harness.test_metric("max_seek_back_ms", max_seek)
		misses := 0
		stall := 0.0
		total := 0.0
		for ms in drag {
			total += ms
			if ms >= MISS_MS {
				misses += 1
				stall += ms
			}
		}
		mean := 0.0
		if len(drag) > 0 {
			mean = total / f64(len(drag))
		}
		harness.test_metric("drag_back_misses", f64(misses))
		harness.test_metric("drag_back_mean_ms", mean)
		harness.test_metric("drag_back_stall_ms", stall)
	} else {
		harness.test_metric("drag_p95_ms", p95)
		harness.test_metric("drag_p50_ms", percentile(drag[:], 0.5))
		harness.test_metric("drag_p99_ms", percentile(drag[:], 0.99))
		harness.test_metric("drag_max_ms", drag_max)
		harness.test_metric("seek_median_ms", seek_median)
		harness.test_metric("first_seek_ms", first_seek)
		harness.test_metric("max_seek_ms", max_seek)
	}
	harness.test_metric("requests", f64(stats.requests))
	harness.test_metric("bench_pace_ms", pace_ms)
	harness.test_metric("bench_coalesced", f64(coalesced))
	harness.test_metric("restarts", f64(stats.restarts))
	harness.test_metric("seeks", f64(stats.seeks))
	harness.test_metric("retained", f64(stats.retained))
	harness.test_metric("retention_failures", f64(stats.retention_failures))
	harness.test_metric("retain_miss_first_gop", f64(stats.retain_miss_first_gop))
	harness.test_metric("retain_miss_gop_evicted", f64(stats.retain_miss_gop_evicted))
	harness.test_metric("retain_miss_unknown_gop", f64(stats.retain_miss_unknown_gop))
	harness.test_metric("retain_miss_gop_held", f64(stats.retain_miss_gop_held))
	harness.test_metric("retain_gpu_ms", f64(stats.retain_gpu_ns) / 1e6)
	harness.test_metric("retain_copy_wait_ms", max(f64(stats.retain_copy_ns-stats.retain_gpu_ns)/1e6, 0))
	harness.test_metric("retain_serve_copy_ms", f64(stats.retain_serve_copy_ns) / 1e6)
	harness.test_metric("retain_push_copy_ms", f64(stats.retain_push_copy_ns) / 1e6)
	harness.test_metric("retain_timing_resolved", f64(stats.retain_timing_resolved))
	harness.test_metric("retain_timing_pending", f64(stats.retain_timing_pending))
	harness.test_metric("retain_timing_dropped", f64(stats.retain_timing_dropped))
	harness.test_metric("retain_timing_disjoint", f64(stats.retain_timing_disjoint))
	harness.test_metric("ring_peak_bytes", f64(stats.ring_bytes))
	harness.test_metric("cache_entries", f64(stats.cache_entries))
	harness.test_metric("cache_bytes", f64(stats.cache_bytes))
	harness.test_metric("cache_peak_bytes", f64(stats.cache_peak_bytes))
	harness.test_metric("scrub_misses", f64(stats.misses))
	harness.test_metric("ui_block_max_ms", stats.ui_block_max_ms)
	harness.test_metric("budget_bytes", f64(stats.budget_bytes))
	harness.test_metric("budget_limit", f64(stats.budget_limit))
	harness.test_metric("budget_trims", f64(stats.budget_trims))
	harness.test_metric("budget_denied", f64(stats.budget_denied))
	harness.test_metric("backend_mf", backend == "mf" ? 1 : 0)
	harness.test_metric("backend_ffmpeg", backend == "ffmpeg" ? 1 : 0)
	harness.test_metric("source_width", f64(width))
	harness.test_metric("source_height", f64(height))
	harness.test_metric("source_fps", fps)
	harness.test_metric("out_width", f64(out.width))
	harness.test_metric("out_height", f64(out.height))
	harness.test_metric("steps", f64(steps))
	harness.test_metric("step_frames", f64(step_frames))
	fmt.printf(
		"scrub-benchmark classes: fwd_small/back_small = a drag step within stepFrames, jump = region seek/retarget, warmup = first decode/anchor; per-class metrics are <class>_<field> with fields count,p50_ms,p95_ms,p99_ms,max_ms,misses,frames,reader_seeks,retain_serves,retain_misses,retain_miss_first_gop,retain_miss_gop_evicted,retain_miss_unknown_gop,retain_miss_gop_held,seek_ms,copy_ms,read_ms,lock_ms,blit_ms,restarts,gpu_ms,copy_wait_ms,serve_copy_ms,push_copy_ms; the retain_miss buckets are mutually exclusive (first_gop = no frame of the GOP was ever retained, gop_evicted = it was retained but the frame is gone, unknown_gop = the keyframe index or a full visited history cannot name it) and sum to retain_misses, retain_miss_gop_held is the summed GOP frames still held at each miss; reader_seeks is the decoder SetCurrentPosition count, not the service source seeks; blit_ms is lock-inclusive CPU submission time, not GPU completion; copy_ms is CPU time inside the retention CopySubresourceRegion calls, gpu_ms is their GPU-timestamp duration, copy_wait_ms is copy_ms-gpu_ms (CPU blocked beyond the copy's own GPU work) and serve_copy_ms/push_copy_ms split it by copy source (retained texture versus decoder surface)\n",
	)
	for class in Request_Class {
		emit_class(&inst, class, &inst.classes[int(class)])
	}
	fmt.printf(
		"scrub-benchmark counters: counter_lag=%d counter_resets=%d (lag = completed did not advance before the snapshot; resets = decoder reopened mid-request, so that request counts only the new session)\n",
		inst.counter_lag,
		inst.counter_resets,
	)
	harness.test_metric("counter_lag", f64(inst.counter_lag))
	harness.test_metric("counter_resets", f64(inst.counter_resets))
	fmt.printf(
		"scrub-benchmark direction=%s dragMedianMs=%.2f dragP95Ms=%.1f requests=%d restarts=%d seeks=%d decoder=%s\n",
		direction_name(direction),
		median,
		p95,
		stats.requests,
		stats.restarts,
		stats.seeks,
		backend,
	)
	harness.test_end()
}
