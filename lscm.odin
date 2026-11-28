package ozone

// Least Squares Conformal Maps (Lévy, Petitjean, Ray, Maillot, SIGGRAPH 2002)
// on ozone's own sparse solver: the first flattening that doesn't need xatlas.
//
// Written as the conformal energy E_C = E_D - A (Hutchinson 1991; Mullen et
// al., "Spectral Conformal Parameterization", 2008), which equals LSCM's
// energy:
//   E_D = 1/2 sum over edges of w_ij |z_i - z_j|^2, cotangent weights
//         w_ij = (cot a + cot b) / 2 (Dirichlet energy),
//   A   = 1/2 sum over boundary edges (i -> j) of (x_i y_j - x_j y_i),
//         the signed area enclosed by the boundary.
// E_C >= 0, and E_C = 0 exactly for conformal (angle-preserving) maps.
// Similarities (move, rotate, scale) cost nothing, so two vertices are
// pinned. The rest solve one sparse SPD system, factored by cholesky.odin.

import "core:math"
import "core:math/linalg"

// Flattens one chart, given as triangle indices into the mesh. Returns the
// chart's vertices (mesh indices) and their UVs, scaled so the chart keeps
// its 3D area. ok is false for charts without a boundary (closed surfaces
// must be cut first) or when the solve fails.
lscm_flatten :: proc(m: Mesh, faces: []i32, allocator := context.allocator) -> (verts: []u32, uvs: [][2]f32, ok: bool) {
	// Local numbering of the chart's vertices.
	local := make(map[u32]i32, len(faces) * 2, context.temp_allocator)
	vlist := make([dynamic]u32, allocator)
	for f in faces do for k in 0 ..< 3 {
		v := m.indices[3 * int(f) + k]
		if _, found := local[v]; !found {
			local[v] = i32(len(vlist))
			append(&vlist, v)
		}
	}
	n := len(vlist)
	verts = vlist[:]
	uvs = make([][2]f32, n, allocator)
	if n < 3 do return

	// Boundary half-edges: those whose reverse is not in the chart.
	half := make(map[[2]i32]bool, len(faces) * 3, context.temp_allocator)
	for f in faces do for k in 0 ..< 3 {
		a := local[m.indices[3 * int(f) + k]]
		b := local[m.indices[3 * int(f) + (k + 1) % 3]]
		half[{a, b}] = true
	}
	boundary := make([dynamic][2]i32, context.temp_allocator)
	// In face order, not map order: the pins (and so the result) must not
	// change from run to run.
	for f in faces do for k in 0 ..< 3 {
		a := local[m.indices[3 * int(f) + k]]
		b := local[m.indices[3 * int(f) + (k + 1) % 3]]
		if !({b, a} in half) do append(&boundary, [2]i32{a, b})
	}
	if len(boundary) == 0 do return // closed: needs a cut

	// Pins: two boundary vertices far apart (a farthest-point pair).
	pos :: proc(m: Mesh, vlist: []u32, i: i32) -> [3]f64 {
		p := m.positions[vlist[i]]
		return {f64(p.x), f64(p.y), f64(p.z)}
	}
	pin0 := boundary[0][0]
	pin1 := pin0
	for _ in 0 ..< 2 {
		best := -1.0
		for e in boundary {
			if d := linalg.length(pos(m, verts, e[0]) - pos(m, verts, pin0)); d > best { best, pin1 = d, e[0] }
		}
		pin0, pin1 = pin1, pin0
	}
	if pin0 == pin1 do return
	pin_dist := linalg.length(pos(m, verts, pin0) - pos(m, verts, pin1))
	// Unknowns: x_i = 2i, y_i = 2i + 1, minus the four pinned ones.
	pinned_value := [4]f64{0, 0, pin_dist, 0}
	free_index := make([]i32, 2 * n, context.temp_allocator)
	nf: i32 = 0
	for d in 0 ..< 2 * n {
		v := i32(d / 2)
		if v == pin0 || v == pin1 { free_index[d] = -1; continue }
		free_index[d] = nf
		nf += 1
	}
	pin_val :: proc(d: int, pin0, pin1: i32, values: [4]f64) -> f64 {
		v := i32(d / 2)
		base := v == pin0 ? 0 : 2
		return values[base + d % 2]
	}

	trip := make([dynamic]Triplet, 0, len(faces) * 12 + len(boundary) * 2, context.temp_allocator)
	rhs := make([]f64, nf, context.temp_allocator)
	// Adds q to the symmetric entry (i, j) of the energy's matrix, moving
	// pinned unknowns to the right-hand side.
	add :: proc(trip: ^[dynamic]Triplet, rhs: []f64, free_index: []i32, i, j: int, q: f64, pin0, pin1: i32, values: [4]f64) {
		fi, fj := free_index[i], free_index[j]
		switch {
		case fi >= 0 && fj >= 0: append(trip, Triplet{fi, fj, q})
		case fi >= 0 && fj < 0:  rhs[fi] -= q * pin_val(j, pin0, pin1, values)
		case fi < 0 && fj >= 0:  rhs[fj] -= q * pin_val(i, pin0, pin1, values)
		}
	}
	// Dirichlet part: per triangle, edge (a, b) opposite corner c gets cot(c)/4
	// (half of w_ab's share, times the 1/2 in front of E_D).
	for f in faces {
		ids: [3]i32
		for k in 0 ..< 3 do ids[k] = local[m.indices[3 * int(f) + k]]
		for k in 0 ..< 3 {
			a, b, cc := ids[k], ids[(k + 1) % 3], ids[(k + 2) % 3]
			u := pos(m, verts, a) - pos(m, verts, cc)
			w := pos(m, verts, b) - pos(m, verts, cc)
			cr := linalg.length(linalg.cross(u, w))
			if cr < 1e-30 do continue // degenerate triangle: no stiffness
			q := 0.25 * linalg.dot(u, w) / cr
			for c in 0 ..< 2 {
				ia, ib := 2 * int(a) + c, 2 * int(b) + c
				add(&trip, rhs, free_index, ia, ia, q, pin0, pin1, pinned_value)
				add(&trip, rhs, free_index, ib, ib, q, pin0, pin1, pinned_value)
				add(&trip, rhs, free_index, ia, ib, -q, pin0, pin1, pinned_value)
			}
		}
	}
	// Minus the area: 1/2 (x_a y_b - x_b y_a) per boundary edge a -> b, i.e.
	// symmetric entries -1/4 at (x_a, y_b) and +1/4 at (x_b, y_a).
	for e in boundary {
		a, b := int(e[0]), int(e[1])
		add(&trip, rhs, free_index, 2 * a, 2 * b + 1, -0.25, pin0, pin1, pinned_value)
		add(&trip, rhs, free_index, 2 * b, 2 * a + 1, 0.25, pin0, pin1, pinned_value)
	}
	// Setting the gradient to zero: Q_ff z_f = -Q_fp z_p (the right-hand side
	// collected by `add`). Q_ff is positive definite once the pins remove the
	// similarities.
	sa := sparse_assemble(int(nf), trip[:])
	defer sparse_assembly_destroy(&sa)
	ch := cholesky_analyze(sa.matrix_)
	defer cholesky_destroy(&ch)
	z := make([]f64, nf, context.temp_allocator)
	if !cholesky_factor(&ch, sa.matrix_) {
		// Not positive definite (e.g. a sliver chart): try iterating.
		its, res := pcg_solve(sa.matrix_, rhs, z, 1e-10, 20_000)
		if res > 1e-6 do return
		_ = its
	} else {
		cholesky_solve(&ch, rhs, z)
	}
	for v in 0 ..< n {
		for c in 0 ..< 2 {
			d := 2 * v + c
			val := free_index[d] >= 0 ? z[free_index[d]] : pin_val(d, pin0, pin1, pinned_value)
			if math.is_nan(val) || math.is_inf(val) do return
			uvs[v][c] = f32(val)
		}
	}
	// Keep the 3D area (LSCM's scale is set by the pins).
	area3, area2: f64
	for f in faces {
		ids: [3]i32
		for k in 0 ..< 3 do ids[k] = local[m.indices[3 * int(f) + k]]
		area3 += linalg.length(linalg.cross(pos(m, verts, ids[1]) - pos(m, verts, ids[0]), pos(m, verts, ids[2]) - pos(m, verts, ids[0]))) / 2
		p0, p1, p2 := uvs[ids[0]], uvs[ids[1]], uvs[ids[2]]
		area2 += abs(f64(linalg.cross(p1 - p0, p2 - p0))) / 2
	}
	if area2 > 0 {
		s := f32(math.sqrt(area3 / area2))
		for &uv in uvs do uv *= s
	}
	return verts, uvs, true
}

