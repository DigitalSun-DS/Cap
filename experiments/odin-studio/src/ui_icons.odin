package main

import "core:c"

import "bui"

ICON_KEY_BASE :: u64(1) << 60
ICON_PX :: 18

Icon_Binding :: struct {
	node: ^bui.BKNode,
	icon: Icon,
}

icon_imbufs: [Icon]^bui.BKImBuf
icon_retired: [Icon]^bui.BKImBuf
icon_pixmaps: [Icon]bui.BuiPixmap
icon_bindings: [dynamic]Icon_Binding
icon_key_generation: u64
icon_cache_ready: bool

icon_cache_free :: proc() {
	for index in 0 ..< len(ICON_SVGS) {
		icon := Icon(index)
		if icon_imbufs[icon] != nil {
			bui.BK_imbuf_free(icon_imbufs[icon])
			icon_imbufs[icon] = nil
		}
		if icon_retired[icon] != nil {
			bui.BK_imbuf_free(icon_retired[icon])
			icon_retired[icon] = nil
		}
		icon_pixmaps[icon] = {}
	}
	icon_cache_ready = false
}

icon_tinted :: proc(source: ^bui.BKImBuf, colour: [4]f32) -> ^bui.BKImBuf {
	if source == nil {
		return nil
	}
	width, height: c.int
	if bui.BK_imbuf_size(source, &width, &height) <= 0 || width <= 0 || height <= 0 {
		return nil
	}
	pixels := bui.BK_imbuf_pixels(source, 0)
	if pixels == nil {
		return nil
	}
	count := int(width) * int(height)
	argb := make([]u32, count)
	defer delete(argb)
	for index in 0 ..< count {
		alpha := f32((pixels[index] >> 24) & 0xff) / 255
		a := u32(clamp(colour[3] * alpha, 0, 1) * 255 + 0.5)
		r := u32(clamp(colour[0] * alpha, 0, 1) * 255 + 0.5)
		g := u32(clamp(colour[1] * alpha, 0, 1) * 255 + 0.5)
		b := u32(clamp(colour[2] * alpha, 0, 1) * 255 + 0.5)
		argb[index] = (a << 24) | (r << 16) | (g << 8) | b
	}
	return bui.BK_imbuf_from_argb(raw_data(argb), width, height)
}

icon_build_into :: proc(imbufs: ^[Icon]^bui.BKImBuf, pixmaps: ^[Icon]bui.BuiPixmap) {
	colour := theme_rgba("text")
	for index in 0 ..< len(ICON_SVGS) {
		icon := Icon(index)
		svg := icon_svg(icon)
		source := bui.BK_imbuf_decode(rawptr(raw_data(svg)), c.size_t(len(svg)), ICON_PX, ICON_PX)
		if source == nil {
			continue
		}
		tinted := icon_tinted(source, colour)
		bui.BK_imbuf_free(source)
		if tinted == nil {
			continue
		}
		key := ICON_KEY_BASE + (icon_key_generation << 16) + u64(icon)
		bui.BK_imbuf_set_stream(tinted, key)
		imbufs[icon] = tinted
		width, height: c.int
		bui.BK_imbuf_size(tinted, &width, &height)
		pixmaps[icon] = {
			px     = bui.BK_imbuf_pixels(tinted, 0),
			w      = width,
			h      = height,
			key    = key,
			format = bui.BUI_PIXMAP_ARGB,
			stream = key,
		}
	}
}

icon_cache_ensure :: proc() {
	if icon_cache_ready {
		return
	}
	icon_build_into(&icon_imbufs, &icon_pixmaps)
	icon_cache_ready = true
}

icon_cache_rebuild :: proc() {
	if !icon_cache_ready {
		icon_cache_ensure()
		return
	}
	old_imbufs := icon_imbufs
	new_imbufs: [Icon]^bui.BKImBuf
	new_pixmaps: [Icon]bui.BuiPixmap
	icon_key_generation += 1
	icon_build_into(&new_imbufs, &new_pixmaps)
	icon_imbufs = new_imbufs
	icon_pixmaps = new_pixmaps
	icon_cache_ready = true
	icon_reapply_all()
	// Keep the previous generation one rebuild longer: BUI can still read it in
	// the frame that processed the theme change.
	for index in 0 ..< len(ICON_SVGS) {
		icon := Icon(index)
		if icon_retired[icon] != nil {
			bui.BK_imbuf_free(icon_retired[icon])
		}
	}
	icon_retired = old_imbufs
}

icon_imbuf :: proc(icon: Icon) -> ^bui.BKImBuf {
	icon_cache_ensure()
	return icon_imbufs[icon]
}

icon_pixmap :: proc(icon: Icon) -> ^bui.BuiPixmap {
	icon_cache_ensure()
	pixmap := &icon_pixmaps[icon]
	if pixmap.px == nil {
		return nil
	}
	return pixmap
}

icon_button :: proc(icon: Icon, tooltip: cstring) -> ^bui.BKNode {
	n := button("")
	bui.set_str(n, "description", tooltip)
	bui.set_num(n, "weight", 0)
	bui.BK_geom_set(n, "reqwidth", f64(BUTTON_HEIGHT))
	bui.BK_geom_set(n, "reqheight", f64(BUTTON_HEIGHT))
	icon_set(n, icon)
	return n
}

icon_set :: proc(node: ^bui.BKNode, icon: Icon) -> bool {
	if node == nil {
		return false
	}
	for &binding in icon_bindings {
		if binding.node != node {
			continue
		}
		if binding.icon == icon {
			return false
		}
		binding.icon = icon
		bui.BK_node_set_imbuf(node, icon_imbuf(icon))
		return true
	}
	append(&icon_bindings, Icon_Binding{node = node, icon = icon})
	bui.BK_node_set_imbuf(node, icon_imbuf(icon))
	return true
}

icon_reapply_all :: proc() {
	for binding in icon_bindings {
		if binding.node != nil {
			bui.BK_node_set_imbuf(binding.node, icon_imbuf(binding.icon))
		}
	}
}

icon_shutdown :: proc() {
	icon_cache_free()
	delete(icon_bindings)
	icon_bindings = nil
}

icon_draw :: proc(
	r: ^bui.BuiRaster,
	icon: Icon,
	x, y, size, alpha: f32,
) {
	pixmap := icon_pixmap(icon)
	if pixmap == nil {
		return
	}
	bui.BUI_raster_image(r, x, y, size, size, pixmap, nil, alpha, 0)
}
