package ozone

// OzoneUV's own chart packer: puts the flattened charts into the square.
//
// - One scale for every chart, so texel density is the same everywhere
//   (rule 1 in docs/uv-rules.md). The scale is the largest at which all
//   charts fit, found by a search over whole packs.
// - Charts are drawn into a texel grid (conservative rasterisation: every
//   texel a triangle touches). The mask tested against the grid is grown by
//   the padding, so any two charts are at least `padding` texels apart, and
//   charts stay half the padding away from the atlas border.
// - Largest charts first. Each goes to the lowest place it fits (then the
//   leftmost), trying several orientations: the four turns of its
//   smallest bounding box, so irregular charts can nest into each other's
//   gaps.
// - Placement test: a mask is a list of runs (row, start, length). For a
//   candidate row the search jumps from free run to free run in the grid's
//   bit rows instead of testing every texel position, so it stays fast at
//   4096 texels.
// - "Upright": charts whose surface has a clear up direction are turned so
//   the model's up points to +V (bricks, wood grain, text stay upright).
//   Flat-lying charts (tops, floors) still turn freely.
// - Stable layout: when the charts change only because the artist painted
//   seams, the charts that are unchanged keep their place and size, and only
//   the new ones are fitted in, so a texture already painted still fits.

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import "core:fmt"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"


Packer :: enum i32 { Ozone, Xatlas }
PACKER_NAMES := []string{"OzoneUV", "xatlas"}

// Where a chart went, remembered for stable layouts.
Placed_Chart :: struct {
	angle: f64,
	x, y:  i32, // atlas texel of the chart's (rotated, scaled) bounding box corner
}

Pack_Layout :: struct {
	scale:      f64,
	resolution: int,
	padding:    int,
	rotate:     bool,
	upright:    bool,
	placed:     map[u64]Placed_Chart, // by chart key (its faces and flattened UVs)
}

pack_layout_destroy :: proc(l: ^Pack_Layout) {
	delete(l.placed)
	l^ = {}
}

@(private = "file")
Run :: struct { row, start, len: i32 }

@(private = "file")
Shape :: struct {
	w, h:  i32,   // raw size in texels
	runs:  []Run, // the mask grown by the padding (origin = raw origin - padding), longest first
	raw:   []Run, // the chart's own texels
	angle: f64,
	lo:    [2]f64, // min corner of the rotated, scaled chart
	hash:  u64,    // of the grown mask: identical shapes share search hints
}

@(private = "file")
Chart_Info :: struct {
	faces:  []i32,
	verts:  []u32,
	// What the packer draws and reserves: the chart's own triangles, and for an
	// original also its stacked copies' (they take its place, and a copy made by
	// mirrortransfer.odin can reach a little past the original's outline).
	raster_verts: []u32,
	tris:   [][3]i32, // corners as indices into raster_verts
	raster_key: u64,  // content of all of it (shape cache)
	angles: [4]f64,
	n_angles: int,
	order:  f64, // sort keys (scale-free): smallest bounding box area,
	side:   f64, // its longer side,
	area:   f64, // and the chart's own area
	key:    u64,
}

@(private = "file")
Grid :: struct {
	w, h, words: i32,
	bits:    []u64,
	max_run: []i32, // per row: the longest free run
}

@(private = "file")
next_zero :: #force_inline proc(row: []u64, p, w: i32) -> i32 {
	p := p
	for p < w {
		wi := p >> 6
		word := ~row[wi] & (~u64(0) << u64(p & 63))
		if word != 0 do return min(wi * 64 + i32(intrinsics.count_trailing_zeros(word)), w)
		p = (wi + 1) * 64
	}
	return w
}

@(private = "file")
next_one :: #force_inline proc(row: []u64, p, w: i32) -> i32 {
	p := p
	for p < w {
		wi := p >> 6
		word := row[wi] & (~u64(0) << u64(p & 63))
		if word != 0 do return min(wi * 64 + i32(intrinsics.count_trailing_zeros(word)), w)
		p = (wi + 1) * 64
	}
	return w
}

@(private = "file")
set_range :: proc(row: []u64, a, b: i32) {
	for x := a; x < b; {
		wi := x >> 6
		lo := x & 63
		hi := min(b - wi * 64, 64)
		mask := hi == 64 ? ~u64(0) << u64(lo) : ((u64(1) << u64(hi)) - 1) & (~u64(0) << u64(lo))
		row[wi] |= mask
		x = (wi + 1) * 64
	}
}

@(private = "file")
grid_row :: #force_inline proc(g: ^Grid, r: i32) -> []u64 {
	return g.bits[int(r) * int(g.words):][:g.words]
}

@(private = "file")
update_max_run :: proc(g: ^Grid, r: i32) {
	row := grid_row(g, r)
	best: i32
	for p := next_zero(row, 0, g.w); p < g.w; {
		q := next_one(row, p, g.w)
		best = max(best, q - p)
		p = next_zero(row, q, g.w)
	}
	g.max_run[r] = best
}

@(private = "file")
grid_make :: proc(side: i32) -> (g: Grid) {
	g.w, g.h = side, side
	g.words = (side + 63) / 64
	g.bits = make([]u64, int(g.words) * int(g.h))
	g.max_run = make([]i32, g.h)
	// Bits past the right edge are taken, so free runs end there.
	if tail := g.words * 64 - side; tail > 0 {
		for r in 0 ..< g.h do set_range(grid_row(&g, r), side, g.words * 64)
	}
	for r in 0 ..< g.h do g.max_run[r] = side
	return
}

@(private = "file")
grid_destroy :: proc(g: ^Grid) {
	delete(g.bits); delete(g.max_run)
	g^ = {}
}

// Smallest x' >= x where the run fits into free texels of grid row r.
@(private = "file")
next_fit :: #force_inline proc(g: ^Grid, r: i32, run: Run, x: i32) -> i32 {
	row := grid_row(g, r)
	p := x + run.start
	for {
		p = next_zero(row, p, g.w)
		if p + run.len > g.w do return max(i32)
		q := next_one(row, p, min(g.w, p + run.len))
		if q - p >= run.len do return p - run.start
		p = q
	}
}

// Lowest, then leftmost place for a shape with its raw box inside
// [lo, hi] (atlas texels). Rows whose bottom edge would be above
// `y_stop` aren't tried.
@(private = "file")
// The search starts at row `from.y` (at x `from.x` in that row): an identical
// shape found nothing earlier, and the grid has only filled up since.
find_place :: proc(g: ^Grid, s: Shape, pad, lo, hi, y_stop: i32, from: [2]i32) -> (x, y: i32, ok: bool) {
	x_hi := hi - s.w
	y_hi := min(hi - s.h, y_stop - s.h)
	if x_hi < lo || len(s.runs) == 0 do return
	first := s.runs[0] // the longest run: checked first, and used to skip rows
	for yy := max(lo, from.y); yy <= y_hi; yy += 1 {
		if g.max_run[yy + first.row] < first.len do continue
		xx := yy == from.y ? max(lo, from.x) : lo
		settled, i := 0, 0
		for settled < len(s.runs) {
			run := s.runs[i]
			nx := next_fit(g, yy + run.row, run, xx)
			if nx > x_hi { xx = max(i32); break }
			if nx != xx { xx = nx; settled = 1 } else do settled += 1
			i = (i + 1) % len(s.runs)
		}
		if xx <= x_hi do return xx, yy, true
	}
	return
}

@(private = "file")
place_shape :: proc(g: ^Grid, s: Shape, pad, x, y: i32) {
	for run in s.raw {
		r := y + pad + run.row
		set_range(grid_row(g, r), x + pad + run.start, x + pad + run.start + run.len)
	}
	for j in 0 ..< s.h do update_max_run(g, y + pad + j)
	// Rows of the padding area don't change (only raw texels are written).
}

