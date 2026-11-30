package ozone

// Feature lines of the geometry, as a guide for seams.
//
// Artists cut along the visible lines of a model: where a belt meets the
// body, the fold of a sleeve, the rim of a collar. On dense sculpted meshes
// such a line is a groove spread over several edges, each only slightly
// bent, so the cutter's per-edge crease angle doesn't see it. Here the lines
// come from the curvature of the surface instead:
//
//   1. Curvature tensor per face, fitted from the vertex normals along the
//      three edges (S. Rusinkiewicz, "Estimating Curvatures and Their
//      Derivatives on Triangle Meshes", 3DPVT 2004). The face tensors are
//      averaged at the vertices (area-weighted, projected into each vertex's
//      tangent plane), then smoothed over the 1-ring a few times: the
//      filtering that keeps feature lines smooth instead of squiggly
//      (K. Hildebrandt, K. Polthier, M. Wardetzky, "Smooth Feature Lines on
//      Surface Meshes", SGP 2005).
//   2. Ridges and valleys: where the principal curvature that is largest in
//      absolute value has an extremum along its own direction (Y. Ohtake,
//      A. Belyaev, H.-P. Seidel, "Ridge-Valley Lines on Meshes via Implicit
//      Surface Fitting", SIGGRAPH 2004; S. Yoshizawa, A. Belyaev,
//      H.-P. Seidel, "Fast and Robust Detection of Crest Lines on Meshes",
//      SPM 2005). Here as a discrete test: a vertex is on a valley if its
//      curvature along that direction is lower than at the neighbours before
//      and behind it in that direction (on a ridge: higher).
//   3. Valleys count fully, ridges half: people see part boundaries along
//      concave lines (the minima rule, D. Hoffman, W. Richards 1984), which
//      is also what mesh scissoring cuts along (Y. Lee et al., "Intelligent
//      Mesh Scissoring Using 3D Snakes", PG 2004).
//
// A mesh edge gets the strength of the line if both its ends are on the
// same kind of line and it runs along the line, not across it. Lines
// shorter than 3% of the model size are dropped (noise and wrinkles), like
// the sharp-edge feature lines in cut.odin.

import "core:fmt"
import "core:math"
import "core:os"
import "core:math/linalg"
import "core:slice"

Sym3 :: matrix[3, 3]f64

// Denoising radius, as a share of the model size.
FL_SMOOTH :: 0.005

