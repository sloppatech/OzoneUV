package ozone

// Where would a seam be seen? Per vertex, a visibility in 0..1:
//   ambient occlusion: the share of the hemisphere above the vertex that is
//     open (rays that leave without hitting the model within a radius), so
//     creases, armpits, the underside of a chin and the gaps between legs
//     are dark; and
//   facing: surfaces turned towards the ground (against the up axis) are
//     seen less in a game than tops and sides.
// The cutter multiplies each edge's seam cost by this (cut.odin), so seams
// settle where they are hard to see.
//
// Rays use a bounding volume hierarchy (median split on the longest axis)
// and run on all cores. Sample directions are fixed (Hammersley points,
// cosine-weighted, turned by a per-vertex angle), so results are the same on
// every run and every thread count.

import "core:math"
import "core:math/linalg"
import "core:os"
import "core:thread"

Bvh_Node :: struct {
	lo, hi: [3]f32,
	first:  i32, // leaf: first triangle (in `order`); inner: left child
	count:  i32, // leaf: triangle count; inner: 0 (right child = left + 1)
}

// Also used for picking (brush.odin).
Bvh :: struct {
	nodes: [dynamic]Bvh_Node,
	order: []i32, // triangles, grouped by leaf
	m:     Mesh,
}

bvh_build :: proc(m: Mesh) -> (b: Bvh) {
	nt := triangle_count(m)
	b.m = m
	b.order = make([]i32, nt)
	centre := make([][3]f32, nt)
	defer delete(centre)
	for t in 0 ..< nt {
		b.order[t] = i32(t)
		centre[t] = (m.positions[m.indices[3 * t]] + m.positions[m.indices[3 * t + 1]] + m.positions[m.indices[3 * t + 2]]) / 3
	}
	Task :: struct { node, first, count: i32 }
	append(&b.nodes, Bvh_Node{})
	stack: [dynamic]Task
	defer delete(stack)
	append(&stack, Task{0, 0, i32(nt)})
	for len(stack) > 0 {
		task := pop(&stack)
		lo := [3]f32{max(f32), max(f32), max(f32)}
		hi := -lo
		clo, chi := lo, hi
		for i in task.first ..< task.first + task.count {
			t := b.order[i]
			for k in 0 ..< 3 {
				p := m.positions[m.indices[3 * int(t) + k]]
				lo = linalg.min(lo, p)
				hi = linalg.max(hi, p)
			}
			clo = linalg.min(clo, centre[t])
			chi = linalg.max(chi, centre[t])
		}
		node := &b.nodes[task.node]
		node.lo, node.hi = lo, hi
		ext := chi - clo
		axis := ext.x > ext.y && ext.x > ext.z ? 0 : ext.y > ext.z ? 1 : 2
		if task.count <= 4 || ext[axis] <= 0 {
			node.first, node.count = task.first, task.count
			continue
		}
		// Partition around the middle of the centroid range.
		mid := (clo[axis] + chi[axis]) / 2
		i, j := task.first, task.first + task.count - 1
		for i <= j {
			if centre[b.order[i]][axis] < mid do i += 1
			else { b.order[i], b.order[j] = b.order[j], b.order[i]; j -= 1 }
		}
		left_count := i - task.first
		if left_count == 0 || left_count == task.count do left_count = task.count / 2
		left := i32(len(b.nodes))
		node.first, node.count = left, 0
		append(&b.nodes, Bvh_Node{}, Bvh_Node{})
		append(&stack, Task{left, task.first, left_count}, Task{left + 1, task.first + left_count, task.count - left_count})
	}
	return
}

bvh_destroy :: proc(b: ^Bvh) {
	delete(b.nodes)
	delete(b.order)
}

