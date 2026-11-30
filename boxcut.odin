package ozone

// Cutting charts so they pack tighter, after Box Cutter (M. Limper,
// N. Vining, A. Sheffer, "Box Cutter: Atlas Refinement for Efficient Packing
// via Void Elimination", ACM TOG 37(4), SIGGRAPH 2018).
//
// The cuts only split charts: every triangle keeps its UVs, so distortion is
// exactly the same and the texture stays continuous across the new seams (up
// to a move of the pieces). Each round:
//   1. pack (the quick coarse estimate) and find the largest empty boxes:
//      - global: in the packed square;
//      - local: inside each chart's own box, with the chart turned so its
//        outline lines up with the axes (smallest L1 length of its boundary
//        edges, as in the paper);
//      - long charts (our addition): a chart longer than half the square
//        sets the scale for everything else, and leaves no empty box inside
//        its own box (a band around a lid), so it gets a cut across the middle;
//   2. each box side is a cut line. It is moved within 5% to where the cut
//      costs least, measured with the cutter's own seam cost (creases and
//      hidden places are cheap, Keep areas very expensive). A piece narrower
//      than 1% of the square is not cut off. Charts of round objects are never
//      cut (one seam, or two mirrored halves);
//   3. every candidate is executed and packed. The best one by the paper's
//      score s = p / b^α (α = 0.2; p the fill, b the seam cost relative to
//      the start; the paper divides by the atlas side instead, which is the
//      same up to a constant factor) is kept, if it improves
//      on the current layout and stays within the seam budget
//      (Few: +30%, More: +50% of the original seam cost; the paper's
//      table limits).
// The rounds stop when no candidate improves the score.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:os"
import "core:slice"
import "core:thread"
import "core:time"

Pack_Cuts :: enum i32 { Off, Few, More }
PACK_CUT_NAMES := []string{"Off", "Few", "More"}

@(private = "file")
BC_ALPHA :: 0.2 // score s = p / b^α (the paper's α, section 3.2)

@(private = "file")
BC_MAX_CHARTS :: 600 // above this, many small charts already fill the gaps (no gain on the test models) and each estimate is slow

// A cut line: in the atlas (global) or in one chart's turned frame (local).
@(private = "file")
Cut_Line :: struct {
	global: bool,
	chart:  i32,  // local: the chart
	angle:  f64,  // local: the frame's rotation
	axis:   int,  // 0: the line x = pos; 1: y = pos
	pos:    f64,
	span:   f64,  // range of the 5% line search (5% of the box or chart side)
	kind:   string,
	round:  bool, // the one mirrored cut of a round object's chart
	group:  int,  // lines from the same void box: only the cheapest is tried
}

@(private = "file")
Work :: struct {
	c:    Uv_Charts,
	twin:   []i32,  // per corner: the corner across the edge in the same chart, or -1
	halved: []bool, // per face: its round object's chart already had its mirrored cut
}

@(private = "file")
work_destroy :: proc(w: ^Work) {
	uv_charts_destroy(&w.c)
	delete(w.twin); delete(w.halved)
	w^ = {}
}

@(private = "file")
work_clone :: proc(w: Work) -> (o: Work) {
	o.c = uv_charts_clone(w.c)
	o.twin = make([]i32, len(w.twin))
	copy(o.twin, w.twin)
	o.halved = make([]bool, len(w.halved))
	copy(o.halved, w.halved)
	return
}

// Edges inside a chart: both faces in the chart and sharing both chart vertices.
@(private = "file")
build_twins :: proc(m: Mesh, c: Uv_Charts) -> []i32 {
	nc := len(c.uv_index)
	twin := make([]i32, nc)
	for &t in twin do t = -1
	first := make(map[[2]u32]i32, nc / 2, context.temp_allocator)
	for k in 0 ..< nc {
		a, b := m.indices[k], m.indices[k - k % 3 + (k + 1) % 3]
		key := [2]u32{min(a, b), max(a, b)}
		o, found := first[key]
		if !found { first[key] = i32(k); continue }
		oo := int(o)
		if c.face_chart[k / 3] != c.face_chart[oo / 3] do continue
		// Same chart vertices at both ends (the corner order is reversed).
		ka, kb := c.uv_index[k], c.uv_index[k - k % 3 + (k + 1) % 3]
		oa, ob := c.uv_index[oo], c.uv_index[oo - oo % 3 + (oo + 1) % 3]
		if ka == ob && kb == oa { twin[k] = o; twin[oo] = i32(k) }
	}
	return twin
}

