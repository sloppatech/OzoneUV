package ozone

// Stacking: identical pieces share their UV space. A model's buttons, rivets,
// belt loops or mirrored halves of a symmetric part are textured once; their
// charts lie on top of each other in the UV map, which saves texture space
// (the standard "stack identical islands" of DCC packers).
//
//   - Units: pieces cut apart anyway: separate shells of the mesh, split
//     further at part borders when Parts are on.
//   - Candidates: same number of faces and vertices, same area and principal
//     moments (a signature, as in symmetry detection: N. Mitra, L. Guibas,
//     M. Pauly, "Partial and Approximate Symmetry Detection for 3D Geometry",
//     SIGGRAPH 2006: match signatures, align, verify).
//   - Alignment: the best rigid motion between corresponding vertices, by the
//     closed-form quaternion method (B. Horn, "Closed-Form Solution of
//     Absolute Orientation Using Unit Quaternions", JOSA A 4(4), 1987), also
//     for the mirrored copy. Verified: every vertex within 0.1% of the
//     unit's size. Corresponding vertices: in the same order (copies made by
//     copy and paste, array or mirror modifiers, or instancing), with the
//     corner order reversed for mirror copies.
//   - The copy gets the original's charts and UVs exactly; the packer places
//     only the original, and copies sit at the same place moved by one whole
//     UV unit (U + 1): with repeating texture lookup they read the same
//     texels, while bakers and painters, which only look inside 0..1, see one
//     copy (rule 12 in docs/uv-rules.md).
//   - Pieces that touch each other are never stacked (rule 13: the two
//     halves of a face across its centre line would show a seam).

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:slice"

// A copy and how its faces map onto the original's.
@(private = "file")
Stack_Match :: struct {
	master:   i32,  // unit of the original
	mirrored: bool,
	faces:    []i32, // per face of the copy (in order): the original's face
	corner:   [][3]u8, // per face of the copy: for each of its corners, the original's corner it matches
}

// Units: faces connected across edges that are not borders.
find_units :: proc(m: Mesh, borders: []bool) -> (unit: []i32, count: int) {
	nf := triangle_count(m)
	nc := len(m.indices)
	parent := make([]i32, nf, context.temp_allocator)
	for &p, i in parent do p = i32(i)
	find :: proc(parent: []i32, x: i32) -> i32 {
		x := x
		for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
		return x
	}
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		if borders != nil && (borders[c] || borders[o]) do continue
		a, b := find(parent, i32(c / 3)), find(parent, i32(o / 3))
		if a != b do parent[max(a, b)] = min(a, b)
	}
	unit = make([]i32, nf, context.temp_allocator)
	ids := make(map[i32]i32, 64, context.temp_allocator)
	for f in 0 ..< nf {
		r := find(parent, i32(f))
		id, found := ids[r]
		if !found { id = i32(len(ids)); ids[r] = id }
		unit[f] = id
	}
	return unit, len(ids)
}

// Best rotation R (proper) taking the centred points a onto the centred
// points b, by Horn's quaternion method; returns the largest distance left.
@(private = "file")
horn_fit :: proc(a, b: [][3]f64) -> (R: matrix[3, 3]f64, err: f64) {
	S: matrix[3, 3]f64
	for i in 0 ..< len(a) do for r in 0 ..< 3 do for c in 0 ..< 3 do S[r, c] += a[i][r] * b[i][c]
	Sxx, Sxy, Sxz := S[0, 0], S[0, 1], S[0, 2]
	Syx, Syy, Syz := S[1, 0], S[1, 1], S[1, 2]
	Szx, Szy, Szz := S[2, 0], S[2, 1], S[2, 2]
	N := matrix[4, 4]f64{
		Sxx + Syy + Szz, Syz - Szy, Szx - Sxz, Sxy - Syx,
		Syz - Szy, Sxx - Syy - Szz, Sxy + Syx, Szx + Sxz,
		Szx - Sxz, Sxy + Syx, -Sxx + Syy - Szz, Syz + Szy,
		Sxy - Syx, Szx + Sxz, Syz + Szy, -Sxx - Syy + Szz,
	}
	q := largest_eigenvector4(N)
	w, x, y, z := q[0], q[1], q[2], q[3]
	R = matrix[3, 3]f64{
		1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y),
		2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x),
		2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y),
	}
	for i in 0 ..< len(a) do err = max(err, linalg.length(R * a[i] - b[i]))
	return
}

