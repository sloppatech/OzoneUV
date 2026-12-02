package ozone

// Editing charts by hand in the UV view (GUI):
//   - selection: click selects one chart, Ctrl+click adds or removes one (in
//     both views); a dropped texture and Del apply to every selected chart;
//   - G move, R rotate, T scale: the selection follows the mouse, about the
//     centre of its bounding box; left click or Enter keeps it, right click
//     or Esc puts it back. Ctrl while rotating: steps of 15 degrees;
//   - Q turns the selection 90 degrees (Shift+Q the other way);
//   - L pins (or unpins) the selected charts: the next unwrap gives them
//     their pinned UVs again, if the chart still has exactly the same faces;
//     charts the packer put in their way are moved into free space;
//   - "Re-pack selection": the selected charts are packed into the free
//     space, all others stay where they are (packer.odin, pack_into_free_space).
// Edits keep the selection inside the square (moved back in, shrunk if it no
// longer fits), are undone with Ctrl+Z (in order with brush strokes), and
// Save writes the edited UVs. They change the last unwrap's UVs only: the
// next unwrap starts afresh, except for pinned charts.
// Pins are kept with the model in <file>.ozoneuv (seammarks.odin), one line
// per face: "pin <n> x y z u v  x y z u v  x y z u v".

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import rl "vendor:raylib"

// Selection, clamping, packing into free space and pins, without a window.
chart_edit_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("chart editing")
	app: App
	app.mesh = make_test_cube(3)
	app.has_mesh = true
	app.sel_face = -1
	app.params = DEFAULT_UNWRAP
	app.params.resolution = 512
	defer { mesh_destroy(&app.mesh); chart_edit_destroy(&app.edit); delete(app.status) }
	r, err := unwrap(app.mesh, app.params)
	app.result, app.has_result = r, err == ""
	defer unwrap_result_destroy(&app.result)
	if !check_ok(check, failures, err == "" && r.chart_count >= 2, "cube unwrapped into %d charts", r.chart_count) do return
	// Ctrl+click: two charts, then one removed again.
	other := -1
	for ch, f in app.result.face_chart do if ch != app.result.face_chart[0] { other = f; break }
	select_face(&app, 0, false)
	select_face(&app, other, true)
	n2, _ := selection_size(&app)
	select_face(&app, 0, true)
	n1, _ := selection_size(&app)
	check(failures, n2 == 2 && n1 == 1 && app.sel_face == other, "Ctrl+click adds a chart (%d), and removes it again (%d)", n2, n1)
	select_face(&app, 0, false)
	select_face(&app, other, true)
	// Clamp: a selection moved out comes back inside.
	verts := selection_vertices(&app)
	for v in verts do app.result.uvs[v] += {0.7, -0.4}
	tile := clamp_into_square(app.result.uvs, verts)
	inside := true
	t0 := [2]f32{f32(tile.x), f32(tile.y)}
	for v in verts do if app.result.uvs[v].x < t0.x || app.result.uvs[v].x > t0.x + 1 || app.result.uvs[v].y < t0.y || app.result.uvs[v].y > t0.y + 1 do inside = false
	check(failures, inside && tile.y == 0, "a selection moved outside is clamped into one UDIM tile (%d), not below the first row", tile_udim(tile))
	// Back into 1001 for the tests below.
	for v in verts do app.result.uvs[v] -= t0
	clamp_into_square(app.result.uvs, verts)
	// One tile to the right (Ctrl+Right): the same place in 1002; Ctrl+Z brings it back.
	before := make([][2]f32, len(verts), context.temp_allocator)
	for v, i in verts do before[i] = app.result.uvs[v]
	edit_to_tile(&app, {1, 0})
	in_1002 := true
	for v, i in verts do if abs(app.result.uvs[v].x - (before[i].x + 1)) > 1e-5 || abs(app.result.uvs[v].y - before[i].y) > 1e-5 do in_1002 = false
	undo_last(&app)
	restored := true
	for v, i in verts do if app.result.uvs[v] != before[i] do restored = false
	edit_to_tile(&app, {0, -1}) // below 1001: refused
	stays := true
	for v, i in verts do if app.result.uvs[v] != before[i] do stays = false
	check(failures, in_1002 && restored && stays, "Ctrl+Right moves the selection to 1002 at the same place (%v), Ctrl+Z brings it back (%v), below 1001 is refused (%v)", in_1002, restored, stays)
	// Re-pack the selection: no overlap with the others, all inside, same size.
	sel := chart_selection(&app)
	area_before := selection_uv_area(&app.result, sel)
	moved, ok := pack_into_free_space(&app.result, sel, app.params.resolution, app.params.padding, true)
	fixed := make([]bool, len(sel), context.temp_allocator)
	for s, i in sel do fixed[i] = !s
	hits := charts_overlapping(app.result, fixed, app.params.resolution, app.params.padding)
	any_hit := false
	for h, i in hits do if h && sel[i] do any_hit = true
	inside = true
	for uv in app.result.uvs do if uv.x < 0 || uv.x > 1 || uv.y < 0 || uv.y > 1 do inside = false
	area_after := selection_uv_area(&app.result, sel)
	check(failures, ok && moved == 2 && !any_hit && inside && abs(area_after - area_before) < 1e-4 * area_before,
		"re-pack selection: %d charts into free space, no overlap %v, inside %v, size kept (%.5f -> %.5f)", moved, !any_hit, inside, area_before, area_after)
	// Pins: kept in the marks file, read back, and applied to a new layout.
	ch0 := app.result.face_chart[0]
	append(&app.edit.pins, pin_capture(&app.result, ch0))
	dir := os.temp_directory(context.temp_allocator) or_else "."
	obj, _ := filepath.join({dir, "ozone_pins.obj"}, context.temp_allocator)
	side := seam_marks_path(obj)
	defer os.remove(side)
	empty := Seam_Marks{cut = make([]bool, len(app.mesh.indices)), keep = make([]bool, triangle_count(app.mesh))}
	defer seam_marks_destroy(&empty)
	saved := seam_marks_save(side, app.mesh, empty, pins_text(&app))
	pins, found, total := chart_pins_load(side, app.mesh)
	same := saved && len(pins) == 1 && found == total && total == len(app.edit.pins[0].faces)
	if same do for f, i in pins[0].faces {
		if f != app.edit.pins[0].faces[i] do same = false
		for k in 0 ..< 3 do if linalg.length(pins[0].uvs[3 * i + k] - app.edit.pins[0].uvs[3 * i + k]) > 1e-6 do same = false
	}
	for &p in pins do chart_pin_destroy(&p)
	delete(pins)
	check(failures, same, "pins saved with the marks and read back: %d of %d faces", found, total)
	want := slice.clone(app.edit.pins[0].uvs, context.temp_allocator)
	r2, err2 := unwrap(app.mesh, app.params) // a new result: the chart is elsewhere again
	unwrap_result_destroy(&app.result)
	app.result = r2
	note := pins_apply(&app)
	back := err2 == ""
	for f, i in app.edit.pins[0].faces do for k in 0 ..< 3 do if linalg.length(app.result.uvs[app.result.uv_index[3 * int(f) + k]] - want[3 * i + k]) > 1e-6 do back = false
	n := 0
	for c in app.result.face_chart do n = max(n, int(c) + 1)
	pinned := make([]bool, n, context.temp_allocator)
	pinned[app.result.face_chart[app.edit.pins[0].faces[0]]] = true
	hits = charts_overlapping(app.result, pinned, app.params.resolution, app.params.padding)
	any_hit = false
	for h in hits do if h do any_hit = true
	check(failures, back && !any_hit, "a pinned chart is back in place after a new unwrap, nothing on it%s", note)
}

