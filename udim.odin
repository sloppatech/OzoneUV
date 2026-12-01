package ozone

// UDIM tiles in the GUI: the tiles in use are drawn in the UV view (each
// with the 0..1 square's fill and grid) and labelled with their number,
// 1001 at the 0..1 square, then 1002... to the right (ten in a row) and
// 1011... in the next row up. A click on a tile's number selects all charts
// on it (tiles work as selection sets: on the model too). After an unwrap
// that uses more tiles than before, the view frames all of them.

import "core:fmt"
import "core:slice"
import rl "vendor:raylib"

// Per chart the tile its centre lies in, and the tiles in use (1001 first,
// then by number).
chart_tiles :: proc(r: ^Unwrap_Result, allocator := context.temp_allocator) -> (of_chart: [][2]int, used: [][2]int) {
	n := 0
	for c in r.face_chart do n = max(n, int(c) + 1)
	lo := make([][2]f32, n, context.temp_allocator)
	hi := make([][2]f32, n, context.temp_allocator)
	for i in 0 ..< n { lo[i] = {max(f32), max(f32)}; hi[i] = {-max(f32), -max(f32)} }
	for c, t in r.face_chart do if c >= 0 do for k in 0 ..< 3 {
		uv := r.uvs[r.uv_index[3 * t + k]]
		lo[c] = {min(lo[c].x, uv.x), min(lo[c].y, uv.y)}
		hi[c] = {max(hi[c].x, uv.x), max(hi[c].y, uv.y)}
	}
	of_chart = make([][2]int, n, allocator)
	set := make(map[[2]int]bool, 16, context.temp_allocator)
	set[{0, 0}] = true
	for i in 0 ..< n do if lo[i].x <= hi[i].x {
		of_chart[i] = tile_of((lo[i] + hi[i]) / 2)
		set[of_chart[i]] = true
	}
	list := make([dynamic][2]int, allocator)
	for t in set do append(&list, t)
	slice.sort_by(list[:], proc(a, b: [2]int) -> bool { return tile_udim(a) < tile_udim(b) })
	return of_chart, list[:]
}

// The tiles to draw: those of the UVs shown (1001 alone without UVs).
@(private = "file")
shown_tiles :: proc(app: ^App) -> [][2]int {
	r, has_uv := displayed(app)
	if !has_uv { one := make([][2]int, 1, context.temp_allocator); return one } // 1001 alone
	_, used := chart_tiles(r)
	return used
}

// Draws the tiles' fill and grid (inside the UV view's projection).
udim_draw_tiles :: proc(app: ^App) {
	for t in shown_tiles(app) {
		o := [2]f32{f32(t.x), f32(t.y)}
		rl.DrawTriangle3D({o.x, o.y, -1}, {o.x + 1, o.y, -1}, {o.x + 1, o.y + 1, -1}, theme.uv_square)
		rl.DrawTriangle3D({o.x, o.y, -1}, {o.x + 1, o.y + 1, -1}, {o.x, o.y + 1, -1}, theme.uv_square)
		for i in 1 ..< 8 {
			f := f32(i) / 8
			rl.DrawLine3D({o.x + f, o.y, -0.5}, {o.x + f, o.y + 1, -0.5}, ACCENT_DARK)
			rl.DrawLine3D({o.x, o.y + f, -0.5}, {o.x + 1, o.y + f, -0.5}, ACCENT_DARK)
		}
	}
}

// The tiles' borders, over the charts.
udim_draw_borders :: proc(app: ^App) {
	for t in shown_tiles(app) {
		o := [2]f32{f32(t.x), f32(t.y)}
		sq := [5][3]f32{{o.x, o.y, 1}, {o.x + 1, o.y, 1}, {o.x + 1, o.y + 1, 1}, {o.x, o.y + 1, 1}, {o.x, o.y, 1}}
		for i in 0 ..< 4 do rl.DrawLine3D(sq[i], sq[i + 1], ACCENT_MID)
	}
}

@(private = "file")
uv_to_screen :: proc(app: ^App, area: rl.Rectangle, uv: [2]f32) -> [2]f32 {
	centre, half := uv_window(app, area)
	return {area.x + (uv.x - (centre.x - half.x)) / (2 * half.x) * area.width, area.y + (centre.y + half.y - uv.y) / (2 * half.y) * area.height}
}

// The number labels: one per tile, at its top left corner (only with more
// than one tile).
@(private = "file")
Tile_Label :: struct { rect: rl.Rectangle, tile: [2]int, text: string }

