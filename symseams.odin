package ozone

// Symmetric seams: on a mirror-symmetric piece, the seams of one half are
// mirrored onto the other, as a pattern maker cuts a symmetric garment.
//
// Unlike Mirror halves (stack.odin), the plane of symmetry is not made a
// seam: charts that cross it stay whole and come out symmetric themselves (a
// back piece "cut on the fold"), and the halves are not stacked.
//
//   1. Pass one: the symmetric pieces are split along their planes
//      (symmetry_borders) and cut as usual. Only the seams inside the first
//      half (side +1) are kept.
//   2. They are mirrored onto the second half: each seam vertex goes to the
//      nearest vertex of the second half (within SYM_SNAP of the model's
//      size), and each seam edge becomes the shortest edge path between its
//      two mirrored ends (one edge where the halves mirror vertex for vertex;
//      the nearest path where they are triangulated differently).
//   3. Pass two: the whole mesh is cut again with the mirrored seam set as
//      seams from the start, the plane open. Where a chart that crosses the
//      plane is too distorted, the cutter splits it as usual.
//
// Costs a second run of the cutter.

import "core:container/priority_queue"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:os"

SYM_SNAP :: 0.01 // a mirrored vertex snaps to a vertex of the other half within this share of the model's size

// Vertices of the second halves (side -1), for mirroring.
@(private = "file")
Sym_Map :: struct {
	cell:  f64,
	head:  map[[4]i32]i32, // grid cell (x, y, z, plane) -> first vertex
	next:  []i32,          // per vertex: next in its cell
	// Edges from each vertex of the second halves (CSR): neighbour and corner.
	ptr:   []i32,
	nbv:   []u32,
	nbc:   []i32,
}

@(private = "file")
sym_key :: proc(p: [3]f64, cell: f64, plane: i32) -> [4]i32 { return {i32(math.floor(p.x / cell)), i32(math.floor(p.y / cell)), i32(math.floor(p.z / cell)), plane} }

@(private = "file")
sym_map_build :: proc(m: Mesh, side: []i8, plane_of: []i32) -> (s: Sym_Map) {
	nf := triangle_count(m)
	nv := len(m.positions)
	nc := len(m.indices)
	s.cell = max(SYM_SNAP * mesh_size(m), 1e-12)
	s.head = make(map[[4]i32]i32, context.temp_allocator)
	s.next = make([]i32, nv, context.temp_allocator)
	placed := make([]bool, nv, context.temp_allocator)
	for f in 0 ..< nf do if side[f] == -1 do for k in 0 ..< 3 {
		v := m.indices[3 * f + k]
		if placed[v] do continue
		placed[v] = true
		g := sym_key(linalg.array_cast(m.positions[v], f64), s.cell, plane_of[f])
		s.next[v] = s.head[g] or_else -1
		s.head[g] = i32(v)
	}
	s.ptr = make([]i32, nv + 1, context.temp_allocator)
	for k in 0 ..< nc do if side[k / 3] == -1 do s.ptr[m.indices[k] + 1] += 1
	for i in 0 ..< nv do s.ptr[i + 1] += s.ptr[i]
	s.nbv = make([]u32, s.ptr[nv], context.temp_allocator)
	s.nbc = make([]i32, s.ptr[nv], context.temp_allocator)
	fill := make([]i32, nv, context.temp_allocator)
	copy(fill, s.ptr[:nv])
	for k in 0 ..< nc do if side[k / 3] == -1 {
		a := m.indices[k]
		s.nbv[fill[a]] = m.indices[k - k % 3 + (k + 1) % 3]
		s.nbc[fill[a]] = i32(k)
		fill[a] += 1
	}
	return
}

// The vertex of the second half nearest to v's mirror image.
@(private = "file")
sym_mirror_vertex :: proc(m: Mesh, s: ^Sym_Map, pl: Mirror_Plane, plane: i32, v: u32) -> (u32, bool) {
	p := linalg.array_cast(m.positions[v], f64)
	q := p - pl.n * (2 * linalg.dot(p - pl.centre, pl.n))
	k0 := sym_key(q, s.cell, plane)
	best, bd := u32(0), math.inf_f64(1)
	for x in k0.x - 1 ..= k0.x + 1 do for y in k0.y - 1 ..= k0.y + 1 do for z in k0.z - 1 ..= k0.z + 1 {
		for w := s.head[{x, y, z, plane}] or_else -1; w >= 0; w = s.next[w] {
			d := linalg.length(linalg.array_cast(m.positions[w], f64) - q)
			if d < bd || (d == bd && u32(w) < best) { best, bd = u32(w), d }
		}
	}
	return best, bd <= s.cell
}

