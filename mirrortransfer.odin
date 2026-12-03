package ozone

// Mirror halves for halves that are triangulated differently (sculpts, scans,
// retopologised models): the second half takes the first half's charts.
//
// The artist's requirement for games (2026-11-30): on a symmetric model (an
// aircraft of two halves, a person in symmetric clothing) both halves get
// exactly the same UV charts, laid on top of each other; the texture then
// shows mirrored on one side, which is fine. stack_charts already does this
// when the halves' triangles mirror each other vertex for vertex (a mirror
// modifier). Otherwise every triangle of half B, mirrored across the plane,
// lands on half A's surface:
//   - its chart is the chart of the A triangle nearest to its mirrored
//     centre (smoothed by a majority filter, so B's chart borders don't
//     zig-zag where they cross A's seams);
//   - each of its corners takes the UV of the point on A's surface nearest
//     to the corner's mirror image, looked up per triangle among the A
//     triangles joined in UV to its landing triangle (details at step 3);
//   - a corner is one UV vertex where its triangles agree, split where A's
//     chart meets itself across its own seam.
// A plane whose halves don't really match (chart areas, triangles off the
// surface) is left alone. B's charts are stacked copies of A's (stack_of), so
// the packer places them on top of A's (moved by U + 1 with Offset, for
// baking). B's seams are A's seams mirrored, on B's own edges.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:os"

// Closest point on triangle abc to p, as barycentric weights (C. Ericson,
// "Real-Time Collision Detection", 2005, section 5.1.5).
closest_on_triangle :: proc(p, a, b, c: [3]f64) -> (bary: [3]f64) {
	ab, ac, ap := b - a, c - a, p - a
	d1, d2 := linalg.dot(ab, ap), linalg.dot(ac, ap)
	if d1 <= 0 && d2 <= 0 do return {1, 0, 0}
	bp := p - b
	d3, d4 := linalg.dot(ab, bp), linalg.dot(ac, bp)
	if d3 >= 0 && d4 <= d3 do return {0, 1, 0}
	vc := d1 * d4 - d3 * d2
	if vc <= 0 && d1 >= 0 && d3 <= 0 {
		v := d1 / (d1 - d3)
		return {1 - v, v, 0}
	}
	cp := p - c
	d5, d6 := linalg.dot(ab, cp), linalg.dot(ac, cp)
	if d6 >= 0 && d5 <= d6 do return {0, 0, 1}
	vb := d5 * d2 - d1 * d6
	if vb <= 0 && d2 >= 0 && d6 <= 0 {
		w := d2 / (d2 - d6)
		return {1 - w, 0, w}
	}
	va := d3 * d6 - d5 * d4
	if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
		w := (d4 - d3) / ((d4 - d3) + (d5 - d6))
		return {0, 1 - w, w}
	}
	denom := 1 / (va + vb + vc)
	v, w := vb * denom, vc * denom
	return {1 - v - w, v, w}
}

// Linear barycentric weights of q's projection into the plane of triangle f
// (not clamped: outside the triangle some are negative).
@(private = "file")
plane_bary :: proc(m: Mesh, f: i32, q: [3]f64) -> (w: [3]f64, ok: bool) {
	a, b, c := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
	e0, e1, d := b - a, c - a, q - a
	d00, d01, d11 := linalg.dot(e0, e0), linalg.dot(e0, e1), linalg.dot(e1, e1)
	d20, d21 := linalg.dot(d, e0), linalg.dot(d, e1)
	den := d00 * d11 - d01 * d01
	if den <= 1e-12 * d00 * d11 do return
	v := (d11 * d20 - d01 * d21) / den
	u := (d00 * d21 - d01 * d20) / den
	return {1 - v - u, v, u}, true
}

// Triangles bucketed in a uniform grid, for nearest-triangle queries.
Tri_Grid :: struct {
	cell:  f64,
	cells: map[[3]i32][dynamic]i32,
}

grid_key :: #force_inline proc(g: ^Tri_Grid, p: [3]f64) -> [3]i32 {
	return {i32(math.floor(p.x / g.cell)), i32(math.floor(p.y / g.cell)), i32(math.floor(p.z / g.cell))}
}