// Conservative rasterisation of a chart, rotated by `angle` and scaled by
// `scale`, and its mask grown by `pad` texels.
@(private = "file")
make_shape :: proc(c: Uv_Charts, info: Chart_Info, angle, scale: f64, pad: i32) -> (s: Shape) {
	s.angle = angle
	co, si := math.cos(angle), math.sin(angle)
	tf :: #force_inline proc(uv: [2]f32, co, si, scale: f64) -> [2]f64 {
		u, v := f64(uv.x), f64(uv.y)
		if !finite(u) || !finite(v) { u, v = 0, 0 }
		return {(u * co - v * si) * scale, (u * si + v * co) * scale}
	}
	lo := [2]f64{max(f64), max(f64)}
	hi := [2]f64{-max(f64), -max(f64)}
	for v in info.raster_verts {
		q := tf(c.uvs[v], co, si, scale)
		lo = linalg.min(lo, q); hi = linalg.max(hi, q)
	}
	if lo.x > hi.x { lo, hi = {}, {} }
	s.lo = lo
	s.w = i32(math.floor(hi.x - lo.x)) + 1
	s.h = i32(math.floor(hi.y - lo.y)) + 1
	words := (s.w + 63) / 64
	bits := make([]u64, int(words) * int(s.h), context.temp_allocator)
	// Corners snapped to 1/256 texel (fixed point); the coverage test below is
	// then exact integer arithmetic, so the GPU (gpu.odin) gets the very same
	// bits.
	fixed := make([][2]i32, len(info.raster_verts), context.temp_allocator)
	for v, i in info.raster_verts {
		q := tf(c.uvs[v], co, si, scale) - lo
		fixed[i] = {i32(math.floor(q.x * RASTER_ONE + 0.5)), i32(math.floor(q.y * RASTER_ONE + 0.5))}
	}
	raster_tris(fixed, info.tris, s.w, s.h, bits, words)
	// Runs of the raw mask, then the mask grown by `pad` in x and y.
	runs_of :: proc(bits: []u64, words, w, h, row_offset: i32, out: ^[dynamic]Run) {
		for j in 0 ..< h {
			row := bits[int(j) * int(words):][:words]
			for p := next_zero_inv(row, 0, w); p < w; {
				q := next_zero(row, p, w)
				append(out, Run{row = j + row_offset, start = p, len = q - p})
				p = next_zero_inv(row, q, w)
			}
		}
	}
	raw := make([dynamic]Run, context.temp_allocator)
	runs_of(bits, words, s.w, s.h, 0, &raw)
	s.raw = raw[:]
	dw, dh := s.w + 2 * pad, s.h + 2 * pad
	dwords := (dw + 63) / 64
	hrows := make([]u64, int(dwords) * int(s.h), context.temp_allocator)
	for run in raw do set_range(hrows[int(run.row) * int(dwords):][:dwords], run.start, run.start + run.len + 2 * pad)
	grown := make([]u64, int(dwords) * int(dh), context.temp_allocator)
	for j in 0 ..< s.h {
		src := hrows[int(j) * int(dwords):][:dwords]
		for d in 0 ..= 2 * pad {
			dst := grown[int(j + d) * int(dwords):][:dwords]
			for k in 0 ..< dwords do dst[k] |= src[k]
		}
	}
	runs := make([dynamic]Run, context.temp_allocator)
	runs_of(grown, dwords, dw, dh, 0, &runs)
	// Longest runs first: they fail soonest, so a bad position is left early.
	slice.sort_by(runs[:], proc(a, b: Run) -> bool {
		if a.len != b.len do return a.len > b.len
		if a.row != b.row do return a.row < b.row
		return a.start < b.start
	})
	s.runs = runs[:]
	h: u64 = 0xcbf29ce484222325
	mix :: #force_inline proc(h: ^u64, x: u64) { h^ = (h^ ~ x) * 0x100000001b3 }
	mix(&h, u64(s.w) | u64(s.h) << 32)
	for r in runs do mix(&h, u64(r.row) | u64(r.start) << 20 | u64(r.len) << 40)
	s.hash = h
	return
}

// First set bit at or after p (the mask's rows are "set = chart").
@(private = "file")
next_zero_inv :: #force_inline proc(row: []u64, p, w: i32) -> i32 {
	return next_one(row, p, w)
}

// Convex hull (Andrew's monotone chain), counter-clockwise.
@(private = "file")
convex_hull :: proc(pts: [][2]f64) -> [][2]f64 {
	slice.sort_by(pts, proc(a, b: [2]f64) -> bool { return a.x < b.x || (a.x == b.x && a.y < b.y) })
	if len(pts) < 3 do return pts
	hull := make([dynamic][2]f64, 0, 2 * len(pts), context.temp_allocator)
	for p in pts {
		for len(hull) >= 2 && linalg.cross(hull[len(hull) - 1] - hull[len(hull) - 2], p - hull[len(hull) - 2]) <= 0 do pop(&hull)
		append(&hull, p)
	}
	lower := len(hull) + 1
	#reverse for p in pts[:len(pts) - 1] {
		for len(hull) >= lower && linalg.cross(hull[len(hull) - 1] - hull[len(hull) - 2], p - hull[len(hull) - 2]) <= 0 do pop(&hull)
		append(&hull, p)
	}
	pop(&hull)
	return hull[:]
}

// Turn that makes the chart's smallest bounding box axis-aligned, and that
// box's area and longer side.
@(private = "file")
min_box_angle :: proc(c: Uv_Charts, verts: []u32) -> (angle, area, side: f64) {
	pts := make([][2]f64, len(verts), context.temp_allocator)
	for v, i in verts do pts[i] = {f64(c.uvs[v].x), f64(c.uvs[v].y)}
	hull := convex_hull(pts)
	area = max(f64)
	if len(hull) < 3 {
		if len(hull) == 2 { d := hull[1] - hull[0]; angle = -math.atan2(d.y, d.x); side = linalg.length(d) }
		return angle, 0, side
	}
	for i in 0 ..< len(hull) {
		d := hull[(i + 1) % len(hull)] - hull[i]
		if d == {} do continue
		a := -math.atan2(d.y, d.x)
		co, si := math.cos(a), math.sin(a)
		lo := [2]f64{max(f64), max(f64)}
		hi := [2]f64{-max(f64), -max(f64)}
		for p in hull {
			q := [2]f64{p.x * co - p.y * si, p.x * si + p.y * co}
			lo = linalg.min(lo, q); hi = linalg.max(hi, q)
		}
		ar := (hi.x - lo.x) * (hi.y - lo.y)
		// Prefer the box lying flat (wider than tall) among equal areas.
		if ar < area * (1 - 1e-9) {
			area, angle, side = ar, a, max(hi.x - lo.x, hi.y - lo.y)
			if hi.y - lo.y > hi.x - lo.x do angle += math.PI / 2
		}
	}
	return
}

// The model's up direction as seen in the chart's UVs (area-weighted), and
// how clear it is: 1 for a vertical surface, 0 for a flat-lying one.
@(private = "file")
chart_up :: proc(m: Mesh, c: Uv_Charts, faces: []i32, up: [3]f32) -> (dir: [2]f64, clarity: f64) {
	sum: [2]f64
	total: f64
	u := [3]f64{f64(up.x), f64(up.y), f64(up.z)}
	for f in faces {
		p0 := linalg.array_cast(m.positions[m.indices[3 * int(f)]], f64)
		p1 := linalg.array_cast(m.positions[m.indices[3 * int(f) + 1]], f64)
		p2 := linalg.array_cast(m.positions[m.indices[3 * int(f) + 2]], f64)
		q0 := linalg.array_cast(c.uvs[c.uv_index[3 * int(f)]], f64)
		q1 := linalg.array_cast(c.uvs[c.uv_index[3 * int(f) + 1]], f64)
		q2 := linalg.array_cast(c.uvs[c.uv_index[3 * int(f) + 2]], f64)
		e1, e2 := p1 - p0, p2 - p0
		area := linalg.length(linalg.cross(e1, e2)) / 2
		if area <= 0 do continue
		// UV direction of `up` (projected into the triangle's plane):
		// d = Q (P^T P)^-1 P^T up, with P = [e1 e2], Q = [q1-q0 q2-q0].
		a, b, d := linalg.dot(e1, e1), linalg.dot(e1, e2), linalg.dot(e2, e2)
		det := a * d - b * b
		if det <= 0 do continue
		r1, r2 := linalg.dot(e1, u), linalg.dot(e2, u)
		x1 := (d * r1 - b * r2) / det
		x2 := (a * r2 - b * r1) / det
		dir_t := (q1 - q0) * x1 + (q2 - q0) * x2
		// Normalise by the triangle's UV scale, so the chart's size doesn't count.
		uv_area := abs(linalg.cross(q1 - q0, q2 - q0)) / 2
		if uv_area <= 0 do continue
		sum += dir_t * math.sqrt(area / uv_area) * area
		total += area
	}
	if total <= 0 do return {0, 1}, 0
	clarity = linalg.length(sum) / total
	dir = linalg.normalize0(sum)
	return
}

@(private = "file")
chart_key :: proc(c: Uv_Charts, faces: []i32) -> u64 {
	h: u64 = 0xcbf29ce484222325
	mix :: #force_inline proc(h: ^u64, x: u64) { h^ = (h^ ~ x) * 0x100000001b3 }
	for f in faces {
		mix(&h, u64(f))
		for k in 0 ..< 3 {
			uv := c.uvs[c.uv_index[3 * int(f) + k]]
			mix(&h, u64(transmute(u32)uv.x) | u64(transmute(u32)uv.y) << 32)
		}
	}
	return h
}

@(private = "file")
Attempt :: struct {
	placed: []Placed_Chart,
	shapes_lo: [][2]f64, // per chart: the shape's min corner (to compute UVs)
	kept:   int,
}

