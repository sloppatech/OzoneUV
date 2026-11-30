package ozone

// SLIM: Scalable Locally Injective Mappings (Rabinovich, Poranne, Panozzo,
// Sorkine-Hornung, TOG 2017), on OzoneUV's own sparse solver.
//
// Minimises the symmetric Dirichlet energy
//   E = sum_t A_t (s1^2 + s2^2 + s1^-2 + s2^-2) / (4 sum_t A_t),
// where s1, s2 are the singular values of each triangle's map from 3D to UV.
// E is 1 for a perfect (isometric) flattening and grows without bound when a
// triangle collapses, so the result keeps areas *and* angles balanced, and no
// triangle flips.
//
// Each iteration ("local-global"):
//   local:  per triangle, the closest rotation R = U V^T of the current
//           Jacobian J = U S V^T, and the weights
//           W = U diag(w1, w2) U^T, w_i^2 = (s_i - s_i^-3) / (s_i - 1),
//           which make the quadratic below match E's gradient (the SLIM proxy);
//   global: minimise sum_t A_t |W_t (J_t(uv) - R_t)|^2, a sparse SPD system
//           whose pattern never changes (cholesky_factor only);
//   line search: no further than the first step at which some triangle would
//           flip (Smith & Schaefer 2015), then halve until E decreases.
// It starts from a map with no flipped triangles: LSCM when it has none,
// otherwise Tutte's embedding (boundary on a circle; Floater 1997), which has
// none on a disk.

import "core:math"
import "core:math/linalg"

Slim_Stats :: struct {
	iterations:   int,
	energy_start: f64, // symmetric Dirichlet, 1 = isometric
	energy_end:   f64,
	init:         enum { Lscm, Tutte },
}

// A chart with local vertex numbering and each triangle's own 2D frame.
@(private = "file")
Slim_Chart :: struct {
	n:     int,
	tris:  [][3]i32,
	area:  []f64,
	grad:  [][3][2]f64, // per triangle, per corner: gradient of its hat function
	total: f64,
}

@(private = "file")
build_chart :: proc(m: Mesh, verts: []u32, faces: []i32) -> (c: Slim_Chart) {
	local := make(map[u32]i32, len(verts), context.temp_allocator)
	for v, i in verts do local[v] = i32(i)
	c.n = len(verts)
	c.tris = make([][3]i32, len(faces), context.temp_allocator)
	c.area = make([]f64, len(faces), context.temp_allocator)
	c.grad = make([][3][2]f64, len(faces), context.temp_allocator)
	for f, t in faces {
		p: [3][3]f64
		for k in 0 ..< 3 {
			v := m.indices[3 * int(f) + k]
			c.tris[t][k] = local[v]
			q := m.positions[v]
			p[k] = {f64(q.x), f64(q.y), f64(q.z)}
		}
		e1, e2 := p[1] - p[0], p[2] - p[0]
		cr := linalg.cross(e1, e2)
		a2 := linalg.length(cr)
		if a2 < 1e-24 do continue // degenerate: no energy, no stiffness
		x := e1 / linalg.length(e1)
		y := linalg.normalize(linalg.cross(cr, e1))
		// Columns P1 - P0, P2 - P0 in the triangle's frame; grad f = Dinv^T [f1-f0, f2-f0].
		d := matrix[2, 2]f64{linalg.dot(e1, x), linalg.dot(e2, x), linalg.dot(e1, y), linalg.dot(e2, y)}
		di := linalg.inverse(d)
		g1 := [2]f64{di[0, 0], di[0, 1]}
		g2 := [2]f64{di[1, 0], di[1, 1]}
		c.grad[t] = {-g1 - g2, g1, g2}
		c.area[t] = a2 / 2
		c.total += a2 / 2
	}
	// Needle triangles (a millionth of the average area) are left out of the
	// energy: their Jacobian is numerically degenerate, and one of them would
	// make the whole chart's energy infinite.
	if len(faces) > 0 {
		mean := c.total / f64(len(faces))
		for t in 0 ..< len(faces) do if c.area[t] > 0 && c.area[t] < 1e-6 * mean { c.total -= c.area[t]; c.area[t] = 0 }
	}
	return
}

@(private = "file")
jacobian :: proc(c: Slim_Chart, uv: [][2]f64, t: int) -> matrix[2, 2]f64 {
	J: matrix[2, 2]f64
	for k in 0 ..< 3 {
		p := uv[c.tris[t][k]]
		g := c.grad[t][k]
		for a in 0 ..< 2 do for b in 0 ..< 2 do J[a, b] += p[a] * g[b]
	}
	return J
}