@(private = "file")
check_ok :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int, ok: bool, what: string, args: ..any) -> bool {
	check(failures, ok, what, ..args)
	return ok
}

@(private = "file")
selection_uv_area :: proc(r: ^Unwrap_Result, sel: []bool) -> f32 {
	a: f32
	for ch, t in r.face_chart do if ch >= 0 && int(ch) < len(sel) && sel[ch] {
		q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
		a += abs(linalg.cross(q1 - q0, q2 - q0)) / 2
	}
	return a
}

Chart_Pin :: struct {
	faces: []i32,     // the chart's faces, sorted
	uvs:   [][2]f32,  // per corner of those faces (3 per face, in order)
}

chart_pin_destroy :: proc(p: ^Chart_Pin) {
	delete(p.faces); delete(p.uvs)
	p^ = {}
}

Edit_Mode :: enum { None, Move, Rotate, Scale }
Undo_Kind :: enum u8 { Brush, Edit }

Chart_Edit :: struct {
	sel_more:  [dynamic]int,       // a face of each further selected chart (Ctrl+click); App.sel_face is the last one picked
	undo:      [dynamic][][2]f32,  // the result's UVs before each edit
	order:     [dynamic]Undo_Kind, // what Ctrl+Z undoes next: brush strokes and UV edits, newest last
	mode:      Edit_Mode,          // a G / R / T edit following the mouse
	start:     [2]f32,             // mouse in UV space when it began
	pivot:     [2]f32,
	verts:     []u32,              // the selection's UV vertices
	before:    [][2]f32,           // their UVs when it began
	last_mouse: [2]f32,
	pins:      [dynamic]Chart_Pin,
	header:    rl.Rectangle, // where the selection's buttons are in the UV view (last frame); clicks there don't select
	corners:   []int,              // during G / R / T: the corners whose UVs move (their GPU slots are updated, not rebuilt)
	sel_edges: [dynamic][2]u32,    // the selection's border edges (UV vertex ids), for its outline during G / R / T
}

chart_edit_destroy :: proc(e: ^Chart_Edit) {
	delete(e.sel_more)
	for u in e.undo do delete(u)
	delete(e.undo)
	delete(e.order)
	delete(e.verts); delete(e.before); delete(e.corners); delete(e.sel_edges)
	for &p in e.pins do chart_pin_destroy(&p)
	delete(e.pins)
	e^ = {}
}

// ---------------------------------------------------------------------------
// Selection

// Per chart of the shown UVs: selected. nil when nothing is. Temp-allocated.
chart_selection :: proc(app: ^App) -> []bool {
	r, ok := displayed(app)
	if !ok || app.sel_face < 0 || app.sel_face >= len(r.face_chart) do return nil
	n := 0
	for ch in r.face_chart do n = max(n, int(ch) + 1)
	sel := make([]bool, n, context.temp_allocator)
	if ch := r.face_chart[app.sel_face]; ch >= 0 do sel[ch] = true
	for f in app.edit.sel_more do if f >= 0 && f < len(r.face_chart) && r.face_chart[f] >= 0 do sel[r.face_chart[f]] = true
	return sel
}

// How many charts are selected, and their triangles.
selection_size :: proc(app: ^App) -> (charts, faces: int) {
	sel := chart_selection(app)
	if sel == nil do return
	r, _ := displayed(app)
	for s in sel do if s do charts += 1
	for ch in r.face_chart do if ch >= 0 && sel[ch] do faces += 1
	return
}

// Clears the selection.
select_none :: proc(app: ^App) {
	app.sel_face = -1
	clear(&app.edit.sel_more)
}

// Click on `face` (-1: empty space). add (Ctrl): adds its chart to the
// selection, or removes it if it is selected; else selects only it.
select_face :: proc(app: ^App, face: int, add: bool) {
	if !add || app.sel_face < 0 {
		clear(&app.edit.sel_more)
		app.sel_face = face
		return
	}
	if face < 0 do return // Ctrl+click on empty space keeps the selection
	r, _ := displayed(app)
	ch := r.face_chart[face]
	sel := chart_selection(app)
	if sel != nil && ch >= 0 && int(ch) < len(sel) && sel[ch] {
		// Remove every face that stands for this chart.
		for i := len(app.edit.sel_more) - 1; i >= 0; i -= 1 do if r.face_chart[app.edit.sel_more[i]] == ch do ordered_remove(&app.edit.sel_more, i)
		if r.face_chart[app.sel_face] == ch {
			app.sel_face = len(app.edit.sel_more) > 0 ? pop(&app.edit.sel_more) : -1
		}
		return
	}
	append(&app.edit.sel_more, app.sel_face)
	app.sel_face = face
}

// The selected charts' UV vertices (each once). Temp-allocated.
@(private = "file")
selection_vertices :: proc(app: ^App) -> []u32 {
	sel := chart_selection(app)
	r, ok := displayed(app)
	if sel == nil || !ok do return nil
	seen := make([]bool, len(r.uvs), context.temp_allocator)
	out := make([dynamic]u32, context.temp_allocator)
	for ch, f in r.face_chart do if ch >= 0 && sel[ch] do for k in 0 ..< 3 {
		v := r.uv_index[3 * f + k]
		if !seen[v] { seen[v] = true; append(&out, v) }
	}
	return out[:]
}

