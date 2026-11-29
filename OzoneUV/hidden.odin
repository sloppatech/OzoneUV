package ozone

// Hidden faces: faces that lie against another surface and can never be
// seen, such as the bottom of a letter sitting on a dial, or the underside
// of a part glued onto a body. Found by short-range occlusion: from just
// above the face, rays in a fixed set of directions over its hemisphere
// (cosine-weighted, as for ambient occlusion in ao.odin) hit something
// within 1% of the model's size. A face counts as hidden if 90% of them do.
// That is contact, not merely facing down: the underside of a model is
// still visible from below.
//
// Their borders with visible faces become seams, so hidden areas get charts
// of their own, which are then
//   - Shrink: packed at a tenth of the size in each direction (1% of the
//     texture space), or
//   - Stack: stacked onto a visible chart of the same outline (mirrored or
//     not, stack.odin), and shrunk if there is none.

import "core:fmt"
import "core:math"
import "core:os"
import "core:math/linalg"

Hidden_Mode :: enum i32 { Normal, Shrink, Stack }
HIDDEN_NAMES := []string{"Normal", "Shrink", "Stack"}

HIDDEN_SHRINK :: 0.1 // hidden charts: their size in each direction

// Per triangle: hidden (in contact with another surface).
hidden_faces :: proc(m: Mesh) -> []bool {
	nf := triangle_count(m)
	if nf == 0 do return nil
	lo, hi := mesh_bounds(m)
	size := linalg.length(hi - lo)
	reach := 0.01 * size
	gap := 0.002 * size // a face this close to a surface facing it (in contact) is covered
	lift := 1e-4 * size
	b := bvh_build(m)
	defer bvh_destroy(&b)
	// Fixed directions in the hemisphere around +z (Hammersley, cosine-weighted).
	RAYS :: 16
	dirs: [RAYS][3]f32
	for i in 0 ..< RAYS {
		u := (f32(i) + 0.5) / RAYS
		v: f32
		bits := u32(i)
		bits = (bits << 16) | (bits >> 16)
		bits = ((bits & 0x55555555) << 1) | ((bits & 0xAAAAAAAA) >> 1)
		bits = ((bits & 0x33333333) << 2) | ((bits & 0xCCCCCCCC) >> 2)
		bits = ((bits & 0x0F0F0F0F) << 4) | ((bits & 0xF0F0F0F0) >> 4)
		bits = ((bits & 0x00FF00FF) << 8) | ((bits & 0xFF00FF00) >> 8)
		v = f32(bits) * 2.3283064365386963e-10
		r := math.sqrt(u)
		phi := 2 * math.PI * v
		dirs[i] = {r * math.cos(phi), r * math.sin(phi), math.sqrt(max(1 - u, 0))}
	}
	hidden := make([]bool, nf)
	for t in 0 ..< nf {
		p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		n := linalg.normalize0(linalg.cross(p1 - p0, p2 - p0))
		if n == {} do continue
		// Covered: from the centre and from three points near the corners, a ray
		// straight out along the normal hits a surface within the gap that faces
		// back towards it (a letter resting on a dial, a part glued on a body).
		// Or in contact: 90% of the hemisphere rays hit within 1% of the size.
		centre := (p0 + p1 + p2) / 3
		covered := true
		for q in ([4][3]f32{centre, centre + (p0 - centre) * 0.8, centre + (p1 - centre) * 0.8, centre + (p2 - centre) * 0.8}) {
			// From just inside the face, skipping it: a coplanar surface facing back
			// (a letter standing on a floor) is hit at distance ~0.
			dist, face, ok := bvh_raycast(&b, q - n * lift, n, t)
			if !ok || dist > gap + lift { covered = false; break }
			h0, h1, h2 := m.positions[m.indices[3 * face]], m.positions[m.indices[3 * face + 1]], m.positions[m.indices[3 * face + 2]]
			if linalg.dot(linalg.normalize0(linalg.cross(h1 - h0, h2 - h0)), n) > -0.5 { covered = false; break }
		}
		if covered { hidden[t] = true; continue }
		helper := abs(n.x) < 0.9 ? [3]f32{1, 0, 0} : [3]f32{0, 1, 0}
		e1 := linalg.normalize(linalg.cross(n, helper))
		e2 := linalg.cross(n, e1)
		origin := (p0 + p1 + p2) / 3 + n * lift
		hits := 0
		for d in dirs {
			dir := e1 * d.x + e2 * d.y + n * d.z
			dist, face, ok := bvh_raycast(&b, origin, dir)
			if ok && face != t && dist <= reach do hits += 1
		}
		hidden[t] = hits * 10 >= RAYS * 9
	}
	if os.get_env("OZONE_HIDDENDEBUG", context.temp_allocator) != "" {
		c1, c3, c10, nh := 0, 0, 0, 0
		for t in 0 ..< nf {
			if hidden[t] do nh += 1
			p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
			n := linalg.normalize0(linalg.cross(p1 - p0, p2 - p0))
			d, _, ok := bvh_raycast(&b, (p0 + p1 + p2) / 3 + n * lift, n)
			if ok && d <= reach do c1 += 1
			if ok && d <= 3 * reach do c3 += 1
			if ok && d <= 10 * reach do c10 += 1
		}
		fmt.printfln("hidden: %d of %d faces; along the normal a hit within 1x reach: %d, 3x: %d, 10x: %d (reach %.4g)", nh, nf, c1, c3, c10, reach)
	}
	return hidden
}

