package ozone

// OzoneUV's own cutting: where the seams go.
//
// Each piece of the surface is:
//   1. made a disk with as few seam edges as possible:
//      - a closed piece gets one slit between its two farthest points,
//      - boundary loops are joined by shortest paths,
//      - any handles left are cut by a tree-cotree cut graph
//        (Eppstein 2003; Erickson & Whittlesey 2005);
//   2. flattened (LSCM, then SLIM), and the distortion compared with a bound
//      from the Quality slider;
//   3. if too distorted, split in two along a short seam and both halves go
//      back to step 1. The split is the best level set of a few smooth
//      fields: the Fiedler vector of the piece (spectral partitioning, as in
//      Liu & Zhang 2004; Sharp & Crane 2018 compare such cuts), and the
//      piece's own axes. Score: seam cost / sqrt(smaller half's area), so
//      seams are short and halves balanced.
//
// Seams prefer creases: every edge costs its length times a factor that
// drops for concave and sharp edges (where a seam is easy to hide). Very
// sharp edges (hard-surface corners) are cut from the start.
//
// Round objects follow the artists' rule: a sphere comes out as one piece
// with one seam (a slit), or as two mirrored halves (one closed seam).
// That is what step 1 and one split of step 3 produce.
//
// The recursive "split until distortion is acceptable" idea follows PartUV
// (Wang et al. 2025), with geometric fields instead of a learned part tree.

import "core:container/priority_queue"
import "core:math"
import "core:math/linalg"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"

// ---------------------------------------------------------------------------
// Corner topology of the whole (welded) mesh

@(private = "file")
next_corner :: #force_inline proc(c: int) -> int { return c - c % 3 + (c + 1) % 3 }

Corner_Topo :: struct {
	opp:    []i32, // the corner starting the opposite half-edge; -1 border, -2 non-manifold
	length: []f32, // edge length (edge from corner c to the next corner of its face)
	cost:   []f32, // seam cost factor: 1 on flat surface, lower in creases
	angle:  []f32, // dihedral angle between the two faces, radians (0 on borders)
	normal: [][3]f32, // per face
	area:   []f64,    // per face
	field_factor: []f32, // per corner: the cross field's share of cost (1 = none); nil without a field
}

corner_topo_destroy :: proc(t: ^Corner_Topo) {
	delete(t.opp); delete(t.length); delete(t.cost); delete(t.angle); delete(t.normal); delete(t.area); delete(t.field_factor)
	t^ = {}
}

// `vis` (per vertex, may be nil) and `hide` make seams cheaper where they are
// hard to see: an edge's cost is scaled by (0.05 + 0.95 visibility)^(2 hide),
// so at hide = 1 a hidden edge is up to ~8x cheaper than one in plain view.
corner_topo_build :: proc(m: Mesh, vis: []f32 = nil, hide: f32 = 0, marks: ^Seam_Marks = nil, guide: []f32 = nil, follow: f32 = 0, lines: []f32 = nil, follow_lines: f32 = 0, field: ^Cross_Field = nil, follow_field: f32 = 0) -> (t: Corner_Topo) {
	nc := len(m.indices)
	nf := nc / 3
	t.opp = make([]i32, nc)
	t.length = make([]f32, nc)
	t.cost = make([]f32, nc)
	t.angle = make([]f32, nc)
	t.normal = make([][3]f32, nf)
	t.area = make([]f64, nf)
	dir := make(map[[2]u32]i32, nc, context.temp_allocator)
	bad := make([]bool, nc, context.temp_allocator)
	for c in 0 ..< nc {
		key := [2]u32{m.indices[c], m.indices[next_corner(c)]}
		if prev, found := dir[key]; found {
			bad[c] = true
			bad[prev] = true
		} else {
			dir[key] = i32(c)
		}
	}
	for c in 0 ..< nc {
		t.opp[c] = -1
		if bad[c] { t.opp[c] = -2; continue }
		key := [2]u32{m.indices[next_corner(c)], m.indices[c]}
		if o, found := dir[key]; found {
			t.opp[c] = bad[o] ? -2 : o
		}
	}
	for f in 0 ..< nf {
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		cr := linalg.cross(p1 - p0, p2 - p0)
		t.area[f] = f64(linalg.length(cr)) / 2
		t.normal[f] = linalg.normalize0(cr)
	}
	for c in 0 ..< nc {
		a, b := m.positions[m.indices[c]], m.positions[m.indices[next_corner(c)]]
		t.length[c] = linalg.length(b - a)
		t.cost[c] = 1
		o := t.opp[c]
		if o < 0 do continue
		f, g := c / 3, int(o) / 3
		cosang := clamp(linalg.dot(t.normal[f], t.normal[g]), -1, 1)
		ang := math.acos(cosang)
		t.angle[c] = ang
		// Concave if the other face's centre lies above this face's plane.
		cf := (m.positions[m.indices[3 * f]] + m.positions[m.indices[3 * f + 1]] + m.positions[m.indices[3 * f + 2]]) / 3
		cg := (m.positions[m.indices[3 * g]] + m.positions[m.indices[3 * g + 1]] + m.positions[m.indices[3 * g + 2]]) / 3
		concave := linalg.dot(t.normal[f], cg - cf) > 0
		t.cost[c] = 1 / (1 + 4 * ang * (concave ? 2 : 1))
	}
	// Kept (painted "no seam") faces: their edges cost 1000x, so slits, splits,
	// the min-cut and merges all go around them.
	if marks != nil && len(marks.keep) == nf do for c in 0 ..< nc {
		o := t.opp[c]
		if marks.keep[c / 3] || (o >= 0 && marks.keep[int(o) / 3]) do t.cost[c] *= 1000
	}
	// A polygon's inner diagonals (quads.odin): never a seam. Cost x1000 like kept
	// faces, and never sharp (no fold of a quad counts as a hard edge).
	if inner := polygon_inner_edges(m, context.temp_allocator); inner != nil do for c in 0 ..< nc do if inner[c] {
		t.cost[c] *= 1000
		t.angle[c] = 0
	}
	// A bar's long sides (bars.odin): never sharp, so a bar stays one chart.
	if marks != nil && len(marks.join) == nc do for c in 0 ..< nc do if marks.join[c] do t.angle[c] = 0
	if vis != nil && hide > 0 do for c in 0 ..< nc {
		ve := (vis[m.indices[c]] + vis[m.indices[next_corner(c)]]) / 2
		t.cost[c] *= math.pow(0.05 + 0.95 * clamp(ve, 0, 1), 2 * hide)
	}
	// Colour edges of the texture (texedges.odin): cheap like hidden places,
	// in the same form as the visibility factor above.
	if guide != nil && len(guide) == nc && follow > 0 do for c in 0 ..< nc {
		t.cost[c] *= math.pow(1 - 0.95 * clamp(guide[c], 0, 1), 2 * follow)
	}
	// Feature lines of the geometry (featurelines.odin), in the same form.
	if lines != nil && len(lines) == nc && follow_lines > 0 do for c in 0 ..< nc {
		t.cost[c] *= math.pow(1 - 0.95 * clamp(lines[c], 0, 1), 2 * follow_lines)
	}
	// The cross field (crossfield.odin): an edge costs more the further it
	// strays from the field's directions, most at 45 degrees (sin^2 of twice the
	// angle), as the drift weight of Pietroni et al.'s tracing graph, scaled by
	// how directional the curvature is: where it has no clear direction the
	// field is only smoothed in from the neighbours and doesn't steer seams.
	if field != nil && len(field.dir) == nf && follow_field > 0 do t.field_factor = make([]f32, nc)
	if t.field_factor != nil do for c in 0 ..< nc {
		e := linalg.normalize0(m.positions[m.indices[next_corner(c)]] - m.positions[m.indices[c]])
		drift :: proc(field: ^Cross_Field, f: int, e: [3]f32) -> f32 {
			cu := abs(linalg.dot(e, field.dir[f]))
			s := 4 * cu * cu * (1 - cu * cu) // sin^2(2 angle): 0 along or across the field, 1 at 45 degrees
			return s * field.aniso[f] // where the shape gives no direction (a sphere, a flat sole) the field doesn't steer seams
		}
		s := drift(field, c / 3, e)
		if o := t.opp[c]; o >= 0 do s = (s + drift(field, int(o) / 3, e)) / 2
		t.field_factor[c] = 1 + FIELD_DRIFT_COST * follow_field * s
		t.cost[c] *= t.field_factor[c]
	}
	return
}

// ---------------------------------------------------------------------------
// A piece as its own small mesh: vertices are split wherever an edge is cut,
// so a slit becomes a boundary.

@(private = "file")
Piece_Mesh :: struct {
	mesh:  Mesh,   // positions per local vertex; indices: 3 per piece face, local
	src:   []u32,  // local vertex -> mesh vertex
	faces: []i32,  // the piece's faces (global ids), in local order
}

@(private = "file")
piece_mesh_destroy :: proc(p: ^Piece_Mesh) {
	mesh_destroy(&p.mesh)
	delete(p.src)
	p^ = {}
}

@(private = "file")
Cutter :: struct {
	m:          Mesh,
	topo:       Corner_Topo,
	cut:        []bool, // committed seams, per corner (both half-edges set)
	piece_of:   []i32,  // per face: accepted piece id, or -1
	in_set:     []i32,  // per face: stamp of the face set being worked on
	local_of:   []i32,  // per face: index within that set
	stamp:      i32,
	max_energy: f64,
	user_cut:   []bool, // painted seams (read-only), or nil
	t0:         time.Tick, // start, for the trace
	total_area: f64,
	// Round objects (closed and nearly spherical) may be split at most once:
	// one seam, or two mirrored halves.
	root_of:    []i32, // per face: initial component
	round:      [dynamic]bool,
	splits:     [dynamic]int,
	// "Only my seams": no seams but the painted (and file) ones; a piece that
	// can't lie flat as it is gets only the cut it needs (make_disk).
	only_marked: bool,
	darts:      bool, // a slit towards the worst place instead of a split, where that is enough and cheaper
}

@(private = "file")
Accepted_Piece :: struct {
	pm:  Piece_Mesh,
	uvs: [][2]f32, // per local vertex, model units; nil until flattened
	energy: f64,   // symmetric Dirichlet of the flattening (inf if projected)
}

// Marks `faces` as the current set (for membership tests), returns its stamp.
@(private = "file")
mark_set :: proc(cu: ^Cutter, faces: []i32) -> i32 {
	cu.stamp += 1
	for f, i in faces { cu.in_set[f] = cu.stamp; cu.local_of[f] = i32(i) }
	return cu.stamp
}