// Does the ray hit any triangle before t_max?
@(private = "file")
bvh_occluded :: proc(b: ^Bvh, origin, dir: [3]f32, t_max: f32) -> bool {
	inv := [3]f32{1 / dir.x, 1 / dir.y, 1 / dir.z}
	stack: [64]i32
	sp := 0
	stack[0] = 0
	sp = 1
	for sp > 0 {
		sp -= 1
		node := b.nodes[stack[sp]]
		// Slab test.
		t0 := (node.lo - origin) * inv
		t1 := (node.hi - origin) * inv
		tmin := linalg.max(linalg.min(t0, t1))
		tmax := linalg.min(linalg.max(t0, t1))
		if tmax < max(tmin, 0) || tmin > t_max do continue
		if node.count == 0 {
			if sp + 2 > len(stack) do continue
			stack[sp] = node.first
			stack[sp + 1] = node.first + 1
			sp += 2
			continue
		}
		for i in node.first ..< node.first + node.count {
			t := int(b.order[i])
			p0 := b.m.positions[b.m.indices[3 * t]]
			e1 := b.m.positions[b.m.indices[3 * t + 1]] - p0
			e2 := b.m.positions[b.m.indices[3 * t + 2]] - p0
			// Moller-Trumbore.
			pv := linalg.cross(dir, e2)
			det := linalg.dot(e1, pv)
			if abs(det) < 1e-12 do continue
			id := 1 / det
			tv := origin - p0
			u := linalg.dot(tv, pv) * id
			if u < 0 || u > 1 do continue
			qv := linalg.cross(tv, e1)
			v := linalg.dot(dir, qv) * id
			if v < 0 || u + v > 1 do continue
			hit := linalg.dot(e2, qv) * id
			if hit > 0 && hit < t_max do return true
		}
	}
	return false
}

AO_RAYS :: 48

// Per-vertex visibility in 0..1 (1 = in plain view): ambient occlusion times
// a facing term that makes downward-facing surfaces count as less visible.
seam_visibility :: proc(m: Mesh, up: [3]f32) -> []f32 {
	nv := len(m.positions)
	vis := make([]f32, nv)
	if nv == 0 || triangle_count(m) == 0 do return vis
	// Area-weighted vertex normals.
	normal := make([][3]f32, nv)
	defer delete(normal)
	for t in 0 ..< triangle_count(m) {
		a, b, c := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		n := linalg.cross(b - a, c - a)
		for k in 0 ..< 3 do normal[m.indices[3 * t + k]] += n
	}
	for &n in normal do n = linalg.normalize0(n)
	lo, hi := mesh_bounds(m)
	radius := 0.25 * linalg.length(hi - lo) // local occlusion only
	eps := 1e-4 * linalg.length(hi - lo)

	bvh := bvh_build(m)
	defer bvh_destroy(&bvh)

	// Cosine-weighted Hammersley directions in a local frame (z = normal).
	dirs: [AO_RAYS][3]f32
	for i in 0 ..< AO_RAYS {
		u1 := (f32(i) + 0.5) / AO_RAYS
		bits := u32(i)
		bits = (bits << 16) | (bits >> 16)
		bits = ((bits & 0x55555555) << 1) | ((bits & 0xAAAAAAAA) >> 1)
		bits = ((bits & 0x33333333) << 2) | ((bits & 0xCCCCCCCC) >> 2)
		bits = ((bits & 0x0F0F0F0F) << 4) | ((bits & 0xF0F0F0F0) >> 4)
		bits = ((bits & 0x00FF00FF) << 8) | ((bits & 0xFF00FF00) >> 8)
		u2 := f32(bits) / 4294967296.0
		r := math.sqrt(u1)
		phi := 2 * math.PI * u2
		dirs[i] = {r * math.cos(phi), r * math.sin(phi), math.sqrt(max(0, 1 - u1))}
	}

	Job :: struct {
		bvh:          ^Bvh,
		m:            Mesh,
		normal:       [][3]f32,
		vis:          []f32,
		dirs:         ^[AO_RAYS][3]f32,
		up:           [3]f32,
		radius, eps:  f32,
		begin, end:   int,
	}
	run :: proc(j: ^Job) {
		for v in j.begin ..< j.end {
			n := j.normal[v]
			if n == {} { j.vis[v] = 1; continue }
			// Frame around n, turned by a per-vertex angle (no banding).
			t := linalg.normalize(abs(n.x) < 0.9 ? linalg.cross(n, [3]f32{1, 0, 0}) : linalg.cross(n, [3]f32{0, 1, 0}))
			b := linalg.cross(n, t)
			h := u32(v) * 2654435761
			ang := f32(h >> 8) / f32(1 << 24) * 2 * math.PI
			ca, sa := math.cos(ang), math.sin(ang)
			t, b = t * ca + b * sa, b * ca - t * sa
			origin := j.m.positions[v] + n * j.eps
			open := 0
			for d in j.dirs {
				dir := t * d.x + b * d.y + n * d.z
				if !bvh_occluded(j.bvh, origin, dir, j.radius) do open += 1
			}
			ao := f32(open) / AO_RAYS
			// Facing: 1 for tops and sides, down to 0.55 for faces turned to the ground.
			facing := 0.55 + 0.45 * clamp(linalg.dot(n, j.up) + 1, 0, 1)
			j.vis[v] = ao * facing
		}
	}
	workers := clamp(os.get_processor_core_count(), 1, 32)
	jobs := make([]Job, workers)
	defer delete(jobs)
	threads := make([]^thread.Thread, workers)
	defer delete(threads)
	for i in 0 ..< workers {
		jobs[i] = {&bvh, m, normal, vis, &dirs, up, radius, eps, nv * i / workers, nv * (i + 1) / workers}
	}
	for i in 1 ..< workers do threads[i] = thread.create_and_start_with_poly_data(&jobs[i], run)
	run(&jobs[0])
	for i in 1 ..< workers { thread.join(threads[i]); thread.destroy(threads[i]) }
	return vis
}

