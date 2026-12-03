package ozone

// Supernodal (multifrontal) LDL^T for big systems: the same factorization as
// cholesky.odin's up-looking one, but on dense blocks.
//
// Columns of L with the same pattern below the diagonal (chains in the
// elimination tree, above all the separators of the nested dissection) form
// a supernode. Each supernode is factored as one dense "frontal" matrix:
//   1. assemble its columns of A and the update matrices of its children
//      (extend-add, children in ascending order);
//   2. eliminate its own columns (dense, right-looking, in panels);
//   3. what remains of the front is the update matrix for its parent.
// Duff & Reid 1983 (multifrontal method); Liu, "The multifrontal method for
// sparse matrix solution", SIAM Review 1992; supernode amalgamation with a
// bounded share of explicit zeros as described by Ashcraft & Grimes 1989.
// Written from those descriptions; no code taken from any library.
//
// Threads, without changing a single bit of the result:
//   - independent subtrees of the supernode tree are factored at the same
//     time (each subtree by one thread, in its own column order);
//   - inside a big front, the columns of the trailing update are shared out.
// Every entry is computed by the same operations in the same order whatever
// the thread count: an entry F(i,k) receives the updates of the pivots
// t = 0, 1, 2, ... in ascending order, as F(i,k) -= (L(k,t) d(t)) L(i,t);
// children are added in ascending order. So results are identical with 1 or
// 32 threads.

import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:sync"
import "core:thread"
// Only used on amd64 (AVX detection); @(require) keeps -vet quiet on arm64.
@(require) import sysinfo "core:sys/info"

// Systems with at least this many unknowns use the supernodal factorization.
SUPERNODAL_MIN :: 4000

@(private = "file")
PANEL :: 64 // pivots per panel in a front

Supernodal :: struct {
	ns:      int,
	first:   []i32, // ns + 1: supernode s has columns first[s] ..< first[s+1]
	rptr:    []i32, // ns + 1, into rows
	rows:    []i32, // per supernode: its own columns, then the rows below them, ascending
	lptr:    []int, // ns + 1, into lx
	lx:      []f64, // per supernode an m x w block of L, column-major (unit diagonal not used)
	sparent: []i32, // parent supernode, -1 for roots
	cptr:    []i32, // ns + 1, into child
	child:   []i32, // children of each supernode, ascending
	size:    []i32, // supernodes in the subtree of s (s - size + 1 ..= s, postorder)
	work:    []f64, // estimated flops of the subtree of s
	// Lower triangle of C by column: rows r >= j and where the value is in c.values.
	low_ptr: []i32,
	low_row: []i32,
	low_src: []i32,
	y:       []f64, // solve workspace
	// Per supernode s with a parent: where its rows below its columns sit in
	// the parent's rows (relptr[s] ..< relptr[s+1]); the same ranges hold the
	// update vectors of the solve.
	relptr:  []i32,
	rel:     []i32,
	upd:     []f64,
}

supernodal_destroy :: proc(sn: ^Supernodal) {
	delete(sn.first); delete(sn.rptr); delete(sn.rows); delete(sn.lptr); delete(sn.lx)
	delete(sn.sparent); delete(sn.cptr); delete(sn.child); delete(sn.size); delete(sn.work)
	delete(sn.low_ptr); delete(sn.low_row); delete(sn.low_src); delete(sn.y)
	delete(sn.relptr); delete(sn.rel); delete(sn.upd)
	sn^ = {}
}

supernodal_nnz :: proc(sn: ^Supernodal) -> int {
	total := 0
	for s in 0 ..< sn.ns {
		w := int(sn.first[s + 1] - sn.first[s])
		m := int(sn.rptr[s + 1] - sn.rptr[s])
		total += m * w - w * (w + 1) / 2
	}
	return total
}