// Builds the piece mesh; `extra` (per local corner, may be nil) adds cuts
// that are not committed yet.
@(private = "file")
build_piece :: proc(cu: ^Cutter, faces: []i32, extra: []bool) -> (p: Piece_Mesh) {
	stamp := mark_set(cu, faces)
	n := 3 * len(faces)
	parent := make([]i32, n, context.temp_allocator)
	for &x, i in parent do x = i32(i)
	find :: proc(parent: []i32, x: i32) -> i32 {
		x := x
		for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
		return x
	}
	for f, i in faces do for k in 0 ..< 3 {
		c := 3 * int(f) + k
		o := cu.topo.opp[c]
		if o < 0 || cu.cut[c] do continue
		if extra != nil && extra[3 * i + k] do continue
		g := int(o) / 3
		if cu.in_set[g] != stamp do continue
		j := int(cu.local_of[g])
		if extra != nil && extra[3 * j + int(o) % 3] do continue
		ko := int(o) % 3
		// Edge c runs a -> b; edge o runs b -> a.
		union_ :: proc(parent: []i32, x, y: i32) {
			rx, ry := find(parent, x), find(parent, y)
			if rx != ry do parent[ry] = rx
		}
		union_(parent, i32(3 * i + k), i32(3 * j + (ko + 1) % 3))
		union_(parent, i32(3 * i + (k + 1) % 3), i32(3 * j + ko))
	}
	id := make([]i32, n, context.temp_allocator)
	for &x in id do x = -1
	src := make([dynamic]u32)
	for lc in 0 ..< n {
		r := find(parent, i32(lc))
		if id[r] < 0 {
			id[r] = i32(len(src))
			append(&src, cu.m.indices[3 * int(faces[lc / 3]) + lc % 3])
		}
		append(&p.mesh.indices, u32(id[r]))
		append(&p.mesh.normals, cu.m.normals[3 * int(faces[lc / 3]) + lc % 3])
	}
	for v in src do append(&p.mesh.positions, cu.m.positions[v])
	p.src = src[:]
	p.faces = faces
	return
}

// Edges of a piece mesh with their (one or two) local corners.
@(private = "file")
Piece_Edge :: struct {
	a, b:   i32, // local vertices
	c0, c1: i32, // local corners whose half-edge is this edge; c1 = -1 on the boundary
}

@(private = "file")
piece_edges :: proc(p: Piece_Mesh) -> []Piece_Edge {
	index := make(map[[2]i32]i32, len(p.mesh.indices), context.temp_allocator)
	edges := make([dynamic]Piece_Edge, context.temp_allocator)
	for c in 0 ..< len(p.mesh.indices) {
		a, b := i32(p.mesh.indices[c]), i32(p.mesh.indices[next_corner(c)])
		key := [2]i32{min(a, b), max(a, b)}
		if e, found := index[key]; found {
			if edges[e].c1 < 0 do edges[e].c1 = i32(c)
			continue
		}
		index[key] = i32(len(edges))
		append(&edges, Piece_Edge{a, b, i32(c), -1})
	}
	return edges[:]
}

// Euler characteristic and boundary loops (each loop as its vertex list).
@(private = "file")
piece_topology :: proc(p: Piece_Mesh, edges: []Piece_Edge) -> (chi: int, loops: [][]i32) {
	V := len(p.mesh.positions)
	F := len(p.mesh.indices) / 3
	chi = V - len(edges) + F
	next := make(map[i32]i32, context.temp_allocator)
	order := make([dynamic]i32, context.temp_allocator)
	for e in edges do if e.c1 < 0 {
		// Boundary half-edge direction as in its face.
		a := i32(p.mesh.indices[e.c0])
		b := i32(p.mesh.indices[next_corner(int(e.c0))])
		next[a] = b
		append(&order, a)
	}
	seen := make(map[i32]bool, context.temp_allocator)
	out := make([dynamic][]i32, context.temp_allocator)
	for s in order {
		if s in seen do continue
		loop := make([dynamic]i32, context.temp_allocator)
		v := s
		for _ in 0 ..< len(next) + 1 {
			if v in seen do break
			seen[v] = true
			append(&loop, v)
			w, has := next[v]
			if !has do break
			v = w
		}
		append(&out, loop[:])
	}
	return chi, out[:]
}

// Shortest paths on the piece's edges, weighted by seam cost.
@(private = "file")
Piece_Graph :: struct {
	ptr:  []i32,
	adj:  []i32, // neighbour
	edge: []i32, // index into the edge list
	w:    []f64,
}

@(private = "file")
// `geometric`: plain edge lengths (distances) instead of seam costs.
piece_graph :: proc(cu: ^Cutter, p: Piece_Mesh, edges: []Piece_Edge, geometric := false) -> (g: Piece_Graph) {
	n := len(p.mesh.positions)
	deg := make([]i32, n + 1, context.temp_allocator)
	for e in edges { deg[e.a + 1] += 1; deg[e.b + 1] += 1 }
	for i in 0 ..< n do deg[i + 1] += deg[i]
	g.ptr = deg
	g.adj = make([]i32, deg[n], context.temp_allocator)
	g.edge = make([]i32, deg[n], context.temp_allocator)
	g.w = make([]f64, deg[n], context.temp_allocator)
	fill := make([]i32, n, context.temp_allocator)
	copy(fill, deg[:n])
	for e, i in edges {
		gc := 3 * int(p.faces[e.c0 / 3]) + int(e.c0) % 3
		w := f64(cu.topo.length[gc]) * (geometric ? 1 : 0.05 + f64(cu.topo.cost[gc]))
		g.adj[fill[e.a]], g.edge[fill[e.a]], g.w[fill[e.a]] = e.b, i32(i), w
		fill[e.a] += 1
		g.adj[fill[e.b]], g.edge[fill[e.b]], g.w[fill[e.b]] = e.a, i32(i), w
		fill[e.b] += 1
	}
	return
}

// Dijkstra from `sources`; stops early at the first vertex with stop[v].
// Returns distances and the edge used to reach each vertex.
@(private = "file")
dijkstra :: proc(g: Piece_Graph, n: int, sources: []i32, stop: []bool = nil) -> (dist: []f64, via: []i32, reached: i32) {
	dist = make([]f64, n, context.temp_allocator)
	via = make([]i32, n, context.temp_allocator)
	for i in 0 ..< n { dist[i] = math.inf_f64(1); via[i] = -1 }
	Item :: struct { d: f64, v: i32 }
	pq: priority_queue.Priority_Queue(Item)
	priority_queue.init(&pq, proc(a, b: Item) -> bool { return a.d < b.d }, priority_queue.default_swap_proc(Item), allocator = context.temp_allocator)
	for s in sources { dist[s] = 0; priority_queue.push(&pq, Item{0, s}) }
	reached = -1
	for priority_queue.len(pq) > 0 {
		it := priority_queue.pop(&pq)
		if it.d > dist[it.v] do continue
		if stop != nil && stop[it.v] { reached = it.v; return }
		reached = it.v // the farthest settled vertex, when not stopping early
		for q in g.ptr[it.v] ..< g.ptr[it.v + 1] {
			u := g.adj[q]
			nd := it.d + g.w[q]
			if nd < dist[u] {
				dist[u] = nd
				via[u] = g.edge[q]
				priority_queue.push(&pq, Item{nd, u})
			}
		}
	}
	return
}

// Marks the path ending at `v` (following `via` back to a source) as cut.
@(private = "file")
cut_path :: proc(p: Piece_Mesh, edges: []Piece_Edge, via: []i32, v: i32, extra: []bool) -> int {
	count := 0
	v := v
	for via[v] >= 0 {
		e := edges[via[v]]
		extra[e.c0] = true
		if e.c1 >= 0 do extra[e.c1] = true
		v = e.a == v ? e.b : e.a
		count += 1
		if count > len(edges) do break
	}
	return count
}

// Cuts the piece into a disk; the cuts are returned per local corner (not
// committed). False if no disk could be made (non-manifold leftovers).
@(private = "file")
make_disk :: proc(cu: ^Cutter, faces: []i32) -> (extra: []bool, ok: bool) {
	extra = make([]bool, 3 * len(faces), context.temp_allocator)
	for attempt in 0 ..< 64 {
		p := build_piece(cu, faces, extra)
		defer piece_mesh_destroy(&p)
		edges := piece_edges(p)
		chi, loops := piece_topology(p, edges)
		n := len(p.mesh.positions)
		if chi == 1 && len(loops) == 1 do return extra, true
		g := piece_graph(cu, p, edges)
		switch {
		case len(loops) == 0:
			// Closed: one slit between the two farthest points.
			_, _, a := dijkstra(g, n, {0})
			_, via, b := dijkstra(g, n, {a})
			if a < 0 || b < 0 || a == b do return extra, false
			cut_path(p, edges, via, b, extra)
		case len(loops) > 1:
			// Join the first loop to the nearest other loop.
			other := make([]bool, n, context.temp_allocator)
			for l in loops[1:] do for v in l do other[v] = true
			_, via, hit := dijkstra(g, n, loops[0], other)
			if hit < 0 do return extra, false
			cut_path(p, edges, via, hit, extra)
		case:
			// One loop but not a disk: handles. Faces joined by a spanning tree
			// of the dual form a disk; the edges it does not cross, pruned of
			// dead ends, are a cut graph that opens the handles.
			if !cut_handles(p, edges, extra) do return extra, false
		}
		_ = attempt
	}
	return extra, false
}

@(private = "file")
cut_handles :: proc(p: Piece_Mesh, edges: []Piece_Edge, extra: []bool) -> bool {
	nf := len(p.mesh.indices) / 3
	nv := len(p.mesh.positions)
	// Faces adjacent through interior edges.
	face_adj := make([][dynamic]i32, nf, context.temp_allocator)
	for e, i in edges do if e.c1 >= 0 {
		append(&face_adj[e.c0 / 3], i32(i))
		append(&face_adj[e.c1 / 3], i32(i))
	}
	crossed := make([]bool, len(edges), context.temp_allocator)
	seen := make([]bool, nf, context.temp_allocator)
	queue := make([dynamic]i32, context.temp_allocator)
	append(&queue, 0)
	seen[0] = true
	for h := 0; h < len(queue); h += 1 {
		f := queue[h]
		for ei in face_adj[f] {
			e := edges[ei]
			g := e.c0 / 3 == f ? e.c1 / 3 : e.c0 / 3
			if seen[g] do continue
			seen[g] = true
			crossed[ei] = true
			append(&queue, g)
		}
	}
	// Cut graph: boundary edges + interior edges not crossed by the tree.
	in_graph := make([]bool, len(edges), context.temp_allocator)
	degree := make([]i32, nv, context.temp_allocator)
	for e, i in edges do if !crossed[i] {
		in_graph[i] = true
		degree[e.a] += 1
		degree[e.b] += 1
	}
	inc := make([][dynamic]i32, nv, context.temp_allocator)
	for e, i in edges do if in_graph[i] { append(&inc[e.a], i32(i)); append(&inc[e.b], i32(i)) }
	// Prune dangling interior edges.
	stack := make([dynamic]i32, context.temp_allocator)
	for v in 0 ..< nv do if degree[v] == 1 do append(&stack, i32(v))
	for len(stack) > 0 {
		v := pop(&stack)
		if degree[v] != 1 do continue
		for ei in inc[v] {
			if !in_graph[ei] do continue
			e := edges[ei]
			if e.c1 < 0 do break // a boundary edge is never pruned
			in_graph[ei] = false
			degree[e.a] -= 1
			degree[e.b] -= 1
			u := e.a == v ? e.b : e.a
			if degree[u] == 1 do append(&stack, u)
			break
		}
	}
	any := false
	for e, i in edges do if in_graph[i] && e.c1 >= 0 {
		extra[e.c0] = true
		extra[e.c1] = true
		any = true
	}
	return any
}