// One pack at a fixed scale. Fails (ok = false) as soon as a chart doesn't fit.
@(private = "file")
// With `partial`, a chart that doesn't fit is left out instead (partial[chart]
// says which were placed), for filling tile after tile at a fixed scale.
pack_at :: proc(c: Uv_Charts, infos: []Chart_Info, order: []int, criterion: int, scale: f64, res, pad: i32, keep: ^Pack_Layout, out: ^Attempt, seed: u64 = 0, cache: ^Shape_Cache = nil, partial: []bool = nil) -> bool {
	border := (pad + 1) / 2
	g := grid_make(res + 2 * pad)
	defer grid_destroy(&g)
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.temp_allocator = mem.dynamic_arena_allocator(&arena)
	out.kept = 0
	done := make([]bool, len(infos))
	defer delete(done)
	// Kept charts first, exactly where they were.
	if keep != nil {
		for ci in order {
			info := infos[ci]
			p, found := keep.placed[info.key]
			if !found do continue
			s := make_shape(c, info, p.angle, scale, pad)
			if p.x < border || p.y < border || p.x + s.w > res - border || p.y + s.h > res - border do continue
			place_shape(&g, s, pad, p.x, p.y)
			out.placed[ci] = p
			out.shapes_lo[ci] = s.lo
			done[ci] = true
			out.kept += 1
			mem.dynamic_arena_reset(&arena)
		}
	}
	// Per mask: where the last search for it ended (nothing fits before).
	hints := make(map[u64][2]i32)
	defer delete(hints)
	rng := seed
	for ci, rank in order {
		if done[ci] do continue
		if is_stacked(c, ci) do continue // stacked copies take their original's place (below)
		info := infos[ci]
		best: Shape
		bx, by, best_crit: i32
		found := false
		stop := max(i32)
		n_angles := info.n_angles
		// Variants (seed != 0): one of the big charts in four takes its
		// second-best orientation instead.
		jitter := seed != 0 && rank < 12 && n_angles > 1 && next_random(&rng) % 4 == 0
		if jitter do stop = max(i32) // all orientations are needed, unpruned
		second: Shape
		sx, sy, second_crit: i32
		have_second := false
		for k in 0 ..< n_angles {
			t_s := time.tick_now()
			if prof_on { sync.mutex_lock(&prof_mutex); prof_seen[{info.key, transmute(u64)info.angles[k], transmute(u64)scale}] += 1; sync.mutex_unlock(&prof_mutex) }
			// A shape larger than the tile in this orientation can't be placed:
			// not rasterised at all (at a high fixed density a chart can be tens of
			// thousands of texels across, far too large a mask).
			if info.side * scale * 1.415 > f64(res - 2 * border) && shape_too_big(c, info, info.angles[k], scale, f64(res - 2 * border)) do continue
			s := cached_shape(cache, c, info, ci, info.angles[k], scale, pad)
			sync.atomic_add(&prof_shape, i64(time.tick_since(t_s)))
			// Tiny charts: a quarter turn is enough (the half turns only
			// help irregular shapes nest).
			if k == 0 && n_angles == 4 && max(s.w, s.h) <= 8 do n_angles = 2
			from := hints[s.hash] or_else {0, 0}
			t_f := time.tick_now()
			x, y, ok := find_place(&g, s, pad, border, res - border, stop, from)
			sync.atomic_add(&prof_find, i64(time.tick_since(t_f)))
			sync.atomic_add(&prof_find_calls, 1)
			if ok do hints[s.hash] = {x, y}
			else do hints[s.hash] = {0, max(from.y, min(res - border - s.h, stop - s.h) + 1)}
			if !ok do continue
			// Both rules are at least the top edge, so `stop` bounds the
			// search of the remaining orientations.
			crit := criterion == 0 ? y + s.h : max(x + s.w, y + s.h)
			if !found || crit < best_crit || (crit == best_crit && (y < by || (y == by && x < bx))) {
				if found do second, sx, sy, second_crit, have_second = best, bx, by, best_crit, true
				best, bx, by, best_crit, found = s, x, y, crit, true
				if !jitter do stop = crit
			} else if !have_second || crit < second_crit {
				second, sx, sy, second_crit, have_second = s, x, y, crit, true
			}
		}
		if !found {
			if partial != nil { mem.dynamic_arena_reset(&arena); continue }
			return false
		}
		if partial != nil do partial[ci] = true
		if jitter && have_second do best, bx, by = second, sx, sy
		place_shape(&g, best, pad, bx, by)
		out.placed[ci] = {angle = best.angle, x = bx, y = by}
		out.shapes_lo[ci] = best.lo
		mem.dynamic_arena_reset(&arena)
	}
	// Stacked copies: exactly their original's place.
	if c.stack_of != nil do for ci in 0 ..< min(len(infos), len(c.stack_of)) do if s := c.stack_of[ci]; s >= 0 {
		out.placed[ci] = out.placed[s]
		out.shapes_lo[ci] = out.shapes_lo[s]
	}
	return true
}

// Packs the charts with OzoneUV's packer and fills the UV parts of `r`.
// `layout` (may be nil) receives the layout; with `stable`, the charts it
// already holds keep their place.
pack_ozone :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result, layout: ^Pack_Layout, stable: bool) -> string {
	// Charts that hold the scale down are cut first (boxcut.odin). Not on a
	// stable repack: that keeps the charts as they were.
	// A fixed texel density, or one square per material: packed tile by tile
	// (no cuts for packing, no stable layout).
	tiled := params.density > 0 || (params.material_squares != .Off && len(m.face_material) == len(c.face_chart))
	if tiled && params.one_square && params.density > 0 && params.material_squares == .Off {
		// Game asset with a fixed density: kept where every chart fits the
		// square at it; else the largest density that fits (density_lowered).
		err := pack_tiled(m, c, params, r, layout)
		if err == "" && r.tiles <= 1 && r.shrunk == 0 do return ""
		delete(r.uvs); delete(r.uv_index); delete(r.face_chart)
		r.uvs, r.uv_index, r.face_chart = nil, nil, nil
		r.shrunk, r.fits_size = 0, 0
		largest := params
		largest.density = 0
		err = pack_ozone(m, c, largest, r, layout, stable)
		if err == "" do r.density_lowered = params.density
		return err
	}
	if tiled do return pack_tiled(m, c, params, r, layout)
	if params.pack_cuts != .Off && !params.only_my_seams && !stable { // only my seams: no cuts for packing either
		refined, n_cuts, seam_ratio := box_cut(m, c, params)
		if n_cuts > 0 {
			defer uv_charts_destroy(&refined)
			// The cuts were chosen with the quick estimate. Pack both versions
			// with the full search and keep the cuts only if they still win on
			// the same score (fill x seam ratio^-0.2).
			plain := params
			plain.pack_cuts = .Off
			uncut: Unwrap_Result
			err0 := pack_ozone(m, c, plain, &uncut, nil, false)
			err1 := pack_ozone(m, refined, plain, r, layout, false)
			if err1 == "" && (err0 != "" || f64(r.utilization) * math.pow(seam_ratio, -0.2) > f64(uncut.utilization)) {
				unwrap_result_destroy(&uncut)
				r.pack_cuts = n_cuts
				return ""
			}
			unwrap_result_destroy(&uncut)
			if os.get_env("OZONE_TRACE", context.temp_allocator) != "" do fmt.printfln("box cut: the full packing without the cuts is as good; cuts dropped")
			// Only the packed arrays go: the counts set before packing (parts,
			// plates, hidden, forced cuts, file seams, repacked) stay.
			unwrap_result_destroy_uvs(r)
			return pack_ozone(m, c, plain, r, layout, false)
		}
	}
	p := prepare_charts(m, c, params)
	res, pad, infos, orders, total_area := p.res, p.pad, p.infos, p.orders, p.total_area
	n := c.chart_count
	nf := len(c.face_chart)



	new_attempt :: proc(n: int) -> Attempt {
		return {placed = make([]Placed_Chart, n), shapes_lo = make([][2]f64, n)}
	}
	free_attempt :: proc(a: ^Attempt) { delete(a.placed); delete(a.shapes_lo) }

	best: Attempt
	best_scale: f64 = -1
	trace := os.get_env("OZONE_TRACE", context.temp_allocator) != ""

	same_setup := layout != nil && layout.resolution == int(res) && layout.padding == int(pad) && layout.rotate == params.rotate && layout.upright == params.upright
	if stable && same_setup && len(layout.placed) > 0 && layout.scale > 0 {
		best = new_attempt(n)
		if pack_at(c, infos, orders[0], 0, layout.scale, res, pad, layout, &best) do best_scale = layout.scale
		else do free_attempt(&best)
	}
	if best_scale < 0 {
		if n == 0 || total_area <= 0 do return "nothing to pack"
		best, best_scale = search_scale(c, infos, orders, res, pad, total_area, trace)
		if best_scale < 0 do return "the charts don't fit at this size and padding (too many charts)"
	}
	defer free_attempt(&best)

	// UVs: rotate, scale, move to the chart's place, divide by the size.
	unwrap_result_destroy_uvs(r)
	r.uvs = make([][2]f32, len(c.uvs))
	r.xref = make([]u32, len(c.uvs))
	for v in 0 ..< len(c.uvs) do r.xref[v] = c.src[v]
	for ch in 0 ..< n {
		p := best.placed[ch]
		lo := best.shapes_lo[ch]
		co, si := math.cos(p.angle), math.sin(p.angle)
		for v in infos[ch].verts {
			u, w := f64(c.uvs[v].x), f64(c.uvs[v].y)
			if !finite(u) || !finite(w) { u, w = 0, 0 }
			q := [2]f64{(u * co - w * si) * best_scale, (u * si + w * co) * best_scale} - lo
			r.uvs[v] = {f32((f64(p.x) + q.x) / f64(res)), f32((f64(p.y) + q.y) / f64(res))}
			// Stacked copies one whole unit to the right: the same texels with a
			// repeating lookup, but outside the 0..1 square bakers and painters read.
			if is_stacked(c, ch) && !c.stack_overlap do r.uvs[v] += stack_shift(params.stack_tile, 1, 1)
		}
	}
	if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" do for ch in 0 ..< n {
		au, a3: f64
		for f in infos[ch].faces {
			q0, q1, q2 := r.uvs[c.uv_index[3 * int(f)]], r.uvs[c.uv_index[3 * int(f) + 1]], r.uvs[c.uv_index[3 * int(f) + 2]]
			au += f64(abs(linalg.cross(q1 - q0, q2 - q0))) / 2
			s0, s1, s2 := c.uvs[c.uv_index[3 * int(f)]], c.uvs[c.uv_index[3 * int(f) + 1]], c.uvs[c.uv_index[3 * int(f) + 2]]
			a3 += f64(abs(linalg.cross(s1 - s0, s2 - s0))) / 2
		}
		if a3 > 0 && au / a3 < 1e-3 * best_scale * best_scale / f64(res * res) do fmt.printfln("packing: chart %d collapsed: stacked %v (of %d), %d verts, %d faces, angle %.3g, chart uv area %.3g", ch, is_stacked(c, ch), c.stack_of != nil ? c.stack_of[ch] : -1, len(infos[ch].verts), len(infos[ch].faces), best.placed[ch].angle, a3)
	}
	r.uv_index = make([]u32, len(c.uv_index))
	copy(r.uv_index, c.uv_index)
	r.face_chart = make([]i32, nf)
	copy(r.face_chart, c.face_chart)
	r.chart_count = n
	r.kept_charts = best.kept
	r.tiles, r.tiles_u, r.tiles_v = 1, 1, 1
	r.texel_density = f32(best_scale)
	measure(m, r)
	measure_even(m, r, params) // texel weights: each chart against its own density
	r.utilization = r.uv_area
	if c.stack_of != nil {
		// Stacked copies share their original's texels: count each stack once.
		dup: f32
		for t in 0 ..< nf do if ch := c.face_chart[t]; ch >= 0 && is_stacked(c, int(ch)) {
			q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			dup += abs(linalg.cross(q1 - q0, q2 - q0)) / 2
		}
		r.utilization = r.uv_area - dup
		r.stacked = 0
		for s in c.stack_of do if s >= 0 do r.stacked += 1
		delete(r.face_stacked)
		r.face_stacked = make([]bool, nf)
		for t in 0 ..< nf do if ch := c.face_chart[t]; ch >= 0 && is_stacked(c, int(ch)) do r.face_stacked[t] = true
	}

	if layout != nil {
		clear(&layout.placed)
		layout.scale = best_scale
		layout.resolution, layout.padding = int(res), int(pad)
		layout.rotate, layout.upright = params.rotate, params.upright
		for ch in 0 ..< n do layout.placed[infos[ch].key] = best.placed[ch]
	}
	return ""
}

