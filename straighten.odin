package ozone

// Straightening strips (docs/straighten.md).
//
// A strip is a long, thin chart whose outline is two long sides and two short
// ends that meet at four corners (a wall, bevel or rim cut open across, a
// tube cut along its length). SLIM lays a strip cut from a cone (a leaning
// wall) out as an arc, its least-stretch shape. Here such a chart gets a
// prescribed outline instead, the idea of Boundary First Flattening (Sawhney
// & Crane 2017) with a fixed target: the long sides on two parallel lines
// (each by its own arc length), the ends square, and the inside by SLIM with
// that outline fixed. Kept only if the stretch it adds stays under the limit;
// the packer then keeps the strip horizontal (packer.odin, Uv_Charts.straight).
//
// No flipped triangles: the start inside is Tutte's embedding into the convex
// rectangle (no flips, Floater 1997), SLIM never steps across a flip, and the
// result is checked triangle by triangle; any doubt keeps the arc.

import "core:fmt"
import "core:math"
import "core:os"
import "core:math/linalg"
import "core:slice"

STRAIGHTEN_LIMIT :: f32(0.05) // default limit: 5% added stretch
STRIP_MIN_ASPECT :: 3.0       // long sides at least 3 times the ends
// The four corners: interior angle (sum over the chart's triangles, in 3D)
// between 50° and 130°; every other outline vertex is a smooth part of a side.
STRIP_CORNER_MIN :: 50.0 * math.PI / 180
STRIP_CORNER_MAX :: 130.0 * math.PI / 180

// Straightens every strip chart whose added stretch stays under `limit`
// (0.05 = 5%). Sets c.straight on their triangles; returns how many.
straighten_strips :: proc(m: Mesh, c: ^Uv_Charts, limit: f32) -> (done: int) {
	if limit <= 0 || c.chart_count == 0 do return
	n := c.chart_count
	nf := len(c.face_chart)
	start := make([]i32, n + 1, context.temp_allocator)
	for ch in c.face_chart do if ch >= 0 && int(ch) < n do start[ch + 1] += 1
	for i in 1 ..= n do start[i] += start[i - 1]
	faces := make([]i32, nf, context.temp_allocator)
	fill := make([]i32, n, context.temp_allocator)
	for ch, f in c.face_chart do if ch >= 0 && int(ch) < n {
		faces[start[ch] + fill[ch]] = i32(f)
		fill[ch] += 1
	}
	local := make([]i32, len(c.uvs), context.temp_allocator)
	for &x in local do x = -1
	for ch in 0 ..< n {
		if c.stack_of != nil && ch < len(c.stack_of) && c.stack_of[ch] >= 0 do continue
		fs := faces[start[ch]:start[ch + 1]]
		if len(fs) < 2 do continue
		verts, uvs, ok := straighten_chart(m, c^, fs, local, limit)
		if !ok do continue
		for v, i in verts do c.uvs[v] = uvs[i]
		if c.straight == nil do c.straight = make([]bool, nf)
		for f in fs do c.straight[f] = true
		done += 1
	}
	return
}

// OZONE_STRAIGHTDEBUG=1: why each chart was not straightened.
@(private = "file")
note :: proc(format: string, args: ..any) {
	if os.get_env("OZONE_STRAIGHTDEBUG", context.temp_allocator) == "" do return
	fmt.printf("straighten: ")
	fmt.printfln(format, ..args)
}

