package ozone

// The result line above the status bar: the last unwrap's numbers, one item
// each, with a tooltip that says what it means. It stays until the next
// unwrap or model (the status line below shows passing messages). With no
// unwrap yet, the file's own UVs are measured the same way.

import "core:fmt"
import rl "vendor:raylib"

@(private = "file")
Result_Item :: struct {
	label, value: string, // label: English (translated when drawn)
	tip:          string, // English
	warn:         bool, // a value worth a look (drawn in the seam colour)
	set_size:     int,  // a click sets Size to this (Fits in)
}

@(private = "file")
result_items :: proc(app: ^App) -> (items: []Result_Item, title: string) {
	out := make([dynamic]Result_Item, context.temp_allocator)
	r: Unwrap_Result
	switch {
	case app.has_result: r = app.result; title = "RESULT"
	case app.has_original: r = app.original; title = "FILE'S UVS"
	case: return nil, ""
	}
	result_item :: proc(out: ^[dynamic]Result_Item, label, value, tip: string, warn := false) { append(out, Result_Item{label = label, value = value, tip = tip, warn = warn}) }
	result_item(&out, "Charts", fmt.tprintf("%d", r.chart_count), "Charts (UV islands): the pieces the surface was cut into. Fewer charts mean fewer seams; more charts can lie flatter.")
	result_item(&out, "Seams", fmt.tprintf("%.3g", r.seam_length), "The total length of all seams, in model units (metres in a metre-scale file). Every seam can show in the texture, so shorter is better at the same stretch.")
	result_item(&out, "Stretch", fmt.tprintf("%.3f", r.stretch_l2), "Average stretch over the surface, weighted by area: 1.000 is none. Above about 1.05 a checker shows visibly uneven squares.", r.stretch_l2 > 1.05)
	result_item(&out, "Over 10%", fmt.tprintf("%.0f%%", r.distorted * 100), "How much of the surface is stretched or squashed by more than 10% (View > Stretch shows where: red stretched, blue squashed).", r.distorted > 0.1)
	result_item(&out, "Worst", fmt.tprintf("%.2f", r.stretch_max), "The most stretched triangle: 1.50 means its texture is drawn 50% larger in one direction than elsewhere.", r.stretch_max > 2)
	result_item(&out, "Packed", fmt.tprintf("%.0f%%", r.utilization * 100), "How much of the texture square the charts cover (of all squares in use with UDIM or one square per material). The rest is padding and gaps: wasted texels.", r.utilization < 0.5)
	// The file's UVs: their density at a size of 1, times the Size set now.
	density := app.has_result ? r.texel_density : r.texel_density * f32(app.params.resolution)
	if density > 0 do result_item(&out, "Density", fmt.tprintf("%.4g px/unit", density), "Texel density: texels per model unit at the chosen Size. Models unwrapped at the same density show their textures at the same sharpness.")
	if r.density_lowered > 0 do result_item(&out, "Lowered", fmt.tprintf("%.6g px/unit", r.density_lowered), "Game asset with a fixed density: at the density asked for (this number) the charts don't fit the one square, so they got the largest density that fits (Density). A larger Size or a lower density keeps it.", true)
	if !app.has_result && r.tiles > 1 do result_item(&out, "Tiles", fmt.tprintf("%d (%dx%d)", r.tiles, r.tiles_u, r.tiles_v), "Texture squares in use: UDIM tiles (1001 to the right, rows upwards).")
	if app.has_result {
		if r.shrunk > 0 do result_item(&out, "Shrunk", fmt.tprintf("%d", r.shrunk), "Charts larger than one texture tile at this density, each scaled down to fill a tile of its own: their density is lower than the rest. A larger Size, a lower density, or a seam across them keeps the density.", true)
		if r.fits_size > 0 {
			result_item(&out, "Fits in", fmt.tprintf("%d px", r.fits_size), "At this density all charts fit a texture of this size, so most of this one stays empty. Click to set Size to it: the same density, fewer empty texels.", true)
			out[len(out) - 1].set_size = r.fits_size
		}
		if r.tiles > 1 do result_item(&out, "Tiles", fmt.tprintf("%d (%dx%d)", r.tiles, r.tiles_u, r.tiles_v), "Texture squares in use: UDIM tiles (1001 to the right, rows upwards), or one square per material.")
		if r.pack_cuts > 0 do result_item(&out, "Pack cuts", fmt.tprintf("%d", r.pack_cuts), "Extra cuts made so the charts pack tighter (Pack cuts: Few / More). Each adds a seam.")
		if r.stacked > 0 do result_item(&out, "Stacked", fmt.tprintf("%d", r.stacked), "Charts placed on top of an identical original (Stack: Copies / Halves): they share its texels. The Layers slider in the UV view shows them one layer at a time.")
		if r.hidden > 0 do result_item(&out, "Hidden", fmt.tprintf("%d", r.hidden), "Charts of faces nobody sees (lying against another surface), shrunk or stacked as Hidden faces says.")
		if r.plates > 0 do result_item(&out, "Plates", fmt.tprintf("%d", r.plates), "Thin flat pieces cut into front, back and edge charts (Thin plates).")
		if r.straightened > 0 do result_item(&out, "Straight", fmt.tprintf("%d", r.straightened), "Strips laid out straight, as rectangles (Strips: Straighten).")
		if fs := r.file_seams; fs.uv_edges + fs.hard_edges > 0 do result_item(&out, "From file", fmt.tprintf("%d UV, %d hard", fs.uv_edges, fs.hard_edges), "Seam edges taken from the file: its own UV seams and its hard edges (From the file).")
		if r.file_seams.flat_shaded do result_item(&out, "Flat-shaded", "", "The file is flat-shaded (every edge is hard), so its hard edges were not used as seams.", true)
		if r.forced_cuts > 0 do result_item(&out, "Forced cuts", fmt.tprintf("%d", r.forced_cuts), "Pieces that needed a seam nobody painted to lie flat at all (closed shapes, rings, handles), with Only my seams on.", true)
		if r.kept_charts > 0 do result_item(&out, "Kept", fmt.tprintf("%d", r.kept_charts), "Charts that kept their place from the last layout (only the packing ran again).")
		else if r.repacked do result_item(&out, "Repacked", "", "Only the packing ran again: the seams are the same as before.")
		result_item(&out, "Time", fmt.tprintf("%.2fs", r.ms / 1000), "How long the unwrap took.")
	}
	return out[:], title
}