// ---------------------------------------------------------------------------
// Flattening a disk piece, with its distortion

@(private = "file")
flatten_piece :: proc(p: Piece_Mesh, iterations: int) -> (uvs: [][2]f32, energy: f64, ok: bool) {
	nf := len(p.mesh.indices) / 3
	faces := make([]i32, nf, context.temp_allocator)
	for &f, i in faces do f = i32(i)
	verts, luv, lok := lscm_flatten(p.mesh, faces, context.temp_allocator)
	suv, st, sok := slim_flatten(p.mesh, verts, faces, lok ? luv : nil, iterations)
	if !sok && os.get_env("OZONE_TRACE", context.temp_allocator) != "" do fmt.eprintfln("flatten failed: %d faces, %d vertices, LSCM ok %v", nf, len(p.mesh.positions), lok)
	if !sok do return nil, math.inf_f64(1), false
	defer delete(suv)
	uvs = make([][2]f32, len(p.mesh.positions))
	for v, i in verts do uvs[v] = suv[i]
	_ = polish_flat(p.mesh, uvs) // single triangles left badly distorted (polish.odin)
	return uvs, st.energy_end, true
}

// Last resort for a piece that cannot be flattened: project it on its plane.
@(private = "file")
project_piece :: proc(p: Piece_Mesh) -> [][2]f32 {
	n := len(p.mesh.positions)
	if len(p.mesh.indices) == 3 && n == 3 {
		// A lone triangle: lay it out in its own plane, exactly.
		a, b, d := p.mesh.positions[p.mesh.indices[0]], p.mesh.positions[p.mesh.indices[1]], p.mesh.positions[p.mesh.indices[2]]
		e1, e2 := b - a, d - a
		l1 := linalg.length(e1)
		if l1 > 0 {
			x := e1 / l1
			y := linalg.normalize0(linalg.cross(linalg.cross(e1, e2), e1))
			uvs := make([][2]f32, 3)
			uvs[p.mesh.indices[0]] = {0, 0}
			uvs[p.mesh.indices[1]] = {l1, 0}
			uvs[p.mesh.indices[2]] = {linalg.dot(e2, x), linalg.dot(e2, y)}
			return uvs
		}
	}
	c: [3]f64
	for q in p.mesh.positions do c += {f64(q.x), f64(q.y), f64(q.z)}
	c /= f64(max(n, 1))
	nrm: [3]f64
	for f in 0 ..< len(p.mesh.indices) / 3 {
		a, b, d := p.mesh.positions[p.mesh.indices[3 * f]], p.mesh.positions[p.mesh.indices[3 * f + 1]], p.mesh.positions[p.mesh.indices[3 * f + 2]]
		cr := linalg.cross(b - a, d - a)
		nrm += {f64(cr.x), f64(cr.y), f64(cr.z)}
	}
	nrm = linalg.normalize0(nrm)
	if nrm == {} do nrm = {0, 0, 1}
	t := linalg.normalize(abs(nrm.x) < 0.9 ? linalg.cross(nrm, [3]f64{1, 0, 0}) : linalg.cross(nrm, [3]f64{0, 1, 0}))
	b := linalg.cross(nrm, t)
	uvs := make([][2]f32, n)
	for q, i in p.mesh.positions {
		d := [3]f64{f64(q.x), f64(q.y), f64(q.z)} - c
		uvs[i] = {f32(linalg.dot(d, t)), f32(linalg.dot(d, b))}
	}
	return uvs
}

// ---------------------------------------------------------------------------
// Splitting a piece in two

// Lowest non-trivial eigenvector of the piece's weighted Laplacian (cotangent
// weights, clamped positive, times the seam cost: creases are weak links),
// by inverse iteration on (L + s M) with the constant removed.
@(private = "file")
fiedler :: proc(cu: ^Cutter, p: Piece_Mesh, edges: []Piece_Edge, start: []f64) -> []f64 {
	n := len(p.mesh.positions)
	mass := make([]f64, n, context.temp_allocator)
	for f in 0 ..< len(p.mesh.indices) / 3 do for k in 0 ..< 3 do mass[p.mesh.indices[3 * f + k]] += cu.topo.area[p.faces[f]] / 3
	trip := make([dynamic]Triplet, context.temp_allocator)
	pos :: proc(p: Piece_Mesh, c: int) -> [3]f64 {
		q := p.mesh.positions[p.mesh.indices[c]]
		return {f64(q.x), f64(q.y), f64(q.z)}
	}
	trace_l, trace_m: f64
	for e in edges {
		w := 0.0
		for c in ([2]i32{e.c0, e.c1}) {
			if c < 0 do continue
			// Corner opposite this edge in its face.
			opp := int(c) - int(c) % 3 + (int(c) % 3 + 2) % 3
			u := pos(p, int(c)) - pos(p, opp)
			v := pos(p, next_corner(int(c))) - pos(p, opp)
			cr := linalg.length(linalg.cross(u, v))
			if cr > 1e-30 do w += 0.5 * linalg.dot(u, v) / cr
		}
		gc := 3 * int(p.faces[e.c0 / 3]) + int(e.c0) % 3
		w = max(w, 0.05) * f64(cu.topo.cost[gc])
		append(&trip, Triplet{e.a, e.a, w}, Triplet{e.b, e.b, w}, Triplet{e.a, e.b, -w})
		trace_l += 2 * w
	}
	for mv in mass do trace_m += mv
	shift := 1e-6 * trace_l / max(trace_m, 1e-300)
	for i in 0 ..< n do append(&trip, Triplet{i32(i), i32(i), shift * mass[i]})
	sa := sparse_assemble(n, trip[:])
	defer sparse_assembly_destroy(&sa)
	ch := cholesky_analyze(sa.matrix_)
	defer cholesky_destroy(&ch)
	x := make([]f64, n, context.temp_allocator)
	copy(x, start)
	if !cholesky_factor(&ch, sa.matrix_) do return x
	y := make([]f64, n, context.temp_allocator)
	// 12 steps from the principal axis are enough to place a split; more
	// only refine the ends of the vector.
	for _ in 0 ..< 12 {
		// Remove the constant (M-orthogonal), normalise, x <- (L + sM)^-1 M x.
		s, mt: f64
		for i in 0 ..< n { s += mass[i] * x[i]; mt += mass[i] }
		mean := s / mt
		norm: f64
		for i in 0 ..< n { x[i] -= mean; norm += mass[i] * x[i] * x[i] }
		norm = math.sqrt(norm)
		if norm == 0 do break
		for i in 0 ..< n do y[i] = mass[i] * x[i] / norm
		cholesky_solve(&ch, y, x)
	}
	return x
}

@(private = "file")
Fiedler_Job :: struct {
	cu:    ^Cutter,
	p:     ^Piece_Mesh,
	edges: []Piece_Edge,
	start: []f64,
	out:   []f64,
}

@(private = "file")
fiedler_job :: proc(j: ^Fiedler_Job) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.temp_allocator = mem.dynamic_arena_allocator(&arena)
	copy(j.out, fiedler(j.cu, j.p^, j.edges, j.start))
}