// Eigen-decomposition of J J^T: U (columns) and the singular values of J.
@(private = "file")
svd_left :: proc(J: matrix[2, 2]f64) -> (u1, u2: [2]f64, s1, s2: f64) {
	S := J * linalg.transpose(J)
	p, q, r := S[0, 0], S[0, 1], S[1, 1]
	mean := (p + r) / 2
	d := math.sqrt(((p - r) / 2) * ((p - r) / 2) + q * q)
	l1, l2 := mean + d, max(mean - d, 0)
	if abs(q) > 1e-30 * max(abs(p), abs(r), 1e-300) {
		u1 = linalg.normalize([2]f64{l1 - r, q})
	} else {
		u1 = p >= r ? [2]f64{1, 0} : [2]f64{0, 1}
	}
	u2 = {-u1.y, u1.x}
	return u1, u2, math.sqrt(l1), math.sqrt(l2)
}

// Symmetric Dirichlet energy, normalised (1 = isometric); +inf if any
// triangle is flipped or collapsed.
@(private = "file")
energy :: proc(c: Slim_Chart, uv: [][2]f64) -> f64 {
	e: f64
	for t in 0 ..< len(c.tris) {
		if c.area[t] == 0 do continue
		J := jacobian(c, uv, t)
		det := J[0, 0] * J[1, 1] - J[0, 1] * J[1, 0]
		if det <= 0 do return math.inf_f64(1)
		fro := J[0, 0] * J[0, 0] + J[0, 1] * J[0, 1] + J[1, 0] * J[1, 0] + J[1, 1] * J[1, 1]
		// |J^-1|_F^2 = |J|_F^2 / det^2 for 2x2.
		e += c.area[t] * (fro + fro / (det * det))
	}
	return e / (4 * c.total)
}

@(private = "file")
signed_area :: proc(a, b, c: [2]f64) -> f64 {
	return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
}

// Largest step along d before some triangle's signed area reaches zero.
@(private = "file")
max_step :: proc(c: Slim_Chart, uv, d: [][2]f64) -> f64 {
	step := math.inf_f64(1)
	for t in 0 ..< len(c.tris) {
		if c.area[t] == 0 do continue
		i0, i1, i2 := c.tris[t][0], c.tris[t][1], c.tris[t][2]
		e1, e2 := uv[i1] - uv[i0], uv[i2] - uv[i0]
		f1, f2 := d[i1] - d[i0], d[i2] - d[i0]
		cross :: proc(a, b: [2]f64) -> f64 { return a.x * b.y - a.y * b.x }
		qa := cross(f1, f2)
		qb := cross(e1, f2) + cross(f1, e2)
		qc := cross(e1, e2)
		// Smallest positive root of qa s^2 + qb s + qc = 0 (qc > 0 now).
		root := math.inf_f64(1)
		if abs(qa) < 1e-30 * max(abs(qb), abs(qc)) {
			if qb < 0 do root = -qc / qb
		} else {
			disc := qb * qb - 4 * qa * qc
			if disc >= 0 {
				sq := math.sqrt(disc)
				// Numerically stable pair of roots.
				q := -0.5 * (qb + math.copy_sign(sq, qb))
				r1, r2 := q / qa, q != 0 ? qc / q : math.inf_f64(1)
				if r1 > 0 do root = min(root, r1)
				if r2 > 0 do root = min(root, r2)
			}
		}
		step = min(step, root)
	}
	return step
}