@(private = "file")
cost_of :: #force_inline proc(m: Mesh, c: Uv_Charts, k: int) -> f64 {
	if c.edge_cost != nil do return f64(c.edge_cost[k])
	return f64(linalg.length(m.positions[m.indices[k - k % 3 + (k + 1) % 3]] - m.positions[m.indices[k]]))
}

// Total seam cost: every boundary edge of every chart.
@(private = "file")
boundary_cost :: proc(m: Mesh, w: Work) -> (b: f64) {
	for t, k in w.twin do if t < 0 do b += cost_of(m, w.c, k)
	return
}

// Turn of a chart that best lines its outline up with the axes: the smallest
// E(θ) = Σ |u_i(θ)| + |v_i(θ)| over its boundary edge vectors, each first
// averaged with its two neighbours along the boundary to ignore
// high-frequency detail; θ by brute force in 1° steps (Box Cutter, 3.2.1).
@(private = "file")
l1_frame :: proc(w: Work, faces: []i32) -> f64 {
	// Boundary edges, and for each the boundary edge that starts where it ends.
	Bedge :: struct { a, b: u32, v: [2]f64 }
	edges := make([dynamic]Bedge, context.temp_allocator)
	starting := make(map[u32]int, 64, context.temp_allocator)
	for f in faces do for k in 0 ..< 3 {
		ci := 3 * int(f) + k
		if w.twin[ci] >= 0 do continue
		a := w.c.uv_index[ci]
		b := w.c.uv_index[3 * int(f) + (k + 1) % 3]
		pa, pb := w.c.uvs[a], w.c.uvs[b]
		starting[a] = len(edges)
		append(&edges, Bedge{a, b, {f64(pb.x - pa.x), f64(pb.y - pa.y)}})
	}
	prev := make([]int, len(edges), context.temp_allocator)
	for &p in prev do p = -1
	for e, i in edges do if j, found := starting[e.b]; found do prev[j] = i
	vecs := make([][2]f64, len(edges), context.temp_allocator)
	for e, i in edges {
		v := e.v
		if p := prev[i]; p >= 0 do v += edges[p].v
		if nx, found := starting[e.b]; found do v += edges[nx].v
		vecs[i] = v
	}
	best, best_e := 0.0, max(f64)
	for deg in 0 ..< 90 {
		a := f64(deg) * math.PI / 180
		co, si := math.cos(a), math.sin(a)
		e: f64
		for v in vecs do e += abs(v.x * co - v.y * si) + abs(v.x * si + v.y * co)
		if e < best_e { best_e, best = e, a }
	}
	return best
}

@(private = "file")
rot :: #force_inline proc(uv: [2]f32, a: f64) -> [2]f64 {
	co, si := math.cos(a), math.sin(a)
	return {f64(uv.x) * co - f64(uv.y) * si, f64(uv.x) * si + f64(uv.y) * co}
}