// One chart: its outline split into the four sides, laid on a rectangle, the
// inside solved. ok = false leaves the chart as it is.
@(private = "file")
straighten_chart :: proc(m: Mesh, c: Uv_Charts, fs: []i32, local: []i32, limit: f32) -> (verts: []u32, uvs: [][2]f32, ok: bool) {
	// Local numbering of the chart's vertices, in face order.
	vs := make([dynamic]u32, context.temp_allocator)
	tris := make([][3]i32, len(fs), context.temp_allocator)
	for f, t in fs do for k in 0 ..< 3 {
		v := c.uv_index[3 * int(f) + k]
		if local[v] < 0 { local[v] = i32(len(vs)); append(&vs, v) }
		tris[t][k] = local[v]
	}
	defer for v in vs do local[v] = -1
	nv := len(vs)
	pos := make([][3]f64, nv, context.temp_allocator)
	for v, i in vs { p := m.positions[c.src[v]]; pos[i] = {f64(p.x), f64(p.y), f64(p.z)} }

	// Outline: half-edges without a twin, one loop through all of them.
	half := make(map[[2]i32]bool, 3 * len(tris), context.temp_allocator)
	for t in tris do for k in 0 ..< 3 do half[{t[k], t[(k + 1) % 3]}] = true
	next := make([]i32, nv, context.temp_allocator)
	for &x in next do x = -1
	first: i32 = -1
	n_boundary := 0
	for t in tris do for k in 0 ..< 3 {
		a, b := t[k], t[(k + 1) % 3]
		if ([2]i32{b, a} in half) do continue
		if next[a] >= 0 do return // two outline edges leave one vertex: not a disk
		next[a] = b
		n_boundary += 1
		if first < 0 do first = a
	}
	if first < 0 || n_boundary < 4 do return
	loop := make([dynamic]i32, 0, n_boundary, context.temp_allocator)
	for v := first; v >= 0; {
		append(&loop, v)
		v = next[v]
		if v == first || len(loop) > n_boundary do break
	}
	if len(loop) != n_boundary { note("%d faces: %d outline loops edges, loop %d", len(fs), n_boundary, len(loop)); return } // holes, or more than one outline

	// Interior angle at each vertex (3D), and the corners.
	angle := make([]f64, nv, context.temp_allocator)
	for t in tris do for k in 0 ..< 3 {
		p, a, b := pos[t[k]], pos[t[(k + 1) % 3]], pos[t[(k + 2) % 3]]
		e1, e2 := linalg.normalize0(a - p), linalg.normalize0(b - p)
		angle[t[k]] += math.acos(clamp(linalg.dot(e1, e2), -1, 1))
	}
	corner: [4]int
	nc := 0
	for v, i in loop do if angle[v] >= STRIP_CORNER_MIN && angle[v] <= STRIP_CORNER_MAX {
		if nc == 4 { note("%d faces: over 4 corners", len(fs)); return }
		corner[nc] = i
		nc += 1
	}
	if nc != 4 { note("%d faces: %d corners", len(fs), nc); return }
	for v in loop do if angle[v] < STRIP_CORNER_MIN { note("%d faces: spike", len(fs)); return } // a sharp spike: not a strip
	nb := len(loop)
	edge_len :: proc(pos: [][3]f64, loop: []i32, i: int) -> f64 { return linalg.length(pos[loop[(i + 1) % len(loop)]] - pos[loop[i]]) }
	side: [4]f64
	for s in 0 ..< 4 {
		for i := corner[s]; i != corner[(s + 1) % 4]; i = (i + 1) % nb do side[s] += edge_len(pos, loop[:], i)
	}
	// Side 0 a long one.
	if side[0] + side[2] < side[1] + side[3] {
		corner = {corner[1], corner[2], corner[3], corner[0]}
		side = {side[1], side[2], side[3], side[0]}
	}
	if min(side[0], side[2]) < STRIP_MIN_ASPECT * max(side[1], side[3]) || side[1] <= 0 || side[3] <= 0 { note("%d faces: sides %v", len(fs), side); return }
	// Quick estimate first: the sides' length difference is the stretch it
	// adds at the edges (strip width / (2 x arc radius) for a cone's slice),
	// and the ends' difference what a taper adds.
	lim := f64(limit)
	if abs(side[0] - side[2]) / (side[0] + side[2]) > lim || abs(side[1] - side[3]) / (side[1] + side[3]) > lim { note("%d faces: estimate over the limit, sides %v", len(fs), side); return }

	// The rectangle: side 0 along U from (0,0), counter-clockwise like the
	// faces. Where along the strip each vertex goes (u) and how far across (v)
	// come from two harmonic functions on the surface: u = 0 on one end and 1
	// on the other, v = 0 on one long side and 1 on the other. On a cone's
	// slice u is the angle and the map is the arc unbent; across a thin strip
	// both sides get the same u where they face each other (placing each side
	// by its own arc length shears a strip one triangle wide).
	// The width from the area (an end cut along a quad's diagonal is longer
	// than the strip is wide).
	area := 0.0
	for t in tris do area += linalg.length(linalg.cross(pos[t[1]] - pos[t[0]], pos[t[2]] - pos[t[0]])) / 2
	L := (side[0] + side[2]) / 2
	W := area / L
	if !(W > 0) do return
	on_u := make([]bool, nv, context.temp_allocator)
	on_v := make([]bool, nv, context.temp_allocator)
	val_u := make([]f64, nv, context.temp_allocator)
	val_v := make([]f64, nv, context.temp_allocator)
	fixed := make([]bool, nv, context.temp_allocator)
	for s in 0 ..< 4 {
		for i := corner[s]; ; i = (i + 1) % nb {
			v := loop[i]
			fixed[v] = true
			switch s {
			case 0: on_v[v], val_v[v] = true, 0
			case 1: on_u[v], val_u[v] = true, 1
			case 2: on_v[v], val_v[v] = true, 1
			case 3: on_u[v], val_u[v] = true, 0
			}
			if i == corner[(s + 1) % 4] do break
		}
	}
	if !harmonic(pos, tris, on_u, val_u) || !harmonic(pos, tris, on_v, val_v) { note("%d faces: harmonic solve failed", len(fs)); return }
	init := make([][2]f64, nv, context.temp_allocator)
	for i in 0 ..< nv do init[i] = {L * val_u[i], W * val_v[i]}
	min_area := 1e-9 * L * W / f64(len(tris))
	flipped :: proc(tris: [][3]i32, uv: [][2]f64, min_area: f64) -> bool {
		for t in tris do if !(signed_area2(uv[t[0]], uv[t[1]], uv[t[2]]) > min_area) do return true
		return false
	}
	if flipped(tris, init, min_area) {
		// Tutte's embedding inside the same outline: no flips in a convex one.
		if !tutte_inside(tris, init, fixed) do return
		if flipped(tris, init, min_area) { note("%d faces: start has flips (a triangle with all corners on one side)", len(fs)); return }
	}

	// SLIM with the outline on its lines (a small mesh of the chart's own):
	// long-side vertices keep their v and slide along U, end vertices keep
	// their u and slide along V, the corners stay. Sliding lets each side find
	// its own spacing (placing them only by the harmonic u shears thin strips).
	dof := make([]bool, 2 * nv, context.temp_allocator)
	for i in 0 ..< nv {
		dof[2 * i] = on_u[i]
		dof[2 * i + 1] = on_v[i]
	}
	lm: Mesh
	lm.positions = make([dynamic][3]f32, nv, context.temp_allocator)
	lm.indices = make([dynamic]u32, 3 * len(tris), context.temp_allocator)
	for v, i in vs do lm.positions[i] = m.positions[c.src[v]]
	for t, i in tris do for k in 0 ..< 3 do lm.indices[3 * i + k] = u32(t[k])
	ids := make([]u32, nv, context.temp_allocator)
	for &x, i in ids do x = u32(i)
	lf := make([]i32, len(tris), context.temp_allocator)
	for &x, i in lf do x = i32(i)
	init32 := make([][2]f32, nv, context.temp_allocator)
	for p, i in init do init32[i] = {f32(p.x), f32(p.y)}
	suv, _, sok := slim_flatten(lm, ids, lf, init32, 30, 1e-3, dof)
	if !sok do return
	defer delete(suv)
	out := make([][2]f64, nv, context.temp_allocator)
	for p, i in suv do out[i] = {f64(p.x), f64(p.y)}
	// Every triangle the right way round (also the ones SLIM leaves out as
	// degenerate in 3D).
	lo, hi := out[0], out[0]
	for p in out { lo = {min(lo.x, p.x), min(lo.y, p.y)}; hi = {max(hi.x, p.x), max(hi.y, p.y)} }
	min_area = 1e-12 * (hi.x - lo.x) * (hi.y - lo.y)
	for t in tris do if !(signed_area2(out[t[0]], out[t[1]], out[t[2]]) > min_area) { note("%d faces: flip after SLIM", len(fs)); return }

	// The stretch it adds, against the arc: area-weighted 90th percentile and mean.
	old := make([][2]f64, nv, context.temp_allocator)
	for v, i in vs do old[i] = {f64(c.uvs[v].x), f64(c.uvs[v].y)}
	q_old, mean_old := strip_stretch(pos, tris, old)
	q_new, mean_new := strip_stretch(pos, tris, out)
	if (q_new > q_old + lim || mean_new > mean_old + lim) && os.get_env("OZONE_STRAIGHTFORCE", context.temp_allocator) == "" {
		q_t, m_t := strip_stretch(pos, tris, init)
		note("%d faces: stretch q90 %.3f -> %.3f, mean %.3f -> %.3f (Tutte %.3f %.3f), sides %v, corners %v of %d", len(fs), q_old, q_new, mean_old, mean_new, q_t, m_t, side, corner, nb)
		return
	}

	verts = vs[:]
	uvs = make([][2]f32, nv, context.temp_allocator)
	for p, i in out do uvs[i] = {f32(p.x), f32(p.y)}
	return verts, uvs, true
}

