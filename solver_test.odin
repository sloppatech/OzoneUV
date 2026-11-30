package ozone

// Tests and benchmark for the sparse solver (sparse.odin, ordering.odin,
// cholesky.odin, cg.odin). Run by --selftest and --bench-solver.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

// Triplets of (graph Laplacian of a w x h grid) + shift * I.
@(private = "file")
grid_triplets :: proc(w, h: int, shift: f64, offset := 0, allocator := context.allocator) -> [dynamic]Triplet {
	t := make([dynamic]Triplet, allocator)
	id :: proc(x, y, w, offset: int) -> i32 { return i32(offset + y * w + x) }
	for y in 0 ..< h do for x in 0 ..< w {
		i := id(x, y, w, offset)
		append(&t, Triplet{i, i, shift})
		for d in ([2][2]int{{1, 0}, {0, 1}}) {
			nx, ny := x + d[0], y + d[1]
			if nx >= w || ny >= h do continue
			j := id(nx, ny, w, offset)
			append(&t, Triplet{i, i, 1}, Triplet{j, j, 1}, Triplet{i, j, -1})
		}
	}
	return t
}

// Triplets of (graph Laplacian of a mesh) + shift * I, one row per vertex.
mesh_laplacian_triplets :: proc(m: Mesh, shift: f64, allocator := context.allocator) -> [dynamic]Triplet {
	t := make([dynamic]Triplet, allocator)
	for v in 0 ..< len(m.positions) do append(&t, Triplet{i32(v), i32(v), shift})
	for tri in 0 ..< triangle_count(m) do for k in 0 ..< 3 {
		a, b := i32(m.indices[3 * tri + k]), i32(m.indices[3 * tri + (k + 1) % 3])
		// Each interior edge is seen twice (once per triangle): half weight each.
		append(&t, Triplet{a, a, 0.5}, Triplet{b, b, 0.5}, Triplet{a, b, -0.5})
	}
	return t
}

@(private = "file")
relative_residual :: proc(a: Sym_Matrix, x, b: []f64) -> f64 {
	ax := make([]f64, len(x), context.temp_allocator)
	sym_mul(a, x, ax)
	num, den: f64
	for i in 0 ..< len(b) { num += (ax[i] - b[i]) * (ax[i] - b[i]); den += b[i] * b[i] }
	return math.sqrt(num / max(den, 1e-300))
}

solver_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("sparse solver")
	r := rand.create(1234)
	context.random_generator = rand.default_random_generator(&r)

	// 1. Small random SPD matrix against dense Gaussian elimination.
	{
		n := 40
		trip := make([dynamic]Triplet, context.temp_allocator)
		dense := make([]f64, n * n, context.temp_allocator)
		for _ in 0 ..< 120 {
			i, j := i32(rand.int_max(n)), i32(rand.int_max(n))
			if i == j do continue
			v := rand.float64_range(0.1, 1)
			// v (e_i - e_j)(e_i - e_j)^T: keeps the sum positive semi-definite.
			// Lower-side entries are given on purpose: they must fold upwards.
			append(&trip, Triplet{i, i, v}, Triplet{j, j, v}, Triplet{j, i, -v})
			dense[int(i) * n + int(i)] += v; dense[int(j) * n + int(j)] += v
			dense[int(i) * n + int(j)] -= v; dense[int(j) * n + int(i)] -= v
		}
		for i in 0 ..< n { append(&trip, Triplet{i32(i), i32(i), 0.5}); dense[i * n + i] += 0.5 }
		sa := sparse_assemble(n, trip[:])
		defer sparse_assembly_destroy(&sa)
		b := make([]f64, n, context.temp_allocator)
		for &v in b do v = rand.float64_range(-1, 1)
		ch := cholesky_analyze(sa.matrix_)
		defer cholesky_destroy(&ch)
		ok := cholesky_factor(&ch, sa.matrix_)
		x := make([]f64, n, context.temp_allocator)
		cholesky_solve(&ch, b, x)
		// Dense solve with partial pivoting.
		m := make([]f64, n * (n + 1), context.temp_allocator)
		for i in 0 ..< n { for j in 0 ..< n do m[i * (n + 1) + j] = dense[i * n + j]; m[i * (n + 1) + n] = b[i] }
		for col in 0 ..< n {
			piv := col
			for row in col + 1 ..< n do if abs(m[row * (n + 1) + col]) > abs(m[piv * (n + 1) + col]) do piv = row
			for k in 0 ..= n do m[col * (n + 1) + k], m[piv * (n + 1) + k] = m[piv * (n + 1) + k], m[col * (n + 1) + k]
			for row in 0 ..< n {
				if row == col do continue
				f := m[row * (n + 1) + col] / m[col * (n + 1) + col]
				for k in col ..= n do m[row * (n + 1) + k] -= f * m[col * (n + 1) + k]
			}
		}
		worst: f64
		for i in 0 ..< n do worst = max(worst, abs(x[i] - m[i * (n + 1) + n] / m[i * (n + 1) + i]))
		check(failures, ok && worst < 1e-10, "random 40x40 matches dense elimination (max diff %.1e)", worst)
		check(failures, cholesky_positive_pivots(ch) == n, "positive definite: %d/%d positive pivots", cholesky_positive_pivots(ch), n)
	}

	// 2. Grid Laplacian: accuracy, fill with and without ordering, refactor.
	{
		w := 120
		n := w * w
		trip := grid_triplets(w, w, 0.01, 0, context.temp_allocator)
		sa := sparse_assemble(n, trip[:])
		defer sparse_assembly_destroy(&sa)
		x_true := make([]f64, n, context.temp_allocator)
		for &v in x_true do v = rand.float64_range(-1, 1)
		b := make([]f64, n, context.temp_allocator)
		sym_mul(sa.matrix_, x_true, b)

		ch := cholesky_analyze(sa.matrix_)
		defer cholesky_destroy(&ch)
		ok := cholesky_factor(&ch, sa.matrix_)
		x := make([]f64, n, context.temp_allocator)
		cholesky_solve(&ch, b, x)
		err: f64
		for i in 0 ..< n do err = max(err, abs(x[i] - x_true[i]))
		res := relative_residual(sa.matrix_, x, b)
		check(failures, ok && res < 1e-12 && err < 1e-8, "grid %dx%d: residual %.1e, max error %.1e", w, w, res, err)

		nat := cholesky_analyze(sa.matrix_, reorder = false)
		defer cholesky_destroy(&nat)
		check(failures, cholesky_nnz(ch) * 2 < cholesky_nnz(nat), "ordering cuts fill: %d vs %d entries in L without it", cholesky_nnz(ch), cholesky_nnz(nat))

		// Same pattern, new values: refactor only.
		for &t in trip do t.value *= 3
		sparse_refill(&sa, trip[:])
		ok = cholesky_factor(&ch, sa.matrix_)
		cholesky_solve(&ch, b, x)
		err = 0
		for i in 0 ..< n do err = max(err, abs(x[i] * 3 - x_true[i]))
		check(failures, ok && err < 1e-8, "refactor with new values (max error %.1e)", err)

		// Conjugate gradients agrees.
		xc := make([]f64, n, context.temp_allocator)
		its, cres := pcg_solve(sa.matrix_, b, xc, 1e-12)
		diff: f64
		for i in 0 ..< n do diff = max(diff, abs(xc[i] - x[i]))
		check(failures, cres < 1e-12 && diff < 1e-6, "PCG agrees after %d iterations (max diff %.1e)", its, diff)
	}

	// 3. Two disconnected grids in one matrix.
	{
		trip := grid_triplets(30, 20, 0.1, 0, context.temp_allocator)
		more := grid_triplets(25, 25, 0.1, 600, context.temp_allocator)
		append(&trip, ..more[:])
		n := 600 + 625
		sa := sparse_assemble(n, trip[:])
		defer sparse_assembly_destroy(&sa)
		b := make([]f64, n, context.temp_allocator)
		for &v in b do v = rand.float64_range(-1, 1)
		ch := cholesky_analyze(sa.matrix_)
		defer cholesky_destroy(&ch)
		ok := cholesky_factor(&ch, sa.matrix_)
		x := make([]f64, n, context.temp_allocator)
		cholesky_solve(&ch, b, x)
		perm_ok := true
		seen := make([]bool, n, context.temp_allocator)
		for p in ch.order.perm { if seen[p] do perm_ok = false; seen[p] = true }
		check(failures, ok && perm_ok && relative_residual(sa.matrix_, x, b) < 1e-12, "disconnected parts: valid ordering, residual %.1e", relative_residual(sa.matrix_, x, b))
	}

	// 5. Big systems (supernodal.odin): same answer as the up-looking factor,
	//    and the same bits with one thread or several.
	{
		w := 160
		n := w * w
		trip := grid_triplets(w, w, 0.01, 0, context.temp_allocator)
		sa := sparse_assemble(n, trip[:])
		defer sparse_assembly_destroy(&sa)
		b := make([]f64, n, context.temp_allocator)
		for &v in b do v = rand.float64_range(-1, 1)
		xs := make([][]f64, 3, context.temp_allocator)
		for threads, k in ([3]int{1, 4, 0}) {
			solver_set_threads(threads)
			ch := cholesky_analyze(sa.matrix_)
			ok := ch.sn != nil && cholesky_factor(&ch, sa.matrix_)
			xs[k] = make([]f64, n, context.temp_allocator)
			cholesky_solve(&ch, b, xs[k])
			check(failures, ok && relative_residual(sa.matrix_, xs[k], b) < 1e-12, "supernodal, %d thread(s): residual %.1e", threads, relative_residual(sa.matrix_, xs[k], b))
			cholesky_destroy(&ch)
		}
		solver_set_threads(0)
		same := true
		for i in 0 ..< n do if transmute(u64)xs[0][i] != transmute(u64)xs[1][i] do same = false
		check(failures, same, "supernodal: identical bits with 1 and 4 threads")
		nat := cholesky_analyze(sa.matrix_, reorder = false) // up-looking, natural order
		defer cholesky_destroy(&nat)
		cholesky_factor(&nat, sa.matrix_)
		xn := make([]f64, n, context.temp_allocator)
		cholesky_solve(&nat, b, xn)
		diff: f64
		for i in 0 ..< n do diff = max(diff, abs(xn[i] - xs[0][i]))
		check(failures, diff < 1e-9, "supernodal agrees with up-looking (max diff %.1e)", diff)
	}

	// 4. A singular matrix is reported, not silently solved.
	{
		zero := make([dynamic]Triplet, context.temp_allocator)
		append(&zero, Triplet{0, 0, 1}, Triplet{1, 1, 0}, Triplet{0, 1, 0})
		z := sparse_assemble(2, zero[:])
		defer sparse_assembly_destroy(&z)
		ch := cholesky_analyze(z.matrix_)
		defer cholesky_destroy(&ch)
		check(failures, !cholesky_factor(&ch, z.matrix_), "zero pivot reported")
	}
}