// Splits `faces` in two; false if no useful split exists.
@(private = "file")
split_piece :: proc(cu: ^Cutter, faces: []i32) -> (a, b: []i32, ok: bool) {
	p := build_piece(cu, faces, nil)
	defer piece_mesh_destroy(&p)
	edges := piece_edges(p)
	n := len(p.mesh.positions)
	nf := len(faces)

	// Candidate fields: x, y, z, the principal axes, and the Fiedler vector.
	centre: [3]f64
	total: f64
	for f, i in faces {
		ar := cu.topo.area[f]
		for k in 0 ..< 3 {
			q := p.mesh.positions[p.mesh.indices[3 * i + k]]
			centre += ar / 3 * [3]f64{f64(q.x), f64(q.y), f64(q.z)}
		}
		total += ar
	}
	if total <= 0 do return
	centre /= total
	cov: matrix[3, 3]f64
	for q in p.mesh.positions {
		d := [3]f64{f64(q.x), f64(q.y), f64(q.z)} - centre
		for r in 0 ..< 3 do for c in 0 ..< 3 do cov[r, c] += d[r] * d[c]
	}
	axes := principal_axes(cov)
	dirs := [6][3]f64{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, axes[0], axes[1], axes[2]}
	fields := make([dynamic][]f64, context.temp_allocator)
	for d in dirs {
		f := make([]f64, n, context.temp_allocator)
		for q, i in p.mesh.positions do f[i] = linalg.dot([3]f64{f64(q.x), f64(q.y), f64(q.z)} - centre, d)
		append(&fields, f)
	}
	// Big pieces: the Fiedler vector on its own thread, while the
	// extremities below are found.
	fj: Fiedler_Job
	fiedler_thread: ^thread.Thread
	if n >= 8 && n <= 400_000 {
		if nf >= 20_000 {
			fj = {cu = cu, p = &p, edges = edges, start = fields[3], out = make([]f64, n, context.temp_allocator)}
			fiedler_thread = thread.create_and_start_with_poly_data(&fj, fiedler_job)
			append(&fields, fj.out)
		} else {
			append(&fields, fiedler(cu, p, edges, fields[3]))
		}
	}
	// Distance from the piece's extremities (farthest-point sampling): level
	// sets are rings around protrusions (legs, tail, head), and the best ring
	// is a short one at a narrow place. These may cut off a small part, so
	// they get a wider range of split fractions.
	first_extremity := len(fields)
	if n >= 8 {
		gg := piece_graph(cu, p, edges, geometric = true)
		sources := make([dynamic]i32, context.temp_allocator)
		_, _, e0 := dijkstra(gg, n, {0})
		if e0 >= 0 do append(&sources, e0)
		for len(sources) > 0 && len(sources) < 4 {
			dist, _, _ := dijkstra(gg, n, sources[len(sources) - 1:])
			f := make([]f64, n, context.temp_allocator)
			finite := true
			for d, i in dist { f[i] = d; if math.is_inf(d) do finite = false }
			if !finite do break
			append(&fields, f)
			// Next extremity: farthest from all chosen so far.
			_, _, far := dijkstra(gg, n, sources[:])
			if far < 0 do break
			dup := false
			for s in sources do if s == far do dup = true
			if dup do break
			append(&sources, far)
		}
	}

	if fiedler_thread != nil { thread.join(fiedler_thread); thread.destroy(fiedler_thread) }
	// Every field is swept once from its low end, keeping the seam and the
	// area of side 0 up to date as faces cross the threshold (scan_field).
	// Those running sums differ from split_score's in the last bits, so they
	// only shortlist: each threshold whose score could be the best, within a
	// bound on the rounding, is scored again exactly as before, in the same
	// order. The chosen split is the same as scoring every threshold exactly.
	edge_of := make([]i32, 3 * nf, context.temp_allocator)
	slice.fill(edge_of, -1)
	edge_w := make([]f64, len(edges), context.temp_allocator)
	for e, i in edges do if e.c1 >= 0 {
		edge_of[e.c0], edge_of[e.c1] = i32(i), i32(i)
		gc := 3 * int(p.faces[e.c0 / 3]) + int(e.c0) % 3
		edge_w[i] = f64(cu.topo.length[gc]) * (0.05 + f64(cu.topo.cost[gc]))
	}
	scans := make([]Field_Scan, len(fields), context.temp_allocator)
	for field, fi in fields {
		extremity := fi >= first_extremity
		scans[fi] = {
			cu = cu, p = &p, edges = edges, field = field, edge_of = edge_of, edge_w = edge_w, total = total,
			lo_frac = extremity ? 0.1 : 0.3, hi_frac = extremity ? 0.9 : 0.7,
		}
	}
	if nf >= 20_000 {
		// Big pieces: one thread per field (each sweep is independent).
		threads := make([]^thread.Thread, len(fields), context.temp_allocator)
		for i in 1 ..< len(fields) do threads[i] = thread.create_and_start_with_poly_data(&scans[i], scan_field)
		scan_field(&scans[0])
		for i in 1 ..< len(fields) { thread.join(threads[i]); thread.destroy(threads[i]) }
	} else {
		for &s in scans do scan_field(&s)
	}
	bound := math.inf_f64(1)
	for s in scans do for c in s.found do bound = min(bound, c.score + c.err)
	face_val := make([]f64, nf, context.temp_allocator)
	side := make([]u8, nf, context.temp_allocator)
	best_side := make([]u8, nf, context.temp_allocator)
	best_score := math.inf_f64(1)
	for &s, fi in scans {
		field := fields[fi]
		have_vals := false
		for c in s.found {
			if c.score - c.err > bound do continue // can't be the best
			if !have_vals {
				for i in 0 ..< nf do face_val[i] = (field[p.mesh.indices[3 * i]] + field[p.mesh.indices[3 * i + 1]] + field[p.mesh.indices[3 * i + 2]]) / 3
				have_vals = true
			}
			for i in 0 ..< nf do side[i] = face_val[i] <= c.thr ? 0 : 1
			score := split_score(cu, p, edges, side, total)
			if score < best_score { best_score = score; copy(best_side, side) }
		}
		delete(s.found)
	}
	if math.is_inf(best_score) do return

	// Smooth the boundary: a face with two or three neighbours on the other
	// side joins them (removes stair-steps), keeping both sides non-empty.
	for _ in 0 ..< 4 {
		changed := false
		for i in 0 ..< nf {
			other := 0
			for k in 0 ..< 3 {
				gc := 3 * int(faces[i]) + k
				o := cu.topo.opp[gc]
				if o < 0 || cu.cut[gc] do continue
				g := int(o) / 3
				if cu.in_set[g] != cu.stamp do continue
				j := int(cu.local_of[g])
				if best_side[j] != best_side[i] do other += 1
			}
			if other >= 2 { best_side[i] = 1 - best_side[i]; changed = true }
		}
		if !changed do break
	}
	// Let the seam find the cheapest path near where the field put it. Not on
	// round objects: a shorter loop off the equator would break the mirrored
	// halves.
	if !cu.round[cu.root_of[faces[0]]] do refine_split(cu, faces, best_side)
	// The file's polygons stay whole: a quad's two triangles on one side.
	unify_polygon_sides(cu.m, faces, best_side)

	// Each side must be one connected region: smoothing (or an uneven field)
	// can leave islands, which would become extra pieces without a split.
	// Islands join the side around them.
	for s in ([2]u8{0, 1}) {
		comp := make([]i32, nf, context.temp_allocator)
		for &c in comp do c = -1
		sizes := make([dynamic]int, context.temp_allocator)
		queue := make([dynamic]i32, context.temp_allocator)
		for start in 0 ..< nf {
			if best_side[start] != s || comp[start] >= 0 do continue
			id := i32(len(sizes))
			append(&sizes, 0)
			clear(&queue)
			append(&queue, i32(start))
			comp[start] = id
			for h := 0; h < len(queue); h += 1 {
				i := int(queue[h])
				sizes[id] += 1
				for k in 0 ..< 3 {
					gc := 3 * int(faces[i]) + k
					o := cu.topo.opp[gc]
					if o < 0 || cu.cut[gc] do continue
					g := int(o) / 3
					if cu.in_set[g] != cu.stamp do continue
					j := int(cu.local_of[g])
					if best_side[j] != s || comp[j] >= 0 do continue
					comp[j] = id
					append(&queue, i32(j))
				}
			}
		}
		keep := 0
		for sz, i in sizes do if sz > sizes[keep] do keep = i
		for i in 0 ..< nf do if best_side[i] == s && comp[i] != i32(keep) do best_side[i] = 1 - s
	}
	la := make([dynamic]i32, context.temp_allocator)
	lb := make([dynamic]i32, context.temp_allocator)
	for f, i in faces {
		if best_side[i] == 0 do append(&la, f)
		else do append(&lb, f)
	}
	if len(la) == 0 || len(lb) == 0 do return
	return la[:], lb[:], true
}

// One field's sweep for split_piece: the thresholds it tries, each with a
// running-sum score and a bound on how far that can be from split_score's.
@(private = "file")
Field_Scan :: struct {
	cu:                ^Cutter,
	p:                 ^Piece_Mesh,
	edges:             []Piece_Edge,
	field:             []f64, // per local vertex
	edge_of:           []i32, // per local corner: its interior edge, or -1
	edge_w:            []f64, // per edge: seam cost
	total:             f64,
	lo_frac, hi_frac:  f64,
	found:             [dynamic]Field_Threshold, // heap (filled on any thread)
}

@(private = "file")
Field_Threshold :: struct {
	thr, score, err: f64,
}

@(private = "file")
scan_field :: proc(s: ^Field_Scan) {
	p := s.p
	nf := len(p.faces)
	area := s.cu.topo.area
	Pair :: struct { k: f64, i: i32 }
	pairs := make([]Pair, nf)
	defer delete(pairs)
	for i in 0 ..< nf {
		pairs[i] = {(s.field[p.mesh.indices[3 * i]] + s.field[p.mesh.indices[3 * i + 1]] + s.field[p.mesh.indices[3 * i + 2]]) / 3, i32(i)}
	}
	slice.sort_by(pairs, proc(a, b: Pair) -> bool { return a.k < b.k || (a.k == b.k && a.i < b.i) })
	in0 := make([]bool, nf)
	defer delete(in0)
	seam, area0, moved: f64 // moved: all seam cost added or removed (bounds the rounding)
	ptr := 0
	acc: f64
	next_target := s.lo_frac
	for pr in pairs {
		acc += area[p.faces[pr.i]]
		for next_target <= s.hi_frac + 1e-9 && acc >= next_target * s.total {
			thr := pr.k
			// Side 0: every face with a value <= thr (ties included).
			for ptr < nf && pairs[ptr].k <= thr {
				i := int(pairs[ptr].i)
				in0[i] = true
				area0 += area[p.faces[i]]
				for k in 0 ..< 3 {
					e := s.edge_of[3 * i + k]
					if e < 0 do continue
					ed := s.edges[e]
					j := int(ed.c0 / 3) == i ? int(ed.c1 / 3) : int(ed.c0 / 3)
					if j == i do continue
					w := s.edge_w[e]
					seam += in0[j] ? -w : w
					moved += w
				}
				ptr += 1
			}
			small := min(area0, s.total - area0)
			score, err := math.inf_f64(1), 0.0
			if small > 0 {
				score = max(seam, 0) / math.sqrt(small)
				// Generous: 1e-9 of all the cost moved (the running sum's
				// rounding), and 1e-7 relative for the areas and split_score's own.
				err = (1e-9 * moved + 1e-9 * abs(seam)) / math.sqrt(small) + 1e-7 * score
			}
			append(&s.found, Field_Threshold{thr, score, err})
			next_target += 0.05
		}
	}
}

// Seam cost of a two-sided labelling / sqrt(area of the smaller side).
@(private = "file")
split_score :: proc(cu: ^Cutter, p: Piece_Mesh, edges: []Piece_Edge, side: []u8, total: f64) -> f64 {
	seam, area0: f64
	for e in edges {
		if e.c1 < 0 do continue
		if side[e.c0 / 3] == side[e.c1 / 3] do continue
		gc := 3 * int(p.faces[e.c0 / 3]) + int(e.c0) % 3
		seam += f64(cu.topo.length[gc]) * (0.05 + f64(cu.topo.cost[gc]))
	}
	for f, i in p.faces do if side[i] == 0 do area0 += cu.topo.area[f]
	small := min(area0, total - area0)
	if small <= 0 do return math.inf_f64(1)
	return seam / math.sqrt(small)
}