@(private = "file")
signed_area2 :: proc(a, b, c: [2]f64) -> f64 { return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }

// Tutte's embedding with the fixed vertices where they are: every free vertex
// at the average of its neighbours (uniform weights; no flips inside a convex
// outline). Fills `uv` for the free vertices.
@(private = "file")
tutte_inside :: proc(tris: [][3]i32, uv: [][2]f64, fixed: []bool) -> bool {
	n := len(uv)
	free := make([]i32, n, context.temp_allocator)
	nf: i32 = 0
	for i in 0 ..< n { free[i] = fixed[i] ? -1 : nf; if !fixed[i] do nf += 1 }
	if nf == 0 do return true
	// Each edge once, in triangle order (sums in the same order every run).
	edges := make(map[[2]i32]bool, 3 * len(tris), context.temp_allocator)
	trip := make([dynamic]Triplet, context.temp_allocator)
	rhs := make([][2]f64, nf, context.temp_allocator)
	for t in tris do for k in 0 ..< 3 {
		ea, eb := t[k], t[(k + 1) % 3]
		key := [2]i32{min(ea, eb), max(ea, eb)}
		if key in edges do continue
		edges[key] = true
		a, b := key[0], key[1]
		for pair in ([2][2]i32{{a, b}, {b, a}}) {
			i, j := pair[0], pair[1]
			if free[i] < 0 do continue
			append(&trip, Triplet{free[i], free[i], 1})
			if free[j] >= 0 {
				if i < j do append(&trip, Triplet{free[i], free[j], -1})
			} else {
				rhs[free[i]] += uv[j]
			}
		}
	}
	sa := sparse_assemble(int(nf), trip[:])
	defer sparse_assembly_destroy(&sa)
	ch := cholesky_analyze(sa.matrix_)
	defer cholesky_destroy(&ch)
	if !cholesky_factor(&ch, sa.matrix_) do return false
	col := make([]f64, nf, context.temp_allocator)
	for k in 0 ..< 2 {
		for i in 0 ..< int(nf) do col[i] = rhs[i][k]
		cholesky_solve(&ch, col, col)
		for i in 0 ..< n do if free[i] >= 0 do uv[i][k] = col[free[i]]
	}
	return true
}

