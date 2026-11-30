package ozone

// Fill-reducing ordering for the sparse Cholesky factorization: nested
// dissection (George 1973; George & Liu, "Computer Solution of Large Sparse
// Positive Definite Systems", 1981).
//
// The graph is split by a small vertex separator into two halves that share
// no edge. Each half is ordered first (recursively), and the separator last.
// Then eliminating one half never creates fill in the other. On mesh graphs
// this keeps the factor at about n log n entries, against n^1.5 for
// bandwidth orderings.
//
// Separators come from breadth-first level sets (George & Liu's automatic
// nested dissection): start from a pseudo-peripheral vertex, pick the level
// that splits the region evenly with the fewest vertices, then thin it by
// moving separator vertices that touch only one side into that side. On
// meshes, levels are roughly "rings", so separators are about sqrt(n) as for
// METIS, but there is no C dependency and no licence question.
//
// Small regions (leaves) are ordered by exact minimum degree on bitsets.
//
// Ideas for later (docs/solver-research.md): keep the dissection tree to
// re-order only the parts a cut changed (Zarebavani et al., "Parth", TOG
// 2025), and patch-level separators for very large meshes (Zarebavani et al.,
// arXiv 2602.00898, 2026).

import "base:intrinsics"
import "core:mem"
import "core:sync"
import "core:thread"

LEAF_SIZE :: 128 // fits one u128 bitset per vertex

Ordering :: struct {
	perm:  []i32, // new position -> old index
	iperm: []i32, // old index -> new position
}

ordering_destroy :: proc(o: ^Ordering) {
	delete(o.perm); delete(o.iperm)
	o^ = {}
}

@(private = "file")
ND :: struct {
	g:      Graph,
	perm:   []i32,
	mark:   []i32, // region stamp per vertex: BFS stays inside the current region
	level:  []i32,
	queue:  []i32,
	side:   []u8,  // 0 below, 1 above, 2 separator (scratch per call)
	scratch: []i32,
	stamp:  ^i32, // shared counter: every region gets its own stamp
	depth:  int,  // levels of the dissection done on threads of their own
}

nested_dissection :: proc(g: Graph) -> (o: Ordering) {
	n := g.n
	o.perm = make([]i32, n)
	o.iperm = make([]i32, n)
	stamp_counter: i32
	nd := ND{
		g = g, perm = o.perm,
		mark = make([]i32, n), level = make([]i32, n), queue = make([]i32, n),
		side = make([]u8, n), scratch = make([]i32, n),
		stamp = &stamp_counter,
	}
	defer { delete(nd.mark); delete(nd.level); delete(nd.queue); delete(nd.side); delete(nd.scratch) }
	verts := make([]i32, n)
	defer delete(verts)
	for i in 0 ..< n do verts[i] = i32(i)
	dissect(&nd, verts, 0)
	for p, i in o.perm do o.iperm[p] = i32(i)
	return
}

// Breadth-first search inside the region marked `stamp`; fills nd.level and
// returns the visit order (in nd.queue) and the number of levels.
@(private = "file")
bfs :: proc(nd: ^ND, root: i32, stamp: i32) -> (visited: int, levels: int) {
	nd.queue[0] = root
	nd.level[root] = 0
	nd.mark[root] = -stamp // negative = visited in this search
	head, tail := 0, 1
	for head < tail {
		v := nd.queue[head]
		head += 1
		for p in nd.g.ptr[v] ..< nd.g.ptr[v + 1] {
			u := nd.g.adj[p]
			if nd.mark[u] != stamp do continue
			nd.mark[u] = -stamp
			nd.level[u] = nd.level[v] + 1
			nd.queue[tail] = u
			tail += 1
		}
	}
	for i in 0 ..< tail do nd.mark[nd.queue[i]] = stamp // back to "in region"
	return tail, int(nd.level[nd.queue[tail - 1]]) + 1
}

@(private = "file")
degree_in :: proc(nd: ^ND, v: i32, stamp: i32) -> int {
	d := 0
	for p in nd.g.ptr[v] ..< nd.g.ptr[v + 1] do if nd.mark[nd.g.adj[p]] == stamp do d += 1
	return d
}

