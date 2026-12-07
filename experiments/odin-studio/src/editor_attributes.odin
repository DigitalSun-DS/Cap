package main

import "bui"
import "editor_document"
import "effect"

Attribute_Controls :: struct {
	target_label: ^bui.BKNode,
	empty_label:  ^bui.BKNode,
	zoom_section: ^bui.BKNode,
	zoom_amount:  ^bui.BKNode,
	zoom_instant: ^bui.BKNode,
	zoom_start:   ^bui.BKNode,
	zoom_end:     ^bui.BKNode,
	zoom_add:     ^bui.BKNode,
	zoom_remove:  ^bui.BKNode,
	clip_section: ^bui.BKNode,
	exposure:     ^bui.BKNode,
	contrast:     ^bui.BKNode,
	saturation:   ^bui.BKNode,
	effect_add:   ^bui.BKNode,
	effect_remove: ^bui.BKNode,
	transition:   Attribute_Slot,
	camera:       Attribute_Slot,
	cache:        Attribute_Cache,
}

Attribute_Slot :: struct {
	section: ^bui.BKNode,
	params:  ^bui.BKNode,
	add:     ^bui.BKNode,
	remove:  ^bui.BKNode,
	sliders: [effect.MAX_PARAMS]^bui.BKNode,
}

Attribute_Cache :: struct {
	valid:             bool,
	target:            editor_document.Attribute_Target,
	item:              int,
	duration:          f64,
	amount:            f64,
	instant:           bool,
	start:             f64,
	end:               f64,
	effect_id:         effect.Id,
	exposure:          f32,
	contrast:          f32,
	saturation:        f32,
	transition_active: bool,
	transition:        effect.Params,
	camera_active:     bool,
	camera:            effect.Params,
}

attribute_cache_equal :: proc(a, b: Attribute_Cache) -> bool {
	return a.target == b.target &&
	       a.item == b.item &&
	       a.duration == b.duration &&
	       a.amount == b.amount &&
	       a.instant == b.instant &&
	       a.start == b.start &&
	       a.end == b.end &&
	       a.effect_id == b.effect_id &&
	       a.exposure == b.exposure &&
	       a.contrast == b.contrast &&
	       a.saturation == b.saturation &&
	       a.transition_active == b.transition_active &&
	       a.transition == b.transition &&
	       a.camera_active == b.camera_active &&
	       a.camera == b.camera
}

attribute_set_visible :: proc(node: ^bui.BKNode, visible: bool) {
	if node != nil {
		bui.set_num(node, "visible", visible ? 1 : 0)
	}
}

