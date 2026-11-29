package ozone

// Sparse symmetric matrices for the solver (see cholesky.odin).
//
// Assembly goes through triplets (row, col, value), duplicates summed, the
// way finite-element style energies are built: each triangle adds its small
// block. Only one triangle of a symmetric matrix is needed; entries on either
// side of the diagonal are folded onto the upper side (row <= col).
//
// Storage is compressed sparse column (CSC) with sorted row indices. The
// pattern can be kept and only the values refilled (Sparse_Assembly), which
// is what iterative methods like SLIM do every step.

import "core:slice"

Triplet :: struct {
	row, col: i32,
	value:    f64,
}

// Upper triangle (row <= col) of a symmetric n x n matrix, CSC.
Sym_Matrix :: struct {
	n:       int,
	col_ptr: []i32, // n + 1
	row_idx: []i32, // nnz, sorted within each column
	values:  []f64, // nnz
}

sym_matrix_destroy :: proc(a: ^Sym_Matrix) {
	delete(a.col_ptr); delete(a.row_idx); delete(a.values)
	a^ = {}
}

sym_nnz :: proc(a: Sym_Matrix) -> int { return int(a.col_ptr[a.n]) }

// Maps every triplet to its slot in the compressed matrix, so the same
// pattern can be refilled with new values without sorting again.
Sparse_Assembly :: struct {
	matrix_: Sym_Matrix,
	slot:    []i32, // per triplet: index into matrix_.values
}

sparse_assembly_destroy :: proc(s: ^Sparse_Assembly) {
	sym_matrix_destroy(&s.matrix_)
	delete(s.slot)
	s^ = {}
}

// Builds the pattern and values from triplets (any order, duplicates summed,
// lower entries folded to the upper triangle).
sparse_assemble :: proc(n: int, triplets: []Triplet) -> (s: Sparse_Assembly) {
	m := &s.matrix_
	m.n = n
	// Count per column (after folding), then bucket.
	count := make([]i32, n + 1)
	defer delete(count)
	for t in triplets {
		c := max(t.row, t.col)
		count[c + 1] += 1
	}
	for j in 0 ..< n do count[j + 1] += count[j]
	order := make([]i32, len(triplets)) // triplet indices bucketed by column
	defer delete(order)
	next := make([]i32, n)
	defer delete(next)
	copy(next, count[:n])
	for t, i in triplets {
		c := max(t.row, t.col)
		order[next[c]] = i32(i)
		next[c] += 1
	}
	// Within each column: sort by row, merge duplicates.
	m.col_ptr = make([]i32, n + 1)
	rows := make([dynamic]i32, 0, len(triplets))
	s.slot = make([]i32, len(triplets))
	for j in 0 ..< n {
		bucket := order[count[j]:count[j + 1]]
		// Insertion sort by row: columns are short (a mesh vertex has ~7 neighbours).
		for k in 1 ..< len(bucket) {
			x := bucket[k]
			rx := min(triplets[x].row, triplets[x].col)
			p := k - 1
			for p >= 0 && min(triplets[bucket[p]].row, triplets[bucket[p]].col) > rx {
				bucket[p + 1] = bucket[p]
				p -= 1
			}
			bucket[p + 1] = x
		}
		last: i32 = -1
		for x in bucket {
			r := min(triplets[x].row, triplets[x].col)
			if r != last {
				append(&rows, r)
				last = r
			}
			s.slot[x] = i32(len(rows) - 1)
		}
		m.col_ptr[j + 1] = i32(len(rows))
	}
	m.row_idx = rows[:]
	m.values = make([]f64, len(rows))
	sparse_refill(&s, triplets)
	return
}

// New values for the same triplet list (same order and positions).
sparse_refill :: proc(s: ^Sparse_Assembly, triplets: []Triplet) {
	slice.fill(s.matrix_.values, 0)
	for t, i in triplets do s.matrix_.values[s.slot[i]] += t.value
}

// y = A x for the symmetric matrix stored as its upper triangle.
sym_mul :: proc(a: Sym_Matrix, x, y: []f64) {
	slice.fill(y, 0)
	for j in 0 ..< a.n {
		for p in a.col_ptr[j] ..< a.col_ptr[j + 1] {
			i := int(a.row_idx[p])
			v := a.values[p]
			y[i] += v * x[j]
			if i != j do y[j] += v * x[i]
		}
	}
}

// Adjacency of the matrix graph (both directions, no diagonal), CSR.
Graph :: struct {
	n:   int,
	ptr: []i32, // n + 1
	adj: []i32,
}

graph_destroy :: proc(g: ^Graph) {
	delete(g.ptr); delete(g.adj)
	g^ = {}
}

graph_from_sym :: proc(a: Sym_Matrix) -> (g: Graph) {
	g.n = a.n
	deg := make([]i32, a.n + 1)
	defer delete(deg)
	for j in 0 ..< a.n do for p in a.col_ptr[j] ..< a.col_ptr[j + 1] {
		i := a.row_idx[p]
		if int(i) == j do continue
		deg[i + 1] += 1
		deg[j + 1] += 1
	}
	for i in 0 ..< a.n do deg[i + 1] += deg[i]
	g.ptr = make([]i32, a.n + 1)
	copy(g.ptr, deg)
	g.adj = make([]i32, deg[a.n])
	fill := make([]i32, a.n)
	defer delete(fill)
	copy(fill, deg[:a.n])
	for j in 0 ..< a.n do for p in a.col_ptr[j] ..< a.col_ptr[j + 1] {
		i := a.row_idx[p]
		if int(i) == j do continue
		g.adj[fill[i]] = i32(j); fill[i] += 1
		g.adj[fill[j]] = i; fill[j] += 1
	}
	return
}

// Graph of groups of `block` consecutive unknowns: groups i and j are
// adjacent when any of their unknowns are coupled. Duplicates removed.
graph_from_sym_blocked :: proc(a: Sym_Matrix, block: int) -> (g: Graph) {
	nb := a.n / block
	g.n = nb
	lists := make([][dynamic]i32, nb)
	defer { for l in lists do delete(l); delete(lists) }
	for j in 0 ..< a.n do for p in a.col_ptr[j] ..< a.col_ptr[j + 1] {
		bi, bj := a.row_idx[p] / i32(block), i32(j / block)
		if bi == bj do continue
		append(&lists[bi], bj)
		append(&lists[bj], bi)
	}
	stamp := make([]i32, nb)
	defer delete(stamp)
	for &s in stamp do s = -1
	g.ptr = make([]i32, nb + 1)
	adj := make([dynamic]i32)
	for i in 0 ..< nb {
		for v in lists[i] {
			if stamp[v] == i32(i) do continue
			stamp[v] = i32(i)
			append(&adj, v)
		}
		g.ptr[i + 1] = i32(len(adj))
	}
	g.adj = adj[:]
	return
}