// Per corner: the border between hidden and visible faces.
hidden_borders :: proc(m: Mesh, hidden: []bool) -> (cut: []bool, any: bool) {
	nc := len(m.indices)
	cut = make([]bool, nc)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		k := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[k]
		if !found { first[k] = c; continue }
		if hidden[c / 3] != hidden[o / 3] { cut[c] = true; cut[o] = true; any = true }
	}
	return
}

// Scales every chart made only of hidden faces (and not a stacked copy)
// down to HIDDEN_SHRINK about its centre. Returns how many.
shrink_hidden_charts :: proc(m: Mesh, c: ^Uv_Charts, hidden: []bool) -> int {
	n := c.chart_count
	all_hidden := make([]bool, n, context.temp_allocator)
	for &x in all_hidden do x = true
	for f in 0 ..< len(c.face_chart) do if ch := c.face_chart[f]; ch >= 0 && !hidden[f] do all_hidden[ch] = false
	if c.stack_of != nil do for s, ch in c.stack_of do if s >= 0 do all_hidden[ch] = false
	centre := make([][2]f64, n, context.temp_allocator)
	count := make([]int, n, context.temp_allocator)
	chart_of_vertex := make([]i32, len(c.uvs), context.temp_allocator)
	for &x in chart_of_vertex do x = -1
	for f in 0 ..< len(c.face_chart) do for k in 0 ..< 3 do chart_of_vertex[c.uv_index[3 * f + k]] = c.face_chart[f]
	for v in 0 ..< len(c.uvs) do if ch := chart_of_vertex[v]; ch >= 0 {
		centre[ch] += {f64(c.uvs[v].x), f64(c.uvs[v].y)}
		count[ch] += 1
	}
	shrunk := 0
	for ch in 0 ..< n do if all_hidden[ch] && count[ch] > 0 do shrunk += 1
	for v in 0 ..< len(c.uvs) do if ch := chart_of_vertex[v]; ch >= 0 && all_hidden[ch] && count[ch] > 0 {
		cen := centre[ch] / f64(count[ch])
		q := [2]f64{f64(c.uvs[v].x), f64(c.uvs[v].y)}
		q = cen + (q - cen) * HIDDEN_SHRINK
		c.uvs[v] = {f32(q.x), f32(q.y)}
	}
	return shrunk
}