// Eigenvectors of a symmetric 3x3 matrix, largest eigenvalue first (Jacobi).
@(private = "file")
principal_axes :: proc(a: matrix[3, 3]f64) -> [3][3]f64 {
	A := a
	V := linalg.MATRIX3F64_IDENTITY
	for _ in 0 ..< 30 {
		// Largest off-diagonal element.
		p, q := 0, 1
		if abs(A[0, 2]) > abs(A[p, q]) { p, q = 0, 2 }
		if abs(A[1, 2]) > abs(A[p, q]) { p, q = 1, 2 }
		if abs(A[p, q]) < 1e-15 * (abs(A[0, 0]) + abs(A[1, 1]) + abs(A[2, 2]) + 1e-300) do break
		theta := (A[q, q] - A[p, p]) / (2 * A[p, q])
		t := math.sign(theta) / (abs(theta) + math.sqrt(theta * theta + 1))
		if theta == 0 do t = 1
		c := 1 / math.sqrt(t * t + 1)
		s := t * c
		J := linalg.MATRIX3F64_IDENTITY
		J[p, p], J[q, q], J[p, q], J[q, p] = c, c, s, -s
		A = linalg.transpose(J) * A * J
		V = V * J
	}
	vals := [3]f64{A[0, 0], A[1, 1], A[2, 2]}
	idx := [3]int{0, 1, 2}
	for i in 0 ..< 3 do for j in i + 1 ..< 3 do if vals[idx[j]] > vals[idx[i]] do idx[i], idx[j] = idx[j], idx[i]
	out: [3][3]f64
	for i in 0 ..< 3 do out[i] = {V[0, idx[i]], V[1, idx[i]], V[2, idx[i]]}
	return out
}

// ---------------------------------------------------------------------------
// The driver

// Connected components of a face set (through uncut, manifold edges).
@(private = "file")
components :: proc(cu: ^Cutter, faces: []i32) -> [][]i32 {
	stamp := mark_set(cu, faces)
	seen := make(map[i32]bool, len(faces), context.temp_allocator)
	out := make([dynamic][]i32, context.temp_allocator)
	for f0 in faces {
		if f0 in seen do continue
		comp := make([dynamic]i32, context.temp_allocator)
		append(&comp, f0)
		seen[f0] = true
		for h := 0; h < len(comp); h += 1 {
			f := comp[h]
			for k in 0 ..< 3 {
				c := 3 * int(f) + k
				o := cu.topo.opp[c]
				if o < 0 || cu.cut[c] do continue
				g := i32(int(o) / 3)
				if cu.in_set[g] != stamp || g in seen do continue
				seen[g] = true
				append(&comp, g)
			}
		}
		append(&out, comp[:])
	}
	return out[:]
}

SHARP_ANGLE :: 80.0 * math.PI / 180 // always a seam (hard-surface corners)
MIN_SPLIT_FACES :: 24

// Quality slider -> allowed symmetric Dirichlet energy per piece (1 =
// perfect; 1.035 is about +-15% local scale): 0 (fewest seams) allows 1.25,
// the default 0.4 about 1.05, 1 (least stretch) 1.005.
quality_to_max_energy :: proc(q: f32) -> f64 {
	return 1 + 0.25 * math.pow(0.02, f64(clamp(q, 0, 1)))
}

// Segments and flattens the mesh. Returns the charts in model units, ready
// for pack_uv_charts.
ozone_cut :: proc(m: Mesh, quality: f32, hide: f32 = 0, up: [3]f32 = {0, 1, 0}, marks: ^Seam_Marks = nil, guide: []f32 = nil, follow: f32 = 0, lines: []f32 = nil, follow_lines: f32 = 0, field: ^Cross_Field = nil, follow_field: f32 = 0, only_marked := false, darts := false) -> (charts: Uv_Charts) {
	sync.atomic_store(&unwrap_progress, 0)
	nf := triangle_count(m)
	vis: []f32
	if hide > 0 { phase_mark("(before visibility)"); vis = seam_visibility(m, up); phase_mark("seam visibility (rays)") }
	defer delete(vis)
	trace := os.get_env("OZONE_TRACE", context.temp_allocator) != ""
	cu := Cutter{
		m = m, topo = corner_topo_build(m, vis, hide, marks, guide, follow, lines, follow_lines, field, follow_field),
		cut = make([]bool, 3 * nf), piece_of = make([]i32, nf),
		root_of = make([]i32, nf),
		in_set = make([]i32, nf), local_of = make([]i32, nf), // this thread's scratch
		max_energy = quality_to_max_energy(quality),
		t0 = time.tick_now(),
		only_marked = only_marked,
		darts = darts,
	}
	defer { corner_topo_destroy(&cu.topo); delete(cu.cut); delete(cu.piece_of); delete(cu.in_set); delete(cu.local_of); delete(cu.root_of); delete(cu.round); delete(cu.splits) }
	for f in 0 ..< nf { cu.piece_of[f] = -1; cu.total_area += cu.topo.area[f] }
	if !only_marked do cut_feature_lines(&cu) // sharp edges: seams of their own
	if marks != nil && len(marks.cut) == 3 * nf {
		// Painted seams are seams from the start, and stay (no merge reopens them).
		cu.user_cut = marks.cut
		inner := polygon_inner_edges(m, context.temp_allocator) // never along a polygon's diagonal
		for c in 0 ..< 3 * nf do if marks.cut[c] && (inner == nil || !inner[c]) {
			cu.cut[c] = true
			if o := cu.topo.opp[c]; o >= 0 do cu.cut[o] = true
		}
	}

	// Face sets waiting to be cut, and the accepted pieces, shared by the
	// worker threads. Pieces never share an edge, so the seam flags they set
	// never overlap; only the lists need the lock.
	sh: Shared_Work
	defer { for w in sh.work do delete(w); delete(sh.work) }
	{
		// Initial components (one thread, its own scratch).
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena)
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)
		all := make([]i32, nf, context.temp_allocator)
		for &f, i in all do f = i32(i)
		if trace {
			sizes := make([dynamic]int, context.temp_allocator)
			for comp in components(&cu, all) do append(&sizes, len(comp))
			small_shells := 0
			for s in sizes do if s < 200 do small_shells += 1
			sharp := 0
			for c in 0 ..< 3 * nf do if cu.cut[c] do sharp += 1
			fmt.eprintfln("start: %d components after sharp cuts (%d under 200 faces), %d sharp half-edges", len(sizes), small_shells, sharp)
		}
		for comp in components(&cu, all) {
			root := i32(len(cu.round))
			for f in comp do cu.root_of[f] = root
			append(&cu.round, is_round(&cu, comp))
			append(&cu.splits, 0)
			// Round objects keep their own rule (one slit, or two halves along the
			// equator): the cross field doesn't steer their seams.
			if cu.round[root] && cu.topo.field_factor != nil do for f in comp do for k in 0 ..< 3 {
				c := 3 * int(f) + k
				cu.topo.cost[c] /= cu.topo.field_factor[c]
				cu.topo.field_factor[c] = 1
			}
			push_work(&sh, comp)
		}
	}

	// Each worker has its own copy of the Cutter with private scratch
	// (in_set, local_of, stamp); everything else is shared by reference.
	n_workers := clamp(os.get_processor_core_count(), 1, 32)
	if s := os.get_env("OZONE_THREADS", context.temp_allocator); s != "" { v, _ := strconv.parse_int(s); n_workers = clamp(v, 1, 64) } // for testing
	data := make([]Worker_Data, n_workers)
	defer delete(data)
	threads := make([]^thread.Thread, n_workers)
	defer delete(threads)
	for i in 0 ..< n_workers {
		data[i] = {cu = cu, sh = &sh, trace = trace}
		data[i].cu.in_set = make([]i32, nf)
		data[i].cu.local_of = make([]i32, nf)
		data[i].cu.stamp = 0
	}
	for i in 1 ..< n_workers do threads[i] = thread.create_and_start_with_poly_data(&data[i], cut_worker)
	cut_worker(&data[0])
	for i in 1 ..< n_workers { thread.join(threads[i]); thread.destroy(threads[i]) }
	for &d in data { delete(d.cu.in_set); delete(d.cu.local_of) }

	// Same order every run, whatever the threads did: by each piece's first face.
	// Before the merges too: piece numbers break ties there (which neighbour
	// a small piece joins, which link of a chain is cut).
	first_face :: proc(p: Accepted_Piece) -> i32 {
		lo := max(i32)
		for f in p.pm.faces do lo = min(lo, f)
		return lo
	}
	by_first_face :: proc(a, b: Accepted_Piece) -> bool { return first_face(a) < first_face(b) }
	slice.sort_by(sh.pieces[:], by_first_face)
	// Groups refused in one round, by their pieces: the same pieces would be
	// refused again (nothing they depend on has changed), so they are not retried.
	refused := make(map[string]bool)
	defer { for k in refused do delete(k); delete(refused) }
	if !only_marked do for _ in 0 ..< 3 {
		// Rounds, so chains (a joins b, b joins c) resolve one step at a time.
		if merge_small_pieces(&cu, &sh, trace, &refused) == 0 do break
	}

	slice.sort_by(sh.pieces[:], by_first_face)

	// Collect the charts.
	charts.uv_index = make([]u32, 3 * nf)
	charts.face_chart = make([]i32, nf)
	charts.chart_count = len(sh.pieces)
	for &pc, id in sh.pieces {
		base := u32(len(charts.uvs))
		for v, i in pc.pm.src {
			append(&charts.uvs, pc.uvs[i])
			append(&charts.src, v)
		}
		for f, i in pc.pm.faces {
			charts.face_chart[f] = i32(id)
			for k in 0 ..< 3 do charts.uv_index[3 * int(f) + k] = base + pc.pm.mesh.indices[3 * i + k]
		}
		delete(pc.uvs)
		delete(pc.pm.faces)
		piece_mesh_destroy(&pc.pm)
	}
	delete(sh.pieces)
	// For cuts made later to pack tighter (boxcut.odin): what a seam costs on
	// each edge, and the faces of round objects, which keep their one seam.
	charts.edge_cost = make([]f32, 3 * nf)
	for c in 0 ..< 3 * nf do charts.edge_cost[c] = cu.topo.length[c] * cu.topo.cost[c]
	charts.no_cut = make([]bool, nf)
	for f in 0 ..< nf do charts.no_cut[f] = cu.round[cu.root_of[f]] || only_marked // only my seams: Box Cutter adds none
	if only_marked {
		// Charts with a seam nobody painted: the cut they needed to lie flat.
		forced := make([]bool, charts.chart_count, context.temp_allocator)
		for c in 0 ..< 3 * nf do if cu.cut[c] && cu.topo.opp[c] >= 0 && !(cu.user_cut != nil && cu.user_cut[c]) do forced[charts.face_chart[c / 3]] = true
		for x in forced do if x do charts.forced_cuts += 1
	}
	return
}

@(private = "file")
Shared_Work :: struct {
	mutex:     sync.Mutex,
	cond:      sync.Cond,
	work:      [dynamic][]i32,
	active:    int, // workers processing an item
	pieces:    [dynamic]Accepted_Piece,
	area_done: f64,
}

@(private = "file")
Worker_Data :: struct {
	cu:    Cutter,
	sh:    ^Shared_Work,
	trace: bool,
}