// --bench-solver: timings on mesh Laplacians of growing size.
bench_solver :: proc() {
	// SLIM's systems: two unknowns per vertex, coupled (Laplacian kron [1 .3; .3 1]).
	fmt.println("2x2 blocks per vertex, as in SLIM (block ordering); factor = mean of 10")
	fmt.println("vertices   unknowns   analyze ms   factor ms   solve ms   nnz(L)")
	for n in ([]int{30, 50, 80}) {
		m := make_test_sphere(n)
		defer mesh_destroy(&m)
		lt := mesh_laplacian_triplets(m, 1e-3)
		defer delete(lt)
		trip := make([dynamic]Triplet)
		defer delete(trip)
		for t in lt {
			append(&trip, Triplet{2 * t.row, 2 * t.col, t.value}, Triplet{2 * t.row + 1, 2 * t.col + 1, t.value})
			append(&trip, Triplet{2 * t.row, 2 * t.col + 1, 0.3 * t.value})
			if t.row != t.col do append(&trip, Triplet{2 * t.row + 1, 2 * t.col, 0.3 * t.value})
		}
		nu := 2 * len(m.positions)
		sa := sparse_assemble(nu, trip[:])
		defer sparse_assembly_destroy(&sa)
		t0 := time.tick_now()
		ch := cholesky_analyze(sa.matrix_, block = 2)
		defer cholesky_destroy(&ch)
		an := time.duration_milliseconds(time.tick_since(t0))
		t1 := time.tick_now()
		for _ in 0 ..< 10 do cholesky_factor(&ch, sa.matrix_)
		fa := time.duration_milliseconds(time.tick_since(t1)) / 10
		b := make([]f64, nu); defer delete(b)
		for &v, i in b do v = math.sin(f64(i))
		t2 := time.tick_now()
		cholesky_solve(&ch, b, b)
		so := time.duration_milliseconds(time.tick_since(t2))
		fmt.printfln("%8d %10d %12.1f %11.1f %10.2f %9d", len(m.positions), nu, an, fa, so, cholesky_nnz(ch))
		if ch.sn != nil {
			flops: f64
			small := 0
			for s in 0 ..< ch.sn.ns {
				w := f64(ch.sn.first[s + 1] - ch.sn.first[s])
				mm := f64(ch.sn.rptr[s + 1] - ch.sn.rptr[s])
				if w < 8 do small += 1
				for t in 0 ..< int(w) do flops += (mm - f64(t)) * (mm - f64(t))
			}
			fmt.printfln("    %d supernodes (%d under 8 columns), %.2f Gflop, %.2f Gflop/s", ch.sn.ns, small, flops / 1e9, flops / 1e9 / (fa / 1000))
		}
	}
	fmt.println("mesh graph Laplacian + 1e-3 I on cube-spheres (rows = vertices)")
	fmt.println("vertices   order ms   symbolic ms   factor ms   solve ms   nnz(L)/nnz(A)   residual   natural-order factor ms")
	for n in ([]int{20, 40, 80, 130, 200}) {
		m := make_test_sphere(n)
		defer mesh_destroy(&m)
		trip := mesh_laplacian_triplets(m, 1e-3)
		defer delete(trip)
		sa := sparse_assemble(len(m.positions), trip[:])
		defer sparse_assembly_destroy(&sa)
		nv := len(m.positions)
		b := make([]f64, nv); defer delete(b)
		for &v, i in b do v = math.sin(f64(i))
		x := make([]f64, nv); defer delete(x)

		t0 := time.tick_now()
		g := graph_from_sym(sa.matrix_)
		o := nested_dissection(g)
		order_ms := time.duration_milliseconds(time.tick_since(t0))
		graph_destroy(&g)
		ordering_destroy(&o)
		t1 := time.tick_now()
		ch := cholesky_analyze(sa.matrix_)
		defer cholesky_destroy(&ch)
		sym_ms := time.duration_milliseconds(time.tick_since(t1)) - order_ms
		t2 := time.tick_now()
		cholesky_factor(&ch, sa.matrix_)
		fac_ms := time.duration_milliseconds(time.tick_since(t2))
		t3 := time.tick_now()
		cholesky_solve(&ch, b, x)
		sol_ms := time.duration_milliseconds(time.tick_since(t3))
		res := relative_residual(sa.matrix_, x, b)
		nat_ms := -1.0
		if nv <= 40_000 {
			nat := cholesky_analyze(sa.matrix_, reorder = false)
			t4 := time.tick_now()
			cholesky_factor(&nat, sa.matrix_)
			nat_ms = time.duration_milliseconds(time.tick_since(t4))
			cholesky_destroy(&nat)
		}
		// Odin's fmt pads numbers with zeros, so pad the text by hand.
		cols := []string{
			fmt.tprintf("%d", nv), fmt.tprintf("%.1f", order_ms), fmt.tprintf("%.1f", max(sym_ms, 0)), fmt.tprintf("%.1f", fac_ms),
			fmt.tprintf("%.2f", sol_ms), fmt.tprintf("%.1f", f64(cholesky_nnz(ch) + nv) / f64(sym_nnz(sa.matrix_))),
			fmt.tprintf("%.1e", res), nat_ms < 0 ? "(skipped)" : fmt.tprintf("%.1f", nat_ms),
		}
		widths := []int{8, 11, 14, 12, 11, 16, 11, 0}
		for c, i in cols {
			for _ in len(c) ..< widths[i] do fmt.print(" ")
			fmt.print(c, " ")
		}
		fmt.println()
		free_all(context.temp_allocator)
	}
}

// LSCM on surfaces that can be flattened without any distortion: a planar
// patch and an open half-cylinder. Both must come out with stretch 1.
lscm_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("LSCM (own solver)")
	for kind in ([]string{"flat patch", "half cylinder"}) {
		m: Mesh
		defer mesh_destroy(&m)
		W, H := 40, 25
		for j in 0 ..= H do for i in 0 ..= W {
			u, v := f32(i) / f32(W), f32(j) / f32(H)
			// A little jitter so the triangles are not all alike.
			jit := 0.15 * math.sin(f32(i * 7 + j * 13)) / f32(W)
			p: [3]f32
			if kind == "flat patch" {
				p = {u * 2 + jit, v * 1.2, 0}
			} else {
				a := (u + jit) * math.PI
				p = {math.cos(a), v * 1.5, math.sin(a)}
			}
			append(&m.positions, p)
		}
		for j in 0 ..< H do for i in 0 ..< W {
			a := u32(j * (W + 1) + i)
			b, c, d := a + 1, a + u32(W + 1), a + u32(W + 2)
			append(&m.indices, a, b, d, a, d, c)
		}
		compute_smooth_normals(&m)
		faces := make([]i32, triangle_count(m), context.temp_allocator)
		for &f, i in faces do f = i32(i)
		verts, uvs, ok := lscm_flatten(m, faces, context.temp_allocator)
		// Measure: build a result with these UVs.
		r: Unwrap_Result
		r.uvs = uvs
		r.uv_index = make([]u32, len(m.indices), context.temp_allocator)
		id := make(map[u32]u32, context.temp_allocator)
		for v, i in verts do id[v] = u32(i)
		for c in 0 ..< len(m.indices) do r.uv_index[c] = id[m.indices[c]]
		r.face_chart = make([]i32, len(faces), context.temp_allocator)
		r.chart_count = 1
		measure(m, &r)
		check(failures, ok && abs(r.stretch_l2 - 1) < 1e-3 && r.stretch_max < 1.01,
			"%s flattens without distortion: stretch %.5f, worst %.4f", kind, r.stretch_l2, r.stretch_max)
		delete(r.face_heat); delete(r.seams)
	}
}

// SLIM: from a bad start (Tutte, forced) to near-isometric on a flat patch,
// and lower distortion than LSCM on a hemisphere (which cannot be flattened
// without distortion), never flipping a triangle.
slim_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("SLIM (own solver)")
	stretch_of :: proc(m: Mesh, verts: []u32, uvs: [][2]f32) -> (l2, worst: f32, flipped: int) {
		r: Unwrap_Result
		r.uvs = uvs
		r.uv_index = make([]u32, len(m.indices), context.temp_allocator)
		id := make(map[u32]u32, context.temp_allocator)
		for v, i in verts do id[v] = u32(i)
		for c in 0 ..< len(m.indices) do r.uv_index[c] = id[m.indices[c]]
		r.face_chart = make([]i32, triangle_count(m), context.temp_allocator)
		r.chart_count = 1
		measure(m, &r)
		defer { delete(r.face_heat); delete(r.seams) }
		for t in 0 ..< triangle_count(m) {
			a, b, c := uvs[r.uv_index[3 * t]], uvs[r.uv_index[3 * t + 1]], uvs[r.uv_index[3 * t + 2]]
			if (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) <= 0 do flipped += 1
		}
		return r.stretch_l2, r.stretch_max, flipped
	}
	// Flat, slightly irregular patch, started from Tutte (a circle).
	{
		m: Mesh
		defer mesh_destroy(&m)
		W, H := 30, 12
		for j in 0 ..= H do for i in 0 ..= W {
			jit := 0.2 * math.sin(f32(i * 5 + j * 11)) / f32(W)
			append(&m.positions, [3]f32{f32(i) / f32(W) * 3 + jit, f32(j) / f32(H), 0})
		}
		for j in 0 ..< H do for i in 0 ..< W {
			a := u32(j * (W + 1) + i)
			append(&m.indices, a, a + 1, a + u32(W + 2), a, a + u32(W + 2), a + u32(W + 1))
		}
		compute_smooth_normals(&m)
		faces := make([]i32, triangle_count(m), context.temp_allocator)
		for &f, i in faces do f = i32(i)
		verts, _, _ := lscm_flatten(m, faces, context.temp_allocator)
		uvs, st, ok := slim_flatten(m, verts, faces, nil, 200, 1e-6)
		defer delete(uvs)
		l2, worst, flipped := stretch_of(m, verts, uvs)
		check(failures, ok && st.init == .Tutte && flipped == 0 && worst < 1.05,
			"flat patch from Tutte: energy %.3f -> %.4f in %d iterations, stretch %.4f, worst %.3f, %d flipped",
			st.energy_start, st.energy_end, st.iterations, l2, worst, flipped)
	}
	// Hemisphere: compare with LSCM.
	{
		s := make_test_sphere(16)
		defer mesh_destroy(&s)
		faces := make([dynamic]i32, context.temp_allocator)
		for t in 0 ..< triangle_count(s) {
			cz := s.positions[s.indices[3 * t]].z + s.positions[s.indices[3 * t + 1]].z + s.positions[s.indices[3 * t + 2]].z
			if cz > 0.15 do append(&faces, i32(t))
		}
		verts, luv, lok := lscm_flatten(s, faces[:], context.temp_allocator)
		uvs, st, ok := slim_flatten(s, verts, faces[:], luv)
		defer delete(uvs)
		// Measure on a mesh made of the hemisphere triangles only.
		h: Mesh
		defer mesh_destroy(&h)
		for p in s.positions do append(&h.positions, p)
		for t in faces do for k in 0 ..< 3 do append(&h.indices, s.indices[3 * int(t) + k])
		compute_smooth_normals(&h)
		l_l2, l_worst, l_flip := stretch_of(h, verts, luv)
		s_l2, s_worst, s_flip := stretch_of(h, verts, uvs)
		check(failures, lok && ok && s_flip == 0 && st.energy_end < st.energy_start && s_worst < l_worst,
			"hemisphere: energy %.4f (LSCM) -> %.4f (SLIM, %d iterations); worst stretch %.3f -> %.3f; flipped %d -> %d",
			st.energy_start, st.energy_end, st.iterations, l_worst, s_worst, l_flip, s_flip)
		_ = l_l2; _ = s_l2
	}
}