// Postorder of a forest given by parent pointers (children in ascending
// order): post[k] = the node that goes to position k.
etree_postorder :: proc(parent: []i32) -> []i32 {
	n := len(parent)
	head := make([]i32, n)
	defer delete(head)
	next := make([]i32, n)
	defer delete(next)
	slice.fill(head, -1)
	for j := n - 1; j >= 0; j -= 1 do if p := parent[j]; p >= 0 {
		next[j] = head[p]
		head[p] = i32(j)
	}
	post := make([]i32, n)
	stack := make([dynamic]i32)
	defer delete(stack)
	k := 0
	for r in 0 ..< n {
		if parent[r] >= 0 do continue
		append(&stack, i32(r))
		for len(stack) > 0 {
			v := stack[len(stack) - 1]
			if c := head[v]; c >= 0 {
				head[v] = next[c] // take the next child once
				append(&stack, c)
			} else {
				pop(&stack)
				post[k] = v
				k += 1
			}
		}
	}
	return post
}

// Supernodes, their row patterns and the storage of L. The elimination tree
// must already be in postorder (cholesky_analyze renumbers it).
supernodal_analyze :: proc(ch: ^Cholesky) {
	n := ch.n
	parent, cc := ch.parent, ch.l_len
	nchild := make([]i32, n)
	defer delete(nchild)
	for j in 0 ..< n do if parent[j] >= 0 do nchild[parent[j]] += 1

	// Fundamental supernodes: j joins j - 1 when j is its parent, its only
	// child, and its column has the same pattern minus the diagonal.
	starts := make([dynamic]i32)
	defer delete(starts)
	for j in 0 ..< n {
		if j > 0 && parent[j - 1] == i32(j) && cc[j] == cc[j - 1] - 1 && nchild[j] == 1 do continue
		append(&starts, i32(j))
	}
	ns0 := len(starts)
	append(&starts, i32(n))
	col_sn := make([]i32, n)
	defer delete(col_sn)
	for s in 0 ..< ns0 do for j in starts[s] ..< starts[s + 1] do col_sn[j] = i32(s)

	// Amalgamation: a supernode whose last column is followed directly by its
	// parent's first joins the parent when that adds few explicit zeros
	// (small blocks are slow; a few zeros cost less).
	fst := make([]i32, ns0)
	defer delete(fst)
	wd := make([]int, ns0)
	defer delete(wd)
	mm := make([]int, ns0)
	defer delete(mm)
	nz := make([]int, ns0)
	defer delete(nz)
	dead := make([]bool, ns0)
	defer delete(dead)
	for s in 0 ..< ns0 {
		fst[s] = starts[s]
		wd[s] = int(starts[s + 1] - starts[s])
		mm[s] = wd[s] + int(cc[starts[s + 1] - 1])
		nz[s] = wd[s] * mm[s] - wd[s] * (wd[s] - 1) / 2
	}
	for s in 0 ..< ns0 {
		last := starts[s + 1] - 1
		pc := parent[last]
		if pc < 0 do continue
		p := col_sn[pc]
		if fst[p] != last + 1 do continue
		w := wd[s] + wd[p]
		m := wd[s] + mm[p]
		entries := w * m - w * (w - 1) / 2
		zeros := f64(entries - nz[s] - nz[p]) / f64(entries)
		merge := w <= 4 || (w <= 16 && zeros < 0.8) || (w <= 48 && zeros < 0.1) || zeros < 0.05
		if !merge do continue
		fst[p] = fst[s]
		wd[p], mm[p], nz[p] = w, m, nz[s] + nz[p]
		dead[s] = true
	}

	sn := new(Supernodal)
	ch.sn = sn
	first := make([dynamic]i32)
	for s in 0 ..< ns0 do if !dead[s] do append(&first, fst[s])
	ns := len(first)
	append(&first, i32(n))
	sn.ns = ns
	sn.first = first[:]
	for s in 0 ..< ns do for j in first[s] ..< first[s + 1] do col_sn[j] = i32(s)
	sn.sparent = make([]i32, ns)
	for s in 0 ..< ns {
		pc := parent[first[s + 1] - 1]
		sn.sparent[s] = pc < 0 ? -1 : col_sn[pc]
	}
	// Children lists, ascending.
	sn.cptr = make([]i32, ns + 1)
	for s in 0 ..< ns do if p := sn.sparent[s]; p >= 0 do sn.cptr[p + 1] += 1
	for s in 0 ..< ns do sn.cptr[s + 1] += sn.cptr[s]
	sn.child = make([]i32, sn.cptr[ns])
	fill := make([]i32, ns)
	defer delete(fill)
	copy(fill, sn.cptr[:ns])
	for s in 0 ..< ns do if p := sn.sparent[s]; p >= 0 { sn.child[fill[p]] = i32(s); fill[p] += 1 }

	// Lower triangle of C, by column (C is stored upper, by column).
	c := ch.c
	sn.low_ptr = make([]i32, n + 1)
	for r in 0 ..< n do for p in c.col_ptr[r] ..< c.col_ptr[r + 1] do sn.low_ptr[c.row_idx[p] + 1] += 1
	for j in 0 ..< n do sn.low_ptr[j + 1] += sn.low_ptr[j]
	sn.low_row = make([]i32, sn.low_ptr[n])
	sn.low_src = make([]i32, sn.low_ptr[n])
	lfill := make([]i32, n)
	defer delete(lfill)
	copy(lfill, sn.low_ptr[:n])
	for r in 0 ..< n do for p in c.col_ptr[r] ..< c.col_ptr[r + 1] {
		j := c.row_idx[p]
		sn.low_row[lfill[j]] = i32(r)
		sn.low_src[lfill[j]] = p
		lfill[j] += 1
	}

	// Row patterns: own columns, then the union of the children's rows below
	// them and A's rows below them.
	rows := make([dynamic]i32)
	sn.rptr = make([]i32, ns + 1)
	mark := make([]i32, n)
	defer delete(mark)
	slice.fill(mark, -1)
	below := make([dynamic]i32)
	defer delete(below)
	for s in 0 ..< ns {
		f, l := first[s], first[s + 1] // columns f ..< l
		clear(&below)
		for ci in sn.cptr[s] ..< sn.cptr[s + 1] {
			ch_ := sn.child[ci]
			for q in sn.rptr[ch_] ..< sn.rptr[ch_ + 1] {
				r := rows[q]
				if r >= l && mark[r] != i32(s) { mark[r] = i32(s); append(&below, r) }
			}
		}
		for j in f ..< l do for q in sn.low_ptr[j] ..< sn.low_ptr[j + 1] {
			r := sn.low_row[q]
			if r >= l && mark[r] != i32(s) { mark[r] = i32(s); append(&below, r) }
		}
		slice.sort(below[:])
		for j in f ..< l do append(&rows, j)
		append(&rows, ..below[:])
		sn.rptr[s + 1] = i32(len(rows))
	}
	sn.rows = rows[:]

	sn.lptr = make([]int, ns + 1)
	sn.size = make([]i32, ns)
	sn.work = make([]f64, ns)
	for s in 0 ..< ns {
		w := int(first[s + 1] - first[s])
		m := int(sn.rptr[s + 1] - sn.rptr[s])
		sn.lptr[s + 1] = sn.lptr[s] + m * w
		sn.size[s] += 1
		sn.work[s] += f64(w) * f64(m) * f64(m)
		if p := sn.sparent[s]; p >= 0 { sn.size[p] += sn.size[s]; sn.work[p] += sn.work[s] }
	}
	sn.lx = make([]f64, sn.lptr[ns])
	sn.relptr = make([]i32, ns + 1)
	for s in 0 ..< ns {
		below := sn.rptr[s + 1] - sn.rptr[s] - (first[s + 1] - first[s])
		sn.relptr[s + 1] = sn.relptr[s] + (sn.sparent[s] >= 0 ? below : 0)
	}
	sn.rel = make([]i32, sn.relptr[ns])
	sn.upd = make([]f64, sn.relptr[ns])
	for s in 0 ..< ns {
		p := sn.sparent[s]
		if p < 0 do continue
		w := first[s + 1] - first[s]
		Rc := sn.rows[sn.rptr[s] + w:sn.rptr[s + 1]]
		Rp := sn.rows[sn.rptr[p]:sn.rptr[p + 1]]
		q: i32 = 0
		for r, k in Rc {
			for Rp[q] != r do q += 1
			sn.rel[int(sn.relptr[s]) + k] = q
		}
	}
	sn.y = make([]f64, n)
	ch.d = make([]f64, n)
}