// Six strategies (or more) search the largest scale at which the charts of
// `orders` fit; the winner's placement and scale (-1: nothing fits).
@(private = "file")
search_scale :: proc(c: Uv_Charts, infos: []Chart_Info, orders: [3][]int, res, pad: i32, total_area: f64, trace: bool) -> (Attempt, f64) {
	n := len(orders[0])
	new_attempt :: proc(n: int) -> Attempt {
		return {placed = make([]Placed_Chart, n), shapes_lo = make([][2]f64, n)}
	}
	free_attempt :: proc(a: ^Attempt) { delete(a.placed); delete(a.shapes_lo) }
	// Six strategies (three sort orders x two placement rules), each
	// searching its own largest scale, side by side on all cores; the
	// one with the largest scale wins (the lowest index on a tie).
	// With few charts the arrangement of the few big ones decides, so
	// randomised variants are added: the big charts' order shuffled a
	// little, and some take their second-best orientation (seeded, so
	// every run gives the same result).
	n_strategies := 6 + (n <= 300 ? 42 : 0)
	strategies := make([]Strategy, n_strategies)
	defer delete(strategies)
	own: Shape_Cache
	defer shape_cache_destroy(&own)
	cache := shared_shapes != nil ? shared_shapes : &own
	for &st, i in strategies {
		st = {c = c, infos = infos, order = orders[i % 3], criterion = (i / 3) % 2, res = res, pad = pad, total_area = total_area, trace = trace, index = i, cache = cache}
		if i >= 6 {
			st.seed = u64(i) * 0x9e3779b97f4a7c15
			shuffled := make([]int, n, context.temp_allocator)
			copy(shuffled, st.order)
			rng := st.seed
			head := min(n, 12)
			for _ in 0 ..< head {
				a := int(next_random(&rng) % u64(max(head - 1, 1)))
				if a + 1 < n do shuffled[a], shuffled[a + 1] = shuffled[a + 1], shuffled[a]
			}
			st.order = shuffled
		}
		st.result = new_attempt(len(infos))
	}
	// Worker pool over the strategies.
	Pool :: struct { strategies: []Strategy, next: int }
	pool := Pool{strategies = strategies}
	work :: proc(p: ^Pool) {
		for {
			i := sync.atomic_add(&p.next, 1)
			if i >= len(p.strategies) do return
			run_strategy(&p.strategies[i])
		}
	}
	n_workers := clamp(os.get_processor_core_count(), 1, n_strategies)
	threads := make([]^thread.Thread, n_workers)
	defer delete(threads)
	for i in 1 ..< n_workers do threads[i] = thread.create_and_start_with_poly_data(&pool, work)
	work(&pool)
	for i in 1 ..< n_workers { thread.join(threads[i]); thread.destroy(threads[i]) }
	// Large atlases: the strategies searched on the coarse grid; the three
	// best are confirmed at full size (side by side).
	if res >= 512 {
		top := [3]int{-1, -1, -1}
		for st, i in strategies {
			if st.coarse <= 0 do continue
			for k in 0 ..< 3 {
				if top[k] < 0 || st.coarse > strategies[top[k]].coarse {
					for j := 2; j > k; j -= 1 do top[j] = top[j - 1]
					top[k] = i
					break
				}
			}
		}
		confirm_threads: [3]^thread.Thread
		for k in 1 ..< 3 do if top[k] >= 0 do confirm_threads[k] = thread.create_and_start_with_poly_data(&strategies[top[k]], confirm_strategy)
		if top[0] >= 0 do confirm_strategy(&strategies[top[0]])
		for k in 1 ..< 3 do if confirm_threads[k] != nil { thread.join(confirm_threads[k]); thread.destroy(confirm_threads[k]) }
	}
	win := -1
	for st, i in strategies do if st.scale > 0 && (win < 0 || st.scale > strategies[win].scale) do win = i
	for &st, i in strategies do if i != win do free_attempt(&st.result)
	if win < 0 do return {}, -1
	if trace do fmt.printfln("packing: strategy %d wins (scale %.5g)", win, strategies[win].scale)
	return strategies[win].result, strategies[win].scale
}

@(private = "file")
finite :: #force_inline proc(x: f64) -> bool { return x - x == 0 }

@(private = "file")
Strategy :: struct {
	c:          Uv_Charts,
	infos:      []Chart_Info,
	order:      []int,
	criterion:  int, // 0: lowest top edge; 1: smallest max(right, top) (grows square)
	res, pad:   i32,
	total_area: f64,
	trace:      bool,
	index:      int,
	seed:       u64, // 0: plain greedy; else a randomised variant (order and orientations)
	coarse:     f64, // the largest scale found on the coarse grid, in full-size units (0: none)
	scale:      f64, // result: the largest scale that fit at full size (-1: none)
	result:     Attempt,
	cache:      ^Shape_Cache, // shapes shared by the strategies of one packing
}

// Finds the largest scale at which everything fits: bracket, then bisect.
// Big atlases search on a grid a quarter the size first (16x less work per
// try), then confirm at full size in one or two tries.
@(private = "file")
run_strategy :: proc(st: ^Strategy) {
	st.scale = -1
	f := st.res >= 512 ? i32(4) : 1
	cres, cpad := st.res / f, (st.pad + f - 1) / f
	usable := f64(cres - 2 * ((cpad + 1) / 2))
	scratch := Attempt{placed = make([]Placed_Chart, len(st.infos)), shapes_lo = make([][2]f64, len(st.infos))}
	defer { delete(scratch.placed); delete(scratch.shapes_lo) }

	full_try :: proc(st: ^Strategy, s: f64, scratch: ^Attempt) -> bool {
		t0 := time.tick_now()
		ok := pack_at(st.c, st.infos, st.order, st.criterion, s, st.res, st.pad, nil, scratch, st.seed, st.cache)
		if st.trace do fmt.printfln("  strategy %d: scale %.5g at %d: %v (%.0f ms)", st.index, s, st.res, ok, time.duration_milliseconds(time.tick_since(t0)))
		if ok && s > st.scale {
			copy(st.result.placed, scratch.placed); copy(st.result.shapes_lo, scratch.shapes_lo)
			st.scale = s
		}
		return ok
	}
	try :: proc(st: ^Strategy, s: f64, cres, cpad: i32, full: bool, scratch: ^Attempt) -> bool {
		if full do return full_try(st, s, scratch)
		t0 := time.tick_now()
		ok := pack_at(st.c, st.infos, st.order, st.criterion, s, cres, cpad, nil, scratch, st.seed, st.cache)
		if st.trace do fmt.printfln("  strategy %d: scale %.5g at %d: %v (%.0f ms)", st.index, s, cres, ok, time.duration_milliseconds(time.tick_since(t0)))
		return ok
	}
	full := f == 1
	s := math.sqrt(0.6 * usable * usable / st.total_area)
	lo, hi: f64 = -1, -1
	STEP :: 1.15
	if try(st, s, cres, cpad, full, &scratch) {
		lo = s
		for _ in 0 ..< 20 {
			s *= STEP
			if !try(st, s, cres, cpad, full, &scratch) { hi = s; break }
			lo = s
		}
	} else {
		hi = s
		for _ in 0 ..< 60 {
			s /= STEP
			if try(st, s, cres, cpad, full, &scratch) { lo = s; break }
			hi = s
		}
	}
	if lo < 0 do return
	if hi > 0 {
		for _ in 0 ..< 5 {
			mid := math.sqrt(lo * hi)
			if try(st, mid, cres, cpad, full, &scratch) do lo = mid
			else do hi = mid
		}
	}
	if !full do st.coarse = lo * f64(f)
}

