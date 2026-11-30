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
//   - each of its corners takes the UV of the point on A's surface (within
//     that chart) nearest to the corner's mirror image, interpolated
//     barycentrically.
// B's charts are stacked copies of A's (stack_of), so the packer places them
// on top of A's (moved by U + 1 with Offset, for baking). B's seams are A's
// seams mirrored, on B's own edges.

import "core:fmt"
import "core:math"
import "core:math/linalg"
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

// Triangles bucketed in a uniform grid, for nearest-triangle queries.
@(private = "file")
Tri_Grid :: struct {
	cell:  f64,
	cells: map[[3]i32][dynamic]i32,
}

@(private = "file")
grid_key :: #force_inline proc(g: ^Tri_Grid, p: [3]f64) -> [3]i32 {
	return {i32(math.floor(p.x / g.cell)), i32(math.floor(p.y / g.cell)), i32(math.floor(p.z / g.cell))}
}

@(private = "file")
tri_pos :: #force_inline proc(m: Mesh, f: int, k: int) -> [3]f64 { return linalg.array_cast(m.positions[m.indices[3 * f + k]], f64) }

@(private = "file")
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
	b_uv := make(map[[2]u32][2]f32, 1024, context.temp_allocator) // (A chart, mesh vertex) -> UV
	any := false
	dbg_missing := 0
	dbg_far: f64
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
			if fa < 0 do fa, _ = grid_nearest(m, &g, mirror(pl, cen)) // nothing faces that way nearby: the nearest at all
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
		// 3. UVs: each corner's mirror image on A's surface within its chart.
		Filter :: struct { c: ^Uv_Charts, chart: i32 }
		allow :: proc(data: rawptr, f: i32) -> bool { fl := (^Filter)(data); return fl.c.face_chart[f] == fl.chart }
		// Each B face's corner UVs are looked up with that face's mirrored normal.
		face_dir := make(map[i32][3]f64, len(gr.b), context.temp_allocator)
		for f in gr.b do face_dir[f] = mirror_dir(pl, face_n(m, f))
		for f in gr.b {
			ch := b_chart[f]
			if ch < 0 do continue
			for k in 0 ..< 3 {
				v := m.indices[3 * int(f) + k]
				key := [2]u32{u32(ch), v}
				if key in b_uv do continue
				fl := Filter{c, ch}
				q := mirror(pl, linalg.array_cast(m.positions[v], f64))
				ff := Facing{m, c, ch, face_dir[f]}
				fa, w := grid_nearest(m, &g, q, facing, &ff)
				if fa < 0 do fa, w = grid_nearest(m, &g, q, allow, &fl)
				uv: [2]f32
				if fa >= 0 do for j in 0 ..< 3 do uv += c.uvs[c.uv_index[3 * int(fa) + j]] * f32(w[j])
				if fa < 0 do dbg_missing += 1
				else {
					d := linalg.length(tri_pos(m, int(fa), 0) * w[0] + tri_pos(m, int(fa), 1) * w[1] + tri_pos(m, int(fa), 2) * w[2] - q)
					dbg_far = max(dbg_far, d / g.cell)
				}
				b_uv[key] = uv
			}
		}
		any = true
		if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" {
			na := make(map[i32]int, 16, context.temp_allocator)
			nbc := make(map[i32]int, 16, context.temp_allocator)
			for f in gr.a do na[c.face_chart[f]] += 1
			for f in gr.b do if b_chart[f] >= 0 do nbc[b_chart[f]] += 1
			fmt.printfln("  plane %d: A %d faces in %d charts, B %d faces", pi, len(gr.a), len(na), len(gr.b))
			for ch, n in nbc do if n > 2 * na[ch] + 50 || na[ch] > 2 * n + 50 do fmt.printfln("    A chart %d: %d faces in A, %d in B", ch, na[ch], n)
		}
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
	vert_of := make(map[[2]u32]u32, 1024, context.temp_allocator) // (new B chart, mesh vertex) -> chart vertex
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
		for k in 0 ..< 3 {
			v := m.indices[3 * f + k]
			key := [2]u32{u32(nch), v}
			nv, have := vert_of[key]
			if !have {
				nv = u32(len(out.uvs))
				append(&out.uvs, b_uv[[2]u32{u32(a), v}])
				append(&out.src, v)
				vert_of[key] = nv
			}
			out.uv_index[3 * f + k] = nv
		}
	}
	out.chart_count = len(stack)
	out.stack_of = make([]i32, out.chart_count)
	copy(out.stack_of, stack[:])
	out.stack_overlap = c.stack_overlap
	out.edge_cost = c.edge_cost; c.edge_cost = nil
	out.no_cut = c.no_cut; c.no_cut = nil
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
			if r < 0.5 || r > 2 do fmt.printfln("    after: chart %d (copy of %d): uv/3d area %.3g", ch, out.stack_of[ch], r)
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