// ---------------------------------------------------------------------------
// Threads for the factorization

// Pieces being cut and flattened right now (cut.odin): the solver uses the
// cores they leave idle. Only the speed depends on it, never the result.
solver_busy: int

@(private = "file")
solver_threads_override := -2 // OZONE_SOLVER_THREADS (for tests); -2 not read yet, -1 not set

@(private = "file")
solver_thread_budget :: proc() -> int {
	if sync.atomic_load(&solver_threads_override) == -2 {
		v := -1
		if s := os.get_env("OZONE_SOLVER_THREADS", context.temp_allocator); s != "" {
			if x, ok := strconv.parse_int(s); ok do v = clamp(x, 1, 64)
		}
		sync.atomic_store(&solver_threads_override, v)
	}
	if o := sync.atomic_load(&solver_threads_override); o > 0 do return o
	cores := clamp(os.get_processor_core_count(), 1, 32)
	busy := sync.atomic_load(&solver_busy)
	return clamp(cores - busy + 1, 1, cores)
}

@(private = "file")
Team :: struct {
	n:       int,
	threads: []^thread.Thread,
	args:    []Team_Arg,
	start:   sync.Barrier,
	done:    sync.Barrier,
	job:     proc(data: rawptr, worker: int),
	data:    rawptr,
	quit:    bool,
}