// Orders `verts` into perm[out:out+len(verts)].
@(private = "file")
dissect :: proc(nd: ^ND, verts: []i32, out: int) {
	n := len(verts)
	if n == 0 do return
	if n <= LEAF_SIZE {
		order_leaf(nd, verts, out)
		return
	}
	stamp := sync.atomic_add(nd.stamp, 1) + 1
	for v in verts do nd.mark[v] = stamp

	// Pseudo-peripheral root: BFS repeatedly from a minimum-degree vertex of
	// the last level until the depth stops growing.
	for v in verts do nd.level[v] = -1 // stays -1 where the BFS does not reach
	root := verts[0]
	reached, levels := bfs(nd, root, stamp)
	for _ in 0 ..< 6 {
		best, best_deg := root, max(int)
		for i in 0 ..< reached {
			v := nd.queue[i]
			if int(nd.level[v]) != levels - 1 do continue
			if d := degree_in(nd, v, stamp); d < best_deg { best, best_deg = v, d }
		}
		r2, l2 := bfs(nd, best, stamp)
		if l2 <= levels { bfs(nd, root, stamp); break }
		root, reached, levels = best, r2, l2
	}

	if reached < n {
		// Not connected: the reached component and the rest are independent.
		k := 0
		for i in 0 ..< reached do nd.scratch[k], k = nd.queue[i], k + 1
		for v in verts do if nd.level[v] < 0 { nd.scratch[k] = v; k += 1 }
		copy(verts, nd.scratch[:n])
		dissect(nd, verts[:reached], out)
		dissect(nd, verts[reached:], out + reached)
		return
	}
	if levels < 3 {
		order_leaf_large(nd, verts, out)
		return
	}

	// Separator level: smallest level with at least a fifth of the vertices on
	// each side; the most balanced one if none qualifies.
	count := make([]int, levels, context.temp_allocator)
	for v in verts do count[nd.level[v]] += 1
	best_l, best_size := -1, max(int)
	below := 0
	for l in 0 ..< levels {
		above := n - below - count[l]
		if l > 0 && below >= n / 5 && above >= n / 5 && count[l] < best_size {
			best_l, best_size = l, count[l]
		}
		below += count[l]
	}
	if best_l < 0 {
		below = 0
		best_bal := max(int)
		for l in 1 ..< levels - 1 {
			above := n - below - count[l]
			if bal := abs(above - below); bal < best_bal { best_l, best_bal = l, bal }
			below += count[l]
		}
	}
	sep_level := i32(best_l)
	for v in verts {
		nd.side[v] = nd.level[v] < sep_level ? 0 : nd.level[v] > sep_level ? 1 : 2
	}
	// Thin the separator: a separator vertex with no neighbour on one side
	// can join the other side without connecting the two.
	for pass in 0 ..< 2 {
		target: u8 = pass == 0 ? 0 : 1 // first try moving into "below"
		blocker: u8 = 1 - target
		for v in verts {
			if nd.side[v] != 2 do continue
			touches := false
			for p in nd.g.ptr[v] ..< nd.g.ptr[v + 1] {
				u := nd.g.adj[p]
				if nd.mark[u] == stamp && nd.side[u] == blocker { touches = true; break }
			}
			if !touches do nd.side[v] = target
		}
	}
	// Partition in place: below | above | separator.
	k := 0
	for s in ([3]u8{0, 1, 2}) do for v in verts do if nd.side[v] == s { nd.scratch[k] = v; k += 1 }
	n0, n1 := 0, 0
	for v in verts {
		switch nd.side[v] {
		case 0: n0 += 1
		case 1: n1 += 1
		}
	}
	copy(verts, nd.scratch[:n])
	sep := verts[n0 + n1:]
	if n0 == 0 || n1 == 0 {
		// Degenerate split (e.g. a tiny ring): fall back to minimum degree.
		order_leaf_large(nd, verts, out)
		return
	}
	if nd.depth < 2 && n0 >= 20_000 && n1 >= 20_000 {
		// Big halves side by side: they share no vertex, so the shared
		// per-vertex arrays don't clash; each thread has its own queue and
		// scratch. The ordering is the same as one after the other.
		job := ND_Job{nd = nd^, verts = verts[:n0], out = out}
		job.nd.depth += 1
		job.nd.queue = make([]i32, n0)
		job.nd.scratch = make([]i32, n0)
		th := thread.create_and_start_with_poly_data(&job, nd_job)
		rest := nd^
		rest.depth += 1
		dissect(&rest, verts[n0:n0 + n1], out + n0)
		thread.join(th)
		thread.destroy(th)
		delete(job.nd.queue)
		delete(job.nd.scratch)
	} else {
		dissect(nd, verts[:n0], out)
		dissect(nd, verts[n0:n0 + n1], out + n0)
	}
	// The separator last; ordered among itself by minimum degree when small.
	if len(sep) <= LEAF_SIZE {
		order_leaf(nd, sep, out + n0 + n1)
	} else {
		for v, i in sep do nd.perm[out + n0 + n1 + i] = v
	}
}

@(private = "file")
ND_Job :: struct {
	nd:    ND,
	verts: []i32,
	out:   int,
}

@(private = "file")
nd_job :: proc(j: ^ND_Job) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.temp_allocator = mem.dynamic_arena_allocator(&arena)
	dissect(&j.nd, j.verts, j.out)
}

// Exact minimum degree on <= 128 vertices: adjacency as u128 bitsets;
// eliminating a vertex joins its remaining neighbours into a clique.
@(private = "file")
order_leaf :: proc(nd: ^ND, verts: []i32, out: int) {
	n := len(verts)
	if n == 0 do return
	assert(n <= LEAF_SIZE)
	stamp := sync.atomic_add(nd.stamp, 1) + 1
	for v, i in verts {
		nd.mark[v] = stamp
		nd.level[v] = i32(i) // local index
	}
	rows: [LEAF_SIZE]u128
	for v, i in verts {
		for p in nd.g.ptr[v] ..< nd.g.ptr[v + 1] {
			u := nd.g.adj[p]
			if nd.mark[u] == stamp do rows[i] |= u128(1) << uint(nd.level[u])
		}
	}
	alive: u128 = n == 128 ? ~u128(0) : (u128(1) << uint(n)) - 1
	for k in 0 ..< n {
		best, best_deg := -1, 1 << 30
		rest := alive
		for rest != 0 {
			i := int(intrinsics.count_trailing_zeros(rest))
			rest &= rest - 1
			d := int(intrinsics.count_ones(rows[i] & alive))
			if d < best_deg { best, best_deg = i, d }
		}
		bit := u128(1) << uint(best)
		alive &~= bit
		nbrs := rows[best] & alive
		rest = nbrs
		for rest != 0 {
			i := int(intrinsics.count_trailing_zeros(rest))
			rest &= rest - 1
			rows[i] |= nbrs &~ (u128(1) << uint(i))
		}
		nd.perm[out + k] = verts[best]
	}
}

// Regions too short to dissect but larger than a leaf: chunks in BFS order.
@(private = "file")
order_leaf_large :: proc(nd: ^ND, verts: []i32, out: int) {
	for i := 0; i < len(verts); i += LEAF_SIZE {
		chunk := verts[i:min(i + LEAF_SIZE, len(verts))]
		order_leaf(nd, chunk, out + i)
	}
}