// OzoneUV's own cutting: the round-object rule (one seam, or two mirrored
// halves), clean charts on a cube, and no flipped triangles anywhere.
cut_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("own cutting (Seam search: OzoneUV)")
	flips :: proc(m: Mesh, r: Unwrap_Result) -> int {
		// Per chart, all triangles must turn the same way.
		sign := make(map[i32]int, context.temp_allocator)
		bad := 0
		for t in 0 ..< triangle_count(m) {
			a, b, c := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			s := (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
			if abs(s) < 1e-12 do continue
			d := s > 0 ? 1 : -1
			ch := r.face_chart[t]
			if prev, found := sign[ch]; found { if prev != d do bad += 1 } else do sign[ch] = d
		}
		return bad
	}
	sphere := make_test_sphere(20)
	defer mesh_destroy(&sphere)
	for q in ([]f32{0, 0.4, 1}) {
		p := DEFAULT_UNWRAP
		p.mode, p.quality, p.resolution = .Ozone, q, 1024
		r, err := unwrap(sphere, p)
		defer unwrap_result_destroy(&r)
		// One piece: a single slit, at most pole to pole (pi on the unit sphere).
		// Two pieces: mirrored halves meeting along a great circle (2 pi).
		want := r.chart_count == 1 ? math.PI : 2 * math.PI
		length := f64(r.seam_length)
		rule := (r.chart_count == 1 && length > 0.5 * want && length < 1.1 * want) || (r.chart_count == 2 && abs(length - want) < 0.1 * want)
		check(failures, err == "" && rule && flips(sphere, r) == 0,
			"sphere at quality %.1f: %d piece(s), seam %.2f (rule: <= %.2f for one piece, about %.2f for two halves), stretch %.3f, %d flipped",
			q, r.chart_count, r.seam_length, math.PI * 1.1, 2 * math.PI, r.stretch_l2, flips(sphere, r))
	}
	// Seam brush: a painted pole-to-pole seam is used as the one seam; a kept
	// cap gets no seam.
	{
		s := make_test_sphere(16)
		defer mesh_destroy(&s)
		b: Brush
		defer brush_destroy(&b)
		brush_prepare(&b, s)
		top, bottom: i32
		for p, i in s.positions {
			if p.y > s.positions[top].y do top = i32(i)
			if p.y < s.positions[bottom].y do bottom = i32(i)
		}
		marks := Seam_Marks{cut = make([]bool, len(s.indices)), keep = make([]bool, triangle_count(s)), version = 1}
		defer seam_marks_destroy(&marks)
		path := brush_path(&b, s, top, bottom)
		painted: f32
		for c in path { brush_set_cut(&b, &marks, c, true); painted += b.topo.length[c] }
		seam_set :: proc(r: Unwrap_Result) -> map[[2]u32]bool {
			set := make(map[[2]u32]bool, len(r.seams), context.temp_allocator)
			for e in r.seams do set[e] = true
			return set
		}
		edge_key :: proc(m: Mesh, c: int) -> [2]u32 {
			a, z := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
			return {min(a, z), max(a, z)}
		}
		p := DEFAULT_UNWRAP
		p.mode, p.quality, p.resolution = .Ozone, 0, 1024
		r, err := unwrap(s, p, &marks)
		defer unwrap_result_destroy(&r)
		set := seam_set(r)
		all_painted := len(path) > 0
		for c in path do if !(edge_key(s, int(c)) in set) do all_painted = false
		check(failures, err == "" && r.chart_count == 1 && all_painted && abs(r.seam_length - painted) < 0.05 * painted,
			"painted pole-to-pole seam: %d piece(s), painted seam kept %v, seam %.2f (painted %.2f)", r.chart_count, all_painted, r.seam_length, painted)

		// Keep a cap that the default equator would cross.
		marks2 := Seam_Marks{cut = make([]bool, len(s.indices)), keep = make([]bool, triangle_count(s)), version = 2}
		defer seam_marks_destroy(&marks2)
		for t in 0 ..< triangle_count(s) {
			cx := (s.positions[s.indices[3 * t]].x + s.positions[s.indices[3 * t + 1]].x + s.positions[s.indices[3 * t + 2]].x) / 3
			if cx > 0.5 do marks2.keep[t] = true
		}
		p.quality = 0.4
		r2, err2 := unwrap(s, p, &marks2)
		defer unwrap_result_destroy(&r2)
		set2 := seam_set(r2)
		touching := 0
		for c in 0 ..< len(s.indices) do if marks2.keep[c / 3] && edge_key(s, c) in set2 do touching += 1
		check(failures, err2 == "" && r2.chart_count == 2 && touching == 0,
			"kept cap: %d piece(s), %d seam edge(s) in the kept area", r2.chart_count, touching)
	}
	// Brush picking: a ray through the centre of the 3D view hits the sphere
	// at the point facing the camera, with Y or Z as up.
	for up in ([]Up_Axis{.Y, .Z}) {
		s := make_test_sphere(12)
		defer mesh_destroy(&s)
		app := App{mesh = s, has_mesh = true, center = {0, 0, 0}, radius = 2}
		app.params.up = up
		app.yaw, app.pitch, app.dist = 0.6, 0.35, 2.8
		b: Brush
		defer brush_destroy(&b)
		brush_prepare(&b, s)
		origin, dir := view_ray(&app, {0, 0, 800, 600}, {400, 300})
		_, point, _, ok := brush_pick(&b, s, origin, dir)
		want := linalg.normalize(origin) // the sphere point facing the eye
		check(failures, ok && linalg.length(point - want) < 0.05, "picking (up %v): hit %v, expected about %v", up, point, want)
	}

	cube := make_test_cube(6)
	defer mesh_destroy(&cube)
	{
		p := DEFAULT_UNWRAP
		p.mode = .Ozone
		r, err := unwrap(cube, p)
		defer unwrap_result_destroy(&r)
		check(failures, err == "" && r.chart_count == 6 && r.stretch_max < 1.05 && flips(cube, r) == 0,
			"cube: %d charts (its faces), worst stretch %.3f, %d flipped", r.chart_count, r.stretch_max, flips(cube, r))
	}
}

// Export round trips: write the unwrapped sphere as .glb, .gltf and .fbx,
// read it back (the .fbx through ufbx, an independent reader), and compare
// triangles, positions and UVs.
export_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("export round trips")
	s := make_test_sphere(8)
	defer mesh_destroy(&s)
	p := DEFAULT_UNWRAP
	p.resolution = 512
	r, err := unwrap(s, p)
	defer unwrap_result_destroy(&r)
	if err != "" { check(failures, false, "unwrap for export: %s", err); return }
	dir := os.temp_directory(context.temp_allocator) or_else "."
	for ext in ([]string{".glb", ".gltf", ".fbx"}) {
		path, _ := filepath.join({dir, strings.concatenate({"ozone_export_test", ext}, context.temp_allocator)}, context.temp_allocator)
		saved := save_mesh(path, s, r.uvs, r.uv_index)
		m2, loaded := mesh_load(path)
		defer mesh_destroy(&m2)
		os.remove(path)
		same := saved && loaded && triangle_count(m2) == triangle_count(s) && len(m2.uvs) == len(m2.indices)
		worst_pos, worst_uv: f32
		if same {
			// Corner c of triangle t should match (formats may reorder vertices,
			// not corners).
			for c in 0 ..< len(s.indices) {
				worst_pos = max(worst_pos, linalg.length(m2.positions[m2.indices[c]] - s.positions[s.indices[c]]))
				worst_uv = max(worst_uv, linalg.length(m2.uvs[c] - r.uvs[r.uv_index[c]]))
			}
		}
		check(failures, same && worst_pos < 1e-5 && worst_uv < 1e-5, "%s: saved %v, read back %v, %d triangles, max position error %.1e, max UV error %.1e",
			ext, saved, loaded, triangle_count(m2), worst_pos, worst_uv)
	}
}

// Collada: a Z-up file with a polylist and a node transform (translate,
// scale) must come back as the same triangles, transformed and turned Y up.
dae_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("Collada import")
	m := make_test_cube(2)
	defer mesh_destroy(&m)
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprint(&sb, `<?xml version="1.0"?><COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">`)
	fmt.sbprint(&sb, `<asset><up_axis>Z_UP</up_axis></asset><library_geometries><geometry id="g"><mesh>`)
	fmt.sbprintf(&sb, `<source id="pos"><float_array id="pa" count="%d">`, 3 * len(m.positions))
	for p in m.positions do fmt.sbprintf(&sb, "%.9g %.9g %.9g ", p.x, p.y, p.z)
	fmt.sbprintf(&sb, `</float_array><technique_common><accessor source="#pa" count="%d" stride="3"/></technique_common></source>`, len(m.positions))
	fmt.sbprint(&sb, `<vertices id="v"><input semantic="POSITION" source="#pos"/></vertices>`)
	fmt.sbprintf(&sb, `<polylist count="%d"><input semantic="VERTEX" source="#v" offset="0"/><vcount>`, triangle_count(m))
	for _ in 0 ..< triangle_count(m) do fmt.sbprint(&sb, "3 ")
	fmt.sbprint(&sb, `</vcount><p>`)
	for i in m.indices do fmt.sbprintf(&sb, "%d ", i)
	fmt.sbprint(&sb, `</p></polylist></mesh></geometry></library_geometries>`)
	fmt.sbprint(&sb, `<library_visual_scenes><visual_scene id="s"><node id="n"><translate>1 0 0</translate><scale>2 2 2</scale><instance_geometry url="#g"/></node></visual_scene></library_visual_scenes>`)
	fmt.sbprint(&sb, `<scene><instance_visual_scene url="#s"/></scene></COLLADA>`)
	path, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "ozone_test.dae"}, context.temp_allocator)
	_ = os.write_entire_file(path, transmute([]u8)strings.to_string(sb))
	m2, ok := mesh_load(path)
	defer mesh_destroy(&m2)
	os.remove(path)
	worst: f32
	same := ok && triangle_count(m2) == triangle_count(m)
	if same do for c in 0 ..< len(m.indices) {
		p := m.positions[m.indices[c]]
		want := [3]f32{2 * p.x + 1, 2 * p.z, -2 * p.y} // scale, translate, then Z up -> Y up
		worst = max(worst, linalg.length(m2.positions[m2.indices[c]] - want))
	}
	check(failures, same && worst < 1e-5, "Z-up polylist with translate + scale: %d triangles, max position error %.1e %s",
		triangle_count(m2), worst, ok ? "" : mesh_load_error)

	// Its base colour texture (Texture edges): material symbol -> bind_material ->
	// material -> effect -> diffuse texture -> sampler2D -> surface -> image. The
	// image names a folder that doesn't exist here; the file is found by name in
	// a "textures" folder next to the model.
	{
		dir, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "ozone_dae_tex"}, context.temp_allocator)
		tex_dir, _ := filepath.join({dir, "textures"}, context.temp_allocator)
		_ = os.make_directory_all(tex_dir)
		// A 2 x 2 BMP (24 bit, bottom-up rows padded to 4 bytes).
		bmp := [?]u8{
			'B', 'M', 70, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0,
			40, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 1, 0, 24, 0, 0, 0, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
			0, 0, 255, 0, 255, 0, 0, 0, 255, 0, 0, 255, 255, 255, 0, 0,
		}
		tex_path, _ := filepath.join({tex_dir, "ozone_dae_tex.bmp"}, context.temp_allocator)
		_ = os.write_entire_file(tex_path, bmp[:])
		doc := strings.to_string(sb)
		doc, _ = strings.replace(doc, `<polylist count=`, `<polylist material="sym" count=`, 1, context.temp_allocator)
		doc, _ = strings.replace(doc, `<instance_geometry url="#g"/>`, `<instance_geometry url="#g"><bind_material><technique_common><instance_material symbol="sym" target="#mat"/></technique_common></bind_material></instance_geometry>`, 1, context.temp_allocator)
		libs := `<library_images><image id="img"><init_from>file:///C:/somewhere/else/ozone_dae_tex.bmp</init_from></image></library_images>` +
			`<library_materials><material id="mat"><instance_effect url="#fx"/></material></library_materials>` +
			`<library_effects><effect id="fx"><profile_COMMON><newparam sid="surf"><surface type="2D"><init_from>img</init_from></surface></newparam>` +
			`<newparam sid="samp"><sampler2D><source>surf</source></sampler2D></newparam>` +
			`<technique sid="common"><lambert><diffuse><texture texture="samp" texcoord="uv"/></diffuse></lambert></technique></profile_COMMON></effect></library_effects>`
		doc, _ = strings.replace(doc, `<library_geometries>`, strings.concatenate({libs, `<library_geometries>`}, context.temp_allocator), 1, context.temp_allocator)
		dae, _ := filepath.join({dir, "ozone_test_tex.dae"}, context.temp_allocator)
		_ = os.write_entire_file(dae, transmute([]u8)doc)
		m3, ok3 := mesh_load(dae)
		defer mesh_destroy(&m3)
		textured := ok3 && len(m3.images) == 1 && m3.images[0].w == 2 && len(m3.face_material) == triangle_count(m3)
		if textured do for fm in m3.face_material do if fm != 0 do textured = false
		os.remove(dae); os.remove(tex_path); os.remove(tex_dir); os.remove(dir)
		check(failures, textured, "material -> effect -> sampler -> surface -> image: %d image(s), %dx%d, every triangle uses it %v %s",
			len(m3.images), len(m3.images) > 0 ? m3.images[0].w : 0, len(m3.images) > 0 ? m3.images[0].h : 0, textured, ok3 ? "" : mesh_load_error)
	}
}