tri_pos :: #force_inline proc(m: Mesh, f: int, k: int) -> [3]f64 { return linalg.array_cast(m.positions[m.indices[3 * f + k]], f64) }

grid_build :: proc(m: Mesh, faces: []i32, cell: f64) -> (g: Tri_Grid) {
	g.cell = cell
	g.cells = make(map[[3]i32][dynamic]i32, len(faces), context.temp_allocator)
	for f in faces {
		p0, p1, p2 := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
		lo, hi := grid_key(&g, linalg.min(p0, linalg.min(p1, p2))), grid_key(&g, linalg.max(p0, linalg.max(p1, p2)))
		for x in lo.x ..= hi.x do for y in lo.y ..= hi.y do for z in lo.z ..= hi.z {
			k := [3]i32{x, y, z}
			if !(k in g.cells) do g.cells[k] = make([dynamic]i32, context.temp_allocator)
			append(&g.cells[k], f)
		}
	}
	return
}

// The triangle nearest to p among those `allow` accepts (nil: all), with the
// barycentric weights of the nearest point. Rings of cells are searched
// outwards until no nearer triangle can lie further out.
@(private = "file")
grid_nearest :: proc(m: Mesh, g: ^Tri_Grid, p: [3]f64, allow: proc(data: rawptr, f: i32) -> bool = nil, data: rawptr = nil) -> (best: i32, bary: [3]f64) {
	best = -1
	best_d := math.inf_f64(1)
	k0 := grid_key(g, p)
	for r in i32(0) ..< 64 {
		if best >= 0 && f64(r - 1) * g.cell > best_d do break
		for x in k0.x - r ..= k0.x + r do for y in k0.y - r ..= k0.y + r do for z in k0.z - r ..= k0.z + r {
			if max(abs(x - k0.x), abs(y - k0.y), abs(z - k0.z)) != r do continue // only the ring's shell
			list, ok := g.cells[{x, y, z}]
			if !ok do continue
			for f in list {
				if allow != nil && !allow(data, f) do continue
				a, b, c := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
				w := closest_on_triangle(p, a, b, c)
				d := linalg.length(a * w[0] + b * w[1] + c * w[2] - p)
				if d < best_d { best_d, best, bary = d, f, w }
			}
		}
	}
	return
}

