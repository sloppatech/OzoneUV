package ozone

// Minimum s-t cut by Dinic's max-flow algorithm (E. A. Dinic, 1970): BFS
// levels, then blocking flows by DFS with per-node iterators. Used for the
// min-cut refinement of seams (cut.odin) and of part borders (parts.odin),
// the "fuzzy region + graph cut" of Katz & Tal 2003.

Cut_Link :: struct {
	a, b:   i32,
	ab, ba: f64, // capacity a -> b and b -> a
}

CUT_INF :: 1e300

// Nodes 0..n-1; `source` and `sink` are two of them. Returns which nodes are
// on the source side of a minimum cut (reachable from the source in the
// residual graph). Temp-allocated.
min_cut :: proc(n: int, source, sink: i32, links: []Cut_Link) -> []bool {
	Arc :: struct { to: i32, cap: f64 }
	arcs := make([]Arc, 2 * len(links), context.temp_allocator)
	// Arc indices per node (CSR), in link order.
	start := make([]i32, n + 1, context.temp_allocator)
	for l in links { start[l.a + 1] += 1; start[l.b + 1] += 1 }
	for v in 0 ..< n do start[v + 1] += start[v]
	adj := make([]i32, 2 * len(links), context.temp_allocator)
	fill := make([]i32, n, context.temp_allocator)
	copy(fill, start[:n])
	for l, i in links {
		arcs[2 * i] = {l.b, l.ab}
		arcs[2 * i + 1] = {l.a, l.ba}
		adj[fill[l.a]] = i32(2 * i); fill[l.a] += 1
		adj[fill[l.b]] = i32(2 * i + 1); fill[l.b] += 1
	}
	first := make([][]i32, n, context.temp_allocator)
	for v in 0 ..< n do first[v] = adj[start[v]:start[v + 1]]
	S, T := source, sink
	level := make([]i32, n, context.temp_allocator)
	iter := make([]i32, n, context.temp_allocator)
	bfs_q := make([]i32, n, context.temp_allocator)
	path := make([dynamic]i32, context.temp_allocator) // arc indices on the current path
	for _ in 0 ..< 1000 {
		for &l in level do l = -1
		level[S] = 0
		head, tail := 0, 1
		bfs_q[0] = S
		for head < tail {
			v := bfs_q[head]; head += 1
			for ai in first[v] {
				a := arcs[ai]
				if a.cap > 1e-12 && level[a.to] < 0 {
					level[a.to] = level[v] + 1
					bfs_q[tail] = a.to; tail += 1
				}
			}
		}
		if level[T] < 0 do break
		for &it in iter do it = 0
		// Augmenting paths by iterative DFS.
		for {
			clear(&path)
			v := S
			found := false
			for {
				if v == T { found = true; break }
				advanced := false
				for int(iter[v]) < len(first[v]) {
					ai := first[v][iter[v]]
					a := arcs[ai]
					if a.cap > 1e-12 && level[a.to] == level[v] + 1 {
						append(&path, ai)
						v = a.to
						advanced = true
						break
					}
					iter[v] += 1
				}
				if advanced do continue
				// Dead end: retreat.
				if len(path) == 0 do break
				level[v] = -1
				last := pop(&path)
				v = arcs[last ~ 1].to
				iter[v] += 1
			}
			if !found do break
			push := f64(CUT_INF)
			for ai in path do push = min(push, arcs[ai].cap)
			for ai in path {
				arcs[ai].cap -= push
				arcs[ai ~ 1].cap += push
			}
		}
	}
	reach := make([]bool, n, context.temp_allocator)
	reach[S] = true
	head, tail := 0, 1
	bfs_q[0] = S
	for head < tail {
		v := bfs_q[head]; head += 1
		for ai in first[v] {
			a := arcs[ai]
			if a.cap > 1e-12 && !reach[a.to] { reach[a.to] = true; bfs_q[tail] = a.to; tail += 1 }
		}
	}
	return reach
}
