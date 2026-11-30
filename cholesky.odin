package ozone

// Sparse LDL^T factorization of a symmetric matrix: A = P^T L D L^T P.
//
// Three phases, so repeated solves only pay for what changed:
//   analyze  - fill-reducing ordering (ordering.odin), elimination tree and
//              the size of every column of L. Depends on the pattern only.
//   factor   - the numbers. Run again whenever the values change but the
//              pattern does not (every SLIM iteration, every slider move).
//   solve    - two triangular solves and a diagonal scale.
//
// Algorithm: up-looking factorization. Row k of L is a sparse triangular
// solve whose pattern is the "reach" of column k of A in the elimination
// tree, so the work is proportional to the flops of the factorization.
// Written from the descriptions in Liu, "The role of elimination trees in
// sparse factorization" (SIMAX 1990), and Davis, "Direct Methods for Sparse
// Linear Systems" (SIAM 2006), ch. 4 - no code taken from any library.
//
// LDL^T (rather than L L^T) needs no square roots and also works for
// symmetric quasi-definite systems (e.g. with constraints).

import "core:math"
import "core:slice"

Cholesky :: struct {
	n:      int,
	order:  Ordering,
	// C = P A P^T, upper triangle by column, and where each entry of A goes.
	c:      Sym_Matrix,
	a_to_c: []i32,
	parent: []i32, // elimination tree; -1 for roots
	l_ptr:  []i32, // column starts of L (strictly lower part)
	l_row:  []i32,
	l_val:  []f64,
	d:      []f64,
	// workspace for factor and solve
	l_len:   []i32,
	flag:    []i32,
	pattern: []i32,
	y:       []f64,
	ok:      bool,
	sn:      ^Supernodal, // dense-block factor for big systems (supernodal.odin); nil otherwise
}

cholesky_destroy :: proc(ch: ^Cholesky) {
	ordering_destroy(&ch.order)
	sym_matrix_destroy(&ch.c)
	delete(ch.a_to_c); delete(ch.parent); delete(ch.l_ptr); delete(ch.l_row); delete(ch.l_val); delete(ch.d)
	delete(ch.l_len); delete(ch.flag); delete(ch.pattern); delete(ch.y)
	if ch.sn != nil { supernodal_destroy(ch.sn); free(ch.sn) }
	ch^ = {}
}

cholesky_nnz :: proc(ch: Cholesky) -> int { return ch.sn != nil ? supernodal_nnz(ch.sn) : int(ch.l_ptr[ch.n]) }

// Pattern-only work: ordering, permuted pattern, elimination tree, column counts.
// `block` > 1: unknowns come in groups (e.g. u and v of one vertex at 2i and
// 2i + 1). The ordering then works on the groups and keeps each group
// together, which gives less fill for such systems.
cholesky_analyze :: proc(a: Sym_Matrix, reorder := true, block := 1) -> (ch: Cholesky) {
	n := a.n
	ch.n = n
	if reorder && block > 1 && n % block == 0 {
		g := graph_from_sym_blocked(a, block)
		defer graph_destroy(&g)
		go := nested_dissection(g)
		defer ordering_destroy(&go)
		ch.order.perm = make([]i32, n)
		ch.order.iperm = make([]i32, n)
		for v, k in go.perm do for c in 0 ..< block do ch.order.perm[block * k + c] = v * i32(block) + i32(c)
		for p, i in ch.order.perm do ch.order.iperm[p] = i32(i)
	} else if reorder {
		g := graph_from_sym(a)
		defer graph_destroy(&g)
		ch.order = nested_dissection(g)
	} else {
		// Natural order: for tests and comparisons.
		ch.order.perm = make([]i32, n)
		ch.order.iperm = make([]i32, n)
		for i in 0 ..< n { ch.order.perm[i] = i32(i); ch.order.iperm[i] = i32(i) }
	}
	cholesky_pattern(&ch, a)
	if reorder && n >= SUPERNODAL_MIN {
		// Big systems: dense blocks (supernodal.odin). Renumber in a postorder
		// of the elimination tree first, so each subtree is a range of columns
		// and chains of columns with the same pattern sit next to each other.
		post := etree_postorder(ch.parent)
		defer delete(post)
		old := ch.order.perm
		ch.order.perm = make([]i32, n)
		for k in 0 ..< n do ch.order.perm[k] = old[post[k]]
		delete(old)
		for p, i in ch.order.perm do ch.order.iperm[p] = i32(i)
		delete(ch.c.col_ptr); delete(ch.c.row_idx); delete(ch.c.values); delete(ch.a_to_c); delete(ch.parent); delete(ch.l_len)
		cholesky_pattern(&ch, a)
		supernodal_analyze(&ch)
		return
	}
	ch.flag = make([]i32, n)
	ch.pattern = make([]i32, n)
	ch.y = make([]f64, n)
	ch.l_ptr = make([]i32, n + 1)
	for k in 0 ..< n do ch.l_ptr[k + 1] = ch.l_ptr[k] + ch.l_len[k]
	ch.l_row = make([]i32, ch.l_ptr[n])
	ch.l_val = make([]f64, ch.l_ptr[n])
	ch.d = make([]f64, n)
	return
}