// Converter plugins: a converters.ini line for a made-up extension runs an
// external command that writes the .glb OzoneUV then loads (here: a copy of a
// real .glb, through cmd), and a missing converter gives a clear message.
converter_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("converter plugins")
	dir := os.temp_directory(context.temp_allocator) or_else "."
	s := make_test_sphere(4)
	defer mesh_destroy(&s)
	ids := make([]u32, len(s.indices), context.temp_allocator)
	glb, _ := filepath.join({dir, "ozone_conv_source.testmesh"}, context.temp_allocator)
	_ = save_gltf(glb, s, {{0, 0}}, ids, binary = true)
	ini, _ := filepath.join({dir, "ozone_test_converters.ini"}, context.temp_allocator)
	when ODIN_OS == .Windows {
		COPY_CONVERTER :: "# test\n.testmesh = cmd /c copy /y \"{in}\" \"{out}\"\n"
	} else {
		COPY_CONVERTER :: "# test\n.testmesh = cp \"{in}\" \"{out}\"\n"
	}
	_ = os.write_entire_file(ini, transmute([]u8)string(COPY_CONVERTER))
	os.set_env("OZONE_CONVERTERS", ini)
	defer os.unset_env("OZONE_CONVERTERS")
	m, ok := mesh_load(glb)
	defer mesh_destroy(&m)
	check(failures, ok && triangle_count(m) == triangle_count(s), "converted .testmesh through converters.ini: %d triangles %s", triangle_count(m), ok ? "" : mesh_load_error)
	bogus, _ := filepath.join({dir, "ozone_conv.nosuchformat"}, context.temp_allocator)
	_, ok2 := mesh_load(bogus)
	check(failures, !ok2 && strings.contains(mesh_load_error, "no converter"), "unknown format reports: %s", mesh_load_error)
	os.remove(glb)
	os.remove(ini)
}

// OzoneUV's packer: charts inside the square, apart by the padding, all at
// one texel density; upright charts; a stable layout after painting a seam.
packer_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("own packer")
	cube := make_test_cube(6)
	defer mesh_destroy(&cube)
	p := DEFAULT_UNWRAP
	p.mode, p.packer, p.resolution, p.padding = .Ozone, .Ozone, 512, 4

	// UV direction of the model's up on triangle t: J * up.
	up_in_uv :: proc(m: Mesh, r: Unwrap_Result, t: int) -> [2]f64 {
		p0 := linalg.array_cast(m.positions[m.indices[3 * t]], f64)
		e1 := linalg.array_cast(m.positions[m.indices[3 * t + 1]], f64) - p0
		e2 := linalg.array_cast(m.positions[m.indices[3 * t + 2]], f64) - p0
		q0 := linalg.array_cast(r.uvs[r.uv_index[3 * t]], f64)
		f1 := linalg.array_cast(r.uvs[r.uv_index[3 * t + 1]], f64) - q0
		f2 := linalg.array_cast(r.uvs[r.uv_index[3 * t + 2]], f64) - q0
		a, b, d := linalg.dot(e1, e1), linalg.dot(e1, e2), linalg.dot(e2, e2)
		det := a * d - b * b
		r1, r2 := e1.y, e2.y
		return f1 * ((d * r1 - b * r2) / det) + f2 * ((a * r2 - b * r1) / det)
	}

	{
		r, err := unwrap(cube, p)
		defer unwrap_result_destroy(&r)
		inside := true
		for uv in r.uvs do if uv.x < 0 || uv.y < 0 || uv.x > 1 || uv.y > 1 do inside = false
		// Texel density: UV area per 3D area, the same for every chart.
		a3 := make([]f64, r.chart_count, context.temp_allocator)
		auv := make([]f64, r.chart_count, context.temp_allocator)
		for t in 0 ..< triangle_count(cube) {
			ch := r.face_chart[t]
			p0, p1, p2 := cube.positions[cube.indices[3 * t]], cube.positions[cube.indices[3 * t + 1]], cube.positions[cube.indices[3 * t + 2]]
			q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			a3[ch] += f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
			auv[ch] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		}
		lo, hi := max(f64), 0.0
		for ch in 0 ..< r.chart_count do if a3[ch] > 0 { d := math.sqrt(auv[ch] / a3[ch]); lo = min(lo, d); hi = max(hi, d) }
		// Overlap and padding: owner chart per texel (triangle centres sampled
		// finely); no texel of another chart within padding - 1 texels.
		res := p.resolution
		owner := make([]i32, res * res, context.temp_allocator)
		for &o in owner do o = -1
		clash := 0
		for t in 0 ..< triangle_count(cube) {
			q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			STEPS :: 24
			for i in 0 ..= STEPS do for j in 0 ..= STEPS - i {
				u, v := f32(i) / STEPS, f32(j) / STEPS
				q := q0 + (q1 - q0) * u + (q2 - q0) * v
				x, y := clamp(int(q.x * f32(res)), 0, res - 1), clamp(int(q.y * f32(res)), 0, res - 1)
				o := &owner[y * res + x]
				if o^ >= 0 && o^ != r.face_chart[t] do clash += 1
				o^ = r.face_chart[t]
			}
		}
		near := 0
		reach := p.padding - 1
		for y in 0 ..< res do for x in 0 ..< res {
			o := owner[y * res + x]
			if o < 0 do continue
			for dy in -reach ..= reach do for dx in -reach ..= reach {
				xx, yy := x + dx, y + dy
				if xx < 0 || yy < 0 || xx >= res || yy >= res do continue
				if w := owner[yy * res + xx]; w >= 0 && w != o do near += 1
			}
		}
		check(failures, err == "" && inside && hi / lo < 1.001 && clash == 0 && near == 0,
			"cube: inside 0..1 %v, texel density spread %.4f (1 = even), %d overlapping texels, %d texels closer than the padding, packed %.0f%%",
			inside, hi / lo, clash, near, r.utilization * 100)
	}
	{
		// Upright: on the four side faces, the model's up points to +V.
		q := p
		q.upright = true
		r, err := unwrap(cube, q)
		defer unwrap_result_destroy(&r)
		worst := 1.0
		for t in 0 ..< triangle_count(cube) {
			if abs(face_normal(cube, t).y) > 0.1 do continue
			d := linalg.normalize0(up_in_uv(cube, r, t))
			worst = min(worst, d.y)
		}
		check(failures, err == "" && worst > 0.999, "upright: the model's up points up in the UV map on every side face (worst cos %.4f)", worst)
	}
	{
		// Stable layout: paint a slit into the top face; the other five
		// charts keep their place exactly.
		cache: Atlas_Cache
		defer atlas_cache_destroy(&cache)
		marks := Seam_Marks{cut = make([]bool, len(cube.indices)), keep = make([]bool, triangle_count(cube)), version = 1}
		defer seam_marks_destroy(&marks)
		r1, err1 := unwrap_cached(&cache, cube, p, &marks)
		defer unwrap_result_destroy(&r1)
		for c in 0 ..< len(cube.indices) {
			a := cube.positions[cube.indices[c]]
			b := cube.positions[cube.indices[c - c % 3 + (c + 1) % 3]]
			if abs(a.y - 1) < 1e-5 && abs(b.y - 1) < 1e-5 && abs(a.x) < 1e-5 && abs(b.x) < 1e-5 && abs(a.z) < 0.7 && abs(b.z) < 0.7 do marks.cut[c] = true
		}
		marks.version = 2
		r2, err2 := unwrap_cached(&cache, cube, p, &marks)
		defer unwrap_result_destroy(&r2)
		moved := 0
		for c in 0 ..< len(cube.indices) {
			if face_normal(cube, c / 3).y > 0.9 do continue
			if r1.uvs[r1.uv_index[c]] != r2.uvs[r2.uv_index[c]] do moved += 1
		}
		check(failures, err1 == "" && err2 == "" && r2.kept_charts == 5 && moved == 0,
			"stable layout: after painting a seam on the top face, %d charts kept their place, %d corners elsewhere moved", r2.kept_charts, moved)
	}
}

// Box Cutter: a long strip next to a small square. With cuts the strip is
// split and the packing improves; every triangle keeps its shape (the same
// distortion), and nothing leaves the square.
boxcut_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("cuts to pack tighter (Box Cutter)")
	b: Builder
	defer delete(b.index)
	quad :: proc(b: ^Builder, x0, y0, x1, y1: f32) {
		p00, p10, p11, p01 := [3]f32{x0, y0, 0}, [3]f32{x1, y0, 0}, [3]f32{x1, y1, 0}, [3]f32{x0, y1, 0}
		for p in ([6][3]f32{p00, p10, p11, p00, p11, p01}) do append(&b.mesh.indices, builder_add(b, p))
	}
	for i in 0 ..< 40 do for j in 0 ..< 2 do quad(&b, f32(i) * 0.5, f32(j) * 0.25, f32(i + 1) * 0.5, f32(j + 1) * 0.25) // 20 x 0.5 strip
	for i in 0 ..< 4 do for j in 0 ..< 4 do quad(&b, 30 + f32(i), f32(j), 31 + f32(i), f32(j + 1))           // 4 x 4 square
	m := b.mesh
	defer mesh_destroy(&m)
	for t in 0 ..< triangle_count(m) { n := face_normal(m, t); for _ in 0 ..< 3 do append(&m.normals, n) }
	p := DEFAULT_UNWRAP
	p.mode, p.resolution = .Ozone, 512
	p.pack_cuts = .Off
	r0, e0 := unwrap(m, p)
	defer unwrap_result_destroy(&r0)
	p.pack_cuts = .Few
	r1, e1 := unwrap(m, p)
	defer unwrap_result_destroy(&r1)
	inside := true
	for uv in r1.uvs do if uv.x < 0 || uv.y < 0 || uv.x > 1 || uv.y > 1 do inside = false
	check(failures, e0 == "" && e1 == "" && r1.pack_cuts > 0 && r1.utilization > 1.3 * r0.utilization && inside,
		"strip: %d cut(s), packed %.0f%% -> %.0f%%, charts %d -> %d, inside 0..1 %v", r1.pack_cuts, r0.utilization * 100, r1.utilization * 100, r0.chart_count, r1.chart_count, inside)
	check(failures, abs(r1.stretch_l2 - r0.stretch_l2) < 1e-4 && abs(r1.stretch_max - r0.stretch_max) < 1e-3,
		"same distortion after cutting: stretch %.5f vs %.5f, worst %.4f vs %.4f", r0.stretch_l2, r1.stretch_l2, r0.stretch_max, r1.stretch_max)
}

