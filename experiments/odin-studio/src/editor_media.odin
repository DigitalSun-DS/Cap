package main

import "core:c"

import "base:runtime"

import win32 "core:sys/windows"

import "bui"
import "editor_core"
import "editor_state"
import "preview_policy"
import "project_io"
import "proxy_gpu"
import "proxy_gpu/policy"
import "scene"
import "thumbs"

editor_media_ensure :: proc(index: int) -> ^Media {
	for len(editor.media) <= index {
		append(&editor.media, new(Media))
	}
	if index < 0 {
		return nil
	}
	return editor.media[index]
}

media_video_path :: proc(path: string) -> []u8 {
	resolved := path
	wide := win32.utf8_to_utf16(path, context.temp_allocator)
	if len(wide) > 0 {
		short: [1024]u16
		length := win32.GetShortPathNameW(
			cast(win32.LPCWSTR)raw_data(wide),
			cast(win32.LPCWSTR)&short[0],
			len(short),
		)
		if length > 0 && length < len(short) {
			text, err := win32.utf16_to_utf8(short[:length], context.temp_allocator)
			if err == nil && text != "" {
				resolved = text
			}
		}
	}
	src := make([]u8, len(resolved) + 1)
	copy(src, resolved)
	src[len(resolved)] = 0
	return src
}

editor_media_load :: proc(index: int) -> ^Media {
	media := editor_media_ensure(index)
	if media == nil || index < 0 || index >= len(editor.timeline.sources) {
		return nil
	}
	if media.loaded || media.failed {
		return media
	}

	source := &editor.timeline.sources[index]
	src := media_video_path(source.path)
	video := bui.BK_video_new(cstring(raw_data(src)))
	if video == nil {
		delete(src)
		media.failed = true
		return media
	}
	bui.BK_video_pause(video)
	bui.BK_video_set_controls(video, 0)
	bui.BK_video_set_loop(video, 0)
	bui.BK_video_seek(video, 0)

	duration := bui.BK_video_duration(video)
	if duration > 0 {
		source.duration = duration
	}
	width, height: c.int
	if bui.BK_video_size(video, &width, &height) != 0 && width > 0 && height > 0 {
		source.width = int(width)
		source.height = int(height)
	}

	media.video = video
	media.video_src = src
	media.loaded = true
	return media
}

editor_media_attach :: proc(index: int) {
	media := editor_media_load(index)
	if media == nil || media.video == nil {
		editor.video = nil
		if editor.preview != nil && editor.preview_media != -1 {
			bui.BK_node_set_video(editor.preview, nil, 0)
			editor.preview_media = -1
		}
		return
	}
	if editor.preview != nil && editor.preview_media != index {
		editor.preview_media = index
	}
	editor.video = media.video
	editor.active_source = index
}

editor_start_thumbs :: proc(index: int) {
	if index < 0 || index >= len(editor.timeline.sources) {
		return
	}
	source := &editor.timeline.sources[index]
	if source.duration <= 0 || source.path == "" {
		return
	}
	media := editor_media_ensure(index)
	if media == nil || media.thumbs_started {
		return
	}
	media.thumbs_started = true
	thumbs.thumbs_start(&media.filmstrip, source.path, source.duration)
}

editor_active_thumbs :: proc() -> ^thumbs.Thumb_Set {
	if editor.active_source < 0 || editor.active_source >= len(editor.media) {
		return nil
	}
	media := editor.media[editor.active_source]
	if media == nil {
		return nil
	}
	return &media.filmstrip
}

editor_scrub_frame_ready :: proc() -> bool {
	return editor.scrub_shown && editor.scrub_texture != nil && editor.scrub_key != 0
}