// Largest empty axis-aligned rectangles in a grid (true = taken), largest
// first; each found box is filled before the next search, so they don't
// repeat. Boxes below `min_area` cells are dropped.
@(private = "file")
void_boxes :: proc(taken: []bool, w, h: int, n: int, min_area: int) -> [][4]int {
	grid := make([]bool, len(taken), context.temp_allocator)
	copy(grid, taken)
	heights := make([]int, w, context.temp_allocator)
	stack := make([dynamic]int, context.temp_allocator)
	out := make([dynamic][4]int, context.temp_allocator)
	for _ in 0 ..< n {
		best := [4]int{}
		best_area := 0
		for &x in heights do x = 0
		for y in 0 ..< h {
			for x in 0 ..< w do heights[x] = grid[y * w + x] ? 0 : heights[x] + 1
			// Largest rectangle under the histogram (monotone stack).
			clear(&stack)
			for x := 0; x <= w; x += 1 {
				cur := x < w ? heights[x] : 0
				for len(stack) > 0 && heights[stack[len(stack) - 1]] >= cur {
					top := pop(&stack)
					hh := heights[top]
					left := len(stack) > 0 ? stack[len(stack) - 1] + 1 : 0
					area := hh * (x - left)
					if area > best_area { best_area = area; best = {left, y - hh + 1, x, y + 1} } // x0, y0, x1, y1 (exclusive)
				}
				if x < w do append(&stack, x)
			}
		}
		if best_area < max(min_area, 1) do break
		append(&out, best)
		for y in best[1] ..< best[3] do for x in best[0] ..< best[2] do grid[y * w + x] = true
	}
	return out[:]
}

// The faces of every chart (temp).
@(private = "file")
faces_by_chart :: proc(c: Uv_Charts) -> [][]i32 {
	n := c.chart_count
	count := make([]int, n + 1, context.temp_allocator)
	for ch in c.face_chart do if ch >= 0 do count[ch + 1] += 1
	for i in 1 ..= n do count[i] += count[i - 1]
	all := make([]i32, len(c.face_chart), context.temp_allocator)
	fill := make([]int, n, context.temp_allocator)
	for ch, f in c.face_chart do if ch >= 0 { all[count[ch] + fill[ch]] = i32(f); fill[ch] += 1 }
	out := make([][]i32, n, context.temp_allocator)
	for ch in 0 ..< n do out[ch] = all[count[ch]:count[ch + 1]]
	return out
}

// Where a face's centre lies along the line's axis, in the line's frame.
@(private = "file")
face_coord :: proc(w: Work, l: Cut_Line, lay: ^Coarse_Layout, f: i32) -> f64 {
	cen: [2]f64
	ch := w.c.face_chart[f]
	for k in 0 ..< 3 {
		uv := w.c.uvs[w.c.uv_index[3 * int(f) + k]]
		if l.global {
			pl := lay.placed[ch]
			q := rot(uv, pl.angle) * lay.gscale - lay.lo[ch] + {f64(pl.x), f64(pl.y)}
			cen += q
		} else {
			cen += rot(uv, l.angle)
		}
	}
	return cen[l.axis] / 3
}

// The charts a line at `pos` would cut, with each face's side (true = beyond
// the line), the cost of the cut and whether every cut leaves pieces of at
// least `min_piece` (frame units) on both sides. Charts whose pieces would
// be too small, or which belong to round objects, are left out.
@(private = "file")
Plan :: struct {
	charts: [dynamic]i32,
	cost:   f64,
}

@(private = "file")
plan_cut :: proc(m: Mesh, w: Work, l: Cut_Line, pos: f64, lay: ^Coarse_Layout, by_chart: [][]i32, coords: []f64, min_piece: f64) -> (p: Plan) {
	p.charts = make([dynamic]i32, context.temp_allocator)
	charts: []i32
	single := [1]i32{l.chart}
	if l.global {
		all := make([]i32, w.c.chart_count, context.temp_allocator)
		for &x, i in all do x = i32(i)
		charts = all
	} else {
		charts = single[:]
	}
	for ch in charts {
		faces := by_chart[ch]
		if len(faces) < 2 do continue
		if w.c.no_cut != nil && w.c.no_cut[faces[0]] && !l.round do continue
		lo, hi := max(f64), -max(f64)
		for f in faces { lo = min(lo, coords[f]); hi = max(hi, coords[f]) }
		if pos - lo < min_piece || hi - pos < min_piece do continue
		cost: f64
		for f in faces do for k in 0 ..< 3 {
			ci := 3 * int(f) + k
			t := w.twin[ci]
			if t < 0 || int(t) < ci do continue
			if (coords[f] >= pos) != (coords[int(t) / 3] >= pos) do cost += cost_of(m, w.c, ci)
		}
		append(&p.charts, ch)
		p.cost += cost
	}
	return
}