@(private = "file")
bounds_of :: proc(uvs: [][2]f32, verts: []u32) -> (lo, hi: [2]f32) {
	lo, hi = {max(f32), max(f32)}, {-max(f32), -max(f32)}
	for v in verts { lo = linalg.min(lo, uvs[v]); hi = linalg.max(hi, uvs[v]) }
	return
}

// The UDIM tile a UV point lies in, as (column, row): 10 columns (1001..1010
// in the first row), rows upwards, 10 rows at most; never left of or below 1001.
tile_of :: proc(p: [2]f32) -> [2]int {
	return {clamp(int(math.floor(p.x)), 0, 9), clamp(int(math.floor(p.y)), 0, 9)}
}

// The UDIM number of a tile (1001 + column + 10 * row).
tile_udim :: proc(t: [2]int) -> int { return 1001 + t.x + 10 * t.y }

// Moves `verts` back into the UDIM tile their centre lies in (1001, the 0..1
// square, for most layouts), shrinking them about their centre first if they
// no longer fit one tile. A chart dragged across a tile border goes to that
// tile; a chart never lies across two. Returns the tile.
clamp_into_square :: proc(uvs: [][2]f32, verts: []u32) -> (tile: [2]int) {
	if len(verts) == 0 do return
	lo, hi := bounds_of(uvs, verts)
	size := hi - lo
	if s := max(size.x, size.y); s > 1 {
		c := (lo + hi) / 2
		for v in verts do uvs[v] = c + (uvs[v] - c) / s
		lo, hi = bounds_of(uvs, verts)
	}
	tile = tile_of((lo + hi) / 2)
	t0 := [2]f32{f32(tile.x), f32(tile.y)}
	shift: [2]f32
	for k in 0 ..< 2 {
		if lo[k] < t0[k] do shift[k] = t0[k] - lo[k]
		else if hi[k] > t0[k] + 1 do shift[k] = t0[k] + 1 - hi[k]
	}
	if shift != {} do for v in verts do uvs[v] += shift
	// Rounding can leave a hair outside.
	for v in verts do uvs[v] = {clamp(uvs[v].x, t0.x, t0.x + 1), clamp(uvs[v].y, t0.y, t0.y + 1)}
	return
}

// ---------------------------------------------------------------------------
// Undo (shared order with the brush)

// Remembers the result's UVs before an edit.
edit_push_undo :: proc(app: ^App) {
	append(&app.edit.undo, slice.clone(app.result.uvs))
	append(&app.edit.order, Undo_Kind.Edit)
	if len(app.edit.undo) > 40 {
		delete(app.edit.undo[0])
		ordered_remove(&app.edit.undo, 0)
		for k, i in app.edit.order do if k == .Edit { ordered_remove(&app.edit.order, i); break }
	}
}

// A brush stroke begins (for the order of Ctrl+Z).
edit_note_brush :: proc(app: ^App) {
	append(&app.edit.order, Undo_Kind.Brush)
	if len(app.edit.order) > 200 do ordered_remove(&app.edit.order, 0)
}

// Ctrl+Z: the newest brush stroke or UV edit.
undo_last :: proc(app: ^App) {
	kind := len(app.edit.order) > 0 ? pop(&app.edit.order) : Undo_Kind.Brush
	if kind == .Edit && len(app.edit.undo) > 0 && app.has_result {
		prev := pop(&app.edit.undo)
		defer delete(prev)
		if len(prev) == len(app.result.uvs) {
			copy(app.result.uvs, prev)
			refresh_pins_of_selection(app, true)
			build_gpu(app)
			set_status(app, "UV edit undone")
		}
		return
	}
	if brush_undo(&app.brush, &app.marks) { rebuild_mark_lines(app); build_gpu(app) }
}

// A new unwrap replaced the result: its edits can't be undone any more; pins
// are applied. Returns a note for the status line ("" if none).
chart_edit_new_result :: proc(app: ^App) -> string {
	e := &app.edit
	e.mode = .None
	for u in e.undo do delete(u)
	clear(&e.undo)
	for i := len(e.order) - 1; i >= 0; i -= 1 do if e.order[i] == .Edit do ordered_remove(&e.order, i)
	note := pins_apply(app)
	if udim_layout(app) do compact_tiles(app) // pinned charts back in far tiles: no gaps
	return note
}

// ---------------------------------------------------------------------------
// G / R / T: the selection follows the mouse

edit_begin :: proc(app: ^App, mode: Edit_Mode, mouse_uv: [2]f32) {
	verts := selection_vertices(app)
	if len(verts) == 0 || !app.has_result do return
	e := &app.edit
	delete(e.verts); delete(e.before)
	e.verts = slice.clone(verts)
	e.before = make([][2]f32, len(verts))
	for v, i in verts do e.before[i] = app.result.uvs[v]
	lo, hi := bounds_of(app.result.uvs, verts)
	e.pivot = (lo + hi) / 2
	e.start = mouse_uv
	e.last_mouse = mouse_uv
	e.mode = mode
	edit_push_undo(app)
	// The corners that move: each frame only their UVs go to the GPU
	// (gpu_move_selection, gui.odin); the views are built once now, with the
	// selection's outline apart, and again when the edit ends.
	moving := make([]bool, len(app.result.uvs), context.temp_allocator)
	for v in verts do moving[v] = true
	corners := make([dynamic]int, 0, 3 * len(verts))
	for u, c in app.result.uv_index do if moving[u] do append(&corners, c)
	delete(e.corners)
	e.corners = corners[:]
	build_gpu(app)
	set_status(app, "%s: move the mouse  -  left click or Enter: keep   right click or Esc: cancel%s", tr(EDIT_NAMES[mode]), mode == .Rotate ? "   Ctrl: 15° steps" : "")
}

EDIT_NAMES := [Edit_Mode]string{.None = "", .Move = "Move (G)", .Rotate = "Rotate (R)", .Scale = "Scale (T)"}