@(private = "file")
Team_Arg :: struct {
	team:  ^Team,
	index: int,
}

@(private = "file")
team_loop :: proc(a: ^Team_Arg) {
	t := a.team
	for {
		sync.barrier_wait(&t.start)
		if t.quit do return
		t.job(t.data, a.index)
		sync.barrier_wait(&t.done)
	}
}

@(private = "file")
team_begin :: proc(t: ^Team, n: int) {
	t.n = n
	sync.barrier_init(&t.start, n)
	sync.barrier_init(&t.done, n)
	t.threads = make([]^thread.Thread, n)
	t.args = make([]Team_Arg, n)
	for i in 1 ..< n {
		t.args[i] = {team = t, index = i}
		t.threads[i] = thread.create_and_start_with_poly_data(&t.args[i], team_loop)
	}
}

// Runs job(data, i) on every member (the caller is member 0) and waits.
@(private = "file")
team_run :: proc(t: ^Team, job: proc(data: rawptr, worker: int), data: rawptr) {
	t.job, t.data = job, data
	sync.barrier_wait(&t.start)
	job(data, 0)
	sync.barrier_wait(&t.done)
}

@(private = "file")
team_end :: proc(t: ^Team) {
	t.quit = true
	sync.barrier_wait(&t.start)
	for i in 1 ..< t.n { thread.join(t.threads[i]); thread.destroy(t.threads[i]) }
	delete(t.threads)
	delete(t.args)
}

// ---------------------------------------------------------------------------
// Numeric factorization

// Applies the pivots t0 ..< t1 to the columns k0 ..< k1 of a front (ld m),
// rows i >= k: F(i,k) -= (L(k,t) d(t)) L(i,t), t ascending.
// Compiled twice: with AVX where the processor has it, else plain SSE2. Both
// do the same IEEE operations on every entry (no fused multiply-add), so the
// results are the same on every machine.
@(private = "file")
apply_pivots :: proc "contextless" (F: []f64, m, k0, k1, t0, t1: int, d: []f64) {
	when ODIN_ARCH == .amd64 {
		if has_avx { apply_pivots_avx(F, m, k0, k1, t0, t1, d); return }
	}
	apply_pivots_sse(F, m, k0, k1, t0, t1, d)
}