// At full size, starting from the coarse grid's scale: its texels are
// bigger, so its masks are rounder and the full grid usually fits a little
// more.
@(private = "file")
confirm_strategy :: proc(st: ^Strategy) {
	scratch := Attempt{placed = make([]Placed_Chart, len(st.infos)), shapes_lo = make([][2]f64, len(st.infos))}
	defer { delete(scratch.placed); delete(scratch.shapes_lo) }
	full_try :: proc(st: ^Strategy, s: f64, scratch: ^Attempt) -> bool {
		t0 := time.tick_now()
		ok := pack_at(st.c, st.infos, st.order, st.criterion, s, st.res, st.pad, nil, scratch, st.seed, st.cache)
		if st.trace do fmt.printfln("  strategy %d: scale %.5g at %d: %v (%.0f ms)", st.index, s, st.res, ok, time.duration_milliseconds(time.tick_since(t0)))
		if ok && s > st.scale {
			copy(st.result.placed, scratch.placed); copy(st.result.shapes_lo, scratch.shapes_lo)
			st.scale = s
		}
		return ok
	}
	s := st.coarse
	if s <= 0 do return
	if full_try(st, s, &scratch) {
		for _ in 0 ..< 2 {
			s *= 1.03
			if !full_try(st, s, &scratch) do break
		}
	} else {
		for _ in 0 ..< 30 {
			s /= 1.03
			if full_try(st, s, &scratch) do break
		}
	}
}

// xorshift64*: deterministic variants without a global random state.
@(private = "file")
next_random :: proc(state: ^u64) -> u64 {
	x := state^
	if x == 0 do x = 0x9e3779b97f4a7c15
	x ~= x >> 12; x ~= x << 25; x ~= x >> 27
	state^ = x
	return x * 0x2545f4914f6cdd1d
}

@(private = "file")
Prepared :: struct {
	res, pad:   i32,
	infos:      []Chart_Info,
	orders:     [3][]int,
	total_area: f64,
}

// Per chart: its faces and vertices, area, smallest bounding box and the
// orientations to try; and the sort orders. Temp-allocated.
@(private = "file")
prepare_charts :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params) -> Prepared {
	res := i32(max(params.resolution, 16))
	pad := i32(clamp(params.padding, 0, 64))
	n := c.chart_count
	nf := len(c.face_chart)

	// Faces and vertices per chart.
	face_count := make([]i32, n + 1, context.temp_allocator)
	for ch in c.face_chart do if ch >= 0 && int(ch) < n do face_count[ch + 1] += 1
	for i in 1 ..= n do face_count[i] += face_count[i - 1]
	faces := make([]i32, nf, context.temp_allocator)
	fill := make([]i32, n, context.temp_allocator)
	for ch, f in c.face_chart do if ch >= 0 && int(ch) < n {
		faces[face_count[ch] + fill[ch]] = i32(f)
		fill[ch] += 1
	}
	chart_of_vertex := make([]i32, len(c.uvs), context.temp_allocator)
	for &v in chart_of_vertex do v = -1
	for ch, f in c.face_chart do if ch >= 0 && int(ch) < n do for k in 0 ..< 3 do chart_of_vertex[c.uv_index[3 * f + k]] = ch
	vert_count := make([]i32, n + 1, context.temp_allocator)
	for ch in chart_of_vertex do if ch >= 0 do vert_count[ch + 1] += 1
	for i in 1 ..= n do vert_count[i] += vert_count[i - 1]
	verts := make([]u32, len(c.uvs), context.temp_allocator)
	for &x in fill do x = 0
	for ch, v in chart_of_vertex do if ch >= 0 {
		verts[vert_count[ch] + fill[ch]] = u32(v)
		fill[ch] += 1
	}

	up := up_vector(params.up)
	infos := make([]Chart_Info, n, context.temp_allocator)
	local_of := make([]i32, len(c.uvs), context.temp_allocator) // chart vertex -> index in its chart's verts
	total_area: f64
	for ch in 0 ..< n {
		info := &infos[ch]
		info.faces = faces[face_count[ch]:face_count[ch + 1]]
		info.verts = verts[vert_count[ch]:vert_count[ch + 1]]
		info.tris = make([][3]i32, len(info.faces), context.temp_allocator)
		for v, i in info.verts do local_of[v] = i32(i)
		for f, i in info.faces do for k in 0 ..< 3 do info.tris[i][k] = local_of[c.uv_index[3 * int(f) + k]]
		info.raster_verts = info.verts
		info.key = chart_key(c, info.faces)
		for f in info.faces {
			q0, q1, q2 := c.uvs[c.uv_index[3 * int(f)]], c.uvs[c.uv_index[3 * int(f) + 1]], c.uvs[c.uv_index[3 * int(f) + 2]]
			a := abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
			if finite(a) do info.area += a
		}
		total_area += info.area
		base, box, side := min_box_angle(c, info.verts)
		info.order, info.side = box, side
		// Straightened strips (straighten.odin) lie along U: kept horizontal.
		if c.straight != nil && len(info.faces) > 0 && c.straight[info.faces[0]] {
			info.angles[0], info.n_angles = 0, 1
			continue
		}
		if !params.rotate {
			info.angles[0], info.n_angles = 0, 1
			continue
		}
		if params.upright {
			dir, clarity := chart_up(m, c, info.faces, up)
			if clarity > 0.5 {
				// Turn dir to +V: rotate by (pi/2 - angle of dir).
				info.angles[0], info.n_angles = math.PI / 2 - math.atan2(dir.y, dir.x), 1
				continue
			}
		}
		for k in 0 ..< 4 do info.angles[k] = base + f64(k) * math.PI / 2
		info.n_angles = 4
	}

	// Sort orders to try, biggest first by different measures; chart index
	// breaks ties (same order every run).
	Keyed :: struct { key: f64, id: int }
	make_order :: proc(infos: []Chart_Info, which: int) -> []int {
		keyed := make([]Keyed, len(infos), context.temp_allocator)
		for info, i in infos {
			k := info.order
			if which == 1 do k = info.side
			if which == 2 do k = info.area
			keyed[i] = {k, i}
		}
		slice.sort_by(keyed, proc(a, b: Keyed) -> bool { return a.key > b.key || (a.key == b.key && a.id < b.id) })
		order := make([]int, len(infos), context.temp_allocator)
		for k, i in keyed do order[i] = k.id
		return order
	}
	// Originals reserve their copies' triangles too (see Chart_Info.raster_verts).
	for ch in 0 ..< n do infos[ch].raster_key = infos[ch].key
	if c.stack_of != nil {
		copies := make([][dynamic]int, n, context.temp_allocator)
		for ch in 0 ..< min(n, len(c.stack_of)) do if s := int(c.stack_of[ch]); s >= 0 && s < n && s != ch do append(&copies[s], ch)
		for s in 0 ..< n do if len(copies[s]) > 0 {
			info := &infos[s]
			rv := make([dynamic]u32, 0, len(info.verts), context.temp_allocator)
			rt := make([dynamic][3]i32, 0, len(info.tris), context.temp_allocator)
			append(&rv, ..info.verts)
			append(&rt, ..info.tris)
			h := info.key
			for ch in copies[s] {
				base := i32(len(rv))
				for v, i in infos[ch].verts { append(&rv, v); local_of[v] = base + i32(i) }
				for f in infos[ch].faces do append(&rt, [3]i32{local_of[c.uv_index[3 * int(f)]], local_of[c.uv_index[3 * int(f) + 1]], local_of[c.uv_index[3 * int(f) + 2]]})
				h = (h ~ infos[ch].key) * 0x100000001b3
			}
			info.raster_verts, info.tris, info.raster_key = rv[:], rt[:], h
		}
	}
	orders := [3][]int{make_order(infos, 0), make_order(infos, 1), make_order(infos, 2)}
	return {res = res, pad = pad, infos = infos, orders = orders, total_area = total_area}
}

// The largest scale at which the charts fit, estimated on the coarse grid
// with the six plain strategies (no full-size confirmation): quick enough to
// compare ways of cutting charts (boxcut.odin). 0 if nothing fits.
pack_estimate :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params) -> f64 {
	l := pack_estimate_layout(m, c, params, false)
	defer coarse_layout_destroy(&l)
	return l.scale
}

// The estimate's packing on the coarse grid, for finding empty space.
Coarse_Layout :: struct {
	scale:  f64,   // estimated largest scale, in full-size texels per chart unit
	res:    i32,   // side of the coarse grid
	gscale: f64,   // chart units -> coarse texels
	owner:  []i32, // per coarse texel (row-major from the bottom): chart, or -1
	placed: []Placed_Chart, // per chart, in coarse texels
	lo:     [][2]f64,       // per chart: the shape's min corner, in coarse texels
}

coarse_layout_destroy :: proc(l: ^Coarse_Layout) {
	delete(l.owner); delete(l.placed); delete(l.lo)
	l^ = {}
}

pack_estimate_layout :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, want_layout := true) -> (out: Coarse_Layout) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.temp_allocator = mem.dynamic_arena_allocator(&arena)
	p := prepare_charts(m, c, params)
	n := c.chart_count
	if n == 0 || p.total_area <= 0 do return
	strategies: [6]Strategy
	own: Shape_Cache
	defer shape_cache_destroy(&own)
	cache := shared_shapes != nil ? shared_shapes : &own
	for &st, i in strategies {
		st = {c = c, infos = p.infos, order = p.orders[i % 3], criterion = i / 3, res = p.res, pad = p.pad, total_area = p.total_area, index = i, cache = cache}
		st.result = {placed = make([]Placed_Chart, n), shapes_lo = make([][2]f64, n)}
	}
	threads: [6]^thread.Thread
	for i in 1 ..< 6 do threads[i] = thread.create_and_start_with_poly_data(&strategies[i], run_strategy)
	run_strategy(&strategies[0])
	for i in 1 ..< 6 { thread.join(threads[i]); thread.destroy(threads[i]) }
	win := -1
	for st, i in strategies {
		v := st.coarse > 0 ? st.coarse : st.scale
		if v > 0 && (win < 0 || v > out.scale) { win, out.scale = i, v }
	}
	for &st in strategies { delete(st.result.placed); delete(st.result.shapes_lo) }
	if win < 0 || !want_layout do return
	// Pack again at the winner's coarse scale to get its layout.
	f := p.res >= 512 ? i32(4) : 1
	out.res = p.res / f
	cpad := (p.pad + f - 1) / f
	out.gscale = out.scale / f64(f)
	att := Attempt{placed = make([]Placed_Chart, n), shapes_lo = make([][2]f64, n)}
	st := strategies[win]
	if !pack_at(c, p.infos, st.order, st.criterion, out.gscale, out.res, cpad, nil, &att, 0, cache) {
		delete(att.placed); delete(att.shapes_lo)
		out.scale = 0
		return
	}
	out.placed, out.lo = att.placed, att.shapes_lo
	out.owner = make([]i32, int(out.res) * int(out.res))
	for &o in out.owner do o = -1
	for ch in 0 ..< n {
		pl := out.placed[ch]
		s := make_shape(c, p.infos[ch], pl.angle, out.gscale, 0)
		for run in s.raw {
			y := pl.y + run.row
			if y < 0 || y >= out.res do continue
			for x in max(pl.x + run.start, 0) ..< min(pl.x + run.start + run.len, out.res) do out.owner[int(y) * int(out.res) + int(x)] = i32(ch)
		}
	}
	return
}