// Seams on colour edges: an open tube whose texture is red between 90° and
// 225° and blue elsewhere. The tube needs one slit; with "texture edges" it
// must run along one of the two colour edges.
texture_edges_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("seams on colour edges of the texture")
	N, M :: 32, 8
	b: Builder
	defer delete(b.index)
	pos :: proc(j, i: int) -> [3]f32 {
		a := 2 * math.PI * f32(j % N) / N
		return {math.cos(a), f32(i) * 3 / M, math.sin(a)}
	}
	for i in 0 ..< M do for j in 0 ..< N {
		c := [4][2]int{{j, i}, {j + 1, i}, {j + 1, i + 1}, {j, i + 1}}
		for k in ([6]int{0, 2, 1, 0, 3, 2}) { // outward-facing
			append(&b.mesh.indices, builder_add(&b, pos(c[k][0], c[k][1])))
			append(&b.mesh.uvs, [2]f32{f32(c[k][0]) / N, f32(c[k][1]) / M})
		}
		append(&b.mesh.face_material, 0, 0)
	}
	m := b.mesh
	defer mesh_destroy(&m)
	for t in 0 ..< triangle_count(m) { n := face_normal(m, t); for _ in 0 ..< 3 do append(&m.normals, n) }
	img := Material_Image{w = 64, h = 16, rgba = make([]u8, 64 * 16 * 4)}
	for y in 0 ..< 16 do for x in 0 ..< 64 {
		u := (f32(x) + 0.5) / 64
		red := u >= 0.25 && u < 0.625 // columns 8 and 20 of the tube
		img.rgba[(y * 64 + x) * 4 + 0] = red ? 220 : 30
		img.rgba[(y * 64 + x) * 4 + 1] = 40
		img.rgba[(y * 64 + x) * 4 + 2] = red ? 30 : 220
		img.rgba[(y * 64 + x) * 4 + 3] = 255
	}
	append(&m.images, img)

	// Which tube columns the seam's vertical edges lie on.
	seam_columns :: proc(m: Mesh, r: Unwrap_Result) -> (cols: map[int]bool) {
		cols = make(map[int]bool, 8, context.temp_allocator)
		for e in r.seams {
			a, bb := m.positions[e[0]], m.positions[e[1]]
			if abs(a.x - bb.x) > 1e-4 || abs(a.z - bb.z) > 1e-4 do continue // not vertical
			ang := math.atan2(a.z, a.x)
			if ang < 0 do ang += 2 * math.PI
			cols[int(math.round(ang / (2 * math.PI) * N)) % N] = true
		}
		return
	}
	p := DEFAULT_UNWRAP
	p.mode, p.resolution, p.pack_cuts = .Ozone, 512, .Off
	r0, e0 := unwrap(m, p)
	defer unwrap_result_destroy(&r0)
	p.texture_edges = 1
	r1, e1 := unwrap(m, p)
	defer unwrap_result_destroy(&r1)
	c0, c1 := seam_columns(m, r0), seam_columns(m, r1)
	on_edge := len(c1) == 1 && (8 in c1 || 20 in c1)
	cols1 := make([dynamic]int, context.temp_allocator)
	for k in c1 do append(&cols1, k)
	cols0 := make([dynamic]int, context.temp_allocator)
	for k in c0 do append(&cols0, k)
	g := texture_edge_strength(m)
	defer delete(g)
	check(failures, g != nil && e0 == "" && e1 == "" && r1.chart_count == 1 && on_edge,
		"tube: slit on column(s) %v with texture edges (colour edges at 8 and 20), %v without", cols1[:], cols0[:])
}

// Feature lines: a tube with a narrow groove running around it (like the top
// of a belt). The groove must be found as a valley line, and little else.
feature_lines_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("feature lines (valleys and ridges)")
	N, M :: 96, 160
	b: Builder
	defer delete(b.index)
	pos :: proc(j, i: int) -> [3]f32 {
		y := f32(i) * 4 / M
		r := 1 - 0.06 * math.exp(-((y - 1.5) / 0.06) * ((y - 1.5) / 0.06)) // groove at y = 1.5
		a := 2 * math.PI * f32(j % N) / N
		return {r * math.cos(a), y, r * math.sin(a)}
	}
	for i in 0 ..< M do for j in 0 ..< N {
		c := [4][2]int{{j, i}, {j + 1, i}, {j + 1, i + 1}, {j, i + 1}}
		for k in ([6]int{0, 2, 1, 0, 3, 2}) do append(&b.mesh.indices, builder_add(&b, pos(c[k][0], c[k][1])))
	}
	m := b.mesh
	defer mesh_destroy(&m)
	s := feature_line_strength(m)
	defer delete(s)
	strong, in_groove: f64
	ring_len: f64
	for c in 0 ..< len(m.indices) {
		a, bb := m.positions[m.indices[c]], m.positions[m.indices[c - c % 3 + (c + 1) % 3]]
		l := f64(linalg.length(bb - a))
		near := abs((a.y + bb.y) / 2 - 1.5) < 0.12 // the groove and its two shoulders (ridges, half strength)
		if near && abs(a.y - bb.y) < 1e-4 do ring_len += l // edges running around the tube at the groove
		if s[c] < 0.25 do continue
		strong += l
		if near do in_groove += l
	}
	precision := in_groove / max(strong, 1e-30)
	recall := in_groove / max(ring_len, 1e-30) // ring edges near the groove found (several rings lie within the band)
	valley: f64 // full-strength (valley) line length near the groove bottom
	for c in 0 ..< len(m.indices) {
		a, bb := m.positions[m.indices[c]], m.positions[m.indices[c - c % 3 + (c + 1) % 3]]
		if s[c] > 0.75 && abs((a.y + bb.y) / 2 - 1.5) < 0.03 do valley += f64(linalg.length(bb - a))
	}
	check(failures, s != nil && precision > 0.95 && valley > 2 * math.PI * 0.9,
		"groove: %.0f%% of the line length lies at the groove, valley found along %.2f (circumference %.2f), band edges covered %.0f%%",
		precision * 100, valley, 2 * math.PI * 0.94, recall * 100)
}

// Parts: a tube with a red band around its middle (like a belt) splits into
// three parts, with borders exactly at the band's edges.
parts_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("parts (colour regions)")
	N, M :: 48, 40
	b: Builder
	defer delete(b.index)
	pos :: proc(j, i: int) -> [3]f32 {
		a := 2 * math.PI * f32(j % N) / N
		return {math.cos(a), f32(i) * 4 / M, math.sin(a)}
	}
	for i in 0 ..< M do for j in 0 ..< N {
		c := [4][2]int{{j, i}, {j + 1, i}, {j + 1, i + 1}, {j, i + 1}}
		for k in ([6]int{0, 2, 1, 0, 3, 2}) {
			append(&b.mesh.indices, builder_add(&b, pos(c[k][0], c[k][1])))
			append(&b.mesh.uvs, [2]f32{f32(c[k][0]) / N, f32(c[k][1]) / M})
		}
		append(&b.mesh.face_material, 0, 0)
	}
	m := b.mesh
	defer mesh_destroy(&m)
	img := Material_Image{w = 64, h = 64, rgba = make([]u8, 64 * 64 * 4)}
	for y in 0 ..< 64 do for x in 0 ..< 64 {
		v := 1 - (f32(y) + 0.5) / 64 // row 0 is v = 1
		red := v >= 0.4 && v < 0.6 // the band: tube heights 1.6 .. 2.4
		img.rgba[(y * 64 + x) * 4 + 0] = red ? 200 : 40
		img.rgba[(y * 64 + x) * 4 + 1] = red ? 40 : 90
		img.rgba[(y * 64 + x) * 4 + 2] = red ? 40 : 200
		img.rgba[(y * 64 + x) * 4 + 3] = 255
	}
	append(&m.images, img)
	part, count := find_parts(m, .Main, nil)
	defer delete(part)
	at_band := true
	if part != nil {
		borders := part_borders(m, part)
		defer delete(borders)
		for c in 0 ..< len(borders) do if borders[c] {
			a, bb := m.positions[m.indices[c]], m.positions[m.indices[c - c % 3 + (c + 1) % 3]]
			on_ring := abs(a.y - bb.y) < 1e-4 && (abs(a.y - 1.6) < 1e-3 || abs(a.y - 2.4) < 1e-3)
			if !on_ring { at_band = false; if os.get_env("OZONE_PARTSDEBUG", context.temp_allocator) != "" do fmt.printfln("    off-band border: y %.3f -> %.3f", a.y, bb.y) }
		}
	}
	check(failures, count == 3 && at_band, "tube with a band: %d parts (3), borders only at the band's edges %v", count, at_band)
}

// Stacking: two copies of a shape, one rotated and mirrored with its vertices
// in another order. The copy takes the original's UVs exactly, moved by U + 1;
// an unrelated shape is left alone.
stack_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("stacking (identical pieces share UV space)")
	// A lumpy, asymmetric shape (distinct principal axes): a deformed sphere.
	base := make_test_sphere(6)
	defer mesh_destroy(&base)
	b: Builder
	defer delete(b.index)
	shape :: proc(p: [3]f32) -> [3]f32 { return {p.x * 1.6, p.y * 0.9 + 0.2 * p.x * p.x, p.z * 0.6} }
	n := triangle_count(base)
	// The original.
	for c in 0 ..< len(base.indices) do append(&b.mesh.indices, builder_add(&b, shape(base.positions[base.indices[c]]) + {-5, 0, 0}))
	// The copy: mirrored (x -> -x), turned 90° about y, moved; faces in
	// reverse order, corners rotated (another vertex order).
	for t := n - 1; t >= 0; t -= 1 {
		for k in ([3]int{0, 2, 1}) { // mirrored: reversed winding
			p := shape(base.positions[base.indices[3 * t + (k + 1) % 3]])
			p.x = -p.x
			p = {p.z, p.y, -p.x}
			append(&b.mesh.indices, builder_add(&b, p + {5, 1, 0}))
		}
	}
	// Something else: an irregular blob (no charts of the same outline).
	cube := make_test_sphere(5)
	defer mesh_destroy(&cube)
	for c in 0 ..< len(cube.indices) { q := cube.positions[cube.indices[c]]; append(&b.mesh.indices, builder_add(&b, [3]f32{q.x * 1.3 + 0.5 * q.y * q.y, q.y * 0.8 + 0.3 * q.z, q.z * 0.5 + 0.2 * q.x * q.y} + {0, 0, 6})) }
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)

	p := DEFAULT_UNWRAP
	p.mode, p.resolution, p.stack, p.pack_cuts = .Ozone, 512, true, .Off
	p.stack_offset = true // this test checks the U + 1 offset
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	// Every face of the copy: its UVs equal the original's (+1 in u), as sets
	// per face (the corners correspond by position).
	same := true
	moved := true
	for t in 0 ..< n {
		tc := 2 * n - 1 - t // the copy's face for original face t
		uo := [3][2]f32{r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]}
		uc := [3][2]f32{r.uvs[r.uv_index[3 * tc]], r.uvs[r.uv_index[3 * tc + 1]], r.uvs[r.uv_index[3 * tc + 2]]}
		for q in uc {
			if q.x < 1 do moved = false
			hit := false
			for o in uo do if abs(o.x + 1 - q.x) < 1e-5 && abs(o.y - q.y) < 1e-5 do hit = true
			if !hit do same = false
		}
	}
	cube_inside := true
	for c in 2 * 3 * n ..< len(m.indices) { q := r.uvs[r.uv_index[c]]; if q.x < 0 || q.x > 1 || q.y < 0 || q.y > 1 do cube_inside = false }
	check(failures, err == "" && r.stacked > 0 && same && moved && cube_inside,
		"mirrored, turned copy: %d chart(s) stacked, same UVs %v, moved by U + 1 %v, other shape untouched %v", r.stacked, same, moved, cube_inside)
}

// Mirror halves: one welded, mirror-symmetric shape (a half and its mirror
// image joined at the plane). With "Mirror halves" it is split at the plane
// and one half stacks onto the other: it lies at U + 1, the other inside 0..1.
mirror_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("mirror halves")
	base := make_test_sphere(8)
	defer mesh_destroy(&base)
	shape :: proc(p: [3]f32) -> [3]f32 { return {p.x * 1.4, p.y * 0.9 + 0.3 * p.z, p.z * 0.7 + 0.2 * p.y * p.y} }
	b: Builder
	defer delete(b.index)
	n := triangle_count(base)
	for t in 0 ..< n {
		a, bb, c := base.positions[base.indices[3 * t]], base.positions[base.indices[3 * t + 1]], base.positions[base.indices[3 * t + 2]]
		if (a.x + bb.x + c.x) / 3 <= 0 do continue
		for p in ([3][3]f32{a, bb, c}) do append(&b.mesh.indices, builder_add(&b, shape(p)))
		for p in ([3][3]f32{a, c, bb}) { q := shape(p); q.x = -q.x; append(&b.mesh.indices, builder_add(&b, q)) } // mirrored, winding reversed
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	p := DEFAULT_UNWRAP
	p.mode, p.resolution, p.pack_cuts, p.stack, p.mirror = .Ozone, 512, .Off, true, true
	p.stack_offset = true // checks the U + 1 offset
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	pos_inside, neg_moved := true, true
	for t in 0 ..< triangle_count(m) {
		cx := (m.positions[m.indices[3 * t]].x + m.positions[m.indices[3 * t + 1]].x + m.positions[m.indices[3 * t + 2]].x) / 3
		for k in 0 ..< 3 {
			u := r.uvs[r.uv_index[3 * t + k]].x
			if cx > 0 && (u < 0 || u > 1) do pos_inside = false
			if cx < 0 && u < 1 do neg_moved = false
		}
	}
	// One of the two halves is the copy; either is fine.
	if !pos_inside && !neg_moved {
		pos_inside, neg_moved = true, true
		for t in 0 ..< triangle_count(m) {
			cx := (m.positions[m.indices[3 * t]].x + m.positions[m.indices[3 * t + 1]].x + m.positions[m.indices[3 * t + 2]].x) / 3
			for k in 0 ..< 3 {
				u := r.uvs[r.uv_index[3 * t + k]].x
				if cx < 0 && (u < 0 || u > 1) do pos_inside = false
				if cx > 0 && u < 1 do neg_moved = false
			}
		}
	}
	check(failures, err == "" && r.stacked > 0 && pos_inside && neg_moved,
		"welded symmetric shape: %d chart(s) stacked, one half inside 0..1 %v, the other at U + 1 %v", r.stacked, pos_inside, neg_moved)
}