@(private = "file")
tile_labels :: proc(app: ^App, area: rl.Rectangle) -> []Tile_Label {
	tiles := shown_tiles(app)
	if len(tiles) < 2 do return nil
	out := make([dynamic]Tile_Label, context.temp_allocator)
	for t in tiles {
		p := uv_to_screen(app, area, {f32(t.x), f32(t.y + 1)})
		text := fmt.tprintf("%d", tile_udim(t))
		r := rl.Rectangle{p.x + 3, p.y + 3, text_width(text, SMALL_SIZE) + 10, SMALL_SIZE + 6}
		if r.x + r.width < area.x || r.x > area.x + area.width || r.y + r.height < area.y || r.y > area.y + area.height do continue
		append(&out, Tile_Label{r, t, text})
	}
	return out[:]
}

// Before the views take the mouse: a click on a tile's number selects the
// charts on that tile. True when the mouse is over a number.
udim_label_input :: proc(app: ^App, area: rl.Rectangle, mouse: [2]f32) -> bool {
	if !rl.CheckCollisionPointRec(mouse, area) do return false
	for l in tile_labels(app, area) {
		if !rl.CheckCollisionPointRec(mouse, l.rect) do continue
		if rl.IsMouseButtonPressed(.LEFT) do select_tile(app, l.tile)
		return true
	}
	return false
}

udim_label_draw :: proc(app: ^App, area: rl.Rectangle) {
	m := rl.GetMousePosition()
	if ui_mouse_blocked do m = {-1e6, -1e6}
	rl.BeginScissorMode(i32(area.x), i32(area.y), i32(area.width), i32(area.height))
	for l in tile_labels(app, area) {
		hot := rl.CheckCollisionPointRec(m, l.rect)
		rl.DrawRectangleRec(l.rect, hot ? PANEL_HOVER : {PANEL.r, PANEL.g, PANEL.b, 200})
		rl.DrawRectangleLinesEx(l.rect, 1, hot ? ACCENT_MID : ACCENT_DARK)
		draw_text(l.text, l.rect.x + 5, l.rect.y + 3, SMALL_SIZE, hot ? ACCENT_BRIGHT : ACCENT_MID)
		if hot do rl.SetMouseCursor(.POINTING_HAND)
	}
	rl.EndScissorMode()
	for l in tile_labels(app, area) do ui_tip(l.rect, "UDIM tile: click to select all charts on it (shown on the model too). Ctrl+arrow keys move a selection to the next tile.")
}

// Selects every chart on a tile.
select_tile :: proc(app: ^App, t: [2]int) {
	r, has_uv := displayed(app)
	if !has_uv do return
	of_chart, _ := chart_tiles(r)
	select_none(app)
	seen := make([]bool, len(of_chart), context.temp_allocator)
	charts := 0
	for c, f in r.face_chart {
		if c < 0 || int(c) >= len(of_chart) || seen[c] || of_chart[c] != t do continue
		seen[c] = true
		charts += 1
		if app.sel_face < 0 do app.sel_face = f
		else do append(&app.edit.sel_more, f)
	}
	build_gpu(app)
	if charts == 0 do set_status(app, "Tile %d holds no charts", tile_udim(t))
	else do set_status(app, "Tile %d: %d chart%s selected  -  Ctrl+arrow keys move them to another tile", tile_udim(t), charts, charts == 1 ? "" : "s")
}

// After an unwrap: when the tiles in use reach further than the view's
// last framing, the UV view frames all of them (back to 1001 alone when
// that is all there is).
udim_frame_new_result :: proc(app: ^App) {
	r, has_uv := displayed(app)
	if !has_uv do return
	_, used := chart_tiles(r)
	ext := [2]int{1, 1}
	for t in used do ext = {max(ext.x, t.x + 1), max(ext.y, t.y + 1)}
	if ext == app.uv_extent do return
	app.uv_extent = ext
	_, area := view_areas()
	aspect := area.height > 0 ? area.width / area.height : 1
	w, h := f32(ext.x), f32(ext.y)
	// uv_window: half height s = 0.56 / zoom (half width s * aspect when wider than high).
	need := aspect >= 1 ? max(h / 2, w / 2 / aspect) : max(w / 2, h / 2 * aspect)
	app.uv_zoom = ext == {1, 1} ? 1 : 0.56 / (need * 1.08)
	app.uv_pan = {w / 2 - 0.5, h / 2 - 0.5}
}
