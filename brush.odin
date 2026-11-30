package ozone

// The seam brush: the artist paints on the model.
//   Cut   - drag across the surface; consecutive points under the cursor are
//           joined by the cheapest edge path (A*, edge length x seam cost, so
//           strokes snap to creases), and those edges become seams;
//   Keep  - paint an area where no seam may go (its edges cost 1000x);
//   Erase - clear both under the brush.
// The marks (Seam_Marks) are fixed input to OzoneUV's own cutting (cut.odin).

import "core:container/priority_queue"
import "core:math"
import "core:math/linalg"

Brush_Mode :: enum i32 { Off, Cut, Keep, Erase }
BRUSH_NAMES := []string{"Off", "Cut", "Keep", "Erase"}

Brush :: struct {
	mode:        Brush_Mode,
	radius:      f32, // area brushes: fraction of the model size
	ready:       bool,
	topo:        Corner_Topo,
	bvh:         Bvh,
	// Vertex adjacency (CSR): neighbour and the corner of the shared edge.
	ptr:         []i32,
	nbr:         []i32,
	corner:      []i32,
	stroking:    bool,
	last_vertex: i32,
	undo:        [dynamic]Seam_Marks,
}

brush_destroy :: proc(b: ^Brush) {
	if b.ready {
		corner_topo_destroy(&b.topo)
		bvh_destroy(&b.bvh)
		delete(b.ptr); delete(b.nbr); delete(b.corner)
	}
	for &u in b.undo do seam_marks_destroy(&u)
	delete(b.undo)
	mode, radius := b.mode, b.radius
	b^ = {}
	b.mode, b.radius = mode, radius
}

// Builds what picking and paths need (once per mesh, on first use).
brush_prepare :: proc(b: ^Brush, m: Mesh) {
	if b.ready do return
	b.topo = corner_topo_build(m)
	b.bvh = bvh_build(m)
	nv := len(m.positions)
	nc := len(m.indices)
	deg := make([]i32, nv + 1)
	defer delete(deg)
	for c in 0 ..< nc {
		o := b.topo.opp[c]
		if o >= 0 && int(o) < c do continue // each edge once
		deg[m.indices[c] + 1] += 1
		deg[m.indices[c - c % 3 + (c + 1) % 3] + 1] += 1
	}
	for i in 0 ..< nv do deg[i + 1] += deg[i]
	b.ptr = make([]i32, nv + 1)
	copy(b.ptr, deg)
	b.nbr = make([]i32, deg[nv])
	b.corner = make([]i32, deg[nv])
	fill := make([]i32, nv)
	defer delete(fill)
	copy(fill, deg[:nv])
	for c in 0 ..< nc {
		o := b.topo.opp[c]
		if o >= 0 && int(o) < c do continue
		a, z := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		b.nbr[fill[a]], b.corner[fill[a]] = i32(z), i32(c)
		fill[a] += 1
		b.nbr[fill[z]], b.corner[fill[z]] = i32(a), i32(c)
		fill[z] += 1
	}
	b.ready = true
}

// The model point under a ray (model space): triangle, point, nearest vertex.
brush_pick :: proc(b: ^Brush, m: Mesh, origin, dir: [3]f32) -> (face: int, point: [3]f32, vertex: i32, ok: bool) {
	t, f, hit := bvh_raycast(&b.bvh, origin, dir)
	if !hit do return
	point = origin + dir * t
	best := max(f32)
	for k in 0 ..< 3 {
		v := m.indices[3 * f + k]
		if d := linalg.length(m.positions[v] - point); d < best { best, vertex = d, i32(v) }
	}
	return f, point, vertex, true
}

