package ozone

// Thin plates: a can's pull tab, a card, a blade, a coin, a letter. An
// artist gives such a piece three charts: its front, its back, and the strip
// around its edge. The front and back then have the same outline, so they
// can be painted alike or stacked. The cutter alone treats front and back
// differently when only one of them meets the edge at a sharp corner (a
// bevelled top flattens together with the walls into a wavy chart, while a
// sharp-edged bottom is cut off cleanly).
//
// A shell (connected part of the mesh) is a plate when it is thin along one
// principal axis (at most PLATE_RATIO of its middle extent) and has large
// areas facing both ways along that axis (a front and a back); or, thinner
// still (PLATE_THIN), one large face and walls around it, as when a plate's
// bottom is modelled as a separate sheet. Faces are
// grouped by the way they face, as in normal-based segmentation of
// hard-surface models (D. Cohen-Steiner, P. Alliez, M. Desbrun, "Variational
// Shape Approximation", SIGGRAPH 2004): front (normal within 45° of the
// axis), back (within 45° of its opposite) and edge (the rest). The borders
// between the groups become seams from the start.

import "core:fmt"
import "core:math/linalg"
import "core:os"

PLATE_RATIO :: 0.25 // thickness / middle extent
PLATE_SIDE :: 0.2   // front and back (or the walls): each at least this share of the area
PLATE_THIN :: 0.1   // one face and its walls: thickness / middle extent
PLATE_COS :: 0.7071 // cos 45°
PLATE_ISLAND :: 0.02 // smaller regions of one group join their surroundings (share of the shell)

