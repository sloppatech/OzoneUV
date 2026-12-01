package ozone

// Layers of a UV layout: charts sorted into layers so that the charts of one
// layer don't overlap each other. Layer 0 takes every chart it can; a chart
// that overlaps one already there goes to the next layer where it fits, and
// so on. Overlaps come from stacked copies, mirrored halves, materials in
// their own squares, or the file's own UVs. The UV view's Layers slider shows
// one layer at a time (gui.odin).
//
// Overlap is measured on a grid over all UVs: a cell belongs to a chart when
// its centre lies inside one of the chart's triangles, so charts that only
// touch, or lie a padding apart, never share a cell. A chart counts as
// overlapping a layer when at least 2 of its cells, and 1% of them, are
// already taken there.

import "core:fmt"
import "core:math"
import "core:slice"
import rl "vendor:raylib"

// Per chart its layer (-1: a chart without triangles), and the number of layers.
chart_layers :: proc(m: Mesh, r: Unwrap_Result, allocator := context.allocator) -> (layer: []i32, count: int) {
	nf := triangle_count(m)
	if len(r.face_chart) != nf || len(r.uv_index) != 3 * nf || len(r.uvs) == 0 do return nil, 0
	nch := 0
	for c in r.face_chart do nch = max(nch, int(c) + 1)
	layer = make([]i32, nch, allocator)
	slice.fill(layer, -1)
	if nch == 0 do return

	// The grid: square cells over the UVs' bounding box, about 1024 across.
	lo, hi := r.uvs[0], r.uvs[0]
	for uv in r.uvs { lo = {min(lo.x, uv.x), min(lo.y, uv.y)}; hi = {max(hi.x, uv.x), max(hi.y, uv.y)} }
	ext := max(hi.x - lo.x, hi.y - lo.y, 1e-6)
	cell := ext / 1024
	gw := int(math.ceil((hi.x - lo.x) / cell)) + 1
	gh := int(math.ceil((hi.y - lo.y) / cell)) + 1

	// Triangles by chart.
	start := make([]int, nch + 1, context.temp_allocator)
	for c in r.face_chart do if c >= 0 do start[c + 1] += 1
	for i in 0 ..< nch do start[i + 1] += start[i]
	fill := slice.clone(start[:nch], context.temp_allocator)
	tris := make([]int, start[nch], context.temp_allocator)
	for c, t in r.face_chart do if c >= 0 { tris[fill[c]] = t; fill[c] += 1 }

	// A chart's cells.
	cells := make([dynamic]int, context.temp_allocator)
	chart_cells :: proc(r: Unwrap_Result, tris: []int, lo: [2]f32, cell: f32, gw, gh: int, out: ^[dynamic]int) {
		clear(out)
		for t in tris {
			p: [3][2]f32
			for k in 0 ..< 3 do p[k] = (r.uvs[r.uv_index[3 * t + k]] - lo) / cell
			x0 := max(int(math.floor(min(p[0].x, p[1].x, p[2].x))), 0)
			x1 := min(int(math.ceil(max(p[0].x, p[1].x, p[2].x))), gw - 1)
			y0 := max(int(math.floor(min(p[0].y, p[1].y, p[2].y))), 0)
			y1 := min(int(math.ceil(max(p[0].y, p[1].y, p[2].y))), gh - 1)
			area := cross2(p[1] - p[0], p[2] - p[0])
			if area == 0 do continue
			for y in y0 ..= y1 do for x in x0 ..= x1 {
				q := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
				a, b, c := cross2(p[1] - p[0], q - p[0]), cross2(p[2] - p[1], q - p[1]), cross2(p[0] - p[2], q - p[2])
				if area > 0 ? (a >= 0 && b >= 0 && c >= 0) : (a <= 0 && b <= 0 && c <= 0) do append(out, y * gw + x)
			}
		}
		// A chart smaller than a cell: the cell under its first triangle's centre.
		if len(out) == 0 && len(tris) > 0 {
			t := tris[0]
			c := ((r.uvs[r.uv_index[3 * t]] + r.uvs[r.uv_index[3 * t + 1]] + r.uvs[r.uv_index[3 * t + 2]]) / 3 - lo) / cell
			append(out, clamp(int(c.y), 0, gh - 1) * gw + clamp(int(c.x), 0, gw - 1))
		}
	}
	cross2 :: proc(a, b: [2]f32) -> f32 { return a.x * b.y - a.y * b.x }

	taken := make([dynamic][]u64, context.temp_allocator) // per layer: a bit per cell
	words := (gw * gh + 63) / 64
	for ch in 0 ..< nch {
		if start[ch] == start[ch + 1] do continue
		chart_cells(r, tris[start[ch]:start[ch + 1]], lo, cell, gw, gh, &cells)
		limit := max(2, len(cells) / 100)
		L := 0
		for ; L < len(taken); L += 1 {
			hits := 0
			for c in cells do if taken[L][c >> 6] & (1 << uint(c & 63)) != 0 { hits += 1; if hits >= limit do break }
			if hits < limit do break
		}
		if L == len(taken) do append(&taken, make([]u64, words, context.temp_allocator))
		for c in cells do taken[L][c >> 6] |= 1 << uint(c & 63)
		layer[ch] = i32(L)
	}
	return layer, len(taken)
}