// Splits the planned charts at `pos`: the faces beyond the line, and any
// piece no longer connected, become charts of their own. Corners keep their
// UVs; shared vertices are duplicated.
@(private = "file")
execute_cut :: proc(w: ^Work, by_chart: [][]i32, charts: []i32, pos: f64, coords: []f64, halve: bool) {
	parent := make(map[i32]i32, 64, context.temp_allocator)
	find :: proc(parent: ^map[i32]i32, x: i32) -> i32 {
		x := x
		for {
			p := parent[x] or_else x
			if p == x do return x
			gp := parent[p] or_else p
			parent[x] = gp
			x = p
		}
	}
	for ch in charts {
		faces := by_chart[ch]
		clear(&parent)
		for f in faces do for k in 0 ..< 3 {
			ci := 3 * int(f) + k
			t := w.twin[ci]
			if t < 0 do continue
			g := t / 3
			if (coords[f] >= pos) != (coords[g] >= pos) do continue
			a, b := find(&parent, f), find(&parent, g)
			if a != b do parent[max(a, b)] = min(a, b) // the smaller face is the root
		}
		// Components in order of their first face; the first keeps the chart id.
		label := make(map[i32]i32, 8, context.temp_allocator)
		new_of := make([]i32, len(faces), context.temp_allocator)
		for f, i in faces {
			root := find(&parent, f)
			id, found := label[root]
			if !found {
				id = len(label) == 0 ? ch : i32(w.c.chart_count)
				if len(label) > 0 do w.c.chart_count += 1
				label[root] = id
			}
			new_of[i] = id
		}
		for f, i in faces do w.c.face_chart[f] = new_of[i]
		if halve do for f in faces do w.halved[f] = true
		// Edges between different pieces become boundary.
		for f in faces do for k in 0 ..< 3 {
			ci := 3 * int(f) + k
			t := w.twin[ci]
			if t >= 0 && w.c.face_chart[f] != w.c.face_chart[t / 3] { w.twin[ci] = -1; w.twin[t] = -1 }
		}
		// New pieces get their own copies of the vertices.
		dup := make(map[[2]i64]u32, 64, context.temp_allocator)
		for f in faces {
			lab := w.c.face_chart[f]
			if lab == ch do continue
			for k in 0 ..< 3 {
				ci := 3 * int(f) + k
				v := w.c.uv_index[ci]
				key := [2]i64{i64(v), i64(lab)}
				nv, found := dup[key]
				if !found {
					nv = u32(len(w.c.uvs))
					append(&w.c.uvs, w.c.uvs[v])
					append(&w.c.src, w.c.src[v])
					dup[key] = nv
				}
				w.c.uv_index[ci] = nv
			}
		}
	}
}