// Re-flattens every chart of an unwrap with LSCM and packs the result with
// xatlas's packer (packing is the next part to replace). Charts that cannot be
// flattened keep the previous unwrap's shape.
reflatten_with_lscm :: proc(m: Mesh, r: ^Unwrap_Result, params: Unwrap_Params) -> (failed: int, err: string) {
	slim_iterations, slim_tutte := 0, 0
	defer { r.slim_iterations = slim_iterations; r.slim_tutte = slim_tutte }
	// Faces per chart.
	chart_faces := make([][dynamic]i32, r.chart_count, context.temp_allocator)
	for c, t in r.face_chart do append(&chart_faces[c], i32(t))

	// New atlas vertices: one per (chart, mesh vertex); UVs in model units.
	uvs := make([dynamic][2]f32)
	xref := make([dynamic]u32)
	uv_index := make([]u32, len(m.indices))
	for faces in chart_faces {
		if len(faces) == 0 do continue
		verts, cuv, ok := lscm_flatten(m, faces[:], context.temp_allocator)
		if params.flatten == .Slim {
			// SLIM starts from LSCM when that has no flipped triangles, else from Tutte.
			init := ok ? cuv : nil
			suv, stats, sok := slim_flatten(m, verts, faces[:], init)
			if sok {
				cuv, ok = suv, true
				slim_iterations += stats.iterations
				if stats.init == .Tutte do slim_tutte += 1
			}
		}
		base := u32(len(uvs))
		if ok {
			id := make(map[u32]u32, len(verts), context.temp_allocator)
			for v, i in verts { id[v] = base + u32(i); append(&uvs, cuv[i]); append(&xref, v) }
			for t in faces do for k in 0 ..< 3 do uv_index[3 * int(t) + k] = id[m.indices[3 * int(t) + k]]
		} else {
			failed += 1
			// Keep xatlas's shape, scaled to model units like the others.
			area3, area2: f32
			for t in faces {
				p0, p1, p2 := m.positions[m.indices[3 * int(t)]], m.positions[m.indices[3 * int(t) + 1]], m.positions[m.indices[3 * int(t) + 2]]
				area3 += linalg.length(linalg.cross(p1 - p0, p2 - p0)) / 2
				q0, q1, q2 := r.uvs[r.uv_index[3 * int(t)]], r.uvs[r.uv_index[3 * int(t) + 1]], r.uvs[r.uv_index[3 * int(t) + 2]]
				area2 += abs(linalg.cross(q1 - q0, q2 - q0)) / 2
			}
			s := area2 > 0 ? math.sqrt(area3 / area2) : 1
			id := make(map[u32]u32, context.temp_allocator)
			for t in faces do for k in 0 ..< 3 {
				old := r.uv_index[3 * int(t) + k]
				if _, found := id[old]; !found {
					id[old] = u32(len(uvs))
					append(&uvs, r.uvs[old] * s)
					append(&xref, r.xref[old])
				}
				uv_index[3 * int(t) + k] = id[old]
			}
		}
	}

	// Charts side by side: xatlas joins UV vertices at identical coordinates, and
	// every LSCM chart has a pin at the origin.
	{
		lo := make([][2]f32, len(chart_faces), context.temp_allocator)
		hi := make([][2]f32, len(chart_faces), context.temp_allocator)
		for c in 0 ..< len(chart_faces) { lo[c] = max(f32); hi[c] = -max(f32) }
		chart_of_vertex := make([]i32, len(uvs), context.temp_allocator)
		for faces, c in chart_faces do for t in faces do for k in 0 ..< 3 {
			v := uv_index[3 * int(t) + k]
			chart_of_vertex[v] = i32(c)
			lo[c] = linalg.min(lo[c], uvs[v])
			hi[c] = linalg.max(hi[c], uvs[v])
		}
		shift := make([][2]f32, len(chart_faces), context.temp_allocator)
		cursor: f32 = 0
		for c in 0 ..< len(chart_faces) {
			if len(chart_faces[c]) == 0 do continue
			shift[c] = {cursor - lo[c].x, -lo[c].y}
			cursor += (hi[c].x - lo[c].x) * 1.1 + 1e-3
		}
		for &uv, v in uvs do uv += shift[chart_of_vertex[v]]
	}

	// Pack with xatlas (UV-mesh mode: the charts are taken as given).
	atlas := xatlasCreate()
	defer xatlasDestroy(atlas)
	decl: xatlasUvMeshDecl
	xatlasUvMeshDeclInit(&decl)
	decl.vertexUvData = raw_data(uvs)
	decl.vertexStride = size_of([2]f32)
	decl.vertexCount = u32(len(uvs))
	decl.indexData = raw_data(uv_index)
	decl.indexCount = u32(len(uv_index))
	decl.indexFormat = .UINT32
	if e := xatlasAddUvMesh(atlas, &decl); e != .SUCCESS {
		delete(uvs); delete(xref); delete(uv_index)
		return failed, "xatlas could not pack the LSCM charts"
	}
	// For a UV mesh this only groups the triangles into charts by UV connectivity.
	uv_charts: xatlasChartOptions
	xatlasChartOptionsInit(&uv_charts)
	xatlasComputeCharts(atlas, &uv_charts)
	pack: xatlasPackOptions
	xatlasPackOptionsInit(&pack)
	pack.resolution = u32(params.resolution)
	pack.padding = u32(params.padding)
	pack.bilinear = true
	pack.rotateCharts = params.rotate
	pack.rotateChartsToAxis = params.rotate
	xatlasPackCharts(atlas, &pack)
	if atlas.meshCount != 1 || atlas.width == 0 {
		delete(uvs); delete(xref); delete(uv_index)
		return failed, "packing the LSCM charts failed"
	}
	out := atlas.meshes[0]
	w, h := f32(atlas.width), f32(atlas.height)
	unwrap_result_destroy_uvs(r)
	r.uvs = make([][2]f32, out.vertexCount)
	r.xref = make([]u32, out.vertexCount)
	for i in 0 ..< int(out.vertexCount) {
		v := out.vertexArray[i]
		r.uvs[i] = {v.uv.x / w, 1 - v.uv.y / h}
		r.xref[i] = xref[v.xref]
	}
	r.uv_index = make([]u32, len(m.indices))
	for i in 0 ..< len(m.indices) do r.uv_index[i] = out.indexArray[i]
	r.face_chart = make([]i32, triangle_count(m))
	for t in 0 ..< len(r.face_chart) do r.face_chart[t] = out.vertexArray[out.indexArray[3 * t]].chartIndex
	r.chart_count = int(atlas.chartCount)
	if atlas.atlasCount > 0 do r.utilization = atlas.utilization[0]
	delete(uvs); delete(xref); delete(uv_index)
	measure(m, r)
	return failed, ""
}

// Frees the per-vertex parts of a result before they are rebuilt.
unwrap_result_destroy_uvs :: proc(r: ^Unwrap_Result) {
	delete(r.uvs); delete(r.uv_index); delete(r.xref)
	delete(r.face_chart); delete(r.face_heat); delete(r.seams)
	r.uvs, r.uv_index, r.xref, r.face_chart, r.face_heat, r.seams = nil, nil, nil, nil, nil, nil
	r.stretch_l2, r.stretch_max, r.distorted, r.seam_length = 0, 0, 0, 0
}