@(private = "file")
push_work :: proc(sh: ^Shared_Work, faces: []i32) {
	w := make([]i32, len(faces))
	copy(w, faces)
	sync.mutex_lock(&sh.mutex)
	append(&sh.work, w)
	sync.mutex_unlock(&sh.mutex)
	sync.cond_signal(&sh.cond)
}

@(private = "file")
cut_worker :: proc(wd: ^Worker_Data) {
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.temp_allocator = mem.dynamic_arena_allocator(&arena)
	sh := wd.sh
	for {
		sync.mutex_lock(&sh.mutex)
		for len(sh.work) == 0 && sh.active > 0 do sync.cond_wait(&sh.cond, &sh.mutex)
		if len(sh.work) == 0 {
			// Nothing queued and nobody working: done. Wake the others.
			sync.mutex_unlock(&sh.mutex)
			sync.cond_broadcast(&sh.cond)
			return
		}
		faces := pop(&sh.work)
		sh.active += 1
		sync.mutex_unlock(&sh.mutex)

		sync.atomic_add(&solver_busy, 1) // the solver uses the cores left idle (supernodal.odin)
		process_faces(&wd.cu, sh, faces, wd.trace)
		sync.atomic_sub(&solver_busy, 1)
		delete(faces)
		free_all(context.temp_allocator)

		sync.mutex_lock(&sh.mutex)
		sh.active -= 1
		finished := sh.active == 0 && len(sh.work) == 0
		sync.mutex_unlock(&sh.mutex)
		if finished do sync.cond_broadcast(&sh.cond)
	}
}

// One face set: split into components, make a disk, flatten, then accept or
// split in two (the halves go back on the queue).
@(private = "file")
process_faces :: proc(cu: ^Cutter, sh: ^Shared_Work, faces: []i32, trace: bool) {
	parts := components(cu, faces)
	if len(parts) > 1 {
		for part in parts do push_work(sh, part)
		return
	}
	root := cu.root_of[faces[0]]
	round := cu.round[root]
	t_disk := time.tick_now()
	extra: []bool
	disk := false
	if len(faces) <= 40_000 || round || cu.only_marked do extra, disk = make_disk(cu, faces)
	ms_disk := time.duration_milliseconds(time.tick_since(t_disk))
	t_flat := time.tick_now()
	area: f64
	for f in faces do area += cu.topo.area[f]
	small := len(faces) < MIN_SPLIT_FACES || area < 1e-5 * cu.total_area

	uvs: [][2]f32
	energy := math.inf_f64(1)
	p := build_piece(cu, faces, disk ? extra : nil)
	// Huge pieces that are not round are split without trying: an organic
	// shape that big is never flat enough, and flattening it is slow.
	huge := len(faces) > 40_000 && !round && !cu.only_marked
	if disk && !huge {
		// A huge round piece only needs to show whether one piece is good
		// enough; a few steps tell.
		steps := len(faces) > 40_000 ? 6 : 30
		if fu, e, fok := flatten_piece(p, steps); fok { uvs, energy = fu, e }
	}
	ms_flat := time.duration_milliseconds(time.tick_since(t_flat))
	t_split := time.tick_now()
	split_ok := false
	a, b: []i32
	// Only one face set of a round object exists before its first split, so
	// this check-then-increment cannot race.
	capped := round && sync.atomic_load(&cu.splits[root]) >= 1
	if !cu.only_marked && !(energy <= cu.max_energy || small || capped) && !sync.atomic_load(&unwrap_cancel) {
		a, b, split_ok = split_piece(cu, faces)
		// A dart instead, if it is enough and cheaper (try_darts).
		if split_ok && cu.darts && disk && uvs != nil {
			if dx, dp, duv, de, dok := try_darts(cu, faces, extra, p, uvs, split_seam_cost(cu, a, b)); dok {
				delete(uvs)
				piece_mesh_destroy(&p)
				extra, p, uvs, energy, split_ok = dx, dp, duv, de, false
				if trace do fmt.eprintfln("dart: piece of %d faces within the bound (energy %.4f)", len(faces), energy)
			}
		}
		if split_ok do sync.atomic_add(&cu.splits[root], 1)
	}
	if trace do fmt.eprintfln("[%5.0f ms] piece %d faces  disk %v  energy %.4f  disk %.0f ms  flatten %.0f ms  split %.0f ms -> %s", time.duration_milliseconds(time.tick_since(cu.t0)), len(faces), disk, energy, ms_disk, ms_flat, time.duration_milliseconds(time.tick_since(t_split)), split_ok ? "split" : "accepted")
	if trace && len(faces) < 200 {
		// Where it is and which way it faces (to tell pieces apart).
		cen, nrm: [3]f32
		area: f32
		for f in faces {
			p0, p1, p2 := cu.m.positions[cu.m.indices[3 * f]], cu.m.positions[cu.m.indices[3 * f + 1]], cu.m.positions[cu.m.indices[3 * f + 2]]
			cr := linalg.cross(p1 - p0, p2 - p0)
			a := linalg.length(cr) / 2
			cen += (p0 + p1 + p2) / 3 * a
			nrm += cr / 2
			area += a
		}
		fmt.eprintfln("small piece %d faces  disk %v  energy %.4f  why: %s  centre %.3v  area %.4g  normal %.2v", len(faces), disk, energy, small ? "too small to split" : energy <= cu.max_energy ? "good enough" : capped ? "round cap" : "split failed", cen / max(area, 1e-20), area, linalg.normalize0(nrm))
	}
	if !split_ok {
		// Accept: good enough, too small to split, or not splittable.
		if uvs == nil do uvs = project_piece(p)
		if disk do for f, i in faces do for k in 0 ..< 3 do if extra[3 * i + k] {
			c := 3 * int(f) + k
			cu.cut[c] = true
			if o := cu.topo.opp[c]; o >= 0 do cu.cut[o] = true
		}
		kept := make([]i32, len(faces))
		copy(kept, faces)
		p.faces = kept
		sync.mutex_lock(&sh.mutex)
		append(&sh.pieces, Accepted_Piece{pm = p, uvs = uvs, energy = energy})
		sh.area_done += area
		done := sh.area_done
		sync.mutex_unlock(&sh.mutex)
		sync.atomic_store(&unwrap_progress, f32(0.9 * done / cu.total_area))
		return
	}
	delete(uvs)
	piece_mesh_destroy(&p)
	// The boundary between the halves becomes a seam.
	mark_set(cu, b)
	for f in a do for k in 0 ..< 3 {
		c := 3 * int(f) + k
		o := cu.topo.opp[c]
		if o >= 0 && cu.in_set[int(o) / 3] == cu.stamp { cu.cut[c] = true; cu.cut[o] = true }
	}
	push_work(sh, a)
	push_work(sh, b)
}

// Closed and nearly spherical? Sphericity pi^(1/3) (6V)^(2/3) / A is 1 for a
// sphere, 0.81 for a cube; above 0.9 counts as round.
@(private = "file")
is_round :: proc(cu: ^Cutter, faces: []i32) -> bool {
	volume, area: f64
	for f in faces {
		for k in 0 ..< 3 do if cu.topo.opp[3 * int(f) + k] < 0 do return false // open: not a solid
		p0, p1, p2 := cu.m.positions[cu.m.indices[3 * int(f)]], cu.m.positions[cu.m.indices[3 * int(f) + 1]], cu.m.positions[cu.m.indices[3 * int(f) + 2]]
		a := [3]f64{f64(p0.x), f64(p0.y), f64(p0.z)}
		b := [3]f64{f64(p1.x), f64(p1.y), f64(p1.z)}
		c := [3]f64{f64(p2.x), f64(p2.y), f64(p2.z)}
		volume += linalg.dot(a, linalg.cross(b, c)) / 6
		area += cu.topo.area[f]
	}
	if area <= 0 do return false
	psi := math.cbrt(math.PI) * math.pow(6 * abs(volume), 2.0 / 3.0) / area
	return psi > 0.9
}

// Min-cut refinement of a two-sided split (the "fuzzy region + graph cut"
// idea of Katz & Tal 2003). Faces within a band of rings around the current
// seam may change side; faces outside it stay. The seam then becomes the
// cheapest cut through the band: short, along creases and through hidden
// places, since every edge costs length x seam cost (cost includes the
// visibility from ao.odin). Max-flow by Dinic's algorithm (1970).
@(private = "file")
refine_split :: proc(cu: ^Cutter, faces: []i32, side: []u8) {
	nf := len(faces)
	if nf < 16 do return
	neighbour :: proc(cu: ^Cutter, faces: []i32, i, k: int) -> int {
		gc := 3 * int(faces[i]) + k
		o := cu.topo.opp[gc]
		if o < 0 || cu.cut[gc] do return -1
		g := int(o) / 3
		if cu.in_set[g] != cu.stamp do return -1
		return int(cu.local_of[g])
	}
	// Rings from the seam, both sides.
	ring := make([]i32, nf, context.temp_allocator)
	for &r in ring do r = -1
	queue := make([dynamic]i32, context.temp_allocator)
	for i in 0 ..< nf do for k in 0 ..< 3 {
		j := neighbour(cu, faces, i, k)
		if j >= 0 && side[j] != side[i] { ring[i] = 0; append(&queue, i32(i)); break }
	}
	if len(queue) == 0 do return
	rings := i32(clamp(int(0.25 * math.sqrt(f64(nf))), 3, 40))
	for h := 0; h < len(queue); h += 1 {
		i := int(queue[h])
		if ring[i] >= rings do continue
		for k in 0 ..< 3 {
			j := neighbour(cu, faces, i, k)
			if j < 0 || ring[j] >= 0 do continue
			ring[j] = ring[i] + 1
			append(&queue, i32(j))
		}
	}
	// Both sides need faces outside the band, or there is nothing to anchor.
	core: [2]bool
	for i in 0 ..< nf do if ring[i] < 0 do core[side[i]] = true
	if !core[0] || !core[1] do return

	// Graph: band faces + source (side 0 core) + sink (side 1 core).
	node := make([]i32, nf, context.temp_allocator)
	nn: i32 = 0
	for i in 0 ..< nf { node[i] = -1; if ring[i] >= 0 { node[i] = nn; nn += 1 } }
	S, T := nn, nn + 1
	links := make([dynamic]Cut_Link, context.temp_allocator)
	for i in 0 ..< nf {
		if node[i] < 0 do continue
		for k in 0 ..< 3 {
			j := neighbour(cu, faces, i, k)
			if j < 0 do continue
			gc := 3 * int(faces[i]) + k
			w := f64(cu.topo.length[gc]) * (0.05 + f64(cu.topo.cost[gc]))
			if node[j] >= 0 {
				if j > i do append(&links, Cut_Link{node[i], node[j], w, w})
			} else if side[j] == 0 {
				append(&links, Cut_Link{S, node[i], CUT_INF, 0})
			} else {
				append(&links, Cut_Link{node[i], T, CUT_INF, 0})
			}
		}
	}
	// Band faces on the source side of the minimum cut take side 0, the rest side 1.
	reach := min_cut(int(nn) + 2, S, T, links[:])
	for i in 0 ..< nf do if node[i] >= 0 do side[i] = reach[node[i]] ? 0 : 1
}