@(private = "file")
edit_update :: proc(app: ^App, mouse_uv: [2]f32, snap: bool) {
	e := &app.edit
	uvs := app.result.uvs
	switch e.mode {
	case .None: return
	case .Move:
		d := mouse_uv - e.start
		for v, i in e.verts do uvs[v] = e.before[i] + d
	case .Rotate:
		a0 := e.start - e.pivot
		a1 := mouse_uv - e.pivot
		ang := math.atan2(a1.y, a1.x) - math.atan2(a0.y, a0.x)
		if snap do ang = math.round(ang / math.to_radians(f32(15))) * math.to_radians(f32(15))
		co, si := math.cos(ang), math.sin(ang)
		for v, i in e.verts {
			p := e.before[i] - e.pivot
			uvs[v] = e.pivot + {p.x * co - p.y * si, p.x * si + p.y * co}
		}
	case .Scale:
		d0 := linalg.length(e.start - e.pivot)
		s := d0 > 1e-6 ? max(linalg.length(mouse_uv - e.pivot) / d0, 0.01) : 1
		for v, i in e.verts do uvs[v] = e.pivot + (e.before[i] - e.pivot) * s
	}
	clamp_into_square(uvs, e.verts)
	gpu_move_selection(app) // only the moving corners (a full build_gpu per frame was too slow on large models)
}

@(private = "file")
edit_end :: proc(app: ^App, keep: bool) {
	e := &app.edit
	mode := e.mode
	e.mode = .None
	if !keep {
		for v, i in e.verts do app.result.uvs[v] = e.before[i]
		// The undo entry of this edit goes too.
		if len(e.undo) > 0 { delete(pop(&e.undo)) }
		for i := len(e.order) - 1; i >= 0; i -= 1 do if e.order[i] == .Edit { ordered_remove(&e.order, i); break }
		build_gpu(app)
		set_status(app, "%s cancelled", tr(EDIT_NAMES[mode]))
		return
	}
	// UDIM: charts the selection now lies on make room for it.
	pushed, push_ok, closed := 0, true, 0
	if udim_layout(app) {
		if sel := chart_selection(app); sel != nil {
			lo, hi := bounds_of(app.result.uvs, e.verts)
			pushed, push_ok = push_aside(app, sel, tile_of((lo + hi) / 2))
			closed = compact_tiles(app) // UDIM numbering without gaps
			_ = closed
		}
	}
	refresh_pins_of_selection(app, false)
	measure_after_edit(app)
	build_gpu(app) // also the layers, not rebuilt during the move
	n, _ := selection_size(app)
	switch {
	case pushed > 0 && push_ok: set_status(app, "%s: %d chart%s; %d other chart%s moved out of the way  -  Ctrl+Z undoes it", tr(EDIT_NAMES[mode]), n, n == 1 ? "" : "s", pushed, pushed == 1 ? "" : "s")
	case pushed > 0: set_status(app, "%s: %d chart%s; they overlap %d other chart%s (no free space for them in this tile or a new one)  -  Ctrl+Z undoes it", tr(EDIT_NAMES[mode]), n, n == 1 ? "" : "s", pushed, pushed == 1 ? "" : "s")
	case: set_status(app, "%s: %d chart%s  -  Ctrl+Z undoes it; L pins, so the next unwrap keeps them there", tr(EDIT_NAMES[mode]), n, n == 1 ? "" : "s")
	}
}

// Turns the selection by a quarter (dir +1: counter-clockwise).
edit_rotate90 :: proc(app: ^App, dir: f32) {
	verts := selection_vertices(app)
	if len(verts) == 0 || !app.has_result do return
	edit_push_undo(app)
	uvs := app.result.uvs
	lo, hi := bounds_of(uvs, verts)
	c := (lo + hi) / 2
	for v in verts {
		p := uvs[v] - c
		uvs[v] = c + (dir > 0 ? [2]f32{-p.y, p.x} : [2]f32{p.y, -p.x})
	}
	clamp_into_square(uvs, verts)
	refresh_pins_of_selection(app, false)
	measure_after_edit(app)
	build_gpu(app)
	n, _ := selection_size(app)
	set_status(app, "Turned %d chart%s by 90°  -  Ctrl+Z undoes it", n, n == 1 ? "" : "s")
}

// The selected charts into free space; the others stay.
repack_selection :: proc(app: ^App) {
	sel := chart_selection(app)
	if sel == nil || !app.has_result do return
	edit_push_undo(app)
	// Into the free space of the UDIM tile the selection lies in (1001 for most layouts).
	lo, hi := bounds_of(app.result.uvs, selection_vertices(app))
	tile := tile_of((lo + hi) / 2)
	moved, ok := pack_into_free_space(&app.result, sel, app.params.resolution, app.params.padding, app.params.rotate, tile)
	if !ok {
		delete(pop(&app.edit.undo))
		for i := len(app.edit.order) - 1; i >= 0; i -= 1 do if app.edit.order[i] == .Edit { ordered_remove(&app.edit.order, i); break }
		set_status(app, "Re-pack: the selection doesn't fit into the free space (scale it down with T, or unwrap again)")
		return
	}
	refresh_pins_of_selection(app, false)
	measure_after_edit(app)
	build_gpu(app)
	set_status(app, "Re-packed %d chart%s into the free space; the others stayed  -  Ctrl+Z undoes it", moved, moved == 1 ? "" : "s")
}

// Utilization and stretch figures after an edit (the layout changed).
@(private = "file")
measure_after_edit :: proc(app: ^App) {
	stacked := app.result.stacked
	measure(app.mesh, &app.result)
	app.result.stacked = stacked
}

// Per frame, before the views handle the mouse: keys of the chart editing
// and the edit following the mouse. Returns true while an edit is running
// (the mouse and Space, Enter, Esc belong to it then).
chart_edit_frame :: proc(app: ^App, area_uv: rl.Rectangle, mouse: [2]f32, in_uv, ctrl, typing: bool) -> bool {
	e := &app.edit
	if e.mode != .None {
		if !app.has_result { e.mode = .None; return false }
		m := screen_to_uv(app, area_uv, mouse)
		if m != e.last_mouse || rl.IsKeyPressed(.LEFT_CONTROL) || rl.IsKeyReleased(.LEFT_CONTROL) {
			edit_update(app, m, ctrl)
			e.last_mouse = m
		}
		if rl.IsMouseButtonPressed(.LEFT) || rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) || rl.IsKeyPressed(.SPACE) do edit_end(app, true)
		else if rl.IsMouseButtonPressed(.RIGHT) || rl.IsKeyPressed(.ESCAPE) do edit_end(app, false)
		return true
	}
	// Ctrl+arrow keys: the selection one UDIM tile over.
	if ctrl && !typing && app.has_result && app.sel_face >= 0 {
		if rl.IsKeyPressed(.LEFT) do edit_to_tile(app, {-1, 0})
		if rl.IsKeyPressed(.RIGHT) do edit_to_tile(app, {1, 0})
		if rl.IsKeyPressed(.UP) do edit_to_tile(app, {0, 1})
		if rl.IsKeyPressed(.DOWN) do edit_to_tile(app, {0, -1})
	}
	if ctrl || typing || !app.has_result do return false
	shift := rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
	have_sel := app.sel_face >= 0
	if have_sel && in_uv {
		m := screen_to_uv(app, area_uv, mouse)
		if rl.IsKeyPressed(.G) do edit_begin(app, .Move, m)
		else if rl.IsKeyPressed(.R) do edit_begin(app, .Rotate, m)
		else if rl.IsKeyPressed(.T) do edit_begin(app, .Scale, m)
	}
	if have_sel && rl.IsKeyPressed(.Q) do edit_rotate90(app, shift ? -1 : 1)
	if have_sel && rl.IsKeyPressed(.L) do pin_toggle(app)
	return e.mode != .None
}