editor_refresh_attributes :: proc() {
	controls := &editor.attributes
	if controls.target_label == nil {
		return
	}
	target := editor_document.attribute_target(&editor.document)
	cache := Attribute_Cache{target = target, duration = editor_duration()}
	switch target {
	case .Zoom:
		cache.item = editor.zoom_selected
		if cache.item >= 0 && cache.item < len(editor.timeline.zoom_regions) {
			region := editor.timeline.zoom_regions[cache.item]
			cache.amount = region.amount
			cache.instant = region.instant
			cache.start = region.start
			cache.end = region.end
		}
	case .Clip_Effect, .Clip_Transition, .Clip_Camera, .None:
	}
	clips := editor_track_clips()
	clip_selected := editor.selected >= 0 && editor.selected < len(clips)
	if clip_selected {
		clip := clips[editor.selected]
		cache.item = editor.selected
		cache.effect_id = clip.effect.id
		cache.exposure = clip.effect.params[effect.GRADE_EXPOSURE_PARAM]
		cache.contrast = clip.effect.params[effect.GRADE_CONTRAST_PARAM]
		cache.saturation = clip.effect.params[effect.GRADE_SATURATION_PARAM]
		cache.transition_active = clip.transition.id != .None
		cache.transition = clip.transition.params
		cache.camera_active = clip.camera.id != .None
		cache.camera = clip.camera.params
	}
	if controls.cache.valid && attribute_cache_equal(controls.cache, cache) {
		return
	}

	if controls.target_label != nil {
		switch target {
		case .Zoom:
			bui.set_str(controls.target_label, "text", "Zoom region")
		case .Clip_Effect:
			bui.set_str(controls.target_label, "text", "Clip effect")
		case .Clip_Transition:
			bui.set_str(controls.target_label, "text", "Transition")
		case .Clip_Camera:
			bui.set_str(controls.target_label, "text", "Camera")
		case .None:
			bui.set_str(controls.target_label, "text", "Nothing selected")
		}
	}
	attribute_set_visible(controls.empty_label, target == .None)
	attribute_set_visible(controls.zoom_section, target == .Zoom)
	attribute_set_visible(controls.clip_section, target == .Clip_Effect)
	attribute_refresh_slot(controls.transition, clip_selected, cache.transition_active, cache.transition)
	attribute_refresh_slot(controls.camera, clip_selected, cache.camera_active, cache.camera)

	switch target {
	case .Zoom:
		if controls.zoom_amount != nil {
			bui.set_num(controls.zoom_amount, "value", cache.amount)
		}
		if controls.zoom_instant != nil {
			bui.set_num(controls.zoom_instant, "value", cache.instant ? 0 : 1)
		}
		if controls.zoom_start != nil {
			bui.set_num(controls.zoom_start, "max", cache.duration)
			bui.set_num(controls.zoom_start, "value", cache.start)
		}
		if controls.zoom_end != nil {
			bui.set_num(controls.zoom_end, "max", cache.duration)
			bui.set_num(controls.zoom_end, "value", cache.end)
		}
	case .Clip_Effect:
		if controls.exposure != nil {
			bui.set_num(controls.exposure, "value", f64(cache.exposure))
		}
		if controls.contrast != nil {
			bui.set_num(controls.contrast, "value", f64(cache.contrast))
		}
		if controls.saturation != nil {
			bui.set_num(controls.saturation, "value", f64(cache.saturation))
		}
	case .Clip_Transition, .Clip_Camera, .None:
	}

	cache.valid = true
	controls.cache = cache
}

@(private)
attribute_refresh_slot :: proc(slot: Attribute_Slot, shown, active: bool, values: effect.Params) {
	attribute_set_visible(slot.section, shown)
	attribute_set_visible(slot.add, !active)
	attribute_set_visible(slot.remove, active)
	attribute_set_visible(slot.params, active)
	if active {
		for node, index in slot.sliders {
			if node != nil {
				bui.set_num(node, "value", f64(values[index]))
			}
		}
	}
}

attribute_apply :: proc(res: editor_document.Result, target: editor_document.Attribute_Target) {
	if res.message != "" {
		set_status(res.message)
	}
	if !res.changed {
		editor_refresh_attributes()
		return
	}
	editor_record_edit()
	switch target {
	case .Zoom:
		editor_zoom_changed()
	case .Clip_Effect, .Clip_Transition, .Clip_Camera:
		player_zoom_changed()
		editor_invalidate_timeline()
	case .None:
	}
	editor_refresh_attributes()
}

editor_add_effect :: proc() {
	editor_cancel_drag()
	res := editor_document.add_clip_effect(&editor.document, editor_document_ports())
	attribute_apply(res, .Clip_Effect)
}

editor_remove_effect :: proc() {
	editor_cancel_drag()
	res := editor_document.remove_clip_effect(&editor.document, editor_document_ports())
	attribute_apply(res, .Clip_Effect)
}

editor_add_transition :: proc() {
	editor_cancel_drag()
	res := editor_document.add_clip_transition(&editor.document, editor_document_ports())
	attribute_apply(res, .Clip_Transition)
}

editor_remove_transition :: proc() {
	editor_cancel_drag()
	res := editor_document.remove_clip_transition(&editor.document, editor_document_ports())
	attribute_apply(res, .Clip_Transition)
}

editor_add_camera :: proc() {
	editor_cancel_drag()
	res := editor_document.add_clip_camera(&editor.document, editor_document_ports())
	attribute_apply(res, .Clip_Camera)
}

editor_remove_camera :: proc() {
	editor_cancel_drag()
	res := editor_document.remove_clip_camera(&editor.document, editor_document_ports())
	attribute_apply(res, .Clip_Camera)
}