// Whether a chart is a stacked copy (charts made by later cuts never are).
is_stacked :: #force_inline proc(c: Uv_Charts, ch: int) -> bool {
	return c.stack_of != nil && ch < len(c.stack_of) && c.stack_of[ch] >= 0
}

// OZONE_TRACE: time spent in the placement search and in rasterising shapes (ns, all threads).
prof_find, prof_shape, prof_find_calls: i64
prof_seen: map[[3]u64]int
prof_on: bool
prof_hits, prof_misses, prof_full: int
prof_mutex: sync.Mutex

// Shapes (a chart rasterised at an angle and scale) shared by the strategies
// of one packing: they all start at the same scale and step the same way, so
// most shapes are asked for many times (the rowing boat: 925,408 asked for,
// 46,072 different). A shape is the same whoever makes it, so which thread
// stores it first doesn't matter. Up to SHAPE_CACHE_BYTES; past that, shapes
// are made anew each time.
SHAPE_CACHE_BYTES :: 512 << 20

// One cache for all packings of an unwrap (Box Cutter's trials and the final
// packs), set by pack_uv_charts; charts are known by their content, so a
// chart a cut didn't touch is found again.
shared_shapes: ^Shape_Cache

Shape_Key :: struct { chart: u64, faces: i32, pad: i32, angle, scale: u64 } // chart: its content (Chart_Info.key)

Shape_Cache :: struct {
	mutex:  sync.Mutex,
	shapes: map[Shape_Key]Shape,
	bytes:  int,
}

shape_cache_destroy :: proc(sc: ^Shape_Cache) {
	for _, s in sc.shapes { delete(s.runs, runtime.heap_allocator()); delete(s.raw, runtime.heap_allocator()) }
	delete(sc.shapes)
	sc^ = {}
}

@(private = "file")
cached_shape :: proc(sc: ^Shape_Cache, c: Uv_Charts, info: Chart_Info, ci: int, angle, scale: f64, pad: i32) -> Shape {
	if sc == nil do return make_shape(c, info, angle, scale, pad)
	key := Shape_Key{info.raster_key, i32(len(info.tris)), pad, transmute(u64)angle, transmute(u64)scale}
	sync.mutex_lock(&sc.mutex)
	s, found := sc.shapes[key]
	full := sc.bytes >= SHAPE_CACHE_BYTES
	sync.mutex_unlock(&sc.mutex)
	if found { sync.atomic_add(&prof_hits, 1); return s }
	sync.atomic_add(&prof_misses, 1)
	if full do sync.atomic_add(&prof_full, 1)
	s = make_shape(c, info, angle, scale, pad)
	if full do return s
	// Keep a copy outside the per-chart arena.
	kept := s
	kept.runs = make([]Run, len(s.runs), runtime.heap_allocator())
	copy(kept.runs, s.runs)
	kept.raw = make([]Run, len(s.raw), runtime.heap_allocator())
	copy(kept.raw, s.raw)
	sync.mutex_lock(&sc.mutex)
	defer sync.mutex_unlock(&sc.mutex)
	if old, again := sc.shapes[key]; again {
		delete(kept.runs, runtime.heap_allocator()); delete(kept.raw, runtime.heap_allocator())
		return old
	}
	if sc.shapes == nil do sc.shapes = make(map[Shape_Key]Shape, 256, runtime.heap_allocator())
	sc.shapes[key] = kept
	sc.bytes += size_of(Run) * (len(kept.runs) + len(kept.raw)) + 64
	return kept
}
// Where an offset stacked copy goes: past the tiles in use (U + 1 or V + 1).
// UDIMs only grow right and up, as in Blender: no V - 1.
stack_shift :: proc(t: Stack_Tile, tiles_u, tiles_v: int) -> [2]f32 {
	switch t {
	case .Up:    return {0, f32(tiles_v)}
	case .Right:
	}
	return {f32(tiles_u), 0}
}

// UDIM tile k (0 = 1001) as (column, row): ten tiles per row.
udim_tile :: proc(k: int) -> [2]int { return {k % 10, k / 10} }

// The UDIM number of tile k (1001, 1002, ...).
udim_number :: proc(k: int) -> int { return 1001 + k }

// Most tiles one packing may fill (UDIM numbers 1001 .. 1100).
MAX_TILES :: 100