// ---------------------------------------------------------------------------
// Pins

// The pin holding chart `ch` of the result (all its faces), -1: none.
@(private = "file")
pin_of_chart :: proc(app: ^App, r: ^Unwrap_Result, ch: i32) -> int {
	for p, i in app.edit.pins do if len(p.faces) > 0 && int(p.faces[0]) < len(r.face_chart) && r.face_chart[p.faces[0]] == ch do return i
	return -1
}

// Pins the selected charts where they are, or unpins them if all of them are pinned.
pin_toggle :: proc(app: ^App) {
	sel := chart_selection(app)
	if sel == nil || !app.has_result do return
	r := &app.result
	all_pinned := true
	for s, ch in sel do if s && pin_of_chart(app, r, i32(ch)) < 0 do all_pinned = false
	n := 0
	for s, ch in sel do if s {
		i := pin_of_chart(app, r, i32(ch))
		if all_pinned {
			chart_pin_destroy(&app.edit.pins[i])
			ordered_remove(&app.edit.pins, i)
			n += 1
		} else if i < 0 {
			append(&app.edit.pins, pin_capture(r, i32(ch)))
			n += 1
		}
	}
	save_marks_and_pins(app, app.mesh_path)
	set_status(app, all_pinned ? "Unpinned %d chart%s" : "Pinned %d chart%s: the next unwrap keeps them here (while their faces stay the same)", n, n == 1 ? "" : "s")
}

@(private = "file")
pin_capture :: proc(r: ^Unwrap_Result, ch: i32) -> Chart_Pin {
	faces := make([dynamic]i32)
	for c, f in r.face_chart do if c == ch do append(&faces, i32(f))
	p := Chart_Pin{faces = faces[:], uvs = make([][2]f32, 3 * len(faces))}
	for f, i in p.faces do for k in 0 ..< 3 do p.uvs[3 * i + k] = r.uvs[r.uv_index[3 * int(f) + k]]
	return p
}

// After an edit, the pins of edited (selected) charts follow them.
@(private = "file")
refresh_pins_of_selection :: proc(app: ^App, all: bool) {
	if len(app.edit.pins) == 0 || !app.has_result do return
	r := &app.result
	sel := chart_selection(app)
	changed := false
	for &p in app.edit.pins {
		if len(p.faces) == 0 || int(p.faces[0]) >= len(r.face_chart) do continue
		ch := r.face_chart[p.faces[0]]
		if !all && (sel == nil || ch < 0 || int(ch) >= len(sel) || !sel[ch]) do continue
		if !pin_matches(r, p) do continue
		for f, i in p.faces do for k in 0 ..< 3 do p.uvs[3 * i + k] = r.uvs[r.uv_index[3 * int(f) + k]]
		changed = true
	}
	if changed do save_marks_and_pins(app, app.mesh_path)
}

// The chart of the pin's first face has exactly the pin's faces.
@(private = "file")
pin_matches :: proc(r: ^Unwrap_Result, p: Chart_Pin) -> bool {
	nf := len(r.face_chart)
	for f in p.faces do if int(f) >= nf do return false
	ch := r.face_chart[p.faces[0]]
	count := 0
	for c in r.face_chart do if c == ch do count += 1
	if count != len(p.faces) do return false
	for f in p.faces do if r.face_chart[f] != ch do return false
	return true
}

// Gives pinned charts their pinned UVs in a new result, then moves charts
// that now lie on them into free space. Returns a note for the status line.
pins_apply :: proc(app: ^App) -> string {
	if len(app.edit.pins) == 0 || !app.has_result do return ""
	r := &app.result
	n := 0
	for ch in r.face_chart do n = max(n, int(ch) + 1)
	pinned := make([]bool, n, context.temp_allocator)
	kept, lost := 0, 0
	for p in app.edit.pins {
		if len(p.faces) == 0 || !pin_matches(r, p) { lost += 1; continue }
		for f, i in p.faces do for k in 0 ..< 3 do r.uvs[r.uv_index[3 * int(f) + k]] = p.uvs[3 * i + k]
		pinned[r.face_chart[p.faces[0]]] = true
		kept += 1
	}
	if kept == 0 do return fmt.tprintf("  (%d pinned chart%s changed: pins not used)", lost, lost == 1 ? "" : "s")
	in_way := charts_overlapping(r^, pinned, app.params.resolution, app.params.padding)
	moving := 0
	for x in in_way do if x do moving += 1
	note := fmt.tprintf("  (%d pinned chart%s kept", kept, kept == 1 ? "" : "s")
	if moving > 0 {
		if moved, ok := pack_into_free_space(r, in_way, app.params.resolution, app.params.padding, app.params.rotate); ok {
			note = fmt.tprintf("%s, %d moved out of their way", note, moved)
		} else {
			note = fmt.tprintf("%s; %d charts lie on them and don't fit elsewhere", note, moving)
		}
	}
	if lost > 0 do note = fmt.tprintf("%s; %d changed, not used", note, lost)
	measure_after_edit(app)
	return strings.concatenate({note, ")"}, context.temp_allocator)
}

// "pin" lines for the .ozoneuv file ("" without pins).
pins_text :: proc(app: ^App, allocator := context.temp_allocator) -> string {
	if len(app.edit.pins) == 0 do return ""
	m := &app.mesh
	sb := strings.builder_make(allocator)
	for p, n in app.edit.pins do for f, i in p.faces {
		if int(f) >= triangle_count(m^) do continue
		fmt.sbprintf(&sb, "pin %d", n)
		for k in 0 ..< 3 {
			q := m.positions[m.indices[3 * int(f) + k]]
			uv := p.uvs[3 * i + k]
			fmt.sbprintf(&sb, "  %.9g %.9g %.9g %.9g %.9g", q.x, q.y, q.z, uv.x, uv.y)
		}
		strings.write_byte(&sb, '\n')
	}
	return strings.to_string(sb)
}