// Eigenvector of the largest eigenvalue of a symmetric 4x4 matrix (Jacobi).
@(private = "file")
largest_eigenvector4 :: proc(A: matrix[4, 4]f64) -> [4]f64 {
	a := A
	V := linalg.MATRIX4F64_IDENTITY
	for _ in 0 ..< 60 {
		// Largest off-diagonal element.
		p, q, big := 0, 1, 0.0
		for i in 0 ..< 4 do for j in i + 1 ..< 4 do if abs(a[i, j]) > big { big, p, q = abs(a[i, j]), i, j }
		if big < 1e-15 do break
		theta := (a[q, q] - a[p, p]) / (2 * a[p, q])
		t := math.sign(theta) / (abs(theta) + math.sqrt(theta * theta + 1))
		if theta == 0 do t = 1
		c := 1 / math.sqrt(t * t + 1)
		s := t * c
		J := linalg.MATRIX4F64_IDENTITY
		J[p, p], J[q, q], J[p, q], J[q, p] = c, c, s, -s
		a = linalg.transpose(J) * a * J
		V = V * J
	}
	best := 0
	for i in 1 ..< 4 do if a[i, i] > a[best, best] do best = i
	return {V[0, best], V[1, best], V[2, best], V[3, best]}
}

// Finds the copies among the units. Returns per unit its match (master < 0:
// not a copy).
@(private = "file")
find_copies :: proc(m: Mesh, unit: []i32, count: int, allow_touching := false, role: []i8 = nil) -> []Stack_Match {
	nf := triangle_count(m)
	matches := make([]Stack_Match, count, context.temp_allocator)
	for &s in matches do s.master = -1
	// Faces per unit, in face order.
	faces := make([][dynamic]i32, count, context.temp_allocator)
	for &f in faces do f = make([dynamic]i32, context.temp_allocator)
	for f in 0 ..< nf do append(&faces[unit[f]], i32(f))
	// Signature: faces, distinct vertices, area, sorted principal moments.
	Sig :: struct { faces, verts: int, area: f64, moments: [3]f64, centre: [3]f64, size: f64, unit: i32 }
	sigs := make([]Sig, count, context.temp_allocator)
	for u in 0 ..< count {
		s := &sigs[u]
		s.unit = i32(u)
		s.faces = len(faces[u])
		seen := make(map[u32]bool, 64, context.temp_allocator)
		order := make([dynamic]u32, 0, 64, context.temp_allocator) // the vertices in face order: sums below run in it (a map iterates in an address-dependent order)
		lo, hi := [3]f64{max(f64), max(f64), max(f64)}, [3]f64{-max(f64), -max(f64), -max(f64)}
		for f in faces[u] do for k in 0 ..< 3 {
			v := m.indices[3 * int(f) + k]
			if v in seen do continue
			seen[v] = true
			append(&order, v)
			p := linalg.array_cast(m.positions[v], f64)
			s.centre += p
			lo = linalg.min(lo, p); hi = linalg.max(hi, p)
		}
		s.verts = len(seen)
		s.centre /= f64(max(s.verts, 1))
		s.size = linalg.length(hi - lo)
		C: matrix[3, 3]f64
		for v in order {
			d := linalg.array_cast(m.positions[v], f64) - s.centre
			for r in 0 ..< 3 do for c in 0 ..< 3 do C[r, c] += d[r] * d[c]
		}
		// Eigenvalues of the covariance, as invariants (trace, sum of 2x2
		// minors, determinant: they don't depend on orientation).
		s.moments = {C[0, 0] + C[1, 1] + C[2, 2], C[0, 0] * C[1, 1] - C[0, 1] * C[1, 0] + C[0, 0] * C[2, 2] - C[0, 2] * C[2, 0] + C[1, 1] * C[2, 2] - C[1, 2] * C[2, 1], linalg.determinant(C)}
		for f in faces[u] {
			p0, p1, p2 := m.positions[m.indices[3 * int(f)]], m.positions[m.indices[3 * int(f) + 1]], m.positions[m.indices[3 * int(f) + 2]]
			s.area += f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
		}
	}
	close :: #force_inline proc(a, b, tol: f64) -> bool { return abs(a - b) <= tol * max(abs(a), abs(b), 1e-30) }
	if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) == "units" do for s in sigs do fmt.printfln("  unit %d: %d faces, %d vertices, area %.5g, moments %.4g %.4g, size %.4g", s.unit, s.faces, s.verts, s.area, s.moments[0], s.moments[1], s.size)
	// Shared vertices between units (touching pieces are never stacked).
	unit_of_vertex := make([]i32, len(m.positions), context.temp_allocator)
	touching := make(map[[2]i32]bool, 64, context.temp_allocator)
	for &x in unit_of_vertex do x = -1
	for f in 0 ..< nf do for k in 0 ..< 3 {
		v := m.indices[3 * f + k]
		if unit_of_vertex[v] < 0 do unit_of_vertex[v] = unit[f]
		else if unit_of_vertex[v] != unit[f] { a, b := unit_of_vertex[v], unit[f]; touching[{min(a, b), max(a, b)}] = true }
	}

	order := make([]i32, count, context.temp_allocator)
	for &o, i in order do o = i32(i)
	slice.sort_by(order, proc(a, b: i32) -> bool { return a < b })
	is_original := make([]bool, count, context.temp_allocator)
	for u in 0 ..< count {
		if matches[u].master >= 0 || sigs[u].faces < 1 do continue
		// Roles (nil: everyone may be either): 1 original only, -1 copy only, 2 either, 0 neither.
		if role != nil && role[u] != 1 && role[u] != 2 do continue
		su := sigs[u]
		for w in 0 ..< count {
			if w == u do continue
			if role == nil && w < u do continue
			if role != nil && role[w] != -1 && role[w] != 2 do continue
			if role != nil && role[w] == 2 && role[u] == 2 && w < u do continue // each pair once
			if matches[w].master >= 0 || is_original[w] do continue
			sw := sigs[w]
			if sw.faces != su.faces || sw.verts != su.verts do continue
			if !close(sw.area, su.area, 0.005) do continue
			if !close(sw.moments[0], su.moments[0], 0.01) || !close(sw.moments[1], su.moments[1], 0.02) do continue
			if !allow_touching && ([2]i32{i32(min(u, w)), i32(max(u, w))} in touching) do continue // rule 13 (Mirror halves: the user's choice)
			// Corresponding corners in order (and reversed for mirror copies).
			for reversed in ([2]bool{false, true}) {
				a := make([][3]f64, 3 * su.faces, context.temp_allocator) // the copy, centred
				b := make([][3]f64, 3 * su.faces, context.temp_allocator) // the original, centred
				for i in 0 ..< su.faces {
					fu, fw := faces[u][i], faces[w][i]
					for k in 0 ..< 3 {
						kk := reversed ? (3 - k) % 3 : k
						b[3 * i + k] = linalg.array_cast(m.positions[m.indices[3 * int(fu) + k]], f64) - su.centre
						a[3 * i + k] = linalg.array_cast(m.positions[m.indices[3 * int(fw) + kk]], f64) - sw.centre
					}
				}
				tol := 1e-3 * max(su.size, 1e-12)
				_, err := horn_fit(a, b)
				mirrored := false
				if err > tol {
					// Mirrored: reflect the copy first (x -> -x), then rotate.
					for &p in a do p.x = -p.x
					_, err = horn_fit(a, b)
					mirrored = true
				}
				if err <= tol {
					mf := make([]i32, su.faces, context.temp_allocator)
					for i in 0 ..< su.faces do mf[i] = faces[u][i]
					cm := make([][3]u8, su.faces, context.temp_allocator)
					for i in 0 ..< su.faces do for k in 0 ..< 3 do cm[i][reversed ? (3 - k) % 3 : k] = u8(k)
					matches[w] = {master = i32(u), mirrored = mirrored, faces = mf, corner = cm}
					is_original[u] = true
					break
				}
			}
			// Vertices in another order (a mirrored half, a remodelled copy): by
			// principal axes and nearest vertices, within 1% of the size.
			if matches[w].master < 0 {
				ok, mir, mf, cm := pca_match(m, faces[u][:], faces[w][:], su.centre, sw.centre, 0.01 * max(su.size, 1e-12))
				if ok { matches[w] = {master = i32(u), mirrored = mir, faces = mf, corner = cm}; is_original[u] = true }
			}
		}
	}
	if os.get_env("OZONE_TRACE", context.temp_allocator) != "" || os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" {
		copies, mirrored := 0, 0
		for s in matches do if s.master >= 0 { copies += 1; if s.mirrored do mirrored += 1 }
		fmt.printfln("stacking: %d units, %d copies (%d mirrored)", count, copies, mirrored)
	}
	return matches
}