// A harmonic function on the chart's surface (cotangent weights, each edge's
// weight kept positive so values stay between the boundary values): `val` is
// given where `dirichlet` is set and filled in everywhere else.
@(private = "file")
harmonic :: proc(pos: [][3]f64, tris: [][3]i32, dirichlet: []bool, val: []f64) -> bool {
	n := len(pos)
	free := make([]i32, n, context.temp_allocator)
	nf: i32 = 0
	for i in 0 ..< n { free[i] = dirichlet[i] ? -1 : nf; if !dirichlet[i] do nf += 1 }
	if nf == 0 do return true
	// Edge weights in triangle order (the same sums every run).
	weight := make(map[[2]i32]f64, 3 * len(tris), context.temp_allocator)
	order := make([dynamic][2]i32, context.temp_allocator)
	for t in tris do for k in 0 ..< 3 {
		a, b, o := t[(k + 1) % 3], t[(k + 2) % 3], t[k] // edge a-b, opposite corner o
		e1, e2 := pos[a] - pos[o], pos[b] - pos[o]
		cr := linalg.length(linalg.cross(e1, e2))
		cot := cr > 1e-300 ? linalg.dot(e1, e2) / cr : 0
		key := [2]i32{min(a, b), max(a, b)}
		if !(key in weight) do append(&order, key)
		weight[key] += clamp(cot, -1e4, 1e4) / 2
	}
	trip := make([dynamic]Triplet, context.temp_allocator)
	rhs := make([]f64, nf, context.temp_allocator)
	for key in order {
		w := max(weight[key], 1e-4)
		for pair in ([2][2]i32{{key[0], key[1]}, {key[1], key[0]}}) {
			i, j := pair[0], pair[1]
			if free[i] < 0 do continue
			append(&trip, Triplet{free[i], free[i], w})
			if free[j] >= 0 {
				if i < j do append(&trip, Triplet{free[i], free[j], -w})
			} else {
				rhs[free[i]] += w * val[j]
			}
		}
	}
	sa := sparse_assemble(int(nf), trip[:])
	defer sparse_assembly_destroy(&sa)
	ch := cholesky_analyze(sa.matrix_)
	defer cholesky_destroy(&ch)
	if !cholesky_factor(&ch, sa.matrix_) do return false
	cholesky_solve(&ch, rhs, rhs)
	for i in 0 ..< n do if free[i] >= 0 do val[i] = rhs[free[i]]
	return true
}