// C = P A P^T (upper, by column), where each entry of A lands, the
// elimination tree and the column counts of L, for the ordering in ch.order.
@(private = "file")
cholesky_pattern :: proc(ch: ^Cholesky, a: Sym_Matrix) {
	n := ch.n
	iperm := ch.order.iperm
	// Permuted upper pattern; remember where every entry of A lands.
	nnz := sym_nnz(a)
	ch.c.n = n
	ch.c.col_ptr = make([]i32, n + 1)
	for j in 0 ..< n do for p in a.col_ptr[j] ..< a.col_ptr[j + 1] {
		pi, pj := iperm[a.row_idx[p]], iperm[j]
		ch.c.col_ptr[max(pi, pj) + 1] += 1
	}
	for j in 0 ..< n do ch.c.col_ptr[j + 1] += ch.c.col_ptr[j]
	ch.c.row_idx = make([]i32, nnz)
	ch.c.values = make([]f64, nnz)
	ch.a_to_c = make([]i32, nnz)
	next := make([]i32, n)
	defer delete(next)
	copy(next, ch.c.col_ptr[:n])
	for j in 0 ..< n do for p in a.col_ptr[j] ..< a.col_ptr[j + 1] {
		pi, pj := iperm[a.row_idx[p]], iperm[j]
		col := max(pi, pj)
		q := next[col]
		next[col] += 1
		ch.c.row_idx[q] = min(pi, pj)
		ch.a_to_c[p] = q
	}

	// Elimination tree and column counts: for each row k, walk up the tree
	// from every A(i,k), i < k, until reaching a node already seen for k.
	ch.parent = make([]i32, n)
	ch.l_len = make([]i32, n)
	flag := make([]i32, n)
	defer delete(flag)
	for k in 0 ..< n {
		ch.parent[k] = -1
		flag[k] = i32(k)
		for p in ch.c.col_ptr[k] ..< ch.c.col_ptr[k + 1] {
			i := ch.c.row_idx[p]
			for ; flag[i] != i32(k); i = ch.parent[i] {
				if ch.parent[i] == -1 do ch.parent[i] = i32(k)
				ch.l_len[i] += 1
				flag[i] = i32(k)
			}
		}
	}
}

// Numeric factorization with the values of `a` (same pattern as analyzed).
// Returns false if a pivot is zero or not finite (singular matrix).
cholesky_factor :: proc(ch: ^Cholesky, a: Sym_Matrix) -> bool {
	n := ch.n
	for v, p in a.values do ch.c.values[ch.a_to_c[p]] = v
	if ch.sn != nil { ch.ok = supernodal_factor(ch); return ch.ok }
	c := ch.c
	y, flag, pattern := ch.y, ch.flag, ch.pattern
	slice.fill(flag, -1) // marks left by analyze or the last factor would cut walks short
	ch.ok = false
	for k in 0 ..< n {
		// Scatter column k of C into y; collect the reach of its pattern in the
		// elimination tree (topologically ordered, in pattern[top:]).
		y[k] = 0
		top := n
		flag[k] = i32(k)
		ch.l_len[k] = 0
		for p in c.col_ptr[k] ..< c.col_ptr[k + 1] {
			i := c.row_idx[p]
			y[i] += c.values[p]
			length := 0
			for ; flag[i] != i32(k); i = ch.parent[i] {
				pattern[length] = i
				length += 1
				flag[i] = i32(k)
			}
			for length > 0 {
				top -= 1
				length -= 1
				pattern[top] = pattern[length]
			}
		}
		// Row k of L: a sparse triangular solve, one column of L at a time.
		dk := y[k]
		y[k] = 0
		for ; top < n; top += 1 {
			i := pattern[top]
			yi := y[i]
			y[i] = 0
			start := ch.l_ptr[i]
			end := start + ch.l_len[i]
			for p in start ..< end do y[ch.l_row[p]] -= ch.l_val[p] * yi
			lki := yi / ch.d[i]
			dk -= lki * yi
			ch.l_row[end] = i32(k)
			ch.l_val[end] = lki
			ch.l_len[i] += 1
		}
		if dk == 0 || math.is_nan(dk) || math.is_inf(dk) do return false
		ch.d[k] = dk
	}
	ch.ok = true
	return true
}

// Solves A x = b (x and b may be the same slice).
cholesky_solve :: proc(ch: ^Cholesky, b, x: []f64) {
	n := ch.n
	if ch.sn != nil { supernodal_solve(ch, b, x); return }
	w := ch.y // free between factorizations
	perm := ch.order.perm
	for k in 0 ..< n do w[k] = b[perm[k]]
	for j in 0 ..< n {
		wj := w[j]
		for p in ch.l_ptr[j] ..< ch.l_ptr[j + 1] do w[ch.l_row[p]] -= ch.l_val[p] * wj
	}
	for j in 0 ..< n do w[j] /= ch.d[j]
	for j := n - 1; j >= 0; j -= 1 {
		s := w[j]
		for p in ch.l_ptr[j] ..< ch.l_ptr[j + 1] do s -= ch.l_val[p] * w[ch.l_row[p]]
		w[j] = s
	}
	for k in 0 ..< n do x[perm[k]] = w[k]
	slice.fill(w, 0) // factor expects a zeroed workspace
}

// Count of positive pivots, e.g. to confirm a matrix is positive definite.
cholesky_positive_pivots :: proc(ch: Cholesky) -> int {
	c := 0
	for v in ch.d do if v > 0 do c += 1
	return c
}