// Sharp edges are cut from the start only where they form a feature line:
// a connected chain of sharp edges at least 3% of the model's size long
// (box edges, panel lines). Short sharp bits on sculpted surfaces (spikes in
// a mane) would otherwise fence off tiny islands; they still attract seams
// through their low seam cost.
@(private = "file")
cut_feature_lines :: proc(cu: ^Cutter) {
	nc := len(cu.topo.opp)
	lo, hi := mesh_bounds(cu.m)
	min_length := 0.03 * f64(linalg.length(hi - lo))
	// Union-find over vertices joined by sharp edges; chain length per root.
	nv := len(cu.m.positions)
	parent := make([]i32, nv, context.temp_allocator)
	for &p, i in parent do p = i32(i)
	find :: proc(parent: []i32, x: i32) -> i32 {
		x := x
		for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
		return x
	}
	sharp :: proc(cu: ^Cutter, c: int) -> bool {
		o := cu.topo.opp[c]
		return o >= 0 && int(o) > c && cu.topo.angle[c] > SHARP_ANGLE // each edge once
	}
	for c in 0 ..< nc do if sharp(cu, c) {
		a := find(parent, i32(cu.m.indices[c]))
		b := find(parent, i32(cu.m.indices[next_corner(c)]))
		if a != b do parent[b] = a
	}
	length := make(map[i32]f64, context.temp_allocator)
	for c in 0 ..< nc do if sharp(cu, c) {
		length[find(parent, i32(cu.m.indices[c]))] += f64(cu.topo.length[c])
	}
	for c in 0 ..< nc do if sharp(cu, c) {
		if length[find(parent, i32(cu.m.indices[c]))] < min_length do continue
		cu.cut[c] = true
		cu.cut[cu.topo.opp[c]] = true
	}
}

MERGE_FACES :: 200 // pieces smaller than this try to join a neighbour

// Small islands are a nuisance in a UV layout (hard to paint, waste
// padding). Each small piece is assigned to the neighbouring piece it shares
// the longest seam with; every group (neighbour + its small pieces) is merged
// and flattened again, and kept only if the result is a disk whose distortion
// stays within the bound (or within 2% of the neighbour's own). Groups never
// share faces, so they are merged in parallel.
@(private = "file")
merge_small_pieces :: proc(cu: ^Cutter, sh: ^Shared_Work, trace: bool, refused: ^map[string]bool) -> (absorbed: int) {
	n := len(sh.pieces)
	if n < 2 do return
	nf := len(cu.piece_of)
	for f in 0 ..< nf do cu.piece_of[f] = -1
	for p, id in sh.pieces do for f in p.pm.faces do cu.piece_of[f] = i32(id)

	// Best neighbour (longest shared seam) of every small piece.
	target := make([]i32, n)
	defer delete(target)
	for &t in target do t = -1
	for p, id in sh.pieces {
		if len(p.pm.faces) >= MERGE_FACES do continue
		shared := make(map[i32]f64, context.temp_allocator)
		for f in p.pm.faces do for k in 0 ..< 3 {
			c := 3 * int(f) + k
			o := cu.topo.opp[c]
			if o < 0 do continue
			q := cu.piece_of[int(o) / 3]
			if q < 0 || q == i32(id) do continue
			// Not across long feature lines (hard-surface edges stay seams).
			if cu.topo.angle[c] > SHARP_ANGLE || (cu.user_cut != nil && cu.user_cut[c]) do continue // hard edges and painted seams stay
			shared[q] += f64(cu.topo.length[c])
		}
		best, best_len := i32(-1), 0.0
		for q, l in shared do if l > best_len || (l == best_len && q < best) { best, best_len = q, l }
		// A small piece joins a bigger one (two small ones: the bigger takes it).
		if best >= 0 && (len(sh.pieces[best].pm.faces) >= MERGE_FACES || len(sh.pieces[best].pm.faces) > len(p.pm.faces)) do target[id] = best
	}
	// Chains (a -> b -> c) are cut: a piece that receives others stays put.
	for id in 0 ..< n do if target[id] >= 0 && target[target[id]] >= 0 do target[target[id]] = -1
	groups := make([][dynamic]i32, n)
	defer { for g in groups do delete(g); delete(groups) }
	for id in 0 ..< n do if target[id] >= 0 do append(&groups[target[id]], i32(id))

	Merge_Job :: struct {
		cu:       Cutter,
		sh:       ^Shared_Work,
		owners:   []i32,      // pieces receiving small ones
		groups:   [][dynamic]i32,
		next:     ^int,       // shared counter into owners
		results:  []Accepted_Piece,
		merged:   []bool,
	}
	owners := make([dynamic]i32)
	defer delete(owners)
	keys := make([]string, n, context.temp_allocator)
	for id in 0 ..< n do if len(groups[id]) > 0 {
		// The group by its pieces' faces (first face and count; pieces only
		// ever grow, so this names one face set).
		b: [dynamic]u8
		b.allocator = context.temp_allocator
		key_piece :: proc(b: ^[dynamic]u8, p: Accepted_Piece) {
			lo := max(i32)
			for f in p.pm.faces do lo = min(lo, f)
			v := [2]i32{lo, i32(len(p.pm.faces))}
			append(b, ..mem.any_to_bytes(v))
		}
		key_piece(&b, sh.pieces[id])
		for s in groups[id] do key_piece(&b, sh.pieces[s])
		keys[id] = string(b[:])
		if keys[id] in refused^ do continue
		append(&owners, i32(id))
	}
	if len(owners) == 0 do return
	results := make([]Accepted_Piece, n)
	defer delete(results)
	merged := make([]bool, n)
	defer delete(merged)
	counter := 0
	run :: proc(j: ^Merge_Job) {
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena)
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)
		for {
			i := sync.atomic_add(j.next, 1)
			if i >= len(j.owners) do return
			owner := j.owners[i]
			sync.atomic_add(&solver_busy, 1)
			merge_group(&j.cu, j.sh, owner, j.groups[owner][:], &j.results[owner], j.merged)
			sync.atomic_sub(&solver_busy, 1)
			free_all(context.temp_allocator)
		}
	}
	workers := clamp(os.get_processor_core_count(), 1, 32)
	if s := os.get_env("OZONE_THREADS", context.temp_allocator); s != "" { v, _ := strconv.parse_int(s); workers = clamp(v, 1, 64) }
	jobs := make([]Merge_Job, workers)
	defer delete(jobs)
	threads := make([]^thread.Thread, workers)
	defer delete(threads)
	for i in 0 ..< workers {
		jobs[i] = {cu = cu^, sh = sh, owners = owners[:], groups = groups, next = &counter, results = results, merged = merged}
		jobs[i].cu.in_set = make([]i32, nf)
		jobs[i].cu.local_of = make([]i32, nf)
		jobs[i].cu.stamp = 0
	}
	for i in 1 ..< workers do threads[i] = thread.create_and_start_with_poly_data(&jobs[i], run)
	run(&jobs[0])
	for i in 1 ..< workers { thread.join(threads[i]); thread.destroy(threads[i]) }
	for &jb in jobs { delete(jb.cu.in_set); delete(jb.cu.local_of) }
	for o in owners do if !merged[o] do refused[strings.clone(keys[o])] = true

	// Replace owners by their merged pieces; drop the absorbed ones.
	kept := make([dynamic]Accepted_Piece)
	for p, id in sh.pieces {
		if merged[id] {
			// Either an owner (replaced) or absorbed into one.
			if results[id].pm.faces != nil {
				delete(p.uvs); delete(p.pm.faces)
				pp := p
				piece_mesh_destroy(&pp.pm)
				append(&kept, results[id])
			} else {
				delete(p.uvs); delete(p.pm.faces)
				pp := p
				piece_mesh_destroy(&pp.pm)
				absorbed += 1
			}
			continue
		}
		append(&kept, p)
	}
	if trace {
		small_left, shells := 0, 0
		for p in kept do if len(p.pm.faces) < MERGE_FACES {
			small_left += 1
			seamless := true // no neighbouring piece at all: a separate shell
			for f in p.pm.faces do for k in 0 ..< 3 do if o := cu.topo.opp[3 * int(f) + k]; o >= 0 && cu.cut[3 * int(f) + k] do seamless = false
			if seamless do shells += 1
		}
		fmt.eprintfln("after merge: %d small pieces left, %d of them separate shells of the mesh", small_left, shells)
	}
	if trace do fmt.eprintfln("merge: %d small pieces absorbed, %d pieces left", absorbed, len(kept))
	delete(sh.pieces)
	sh.pieces = kept
	return
}

// Tries one group: the owner plus its small pieces as one piece.
@(private = "file")
merge_group :: proc(cu: ^Cutter, sh: ^Shared_Work, owner: i32, small: []i32, out: ^Accepted_Piece, merged: []bool) {
	own := sh.pieces[owner]
	faces := make([dynamic]i32, context.temp_allocator)
	append(&faces, ..own.pm.faces)
	for s in small do append(&faces, ..sh.pieces[s].pm.faces)
	// Open the seams between the owner and its small pieces (and between
	// small pieces of the group); remember them to restore on failure.
	member := make(map[i32]bool, len(small) + 1, context.temp_allocator)
	member[owner] = true
	for s in small do member[s] = true
	opened := make([dynamic]int, context.temp_allocator)
	for f in faces do for k in 0 ..< 3 {
		c := 3 * int(f) + k
		o := cu.topo.opp[c]
		if o < 0 || !cu.cut[c] do continue
		q := cu.piece_of[int(o) / 3]
		if q == cu.piece_of[f] || !(q in member) do continue
		if cu.topo.angle[c] > SHARP_ANGLE || (cu.user_cut != nil && cu.user_cut[c]) do continue
		cu.cut[c] = false
		append(&opened, c)
	}
	restore :: proc(cu: ^Cutter, opened: []int) { for c in opened do cu.cut[c] = true }
	if len(components(cu, faces[:])) != 1 { restore(cu, opened[:]); merge_note(owner, len(small), "not connected"); return }
	extra, disk := make_disk(cu, faces[:])
	if !disk { restore(cu, opened[:]); merge_note(owner, len(small), "no disk"); return }
	p := build_piece(cu, faces[:], extra)
	uvs, energy, ok := flatten_piece(p, 30)
	limit := max(cu.max_energy, own.energy * 1.02)
	if !ok || energy > limit do merge_note(owner, len(small), fmt.tprintf("energy %.4f > %.4f", energy, limit))
	if !ok || energy > limit {
		delete(uvs)
		piece_mesh_destroy(&p)
		restore(cu, opened[:])
		return
	}
	for f, i in faces do for k in 0 ..< 3 do if extra[3 * i + k] {
		c := 3 * int(f) + k
		cu.cut[c] = true
		if o := cu.topo.opp[c]; o >= 0 do cu.cut[o] = true
	}
	kept := make([]i32, len(faces))
	copy(kept, faces[:])
	p.faces = kept
	out^ = Accepted_Piece{pm = p, uvs = uvs, energy = energy}
	merged[owner] = true
	for s in small do merged[s] = true
}