@(private)
attribute_slot_click :: proc(
	slot: Attribute_Slot,
	node: ^bui.BKNode,
	add: proc(),
	remove: proc(),
) -> bool {
	if slot.add != nil && node == slot.add {
		add()
		return true
	}
	if slot.remove != nil && node == slot.remove {
		remove()
		return true
	}
	return false
}

editor_attributes_click :: proc(node: ^bui.BKNode) -> bool {
	controls := &editor.attributes
	if node == nil {
		return false
	}
	if controls.zoom_add != nil && node == controls.zoom_add {
		editor_add_zoom()
		return true
	}
	if controls.zoom_remove != nil && node == controls.zoom_remove {
		editor_remove_zoom()
		return true
	}
	if controls.effect_add != nil && node == controls.effect_add {
		editor_add_effect()
		return true
	}
	if controls.effect_remove != nil && node == controls.effect_remove {
		editor_remove_effect()
		return true
	}
	if attribute_slot_click(controls.transition, node, editor_add_transition, editor_remove_transition) {
		return true
	}
	if attribute_slot_click(controls.camera, node, editor_add_camera, editor_remove_camera) {
		return true
	}
	return false
}

@(private)
attribute_slot_change :: proc(
	slot: Attribute_Slot,
	node: ^bui.BKNode,
	value: f64,
	set: proc(^editor_document.Document, int, f32, editor_document.Ports) -> editor_document.Result,
	target: editor_document.Attribute_Target,
) -> bool {
	for slider, index in slot.sliders {
		if slider != nil && node == slider {
			editor_cancel_drag()
			res := set(&editor.document, index, f32(value), editor_document_ports())
			attribute_apply(res, target)
			return true
		}
	}
	return false
}

editor_attributes_change :: proc(node: ^bui.BKNode, value: f64) -> bool {
	controls := &editor.attributes
	if node == nil {
		return false
	}
	if controls.zoom_amount != nil && node == controls.zoom_amount {
		editor_cancel_drag()
		res := editor_document.set_zoom_amount(&editor.document, value, editor_document_ports())
		attribute_apply(res, .Zoom)
		return true
	}
	if controls.zoom_instant != nil && node == controls.zoom_instant {
		editor_cancel_drag()
		res := editor_document.set_zoom_instant(&editor.document, value == 0, editor_document_ports())
		attribute_apply(res, .Zoom)
		return true
	}
	if controls.zoom_start != nil && node == controls.zoom_start {
		editor_cancel_drag()
		res := editor_document.set_zoom_start(&editor.document, value, editor_document_ports())
		attribute_apply(res, .Zoom)
		return true
	}
	if controls.zoom_end != nil && node == controls.zoom_end {
		editor_cancel_drag()
		res := editor_document.set_zoom_end(&editor.document, value, editor_document_ports())
		attribute_apply(res, .Zoom)
		return true
	}
	if controls.exposure != nil && node == controls.exposure {
		editor_cancel_drag()
		res := editor_document.set_clip_effect_param(
			&editor.document,
			effect.GRADE_EXPOSURE_PARAM,
			f32(value),
			editor_document_ports(),
		)
		attribute_apply(res, .Clip_Effect)
		return true
	}
	if controls.contrast != nil && node == controls.contrast {
		editor_cancel_drag()
		res := editor_document.set_clip_effect_param(
			&editor.document,
			effect.GRADE_CONTRAST_PARAM,
			f32(value),
			editor_document_ports(),
		)
		attribute_apply(res, .Clip_Effect)
		return true
	}
	if controls.saturation != nil && node == controls.saturation {
		editor_cancel_drag()
		res := editor_document.set_clip_effect_param(
			&editor.document,
			effect.GRADE_SATURATION_PARAM,
			f32(value),
			editor_document_ports(),
		)
		attribute_apply(res, .Clip_Effect)
		return true
	}
	if attribute_slot_change(
		controls.transition,
		node,
		value,
		editor_document.set_clip_transition_param,
		.Clip_Transition,
	) {
		return true
	}
	if attribute_slot_change(
		controls.camera,
		node,
		value,
		editor_document.set_clip_camera_param,
		.Clip_Camera,
	) {
		return true
	}
	return false
}