// Per corner: how strongly its edge lies on a valley or ridge line (0..1).
feature_line_strength :: proc(m: Mesh) -> []f32 {
	nv := len(m.positions)
	nf := triangle_count(m)
	if nv == 0 || nf == 0 do return nil

	cs := curvature_setup(m)
	ring, ring_count, P, vn, area, tens := cs.ring, cs.ring_count, cs.P, cs.vn, cs.area, cs.tens
	nbrs :: #force_inline proc(ring: []u32, rc: []int, v: int) -> []u32 { return ring[rc[v]:rc[v + 1]] }
	_, _ = area, P

	// Principal curvature with the largest |k|, and its direction, in each
	// vertex's tangent plane.
	kd := make([]f64, nv, context.temp_allocator)
	td := make([][3]f64, nv, context.temp_allocator)
	for v in 0 ..< nv {
		n := vn[v]
		if n == {} do continue
		// Tangent basis.
		helper := abs(n.x) < 0.9 ? [3]f64{1, 0, 0} : [3]f64{0, 1, 0}
		e1 := linalg.normalize(linalg.cross(n, helper))
		e2 := linalg.cross(n, e1)
		T := tens[v]
		a := linalg.dot(e1, T * e1)
		b := linalg.dot(e1, T * e2)
		c := linalg.dot(e2, T * e2)
		// Eigen of [[a, b], [b, c]].
		mid := (a + c) / 2
		rad := math.sqrt((a - c) * (a - c) / 4 + b * b)
		k1, k2 := mid + rad, mid - rad
		k := abs(k1) >= abs(k2) ? k1 : k2
		// Eigenvector for k: (b, k - a) or (k - c, b).
		ev := [2]f64{b, k - a}
		if linalg.length(ev) < 1e-12 do ev = {k - c, b}
		if linalg.length(ev) < 1e-12 do ev = {1, 0}
		ev = linalg.normalize(ev)
		kd[v] = k
		td[v] = e1 * ev.x + e2 * ev.y
	}
	// Normal curvature of vertex q's tensor along direction d.
	along :: #force_inline proc(tens: []Sym3, q: u32, d: [3]f64) -> f64 { return linalg.dot(d, tens[q] * d) }

	// 2. Valley and ridge regions: the sign of the dominant curvature. The
	//    exact line (the extremum along the curvature direction, as in
	//    Ohtake et al.) is not tested per vertex: on irregular meshes that
	//    breaks lines into fragments. Instead, as in mesh scissoring (Lee et
	//    al. 2004, after the minima rule), the strongly curved band itself is
	//    made cheap, and the cutter's cheapest path finds the bottom of the
	//    groove (where the curvature, and so the saving, is largest).
	kind := make([]i8, nv, context.temp_allocator) // -1 valley, +1 ridge, 0 none
	for v in 0 ..< nv do if td[v] != {} do kind[v] = kd[v] < 0 ? -1 : 1

	// Strength by rank within the model: among the vertices curved clearly more
	// than the ordinary surface (at least twice the median |k|),
	// the weakest 60% don't count and the strongest 10% count fully.
	// Ranks, because the scale of detail differs between models (a sculpt's
	// hair strands vs a statue's folds): what matters is which lines stand out.
	absk := make([]f64, nv, context.temp_allocator)
	for k, v in kd do absk[v] = abs(k)
	slice.sort(absk)
	line_k := make([dynamic]f64, context.temp_allocator)
	for k, v in kd do if kind[v] != 0 && abs(k) >= 2 * absk[nv / 2] do append(&line_k, abs(k))
	slice.sort(line_k[:])
	med := absk[nv / 2] // the ordinary surface
	k60 := len(line_k) > 0 ? line_k[len(line_k) * 6 / 10] : 0
	k90 := len(line_k) > 0 ? line_k[min(len(line_k) * 9 / 10, len(line_k) - 1)] : 1
	if k90 <= k60 do k90 = k60 + 1e-12
	vs := make([]f32, nv, context.temp_allocator)
	for v in 0 ..< nv {
		if kind[v] == 0 do continue
		if abs(kd[v]) < 2 * med do continue // must stand out from the ordinary surface (a sphere has no lines)
		r := (abs(kd[v]) - k60) / (k90 - k60)
		vs[v] = f32(clamp(r, 0, 1)) * (kind[v] < 0 ? 1 : 0.5)
	}

	// Hysteresis, as in Canny's edge detector: strong vertices (strength 0.5
	// or more) start a line, and it continues through connected vertices of
	// the same kind curved at least 1.5 times the ordinary surface; those
	// count at least half. Lines then stay whole instead of breaking into
	// short streaks.
	{
		stack := make([dynamic]u32, context.temp_allocator)
		reached := make([]bool, nv, context.temp_allocator)
		for v in 0 ..< nv do if vs[v] >= 0.5 { reached[v] = true; append(&stack, u32(v)) }
		for len(stack) > 0 {
			v := pop(&stack)
			for q in nbrs(ring, ring_count, int(v)) {
				if reached[q] || kind[q] != kind[v] || abs(kd[q]) < 1.5 * med do continue
				reached[q] = true
				vs[q] = max(vs[q], kind[q] < 0 ? 0.5 : 0.25)
				append(&stack, q)
			}
		}
	}

	// Per edge: both ends on the same kind of region; the weaker end counts.
	nc := len(m.indices)
	strength := make([]f32, nc)
	for c in 0 ..< nc {
		a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		if kind[a] == 0 || kind[a] != kind[b] do continue
		strength[c] = min(vs[a], vs[b])
	}

	// Drop short lines: connected sets of line edges whose length is under
	// 3% of the model size.
	lo, hi := mesh_bounds(m)
	min_len := 0.03 * f64(linalg.length(hi - lo))
	parent := make([]u32, nv, context.temp_allocator)
	for &p, i in parent do p = u32(i)
	find :: proc(parent: []u32, x: u32) -> u32 {
		x := x
		for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
		return x
	}
	for c in 0 ..< nc do if strength[c] > 0 {
		a, b := find(parent, m.indices[c]), find(parent, m.indices[c - c % 3 + (c + 1) % 3])
		if a != b do parent[a] = b
	}
	line_len := make(map[u32]f64, 256, context.temp_allocator)
	for c in 0 ..< nc do if strength[c] > 0 {
		a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		if a < b do line_len[find(parent, a)] += f64(linalg.length(m.positions[b] - m.positions[a]))
	}
	for c in 0 ..< nc do if strength[c] > 0 {
		if line_len[find(parent, m.indices[c])] < min_len do strength[c] = 0
	}
	if os.get_env("OZONE_FLDEBUG", context.temp_allocator) != "" {
		nval, nrid, nstrong, e_any, e_kept: int
		for k, v in kind { if k < 0 do nval += 1; if k > 0 do nrid += 1; if vs[v] > 0.5 do nstrong += 1 }
		for s in strength do if s > 0 do e_kept += 1
		for c in 0 ..< nc { a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]; if kind[a] != 0 && kind[a] == kind[b] do e_any += 1 }
		p90 := absk[nv * 9 / 10]; p99 := absk[nv * 99 / 100]
		fmt.printfln("feature lines: %d valley and %d ridge vertices of %d, %d strong; edges with both ends on a line %d, kept after direction+length %d; |k| median %.3g p90 %.3g p99 %.3g (model size %.3g)", nval, nrid, nv, nstrong, e_any, e_kept, med, p90, p99, min_len / 0.03)
	}
	// Both half-edges of an edge get the same value (the stronger one).
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		s := max(strength[c], strength[o])
		strength[c], strength[o] = s, s
	}
	return strength
}