scrub_frame_draw :: proc "c" (_: rawptr, node: ^bui.BKNode, r: ^bui.BuiRaster, _: [^]c.int) {
	context = runtime.default_context()
	if !editor_scrub_frame_ready() {
		return
	}
	width := c.int(editor.scrub_frame_w)
	height := c.int(editor.scrub_frame_h)
	if width <= 0 || height <= 0 {
		return
	}
	rect: [4]c.int
	bui.BK_node_rect(node, &rect[0])
	w := f32(rect[2])
	h := f32(rect[3])
	if w <= 0 || h <= 0 {
		return
	}
	spec := player.spec
	src := scene.crop_source_rect(spec.crop, spec.crop_active, int(width), int(height))
	zoom_active := scene.zoom_is_active(spec.zoom)
	if zoom_active {
		pixels := f64(width) * f64(height)
		editor.scrub_zoom_src_min = min(
			editor.scrub_zoom_src_min,
			f64(src[2]) * f64(src[3]) / pixels,
		)
		editor.scrub_zoom_draws += 1
	}

	// The scrub decoder owns the program frame; the composite graph draws it
	// with the same plan as preview so grades and upper layers survive.
	override := Program_Override {
		texture = editor.scrub_texture,
		width   = int(width),
		height  = int(height),
	}
	if player_draw_composed(r, rect, override) {
		stats := player.last_composed
		editor.scrub_composed_frames += 1
		editor.scrub_layers_max = max(editor.scrub_layers_max, stats.layers)
		editor.scrub_composite_draws += u64(stats.composite_draws)
		editor.scrub_effect_draws += u64(stats.effect_draws)
		editor.scrub_program_draws += u64(stats.program_draws)
		editor.scrub_program_effect_draws += u64(stats.program_effect_draws)
		editor.scrub_program_override += u64(stats.program_override)
		return
	}

	editor.scrub_fallbacks += 1
	if !editor.scrub_fallback_shown {
		editor.scrub_fallback_shown = true
		if text := composed_failure_text(player.composed_failure); text != "" {
			set_status(text)
		}
	}
	black := [4]f32{0, 0, 0, 1}
	bui.BUI_raster_fill_rect(r, f32(rect[0]), f32(rect[1]), w, h, &black[0])
	draw_x, draw_y, draw_w, draw_h := preview_policy.contain_rect(
		f32(rect[0]),
		f32(rect[1]),
		w,
		h,
		int(width),
		int(height),
	)
	if draw_w <= 0 || draw_h <= 0 {
		return
	}
	pixmap := bui.BuiPixmap {
		px = cast([^]u32)editor.scrub_texture,
		w = width,
		h = height,
		key = editor.scrub_key,
		format = bui.BUI_PIXMAP_TEXTURE,
	}
	flags := 0
	if !zoom_active && int(draw_w) == int(width) && int(draw_h) == int(height) {
		flags = bui.BUI_IMAGE_NEAREST
	}
	bui.BUI_raster_image(
		r,
		draw_x,
		draw_y,
		draw_w,
		draw_h,
		&pixmap,
		&src[0],
		1,
		c.int(flags),
	)
}

editor_release_scrub_frame :: proc() {
	editor.scrub_texture = nil
	editor.scrub_key = 0
	editor.scrub_frame_w = 0
	editor.scrub_frame_h = 0
	decode_release_frame()
}

editor_attach_scrub_frame :: proc(node: ^bui.BKNode) {
	editor.scrub_frame = node
	scrub_class = bui.BKCustomClass {
		draw = scrub_frame_draw,
		natural_w = 640,
		natural_h = 360,
	}
	_ = bui.BK_custom_set(node, &scrub_class, nil)
}

editor_show_video :: proc() {
	editor_state.scrub_hide(&editor.scrub)
	editor.scrub_fallback_shown = false
	editor_release_scrub_frame()
	if player.initialized {
		player_publish_composite(false)
	}
	if editor.scrub_image != nil {
		bui.BK_node_set_imbuf(editor.scrub_image, nil)
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_NONE)
	}
	if editor.scrub_frame != nil {
		bui.BK_geom_set_manager(editor.scrub_frame, bui.BK_GEOM_NONE)
		bui.BK_node_invalidate(editor.scrub_frame)
	}
	if player.node != nil {
		bui.BK_geom_set_manager(player.node, bui.BK_GEOM_PLACE)
	}
	if editor.preview != nil {
		bui.BK_geom_set_manager(editor.preview, bui.BK_GEOM_PACK)
	}
	if editor.preview_frame != nil {
		bui.BK_node_relayout(editor.preview_frame)
		bui.BK_node_invalidate(editor.preview_frame)
	}
}

editor_scrub_hide_video :: proc() {
	if editor.preview != nil {
		bui.BK_geom_set_manager(editor.preview, bui.BK_GEOM_NONE)
	}
	if player.node != nil {
		bui.BK_geom_set_manager(player.node, bui.BK_GEOM_NONE)
	}
}

editor_show_scrub :: proc() {
	editor_state.scrub_show(&editor.scrub)
	if editor_scrub_frame_ready() {
		editor_scrub_hide_video()
	}
	if editor.scrub_image != nil {
		bui.BK_geom_set_manager(editor.scrub_image, bui.BK_GEOM_PLACE)
	}
	if editor.scrub_frame != nil {
		bui.BK_geom_set_manager(editor.scrub_frame, bui.BK_GEOM_PLACE)
		bui.BK_node_invalidate(editor.scrub_frame)
	}
	if editor.preview_frame != nil {
		bui.BK_node_relayout(editor.preview_frame)
		bui.BK_node_invalidate(editor.preview_frame)
	}
}

editor_scrub_exact_current :: proc(at: f64) -> bool {
	if editor.active_source < 0 || editor.active_source >= len(editor.timeline.sources) {
		return false
	}
	fps := f64(editor.timeline.sources[editor.active_source].fps)
	return editor_state.scrub_accepts_frame(editor.scrub, editor.active_source, at, fps)
}