RESULT_H :: f32(28) // the result line's height

// The result line in `area` (a strip across the window).
result_bar_draw :: proc(app: ^App, area: rl.Rectangle) {
	rl.DrawRectangleRec(area, PANEL)
	rl.DrawRectangleRec({area.x, area.y, area.width, 1}, ACCENT_DARK)
	items, title := result_items(app)
	if items == nil do return
	m := rl.GetMousePosition()
	if ui_mouse_blocked do m = {-1e6, -1e6}
	size := SMALL_SIZE + 1
	x := area.x + 14
	cy := area.y + area.height / 2
	t := tr(title)
	// Mirrored in a right-to-left language: from the right (window_mirror).
	tr_ := window_mirror({x, area.y, text_width(t, SMALL_SIZE), area.height})
	draw_text(t, tr_.x, cy - SMALL_SIZE / 2, SMALL_SIZE, ACCENT_MID)
	x += text_width(t, SMALL_SIZE) + 12
	for it in items {
		label := tr(it.label)
		lw := text_width(label, size)
		vw := it.value == "" ? 0 : text_width(it.value, size) + 6
		w := lw + vw + 14
		if x + w > area.x + area.width - 40 do break // the rest doesn't fit (the logo is at the right end)
		r := window_mirror({x, area.y + 3, w, area.height - 6})
		hot := rl.CheckCollisionPointRec(m, r)
		if hot do rl.DrawRectangleRec(r, PANEL_HOVER)
		rl.DrawRectangleLinesEx(r, 1, hot ? ACCENT_MID : ACCENT_DARK)
		lx := ui_rtl ? r.x + r.width - 7 - lw : r.x + 7
		vx := ui_rtl ? r.x + 7 : r.x + 7 + lw + 6
		draw_text(label, lx, cy - size / 2, size, hot ? ACCENT : ACCENT_DIM)
		if it.value != "" do draw_text(it.value, vx, cy - size / 2, size, it.warn ? SEAM : ACCENT_BRIGHT)
		ui_tip(r, it.tip)
		if hot && it.set_size > 0 {
			rl.SetMouseCursor(.POINTING_HAND)
			if rl.IsMouseButtonPressed(.LEFT) do app.params.resolution = it.set_size // unwraps again by itself
		}
		x += w + 5
	}
}