// Stretch of a chart's layout, per triangle max(s1, 1/s2) - 1 at the chart's
// own scale (UV area = 3D area): its area-weighted 90th percentile and mean.
@(private = "file")
strip_stretch :: proc(pos: [][3]f64, tris: [][3]i32, uv: [][2]f64) -> (q90, mean: f64) {
	a3 := make([]f64, len(tris), context.temp_allocator)
	total3, total_uv := 0.0, 0.0
	for t, i in tris {
		a3[i] = linalg.length(linalg.cross(pos[t[1]] - pos[t[0]], pos[t[2]] - pos[t[0]])) / 2
		total3 += a3[i]
		total_uv += abs(signed_area2(uv[t[0]], uv[t[1]], uv[t[2]])) / 2
	}
	if total3 <= 0 || total_uv <= 0 do return math.inf_f64(1), math.inf_f64(1)
	g := math.sqrt(total_uv / total3)
	Item :: struct { d, w: f64 }
	items := make([dynamic]Item, 0, len(tris), context.temp_allocator)
	sum, wsum := 0.0, 0.0
	for t, i in tris {
		if a3[i] <= 1e-6 * total3 / f64(len(tris)) do continue
		e1, e2 := pos[t[1]] - pos[t[0]], pos[t[2]] - pos[t[0]]
		x := linalg.normalize(e1)
		y := linalg.normalize0(linalg.cross(linalg.cross(e1, e2), e1))
		P := matrix[2, 2]f64{linalg.length(e1), linalg.dot(e2, x), 0, linalg.dot(e2, y)}
		q1, q2 := (uv[t[1]] - uv[t[0]]) / g, (uv[t[2]] - uv[t[0]]) / g
		Q := matrix[2, 2]f64{q1.x, q2.x, q1.y, q2.y}
		J := Q * linalg.inverse(P)
		// Singular values of a 2x2 matrix.
		a, b, cc, d := J[0, 0], J[0, 1], J[1, 0], J[1, 1]
		e, f := (a + d) / 2, (a - d) / 2
		gg, h := (cc + b) / 2, (cc - b) / 2
		qq, rr := math.sqrt(e * e + h * h), math.sqrt(f * f + gg * gg)
		s1, s2 := qq + rr, abs(qq - rr)
		dd := s2 > 1e-9 ? max(s1, 1 / s2) - 1 : 100
		append(&items, Item{dd, a3[i]})
		sum += dd * a3[i]
		wsum += a3[i]
	}
	if wsum <= 0 do return 0, 0
	// Weighted percentile (stable sort: the same order every run).
	slice.stable_sort_by(items[:], proc(a, b: Item) -> bool { return a.d < b.d })
	acc := 0.0
	q90 = items[len(items) - 1].d
	for it in items {
		acc += it.w
		if acc >= 0.9 * wsum { q90 = it.d; break }
	}
	return q90, sum / wsum
}