// Cheapest edge path between two vertices (A*: edge length x (0.05 + seam
// cost), straight-line distance as the estimate). Returns the edges' corners.
brush_path :: proc(b: ^Brush, m: Mesh, from, to: i32) -> []i32 {
	if from == to do return nil
	Item :: struct { f: f64, v: i32 }
	pq: priority_queue.Priority_Queue(Item)
	priority_queue.init(&pq, proc(x, y: Item) -> bool { return x.f < y.f }, priority_queue.default_swap_proc(Item), allocator = context.temp_allocator)
	dist := make(map[i32]f64, 256, context.temp_allocator)
	via := make(map[i32]i32, 256, context.temp_allocator) // vertex -> index into nbr of the edge used
	goal := m.positions[to]
	h :: proc(m: Mesh, v: i32, goal: [3]f32) -> f64 { return 0.05 * f64(linalg.length(m.positions[v] - goal)) }
	dist[from] = 0
	priority_queue.push(&pq, Item{h(m, from, goal), from})
	for steps := 0; priority_queue.len(pq) > 0 && steps < 200_000; steps += 1 {
		it := priority_queue.pop(&pq)
		d := dist[it.v]
		if it.v == to do break
		if it.f > d + h(m, it.v, goal) + 1e-12 do continue
		for q in b.ptr[it.v] ..< b.ptr[it.v + 1] {
			u := b.nbr[q]
			c := b.corner[q]
			nd := d + f64(b.topo.length[c]) * (0.05 + f64(b.topo.cost[c]))
			if old, seen := dist[u]; seen && old <= nd do continue
			dist[u] = nd
			via[u] = q
			priority_queue.push(&pq, Item{nd + h(m, u, goal), u})
		}
	}
	if !(to in via) do return nil
	path := make([dynamic]i32, context.temp_allocator)
	v := to
	for v != from {
		q := via[v]
		append(&path, b.corner[q])
		// Step back to the other end of that edge.
		c := int(b.corner[q])
		a, z := i32(m.indices[c]), i32(m.indices[c - c % 3 + (c + 1) % 3])
		v = a == v ? z : a
		if len(path) > 100_000 do break
	}
	return path[:]
}

// Marks (or clears) an edge as a painted seam, on both of its half-edges.
brush_set_cut :: proc(b: ^Brush, marks: ^Seam_Marks, c: i32, on: bool) {
	marks.cut[c] = on
	if o := b.topo.opp[c]; o >= 0 do marks.cut[o] = on
}

// Faces within `radius` of `point`, grown from `face` across edges.
brush_area :: proc(b: ^Brush, m: Mesh, face: int, point: [3]f32, radius: f32) -> []i32 {
	out := make([dynamic]i32, context.temp_allocator)
	seen := make(map[i32]bool, 64, context.temp_allocator)
	append(&out, i32(face))
	seen[i32(face)] = true
	for h := 0; h < len(out); h += 1 {
		f := int(out[h])
		for k in 0 ..< 3 {
			o := b.topo.opp[3 * f + k]
			if o < 0 do continue
			g := i32(int(o) / 3)
			if g in seen do continue
			seen[g] = true
			cg := (m.positions[m.indices[3 * int(g)]] + m.positions[m.indices[3 * int(g) + 1]] + m.positions[m.indices[3 * int(g) + 2]]) / 3
			if linalg.length(cg - point) <= radius do append(&out, g)
		}
	}
	return out[:]
}

// Applies Keep (keep = true) or Erase to an area.
brush_paint_area :: proc(b: ^Brush, marks: ^Seam_Marks, faces: []i32, keep: bool) {
	for f in faces {
		marks.keep[f] = keep
		// Kept or erased areas carry no painted seams.
		for k in 0 ..< 3 do if marks.cut[3 * int(f) + k] do brush_set_cut(b, marks, 3 * f + i32(k), false)
	}
}

brush_push_undo :: proc(b: ^Brush, marks: Seam_Marks) {
	append(&b.undo, seam_marks_clone(marks))
	if len(b.undo) > 40 {
		seam_marks_destroy(&b.undo[0])
		ordered_remove(&b.undo, 0)
	}
}

brush_undo :: proc(b: ^Brush, marks: ^Seam_Marks) -> bool {
	if len(b.undo) == 0 do return false
	prev := pop(&b.undo)
	version := marks.version
	seam_marks_destroy(marks)
	marks^ = prev
	marks.version = version + 1
	return true
}

// Model-space ray through a point of the 3D view (inverse of the view set
// up in draw_view_3d and display_pos).
view_ray :: proc(app: ^App, area: [4]f32, mouse: [2]f32) -> (origin, dir: [3]f32) {
	eye := eye_position(app)
	fwd := linalg.normalize(app.target - eye)
	right := linalg.normalize(linalg.cross(fwd, [3]f32{0, 1, 0}))
	up := linalg.cross(right, fwd)
	th := math.tan(math.to_radians(f32(40)) / 2)
	x := (mouse.x - area[0]) / area[2] * 2 - 1
	y := 1 - (mouse.y - area[1]) / area[3] * 2
	d := linalg.normalize(fwd + right * (x * th * area[2] / area[3]) + up * (y * th))
	// Display space -> model space.
	undo_dir :: proc(app: ^App, v: [3]f32) -> [3]f32 { return app.params.up == .Z ? [3]f32{v.x, -v.z, v.y} : v }
	return app.center + undo_dir(app, eye) * app.radius, undo_dir(app, d)
}