// Mirror halves triangulated differently (a sculpt, a retopology): the same
// shape as above, but every triangle of the mirrored half split at its centre.
// The halves can't be matched vertex for vertex; mirrortransfer.odin gives the
// second half the first half's charts: every corner of it lies, moved by
// U + 1, on the UV of its mirror point in the first half, and no triangle is
// flipped or collapsed.
mirror_transfer_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("mirror halves, triangulated differently")
	base := make_test_sphere(8)
	defer mesh_destroy(&base)
	shape :: proc(p: [3]f32) -> [3]f32 { return {p.x * 1.4, p.y * 0.9 + 0.3 * p.z, p.z * 0.7 + 0.2 * p.y * p.y} }
	b: Builder
	defer delete(b.index)
	n := triangle_count(base)
	for t in 0 ..< n {
		a, bb, c := base.positions[base.indices[3 * t]], base.positions[base.indices[3 * t + 1]], base.positions[base.indices[3 * t + 2]]
		if (a.x + bb.x + c.x) / 3 <= 0 do continue
		for p in ([3][3]f32{a, bb, c}) do append(&b.mesh.indices, builder_add(&b, shape(p)))
		// Mirrored (winding reversed) and split into three at the centre.
		q := [3][3]f32{shape(a), shape(c), shape(bb)}
		for &x in q do x.x = -x.x
		mid := (q[0] + q[1] + q[2]) / 3
		for k in 0 ..< 3 {
			append(&b.mesh.indices, builder_add(&b, q[k]))
			append(&b.mesh.indices, builder_add(&b, q[(k + 1) % 3]))
			append(&b.mesh.indices, builder_add(&b, mid))
		}
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	p := DEFAULT_UNWRAP
	p.mode, p.resolution, p.pack_cuts, p.stack, p.mirror = .Ozone, 512, .Off, true, true
	p.stack_offset = true // checks the U + 1 offset
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	// Corner UVs by position, per half (x > 0 / x < 0 by triangle centre).
	key :: proc(p: [3]f32) -> [3]i32 { return {i32(math.round(p.x * 1e4)), i32(math.round(p.y * 1e4)), i32(math.round(p.z * 1e4))} }
	pos_uv := make(map[[3]i32][dynamic][2]f32, 256, context.temp_allocator)
	sign := [2]int{} // B triangles: positive, negative UV area
	collapsed := 0
	for t in 0 ..< triangle_count(m) {
		ps := [3][3]f32{m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]}
		us := [3][2]f32{r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]}
		if (ps[0].x + ps[1].x + ps[2].x) > 0 {
			for k in 0 ..< 3 {
				kk := key(ps[k])
				if !(kk in pos_uv) do pos_uv[kk] = make([dynamic][2]f32, context.temp_allocator)
				append(&pos_uv[kk], us[k])
			}
			continue
		}
		s := linalg.cross(us[1] - us[0], us[2] - us[0])
		a3 := linalg.length(linalg.cross(ps[1] - ps[0], ps[2] - ps[0]))
		if abs(s) < 1e-4 * a3 do collapsed += 1
		sign[s > 0 ? 0 : 1] += 1
	}
	// Each corner of the split half that is a mirror image of a corner of the
	// other half: its UV minus (1, 0) (or plus, whichever half moved) is one
	// of that corner's UVs.
	matched, checked := 0, 0
	worst: f32
	for t in 0 ..< triangle_count(m) {
		for k in 0 ..< 3 {
			pp := m.positions[m.indices[3 * t + k]]
			if pp.x >= -1e-4 do continue
			list, ok := pos_uv[key({-pp.x, pp.y, pp.z})]
			if !ok do continue // a split centre
			checked += 1
			u := r.uvs[r.uv_index[3 * t + k]]
			best := f32(1e9)
			for a in list do best = min(best, linalg.length(u - {1, 0} - a), linalg.length(u + {1, 0} - a))
			worst = max(worst, best)
			if best < 2e-3 do matched += 1
		}
	}
	one_sign := min(sign[0], sign[1]) == 0
	check(failures, err == "" && r.stacked > 0 && checked > 0 && matched == checked && collapsed == 0 && one_sign,
		"differently triangulated halves: %d chart(s) stacked, %d of %d corners on their mirror point's UV (worst off %.2g), %d collapsed, UV orientations %v",
		r.stacked, matched, checked, worst, collapsed, sign)
}

// Hidden faces: an asymmetric flat prism (like a letter) resting on a plate.
// Its bottom lies on the plate and is found hidden; with "Stack" it is
// stacked under the prism's top (exactly on it, or at U + 1 with Offset); the plate's top stays visible.
hidden_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("hidden faces")
	b: Builder
	defer delete(b.index)
	tri :: proc(b: ^Builder, p0, p1, p2: [3]f32) { for p in ([3][3]f32{p0, p1, p2}) do append(&b.mesh.indices, builder_add(b, p)) }
	quad :: proc(b: ^Builder, p0, p1, p2, p3: [3]f32) { tri(b, p0, p1, p2); tri(b, p0, p2, p3) }
	// Plate: a 4 x 4 grid at y = 0, facing up, plus its bottom at y = -0.2.
	for i in 0 ..< 8 do for j in 0 ..< 8 {
		x0, z0 := f32(i) - 4, f32(j) - 4
		quad(&b, {x0, 0, z0}, {x0, 0, z0 + 1}, {x0 + 1, 0, z0 + 1}, {x0 + 1, 0, z0})
		quad(&b, {x0, -0.2, z0}, {x0 + 1, -0.2, z0}, {x0 + 1, -0.2, z0 + 1}, {x0, -0.2, z0 + 1})
	}
	// Prism on the plate: an L-shaped outline, top at y = 0.3, bottom at y = 0.
	outline := [6][2]f32{{-1, -1}, {1, -1}, {1, -0.5}, {-0.5, -0.5}, {-0.5, 1}, {-1, 1}}
	centre := [2]f32{-0.6, -0.6}
	for k in 0 ..< 6 {
		a, c := outline[k], outline[(k + 1) % 6]
		tri(&b, {centre.x, 0.3, centre.y}, {c.x, 0.3, c.y}, {a.x, 0.3, a.y}) // top (fan, facing up)
		tri(&b, {centre.x, 0, centre.y}, {a.x, 0, a.y}, {c.x, 0, c.y})       // bottom (facing down)
		quad(&b, {a.x, 0, a.y}, {a.x, 0.3, a.y}, {c.x, 0.3, c.y}, {c.x, 0, c.y}) // side
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	hidden := hidden_faces(m)
	defer delete(hidden)
	bottoms_hidden, others_hidden := 0, 0
	plate_faces := 8 * 8 * 4
	for t in 0 ..< triangle_count(m) {
		if t < plate_faces {
			if hidden[t] do others_hidden += 1
			continue
		}
		k := (t - plate_faces) % 4 // per outline edge: top, bottom, side, side
		if k == 1 && hidden[t] do bottoms_hidden += 1
		if k != 1 && hidden[t] do others_hidden += 1
	}
	p := DEFAULT_UNWRAP
	p.mode, p.resolution, p.pack_cuts, p.hidden = .Ozone, 512, .Off, .Stack
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	check(failures, err == "" && bottoms_hidden == 6 && others_hidden == 0 && r.hidden >= 1 && r.stacked >= 1,
		"prism on a plate: %d of 6 bottom faces hidden, %d other faces hidden (0), %d hidden chart(s) handled, %d stacked", bottoms_hidden, others_hidden, r.hidden, r.stacked)
	// Without hidden faces, plain "Stack copies" stacks the prism's top and
	// bottom too (same outline within one piece); with the overlap option the
	// copy lies exactly on the original, inside 0..1.
	q := DEFAULT_UNWRAP
	q.mode, q.resolution, q.pack_cuts, q.stack, q.stack_offset = .Ozone, 512, .Off, true, false
	r2, err2 := unwrap(m, q)
	defer unwrap_result_destroy(&r2)
	inside := true
	for uv in r2.uvs do if uv.x < 0 || uv.x > 1 || uv.y < 0 || uv.y > 1 do inside = false
	check(failures, err2 == "" && r2.stacked >= 1 && inside, "prism, Stack copies with overlap: %d chart(s) stacked, all inside 0..1 %v", r2.stacked, inside)
}