@(private = "file")
merge_note :: proc(owner: i32, small: int, why: string) {
	if os.get_env("OZONE_TRACE", context.temp_allocator) != "" do fmt.eprintfln("merge into piece %d (%d small) refused: %s", owner, small, why)
}

// ---------------------------------------------------------------------------
// Darts (Fang & Ding 2014; the cone points of Boundary First Flattening): a
// piece that is too distorted gets a short slit from its border towards where
// it is most distorted, instead of being split in two. A dart is kept only if
// it brings the piece within the bound with less seam cost than the split.

DART_TRIES :: 3 // darts per piece, each towards the worst place left
DART_SPREAD :: 1.5 // a darted chart may be at most this much longer (UV box) than before
DART_ALLOWANCE :: 0.5 // a dart must bring the piece within this share of the allowed distortion (a split leaves halves well inside it)

// Per triangle of a flattened piece: its symmetric Dirichlet energy (1 = no
// distortion).
@(private = "file")
face_energies :: proc(p: Piece_Mesh, uvs: [][2]f32) -> []f64 {
	nf := len(p.mesh.indices) / 3
	out := make([]f64, nf, context.temp_allocator)
	for i in 0 ..< nf {
		out[i] = 1
		ia, ib, ic := p.mesh.indices[3 * i], p.mesh.indices[3 * i + 1], p.mesh.indices[3 * i + 2]
		p0, p1, p2 := linalg.array_cast(p.mesh.positions[ia], f64), linalg.array_cast(p.mesh.positions[ib], f64), linalg.array_cast(p.mesh.positions[ic], f64)
		e1, e2 := p1 - p0, p2 - p0
		l1 := linalg.length(e1)
		if l1 <= 0 do continue
		x := e1 / l1
		q2 := [2]f64{linalg.dot(e2, x), linalg.length(linalg.cross(x, e2))}
		if q2.y <= 1e-30 do continue
		u0, u1, u2 := linalg.array_cast(uvs[ia], f64), linalg.array_cast(uvs[ib], f64), linalg.array_cast(uvs[ic], f64)
		// J maps the triangle's own 2D frame to the UVs: J [q1 q2] = [u1-u0 u2-u0].
		a, b := u1 - u0, u2 - u0
		// inverse of [[l1, q2.x], [0, q2.y]]
		j00 := a.x / l1; j10 := a.y / l1
		j01 := (b.x - j00 * q2.x) / q2.y; j11 := (b.y - j10 * q2.x) / q2.y
		det := j00 * j11 - j01 * j10
		if det <= 1e-30 { out[i] = math.inf_f64(1); continue }
		fro := j00 * j00 + j01 * j01 + j10 * j10 + j11 * j11
		out[i] = 0.25 * (fro + fro / (det * det)) // (s1² + s2² + s1^-2 + s2^-2) / 4
	}
	return out
}

// Tries darts on a piece whose flattening is over the bound. `extra` (local
// corners, from make_disk) is not changed; on success the new cuts, UVs,
// piece and energy are returned. `split_cost`: what the split would cost.
@(private = "file")
try_darts :: proc(cu: ^Cutter, faces: []i32, extra: []bool, p: Piece_Mesh, uvs: [][2]f32, split_cost: f64) -> (out_extra: []bool, out_p: Piece_Mesh, out_uvs: [][2]f32, energy: f64, ok: bool) {
	cur := make([]bool, len(extra), context.temp_allocator)
	copy(cur, extra)
	cp := p
	cuv := uvs
	owned := false // cp and cuv are ours (not the caller's)
	extent0 := uv_extent(uvs) // the dart may not unroll the piece into a long ribbon
	cost := 0.0
	for _ in 0 ..< DART_TRIES {
		edges := piece_edges(cp)
		n := len(cp.mesh.positions)
		on_border := make([]bool, n, context.temp_allocator)
		for e in edges do if e.c1 < 0 { on_border[e.a] = true; on_border[e.b] = true }
		// The worst vertex: area-weighted excess energy of its triangles.
		fe := face_energies(cp, cuv)
		score := make([]f64, n, context.temp_allocator)
		for i in 0 ..< len(fe) {
			ar := cu.topo.area[faces[i]]
			ex := min(fe[i], 100) - 1
			for k in 0 ..< 3 do score[cp.mesh.indices[3 * i + k]] += ar * ex
		}
		// Spread over the neighbourhood (a few rounds of averaging), then
		// weighted by the distance from the border: the dart's tip goes where
		// the distortion sits deep inside the piece (the cone point), not at
		// the stretched rim it relieves.
		tmp := make([]f64, n, context.temp_allocator)
		deg := make([]f64, n, context.temp_allocator)
		for e in edges { deg[e.a] += 1; deg[e.b] += 1 }
		for _ in 0 ..< 8 {
			for v in 0 ..< n do tmp[v] = score[v]
			for e in edges { tmp[e.a] += score[e.b]; tmp[e.b] += score[e.a] }
			for v in 0 ..< n do score[v] = tmp[v] / (1 + deg[v])
		}
		borders := make([dynamic]i32, context.temp_allocator)
		for v in 0 ..< n do if on_border[v] do append(&borders, i32(v))
		gd := piece_graph(cu, cp, edges, true)
		depth, _, _ := dijkstra(gd, n, borders[:])
		target, best := -1, 0.0
		for v in 0 ..< n do if !on_border[v] && score[v] * depth[v] > best { target, best = v, score[v] * depth[v] }
		if target < 0 do break
		// The cheapest path from there to the border.
		g := piece_graph(cu, cp, edges)
		dist, via, hit := dijkstra(g, n, {i32(target)}, on_border)
		if hit < 0 do break
		cost += dist[hit]
		if os.get_env("OZONE_TRACE", context.temp_allocator) != "" && cost >= split_cost do fmt.eprintfln("  dart refused: path cost %.3f >= split %.3f", cost, split_cost)
		if cost >= split_cost do break
		cut_path(cp, edges, via, hit, cur)
		np := build_piece(cu, faces, cur)
		nuv, e, fok := flatten_piece(np, 30)
		if owned { delete(cuv); piece_mesh_destroy(&cp) }
		cp, cuv, owned = np, nuv, true
		if !fok { delete(cuv); piece_mesh_destroy(&cp); return }
		if os.get_env("OZONE_TRACE", context.temp_allocator) != "" do fmt.eprintfln("  dart try: path cost %.3f (split %.3f), energy %.4f (bound %.4f)", cost, split_cost, e, cu.max_energy)
		if e <= 1 + DART_ALLOWANCE * (cu.max_energy - 1) && !outline_crosses(cp, cuv) && uv_extent(cuv) <= DART_SPREAD * extent0 {
			// Dart accepted: the cuts in `cur`.
			out_extra = make([]bool, len(cur), context.temp_allocator)
			copy(out_extra, cur)
			return out_extra, cp, cuv, e, true
		}
	}
	if owned { delete(cuv); piece_mesh_destroy(&cp) }
	return
}

// Whether the piece's outline crosses itself in UV (a flattening that folds
// over itself globally, though no triangle flips). Segments in a uniform
// grid; neighbouring segments (sharing a vertex) don't count.
@(private = "file")
outline_crosses :: proc(p: Piece_Mesh, uvs: [][2]f32) -> bool {
	edges := piece_edges(p)
	segs := make([dynamic][2]i32, context.temp_allocator)
	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	for e in edges do if e.c1 < 0 {
		append(&segs, [2]i32{e.a, e.b})
		for v in ([2]i32{e.a, e.b}) { lo = linalg.min(lo, uvs[v]); hi = linalg.max(hi, uvs[v]) }
	}
	n := len(segs)
	if n < 4 do return false
	cells := max(1, int(math.sqrt(f64(n))))
	size := max(hi.x - lo.x, hi.y - lo.y) / f32(cells) + 1e-30
	grid := make(map[[2]i32][dynamic]i32, context.temp_allocator)
	cross :: proc(a, b, c: [2]f32) -> f32 { return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
	for s, i in segs {
		a, b := uvs[s[0]], uvs[s[1]]
		k0 := [2]i32{i32((min(a.x, b.x) - lo.x) / size), i32((min(a.y, b.y) - lo.y) / size)}
		k1 := [2]i32{i32((max(a.x, b.x) - lo.x) / size), i32((max(a.y, b.y) - lo.y) / size)}
		for x in k0.x ..= k1.x do for y in k0.y ..= k1.y {
			list := grid[{x, y}] or_else make([dynamic]i32, context.temp_allocator)
			for j in list {
				t := segs[j]
				if t[0] == s[0] || t[0] == s[1] || t[1] == s[0] || t[1] == s[1] do continue
				c, d := uvs[t[0]], uvs[t[1]]
				d1, d2 := cross(a, b, c), cross(a, b, d)
				d3, d4 := cross(c, d, a), cross(c, d, b)
				if ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0)) && d1 != 0 && d2 != 0 && d3 != 0 && d4 != 0 do return true
			}
			append(&list, i32(i))
			grid[{x, y}] = list
		}
	}
	return false
}

// The longer side of the UVs' bounding box.
@(private = "file")
uv_extent :: proc(uvs: [][2]f32) -> f32 {
	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	for q in uvs { lo = linalg.min(lo, q); hi = linalg.max(hi, q) }
	return max(hi.x - lo.x, hi.y - lo.y)
}

// What a split costs: the seam between a and b, as the cutter weighs edges.
@(private = "file")
split_seam_cost :: proc(cu: ^Cutter, a, b: []i32) -> (cost: f64) {
	mark_set(cu, b)
	for f in a do for k in 0 ..< 3 {
		c := 3 * int(f) + k
		o := cu.topo.opp[c]
		if o >= 0 && !cu.cut[c] && cu.in_set[int(o) / 3] == cu.stamp do cost += f64(cu.topo.length[c]) * (0.05 + f64(cu.topo.cost[c]))
	}
	return
}