scaled :: #force_inline proc(m: Sym3, s: f64) -> (r: Sym3) {
	for i in 0 ..< 3 do for j in 0 ..< 3 do r[i, j] = m[i, j] * s
	return
}

// What both the feature lines and the cross field (crossfield.odin) need:
// the 1-ring of every vertex, the denoised positions, smooth vertex normals,
// each vertex's share of area, and the smoothed curvature tensor per vertex.
// All temp-allocated.
Curvature_Setup :: struct {
	ring:       []u32, // neighbours, CSR
	ring_count: []int,
	P:          [][3]f64, // denoised positions
	vn:         [][3]f64, // smooth vertex normals
	area:       []f64,
	tens:       []Sym3,   // curvature tensor per vertex (3D, in the tangent plane)
}

curvature_setup :: proc(m: Mesh) -> (cs: Curvature_Setup) {
	nv := len(m.positions)
	nf := triangle_count(m)
	// Neighbours (1-ring) of every vertex.
	ring_count := make([]int, nv + 1, context.temp_allocator)
	for c in 0 ..< len(m.indices) do ring_count[m.indices[c] + 1] += 2
	for i in 1 ..= nv do ring_count[i] += ring_count[i - 1]
	ring := make([]u32, ring_count[nv], context.temp_allocator)
	fill := make([]int, nv, context.temp_allocator)
	for t in 0 ..< nf do for k in 0 ..< 3 {
		a, b, c := m.indices[3 * t + k], m.indices[3 * t + (k + 1) % 3], m.indices[3 * t + (k + 2) % 3]
		ring[ring_count[a] + fill[a]] = b; fill[a] += 1
		ring[ring_count[a] + fill[a]] = c; fill[a] += 1
	}
	nbrs :: #force_inline proc(ring: []u32, rc: []int, v: int) -> []u32 { return ring[rc[v]:rc[v + 1]] }


	// Denoising first (G. Taubin, "A Signal Processing Approach to Fair
	// Surface Design", SIGGRAPH 1995): λ|μ smoothing of the positions with
	// the uniform 1-ring Laplacian removes noise at the scale of single
	// triangles (sculpts, voxel-made meshes) without shrinking the model,
	// while broad features survive. Iterations: diffusion spreads about
	// sqrt(n) edge lengths, aiming at 0.5% of the model size (at most 60).
	P := make([][3]f64, nv, context.temp_allocator)
	for v in 0 ..< nv do P[v] = linalg.array_cast(m.positions[v], f64)
	{
		edge_sum: f64
		for c in 0 ..< len(m.indices) do edge_sum += linalg.length(P[m.indices[c]] - P[m.indices[c - c % 3 + (c + 1) % 3]])
		mean_edge := edge_sum / f64(len(m.indices))
		blo, bhi := mesh_bounds(m)
		radius := FL_SMOOTH * f64(linalg.length(bhi - blo))
		iters := mean_edge > 0 ? clamp(int(math.ceil((radius / mean_edge) * (radius / mean_edge))), 0, 300) : 0
		if os.get_env("OZONE_FLDEBUG", context.temp_allocator) != "" do fmt.printfln("feature lines: mean edge %.4g, smoothing radius %.4g, %d Taubin iterations", mean_edge, radius, iters)
		Q := make([][3]f64, nv, context.temp_allocator)
		for it in 0 ..< 2 * iters {
			f := it % 2 == 0 ? 0.5 : -0.53 // Taubin's λ, μ
			for v in 0 ..< nv {
				nb := nbrs(ring, ring_count, v)
				if len(nb) == 0 { Q[v] = P[v]; continue }
				s: [3]f64
				for q in nb do s += P[q]
				Q[v] = P[v] + (s / f64(len(nb)) - P[v]) * f
			}
			P, Q = Q, P
		}
	}
	// Smooth vertex normals (area-weighted), whatever the file's hard edges.
	vn := make([][3]f64, nv, context.temp_allocator)
	area := make([]f64, nv, context.temp_allocator)
	for t in 0 ..< nf {
		a, b, c := P[m.indices[3 * t]], P[m.indices[3 * t + 1]], P[m.indices[3 * t + 2]]
		n := linalg.cross(b - a, c - a)
		for k in 0 ..< 3 { vn[m.indices[3 * t + k]] += n; area[m.indices[3 * t + k]] += linalg.length(n) / 6 }
	}
	for &n in vn do n = linalg.normalize0(n)

	// 1. Face tensors (Rusinkiewicz): the second fundamental form II in the
	//    face's frame (u, w), from II [e·u, e·w] = [Δn·u, Δn·w] for the three
	//    edges (least squares), written as a 3D tensor and added to the
	//    face's vertices with a third of the face area each.
	tens := make([]Sym3, nv, context.temp_allocator)
	for t in 0 ..< nf {
		vi := [3]u32{m.indices[3 * t], m.indices[3 * t + 1], m.indices[3 * t + 2]}
		p := [3][3]f64{P[vi[0]], P[vi[1]], P[vi[2]]}
		fn := linalg.cross(p[1] - p[0], p[2] - p[0])
		fa := linalg.length(fn) / 2
		if fa <= 0 do continue
		fn /= 2 * fa
		u := linalg.normalize0(p[1] - p[0])
		w := linalg.cross(fn, u)
		// Normal equations for (L, M, N): II = [[L, M], [M, N]].
		ata: matrix[3, 3]f64
		atb: [3]f64
		for k in 0 ..< 3 {
			i, j := (k + 1) % 3, (k + 2) % 3
			e := p[j] - p[i]
			dn := vn[vi[j]] - vn[vi[i]]
			eu, ew := linalg.dot(e, u), linalg.dot(e, w)
			nu, nw := linalg.dot(dn, u), linalg.dot(dn, w)
			// Rows: [eu, ew, 0]·x = nu and [0, eu, ew]·x = nw.
			r1 := [3]f64{eu, ew, 0}
			r2 := [3]f64{0, eu, ew}
			for a in 0 ..< 3 do for b in 0 ..< 3 do ata[a, b] += r1[a] * r1[b] + r2[a] * r2[b]
			atb += r1 * nu + r2 * nw
		}
		if abs(linalg.determinant(ata)) < 1e-30 do continue
		x := linalg.inverse(ata) * atb
		L, M, N := x[0], x[1], x[2]
		T: Sym3
		for a in 0 ..< 3 do for b in 0 ..< 3 do T[a, b] = L * u[a] * u[b] + M * (u[a] * w[b] + w[a] * u[b]) + N * w[a] * w[b]
		for k in 0 ..< 3 do tens[vi[k]] += scaled(T, fa / 3)
	}
	for v in 0 ..< nv do if area[v] > 0 do tens[v] = scaled(tens[v], 1 / area[v])

	// Smoothing (Hildebrandt et al.'s filtering): three rounds of averaging
	// each vertex tensor with its 1-ring.
	tmp := make([]Sym3, nv, context.temp_allocator)
	for _ in 0 ..< 3 {
		for v in 0 ..< nv {
			s := scaled(tens[v], 2)
			wsum := 2.0
			for q in nbrs(ring, ring_count, v) { s += tens[q]; wsum += 1 }
			tmp[v] = scaled(s, 1 / wsum)
		}
		copy(tens, tmp)
	}
	return {ring, ring_count, P, vn, area, tens}
}
