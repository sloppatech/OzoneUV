package ozone

// Quads and other polygons from the file. The loaders split every polygon
// into triangles (OBJ and Collada as a fan, FBX through ufbx) and record in
// Mesh.face_poly which polygon each triangle came from. OzoneUV then keeps
// polygons whole:
//   - the cutter never cuts along a polygon's inner diagonals (cost x1000,
//     never sharp, never a forced seam, and a split keeps a polygon's
//     triangles on one side), and neither does Box Cutter;
//   - the wireframe shows polygon edges only;
//   - OBJ and FBX export write the polygons again (glTF only has triangles).
// A polygon whose triangles still ended up with different UVs at a shared
// corner (should not happen) is written as triangles.

import "core:math/linalg"

// True when the mesh has polygons with more than three corners.
mesh_has_polygons :: proc(m: Mesh) -> bool {
	return len(m.face_poly) == triangle_count(m) && len(m.face_poly) > 0
}

// Called after loading: keeps face_poly only if some polygon has more than
// one triangle (a mesh of triangles needs none).
polygons_finish :: proc(m: ^Mesh) {
	nf := triangle_count(m^)
	keep := len(m.face_poly) == nf
	if keep {
		keep = false
		for f in 1 ..< nf do if m.face_poly[f] == m.face_poly[f - 1] { keep = true; break }
	}
	if !keep { delete(m.face_poly); m.face_poly = nil }
}

// Per corner: the edge from this corner is a polygon's inner diagonal (both
// its triangles belong to the same polygon). nil without polygons.
polygon_inner_edges :: proc(m: Mesh, allocator := context.allocator) -> []bool {
	if !mesh_has_polygons(m) do return nil
	nc := len(m.indices)
	inner := make([]bool, nc, allocator)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		if m.face_poly[c / 3] == m.face_poly[o / 3] { inner[c] = true; inner[o] = true }
	}
	return inner
}

// Per face: the first face of its polygon (itself for a triangle). nil
// without polygons. Polygons' triangles are consecutive.
polygon_first_face :: proc(m: Mesh, allocator := context.allocator) -> []i32 {
	if !mesh_has_polygons(m) do return nil
	nf := triangle_count(m)
	first := make([]i32, nf, allocator)
	for f in 0 ..< nf do first[f] = f > 0 && m.face_poly[f] == m.face_poly[f - 1] ? first[f - 1] : i32(f)
	return first
}

// The polygons as runs of consecutive triangles: [start, end) face ranges.
polygon_ranges :: proc(m: Mesh, allocator := context.temp_allocator) -> [][2]int {
	nf := triangle_count(m)
	out := make([dynamic][2]int, allocator)
	if !mesh_has_polygons(m) {
		for f in 0 ..< nf do append(&out, [2]int{f, f + 1})
		return out[:]
	}
	start := 0
	for f in 1 ..= nf do if f == nf || m.face_poly[f] != m.face_poly[start] {
		append(&out, [2]int{start, f})
		start = f
	}
	return out[:]
}

// The outline of the polygon made of faces [r.x, r.y), as corners in order
// (one corner per polygon vertex, each from one of its triangles). ok is
// false when the triangles don't form one simple outline, or when `uv_index`
// differs between two corners at the same vertex (a seam inside the
// polygon): then the caller writes the triangles.
polygon_outline :: proc(m: Mesh, r: [2]int, uv_index: []u32) -> (corners: []int, ok: bool) {
	n := r.y - r.x
	if n == 1 {
		out := make([]int, 3, context.temp_allocator)
		for k in 0 ..< 3 do out[k] = 3 * r.x + k
		return out, true
	}
	// Half-edges a -> b of the triangles; boundary ones have no reverse b -> a.
	He :: struct { a, b: u32, c: int }
	hes := make([dynamic]He, 0, 3 * n, context.temp_allocator)
	for f in r.x ..< r.y do for k in 0 ..< 3 {
		c := 3 * f + k
		append(&hes, He{m.indices[c], m.indices[3 * f + (k + 1) % 3], c})
	}
	uv_at := make(map[u32]u32, 2 * n, context.temp_allocator)
	for h in hes {
		if u, found := uv_at[h.a]; found && u != uv_index[h.c] do return nil, false
		uv_at[h.a] = uv_index[h.c]
	}
	next_of := make(map[u32]int, 2 * n, context.temp_allocator) // boundary: start vertex -> half-edge
	for h, i in hes {
		inner := false
		for g in hes do if g.a == h.b && g.b == h.a { inner = true; break }
		if inner do continue
		if h.a in next_of do return nil, false // a vertex twice on the outline
		next_of[h.a] = i
	}
	count := len(next_of)
	if count != n + 2 do return nil, false // a simple polygon of n triangles has n + 2 corners
	out := make([]int, count, context.temp_allocator)
	// Start at the boundary half-edge with the lowest corner (the same on every run).
	first_i := -1
	for _, i in next_of do if first_i < 0 || hes[i].c < hes[first_i].c do first_i = i
	start := hes[first_i]
	h := start
	for k in 0 ..< count {
		out[k] = h.c
		i, found := next_of[h.b]
		if !found do return nil, false
		h = hes[i]
		if k < count - 1 && h.a == start.a do return nil, false // closed too early: more than one loop
	}
	if h.a != start.a do return nil, false
	return out, true
}

// Keeps each polygon's triangles on one side of a split: the side with the
// larger share of its area wins. `faces` (global ids) and `side` are
// parallel; `local_of` maps a global face to its index in `faces`.
unify_polygon_sides :: proc(m: Mesh, faces: []i32, side: []u8) {
	if !mesh_has_polygons(m) do return
	area := make(map[i32][2]f64, len(faces), context.temp_allocator)
	for f, i in faces {
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		a := f64(linalg.length(linalg.cross(p1 - p0, p2 - p0)))
		acc := area[m.face_poly[f]]
		acc[side[i]] += a
		area[m.face_poly[f]] = acc
	}
	for f, i in faces {
		acc := area[m.face_poly[f]]
		side[i] = acc[1] > acc[0] ? 1 : 0
	}
}