when ODIN_ARCH == .amd64 {
	@(private = "file", enable_target_feature = "avx")
	apply_pivots_avx :: #force_no_inline proc "contextless" (F: []f64, m, k0, k1, t0, t1: int, d: []f64) {
		apply_pivots_body(F, m, k0, k1, t0, t1, d)
	}

	@(private = "file")
	has_avx: bool

	@(init, private = "file")
	detect_avx :: proc "contextless" () {
		has_avx = .avx in sysinfo.cpu_features()
	}
}

// Without AVX (and on other processors, e.g. arm64): the same operations.
@(private = "file")
apply_pivots_sse :: #force_no_inline proc "contextless" (F: []f64, m, k0, k1, t0, t1: int, d: []f64) {
	apply_pivots_body(F, m, k0, k1, t0, t1, d)
}

@(private = "file")
apply_pivots_body :: #force_inline proc "contextless" (F: []f64, m, k0, k1, t0, t1: int, d: []f64) #no_bounds_check {
	// Four columns at a time: each L(i,t) is loaded once for all four. The
	// operations on every entry are the same as one column at a time (a zero
	// coefficient is skipped only when all four are zero, which changes at
	// most the sign of a zero), and the grouping starts at k0, so it is the
	// same for any split of the columns into multiples of four.
	k := k0
	for ; k + 4 <= k1; k += 4 {
		c0 := F[k * m:(k + 1) * m]
		c1 := F[(k + 1) * m:(k + 2) * m]
		c2 := F[(k + 2) * m:(k + 3) * m]
		c3 := F[(k + 3) * m:(k + 4) * m]
		for t in t0 ..< t1 {
			colt := F[t * m:(t + 1) * m]
			a0 := colt[k] * d[t]
			a1 := colt[k + 1] * d[t]
			a2 := colt[k + 2] * d[t]
			a3 := colt[k + 3] * d[t]
			if a0 == 0 && a1 == 0 && a2 == 0 && a3 == 0 do continue
			// The triangle on top: column k + j starts at row k + j.
			c0[k] -= a0 * colt[k]
			c0[k + 1] -= a0 * colt[k + 1]
			c1[k + 1] -= a1 * colt[k + 1]
			c0[k + 2] -= a0 * colt[k + 2]
			c1[k + 2] -= a1 * colt[k + 2]
			c2[k + 2] -= a2 * colt[k + 2]
			for i in k + 3 ..< m {
				l := colt[i]
				c0[i] -= a0 * l
				c1[i] -= a1 * l
				c2[i] -= a2 * l
				c3[i] -= a3 * l
			}
		}
	}
	for ; k < k1; k += 1 {
		colk := F[k * m:(k + 1) * m]
		for t in t0 ..< t1 {
			coef := F[k + t * m] * d[t]
			if coef == 0 do continue
			colt := F[t * m:(t + 1) * m]
			for i in k ..< m do colk[i] -= coef * colt[i]
		}
	}
}

@(private = "file")
Trailing_Job :: struct {
	F:      []f64,
	m:      int,
	k0:     int,
	t0, t1: int,
	d:      []f64,
	next:   int, // atomic: next chunk of columns
}

@(private = "file")
TRAIL_CHUNK :: 8

@(private = "file")
trailing_job :: proc(data: rawptr, worker: int) {
	j := (^Trailing_Job)(data)
	for {
		c := sync.atomic_add(&j.next, 1)
		k := j.k0 + c * TRAIL_CHUNK
		if k >= j.m do return
		apply_pivots(j.F, j.m, k, min(k + TRAIL_CHUNK, j.m), j.t0, j.t1, j.d)
	}
}

// Eliminates the first w columns of an m x m front (lower triangle, column-
// major). Columns 0 ..< w become L (scaled by the pivots), d gets the pivots;
// the rest of the front is the update matrix. False on a zero or non-finite pivot.
@(private = "file")
front_eliminate :: proc(F: []f64, m, w: int, d: []f64, team: ^Team) -> bool #no_bounds_check {
	for t0 := 0; t0 < w; t0 += PANEL {
		t1 := min(t0 + PANEL, w)
		for t in t0 ..< t1 {
			dt := F[t + t * m]
			if dt == 0 || math.is_nan(dt) || math.is_inf(dt) do return false
			d[t] = dt
			colt := F[t * m:(t + 1) * m]
			for i in t + 1 ..< m do colt[i] /= dt
			apply_pivots(F, m, t + 1, t1, t, t + 1, d)
		}
		rest := m - t1
		if rest <= 0 do continue
		if team != nil && f64(rest) * f64(rest) * f64(t1 - t0) > 4e6 {
			job := Trailing_Job{F = F, m = m, k0 = t1, t0 = t0, t1 = t1, d = d}
			team_run(team, trailing_job, &job)
		} else {
			apply_pivots(F, m, t1, m, t0, t1, d)
		}
	}
	return true
}