// Replaces the charts of every copy by copies of its original's charts (same
// UVs, so they stack). Returns the number of stacked copies.
stack_charts :: proc(m: Mesh, c: ^Uv_Charts, borders: []bool, mirror := false) -> int {
	nf := triangle_count(m)
	if nf == 0 || c.chart_count == 0 do return 0
	unit, count := find_units(m, borders)
	if count < 2 do return 0
	matches := find_copies(m, unit, count, mirror)
	return apply_stacking(m, c, unit, count, matches)
}

// Hidden charts (every face hidden, see hidden.odin) are stacked onto a
// visible chart of the same outline, mirrored or not: the bottom of a letter
// onto its top. Returns the number stacked.
stack_hidden_charts :: proc(m: Mesh, c: ^Uv_Charts, hidden: []bool) -> int {
	nf := triangle_count(m)
	if nf == 0 || c.chart_count < 2 do return 0
	unit := make([]i32, nf, context.temp_allocator)
	copy(unit, c.face_chart)
	role := make([]i8, c.chart_count, context.temp_allocator)
	for &r in role do r = -1 // hidden until a visible face is seen
	for f in 0 ..< nf do if ch := c.face_chart[f]; ch >= 0 && !hidden[f] do role[ch] = 1
	// Charts that are already stacked copies take no part.
	if c.stack_of != nil do for s, ch in c.stack_of do if s >= 0 do role[ch] = 0
	matches := find_copies(m, unit, c.chart_count, true, role)
	return apply_stacking(m, c, unit, c.chart_count, matches)
}