// Packing with a fixed texel density (charts that don't fit spill into the
// next UDIM tile, U + 1), and/or each material on its own: its own 0-1 square
// (Overlap) or its own tiles side by side (Udim). Without a fixed density, each
// material's charts get the largest scale at which they fill their square.
@(private = "file")
pack_tiled :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result, layout: ^Pack_Layout) -> string {
	r.shrunk, r.fits_size = 0, 0
	p := prepare_charts(m, c, params)
	res, pad, infos := p.res, p.pad, p.infos
	n := c.chart_count
	nf := len(c.face_chart)
	if n == 0 || p.total_area <= 0 do return "nothing to pack"
	trace := os.get_env("OZONE_TRACE", context.temp_allocator) != ""
	own: Shape_Cache
	defer shape_cache_destroy(&own)
	cache := shared_shapes != nil ? shared_shapes : &own

	// Group per chart: its material (the one with the most area; the lower
	// index on a tie), or one group for all.
	by_material := params.material_squares != .Off && len(m.face_material) == nf
	group := make([]int, n, context.temp_allocator)
	n_groups := 1
	if by_material {
		acc := make(map[[2]i32]f64, 64, context.temp_allocator)
		for ch, f in c.face_chart do if ch >= 0 && int(ch) < n {
			p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
			acc[{ch, m.face_material[f]}] += f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
		}
		for ch in 0 ..< n {
			best_a := -1.0
			best_mat := i32(-1)
			for f in infos[ch].faces {
				mat := m.face_material[f]
				a := acc[{i32(ch), mat}]
				if a > best_a || (a == best_a && mat < best_mat) { best_a, best_mat = a, mat }
			}
			group[ch] = int(best_mat) + 1 // -1 (no material) is group 0
			n_groups = max(n_groups, group[ch] + 1)
		}
	}
	if c.stack_of != nil do for ch in 0 ..< min(n, len(c.stack_of)) do if s := c.stack_of[ch]; s >= 0 && int(s) < n do group[ch] = group[s]

	placed := make([]Placed_Chart, n, context.temp_allocator)
	lo := make([][2]f64, n, context.temp_allocator)
	scale := make([]f64, n, context.temp_allocator)
	tile := make([]int, n, context.temp_allocator)
	base, squares, end := 0, 0, 0
	for g in 0 ..< n_groups {
		members := make([dynamic]int, context.temp_allocator)
		for ci in p.orders[0] do if group[ci] == g && !is_stacked(c, ci) do append(&members, ci)
		if len(members) == 0 do continue
		k := base
		if params.density > 0 {
			// Fixed scale: fill tile after tile, largest charts first.
			s := f64(params.density)
			// Charts larger than a tile at this density (only those whose longer side
			// could be are tried alone) each get a tile of their own after the others,
			// scaled down to fit it; the rest keep the density.
			oversized := make([dynamic]int, context.temp_allocator)
			fitting := make([dynamic]int, context.temp_allocator)
			for ci in members {
				if infos[ci].side * s > f64(res - 2 * pad) {
					if _, _, _, fits := fit_alone(c, infos, ci, s, res, pad, n, cache, true); !fits { append(&oversized, ci); continue }
				}
				append(&fitting, ci)
			}
			remaining := fitting[:]
			for len(remaining) > 0 {
				if k >= MAX_TILES do return fmt.tprintf("more than %d tiles at %.4g texels per unit: lower the density", MAX_TILES, s)
				// The six plain strategies (and with few charts the seeded
				// variants): the first that fits everything left wins, else
				// the one that placed the most area.
				att := Attempt{placed = make([]Placed_Chart, n), shapes_lo = make([][2]f64, n)}
				ok := make([]bool, n)
				in_set := make([]bool, n, context.temp_allocator)
				for ci in remaining do in_set[ci] = true
				try_att := Attempt{placed = make([]Placed_Chart, n), shapes_lo = make([][2]f64, n)}
				try_ok := make([]bool, n)
				best_area := -1.0
				// The shuffled variants only help when everything left might fit this tile:
				// not when the charts alone cover more than it (they spill on anyway).
				left_area: f64
				for ci in remaining do left_area += infos[ci].area * s * s
				n_tries := 6 + (len(remaining) <= 300 && left_area <= f64(res) * f64(res) ? 42 : 0)
				for st in 0 ..< n_tries {
					order := make([dynamic]int, 0, len(remaining), context.temp_allocator)
					for ci in p.orders[st % 3] do if in_set[ci] do append(&order, ci)
					seed: u64 = 0
					if st >= 6 {
						// As in search_scale: the big charts' order shuffled a little.
						seed = u64(st) * 0x9e3779b97f4a7c15
						rng := seed
						head := min(len(order), 12)
						for _ in 0 ..< head {
							a := int(next_random(&rng) % u64(max(head - 1, 1)))
							if a + 1 < len(order) do order[a], order[a + 1] = order[a + 1], order[a]
						}
					}
					for &x in try_ok do x = false
					pack_at(c, infos, order[:], (st / 3) % 2, s, res, pad, nil, &try_att, seed, cache, try_ok)
					area: f64
					all := true
					for ci in remaining { if try_ok[ci] do area += infos[ci].area; else do all = false }
					if area > best_area {
						best_area = area
						copy(att.placed, try_att.placed); copy(att.shapes_lo, try_att.shapes_lo); copy(ok, try_ok)
					}
					if all do break
				}
				delete(try_att.placed); delete(try_att.shapes_lo); delete(try_ok)
				next := make([dynamic]int, context.temp_allocator)
				for ci in remaining {
					if ok[ci] { placed[ci], lo[ci], scale[ci], tile[ci] = att.placed[ci], att.shapes_lo[ci], s, k }
					else do append(&next, ci)
				}
				delete(att.placed); delete(att.shapes_lo); delete(ok)
				if len(next) == len(remaining) {
					// Not even one chart fits an empty tile: the largest is larger than a
					// tile at this density. It gets this tile to itself, scaled down to
					// the largest size that fits (found by halving); the others keep the
					// density and go on in the next tiles.
					big := remaining[0]
					for ci in remaining do if infos[ci].area > infos[big].area do big = ci
					pl, plo, found, ok_fit := fit_alone(c, infos, big, s, res, pad, n, cache, false)
					if !ok_fit do return fmt.tprintf("a chart doesn't fit a %d texel tile at any density (padding %d)", res, pad)
					placed[big], lo[big], scale[big], tile[big] = pl, plo, found, k
					r.shrunk += 1
					clear(&next)
					for ci in remaining do if ci != big do append(&next, ci)
					if trace do fmt.printfln("packing: tile %d holds one chart larger than a tile, scaled to %.4g texels per unit", udim_number(k), found)
					remaining = next[:]
					k += 1
					continue
				}
				if trace do fmt.printfln("packing: tile %d holds %d charts, %d left", udim_number(k), len(remaining) - len(next), len(next))
				remaining = next[:]
				k += 1
			}
			for ci in oversized {
				if k >= MAX_TILES do return fmt.tprintf("more than %d tiles at %.4g texels per unit: lower the density", MAX_TILES, s)
				pl, plo, found, ok_fit := fit_alone(c, infos, ci, s, res, pad, n, cache, false)
				if !ok_fit do return fmt.tprintf("a chart doesn't fit a %d texel tile at any density (padding %d)", res, pad)
				placed[ci], lo[ci], scale[ci], tile[ci] = pl, plo, found, k
				r.shrunk += 1
				if trace do fmt.printfln("packing: tile %d holds one chart larger than a tile, scaled to %.4g texels per unit", udim_number(k), found)
				k += 1
			}
		} else {
			// The largest scale at which this group fills its square.
			orders: [3][]int
			for o in 0 ..< 3 {
				f := make([dynamic]int, context.temp_allocator)
				for ci in p.orders[o] do if group[ci] == g do append(&f, ci)
				orders[o] = f[:]
			}
			area: f64
			for ci in orders[0] do area += infos[ci].area
			if area <= 0 do continue
			att, s := search_scale(c, infos, orders, res, pad, area, trace)
			if s < 0 do return "the charts don't fit at this size and padding (too many charts)"
			for ci in members do placed[ci], lo[ci], scale[ci], tile[ci] = att.placed[ci], att.shapes_lo[ci], s, k
			delete(att.placed); delete(att.shapes_lo)
			k += 1
		}
		squares += k - base
		end = max(end, k)
		// Own squares overlap (each material starts at 1001); UDIM goes on.
		if !(by_material && params.material_squares == .Overlap) do base = k
	}
	if c.stack_of != nil do for ch in 0 ..< min(n, len(c.stack_of)) do if s := c.stack_of[ch]; s >= 0 && int(s) < n {
		placed[ch], lo[ch], scale[ch], tile[ch] = placed[s], lo[s], scale[s], tile[s]
	}
	tiles_u, tiles_v := 1, 1
	for k in 0 ..< end { t := udim_tile(k); tiles_u = max(tiles_u, t.x + 1); tiles_v = max(tiles_v, t.y + 1) }

	unwrap_result_destroy_uvs(r)
	r.uvs = make([][2]f32, len(c.uvs))
	r.xref = make([]u32, len(c.uvs))
	for v in 0 ..< len(c.uvs) do r.xref[v] = c.src[v]
	for ch in 0 ..< n {
		pl := placed[ch]
		co, si := math.cos(pl.angle), math.sin(pl.angle)
		t := udim_tile(tile[ch])
		for v in infos[ch].verts {
			u, w := f64(c.uvs[v].x), f64(c.uvs[v].y)
			if !finite(u) || !finite(w) { u, w = 0, 0 }
			q := [2]f64{(u * co - w * si) * scale[ch], (u * si + w * co) * scale[ch]} - lo[ch]
			r.uvs[v] = {f32((f64(pl.x) + q.x) / f64(res) + f64(t.x)), f32((f64(pl.y) + q.y) / f64(res) + f64(t.y))}
			if is_stacked(c, ch) && !c.stack_overlap do r.uvs[v] += stack_shift(params.stack_tile, tiles_u, tiles_v)
		}
	}
	r.uv_index = make([]u32, len(c.uv_index))
	copy(r.uv_index, c.uv_index)
	r.face_chart = make([]i32, nf)
	copy(r.face_chart, c.face_chart)
	r.chart_count = n
	r.tiles, r.tiles_u, r.tiles_v = max(squares, 1), tiles_u, tiles_v
	// Texel density: the fixed one, or that of the material with the most area.
	if params.density > 0 {
		r.texel_density = params.density
		// Everything on one tile at a low density leaves texels empty: the
		// smallest power-of-two size that holds all charts at this density (by
		// packing them there) tells the artist which Size would do.
		if end == 1 && r.shrunk == 0 && !by_material {
			order := make([dynamic]int, context.temp_allocator)
			for ci in p.orders[0] do if !is_stacked(c, ci) do append(&order, ci)
			att := Attempt{placed = make([]Placed_Chart, n, context.temp_allocator), shapes_lo = make([][2]f64, n, context.temp_allocator)}
			for size := res / 2; size >= 64; size /= 2 {
				fits := false
				for criterion in 0 ..< 2 do if !fits do fits = pack_at(c, infos, order[:], criterion, f64(params.density), size, pad, nil, &att, 0, cache)
				if !fits do break
				r.fits_size = int(size)
			}
		}
	} else {
		garea := make([]f64, n_groups, context.temp_allocator)
		gscale := make([]f64, n_groups, context.temp_allocator)
		for ch in 0 ..< n { garea[group[ch]] += infos[ch].area; gscale[group[ch]] = scale[ch] }
		big := 0
		for g in 0 ..< n_groups do if garea[g] > garea[big] do big = g
		r.texel_density = f32(gscale[big])
	}
	measure(m, r)
	measure_even(m, r, params, scale, f64(r.texel_density))
	dup: f32
	if c.stack_of != nil {
		for t in 0 ..< nf do if ch := c.face_chart[t]; ch >= 0 && is_stacked(c, int(ch)) {
			q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			dup += abs(linalg.cross(q1 - q0, q2 - q0)) / 2
		}
		r.stacked = 0
		for s in c.stack_of do if s >= 0 do r.stacked += 1
	}
	// The share of the squares in use that the charts cover.
	r.utilization = (r.uv_area - dup) / f32(r.tiles)
	// Places in tiles are not kept for a stable repack.
	if layout != nil { clear(&layout.placed); layout.scale = 0 }
	return ""
}
// ---------------------------------------------------------------------------
// Packing into free space (the GUI's "Re-pack selection" and pinned charts,
// chartedit.odin): the charts marked in `moving` are placed, at their current
// size, where no other chart is. The other charts stay as they are; their
// texels (as laid out in `r`) are drawn into the grid first. Charts lying
// wholly outside the square (stacked copies moved by U + 1) take no space.

// Per chart of a result: faces, UV vertices and triangles, for make_shape.
// `c` gets the UVs in texels. Temp-allocated.
@(private = "file")
result_chart_infos :: proc(r: Unwrap_Result, res: i32) -> (c: Uv_Charts, infos: []Chart_Info) {
	n := 0
	for ch in r.face_chart do n = max(n, int(ch) + 1)
	c.uvs = make([dynamic][2]f32, len(r.uvs), context.temp_allocator)
	for uv, i in r.uvs do c.uvs[i] = uv * f32(res)
	c.uv_index = r.uv_index
	c.face_chart = r.face_chart
	c.chart_count = n
	infos = make([]Chart_Info, n, context.temp_allocator)
	faces := make([][dynamic]i32, n, context.temp_allocator)
	for ch, f in r.face_chart do if ch >= 0 {
		if faces[ch] == nil do faces[ch] = make([dynamic]i32, context.temp_allocator)
		append(&faces[ch], i32(f))
	}
	local := make(map[u32]i32, 64, context.temp_allocator)
	for ch in 0 ..< n {
		clear(&local)
		verts := make([dynamic]u32, context.temp_allocator)
		tris := make([][3]i32, len(faces[ch]), context.temp_allocator)
		for f, i in faces[ch] do for k in 0 ..< 3 {
			v := r.uv_index[3 * int(f) + k]
			id, found := local[v]
			if !found { id = i32(len(verts)); local[v] = id; append(&verts, v) }
			tris[i][k] = id
		}
		infos[ch] = {faces = faces[ch][:], verts = verts[:], raster_verts = verts[:], tris = tris}
	}
	return
}