// Factors supernode s: assemble, eliminate, keep L, leave the update matrix
// in fronts[s] for the parent.
@(private = "file")
factor_supernode :: proc(ch: ^Cholesky, s: int, fronts: [][]f64, team: ^Team, ws: ^[dynamic]f64) -> bool #no_bounds_check {
	sn := ch.sn
	f := int(sn.first[s])
	w := int(sn.first[s + 1]) - f
	R := sn.rows[sn.rptr[s]:sn.rptr[s + 1]]
	m := len(R)
	// The front lives in this thread's workspace; only its lower triangle is used.
	if len(ws) < m * m do resize(ws, m * m)
	F := ws[:m * m]
	for k in 0 ..< m do slice.zero(F[k * m + k:(k + 1) * m])
	// Columns of A.
	for jj in 0 ..< w {
		j := f + jj
		q := jj
		col := F[jj * m:(jj + 1) * m]
		for idx in sn.low_ptr[j] ..< sn.low_ptr[j + 1] {
			r := sn.low_row[idx]
			for R[q] != r do q += 1
			col[q] += ch.c.values[sn.low_src[idx]]
		}
	}
	// Children's update matrices.
	pos := make([dynamic]i32)
	defer delete(pos)
	for ci in sn.cptr[s] ..< sn.cptr[s + 1] {
		c := int(sn.child[ci])
		Fc := fronts[c]
		if Fc == nil do continue
		wc := int(sn.first[c + 1] - sn.first[c])
		Rc := sn.rows[sn.rptr[c]:sn.rptr[c + 1]]
		mc := len(Rc)
		mu := mc - wc
		resize(&pos, mu)
		q := 0
		for k in 0 ..< mu {
			r := Rc[wc + k]
			for R[q] != r do q += 1
			pos[k] = i32(q)
		}
		// The child's update matrix is packed: its lower triangle, by column.
		off := 0
		for kk in 0 ..< mu {
			dst := F[int(pos[kk]) * m:(int(pos[kk]) + 1) * m]
			src := Fc[off:off + mu - kk]
			for ii in kk ..< mu do dst[pos[ii]] += src[ii - kk]
			off += mu - kk
		}
		delete(Fc)
		fronts[c] = nil
	}
	if !front_eliminate(F, m, w, ch.d[f:f + w], team) do return false
	copy(sn.lx[sn.lptr[s]:sn.lptr[s + 1]], F[:m * w])
	if sn.sparent[s] >= 0 && m > w {
		mu := m - w
		U := make([]f64, mu * (mu + 1) / 2)
		off := 0
		for kk in 0 ..< mu {
			copy(U[off:off + mu - kk], F[(w + kk) * m + w + kk:(w + kk + 1) * m])
			off += mu - kk
		}
		fronts[s] = U
	}
	return true
}

@(private = "file")
Subtree_Job :: struct {
	ch:     ^Cholesky,
	fronts: [][]f64,
	tasks:  []i32,
	next:   int, // atomic
	failed: bool, // atomic
}

@(private = "file")
subtree_job :: proc(data: rawptr, worker: int) {
	j := (^Subtree_Job)(data)
	sn := j.ch.sn
	ws := make([dynamic]f64)
	defer delete(ws)
	for {
		i := sync.atomic_add(&j.next, 1)
		if i >= len(j.tasks) do return
		s := int(j.tasks[i])
		for x in s - int(sn.size[s]) + 1 ..= s {
			if sync.atomic_load(&j.failed) do return
			if !factor_supernode(j.ch, x, j.fronts, nil, &ws) do sync.atomic_store(&j.failed, true)
		}
	}
}