// Gives every unit that is a copy its original's charts (same UVs).
@(private = "file")
apply_stacking :: proc(m: Mesh, c: ^Uv_Charts, unit: []i32, count: int, matches: []Stack_Match) -> int {
	nf := triangle_count(m)
	n_copies := 0
	for s in matches do if s.master >= 0 do n_copies += 1
	if n_copies == 0 do return 0

	// Old chart -> kept? (charts of copies are dropped; charts never cross units)
	is_copy_face := make([]bool, nf, context.temp_allocator)
	for f in 0 ..< nf do is_copy_face[f] = matches[unit[f]].master >= 0
	new_id := make([]i32, c.chart_count, context.temp_allocator)
	for &x in new_id do x = -1
	kept := 0
	for f in 0 ..< nf {
		ch := c.face_chart[f]
		if ch < 0 || is_copy_face[f] || new_id[ch] >= 0 do continue
		new_id[ch] = i32(kept)
		kept += 1
	}
	// Rebuild: kept charts keep their vertices (renumbered), copies get new
	// charts, one per chart of their original.
	out: Uv_Charts
	out.uv_index = make([]u32, len(c.uv_index))
	out.face_chart = make([]i32, nf)
	vmap := make(map[u32]u32, len(c.uvs), context.temp_allocator)
	for f in 0 ..< nf {
		if is_copy_face[f] do continue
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
	mirror := make([dynamic]bool, kept, context.temp_allocator)
	for &s in stack do s = -1
	// Charts kept from an earlier stacking stay stacked.
	if c.stack_of != nil do for ch in 0 ..< min(len(c.stack_of), len(new_id)) {
		if new_id[ch] < 0 do continue
		if s := c.stack_of[ch]; s >= 0 && int(s) < len(new_id) && new_id[s] >= 0 do stack[new_id[ch]] = new_id[s]
	}
	next := i32(kept)
	for s, u in matches {
		if s.master < 0 do continue
		// Faces of this copy in order, matched to the original's faces.
		copy_faces := make([dynamic]i32, context.temp_allocator)
		for f in 0 ..< nf do if unit[f] == i32(u) do append(&copy_faces, i32(f))
		chart_of := make(map[i32]i32, 8, context.temp_allocator)      // original chart -> new copy chart
		vert_of := make(map[[2]u32]u32, 64, context.temp_allocator)    // (copy chart, original chart vertex) -> new vertex
		for i in 0 ..< len(copy_faces) {
			fc, fo := copy_faces[i], s.faces[i]
			och := new_id[c.face_chart[fo]]
			nch, found := chart_of[och]
			if !found {
				nch = next
				next += 1
				chart_of[och] = nch
				append(&stack, och)
				append(&mirror, s.mirrored)
			}
			out.face_chart[fc] = nch
			for k in 0 ..< 3 {
				kk := k // the copy's corner
				ko := int(s.corner[i][kk]) // the original's corner it matches
				ov := out.uv_index[3 * int(fo) + ko] // the original's (renumbered) vertex at that corner
				key := [2]u32{u32(nch), ov}
				nv, have := vert_of[key]
				if !have {
					nv = u32(len(out.uvs))
					append(&out.uvs, out.uvs[ov])
					append(&out.src, m.indices[3 * int(fc) + kk])
					vert_of[key] = nv
				}
				out.uv_index[3 * int(fc) + kk] = nv
			}
		}
	}
	out.chart_count = int(next)
	out.stack_of = make([]i32, out.chart_count)
	copy(out.stack_of, stack[:])
	out.edge_cost = c.edge_cost; c.edge_cost = nil
	out.no_cut = c.no_cut; c.no_cut = nil
	out.straight = c.straight; c.straight = nil
	// Stacked units are never cut further to pack (their charts must stay equal).
	if out.no_cut == nil do out.no_cut = make([]bool, nf)
	is_master := make([]bool, count, context.temp_allocator)
	for s in matches do if s.master >= 0 do is_master[s.master] = true
	for f in 0 ..< nf do if matches[unit[f]].master >= 0 || is_master[unit[f]] do out.no_cut[f] = true
	uv_charts_destroy(c)
	c^ = out
	return n_copies
}


// Eigenvectors (columns) and eigenvalues of a symmetric 3x3 matrix (Jacobi).
jacobi3 :: proc(A: matrix[3, 3]f64) -> (V: matrix[3, 3]f64, ev: [3]f64) {
	a := A
	V = linalg.MATRIX3F64_IDENTITY
	for _ in 0 ..< 50 {
		p, q, big := 0, 1, 0.0
		for i in 0 ..< 3 do for j in i + 1 ..< 3 do if abs(a[i, j]) > big { big, p, q = abs(a[i, j]), i, j }
		if big < 1e-18 do break
		theta := (a[q, q] - a[p, p]) / (2 * a[p, q])
		t := theta == 0 ? 1.0 : math.sign(theta) / (abs(theta) + math.sqrt(theta * theta + 1))
		c := 1 / math.sqrt(t * t + 1)
		s := t * c
		J := linalg.MATRIX3F64_IDENTITY
		J[p, p], J[q, q], J[p, q], J[q, p] = c, c, s, -s
		a = linalg.transpose(J) * a * J
		V = V * J
	}
	ev = {a[0, 0], a[1, 1], a[2, 2]}
	// Sort by eigenvalue, largest first.
	for i in 0 ..< 3 do for j in i + 1 ..< 3 do if ev[j] > ev[i] {
		ev[i], ev[j] = ev[j], ev[i]
		for r in 0 ..< 3 do V[r, i], V[r, j] = V[r, j], V[r, i]
	}
	return
}

// Matches a copy to an original whose vertices come in a different order:
// align their principal axes (8 sign choices, mirrored ones included),
// pair every vertex with the nearest original vertex (within tol), and the
// faces through their vertices. Fails for shapes without distinct principal
// axes (rotationally symmetric: those are matched by order).
@(private = "file")
pca_match :: proc(m: Mesh, fo, fc: []i32, co, cc: [3]f64, tol: f64) -> (ok, mirrored: bool, mf: []i32, cm: [][3]u8) {
	verts_of :: proc(m: Mesh, faces: []i32) -> []u32 {
		seen := make(map[u32]bool, 64, context.temp_allocator)
		out := make([dynamic]u32, context.temp_allocator)
		for f in faces do for k in 0 ..< 3 {
			v := m.indices[3 * int(f) + k]
			if !(v in seen) { seen[v] = true; append(&out, v) }
		}
		return out[:]
	}
	frame :: proc(m: Mesh, verts: []u32, c: [3]f64) -> (matrix[3, 3]f64, [3]f64) {
		C: matrix[3, 3]f64
		for v in verts {
			d := linalg.array_cast(m.positions[v], f64) - c
			for r in 0 ..< 3 do for k in 0 ..< 3 do C[r, k] += d[r] * d[k]
		}
		return jacobi3(C)
	}
	vo, vc := verts_of(m, fo), verts_of(m, fc)
	if len(vo) != len(vc) do return
	Eo, evo := frame(m, vo, co)
	Ec, _ := frame(m, vc, cc)
	// Distinct axes needed (2% apart), else the frame is arbitrary.
	gap :: proc(a, b: f64) -> bool { return abs(a - b) > 0.02 * max(abs(a), abs(b), 1e-30) }
	if !gap(evo[0], evo[1]) || !gap(evo[1], evo[2]) do return
	// Spatial hash of the original's vertices.
	cell := max(tol, 1e-12)
	key :: proc(p: [3]f64, cell: f64) -> [3]i64 { return {i64(math.floor(p.x / cell)), i64(math.floor(p.y / cell)), i64(math.floor(p.z / cell))} }
	grid := make(map[[3]i64][dynamic]u32, len(vo), context.temp_allocator)
	for v in vo {
		k := key(linalg.array_cast(m.positions[v], f64), cell)
		if !(k in grid) do grid[k] = make([dynamic]u32, context.temp_allocator)
		append(&grid[k], v)
	}
	// Original faces by their vertex set.
	face_of := make(map[[3]u32]i32, len(fo), context.temp_allocator)
	sorted3 :: proc(a, b, c: u32) -> [3]u32 { s := [3]u32{a, b, c}; slice.sort(s[:]); return s }
	for f in fo do face_of[sorted3(m.indices[3 * int(f)], m.indices[3 * int(f) + 1], m.indices[3 * int(f) + 2])] = f
	pair := make(map[u32]u32, len(vc), context.temp_allocator)
	used := make(map[u32]bool, len(vc), context.temp_allocator)
	for signs in 0 ..< 8 {
		s := [3]f64{signs & 1 != 0 ? -1 : 1, signs & 2 != 0 ? -1 : 1, signs & 4 != 0 ? -1 : 1}
		clear(&pair); clear(&used)
		good := true
		for v in vc {
			d := linalg.array_cast(m.positions[v], f64) - cc
			local := linalg.transpose(Ec) * d
			p := co + Eo * (local * s)
			k := key(p, cell)
			best, best_d := u32(0), max(f64)
			for dx in -1 ..= 1 do for dy in -1 ..= 1 do for dz in -1 ..= 1 {
				if list, found := grid[{k.x + i64(dx), k.y + i64(dy), k.z + i64(dz)}]; found do for q in list {
					dd := linalg.length(linalg.array_cast(m.positions[q], f64) - p)
					if dd < best_d { best_d, best = dd, q }
				}
			}
			if best_d > tol || best in used { good = false; break }
			pair[v] = best
			used[best] = true
		}
		if !good do continue
		mf = make([]i32, len(fc), context.temp_allocator)
		cm = make([][3]u8, len(fc), context.temp_allocator)
		for f, i in fc {
			a, b, c := pair[m.indices[3 * int(f)]], pair[m.indices[3 * int(f) + 1]], pair[m.indices[3 * int(f) + 2]]
			g, found := face_of[sorted3(a, b, c)]
			if !found { good = false; break }
			mf[i] = g
			mapped := [3]u32{a, b, c}
			for j in 0 ..< 3 do for k in 0 ..< 3 do if m.indices[3 * int(g) + k] == mapped[j] do cm[i][j] = u8(k)
		}
		if !good do continue
		mirrored = linalg.determinant(Eo) * linalg.determinant(Ec) * s.x * s.y * s.z < 0
		return true, mirrored, mf, cm
	}
	return
}

// Mirror halves: per unit, a plane of reflective symmetry (one of the three
// planes through its centre perpendicular to its principal axes), verified:
// at least 95% of the vertices mirrored across it land within 1% of the
// unit's size on a vertex. The plane becomes a seam, so the two halves are
// separate units and stack as mirrored copies. Returns the borders (per
// corner) including the planes; nil if no unit is symmetric.
// A unit's mirror plane: through `centre`, with normal `n` (side +1 faces lie on the n side).
Mirror_Plane :: struct { centre, n: [3]f64 }

// The optional outputs (heap-allocated, the caller deletes them) say which
// faces were split and how: per face its side (+1 / -1, 0 = not split) and
// the index of its unit's plane in out_planes.
symmetry_borders :: proc(m: Mesh, borders: []bool, out_side: ^[]i8 = nil, out_plane_of: ^[]i32 = nil, out_planes: ^[dynamic]Mirror_Plane = nil) -> (out: []bool, planes: int) {
	nf := triangle_count(m)
	nc := len(m.indices)
	unit, count := find_units(m, borders)
	faces := make([][dynamic]i32, count, context.temp_allocator)
	for &f in faces do f = make([dynamic]i32, context.temp_allocator)
	for f in 0 ..< nf do append(&faces[unit[f]], i32(f))
	side := make([]i8, nf, context.temp_allocator) // +1 / -1 per face of a split unit, 0 elsewhere
	plane_of := make([]i32, nf, context.temp_allocator)
	for &x in plane_of do x = -1
	found_planes := make([dynamic]Mirror_Plane, context.temp_allocator)
	for u in 0 ..< count {
		if len(faces[u]) < 32 do continue // too small to be worth splitting
		seen := make(map[u32]bool, 64, context.temp_allocator)
		verts := make([dynamic]u32, context.temp_allocator)
		lo, hi := [3]f64{max(f64), max(f64), max(f64)}, [3]f64{-max(f64), -max(f64), -max(f64)}
		centre: [3]f64
		for f in faces[u] do for k in 0 ..< 3 {
			v := m.indices[3 * int(f) + k]
			if v in seen do continue
			seen[v] = true
			append(&verts, v)
			p := linalg.array_cast(m.positions[v], f64)
			lo = linalg.min(lo, p); hi = linalg.max(hi, p)
		}
		tol := 0.01 * linalg.length(hi - lo)
		if tol <= 0 do continue
		// Centre and principal axes of the surface (area-weighted, so they don't
		// depend on how either half is triangulated): the second moment of a
		// triangle about the centre is A/12 (sum d_i d_i^T + (sum d_i)(sum d_i)^T).
		area_sum: f64
		for f in faces[u] {
			p0, p1, p2 := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
			a := linalg.length(linalg.cross(p1 - p0, p2 - p0)) / 2
			centre += a * (p0 + p1 + p2) / 3
			area_sum += a
		}
		if area_sum <= 0 do continue
		centre /= area_sum
		C: matrix[3, 3]f64
		for f in faces[u] {
			d := [3][3]f64{tri_pos(m, int(f), 0) - centre, tri_pos(m, int(f), 1) - centre, tri_pos(m, int(f), 2) - centre}
			a := linalg.length(linalg.cross(d[1] - d[0], d[2] - d[0])) / 2
			s := d[0] + d[1] + d[2]
			for r in 0 ..< 3 do for k in 0 ..< 3 do C[r, k] += a / 12 * (d[0][r] * d[0][k] + d[1][r] * d[1][k] + d[2][r] * d[2][k] + s[r] * s[k])
		}
		E, _ := jacobi3(C)
		// A plane of symmetry: nearly every vertex, mirrored, lies on the
		// surface (on a triangle, not necessarily a vertex: the halves may be
		// triangulated differently, see mirrortransfer.odin).
		edge_sum: f64
		for f in faces[u] do edge_sum += linalg.length(tri_pos(m, int(f), 1) - tri_pos(m, int(f), 0))
		grid := grid_build(m, faces[u][:], max(tol, 2 * edge_sum / f64(len(faces[u]))))
		best_axis, best_frac := -1, 0.0
		for axis in 0 ..< 3 {
			n := [3]f64{E[0, axis], E[1, axis], E[2, axis]}
			hits := 0
			for v in verts {
				p := linalg.array_cast(m.positions[v], f64)
				q := p - n * (2 * linalg.dot(p - centre, n))
				if near_surface(m, &grid, q, tol) do hits += 1
			}
			frac := f64(hits) / f64(len(verts))
			if frac > best_frac { best_frac, best_axis = frac, axis }
		}
		if best_axis < 0 || best_frac < 0.95 do continue
		n := [3]f64{E[0, best_axis], E[1, best_axis], E[2, best_axis]}
		// A useful split: both sides 35-65% of the area (not a flat letter mirrored
		// front to back, not a lopsided cut).
		area_pos, area_all: f64
		for f in faces[u] {
			p0, p1, p2 := linalg.array_cast(m.positions[m.indices[3 * int(f)]], f64), linalg.array_cast(m.positions[m.indices[3 * int(f) + 1]], f64), linalg.array_cast(m.positions[m.indices[3 * int(f) + 2]], f64)
			a := linalg.length(linalg.cross(p1 - p0, p2 - p0)) / 2
			area_all += a
			if linalg.dot((p0 + p1 + p2) / 3 - centre, n) >= 0 do area_pos += a
		}
		if area_all <= 0 || area_pos < 0.35 * area_all || area_pos > 0.65 * area_all do continue
		// Each side one connected piece (a plane through thin or fine structure
		// leaves scattered fragments, each of which would become a chart).
		{
			local := make(map[i32]i32, len(faces[u]), context.temp_allocator)
			sgn := make([]bool, len(faces[u]), context.temp_allocator)
			par := make([]i32, len(faces[u]), context.temp_allocator)
			for f, i in faces[u] {
				local[f] = i32(i); par[i] = i32(i)
				cen := (linalg.array_cast(m.positions[m.indices[3 * int(f)]], f64) + linalg.array_cast(m.positions[m.indices[3 * int(f) + 1]], f64) + linalg.array_cast(m.positions[m.indices[3 * int(f) + 2]], f64)) / 3
				sgn[i] = linalg.dot(cen - centre, n) >= 0
			}
			find2 :: proc(par: []i32, x: i32) -> i32 { x := x; for par[x] != x { par[x] = par[par[x]]; x = par[x] }; return x }
			edge_of := make(map[[2]u32]i32, 3 * len(faces[u]), context.temp_allocator)
			for f in faces[u] do for k in 0 ..< 3 {
				va, vb := m.indices[3 * int(f) + k], m.indices[3 * int(f) + (k + 1) % 3]
				key2 := [2]u32{min(va, vb), max(va, vb)}
				if g, found := edge_of[key2]; found {
					a, b := local[f], local[g]
					if sgn[a] == sgn[b] { ra, rb := find2(par, a), find2(par, b); if ra != rb do par[ra] = rb }
				} else do edge_of[key2] = f
			}
			roots := make(map[i32]bool, 4, context.temp_allocator)
			for i in 0 ..< len(faces[u]) do roots[find2(par, i32(i))] = true
			if len(roots) != 2 do continue
		}
		for f in faces[u] {
			cen := (linalg.array_cast(m.positions[m.indices[3 * int(f)]], f64) + linalg.array_cast(m.positions[m.indices[3 * int(f) + 1]], f64) + linalg.array_cast(m.positions[m.indices[3 * int(f) + 2]], f64)) / 3
			side[f] = linalg.dot(cen - centre, n) >= 0 ? 1 : -1
		}
		// A clean cut: the border between the halves is a line about as long as
		// the piece's cross-section, at most three times its size; a longer one
		// zig-zags through fine structure and would make many small charts.
		{
			cross: f64
			edge_side := make(map[[2]u32]i8, 3 * len(faces[u]), context.temp_allocator)
			for f in faces[u] do for k in 0 ..< 3 {
				va, vb := m.indices[3 * int(f) + k], m.indices[3 * int(f) + (k + 1) % 3]
				key2 := [2]u32{min(va, vb), max(va, vb)}
				if s, found := edge_side[key2]; found {
					if s != side[f] do cross += f64(linalg.length(m.positions[vb] - m.positions[va]))
				} else do edge_side[key2] = side[f]
			}
			if cross > 3 * linalg.length(hi - lo) {
				for f in faces[u] do side[f] = 0
				continue
			}
		}
		for f in faces[u] do plane_of[f] = i32(len(found_planes))
		append(&found_planes, Mirror_Plane{centre, n})
		planes += 1
	}
	if planes == 0 do return nil, 0
	if out_side != nil { out_side^ = make([]i8, nf); copy(out_side^, side) }
	if out_plane_of != nil { out_plane_of^ = make([]i32, nf); copy(out_plane_of^, plane_of) }
	if out_planes != nil { out_planes^ = make([dynamic]Mirror_Plane, len(found_planes)); copy(out_planes^[:], found_planes[:]) }
	out = make([]bool, nc)
	if borders != nil do copy(out, borders)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		k := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[k]
		if !found { first[k] = c; continue }
		f, g := c / 3, o / 3
		if side[f] != 0 && side[g] != 0 && side[f] != side[g] { out[c] = true; out[o] = true }
	}
	return
}

// Charts of the same outline within one piece (the top and bottom of a
// letter, the front and back of a card), mirrored or not, are stacked
// too. Charts that touch each other never are (rule 13), and charts already
// stacked as copies take no part. Returns the number stacked.
stack_similar_charts :: proc(m: Mesh, c: ^Uv_Charts) -> int {
	nf := triangle_count(m)
	if nf == 0 || c.chart_count < 2 do return 0
	unit := make([]i32, nf, context.temp_allocator)
	copy(unit, c.face_chart)
	role := make([]i8, c.chart_count, context.temp_allocator)
	for &r in role do r = 2
	if c.stack_of != nil do for s, ch in c.stack_of do if s >= 0 do role[ch] = 0
	matches := find_copies(m, unit, c.chart_count, false, role)
	return apply_stacking(m, c, unit, c.chart_count, matches)
}