// Tutte embedding: the longest boundary loop on a circle (by arc length),
// every other vertex at the average of its neighbours. No flips on a disk.
@(private = "file")
tutte :: proc(c: Slim_Chart, m: Mesh, verts: []u32) -> (uv: [][2]f64, ok: bool) {
	n := c.n
	// Boundary half-edges and loops.
	half := make(map[[2]i32]bool, len(c.tris) * 3, context.temp_allocator)
	for t in c.tris do for k in 0 ..< 3 do half[{t[k], t[(k + 1) % 3]}] = true
	next := make(map[i32]i32, context.temp_allocator)
	starts := make([dynamic]i32, context.temp_allocator) // boundary vertices in face order (deterministic)
	for t in c.tris do for k in 0 ..< 3 {
		a, b := t[k], t[(k + 1) % 3]
		if !({b, a} in half) { next[a] = b; append(&starts, a) }
	}
	if len(next) == 0 do return
	visited := make(map[i32]bool, context.temp_allocator)
	best: [dynamic]i32
	best_len := -1.0
	for start in starts {
		if start in visited do continue
		loop := make([dynamic]i32, context.temp_allocator)
		length := 0.0
		v := start
		for _ in 0 ..< len(next) + 1 {
			if v in visited do break
			visited[v] = true
			append(&loop, v)
			w, has := next[v]
			if !has do break
			pa, pb := m.positions[verts[v]], m.positions[verts[w]]
			length += f64(linalg.length(pa - pb))
			v = w
		}
		if length > best_len { best_len, best = length, loop }
	}
	if len(best) < 3 do return
	uv = make([][2]f64, n, context.temp_allocator)
	fixed := make([]bool, n, context.temp_allocator)
	acc := 0.0
	for i in 0 ..< len(best) {
		a := 2 * math.PI * acc / best_len
		uv[best[i]] = {math.cos(a), math.sin(a)}
		fixed[best[i]] = true
		pa, pb := m.positions[verts[best[i]]], m.positions[verts[best[(i + 1) % len(best)]]]
		acc += f64(linalg.length(pa - pb))
	}
	// Uniform Laplacian on the free vertices (one system for u and v).
	free := make([]i32, n, context.temp_allocator)
	nf: i32 = 0
	for i in 0 ..< n { free[i] = fixed[i] ? -1 : nf; if !fixed[i] do nf += 1 }
	if nf == 0 do return uv, true
	// Each edge once, in triangle order (not map order: sums must add up in
	// the same order every run).
	edges := make(map[[2]i32]bool, context.temp_allocator)
	trip := make([dynamic]Triplet, context.temp_allocator)
	rhs := make([][2]f64, nf, context.temp_allocator)
	for t in c.tris do for k in 0 ..< 3 {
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
	if !cholesky_factor(&ch, sa.matrix_) do return
	col := make([]f64, nf, context.temp_allocator)
	for k in 0 ..< 2 {
		for i in 0 ..< int(nf) do col[i] = rhs[i][k]
		cholesky_solve(&ch, col, col)
		for i in 0 ..< n do if free[i] >= 0 do uv[i][k] = col[free[i]]
	}
	return uv, true
}

// Orients a flip-free map consistently (mirrors it if every triangle is
// negative) and scales it to the chart's 3D area. False if it has flips.
@(private = "file")
prepare_init :: proc(c: Slim_Chart, uv: [][2]f64) -> bool {
	pos, neg := 0, 0
	area_uv := 0.0
	for t in 0 ..< len(c.tris) {
		if c.area[t] == 0 do continue
		s := signed_area(uv[c.tris[t][0]], uv[c.tris[t][1]], uv[c.tris[t][2]])
		if s > 0 do pos += 1
		else do neg += 1
		area_uv += abs(s) / 2
	}
	if pos > 0 && neg > 0 do return false
	if neg > 0 do for &p in uv do p.y = -p.y
	if area_uv <= 0 do return false
	s := math.sqrt(c.total / area_uv)
	for &p in uv do p *= s
	return true
}

// Flattens one chart with SLIM. `init` may hold a starting map (e.g. from
// LSCM, same vertex order as `verts`); if it has flips, Tutte is used.
// `fixed` (per vertex and coordinate, u0 v0 u1 v1 ..., may be nil): those
// coordinates keep their value in `init` (up to the uniform scale to the
// chart's area), so a vertex may slide along a line; `init` must then be
// free of flips (no Tutte fallback). Used by straighten.odin.
slim_flatten :: proc(m: Mesh, verts: []u32, faces: []i32, init: [][2]f32, max_iterations := 30, tolerance := 1e-3, fixed: []bool = nil) -> (uvs: [][2]f32, stats: Slim_Stats, ok: bool) {
	c := build_chart(m, verts, faces)
	n := c.n
	if n < 3 || c.total <= 0 do return

	uv := make([][2]f64, n, context.temp_allocator)
	started := false
	if len(init) == n {
		for p, i in init do uv[i] = {f64(p.x), f64(p.y)}
		started = prepare_init(c, uv)
		stats.init = .Lscm
	}
	if !started && fixed != nil do return
	if !started {
		t, tok := tutte(c, m, verts)
		if !tok do return
		copy(uv, t)
		if !prepare_init(c, uv) do return
		stats.init = .Tutte
	}
	e := energy(c, uv)
	if math.is_inf(e) do return
	stats.energy_start = e

	// The global step's matrix: per triangle a 6x6 block over (u, v) of its
	// corners. The pattern is the same every iteration, so it is analysed once.
	nt := len(c.tris)
	trip := make([]Triplet, nt * 21 + 2 * n, context.temp_allocator)
	fill_pattern :: proc(c: Slim_Chart, trip: []Triplet, n: int) {
		k := 0
		for t in 0 ..< len(c.tris) {
			for i in 0 ..< 6 do for j in i ..< 6 {
				a := 2 * c.tris[t][i / 2] + i32(i % 2)
				b := 2 * c.tris[t][j / 2] + i32(j % 2)
				trip[k] = {a, b, 0}
				k += 1
			}
		}
		for d in 0 ..< 2 * n { trip[k] = {i32(d), i32(d), 0}; k += 1 }
	}
	fill_pattern(c, trip, n)
	sa := sparse_assemble(2 * n, trip)
	defer sparse_assembly_destroy(&sa)
	ch := cholesky_analyze(sa.matrix_, block = 2) // u and v of each vertex together
	defer cholesky_destroy(&ch)

	rhs := make([]f64, 2 * n, context.temp_allocator)
	x := make([]f64, 2 * n, context.temp_allocator)
	dir := make([][2]f64, n, context.temp_allocator)
	trial := make([][2]f64, n, context.temp_allocator)
	// A tiny pull towards the current map fixes the free translation.
	PROX :: 1e-8
	// Fixed vertices: held by a stiff spring in the solve, then not moved at all.
	FIXED_WEIGHT :: 1e6

	for it in 0 ..< max_iterations {
		for &r in rhs do r = 0
		k := 0
		for t in 0 ..< nt {
			block: [6][6]f64
			b6: [6]f64
			if c.area[t] > 0 {
				J := jacobian(c, uv, t)
				u1, u2, s1, s2 := svd_left(J)
				w :: proc(s: f64) -> f64 {
					if abs(s - 1) < 1e-8 do return 2 // limit of the formula at s = 1
					return math.sqrt((s - 1 / (s * s * s)) / (s - 1))
				}
				w1, w2 := w(s1), w(s2)
				U := matrix[2, 2]f64{u1.x, u2.x, u1.y, u2.y}
				W := U * matrix[2, 2]f64{w1, 0, 0, w2} * linalg.transpose(U)
				// R = (J J^T)^(-1/2) J: the rotation closest to J.
				R := U * matrix[2, 2]f64{1 / s1, 0, 0, 1 / s2} * linalg.transpose(U) * J
				WR := W * R
				// Four residual rows (a, b): sum_c W[a,c] (grad u_c)_b - (W R)[a,b].
				for a in 0 ..< 2 do for b in 0 ..< 2 {
					coef: [6]f64
					for corner in 0 ..< 3 do for comp in 0 ..< 2 {
						coef[2 * corner + comp] = W[a, comp] * c.grad[t][corner][b]
					}
					for i in 0 ..< 6 {
						for j in i ..< 6 do block[i][j] += c.area[t] * coef[i] * coef[j]
						b6[i] += c.area[t] * coef[i] * WR[a, b]
					}
				}
			}
			for i in 0 ..< 6 {
				for j in i ..< 6 {
					trip[k].value = block[i][j]
					k += 1
				}
				rhs[2 * c.tris[t][i / 2] + i32(i % 2)] += b6[i]
			}
		}
		for d in 0 ..< 2 * n {
			w := fixed != nil && fixed[d] ? FIXED_WEIGHT : PROX
			trip[k].value = w
			rhs[d] += w * uv[d / 2][d % 2]
			k += 1
		}
		sparse_refill(&sa, trip)
		if !cholesky_factor(&ch, sa.matrix_) do break
		cholesky_solve(&ch, rhs, x)
		for i in 0 ..< n do dir[i] = {x[2 * i], x[2 * i + 1]} - uv[i]
		if fixed != nil do for i in 0 ..< n do for k in 0 ..< 2 do if fixed[2 * i + k] do dir[i][k] = 0

		// Line search: stop short of the first flip, then halve until better.
		step := min(1.0, 0.9 * max_step(c, uv, dir))
		improved := false
		e_new := e
		for _ in 0 ..< 40 {
			for i in 0 ..< n do trial[i] = uv[i] + step * dir[i]
			e_new = energy(c, trial)
			if e_new < e { improved = true; break }
			step /= 2
		}
		if !improved do break
		copy(uv, trial)
		stats.iterations = it + 1
		// Most of the gain comes in the first step or two; stop when a step
		// improves by less than `tolerance` (relative).
		converged := (e - e_new) < tolerance * e
		e = e_new
		if converged do break
	}
	// Same texel density for every chart: scale to the chart's 3D area (SLIM's
	// own optimum can be a little larger or smaller on curved charts).
	{
		area_uv := 0.0
		for t in 0 ..< len(c.tris) do if c.area[t] > 0 do area_uv += abs(signed_area(uv[c.tris[t][0]], uv[c.tris[t][1]], uv[c.tris[t][2]])) / 2
		if area_uv > 0 {
			s := math.sqrt(c.total / area_uv)
			for &p in uv do p *= s
		}
	}
	stats.energy_end = e
	uvs = make([][2]f32, n)
	for p, i in uv do uvs[i] = {f32(p.x), f32(p.y)}
	return uvs, stats, true
}