layers_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("layers")
	// Two identical squares on top of each other and one beside them: two layers.
	m: Mesh
	m.positions = make([dynamic][3]f32, 3, context.temp_allocator)
	m.indices = make([dynamic]u32, 18, context.temp_allocator)
	for &x, i in m.indices do x = u32(i % 3)
	r: Unwrap_Result
	sq := proc(o: [2]f32) -> [6][2]f32 { return {o, o + {0.3, 0}, o + {0.3, 0.3}, o, o + {0.3, 0.3}, o + {0, 0.3}} }
	uvs := make([dynamic][2]f32, context.temp_allocator)
	for o in ([][2]f32{{0.1, 0.1}, {0.1, 0.1}, {0.5, 0.1}}) do for p in sq(o) do append(&uvs, p)
	r.uvs = uvs[:]
	r.uv_index = make([]u32, 18, context.temp_allocator)
	for &x, i in r.uv_index do x = u32(i)
	r.face_chart = []i32{0, 0, 1, 1, 2, 2}
	layer, n := chart_layers(m, r, context.temp_allocator)
	check(failures, n == 2 && layer[0] == 0 && layer[1] == 1 && layer[2] == 0, "a stacked copy goes on its own layer, a chart beside them stays on the first (%d layers: %v)", n, layer)
}

// ---------------------------------------------------------------------------
// The Layers slider: vertical, at the right edge of the UV view, shown when
// the layout has two layers or more. Its notches, top to bottom: All, then
// the layers from the highest to layer 0. Dragging, a click or the mouse
// wheel on it picks one; that layer is drawn in front and the others dark,
// in the UV view and on the model.

@(private = "file")
LAYER_STEP_MAX :: 34 // px between notches at most

@(private = "file")
layer_slider_geometry :: proc(app: ^App, area: rl.Rectangle) -> (track: rl.Rectangle, hit: rl.Rectangle, step: f32, shown: bool) {
	if app.layer_count < 2 || app.job != nil do return
	_, has_uv := displayed(app)
	if !has_uv do return
	x := area.x + area.width - 26
	y0 := area.y + 84
	avail := area.y + area.height - 48 - y0
	if avail < 60 do return
	step = min(avail / f32(app.layer_count), LAYER_STEP_MAX)
	track = {x, y0, 0, step * f32(app.layer_count)}
	hit = {x - 46, y0 - 26, 64, track.height + 40}
	return track, hit, step, true
}

// The notch at index i from the top: -1 (All) for 0, else a layer.
@(private = "file")
notch_layer :: proc(app: ^App, i: int) -> i32 { return i == 0 ? -1 : i32(app.layer_count - i) }
@(private = "file")
layer_notch :: proc(app: ^App, layer: i32) -> int { return layer < 0 ? 0 : app.layer_count - int(layer) }