// A thin slab with a steep bevel around its top (not sharp: 27° and 63°
// folds) and a sharp-edged bottom, like a can's pull tab. Thin plates give
// its top its own chart, cut from the bevel, as its bottom is; a cube is not
// a plate.
plates_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("thin plates")
	b: Builder
	defer delete(b.index)
	tri :: proc(b: ^Builder, p0, p1, p2: [3]f32) { for p in ([3][3]f32{p0, p1, p2}) do append(&b.mesh.indices, builder_add(b, p)) }
	quad :: proc(b: ^Builder, p0, p1, p2, p3: [3]f32) { tri(b, p0, p1, p2); tri(b, p0, p2, p3) }
	// Rings of the outline: bottom (z 0), top of the wall (z 0.03), top (z 0.05, inset 0.01).
	ring :: proc(z, inset: f32) -> [4][3]f32 { return {{-1 + inset, -0.5 + inset, z}, {1 - inset, -0.5 + inset, z}, {1 - inset, 0.5 - inset, z}, {-1 + inset, 0.5 - inset, z}} }
	r0, r1, r2 := ring(0, 0), ring(0.03, 0), ring(0.05, 0.01)
	quad(&b, r0[0], r0[3], r0[2], r0[1]) // bottom, facing down
	quad(&b, r2[0], r2[1], r2[2], r2[3]) // top, facing up
	for k in 0 ..< 4 {
		n := (k + 1) % 4
		quad(&b, r0[k], r0[n], r1[n], r1[k]) // wall
		quad(&b, r1[k], r1[n], r2[n], r2[k]) // bevel
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	cut, plates := plate_borders(m)
	defer delete(cut)
	// Top faces are 2 and 3; every edge of theirs on the outline must be a seam.
	top_cut, top_inner := 0, 0
	for t in 2 ..< 4 do for k in 0 ..< 3 {
		c := 3 * t + k
		va, vb := m.indices[c], m.indices[3 * t + (k + 1) % 3]
		other_top := false
		for u in 2 ..< 4 do if u != t do for j in 0 ..< 3 {
			wa, wb := m.indices[3 * u + j], m.indices[3 * u + (j + 1) % 3]
			if (wa == vb && wb == va) do other_top = true
		}
		if other_top { if len(cut) > 0 && cut[c] do top_inner += 1 }
		else if len(cut) > 0 && cut[c] do top_cut += 1
	}
	check(failures, plates == 1 && top_cut == 4 && top_inner == 0, "bevelled slab: %d plate (1), %d of 4 top outline edges are seams, %d inside the top (0)", plates, top_cut, top_inner)
	// A cube is thick: not a plate.
	c: Builder
	defer delete(c.index)
	cube := [8][3]f32{{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}, {0, 0, 1}, {1, 0, 1}, {1, 1, 1}, {0, 1, 1}}
	for f in ([6][4]int{{0, 3, 2, 1}, {4, 5, 6, 7}, {0, 1, 5, 4}, {1, 2, 6, 5}, {2, 3, 7, 6}, {3, 0, 4, 7}}) do quad(&c, cube[f[0]], cube[f[1]], cube[f[2]], cube[f[3]])
	mc := c.mesh
	defer mesh_destroy(&mc)
	cc, cube_plates := plate_borders(mc)
	defer delete(cc)
	check(failures, cube_plates == 0, "a cube is not a plate (%d)", cube_plates)
}
// Seams from the file: a cube whose six faces have their own normals (hard
// edges) and their own UVs (UV seams): its 12 edges are found both ways, and
// not mistaken for flat shading. A sphere with per-face normals is flat
// shading: its hard edges are ignored.
file_seams_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("seams from the file")
	cube := make_test_cube(2)
	defer mesh_destroy(&cube)
	nc := len(cube.indices)
	resize(&cube.uvs, nc)
	for t in 0 ..< nc / 3 {
		n := face_normal(cube, t)
		// Which of the six faces: the axis and sign of its normal; UVs per face.
		axis := abs(n.x) > 0.5 ? 0 : abs(n.y) > 0.5 ? 1 : 2
		side := f32(axis * 2 + (n[axis] > 0 ? 1 : 0))
		for k in 0 ..< 3 {
			cube.normals[3 * t + k] = n
			p := cube.positions[cube.indices[3 * t + k]]
			cube.uvs[3 * t + k] = {p[(axis + 1) % 3] + 2 * side, p[(axis + 2) % 3]}
		}
	}
	cut, info := file_seam_borders(cube, true, true)
	defer delete(cut)
	check(failures, info.uv_edges > 0 && info.hard_edges == info.uv_edges && !info.flat_shaded,
		"cube with per-face normals and UVs: %d UV seam edges, %d hard edges (the same), flat-shaded %v (false)", info.uv_edges, info.hard_edges, info.flat_shaded)
	sphere := make_test_sphere(16)
	defer mesh_destroy(&sphere)
	for t in 0 ..< triangle_count(sphere) do for k in 0 ..< 3 do sphere.normals[3 * t + k] = face_normal(sphere, t)
	sc, sinfo := file_seam_borders(sphere, false, true)
	defer delete(sc)
	check(failures, sinfo.flat_shaded && sinfo.hard_edges == 0 && sc == nil, "flat-shaded sphere: hard edges ignored %v, %d used (0)", sinfo.flat_shaded, sinfo.hard_edges)
}
// Quads: an open tube of 12 x 4 quads in an OBJ file. Loaded, its triangles
// remember their quads; unwrapped (the tube needs a seam), no seam runs along
// a quad's diagonal; saved as OBJ and FBX, it comes back as 48 quads.
quads_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("quads")
	dir := os.temp_directory(context.temp_allocator) or_else "."
	src, _ := filepath.join({dir, "ozone_quads.obj"}, context.temp_allocator)
	sb := strings.builder_make(context.temp_allocator)
	N, H :: 12, 4
	for j in 0 ..= H do for i in 0 ..< N {
		a := f64(i) / N * 2 * math.PI
		fmt.sbprintf(&sb, "v %.6f %.6f %.6f\n", math.cos(a), f64(j) * 0.5, math.sin(a))
	}
	for j in 0 ..< H do for i in 0 ..< N {
		v := proc(i, j: int) -> int { return j * N + i % N + 1 }
		fmt.sbprintf(&sb, "f %d %d %d %d\n", v(i, j), v(i, j + 1), v(i + 1, j + 1), v(i + 1, j))
	}
	_ = os.write_entire_file(src, sb.buf[:])
	defer os.remove(src)
	m, ok := mesh_load(src)
	defer mesh_destroy(&m)
	check(failures, ok && mesh_has_polygons(m) && len(polygon_ranges(m)) == N * H, "loaded: %d triangles in %d polygons (48)", triangle_count(m), len(polygon_ranges(m)))
	p := DEFAULT_UNWRAP
	p.resolution = 512
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	whole := 0
	for rg in polygon_ranges(m) do if _, ok2 := polygon_outline(m, rg, r.uv_index); ok2 do whole += 1
	check(failures, err == "" && whole == N * H, "unwrapped (%d charts): %d of 48 quads whole (no seam along a diagonal)", r.chart_count, whole)
	for ext in ([]string{".obj", ".fbx"}) {
		out, _ := filepath.join({dir, strings.concatenate({"ozone_quads_out", ext}, context.temp_allocator)}, context.temp_allocator)
		saved := save_mesh(out, m, r.uvs, r.uv_index)
		back, ok3 := mesh_load(out)
		check(failures, saved && ok3 && len(polygon_ranges(back)) == N * H && mesh_has_polygons(back), "%s: saved %v, read back %d polygons (48)", ext, saved, len(polygon_ranges(back)))
		mesh_destroy(&back)
		os.remove(out)
	}
}
// Cross field: on an open tube (32 x 12 quads, as triangles), the field
// follows the tube: nearly every cross points along it or around it.
cross_field_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("cross field")
	b: Builder
	defer delete(b.index)
	N, H :: 32, 12
	ring :: proc(i, j: int) -> [3]f32 {
		a := f64(i % N) / N * 2 * math.PI
		return {f32(math.cos(a)), f32(j) * 0.4, f32(math.sin(a))}
	}
	for j in 0 ..< H do for i in 0 ..< N {
		for p in ([6][3]f32{ring(i, j), ring(i, j + 1), ring(i + 1, j + 1), ring(i, j), ring(i + 1, j + 1), ring(i + 1, j)}) do append(&b.mesh.indices, builder_add(&b, p))
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	field := cross_field(m)
	defer cross_field_destroy(&field)
	aligned := 0
	for d in field.dir do if abs(d.y) > 0.985 || abs(d.y) < 0.174 do aligned += 1 // within 10° of the axis or of the ring
	nf := triangle_count(m)
	check(failures, aligned >= nf * 95 / 100, "open tube: %d of %d crosses along or around the tube (95%% needed)", aligned, nf)
}
// Pattern-making seams: an open tube unwrapped with the cross field is
// opened by a seam along its length (every seam edge runs along the axis).
cross_field_seams_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("seams along the cross field")
	b: Builder
	defer delete(b.index)
	N, H :: 24, 8
	ring :: proc(i, j: int) -> [3]f32 {
		a := f64(i % N) / N * 2 * math.PI + 0.13 * f64(j) // a slight twist: the field must still find the axis-parallel edges
		return {f32(math.cos(a)), f32(j) * 0.5, f32(math.sin(a))}
	}
	for j in 0 ..< H do for i in 0 ..< N {
		for p in ([6][3]f32{ring(i, j), ring(i, j + 1), ring(i + 1, j + 1), ring(i, j), ring(i + 1, j + 1), ring(i + 1, j)}) do append(&b.mesh.indices, builder_add(&b, p))
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	p := DEFAULT_UNWRAP
	p.resolution, p.pack_cuts, p.quality, p.follow_field = 512, .Off, 0, 1
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	along, total := 0, 0
	for s in r.seams {
		d := m.positions[s[1]] - m.positions[s[0]]
		total += 1
		if abs(d.y) > 0.3 * linalg.length(d) do along += 1 // climbs from ring to ring, not around
	}
	check(failures, err == "" && total > 0 && along == total, "open tube with the cross field: %d chart(s), %d of %d seam edges run along the tube", r.chart_count, along, total)
}
// Only my seams: a cube with seams painted around its top face. OzoneUV adds
// none: exactly two charts (the top, and the open box below, which lies flat
// as it is), and the seams are exactly the painted edges. A ball with no
// painted seam can't lie flat: it gets the one cut it needs, counted.
only_my_seams_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("only my seams")
	cube := make_test_cube(4)
	defer mesh_destroy(&cube)
	marks := Seam_Marks{cut = make([]bool, len(cube.indices)), keep = make([]bool, triangle_count(cube)), version = 1}
	defer seam_marks_destroy(&marks)
	painted := make(map[[2]u32]bool, 64, context.temp_allocator)
	for c in 0 ..< len(cube.indices) {
		va, vb := cube.indices[c], cube.indices[c - c % 3 + (c + 1) % 3]
		a, b := cube.positions[va], cube.positions[vb]
		// Edges of the top face's rim: y = 1 and on the cube's side (|x| or |z| = 1) at both ends, along that side.
		if abs(a.y - 1) > 1e-5 || abs(b.y - 1) > 1e-5 do continue
		if !((abs(abs(a.x) - 1) < 1e-5 && abs(a.x - b.x) < 1e-5) || (abs(abs(a.z) - 1) < 1e-5 && abs(a.z - b.z) < 1e-5)) do continue
		marks.cut[c] = true
		painted[{min(va, vb), max(va, vb)}] = true
	}
	p := DEFAULT_UNWRAP
	p.mode, p.resolution, p.only_my_seams = .Ozone, 512, true
	r, err := unwrap(cube, p, &marks)
	defer unwrap_result_destroy(&r)
	same := len(r.seams) == len(painted)
	for s in r.seams do if !({min(s[0], s[1]), max(s[0], s[1])} in painted) do same = false
	check(failures, err == "" && r.chart_count == 2 && r.forced_cuts == 0 && same,
		"cube with its top face's rim painted: %d charts (2), %d forced cuts, seams exactly the %d painted edges %v (%d seams)", r.chart_count, r.forced_cuts, len(painted), same, len(r.seams))

	ball := make_test_sphere(6)
	defer mesh_destroy(&ball)
	r2, err2 := unwrap(ball, p)
	defer unwrap_result_destroy(&r2)
	check(failures, err2 == "" && r2.chart_count == 1 && r2.forced_cuts == 1,
		"ball, nothing painted: %d chart(s), %d needed a cut to lie flat", r2.chart_count, r2.forced_cuts)
}

// Seam-brush marks kept with the mesh (seammarks.odin): painted on a cube,
// saved, and read back onto the cube saved with UVs and loaded again (its
// vertices split at the seams and in another order): the same edges and faces.
seam_marks_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("painted marks kept with the mesh")
	cube := make_test_cube(3)
	defer mesh_destroy(&cube)
	marks := Seam_Marks{cut = make([]bool, len(cube.indices)), keep = make([]bool, triangle_count(cube)), version = 1}
	defer seam_marks_destroy(&marks)
	Key :: [2][3]f32
	edge_key :: proc(m: Mesh, c: int) -> Key {
		a, b := m.positions[m.indices[c]], m.positions[m.indices[c - c % 3 + (c + 1) % 3]]
		a = {math.round(a.x * 1e4), math.round(a.y * 1e4), math.round(a.z * 1e4)} // OBJ rounds positions
		b = {math.round(b.x * 1e4), math.round(b.y * 1e4), math.round(b.z * 1e4)}
		if b.x < a.x || (b.x == a.x && (b.y < a.y || (b.y == a.y && b.z < a.z))) do a, b = b, a
		return {a, b}
	}
	want := make(map[Key]bool, 32, context.temp_allocator)
	for c in 0 ..< len(cube.indices) {
		a, b := cube.positions[cube.indices[c]], cube.positions[cube.indices[c - c % 3 + (c + 1) % 3]]
		if abs(a.y - 1) < 1e-5 && abs(b.y - 1) < 1e-5 && abs(a.x - b.x) < 1e-5 && abs(abs(a.x) - 1) < 1e-5 { marks.cut[c] = true; want[edge_key(cube, c)] = true }
	}
	kept := 0
	for t in 0 ..< triangle_count(cube) do if face_normal(cube, t).z < -0.9 { marks.keep[t] = true; kept += 1 }
	dir := os.temp_directory(context.temp_allocator) or_else "."
	obj, _ := filepath.join({dir, "ozone_marks.obj"}, context.temp_allocator)
	side := seam_marks_path(obj)
	defer { os.remove(obj); os.remove(side) }
	p := DEFAULT_UNWRAP
	p.resolution = 512
	r, err := unwrap(cube, p)
	defer unwrap_result_destroy(&r)
	saved := err == "" && save_obj(obj, cube, r.uvs, r.uv_index) && seam_marks_save(side, cube, marks)
	back, loaded := mesh_load(obj)
	defer mesh_destroy(&back)
	got, found, total, ok := seam_marks_load(side, back)
	defer seam_marks_destroy(&got)
	same := saved && loaded && ok && found == total
	got_edges := make(map[Key]bool, 32, context.temp_allocator)
	for c in 0 ..< len(back.indices) do if got.cut[c] do got_edges[edge_key(back, c)] = true
	same = same && len(got_edges) == len(want)
	for k in want do if !(k in got_edges) do same = false
	got_kept := 0
	for t in 0 ..< triangle_count(back) do if got.keep[t] { got_kept += 1; if face_normal(back, t).z >= -0.9 do same = false }
	check(failures, same && got_kept == kept, "saved and read back onto the mesh saved with UVs: %d of %d marks found, %d of %d seam edges, %d of %d kept faces, all in place %v",
		found, total, len(got_edges), len(want), got_kept, kept, same)
	// Nothing painted: the file goes away.
	empty := Seam_Marks{cut = make([]bool, len(cube.indices)), keep = make([]bool, triangle_count(cube))}
	defer seam_marks_destroy(&empty)
	_ = seam_marks_save(side, cube, empty)
	check(failures, !os.exists(side), "nothing painted: no marks file")
}