// Closest hit along a ray: distance and triangle, ok = false if none.
bvh_raycast :: proc(b: ^Bvh, origin, dir: [3]f32, skip := -1) -> (t: f32, face: int, ok: bool) {
	inv := [3]f32{1 / dir.x, 1 / dir.y, 1 / dir.z}
	best := max(f32)
	face = -1
	stack: [64]i32
	stack[0] = 0
	sp := 1
	for sp > 0 {
		sp -= 1
		node := b.nodes[stack[sp]]
		t0 := (node.lo - origin) * inv
		t1 := (node.hi - origin) * inv
		tmin := linalg.max(linalg.min(t0, t1))
		tmax := linalg.min(linalg.max(t0, t1))
		if tmax < max(tmin, 0) || tmin > best do continue
		if node.count == 0 {
			if sp + 2 > len(stack) do continue
			stack[sp] = node.first
			stack[sp + 1] = node.first + 1
			sp += 2
			continue
		}
		for i in node.first ..< node.first + node.count {
			tri := int(b.order[i])
			if tri == skip do continue // e.g. the face the ray starts on
			p0 := b.m.positions[b.m.indices[3 * tri]]
			e1 := b.m.positions[b.m.indices[3 * tri + 1]] - p0
			e2 := b.m.positions[b.m.indices[3 * tri + 2]] - p0
			pv := linalg.cross(dir, e2)
			det := linalg.dot(e1, pv)
			if abs(det) < 1e-20 do continue
			id := 1 / det
			tv := origin - p0
			u := linalg.dot(tv, pv) * id
			if u < 0 || u > 1 do continue
			qv := linalg.cross(tv, e1)
			v := linalg.dot(dir, qv) * id
			if v < 0 || u + v > 1 do continue
			hit := linalg.dot(e2, qv) * id
			if hit > 0 && hit < best { best = hit; face = tri }
		}
	}
	return best, face, face >= 0
}