supernodal_factor :: proc(ch: ^Cholesky) -> bool {
	sn := ch.sn
	ns := sn.ns
	fronts := make([][]f64, ns)
	defer {
		for f in fronts do delete(f)
		delete(fronts)
	}
	total: f64
	for s in 0 ..< ns do if sn.sparent[s] < 0 do total += sn.work[s]
	ws := make([dynamic]f64)
	defer delete(ws)
	threads := solver_thread_budget()
	if threads <= 1 || total < 2e7 {
		for s in 0 ..< ns do if !factor_supernode(ch, s, fronts, nil, &ws) do return false
		return true
	}
	team: Team
	team_begin(&team, threads)
	defer team_end(&team)

	// Independent subtrees first, each by one thread; the supernodes above
	// them (the big separators) after, with the threads inside each front.
	tasks, top := plan_subtrees(sn, threads)
	defer { delete(tasks); delete(top) }
	job := Subtree_Job{ch = ch, fronts = fronts, tasks = tasks}
	team_run(&team, subtree_job, &job)
	if job.failed do return false
	for s in 0 ..< ns do if top[s] {
		if !factor_supernode(ch, s, fronts, &team, &ws) do return false
	}
	return true
}

// Splits the supernode tree for `threads` threads: subtrees of at most a
// quarter of a thread's share of the work (biggest first), and the
// supernodes above them (top).
@(private = "file")
plan_subtrees :: proc(sn: ^Supernodal, threads: int) -> (tasks: []i32, top: []bool) {
	ns := sn.ns
	total: f64
	for s in 0 ..< ns do if sn.sparent[s] < 0 do total += sn.work[s]
	limit := total / f64(4 * threads)
	top = make([]bool, ns)
	list := make([dynamic]i32)
	queue := make([dynamic]i32)
	defer delete(queue)
	for s in 0 ..< ns do if sn.sparent[s] < 0 do append(&queue, i32(s))
	for h := 0; h < len(queue); h += 1 {
		s := queue[h]
		if sn.work[s] <= limit || sn.cptr[s] == sn.cptr[s + 1] {
			append(&list, s)
			continue
		}
		top[s] = true
		for ci in sn.cptr[s] ..< sn.cptr[s + 1] do append(&queue, sn.child[ci])
	}
	Task_Order :: struct { work: f64, s: i32 }
	order := make([]Task_Order, len(list))
	defer delete(order)
	for t, i in list do order[i] = {sn.work[t], t}
	slice.sort_by(order, proc(a, b: Task_Order) -> bool { return a.work > b.work || (a.work == b.work && a.s < b.s) })
	for o, i in order do list[i] = o.s
	return list[:], top
}

// Solves A x = b with the supernodal factor (x and b may be the same slice).
//
// Forward, in the multifrontal way: each supernode adds its children's
// update vectors (ascending) to its own right-hand side, eliminates its
// columns and leaves an update vector for its parent. Backward, each
// supernode reads its rows below from its ancestors. Every value is computed
// the same way whatever the order of independent subtrees, so big systems
// solve subtrees on threads with the same bits as one thread.
supernodal_solve :: proc(ch: ^Cholesky, b, x: []f64) {
	sn := ch.sn
	n := ch.n
	y := sn.y
	perm := ch.order.perm
	for k in 0 ..< n do y[k] = b[perm[k]]
	threads := solver_thread_budget()
	if threads <= 1 || len(sn.lx) < 2_000_000 {
		g := make([dynamic]f64)
		defer delete(g)
		for s in 0 ..< sn.ns do solve_forward(ch, s, &g)
		for s := sn.ns - 1; s >= 0; s -= 1 do solve_backward(ch, s, &g)
	} else {
		tasks, top := plan_subtrees(sn, threads)
		defer { delete(tasks); delete(top) }
		team: Team
		team_begin(&team, threads)
		defer team_end(&team)
		job := Solve_Job{ch = ch, tasks = tasks, forward = true}
		team_run(&team, solve_job, &job)
		g := make([dynamic]f64)
		defer delete(g)
		for s in 0 ..< sn.ns do if top[s] do solve_forward(ch, s, &g)
		for s := sn.ns - 1; s >= 0; s -= 1 do if top[s] do solve_backward(ch, s, &g)
		job = Solve_Job{ch = ch, tasks = tasks, forward = false}
		team_run(&team, solve_job, &job)
	}
	for k in 0 ..< n do x[perm[k]] = y[k]
}