// Cracks: a sphere whose six patches have their own copies of the shared
// vertices, moved by float noise (1e-7), so they don't weld bitwise. Loading
// closes every crack (no open border left); a part that only touches another
// (a second sphere's copy resting against it, not sharing border edges) stays apart.
weld_cracks_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("cracks")
	s := make_test_sphere(6)
	defer mesh_destroy(&s)
	m: Mesh
	defer mesh_destroy(&m)
	// Each triangle's patch: the cube face it came from (by its centre's largest axis).
	patch_of :: proc(c: [3]f32) -> int {
		a := [3]f32{abs(c.x), abs(c.y), abs(c.z)}
		i := a.x >= a.y && a.x >= a.z ? 0 : a.y >= a.z ? 1 : 2
		return 2 * i + (c[i] > 0 ? 1 : 0)
	}
	copies := make(map[[2]int]u32, 512, context.temp_allocator) // (patch, vertex) -> new vertex
	for t in 0 ..< triangle_count(s) {
		cen := (s.positions[s.indices[3 * t]] + s.positions[s.indices[3 * t + 1]] + s.positions[s.indices[3 * t + 2]]) / 3
		pt := patch_of(cen)
		for k in 0 ..< 3 {
			v := int(s.indices[3 * t + k])
			nv, ok := copies[{pt, v}]
			if !ok {
				nv = u32(len(m.positions))
				p := s.positions[v]
				append(&m.positions, p + [3]f32{f32(pt) * 1e-7, -f32(pt) * 1e-7, 0})
				copies[{pt, v}] = nv
			}
			append(&m.indices, nv)
		}
	}
	open_edges :: proc(m: Mesh) -> int {
		uses := make(map[[2]u32]int, len(m.indices), context.temp_allocator)
		for c in 0 ..< len(m.indices) {
			a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
			uses[{min(a, b), max(a, b)}] += 1
		}
		n := 0
		for _, u in uses do if u == 1 do n += 1
		return n
	}
	before := open_edges(m)
	merged := weld_cracks(&m)
	after := open_edges(m)
	check(failures, before > 0 && after == 0 && len(m.positions) == len(s.positions),
		"six patches with noisy copies of their shared vertices: %d open edges before, %d after, %d vertices merged (%d vertices, the sphere has %d)", before, after, merged, len(m.positions), len(s.positions))

	// Two open half-shells lying against each other (same winding): they touch but are not a crack.
	b: Builder
	defer delete(b.index)
	for t in 0 ..< triangle_count(s) {
		cen := (s.positions[s.indices[3 * t]] + s.positions[s.indices[3 * t + 1]] + s.positions[s.indices[3 * t + 2]]) / 3
		if cen.y < 0 do continue
		for k in 0 ..< 3 do append(&b.mesh.indices, builder_add(&b, s.positions[s.indices[3 * t + k]]))
		for k in 0 ..< 3 do append(&b.mesh.indices, builder_add(&b, s.positions[s.indices[3 * t + k]] * 1.00001 + {0, 0, 1e-7}))
	}
	two := b.mesh
	defer mesh_destroy(&two)
	n_before := len(two.positions)
	merged2 := weld_cracks(&two)
	check(failures, merged2 == 0 && len(two.positions) == n_before, "two touching shells, borders running the same way: %d vertices merged (0)", merged2)
}

// The GPU (gpu.odin) changes nothing but the time: a model with charts big
// enough to be rasterised there, unwrapped with and without it, gives the
// very same UVs, bit for bit. Without a usable GPU both runs are on the CPU.
gpu_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("GPU")
	used, what := gpu_status()
	fmt.printfln("  GPU %s: %s", used ? "used" : "not used", what)
	m := make_test_sphere(40) // 19,200 triangles; few charts, each above GPU_RASTER_MIN
	defer mesh_destroy(&m)
	p := DEFAULT_UNWRAP
	p.resolution = 2048
	calls := gpu_raster_calls()
	r1, err1 := unwrap(m, p)
	defer unwrap_result_destroy(&r1)
	on_gpu := gpu_raster_calls() - calls
	gpu_off_for_test = true
	r2, err2 := unwrap(m, p)
	gpu_off_for_test = false
	defer unwrap_result_destroy(&r2)
	same := err1 == "" && err2 == "" && len(r1.uvs) == len(r2.uvs) && len(r1.uv_index) == len(r2.uv_index)
	if same do for i in 0 ..< len(r1.uvs) do if transmute([2]u32)r1.uvs[i] != transmute([2]u32)r2.uvs[i] { same = false; break }
	if same do for i in 0 ..< len(r1.uv_index) do if r1.uv_index[i] != r2.uv_index[i] { same = false; break }
	check(failures, same && (!used || on_gpu > 0), "unwrapped with and without the GPU: %d rasterisations on the GPU, UVs identical %v (%d charts, packed %.0f%%)", on_gpu, same, r1.chart_count, r1.utilization * 100)
}

// Straightening (straighten.odin): half of a leaning wall (a cone's slice,
// 48 segments, 3 rows) unrolls to an arc; straightened, its long sides lie on
// two horizontal lines, no triangle is flipped, the stretch stays in the
// limit, the same twice over, and the packer keeps it horizontal. Half of a
// wide flat ring (width / (2 x radius) = 20%) keeps its arc.
straighten_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("straightening")
	// r(t) radius, z(t) height across the strip (t = 0..1), over half a turn.
	band :: proc(r0, r1, z0, z1: f32) -> Mesh {
		b: Builder
		defer delete(b.index)
		SEG :: 48
		ROWS :: 3
		pt :: proc(i, j: int, r0, r1, z0, z1: f32) -> [3]f32 {
			t := f32(j) / ROWS
			a := math.PI * f32(i) / SEG
			r := r0 + (r1 - r0) * t
			return {r * math.cos(a), r * math.sin(a), z0 + (z1 - z0) * t}
		}
		for i in 0 ..< SEG do for j in 0 ..< ROWS {
			p00, p10 := pt(i, j, r0, r1, z0, z1), pt(i + 1, j, r0, r1, z0, z1)
			p01, p11 := pt(i, j + 1, r0, r1, z0, z1), pt(i + 1, j + 1, r0, r1, z0, z1)
			for p in ([6][3]f32{p00, p10, p11, p00, p11, p01}) do append(&b.mesh.indices, builder_add(&b, p))
		}
		return b.mesh
	}
	// One chart, flattened as the cutter does it (LSCM, then SLIM).
	chart_of :: proc(m: Mesh) -> (c: Uv_Charts) {
		faces := make([]i32, triangle_count(m), context.temp_allocator)
		for &f, i in faces do f = i32(i)
		verts, luv, lok := lscm_flatten(m, faces, context.temp_allocator)
		suv, _, _ := slim_flatten(m, verts, faces, lok ? luv : nil)
		defer delete(suv)
		local := make(map[u32]u32, context.temp_allocator)
		for v, i in verts { local[v] = u32(i); append(&c.uvs, suv[i]); append(&c.src, v) }
		c.uv_index = make([]u32, len(m.indices))
		for v, i in m.indices do c.uv_index[i] = local[v]
		c.face_chart = make([]i32, triangle_count(m))
		c.chart_count = 1
		return
	}
	wall := band(1, 0.95, 0, 0.1) // leaning in by 0.05: about 2.6% stretch at the edges
	defer mesh_destroy(&wall)
	c := chart_of(wall)
	defer uv_charts_destroy(&c)
	n := straighten_strips(wall, &c, STRAIGHTEN_LIMIT)
	// Flips, and the long sides: the vertices at the bottom and top radius.
	flips := 0
	for t in 0 ..< triangle_count(wall) {
		q0, q1, q2 := c.uvs[c.uv_index[3 * t]], c.uvs[c.uv_index[3 * t + 1]], c.uvs[c.uv_index[3 * t + 2]]
		if linalg.cross(q1 - q0, q2 - q0) <= 0 do flips += 1
	}
	lo_y, hi_y := [2]f32{max(f32), -max(f32)}, [2]f32{max(f32), -max(f32)}
	for v, i in c.src {
		z := wall.positions[v].z
		y := c.uvs[i].y
		if z < 0.001 { lo_y = {min(lo_y[0], y), max(lo_y[1], y)} }
		if z > 0.099 { hi_y = {min(hi_y[0], y), max(hi_y[1], y)} }
	}
	straight := lo_y[1] - lo_y[0] < 1e-5 && hi_y[1] - hi_y[0] < 1e-5 && abs(hi_y[0] - lo_y[0]) > 0.09
	check(failures, n == 1 && c.straight != nil && c.straight[0] && flips == 0 && straight, "leaning wall: %d straightened (1), %d flipped (0), sides on lines: bottom spread %.2g, top spread %.2g, apart %.3f", n, flips, lo_y[1] - lo_y[0], hi_y[1] - hi_y[0], abs(hi_y[0] - lo_y[0]))
	// Stretch after packing (measure): within the limit.
	p := DEFAULT_UNWRAP
	p.resolution, p.pack_cuts = 512, .Off
	r: Unwrap_Result
	err := pack_uv_charts(wall, c, p, &r)
	defer unwrap_result_destroy(&r)
	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	for q in r.uvs { lo = {min(lo.x, q.x), min(lo.y, q.y)}; hi = {max(hi.x, q.x), max(hi.y, q.y)} }
	check(failures, err == "" && r.stretch_max < 1.06 && hi.x - lo.x > 10 * (hi.y - lo.y), "packed horizontal: %.3f x %.3f of the square, worst stretch %.3f (under 1.06)", hi.x - lo.x, hi.y - lo.y, r.stretch_max)
	// Deterministic.
	c2 := chart_of(wall)
	defer uv_charts_destroy(&c2)
	straighten_strips(wall, &c2, STRAIGHTEN_LIMIT)
	same := len(c.uvs) == len(c2.uvs)
	if same do for i in 0 ..< len(c.uvs) do if transmute([2]u32)c.uvs[i] != transmute([2]u32)c2.uvs[i] { same = false; break }
	check(failures, same, "the same UVs twice")
	// A wide flat ring: too curved, kept as it is.
	ring := band(1, 1.5, 0, 0)
	defer mesh_destroy(&ring)
	cr := chart_of(ring)
	defer uv_charts_destroy(&cr)
	before := make([][2]f32, len(cr.uvs), context.temp_allocator)
	copy(before, cr.uvs[:])
	nr := straighten_strips(ring, &cr, STRAIGHTEN_LIMIT)
	unchanged := true
	for q, i in before do if q != cr.uvs[i] do unchanged = false
	check(failures, nr == 0 && unchanged, "wide flat ring: %d straightened (0), UVs unchanged %v", nr, unchanged)
}