// Draws a shape's own texels at (x, y) (atlas texels), clipped to the grid.
@(private = "file")
mark_shape_clipped :: proc(g: ^Grid, s: Shape, pad, x, y: i32) {
	for run in s.raw {
		row := y + pad + run.row
		if row < 0 || row >= g.h do continue
		a := max(x + pad + run.start, 0)
		b := min(x + pad + run.start + run.len, g.w)
		if a < b do set_range(grid_row(g, row), a, b)
	}
	for row in max(y + pad, 0) ..< min(y + pad + s.h + 1, g.h) do update_max_run(g, row)
}

// The fixed charts' texels in a grid (each drawn at the texels its
// fractional position touches).
@(private = "file")
grid_of_fixed :: proc(c: Uv_Charts, infos: []Chart_Info, fixed: []bool, res, pad: i32) -> Grid {
	g := grid_make(res + 2 * pad)
	for info, ch in infos {
		if !fixed[ch] || len(info.faces) == 0 do continue
		s := make_shape(c, info, 0, 1, pad)
		if s.lo.x >= f64(res) || s.lo.y >= f64(res) || s.lo.x + f64(s.w) <= 0 || s.lo.y + f64(s.h) <= 0 do continue // outside the square
		x0, y0 := i32(math.floor(s.lo.x)), i32(math.floor(s.lo.y))
		for dy in i32(0) ..= 1 do for dx in i32(0) ..= 1 do mark_shape_clipped(&g, s, pad, x0 + dx, y0 + dy)
	}
	return g
}

// Places the `moving` charts of `r` into the free space (lowest, then
// leftmost place; quarter turns when `rotate`), keeping their size. On
// success the UVs in `r` are changed; when a chart doesn't fit nothing is.
pack_into_free_space :: proc(r: ^Unwrap_Result, moving: []bool, resolution, padding: int, rotate: bool, tile := [2]int{}) -> (moved: int, ok: bool) {
	// Within one UDIM tile: the UVs are moved so that tile is the 0..1 square
	// for the packing (charts of other tiles lie outside it and don't count).
	shift_uvs(r.uvs, tile, -1)
	defer shift_uvs(r.uvs, tile, 1)
	res := i32(max(resolution, 16))
	pad := i32(clamp(padding, 0, 64))
	border := (pad + 1) / 2
	c, infos := result_chart_infos(r^, res)
	n := len(infos)
	fixed := make([]bool, n, context.temp_allocator)
	for ch in 0 ..< n do fixed[ch] = !(ch < len(moving) && moving[ch])
	g := grid_of_fixed(c, infos, fixed, res, pad)
	defer grid_destroy(&g)
	// Largest first.
	order := make([dynamic]int, context.temp_allocator)
	area := make([]f64, n, context.temp_allocator)
	for info, ch in infos {
		if fixed[ch] || len(info.faces) == 0 do continue
		for f in info.faces {
			q0, q1, q2 := c.uvs[c.uv_index[3 * f]], c.uvs[c.uv_index[3 * f + 1]], c.uvs[c.uv_index[3 * f + 2]]
			area[ch] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		}
		append(&order, ch)
	}
	slice.sort_by(order[:], proc(a, b: int) -> bool { return a < b }) // deterministic before the stable sort
	Ctx :: struct { area: []f64 }
	sort_ctx := Ctx{area}
	context.user_ptr = &sort_ctx
	slice.stable_sort_by(order[:], proc(a, b: int) -> bool { s := (^Ctx)(context.user_ptr); return s.area[a] > s.area[b] })
	new_uvs := make([][2]f32, len(r.uvs), context.temp_allocator)
	copy(new_uvs, r.uvs)
	angles := rotate ? []f64{0, math.PI / 2, math.PI, 3 * math.PI / 2} : []f64{0}
	for ch in order {
		info := infos[ch]
		best: Shape
		bx, by, best_crit: i32
		found := false
		for a in angles {
			s := make_shape(c, info, a, 1, pad)
			x, y, fits := find_place(&g, s, pad, border, res - border, max(i32), {0, 0})
			if !fits do continue
			crit := y + s.h
			if !found || crit < best_crit || (crit == best_crit && (y < by || (y == by && x < bx))) {
				best, bx, by, best_crit, found = s, x, y, crit, true
			}
		}
		if !found do return 0, false
		place_shape(&g, best, pad, bx, by)
		co, si := math.cos(best.angle), math.sin(best.angle)
		for v in info.verts {
			u, w := f64(c.uvs[v].x), f64(c.uvs[v].y)
			q := [2]f64{u * co - w * si, u * si + w * co} - best.lo
			new_uvs[v] = {f32((f64(bx) + q.x) / f64(res)), f32((f64(by) + q.y) / f64(res))}
		}
		moved += 1
	}
	copy(r.uvs, new_uvs)
	return moved, true
}

// Charts not in `fixed` whose texels (grown by the padding) touch a fixed
// chart's texels.
charts_overlapping :: proc(r: Unwrap_Result, fixed: []bool, resolution, padding: int, tile := [2]int{}) -> []bool {
	shift_uvs(r.uvs, tile, -1) // within one UDIM tile, as pack_into_free_space
	defer shift_uvs(r.uvs, tile, 1)
	res := i32(max(resolution, 16))
	pad := i32(clamp(padding, 0, 64))
	c, infos := result_chart_infos(r, res)
	n := len(infos)
	fx := make([]bool, n, context.temp_allocator)
	for ch in 0 ..< n do fx[ch] = ch < len(fixed) && fixed[ch]
	g := grid_of_fixed(c, infos, fx, res, pad)
	defer grid_destroy(&g)
	out := make([]bool, n, context.temp_allocator)
	for info, ch in infos {
		if fx[ch] || len(info.faces) == 0 do continue
		s := make_shape(c, info, 0, 1, pad)
		x0, y0 := i32(math.floor(s.lo.x)), i32(math.floor(s.lo.y))
		hit := false
		for run in s.runs { // the grown mask: origin = raw origin - pad
			row := y0 + run.row
			if row < 0 || row >= g.h do continue
			a, b := max(x0 + run.start, 0), min(x0 + run.start + run.len, g.w)
			if a < b && next_one(grid_row(&g, row), a, b) < b { hit = true; break }
		}
		out[ch] = hit
	}
	return out
}

// One chart alone on an empty tile at `scale`. check_only: whether it fits
// at that scale. Else: the largest scale up to `scale` at which it fits
// (halving the range 12 times, about 0.02% of the scale), and its placement.
@(private = "file")
fit_alone :: proc(c: Uv_Charts, infos: []Chart_Info, ci: int, scale: f64, res, pad: i32, n: int, cache: ^Shape_Cache, check_only: bool) -> (pl: Placed_Chart, lo: [2]f64, s: f64, ok: bool) {
	att := Attempt{placed = make([]Placed_Chart, n, context.temp_allocator), shapes_lo = make([][2]f64, n, context.temp_allocator)}
	done := make([]bool, n, context.temp_allocator)
	one := []int{ci}
	try :: proc(c: Uv_Charts, infos: []Chart_Info, one: []int, at: f64, res, pad: i32, att: ^Attempt, cache: ^Shape_Cache, done: []bool) -> bool {
		done[one[0]] = false
		pack_at(c, infos, one, 0, at, res, pad, nil, att, 0, cache, done)
		return done[one[0]]
	}
	if check_only {
		ok = try(c, infos, one, scale, res, pad, &att, cache, done)
		return att.placed[ci], att.shapes_lo[ci], scale, ok
	}
	fit_lo, fit_hi := 0.0, scale
	for _ in 0 ..< 12 {
		mid := (fit_lo + fit_hi) / 2
		if try(c, infos, one, mid, res, pad, &att, cache, done) {
			fit_lo = mid
			pl, lo, s, ok = att.placed[ci], att.shapes_lo[ci], mid, true
		} else do fit_hi = mid
	}
	return
}

// Whether a chart turned by `angle` at `scale` is wider or taller than
// `limit` texels (from its corners, without rasterising it).
@(private = "file")
shape_too_big :: proc(c: Uv_Charts, info: Chart_Info, angle, scale, limit: f64) -> bool {
	co, si := math.cos(angle), math.sin(angle)
	lo_x, lo_y, hi_x, hi_y := max(f64), max(f64), -max(f64), -max(f64)
	for v in info.raster_verts {
		u, w := f64(c.uvs[v].x), f64(c.uvs[v].y)
		if !finite(u) || !finite(w) do continue
		x, y := u * co - w * si, u * si + w * co
		lo_x, hi_x = min(lo_x, x), max(hi_x, x)
		lo_y, hi_y = min(lo_y, y), max(hi_y, y)
	}
	return (hi_x - lo_x) * scale > limit || (hi_y - lo_y) * scale > limit
}

// Moves all UVs by a whole UDIM tile (sign -1: from that tile to 0..1, +1: back).
@(private = "file")
shift_uvs :: proc(uvs: [][2]f32, tile: [2]int, sign: f32) {
	if tile == {} do return
	d := [2]f32{f32(tile.x), f32(tile.y)} * sign
	for &uv in uvs do uv += d
}