// Whether the edge of corner k is a seam in the charts.
@(private = "file")
chart_seam :: proc(c: ^Uv_Charts, opp: []i32, k: int) -> bool {
	o := opp[k]
	if o < 0 do return false
	if c.face_chart[k / 3] != c.face_chart[int(o) / 3] do return true
	nk := k - k % 3 + (k + 1) % 3
	no := int(o) - int(o) % 3 + (int(o) + 1) % 3
	return c.uv_index[k] != c.uv_index[no] || c.uv_index[nk] != c.uv_index[o]
}

// Cuts like ozone_cut, with seams mirrored across the planes of symmetric
// pieces. planes: how many were found (0: the same as ozone_cut).
symmetric_cut :: proc(m: Mesh, quality: f32, hide: f32, up: [3]f32, marks: ^Seam_Marks, guide: []f32, follow: f32, lines: []f32, follow_lines: f32, field: ^Cross_Field, follow_field: f32, darts := false) -> (charts: Uv_Charts, planes: int) {
	nc := len(m.indices)
	side: []i8
	plane_of: []i32
	found: [dynamic]Mirror_Plane
	defer { delete(side); delete(plane_of); delete(found) }
	sym: []bool
	{
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena)
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)
		sym, planes = symmetry_borders(m, marks != nil ? marks.cut : nil, &side, &plane_of, &found)
	}
	if planes == 0 do return ozone_cut(m, quality, hide, up, marks, guide, follow, lines, follow_lines, field, follow_field, false, darts), 0
	defer delete(sym)

	// Pass one: halves apart.
	m1 := Seam_Marks{cut = sym}
	if marks != nil { m1.keep = marks.keep; m1.join = marks.join; m1.version = marks.version }
	c1 := ozone_cut(m, quality, hide, up, &m1, guide, follow, lines, follow_lines, field, follow_field, false, darts)
	defer uv_charts_destroy(&c1)

	cut := make([]bool, nc)
	defer delete(cut)
	{
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena)
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)
		if marks != nil && len(marks.cut) == nc do copy(cut, marks.cut)
		opp := corner_opposites(m)
		s := sym_map_build(m, side, plane_of)
		mirrored := make(map[u32]u32, context.temp_allocator)
		Item :: struct { d: f64, v: u32 }
		dist := make(map[u32]f64, 16, context.temp_allocator)
		via := make(map[u32]i32, 16, context.temp_allocator)
		for k in 0 ..< nc {
			f := k / 3
			if side[f] != 1 do continue
			o := opp[k]
			if o < 0 || int(o) < k || side[int(o) / 3] != 1 do continue // each edge inside the first half once
			if !chart_seam(&c1, opp, k) do continue
			cut[k] = true; cut[o] = true
			// Mirror it.
			pl := found[plane_of[f]]
			ends: [2]u32
			ok := true
			for v, i in ([2]u32{m.indices[k], m.indices[k - k % 3 + (k + 1) % 3]}) {
				w, has := mirrored[v]
				if !has {
					w, has = sym_mirror_vertex(m, &s, pl, plane_of[f], v)
					if !has { ok = false; break }
					mirrored[v] = w
				}
				ends[i] = w
			}
			if !ok || ends[0] == ends[1] do continue
			// Shortest edge path between the mirrored ends (most often one edge),
			// no longer than 4 times the edge.
			pq: priority_queue.Priority_Queue(Item)
			priority_queue.init(&pq, proc(a, b: Item) -> bool { return a.d < b.d || (a.d == b.d && a.v < b.v) }, priority_queue.default_swap_proc(Item), allocator = context.temp_allocator)
			clear(&dist); clear(&via)
			dist[ends[0]] = 0
			priority_queue.push(&pq, Item{0, ends[0]})
			limit := 4 * f64(linalg.length(m.positions[m.indices[k]] - m.positions[m.indices[k - k % 3 + (k + 1) % 3]]))
			reached := false
			for priority_queue.len(pq) > 0 {
				it := priority_queue.pop(&pq)
				if it.d > dist[it.v] do continue
				if it.v == ends[1] { reached = true; break }
				if it.d > limit do break
				for q in s.ptr[it.v] ..< s.ptr[it.v + 1] {
					w := s.nbv[q]
					nd := it.d + f64(linalg.length(m.positions[w] - m.positions[it.v]))
					if d, seen := dist[w]; !seen || nd < d { dist[w] = nd; via[w] = s.nbc[q]; priority_queue.push(&pq, Item{nd, w}) }
				}
			}
			if !reached do continue
			for v := ends[1]; v != ends[0]; {
				e := int(via[v])
				cut[e] = true
				if eo := opp[e]; eo >= 0 do cut[eo] = true
				v = m.indices[e]
			}
		}
	}
	// Pass two: the plane open, both halves with the first half's seams.
	m2 := Seam_Marks{cut = cut}
	if marks != nil { m2.keep = marks.keep; m2.join = marks.join; m2.version = marks.version }
	charts = ozone_cut(m, quality, hide, up, &m2, guide, follow, lines, follow_lines, field, follow_field, false, darts)
	if os.get_env("OZONE_SYMDEBUG", context.temp_allocator) != "" {
		plain := ozone_cut(m, quality, hide, up, marks, guide, follow, lines, follow_lines, field, follow_field, false, darts)
		fmt.eprintfln("symmetric seams: %d planes; seams mirrored: %.0f%% (plain cut: %.0f%%)", planes, 100 * seam_symmetry(m, &charts, side, plane_of, found[:]), 100 * seam_symmetry(m, &plain, side, plane_of, found[:]))
		uv_charts_destroy(&plain)
	}
	return
}