// Writes the painted marks and the pins next to `mesh_path`.
save_marks_and_pins :: proc(app: ^App, mesh_path: string) -> bool {
	if !app.has_mesh do return false
	return seam_marks_save(seam_marks_path(mesh_path), app.mesh, app.marks, pins_text(app))
}

// The pins of a model just loaded (from its .ozoneuv). Returns a note for the status line.
pins_load :: proc(app: ^App, path: string) -> string {
	for &p in app.edit.pins do chart_pin_destroy(&p)
	clear(&app.edit.pins)
	pins, found, total := chart_pins_load(seam_marks_path(path), app.mesh)
	for p in pins do append(&app.edit.pins, p)
	delete(pins)
	if total == 0 do return ""
	return found == total ? fmt.tprintf(", %d pinned chart%s", len(app.edit.pins), len(app.edit.pins) == 1 ? "" : "s") : fmt.tprintf(", %d pinned chart%s (%d of %d faces found: the mesh changed)", len(app.edit.pins), len(app.edit.pins) == 1 ? "" : "s", found, total)
}

// Pinned charts get a small cross at their centre in the UV view; `px`: one
// screen pixel in UV units.
chart_edit_draw_uv :: proc(app: ^App, px: f32) {
	for p in app.edit.pins {
		if len(p.uvs) == 0 do continue
		lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
		for uv in p.uvs { lo = linalg.min(lo, uv); hi = linalg.max(hi, uv) }
		c := (lo + hi) / 2
		s := 6 * px
		rl.DrawLine3D({c.x - s, c.y, 0.7}, {c.x + s, c.y, 0.7}, theme.selection)
		rl.DrawLine3D({c.x, c.y - s, 0.7}, {c.x, c.y + s, 0.7}, theme.selection)
		rl.DrawLine3D({c.x - s, c.y - s, 0.7}, {c.x + s, c.y + s, 0.7}, theme.selection)
		rl.DrawLine3D({c.x - s, c.y + s, 0.7}, {c.x + s, c.y - s, 0.7}, theme.selection)
	}
}

// The selection's line at the top of the UV view: what it carries, and its
// buttons. `sp` starts on the line below the title.
chart_edit_header :: proc(app: ^App, area_uv: rl.Rectangle) {
	app.edit.header = {}
	sel := chart_selection(app)
	if sel == nil do return
	r, _ := displayed(app)
	charts, faces := selection_size(app)
	own := ""
	mixed := false
	for ch, f in r.face_chart do if ch >= 0 && sel[ch] {
		name := ""
		if f < len(app.face_tex) do if x := app.face_tex[f]; x >= 0 do name = app.part_tex[x].name
		if own == "" && !mixed do own = name
		else if name != own do mixed = true
	}
	tex := mixed ? tr("several textures") : own != "" ? own : tr("the model's texture")
	pinned := 0
	if app.has_result do for s, ch in sel do if s && pin_of_chart(app, &app.result, i32(ch)) >= 0 do pinned += 1
	pin_note := pinned == 0 ? "" : pinned == charts ? fmt.tprintf("  %s", tr("pinned")) : fmt.tprintf(tr("  %d pinned"), pinned)
	title := charts == 1 ? fmt.tprintf(tr("chart %d  (%d triangles)  %s%s"), r.face_chart[app.sel_face], faces, tex, pin_note) : fmt.tprintf(tr("%d charts  (%d triangles)  %s%s"), charts, faces, tex, pin_note)
	draw_text(title, area_uv.x + 10, area_uv.y + 28, SMALL_SIZE, ACCENT)
	sp := panel_begin(area_uv.x + 10, area_uv.y + 48, area_uv.width - 20, 0)
	sp.used = true
	sp.x = sp.x0
	any_tex := mixed || own != ""
	if panel_button(&sp, "Remove texture", "Show the model's texture on the selected charts again (Del).", any_tex) do clear_chart_texture(app)
	if panel_button(&sp, "Select none", "Clear the selection (Esc, or click empty space). A texture dropped anywhere but onto a chart then goes on the whole model.") {
		select_none(app)
		build_gpu(app)
	}
	ui_why = "unwrap first: edits change OzoneUV's result"
	if panel_button(&sp, "90°", "Turn the selection a quarter counter-clockwise (Q; Shift+Q clockwise).", app.has_result) do edit_rotate90(app, 1)
	if panel_button(&sp, pinned == charts && charts > 0 ? "Unpin" : "Pin", "Pin the selected charts (L): the next unwrap puts them back exactly here if their faces are unchanged, and moves other charts out of their way. Kept in <model>.ozoneuv.", app.has_result) do pin_toggle(app)
	if panel_button(&sp, "Re-pack selection", "Pack only the selected charts into the free space of their UDIM tile, at their current size; all other charts stay where they are.", app.has_result) do repack_selection(app)
	// UDIM tiles: the selection one tile over (Ctrl+arrow keys).
	if panel_button(&sp, "← Tile", "Move the selected charts one UDIM tile to the left (Ctrl+Left), at the same size; into the free space there if they would overlap charts. Not left of 1001.", app.has_result) do edit_to_tile(app, {-1, 0})
	if panel_button(&sp, "Tile →", "Move the selected charts one UDIM tile to the right (Ctrl+Right): 1001 -> 1002 ... up to 1010, ten in a row.", app.has_result) do edit_to_tile(app, {1, 0})
	if panel_button(&sp, "Tile ↑", "Move the selected charts one UDIM tile up (Ctrl+Up): 1001 -> 1011.", app.has_result) do edit_to_tile(app, {0, 1})
	if panel_button(&sp, "Tile ↓", "Move the selected charts one UDIM tile down (Ctrl+Down). Not below the first row (1001..1010).", app.has_result) do edit_to_tile(app, {0, -1})
	ui_why = ""
	app.edit.header = {sp.x0, area_uv.y + 48, sp.w, sp.y + ROW_H - (area_uv.y + 48)}
}