// Candidate lines for one round.
@(private = "file")
candidates :: proc(m: Mesh, w: Work, lay: ^Coarse_Layout, by_chart: [][]i32, res: i32) -> []Cut_Line {
	out := make([dynamic]Cut_Line, context.temp_allocator)
	N :: 4
	// Global voids, in the coarse packed square.
	if lay.owner != nil {
		r := int(lay.res)
		taken := make([]bool, r * r, context.temp_allocator)
		for o, i in lay.owner do taken[i] = o >= 0
		for b, bi in void_boxes(taken, r, r, N, r * r / 100) {
			// The box's sides that lie inside the square are cut lines.
			sides := [4]struct { axis: int, pos: int }{{0, b[0]}, {0, b[2]}, {1, b[1]}, {1, b[3]}}
			for s in sides {
				if s.pos <= 0 || s.pos >= r do continue
				append(&out, Cut_Line{global = true, axis = s.axis, pos = f64(s.pos), span = 0.05 * f64(r), kind = "global void", group = bi})
			}
		}
	}
	// Local voids: inside each chart's turned bounding box.
	Local :: struct { chart: i32, angle: f64, box: [4]f64, area: f64 }
	locals := make([dynamic]Local, context.temp_allocator)
	G :: 48
	for faces, ch in by_chart {
		if len(faces) < 8 do continue
		if w.c.no_cut != nil && w.c.no_cut[faces[0]] do continue
		a := l1_frame(w, faces)
		lo, hi := [2]f64{max(f64), max(f64)}, [2]f64{-max(f64), -max(f64)}
		for f in faces do for k in 0 ..< 3 {
			q := rot(w.c.uvs[w.c.uv_index[3 * int(f) + k]], a)
			lo = linalg.min(lo, q); hi = linalg.max(hi, q)
		}
		ext := hi - lo
		if ext.x <= 0 || ext.y <= 0 do continue
		cell := max(ext.x, ext.y) / G
		gw, gh := max(int(math.ceil(ext.x / cell)), 1), max(int(math.ceil(ext.y / cell)), 1)
		taken := make([]bool, gw * gh, context.temp_allocator)
		for f in faces {
			p: [3][2]f64
			for k in 0 ..< 3 do p[k] = (rot(w.c.uvs[w.c.uv_index[3 * int(f) + k]], a) - lo) / cell
			x0 := clamp(int(math.floor(min(p[0].x, p[1].x, p[2].x))), 0, gw - 1)
			x1 := clamp(int(math.floor(max(p[0].x, p[1].x, p[2].x))), 0, gw - 1)
			y0 := clamp(int(math.floor(min(p[0].y, p[1].y, p[2].y))), 0, gh - 1)
			y1 := clamp(int(math.floor(max(p[0].y, p[1].y, p[2].y))), 0, gh - 1)
			// Cells by bounding box: coarse, but conservative.
			for y in y0 ..= y1 do for x in x0 ..= x1 do taken[y * gw + x] = true
		}
		boxes := void_boxes(taken, gw, gh, 1, gw * gh / 25)
		if len(boxes) == 0 do continue
		b := boxes[0]
		box := [4]f64{lo.x + f64(b[0]) * cell, lo.y + f64(b[1]) * cell, lo.x + f64(b[2]) * cell, lo.y + f64(b[3]) * cell}
		area := (box[2] - box[0]) * (box[3] - box[1]) * lay.scale * lay.scale // in full-size texels
		append(&locals, Local{i32(ch), a, box, area})
	}
	slice.sort_by(locals[:], proc(a, b: Local) -> bool { return a.area > b.area || (a.area == b.area && a.chart < b.chart) })
	for l, li in locals[:min(len(locals), N)] {
		// The box's inner sides (those not on the chart's own outline box).
		sides := [4]struct { axis: int, pos: f64 }{{0, l.box[0]}, {0, l.box[2]}, {1, l.box[1]}, {1, l.box[3]}}
		for s in sides {
			span := 0.05 * (s.axis == 0 ? l.box[2] - l.box[0] : l.box[3] - l.box[1])
			append(&out, Cut_Line{chart = l.chart, angle = l.angle, axis = s.axis, pos = s.pos, span = span, kind = "local void", group = 100 + li})
		}
	}
	// Long charts: longer than half the square at the current scale. A chart
	// of a round object (a band around a lid) may be cut once, exactly across
	// its middle: the new seam mirrors the one it already has, which the
	// round-object rule allows (one seam, or two mirrored).
	for faces, ch in by_chart {
		if len(faces) < 2 do continue
		round := w.c.no_cut != nil && w.c.no_cut[faces[0]]
		if round && w.halved[faces[0]] do continue
		a := l1_frame(w, faces)
		lo, hi := [2]f64{max(f64), max(f64)}, [2]f64{-max(f64), -max(f64)}
		for f in faces do for k in 0 ..< 3 {
			q := rot(w.c.uvs[w.c.uv_index[3 * int(f) + k]], a)
			lo = linalg.min(lo, q); hi = linalg.max(hi, q)
		}
		ext := hi - lo
		axis := ext.x >= ext.y ? 0 : 1
		if ext[axis] * lay.scale < 0.5 * f64(res) do continue
		append(&out, Cut_Line{chart = i32(ch), angle = a, axis = axis, pos = (lo[axis] + hi[axis]) / 2, span = round ? 0 : 0.1 * ext[axis], kind = "long chart", round = round, group = 1000 + ch})
	}
	return out[:]
}

