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
	cache:        Attribute_Cache,
}

Attribute_Cache :: struct {
	valid:      bool,
	target:     editor_document.Attribute_Target,
	item:       int,
	duration:   f64,
	amount:     f64,
	instant:    bool,
	start:      f64,
	end:        f64,
	effect_id:  effect.Id,
	exposure:   f32,
	contrast:   f32,
	saturation: f32,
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
	       a.saturation == b.saturation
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
	case .Clip_Effect:
		cache.item = editor.selected
		clips := editor_track_clips()
		if cache.item >= 0 && cache.item < len(clips) {
			ref := clips[cache.item].effect
			cache.effect_id = ref.id
			cache.exposure = ref.params[effect.GRADE_EXPOSURE_PARAM]
			cache.contrast = ref.params[effect.GRADE_CONTRAST_PARAM]
			cache.saturation = ref.params[effect.GRADE_SATURATION_PARAM]
		}
	case .None:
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
		case .None:
			bui.set_str(controls.target_label, "text", "Nothing selected")
		}
	}
	attribute_set_visible(controls.empty_label, target == .None)
	attribute_set_visible(controls.zoom_section, target == .Zoom)
	attribute_set_visible(controls.clip_section, target == .Clip_Effect)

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
	case .None:
	}

	cache.valid = true
	controls.cache = cache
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
	case .Clip_Effect:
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
	return false
}