// Moves the selected charts one UDIM tile over (d: column / row steps), at the
// same place within the tile; where they then overlap charts of that tile,
// they are packed into its free space instead. Never left of or below 1001,
// at most 10 x 10 tiles (UDIMs grow right and up).
edit_to_tile :: proc(app: ^App, d: [2]int) {
	sel := chart_selection(app)
	verts := selection_vertices(app)
	if sel == nil || len(verts) == 0 || !app.has_result do return
	uvs := app.result.uvs
	lo, hi := bounds_of(uvs, verts)
	from := tile_of((lo + hi) / 2)
	to := [2]int{clamp(from.x + d.x, 0, 9), clamp(from.y + d.y, 0, 9)}
	if to == from {
		set_status(app, "Tile %d is at the edge: UDIM tiles start at 1001 and go 10 to the right and 10 up", tile_udim(from))
		return
	}
	edit_push_undo(app)
	shift := [2]f32{f32(to.x - from.x), f32(to.y - from.y)}
	for v in verts do uvs[v] += shift
	// The charts there move out of the selection's way (push_aside); where they
	// find no room, the selection goes into the tile's free space instead.
	pushed, push_ok := push_aside(app, sel, to)
	overlap := pushed > 0
	packed := push_ok
	if overlap && !push_ok {
		_, ok := pack_into_free_space(&app.result, sel, app.params.resolution, app.params.padding, app.params.rotate, to)
		packed = ok
	}
	// UDIM numbering without gaps: a tile left empty, or one far off, closes up.
	compact_tiles(app)
	lo2, hi2 := bounds_of(uvs, verts)
	to = tile_of((lo2 + hi2) / 2) // where the selection is now
	refresh_pins_of_selection(app, false)
	measure_after_edit(app)
	build_gpu(app)
	n, _ := selection_size(app)
	switch {
	case !overlap: set_status(app, "Moved %d chart%s to tile %d  -  Ctrl+Z undoes it", n, n == 1 ? "" : "s", tile_udim(to))
	case push_ok: set_status(app, "Moved %d chart%s to tile %d; %d chart%s there moved out of the way  -  Ctrl+Z undoes it", n, n == 1 ? "" : "s", tile_udim(to), pushed, pushed == 1 ? "" : "s")
	case packed: set_status(app, "Moved %d chart%s to tile %d, into its free space  -  Ctrl+Z undoes it", n, n == 1 ? "" : "s", tile_udim(to))
	case: set_status(app, "Moved %d chart%s to tile %d: they overlap charts there (no free space big enough; T scales them down)  -  Ctrl+Z undoes it", n, n == 1 ? "" : "s", tile_udim(to))
	}
}

// A UDIM layout (more than one tile, or Target UDIM): moved charts may land
// on others.
udim_layout :: proc(app: ^App) -> bool { return app.has_result && (app.result.tiles > 1 || target_of(app.params) == .Udim) }

// The charts of `tile` that the selection now lies on move out of its way:
// into that tile's free space, else into the next tile to the right with room
// (UDIMs grow right). Stacked copies stay where they are (they share texels on
// purpose). pushed: how many had to move; ok: false when they found no room
// (then nothing moved).
push_aside :: proc(app: ^App, sel: []bool, tile: [2]int) -> (pushed: int, ok: bool) {
	r := &app.result
	n := len(sel)
	stacked := make([]bool, n, context.temp_allocator)
	if r.face_stacked != nil do for ch, t in r.face_chart do if ch >= 0 && int(ch) < n && t < len(r.face_stacked) && r.face_stacked[t] do stacked[ch] = true
	// Quick test first (rasterising every chart at the texture size takes long):
	// only charts whose bounding box, grown by the padding, meets the
	// selection's can be in its way.
	lo := make([][2]f32, n, context.temp_allocator)
	hi := make([][2]f32, n, context.temp_allocator)
	for i in 0 ..< n { lo[i] = {max(f32), max(f32)}; hi[i] = {-max(f32), -max(f32)} }
	for ch, t in r.face_chart do if ch >= 0 && int(ch) < n do for k in 0 ..< 3 {
		uv := r.uvs[r.uv_index[3 * t + k]]
		lo[ch] = linalg.min(lo[ch], uv); hi[ch] = linalg.max(hi[ch], uv)
	}
	slo, shi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	for s, i in sel do if s && lo[i].x <= hi[i].x { slo = linalg.min(slo, lo[i]); shi = linalg.max(shi, hi[i]) }
	grow := f32(app.params.padding + 1) / f32(max(app.params.resolution, 16))
	near := false
	for i in 0 ..< n {
		if sel[i] || stacked[i] || lo[i].x > hi[i].x do continue
		if lo[i].x <= shi.x + grow && hi[i].x >= slo.x - grow && lo[i].y <= shi.y + grow && hi[i].y >= slo.y - grow { near = true; break }
	}
	if !near do return 0, true
	hits := charts_overlapping(r^, sel, app.params.resolution, app.params.padding, tile)
	moving := make([]bool, n, context.temp_allocator)
	for h, i in hits do if h && i < n && !sel[i] && !stacked[i] { moving[i] = true; pushed += 1 }
	if pushed == 0 do return 0, true
	// This tile's free space, else a fresh tile after the last one in use.
	if _, placed := pack_into_free_space(r, moving, app.params.resolution, app.params.padding, app.params.rotate, tile); placed do return pushed, true
	_, used := chart_tiles(r)
	last := 0
	for t in used do last = max(last, tile_udim(t) - 1001)
	if last + 1 >= 100 do return pushed, false
	fresh := [2]int{(last + 1) % 10, (last + 1) / 10}
	if _, placed := pack_into_free_space(r, moving, app.params.resolution, app.params.padding, app.params.rotate, fresh); placed do return pushed, true
	return pushed, false
}