// Gives half B of every mirror-split unit whose halves were not stacked
// vertex for vertex the charts of half A (see the top of the file). `side`,
// `plane_of`, `planes` come from symmetry_borders. Returns the number of B
// charts made.
transfer_mirror_halves :: proc(m: Mesh, c: ^Uv_Charts, side: []i8, plane_of: []i32, planes: []Mirror_Plane) -> int {
	nf := triangle_count(m)
	if nf == 0 || c.chart_count == 0 || len(side) != nf do return 0
	// Faces per plane and side; skip units already stacked.
	Group :: struct { a, b: [dynamic]i32, stacked: bool }
	groups := make([]Group, len(planes), context.temp_allocator)
	for &gr in groups { gr.a = make([dynamic]i32, context.temp_allocator); gr.b = make([dynamic]i32, context.temp_allocator) }
	for f in 0 ..< nf {
		pi := plane_of[f]
		if pi < 0 || side[f] == 0 do continue
		gr := &groups[pi]
		if side[f] > 0 do append(&gr.a, i32(f)); else do append(&gr.b, i32(f))
		if c.stack_of != nil && c.face_chart[f] >= 0 && c.stack_of[c.face_chart[f]] >= 0 do gr.stacked = true
	}

	b_chart := make([]i32, nf, context.temp_allocator) // per B face: its A chart (label), -1 elsewhere
	for &x in b_chart do x = -1
	face_uv := make([][3][2]f64, nf, context.temp_allocator) // per B face: its corners' UVs, looked up per face
	any := false
	dbg_missing := 0
	dbg_far: f64
	dbg_off := 0
	dbg_collapsed := 0
	dbg_own := 0
	dbg_fallback := 0
	defer if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" do fmt.printfln("mirror transfer: %d corners without a chart point, farthest %.1f cells", dbg_missing, dbg_far)
	for &gr, pi in groups {
		if gr.stacked || len(gr.a) == 0 || len(gr.b) == 0 do continue
		pl := planes[pi]
		mirror :: #force_inline proc(pl: Mirror_Plane, p: [3]f64) -> [3]f64 { return p - pl.n * (2 * linalg.dot(p - pl.centre, pl.n)) }
		// Grid cells about twice the mean edge of half A.
		edge_sum: f64
		for f in gr.a do edge_sum += linalg.length(tri_pos(m, int(f), 1) - tri_pos(m, int(f), 0))
		g := grid_build(m, gr.a[:], max(2 * edge_sum / f64(len(gr.a)), 1e-9))
		// Only A triangles facing the same way as the mirrored B triangle or corner
		// count: on thin parts (an ear, a fin) the front and back of a chart lie
		// close together, and the nearest point on the wrong sheet folds the UVs.
		mirror_dir :: #force_inline proc(pl: Mirror_Plane, d: [3]f64) -> [3]f64 { return d - pl.n * (2 * linalg.dot(d, pl.n)) }
		face_n :: #force_inline proc(m: Mesh, f: i32) -> [3]f64 { return linalg.normalize0(linalg.cross(tri_pos(m, int(f), 1) - tri_pos(m, int(f), 0), tri_pos(m, int(f), 2) - tri_pos(m, int(f), 0))) }
		Facing :: struct { m: Mesh, c: ^Uv_Charts, chart: i32, dir: [3]f64 }
		facing :: proc(data: rawptr, f: i32) -> bool {
			fl := (^Facing)(data)
			if fl.chart >= 0 && fl.c.face_chart[f] != fl.chart do return false
			return linalg.dot(face_n(fl.m, f), fl.dir) > 0.3
		}
		// 1. Labels: the chart of the nearest A triangle facing like each B triangle, mirrored.
		for f in gr.b {
			cen := (tri_pos(m, int(f), 0) + tri_pos(m, int(f), 1) + tri_pos(m, int(f), 2)) / 3
			// The outward normal, reflected, is the outward normal of the matching A surface.
			fl := Facing{m, c, -1, mirror_dir(pl, face_n(m, f))}
			fa, _ := grid_nearest(m, &g, mirror(pl, cen), facing, &fl)
			if fa < 0 { fa, _ = grid_nearest(m, &g, mirror(pl, cen)); dbg_fallback += 1 } // nothing faces that way nearby: the nearest at all
			if fa >= 0 do b_chart[f] = c.face_chart[fa]
		}
		// 2. Majority filter within B, so chart borders don't zig-zag.
		in_b := make(map[i32]bool, len(gr.b), context.temp_allocator)
		for f in gr.b do in_b[f] = true
		nb := make(map[i32][3]i32, len(gr.b), context.temp_allocator)
		{
			first := make(map[[2]u32]i32, 3 * len(gr.b) / 2, context.temp_allocator)
			cnt := make(map[i32]int, len(gr.b), context.temp_allocator)
			for f in gr.b do nb[f] = {-1, -1, -1}
			for f in gr.b do for k in 0 ..< 3 {
				va, vb := m.indices[3 * int(f) + k], m.indices[3 * int(f) + (k + 1) % 3]
				key := [2]u32{min(va, vb), max(va, vb)}
				if o, found := first[key]; found {
					if cnt[f] < 3 { x := nb[f]; x[cnt[f]] = o; nb[f] = x; cnt[f] += 1 } // non-manifold edges: more than three neighbours
					if cnt[o] < 3 { y := nb[o]; y[cnt[o]] = f; nb[o] = y; cnt[o] += 1 }
				} else do first[key] = f
			}
		}
		for _ in 0 ..< 3 {
			changed := 0
			for f in gr.b {
				n3 := nb[f]
				if n3[0] < 0 || n3[1] < 0 || n3[2] < 0 do continue
				l0, l1, l2 := b_chart[n3[0]], b_chart[n3[1]], b_chart[n3[2]]
				maj := i32(-1)
				if l0 == l1 || l0 == l2 do maj = l0
				else if l1 == l2 do maj = l1
				if maj >= 0 && maj != b_chart[f] { b_chart[f] = maj; changed += 1 }
			}
			if changed == 0 do break
		}
		// 3. UVs. Each B face first lands on A (its mirrored centre, within its
		// chart, facing the same way); its corners then look only at A triangles
		// near that landing point, so the three corners of one face can't land on
		// different sheets of a thin part. The UV is the found triangle's UV
		// extended linearly (barycentric weights of the point projected into its
		// plane, not clamped to the triangle), so corners beyond A's chart border
		// spread out instead of collapsing onto the border. A vertex shared by
		// several faces of the chart gets the mean of their lookups.
		a_nb := make(map[i32][3]i32, len(gr.a), context.temp_allocator) // A faces across each UV edge
		{
			first := make(map[[2]u32]i32, 3 * len(gr.a) / 2, context.temp_allocator)
			for f in gr.a do a_nb[f] = {-1, -1, -1}
			for f in gr.a do for k in 0 ..< 3 {
				ua, ub := c.uv_index[3 * int(f) + k], c.uv_index[3 * int(f) + (k + 1) % 3]
				key := [2]u32{min(ua, ub), max(ua, ub)}
				o, found := first[key]
				if !found { first[key] = f; continue }
				x, y := a_nb[f], a_nb[o]
				if x[k] < 0 { x[k] = o; a_nb[f] = x }
				for j in 0 ..< 3 do if y[j] < 0 { y[j] = f; a_nb[o] = y; break }
			}
		}
		local := make([dynamic]i32, 0, 64, context.temp_allocator)
		slice_has :: proc(s: []i32, x: i32) -> bool { for y in s do if y == x do return true; return false }
		Filter :: struct { c: ^Uv_Charts, chart: i32 }
		allow :: proc(data: rawptr, f: i32) -> bool { fl := (^Filter)(data); return fl.c.face_chart[f] == fl.chart }
		for f in gr.b {
			ch := b_chart[f]
			if ch < 0 do continue
			dir := mirror_dir(pl, face_n(m, f))
			own := (tri_pos(m, int(f), 0) + tri_pos(m, int(f), 1) + tri_pos(m, int(f), 2)) / 3
			fc := Facing{m, c, ch, dir}
			land, lw := grid_nearest(m, &g, mirror(pl, own), facing, &fc)
			if land < 0 { fl := Filter{c, ch}; land, lw = grid_nearest(m, &g, mirror(pl, own), allow, &fl) }
			if land < 0 { dbg_missing += 3; continue }
			at := tri_pos(m, int(land), 0) * lw[0] + tri_pos(m, int(land), 1) * lw[1] + tri_pos(m, int(land), 2) * lw[2]
			// Around the landing point: the face's own size plus a grid cell.
			size: f64
			for k in 0 ..< 3 do size = max(size, linalg.length(tri_pos(m, int(f), k) - own))
			// The A triangles joined to the landing one in UV (sharing UV edges)
			// within that radius: layered sheets (fur shells, a fin's two sides)
			// lie close in space but aren't joined, so corners can't jump to them.
			r := size + g.cell
			clear(&local)
			append(&local, land)
			for i := 0; i < len(local); i += 1 {
				for o in a_nb[local[i]] {
					if o < 0 || slice_has(local[:], o) do continue
					cen := (tri_pos(m, int(o), 0) + tri_pos(m, int(o), 1) + tri_pos(m, int(o), 2)) / 3
					if linalg.length(cen - at) < r do append(&local, o)
				}
			}
			uvs: [3][2]f64
			worst: f64
			for k in 0 ..< 3 {
				v := m.indices[3 * int(f) + k]
				q := mirror(pl, linalg.array_cast(m.positions[v], f64))
				fa, w := land, lw
				best := math.inf_f64(1)
				for o in local {
					a0, a1, a2 := tri_pos(m, int(o), 0), tri_pos(m, int(o), 1), tri_pos(m, int(o), 2)
					wo := closest_on_triangle(q, a0, a1, a2)
					if d := linalg.length(a0 * wo[0] + a1 * wo[1] + a2 * wo[2] - q); d < best { best, fa, w = d, o, wo }
				}
				worst = max(worst, best)
				if lin, ok := plane_bary(m, fa, q); ok {
					// Only a short way beyond the triangle (about the B face's size) is
					// the linear extension trustworthy; past a sliver it runs off.
					a0, a1, a2 := tri_pos(m, int(fa), 0), tri_pos(m, int(fa), 1), tri_pos(m, int(fa), 2)
					if linalg.length(a0 * lin[0] + a1 * lin[1] + a2 * lin[2] - (a0 * w[0] + a1 * w[1] + a2 * w[2])) < size do w = lin
				}
				for j in 0 ..< 3 do uvs[k] += linalg.array_cast(c.uvs[c.uv_index[3 * int(fa) + j]], f64) * w[j]
			}
			// A face lying off A's surface by more than its own size has no
			// mirror image on A (a small asymmetry: a tuft, a strap); its corners
			// would all snap to the same few points and collapse. It keeps its own
			// shape instead, through the landing triangle's map, extended linearly.
			// The same where the lookup left the face collapsed or turned over
			// (a coarse piece: one big B triangle whose corners land on A's
			// edges in a row): it should cover what A's map gives its own
			// shape (the landing triangle's UV per 3D area, mirrored).
			collapsed := false
			{
				a0, a1, a2 := tri_pos(m, int(land), 0), tri_pos(m, int(land), 1), tri_pos(m, int(land), 2)
				l3 := linalg.length(linalg.cross(a1 - a0, a2 - a0)) / 2
				u0, u1, u2 := linalg.array_cast(c.uvs[c.uv_index[3 * int(land)]], f64), linalg.array_cast(c.uvs[c.uv_index[3 * int(land) + 1]], f64), linalg.array_cast(c.uvs[c.uv_index[3 * int(land) + 2]], f64)
				if l3 > 0 {
					want := -linalg.cross(u1 - u0, u2 - u0) / 2 / l3 * tri_area3(m, f) // mirrored: the other turn
					got := linalg.cross(uvs[1] - uvs[0], uvs[2] - uvs[0]) / 2
					collapsed = got * want <= 0 || abs(got) < 0.1 * abs(want)
				}
			}
			if worst > size || collapsed {
				if collapsed do dbg_collapsed += 1
				else do dbg_off += 1
				for k in 0 ..< 3 {
					q := mirror(pl, tri_pos(m, int(f), k))
					if lin, ok := plane_bary(m, land, q); ok {
						uvs[k] = {}
						for j in 0 ..< 3 do uvs[k] += linalg.array_cast(c.uvs[c.uv_index[3 * int(land) + j]], f64) * lin[j]
					}
				}
			}
			if collapsed && os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" {
				a0, a1, a2 := tri_pos(m, int(land), 0), tri_pos(m, int(land), 1), tri_pos(m, int(land), 2)
				fmt.printfln("    re-laid B face %d (land %d): uv area now %.3g, its 3D area %.3g, land normal . face normal %.2f, land 3D area %.3g", f, land, linalg.cross(uvs[1] - uvs[0], uvs[2] - uvs[0]) / 2, tri_area3(m, f), linalg.dot(face_n(m, land), mirror_dir(pl, face_n(m, f))), linalg.length(linalg.cross(a1 - a0, a2 - a0)) / 2)
			}
			dbg_far = max(dbg_far, worst / g.cell)
			// Still collapsed (the landing triangle stands across the face, so
			// its plane can't carry the face's shape): the face keeps the UVs
			// it got when its own half was unwrapped, as a small chart of its own.
			if collapsed {
				got := linalg.cross(uvs[1] - uvs[0], uvs[2] - uvs[0]) / 2
				a0, a1, a2 := tri_pos(m, int(land), 0), tri_pos(m, int(land), 1), tri_pos(m, int(land), 2)
				u0, u1, u2 := linalg.array_cast(c.uvs[c.uv_index[3 * int(land)]], f64), linalg.array_cast(c.uvs[c.uv_index[3 * int(land) + 1]], f64), linalg.array_cast(c.uvs[c.uv_index[3 * int(land) + 2]], f64)
				l3 := linalg.length(linalg.cross(a1 - a0, a2 - a0)) / 2
				want := l3 > 0 ? -linalg.cross(u1 - u0, u2 - u0) / 2 / l3 * tri_area3(m, f) : 0
				if got * want <= 0 || abs(got) < 0.1 * abs(want) { b_chart[f] = -1; dbg_own += 1; continue }
			}
			face_uv[f] = uvs
		}
		// Accept the transfer only where B really is A's mirror image: per A chart
		// the 3D area of the B faces given it matches A's (in all, within 10% of
		// the half's area), and hardly any B face lies off A. Coarse low-poly
		// pieces cut by the plane through their triangles, or pieces only roughly
		// symmetric, keep their own charts.
		area3 := make(map[i32][2]f64, 16, context.temp_allocator)
		half: f64
		for f in gr.a { x := area3[c.face_chart[f]]; x[0] += tri_area3(m, f); area3[c.face_chart[f]] = x; half += tri_area3(m, f) }
		for f in gr.b do if b_chart[f] >= 0 { x := area3[b_chart[f]]; x[1] += tri_area3(m, f); area3[b_chart[f]] = x }
		// Summed in chart order: a map iterates in an order that depends on its
		// address, and a float sum's last bits on the order.
		charts_seen := make([dynamic]i32, 0, len(area3), context.temp_allocator)
		for ch in area3 do append(&charts_seen, ch)
		slice.sort(charts_seen[:])
		mismatch: f64
		for ch in charts_seen { x := area3[ch]; mismatch += abs(x[0] - x[1]) }
		ok := half > 0 && mismatch <= 0.1 * half && f64(dbg_off) <= 0.05 * f64(len(gr.b))
		if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" {
			fmt.printfln("  plane %d: A %d faces, B %d faces, %d B faces off A, %d re-laid (collapsed or turned), %d kept their own UVs, %d labels by fallback, chart areas differ by %.0f%% of the half: %s",
				pi, len(gr.a), len(gr.b), dbg_off, dbg_collapsed, dbg_own, dbg_fallback, 100 * mismatch / max(half, 1e-30), ok ? "transferred" : "kept")
		}
		dbg_off, dbg_fallback, dbg_collapsed, dbg_own = 0, 0, 0, 0
		if !ok {
			for f in gr.b do b_chart[f] = -1
			continue
		}
		any = true
	}
	if !any do return 0

	// Rebuild: charts of other faces kept (renumbered); B faces get one new
	// chart per A chart they use, a stacked copy of it.
	new_id := make([]i32, c.chart_count, context.temp_allocator)
	for &x in new_id do x = -1
	kept := 0
	for f in 0 ..< nf {
		ch := c.face_chart[f]
		if ch < 0 || b_chart[f] >= 0 || new_id[ch] >= 0 do continue
		new_id[ch] = i32(kept)
		kept += 1
	}
	out: Uv_Charts
	out.uv_index = make([]u32, len(c.uv_index))
	out.face_chart = make([]i32, nf)
	vmap := make(map[u32]u32, len(c.uvs), context.temp_allocator)
	for f in 0 ..< nf {
		if b_chart[f] >= 0 do continue
		out.face_chart[f] = c.face_chart[f] >= 0 ? new_id[c.face_chart[f]] : -1
		for k in 0 ..< 3 {
			v := c.uv_index[3 * f + k]
			nv, found := vmap[v]
			if !found {
				nv = u32(len(out.uvs))
				append(&out.uvs, c.uvs[v])
				append(&out.src, c.src[v])
				vmap[v] = nv
			}
			out.uv_index[3 * f + k] = nv
		}
	}
	stack := make([dynamic]i32, kept, context.temp_allocator)
	for &s in stack do s = -1
	if c.stack_of != nil do for ch in 0 ..< min(len(c.stack_of), len(new_id)) {
		if new_id[ch] < 0 do continue
		if s := c.stack_of[ch]; s >= 0 && int(s) < len(new_id) && new_id[s] >= 0 do stack[new_id[ch]] = new_id[s]
	}
	copy_of := make(map[i32]i32, 64, context.temp_allocator) // A chart (old id) -> new B chart
	// A vertex of B shared by faces of one B chart is one UV vertex where the
	// faces' lookups agree, and is split where they don't: there A's chart
	// touches itself across its own seam (a tube cut open), and B gets that
	// seam too. Agreeing lookups are averaged.
	Cluster :: struct { id: u32, rep: [2]f64 }
	vert_of := make(map[[2]u32][dynamic]Cluster, 1024, context.temp_allocator) // (new B chart, mesh vertex) -> its UV vertices
	sum := make([dynamic][3]f64, 0, 1024, context.temp_allocator) // per new UV vertex: u, v, count
	base := u32(len(out.uvs))
	made := 0
	for f in 0 ..< nf {
		a := b_chart[f]
		if a < 0 do continue
		nch, found := copy_of[a]
		if !found {
			nch = i32(len(stack))
			append(&stack, new_id[a])
			copy_of[a] = nch
			made += 1
		}
		out.face_chart[f] = nch
		fu := face_uv[f]
		tol := 0.25 * max(linalg.length(fu[1] - fu[0]), linalg.length(fu[2] - fu[1]), linalg.length(fu[0] - fu[2]))
		for k in 0 ..< 3 {
			v := m.indices[3 * f + k]
			key := [2]u32{u32(nch), v}
			if !(key in vert_of) do vert_of[key] = make([dynamic]Cluster, context.temp_allocator)
			list := &vert_of[key]
			nv := ~u32(0)
			for cl in list do if linalg.length(cl.rep - fu[k]) <= tol { nv = cl.id; break }
			if nv == ~u32(0) {
				nv = u32(len(out.uvs))
				append(&out.uvs, [2]f32{})
				append(&out.src, v)
				append(&sum, [3]f64{})
				append(list, Cluster{nv, fu[k]})
			}
			s := &sum[nv - base]
			s^ += {fu[k].x, fu[k].y, 1}
			out.uv_index[3 * f + k] = nv
		}
	}
	for s, i in sum do out.uvs[base + u32(i)] = {f32(s.x / s.z), f32(s.y / s.z)}
	out.chart_count = len(stack)
	out.stack_of = make([]i32, out.chart_count)
	copy(out.stack_of, stack[:])
	out.stack_overlap = c.stack_overlap
	out.edge_cost = c.edge_cost; c.edge_cost = nil
	out.no_cut = c.no_cut; c.no_cut = nil
	out.straight = c.straight; c.straight = nil
	// Both halves stay as they are (Box Cutter mustn't cut one of them alone).
	if out.no_cut == nil do out.no_cut = make([]bool, nf)
	for &gr in groups do if !gr.stacked && len(gr.a) > 0 && len(gr.b) > 0 {
		for f in gr.a do out.no_cut[f] = true
		for f in gr.b do out.no_cut[f] = true
	}
	if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" {
		// Per chart: UV area / 3D area, before and after (a collapse shows as ~0).
		ratio :: proc(m: Mesh, ch: ^Uv_Charts, want: i32) -> f64 {
			a3, au: f64
			for f in 0 ..< len(ch.face_chart) do if ch.face_chart[f] == want {
				p0, p1, p2 := tri_pos(m, f, 0), tri_pos(m, f, 1), tri_pos(m, f, 2)
				a3 += linalg.length(linalg.cross(p1 - p0, p2 - p0)) / 2
				q0, q1, q2 := ch.uvs[ch.uv_index[3 * f]], ch.uvs[ch.uv_index[3 * f + 1]], ch.uvs[ch.uv_index[3 * f + 2]]
				au += f64(abs(linalg.cross(q1 - q0, q2 - q0))) / 2
			}
			return au / max(a3, 1e-30)
		}
		owner := make([]i32, len(out.uvs), context.temp_allocator)
		for &o in owner do o = -1
		shared := 0
		for f in 0 ..< nf do for k in 0 ..< 3 {
			v := out.uv_index[3 * f + k]
			if owner[v] >= 0 && owner[v] != out.face_chart[f] do shared += 1
			owner[v] = out.face_chart[f]
		}
		fmt.printfln("    after: %d corners whose UV vertex also belongs to another chart; %d UV vertices, %d charts", shared, len(out.uvs), out.chart_count)
		tiny: [3]int // A, B, other
		for f in 0 ..< nf {
			p0, p1, p2 := tri_pos(m, f, 0), tri_pos(m, f, 1), tri_pos(m, f, 2)
			a3 := linalg.length(linalg.cross(p1 - p0, p2 - p0)) / 2
			q0, q1, q2 := out.uvs[out.uv_index[3 * f]], out.uvs[out.uv_index[3 * f + 1]], out.uvs[out.uv_index[3 * f + 2]]
			au := f64(abs(linalg.cross(q1 - q0, q2 - q0))) / 2
			if a3 > 0 && au < 0.01 * a3 do tiny[b_chart[f] >= 0 ? 1 : (plane_of[f] >= 0 && side[f] > 0 ? 0 : 2)] += 1
		}
		fmt.printfln("    after: triangles with under 1%% of their UV area: %d in A halves, %d in B halves, %d elsewhere", tiny[0], tiny[1], tiny[2])
		for ch in i32(0) ..< i32(out.chart_count) {
			r := ratio(m, &out, ch)
			if r < 0.5 || r > 2 {
				fmt.printfln("    after: chart %d (copy of %d): uv/3d area %.3g", ch, out.stack_of[ch], r)
				// Signed UV areas: folds show as faces of the minority sign; big faces as a few huge ratios.
				pos, neg, big_uv, all_uv: f64
				nbig, nf2 := 0, 0
				for f in 0 ..< nf do if out.face_chart[f] == ch {
					q0, q1, q2 := out.uvs[out.uv_index[3 * f]], out.uvs[out.uv_index[3 * f + 1]], out.uvs[out.uv_index[3 * f + 2]]
					s := f64(linalg.cross(q1 - q0, q2 - q0)) / 2
					if s > 0 do pos += s; else do neg -= s
					a3 := tri_area3(m, i32(f))
					all_uv += abs(s)
					nf2 += 1
					if abs(s) > 4 * a3 { big_uv += abs(s); nbig += 1 }
				}
				fmt.printfln("      signed +%.4g / -%.4g; %d of %d faces over 4x hold %.0f%% of the UV area", pos, neg, nbig, nf2, 100 * big_uv / max(all_uv, 1e-30))
			}
		}
		for ch in i32(0) ..< i32(c.chart_count) {
			r := ratio(m, c, ch)
			if r < 0.5 || r > 2 do fmt.printfln("    before: chart %d: uv/3d area %.3g", ch, r)
		}
	}
	uv_charts_destroy(c)
	c^ = out
	return made
}

@(private = "file")
tri_area3 :: proc(m: Mesh, f: i32) -> f64 { return linalg.length(linalg.cross(tri_pos(m, int(f), 1) - tri_pos(m, int(f), 0), tri_pos(m, int(f), 2) - tri_pos(m, int(f), 0))) / 2 }

// Whether some triangle of the grid passes within tol of p (the grid's cells
// at least tol wide).
near_surface :: proc(m: Mesh, g: ^Tri_Grid, p: [3]f64, tol: f64) -> bool {
	k0 := grid_key(g, p)
	for x in k0.x - 1 ..= k0.x + 1 do for y in k0.y - 1 ..= k0.y + 1 do for z in k0.z - 1 ..= k0.z + 1 {
		list, ok := g.cells[{x, y, z}]
		if !ok do continue
		for f in list {
			a, b, c := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
			w := closest_on_triangle(p, a, b, c)
			if linalg.length(a * w[0] + b * w[1] + c * w[2] - p) <= tol do return true
		}
	}
	return false
}