// Per corner: the seams between front, back and edge of every thin plate.
plate_borders :: proc(m: Mesh) -> (cut: []bool, plates: int) {
	nf := triangle_count(m)
	nc := len(m.indices)
	if nf == 0 do return
	unit, count := find_units(m, nil)
	normal := make([][3]f64, nf, context.temp_allocator)
	area := make([]f64, nf, context.temp_allocator)
	centre := make([][3]f64, nf, context.temp_allocator)
	for f in 0 ..< nf {
		p0 := linalg.array_cast(m.positions[m.indices[3 * f]], f64)
		p1 := linalg.array_cast(m.positions[m.indices[3 * f + 1]], f64)
		p2 := linalg.array_cast(m.positions[m.indices[3 * f + 2]], f64)
		cr := linalg.cross(p1 - p0, p2 - p0)
		area[f] = linalg.length(cr) / 2
		normal[f] = linalg.normalize0(cr)
		centre[f] = (p0 + p1 + p2) / 3
	}
	// Per shell: area-weighted centre and covariance of the face centres.
	sum_a := make([]f64, count, context.temp_allocator)
	mean := make([][3]f64, count, context.temp_allocator)
	for f in 0 ..< nf { sum_a[unit[f]] += area[f]; mean[unit[f]] += centre[f] * area[f] }
	for u in 0 ..< count do if sum_a[u] > 0 do mean[u] /= sum_a[u]
	cov := make([]matrix[3, 3]f64, count, context.temp_allocator)
	for f in 0 ..< nf {
		d := centre[f] - mean[unit[f]]
		for i in 0 ..< 3 do for j in 0 ..< 3 do cov[unit[f]][i, j] += area[f] * d[i] * d[j]
	}
	// The thin axis, and the extents along the axes (from the vertices).
	axis := make([][3]f64, count, context.temp_allocator)
	lo := make([][3]f64, count, context.temp_allocator)
	hi := make([][3]f64, count, context.temp_allocator)
	axes := make([]matrix[3, 3]f64, count, context.temp_allocator)
	for u in 0 ..< count {
		V, _ := jacobi3(cov[u])
		axes[u] = V
		axis[u] = {V[0, 2], V[1, 2], V[2, 2]} // smallest eigenvalue last
		lo[u] = {1e300, 1e300, 1e300}
		hi[u] = {-1e300, -1e300, -1e300}
	}
	for f in 0 ..< nf {
		u := unit[f]
		for k in 0 ..< 3 {
			p := linalg.array_cast(m.positions[m.indices[3 * f + k]], f64) - mean[u]
			for a in 0 ..< 3 {
				x := axes[u][0, a] * p.x + axes[u][1, a] * p.y + axes[u][2, a] * p.z
				lo[u][a] = min(lo[u][a], x)
				hi[u][a] = max(hi[u][a], x)
			}
		}
	}
	// Which shells are plates: thin, with a front and a back.
	side := make([]i8, nf, context.temp_allocator) // +1 front, -1 back, 0 edge
	front := make([]f64, count, context.temp_allocator)
	back := make([]f64, count, context.temp_allocator)
	for f in 0 ..< nf {
		d := linalg.dot(normal[f], axis[unit[f]])
		if d >= PLATE_COS { side[f] = 1; front[unit[f]] += area[f] }
		else if d <= -PLATE_COS { side[f] = -1; back[unit[f]] += area[f] }
	}
	is_plate := make([]bool, count, context.temp_allocator)
	for u in 0 ..< count {
		thick := hi[u][2] - lo[u][2]
		middle := hi[u][1] - lo[u][1]
		if middle <= 0 do continue
		// Both faces in one shell; or one face and its walls, in a shell that is
		// thinner still (a pull tab's top, modelled apart from its flat bottom).
		two_sided := thick <= PLATE_RATIO * middle && front[u] >= PLATE_SIDE * sum_a[u] && back[u] >= PLATE_SIDE * sum_a[u]
		walls := sum_a[u] - front[u] - back[u]
		one_sided := thick <= PLATE_THIN * middle && max(front[u], back[u]) >= 0.5 * sum_a[u] && walls >= PLATE_SIDE * sum_a[u]
		if !two_sided && !one_sided do continue
		is_plate[u] = true
		plates += 1
		// One-sided: the few faces turned the other way (a lip curling under)
		// belong to the walls, so the wall stays one strip.
		if !two_sided {
			keep: i8 = front[u] >= back[u] ? 1 : -1
			for f in 0 ..< nf do if unit[f] == i32(u) && side[f] == -keep do side[f] = 0
		}
	}
	if os.get_env("OZONE_PLATEDEBUG", context.temp_allocator) != "" {
		for u in 0 ..< count {
			thick, middle := hi[u][2] - lo[u][2], hi[u][1] - lo[u][1]
			fmt.printfln("shell %d: area %.4g, thickness / middle %.3f, front %.0f%%, back %.0f%% -> %s", u, sum_a[u], thick / max(middle, 1e-30), 100 * front[u] / max(sum_a[u], 1e-30), 100 * back[u] / max(sum_a[u], 1e-30), is_plate[u] ? "plate" : "-")
		}
	}
	if plates == 0 do return

	// Face neighbours (across shared edges).
	nb := make([][3]i32, nf, context.temp_allocator)
	for &x in nb do x = {-1, -1, -1}
	{
		first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
		for c in 0 ..< nc {
			va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
			key := [2]u32{min(va, vb), max(va, vb)}
			o, found := first[key]
			if !found { first[key] = c; continue }
			nb[c / 3][c % 3] = i32(o / 3)
			nb[o / 3][o % 3] = i32(c / 3)
		}
	}
	// Small islands of one group (a bevel triangle just past 45°) join the
	// group around them: the one they share the longest border with.
	for _ in 0 ..< 4 {
		region := make([]i32, nf, context.temp_allocator)
		for &r in region do r = -1
		changed := 0
		for f0 in 0 ..< nf {
			if region[f0] >= 0 || !is_plate[unit[f0]] do continue
			// Flood the region of f0's group.
			members := make([dynamic]i32, context.temp_allocator)
			append(&members, i32(f0))
			region[f0] = i32(f0)
			reg_area: f64
			border: [3]f64 // by neighbouring group: -1, 0, +1
			for h := 0; h < len(members); h += 1 {
				f := members[h]
				reg_area += area[f]
				for k in 0 ..< 3 {
					g := nb[f][k]
					if g < 0 || unit[g] != unit[f] do continue
					if side[g] != side[f] {
						a, b := m.positions[m.indices[3 * int(f) + k]], m.positions[m.indices[3 * int(f) + (k + 1) % 3]]
						border[side[g] + 1] += f64(linalg.length(b - a))
					} else if region[g] < 0 {
						region[g] = i32(f0)
						append(&members, g)
					}
				}
			}
			if reg_area >= PLATE_ISLAND * sum_a[unit[f0]] do continue
			best, best_len := side[f0], 0.0
			for s in 0 ..< 3 do if border[s] > best_len { best, best_len = i8(s - 1), border[s] }
			if best == side[f0] do continue
			for f in members do side[f] = best
			changed += 1
		}
		if changed == 0 do break
	}

	// Seams between the groups, inside plates.
	cut = make([]bool, nc)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		f, g := c / 3, o / 3
		if unit[f] != unit[g] || !is_plate[unit[f]] do continue
		if side[f] != side[g] { cut[c] = true; cut[o] = true }
	}
	return
}