// Cuts charts that hold the packing back. Returns the new charts (when
// cuts > 0; the caller destroys them), the number of cuts made and the
// seam cost after them relative to before.
box_cut :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params) -> (out: Uv_Charts, cuts: int, seam_ratio: f64) {
	if params.pack_cuts == .Off || c.chart_count == 0 || c.chart_count > BC_MAX_CHARTS do return
	trace := os.get_env("OZONE_TRACE", context.temp_allocator) != ""
	t_start := time.tick_now()
	budget := params.pack_cuts == .More ? 1.5 : 1.3
	poly_first := polygon_first_face(m, context.temp_allocator) // the file's polygons (quads.odin), nil if none
	res := i32(max(params.resolution, 16))

	w := Work{c = uv_charts_clone(c)}
	{
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena)
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)
		w.twin = build_twins(m, w.c)
		w.halved = make([]bool, len(w.c.face_chart), context.allocator)
	}
	defer work_destroy(&w)
	b0 := boundary_cost(m, w)
	if b0 <= 0 do b0 = 1
	lay := pack_estimate_layout(m, w.c, params)
	defer coarse_layout_destroy(&lay)
	if lay.scale <= 0 do return
	score :: proc(scale, b, b0: f64) -> f64 { return scale * scale * math.pow(b / b0, -BC_ALPHA) }
	cur := score(lay.scale, b0, b0)
	if trace do fmt.printfln("box cut: start scale %.5g, %d charts", lay.scale, w.c.chart_count)

	for round in 0 ..< 16 {
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena)
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)

		by_chart := faces_by_chart(w.c)
		cands := candidates(m, w, &lay, by_chart, res)
		best: Work
		have_best := false
		best_score := cur
		best_lay: Coarse_Layout
		best_kind: string
		// Every line: the cheapest valid position within its span. Then per
		// void box its two cheapest sides are packed (the paper tries a pair of
		// lines per box; packing each candidate is the costly part).
		Prepared_Cut :: struct { l: Cut_Line, pos, cost: f64, coords: []f64, min_piece: f64 }
		prepared := make([dynamic]Prepared_Cut, context.temp_allocator)
		for l in cands {
			// Face coordinates along the line's axis, in its frame.
			coords := make([]f64, len(w.c.face_chart), context.temp_allocator)
			if l.global {
				for f in 0 ..< len(coords) do coords[f] = face_coord(w, l, &lay, i32(f))
			} else {
				for f in by_chart[l.chart] do coords[f] = face_coord(w, l, &lay, f)
			}
			// The file's polygons stay whole: all their triangles take the first one's coordinate.
			if poly_first != nil do for f in 0 ..< len(coords) do coords[f] = coords[poly_first[f]]
			// 1% of the square, in the frame's units.
			min_piece := l.global ? 0.01 * f64(lay.res) : 0.01 * f64(res) / lay.scale
			best_pos, best_cost := 0.0, max(f64)
			found := false
			for i in 0 ..= 20 {
				pos := l.pos + l.span * (f64(i) / 10 - 1)
				p := plan_cut(m, w, l, pos, &lay, by_chart, coords, min_piece)
				if len(p.charts) == 0 do continue
				if p.cost < best_cost { best_cost, best_pos, found = p.cost, pos, true }
			}
			if !found do continue
			append(&prepared, Prepared_Cut{l, best_pos, best_cost, coords, min_piece})
		}
		slice.stable_sort_by(prepared[:], proc(a, b: Prepared_Cut) -> bool { return a.l.group < b.l.group || (a.l.group == b.l.group && a.cost < b.cost) })
		// The candidates to pack: the two cheapest per group, within the seam budget.
		picked := make([dynamic]int, context.temp_allocator)
		per_group := 0
		for pc, i in prepared {
			per_group = i > 0 && prepared[i - 1].l.group == pc.l.group ? per_group + 1 : 0
			if per_group < 2 do append(&picked, i)
		}
		// Packed four at a time, side by side (each estimate uses six threads,
		// but they wait on each other and on the GPU often). Only four trial
		// copies exist at once, and they are judged in the same order as one at
		// a time, so the result is the same.
		Trial :: struct { w: Work, b: f64, n: int, tl: Coarse_Layout, ok: bool, m: Mesh, params: Unwrap_Params }
		estimate :: proc(t: ^Trial) {
			arena: mem.Dynamic_Arena
			mem.dynamic_arena_init(&arena)
			defer mem.dynamic_arena_destroy(&arena)
			context.temp_allocator = mem.dynamic_arena_allocator(&arena)
			t.tl = pack_estimate_layout(t.m, t.w.c, t.params)
		}
		BATCH :: 4
		for start := 0; start < len(picked); start += BATCH {
			pair: [BATCH]Trial
			for j in 0 ..< BATCH {
				if start + j >= len(picked) do break
				pc := prepared[picked[start + j]]
				plan := plan_cut(m, w, pc.l, pc.pos, &lay, by_chart, pc.coords, pc.min_piece)
				trial := work_clone(w)
				execute_cut(&trial, by_chart, plan.charts[:], pc.pos, pc.coords, pc.l.round)
				b := boundary_cost(m, trial)
				if b > budget * b0 { work_destroy(&trial); continue }
				pair[j] = Trial{w = trial, b = b, n = len(plan.charts), ok = true, m = m, params = params}
			}
			{
				ths: [BATCH]^thread.Thread
				first := -1
				for &t, j in pair do if t.ok {
					if first < 0 { first = j; continue }
					ths[j] = thread.create_and_start_with_poly_data(&pair[j], estimate)
				}
				if first >= 0 do estimate(&pair[first])
				for th in ths do if th != nil { thread.join(th); thread.destroy(th) }
			}
			for &t, j in pair {
				if !t.ok do continue
				l := prepared[picked[start + j]].l
				s := score(t.tl.scale, t.b, b0)
				if trace do fmt.printfln("  round %d, %s: %d chart(s) cut, seam cost %.3g -> scale %.5g, score %.4g (now %.4g)", round, l.kind, t.n, t.b / b0, t.tl.scale, s, cur)
				// Kept only if the fill grows by at least 2% (the paper's minimum
				// improvement) and the score improves.
				if t.tl.scale > 0 && t.tl.scale * t.tl.scale >= 1.02 * lay.scale * lay.scale && s > best_score * 1.005 {
					if have_best { work_destroy(&best); coarse_layout_destroy(&best_lay) }
					best, best_lay, best_score, best_kind, have_best = t.w, t.tl, s, l.kind, true
				} else {
					work_destroy(&t.w)
					coarse_layout_destroy(&t.tl)
				}
			}
		}
		if !have_best do break
		work_destroy(&w)
		coarse_layout_destroy(&lay)
		w, lay, cur = best, best_lay, best_score
		cuts += 1
		if trace do fmt.printfln("box cut: round %d keeps a %s cut: scale %.5g, %d charts", round, best_kind, lay.scale, w.c.chart_count)
	}
	if trace do fmt.printfln("box cut: %d cut(s) in %.0f ms", cuts, time.duration_milliseconds(time.tick_since(t_start)))
	seam_ratio = boundary_cost(m, w) / b0
	if cuts > 0 && w.c.stack_of != nil && len(w.c.stack_of) < w.c.chart_count {
		// Charts made by cuts are not stacked.
		s := make([]i32, w.c.chart_count)
		for &x in s do x = -1
		copy(s, w.c.stack_of)
		delete(w.c.stack_of)
		w.c.stack_of = s
	}
	if cuts > 0 {
		out = w.c
		w.c = {} // handed over
	}
	return
}