// UDIM numbering without gaps: the tiles holding charts are renumbered in
// UDIM order as 1001, 1002, 1003... (ten per row), each chart moved with its
// tile. Run after every chart edit in a UDIM layout, so a tile emptied by a
// move (or a selection sent to a far tile) leaves no hole. Stacked copies are
// left where they are (moved by U + 1 / V + 1 on purpose, outside the tiles in
// use). Returns how many tiles moved.
compact_tiles :: proc(app: ^App) -> (moved: int) {
	r := &app.result
	n := 0
	for ch in r.face_chart do n = max(n, int(ch) + 1)
	if n == 0 do return 0
	verts := make([][dynamic]u32, n, context.temp_allocator)
	stacked := make([]bool, n, context.temp_allocator)
	seen := make([]bool, len(r.uvs), context.temp_allocator)
	for ch, t in r.face_chart do if ch >= 0 {
		if r.face_stacked != nil && t < len(r.face_stacked) && r.face_stacked[t] do stacked[ch] = true
		for k in 0 ..< 3 {
			v := r.uv_index[3 * t + k]
			if seen[v] do continue
			seen[v] = true
			if verts[ch] == nil do verts[ch] = make([dynamic]u32, context.temp_allocator)
			append(&verts[ch], v)
		}
	}
	tile := make([][2]int, n, context.temp_allocator)
	used: [100]bool
	for vs, ch in verts {
		if len(vs) == 0 || stacked[ch] do continue
		lo, hi := bounds_of(r.uvs, vs[:])
		tile[ch] = tile_of((lo + hi) / 2)
		used[tile[ch].y * 10 + tile[ch].x] = true
	}
	// Old tile (by UDIM order) -> its place in the gapless sequence.
	to: [100][2]int
	k := 0
	for i in 0 ..< 100 do if used[i] {
		to[i] = {k % 10, k / 10}
		if to[i] != {i % 10, i / 10} do moved += 1
		k += 1
	}
	if moved == 0 do return 0
	for vs, ch in verts {
		if len(vs) == 0 || stacked[ch] do continue
		old := tile[ch]
		nt := to[old.y * 10 + old.x]
		d := [2]f32{f32(nt.x - old.x), f32(nt.y - old.y)}
		if d != {} do for v in vs do r.uvs[v] += d
	}
	return
}


udim_close_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("UDIM tiles close up")
	// Three one-triangle charts in 1001, 1002, 1003; the one in 1002 is moved up to 1012.
	app: App
	r := &app.result
	r.uvs = make([][2]f32, 9, context.temp_allocator)
	r.uv_index = make([]u32, 9, context.temp_allocator)
	r.face_chart = make([]i32, 3, context.temp_allocator)
	for c in 0 ..< 3 {
		r.face_chart[c] = i32(c)
		for k in 0 ..< 3 {
			r.uv_index[3 * c + k] = u32(3 * c + k)
			r.uvs[3 * c + k] = {f32(c) + 0.2 + 0.3 * f32(k % 2), 0.2 + 0.3 * f32(k / 2)}
		}
	}
	for k in 3 ..< 6 do r.uvs[k].y += 1
	closed := compact_tiles(&app)
	t2 := tile_of(r.uvs[6])
	t1 := tile_of(r.uvs[3])
	// 1001, 1003, 1012 in use: renumbered 1001, 1002, 1003.
	check(failures, closed == 2 && t2 == {1, 0} && t1 == {2, 0}, "gapless numbering: 1003 becomes 1002 (%v), 1012 becomes 1003 (%v); %d tiles moved", t2, t1, closed)
}

// Autotest OZONE_GTIMING=1: picks up the largest chart with G, moves it over
// `frames` frames (as a drag does, building the view each frame), places it
// (left click) and prints how long each part took.
edit_timing_test :: proc(app: ^App, frames: int) {
	r := &app.result
	count := make([]int, r.chart_count + 1, context.temp_allocator)
	for ch in r.face_chart do if ch >= 0 do count[ch] += 1
	big := 0
	for c, i in count do if c > count[big] do big = i
	face := -1
	for ch, f in r.face_chart do if int(ch) == big { face = f; break }
	select_face(app, face, false)
	lo, hi := bounds_of(r.uvs, selection_vertices(app))
	start := (lo + hi) / 2
	t0 := time.tick_now()
	edit_begin(app, .Move, start)
	t1 := time.tick_now()
	for k in 0 ..< frames do edit_update(app, start + {0.3 * f32(k) / f32(max(frames, 1)), 0.1}, false)
	t2 := time.tick_now()
	edit_end(app, true)
	t3 := time.tick_now()
	ms :: proc(a, b: time.Tick) -> f64 { return time.duration_milliseconds(time.tick_diff(a, b)) }
	fmt.printfln("gtiming: density %.4g, %d triangles, %d charts, %d tiles; begin %.1f ms, per frame %.1f ms, place %.1f ms; %s",
		r.texel_density, triangle_count(app.mesh), r.chart_count, r.tiles, ms(t0, t1), ms(t1, t2) / f64(max(frames, 1)), ms(t2, t3), app.status)
}

// Autotest OZONE_GSTRESS=<n>: n G / R / T edits on random charts, each moved
// onto a random place among the tiles in use (often onto other charts) and
// placed, as clicks would (sometimes also Ctrl+arrows); prints each step,
// to find crashes. docs/gui.md.
edit_stress_test :: proc(app: ^App, n: int) {
	rng: u64 = 0x1234567
	rnd :: proc(s: ^u64) -> f32 { s^ = s^ * 6364136223846793005 + 1442695040888963407; return f32(s^ >> 40) / f32(1 << 24) }
	for step in 0 ..< n {
		r := &app.result
		if r.chart_count == 0 do return
		ch := int(rnd(&rng) * f32(r.chart_count)) % max(r.chart_count, 1)
		face := -1
		for c, f in r.face_chart do if int(c) == ch { face = f; break }
		if face < 0 do continue
		select_face(app, face, false)
		if rnd(&rng) < 0.3 { // a second chart, as Ctrl+click
			ch2 := int(rnd(&rng) * f32(r.chart_count)) % max(r.chart_count, 1)
			for c, f in r.face_chart do if int(c) == ch2 { select_face(app, f, true); break }
		}
		verts := selection_vertices(app)
		if len(verts) == 0 do continue
		lo, hi := bounds_of(r.uvs, verts)
		start := (lo + hi) / 2
		_, used := chart_tiles(r)
		t := used[int(rnd(&rng) * f32(len(used))) % len(used)]
		target := [2]f32{f32(t.x) + rnd(&rng), f32(t.y) + rnd(&rng)}
		mode := Edit_Mode.Move
		k := rnd(&rng)
		if k > 0.8 do mode = .Rotate
		else if k > 0.65 do mode = .Scale
		fmt.printfln("gstress %d: %v chart %d (+%d) to tile %d", step, mode, ch, len(app.edit.sel_more), tile_udim(t))
		edit_begin(app, mode, start)
		for f in 1 ..= 5 do edit_update(app, start + (target - start) * f32(f) / 5, false)
		edit_end(app, true)
		fmt.println("  placed:", app.status)
		if rnd(&rng) < 0.15 { // Ctrl+arrows too
			edit_to_tile(app, {rnd(&rng) < 0.5 ? 1 : -1, 0})
			fmt.printfln("gstress %d: to tile: %s", step, app.status)
		}
	}
	fmt.println("gstress: done")
}