// Share of the seam length inside first halves whose mirror image (the
// mirrored ends joined by one edge of the second half) is a seam too.
seam_symmetry :: proc(m: Mesh, c: ^Uv_Charts, side: []i8, plane_of: []i32, planes: []Mirror_Plane) -> f64 {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.temp_allocator = mem.dynamic_arena_allocator(&arena)
	nc := len(m.indices)
	opp := corner_opposites(m)
	s := sym_map_build(m, side, plane_of)
	total, matched: f64
	for k in 0 ..< nc {
		f := k / 3
		if side[f] != 1 do continue
		o := opp[k]
		if o < 0 || int(o) < k || side[int(o) / 3] != 1 || !chart_seam(c, opp, k) do continue
		a, okA := sym_mirror_vertex(m, &s, planes[plane_of[f]], plane_of[f], m.indices[k])
		b, okB := sym_mirror_vertex(m, &s, planes[plane_of[f]], plane_of[f], m.indices[k - k % 3 + (k + 1) % 3])
		if !okA || !okB do continue
		e := -1
		for q in s.ptr[a] ..< s.ptr[a + 1] do if s.nbv[q] == b { e = int(s.nbc[q]); break }
		if e < 0 do for q in s.ptr[b] ..< s.ptr[b + 1] do if s.nbv[q] == a { e = int(s.nbc[q]); break }
		if e < 0 do continue // halves triangulated differently here
		l := f64(linalg.length(m.positions[m.indices[k]] - m.positions[m.indices[k - k % 3 + (k + 1) % 3]]))
		total += l
		if chart_seam(c, opp, e) do matched += l
	}
	return total > 0 ? matched / total : 1
}

// Per corner: the corner of the opposite half-edge (-1 on borders and
// non-manifold edges).
corner_opposites :: proc(m: Mesh, allocator := context.temp_allocator) -> []i32 {
	nc := len(m.indices)
	opp := make([]i32, nc, allocator)
	dir := make(map[[2]u32]i32, nc, context.temp_allocator)
	bad := make(map[[2]u32]bool, context.temp_allocator)
	for c in 0 ..< nc {
		k := [2]u32{m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]}
		if k in dir do bad[k] = true
		dir[k] = i32(c)
	}
	for c in 0 ..< nc {
		opp[c] = -1
		a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		if bad[{a, b}] or_else false do continue
		if o, found := dir[{b, a}]; found && !(bad[{b, a}] or_else false) do opp[c] = o
	}
	return opp
}

// The length of the mesh's bounding box diagonal.
mesh_size :: proc(m: Mesh) -> f64 {
	lo, hi := mesh_bounds(m)
	return f64(linalg.length(hi - lo))
}