@(private = "file")
Solve_Job :: struct {
	ch:      ^Cholesky,
	tasks:   []i32,
	forward: bool,
	next:    int, // atomic
}

@(private = "file")
solve_job :: proc(data: rawptr, worker: int) {
	j := (^Solve_Job)(data)
	sn := j.ch.sn
	g := make([dynamic]f64)
	defer delete(g)
	for {
		i := sync.atomic_add(&j.next, 1)
		if i >= len(j.tasks) do return
		s := int(j.tasks[i])
		lo := s - int(sn.size[s]) + 1
		if j.forward {
			for x in lo ..= s do solve_forward(j.ch, x, &g)
		} else {
			for x := s; x >= lo; x -= 1 do solve_backward(j.ch, x, &g)
		}
	}
}

@(private = "file")
solve_forward :: proc(ch: ^Cholesky, s: int, g: ^[dynamic]f64) #no_bounds_check {
	sn := ch.sn
	y := sn.y
	f := int(sn.first[s])
	w := int(sn.first[s + 1]) - f
	m := int(sn.rptr[s + 1] - sn.rptr[s])
	L := sn.lx[sn.lptr[s]:sn.lptr[s + 1]]
	resize(g, m)
	for i in 0 ..< w do g[i] = y[f + i]
	for i in w ..< m do g[i] = 0
	for ci in sn.cptr[s] ..< sn.cptr[s + 1] {
		c := sn.child[ci]
		u := sn.upd[sn.relptr[c]:sn.relptr[c + 1]]
		pos := sn.rel[sn.relptr[c]:sn.relptr[c + 1]]
		for v, k in u do g[pos[k]] += v
	}
	for jj in 0 ..< w {
		gj := g[jj]
		if gj == 0 do continue
		col := L[jj * m:(jj + 1) * m]
		for ii in jj + 1 ..< m do g[ii] -= col[ii] * gj
	}
	for i in 0 ..< w do y[f + i] = g[i] / ch.d[f + i]
	if sn.sparent[s] >= 0 do copy(sn.upd[sn.relptr[s]:sn.relptr[s + 1]], g[w:m])
}

@(private = "file")
solve_backward :: proc(ch: ^Cholesky, s: int, g: ^[dynamic]f64) #no_bounds_check {
	sn := ch.sn
	y := sn.y
	f := int(sn.first[s])
	w := int(sn.first[s + 1]) - f
	R := sn.rows[sn.rptr[s]:sn.rptr[s + 1]]
	m := len(R)
	L := sn.lx[sn.lptr[s]:sn.lptr[s + 1]]
	resize(g, m)
	for r, i in R do g[i] = y[r]
	for jj := w - 1; jj >= 0; jj -= 1 {
		col := L[jj * m:(jj + 1) * m]
		// Four running sums: one would wait on every add.
		s0, s1, s2, s3: f64
		ii := jj + 1
		for ; ii + 4 <= m; ii += 4 {
			s0 += col[ii] * g[ii]
			s1 += col[ii + 1] * g[ii + 1]
			s2 += col[ii + 2] * g[ii + 2]
			s3 += col[ii + 3] * g[ii + 3]
		}
		for ; ii < m; ii += 1 do s0 += col[ii] * g[ii]
		g[jj] -= (s0 + s1) + (s2 + s3)
	}
	for i in 0 ..< w do y[f + i] = g[i]
}

// For tests: the solver's thread count (0: automatic).
solver_set_threads :: proc(n: int) {
	sync.atomic_store(&solver_threads_override, n > 0 ? n : -1)
}