@(private = "file")
layer_pick :: proc(app: ^App, layer: i32) {
	if layer == app.layer do return
	app.layer = layer
	build_gpu(app)
	if layer < 0 { set_status(app, "%s", tr("All layers")); return }
	charts, faces := 0, 0
	r, _ := displayed(app)
	for l in app.layer_of do if l == layer do charts += 1
	for c in r.face_chart do if c >= 0 && int(c) < len(app.layer_of) && app.layer_of[c] == layer do faces += 1
	set_status(app, "Layer %d of %d: %d charts (%d triangles) in front, the others dark", layer, app.layer_count, charts, faces)
}

// Before the views take the mouse: true when the slider takes it this frame.
layer_slider_input :: proc(app: ^App, area: rl.Rectangle, mouse: [2]f32, wheel: f32) -> bool {
	track, hit, step, shown := layer_slider_geometry(app, area)
	if !shown { app.layer_drag = false; return false }
	over := rl.CheckCollisionPointRec(mouse, hit)
	if over && rl.IsMouseButtonPressed(.LEFT) do app.layer_drag = true
	if app.layer_drag {
		if !rl.IsMouseButtonDown(.LEFT) { app.layer_drag = false; return true } // the release is the slider's too
		i := clamp(int(math.round((mouse.y - track.y) / step)), 0, app.layer_count)
		layer_pick(app, notch_layer(app, i))
		return true
	}
	if over && wheel != 0 {
		i := clamp(layer_notch(app, app.layer) - int(math.sign(wheel)), 0, app.layer_count)
		layer_pick(app, notch_layer(app, i))
	}
	return over
}

layer_slider_draw :: proc(app: ^App, area: rl.Rectangle) {
	track, hit, step, shown := layer_slider_geometry(app, area)
	if !shown do return
	m := rl.GetMousePosition()
	if ui_mouse_blocked do m = {-1e6, -1e6}
	hot := app.layer_drag || rl.CheckCollisionPointRec(m, hit)
	rl.DrawRectangleRec(hit, {PANEL.r, PANEL.g, PANEL.b, 225})
	rl.DrawRectangleLinesEx(hit, 1, hot ? ACCENT_MID : ACCENT_DARK)
	draw_text_centred(tr("LAYERS"), hit.x + hit.width / 2, hit.y + 10, SMALL_SIZE, ACCENT_MID)
	x := track.x
	rl.DrawRectangleRounded({x - 2, track.y, 4, track.height}, 1, 4, ACCENT_DARK)
	// Notch labels: every one while they fit, else every k-th.
	every := max(1, int(math.ceil((SMALL_SIZE + 2) / step)))
	for i in 0 ..= app.layer_count {
		y := track.y + f32(i) * step
		on := layer_notch(app, app.layer) == i
		rl.DrawRectangleRec({x - 5, y, 10, 1}, on ? ACCENT : ACCENT_MID)
		if i % every != 0 && !on do continue
		l := notch_layer(app, i)
		label := l < 0 ? tr("All") : fmt.tprintf("%d", l)
		draw_text(label, x - 12 - text_width(label, SMALL_SIZE), y - SMALL_SIZE / 2, SMALL_SIZE, on ? ACCENT_BRIGHT : ACCENT_DIM)
	}
	hy := track.y + f32(layer_notch(app, app.layer)) * step
	rad: f32 = app.layer_drag ? 8 : hot ? 7.5 : 6.5
	rl.DrawCircleV({x, hy}, rad + 2, BLACK)
	rl.DrawCircleV({x, hy}, rad, hot ? ACCENT_BRIGHT : ACCENT)
	rl.DrawCircleV({x, hy}, rad * 0.35, PANEL)
	ui_tip(hit, "Layers: charts that overlap in UV space (stacked copies, mirrored halves, materials in their own squares) lie on different layers. Pick one to draw it in front and the others dark, in the UV view and on the model; All shows everything. Drag, click or use the mouse wheel.")
}

target_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("targets")
	p := DEFAULT_UNWRAP
	game := target_of(p)
	p.density, p.material_squares = 256, .Udim
	udim := target_of(p)
	p.density, p.material_squares = 0, .Overlap
	check(failures, game == .Game && udim == .Udim && target_of(p) == .None, "the defaults are a game asset (%v), a fixed density is UDIM (%v), own squares per material without it neither (%v)", game, udim, target_of(p))
}