editor_refresh_thumb :: proc(at: f64) {
	set := editor_active_thumbs()
	if set == nil || !thumbs.thumbs_ready(set) || editor.scrub_image == nil {
		return
	}
	if editor_scrub_exact_current(at) {
		return
	}
	buf: [512]u8
	path, index := thumbs.thumbs_path_at(set, at, buf[:])
	if path == nil || index == editor.last_thumb {
		return
	}
	editor.last_thumb = index
	bui.BK_node_set_image_source(editor.scrub_image, path, bui.BK_FIT_CONTAIN)
}

editor_preview_box :: proc() -> (box_w, box_h: int) {
	if editor.preview_frame != nil {
		rect: [4]c.int
		bui.BK_node_rect(editor.preview_frame, &rect[0])
		box_w, box_h = int(rect[2]), int(rect[3])
	}
	return
}

editor_scrub_width :: proc(src_w, src_h: int) -> int {
	box_w, box_h := editor_preview_box()
	width := preview_policy.scrub_width(src_w, src_h, preview_width_cap, box_w, box_h)
	return preview_policy.zoom_ceiling_width(width, src_w, scene.timeline_max_zoom(&editor.timeline))
}

editor_request_scrub_frame :: proc(direction: preview_policy.Scrub_Direction = .None) {
	frame, ok := scene.frame_at(&editor.timeline, editor.scrub_time)
	if !ok {
		return
	}
	layer, has_layer := editor_preview_layer(frame)
	if !has_layer {
		return
	}
	source := &editor.timeline.sources[layer.source]
	proxy, proxy_w, proxy_h, proxy_ok := player_preview_source(source.path)
	if !proxy_ok {
		player_proxy_unavailable(source.path)
		return
	}
	decode_request(
		layer.source,
		proxy,
		layer.source_time,
		f64(source.fps),
		editor_scrub_width(proxy_w, proxy_h),
		direction,
	)
}

editor_ensure_proxy :: proc(index: int) {
	if index < 0 || index >= len(editor.timeline.sources) {
		return
	}
	source := &editor.timeline.sources[index]
	if source.path == "" || source.width <= 0 || source.height <= 0 {
		return
	}
	wanted_w := preview_policy.proxy_width(
		source.width,
		source.height,
		scene.timeline_max_zoom(&editor.timeline),
	)
	if source.proxy_path != "" && source.proxy_w >= wanted_w {
		return
	}
	switch project_io.proxy_decision(
		source.path,
		wanted_w,
		policy.proxy_encoder_name(proxy_gpu.configured_encoder()),
	) {
	case .Ready:
		stamp, stamp_ok := project_io.read_proxy_stamp(source.path)
		if !stamp_ok || stamp.proxy_width <= 0 {
			return
		}
		expected := project_io.proxy_path(source.path, context.temp_allocator)
		defer delete(expected, context.temp_allocator)
		expected_h := preview_policy.proxy_height(source.width, source.height, stamp.proxy_width)
		if source.proxy_path != expected || source.proxy_w != stamp.proxy_width ||
		   source.proxy_h != expected_h {
			if source.proxy_path != "" {
				delete(source.proxy_path)
			}
			source.proxy_path = project_io.proxy_path(source.path)
			source.proxy_w = stamp.proxy_width
			source.proxy_h = expected_h
		}
	case .Missing, .Stale:
		if source.proxy_path != "" {
			delete(source.proxy_path)
			source.proxy_path = ""
			source.proxy_w = 0
			source.proxy_h = 0
			decode_invalidate()
			if editor.transport.playing {
				return
			}
		}
		if proxy_job_active() {
			return
		}
		if proxy_failure_latched(source.path) {
			return
		}
		proxy := project_io.proxy_path(source.path)
		defer delete(proxy)
		staging := project_io.proxy_staging_path(source.path)
		defer delete(staging)
		if !proxy_job_begin(
			source.path,
			proxy,
			staging,
			wanted_w,
			preview_policy.proxy_height(source.width, source.height, wanted_w),
			0,
			0,
			0,
			index,
		) {
			proxy_latch_failure(source.path)
		}
	}
}

editor_set_active_source :: proc(index: int) {
	if index < 0 || index >= len(editor.timeline.sources) {
		return
	}
	media := editor_media_load(index)
	if media == nil {
		return
	}
	if editor.active_source != index {
		editor.last_thumb = -1
		editor.last_seek = {}
		editor_state.scrub_reset_exact(&editor.scrub)
	}
	editor.active_source = index
	editor_media_attach(index)
	editor_start_thumbs(index)
	editor.waiting_duration = editor_core.waits_for_duration(editor.timeline.sources[index].duration)
	proxy_clear_failure(editor.timeline.sources[index].path)
	editor_ensure_proxy(index)
	for other in 0 ..< len(editor.timeline.sources) {
		if other != index {
			editor_ensure_proxy(other)
		}
	}
}
