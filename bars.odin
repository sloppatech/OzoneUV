package ozone

// Frames made of bars: each bar its own chart.
//
// A picture frame, a window frame or a lantern's sides are flat rings of
// bars meeting at mitred corners (45° joints). The ring lies in one plane, so
// it flattens without stretch and the cutter keeps it whole: a rectangle
// with a hole and one slit. Artists cut a frame at its joints, so each bar is
// a strip of its own (straight, easy to pack, and the wood grain runs along
// it).
//
// A joint is an edge between two elongated polygons (long side at least
// BAR_ASPECT times the short side) that lie almost in one plane (under
// BAR_FOLD) and whose long directions turn by more than BAR_TURN, with the
// edge short against both (the bars' ends, not their long sides). A bent tube
// made of many segments (a ring handle) turns by less per joint, or folds
// across it, so it stays whole.
//
// Polygons are the file's (quads.odin); a mesh of triangles pairs each
// triangle with the coplanar neighbour across its longest shared edge (the
// diagonal of a quad).
//
// The bar's own long sides (where its faces meet at a hard 90° edge) are
// `join` edges: not sharp, so the merge pass may join a bar's faces into one
// strip-like chart. Only bars that end in a joint get them.

import "core:fmt"
import "core:math"
import "core:os"
import "core:math/linalg"

BAR_ASPECT :: 4.0   // long / short side of a bar's face
BAR_FOLD :: 10.0    // degrees: faces of one frame lie (nearly) in one plane across a joint
BAR_TURN :: 70.0    // degrees: the bars' directions turn by more than this at a joint
BAR_MIN_LENGTH :: 0.02 // a bar is at least this share of the model's size long
BAR_MITRE_COS :: [2]f64{0.42, 0.91} // a mitre: the joint runs at 25-65° to both bars
BAR_SIDE_COS :: 0.95 // a bar's long sides: parallel to both faces' long direction

Bar_Element :: struct {
	normal: [3]f64,
	axis:   [3]f64, // long direction in the plane
	aspect: f64,
	long:   f64, // extent along the axis
	short:  f64, // extent across it
}

// Per corner: `cut` marks the joints of frames (both half-edges), `join` the
// long edges of bars that end in a joint (never sharp). count: joint edges.
bar_joints :: proc(m: Mesh) -> (cut: []bool, join: []bool, count: int) {
	nf := triangle_count(m)
	nc := len(m.indices)
	if nf == 0 do return
	// Opposite corners.
	opp := make([]i32, nc, context.temp_allocator)
	{
		first := make(map[[2]u32]i32, nc / 2, context.temp_allocator)
		seen := make(map[[2]u32]int, nc / 2, context.temp_allocator)
		for c in 0 ..< nc {
			opp[c] = -1
			va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
			key := [2]u32{min(va, vb), max(va, vb)}
			seen[key] += 1
		}
		for c in 0 ..< nc {
			va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
			key := [2]u32{min(va, vb), max(va, vb)}
			if seen[key] != 2 do continue
			o, found := first[key]
			if !found { first[key] = i32(c); continue }
			opp[c] = o
			opp[o] = i32(c)
		}
	}
	pos :: #force_inline proc(m: Mesh, c: int) -> [3]f64 { return linalg.array_cast(m.positions[m.indices[c]], f64) }
	tri_normal := make([][3]f64, nf, context.temp_allocator)
	for f in 0 ..< nf do tri_normal[f] = linalg.normalize0(linalg.cross(pos(m, 3 * f + 1) - pos(m, 3 * f), pos(m, 3 * f + 2) - pos(m, 3 * f)))

	// Elements: the file's polygons, or triangles paired across their longest
	// edge shared with a coplanar neighbour (when both agree on it).
	elem := make([]i32, nf, context.temp_allocator)
	if first := polygon_first_face(m, context.temp_allocator); first != nil {
		copy(elem, first)
	} else {
		longest :: proc(m: Mesh, f: int, opp: []i32, tri_normal: [][3]f64) -> int {
			best, bl := -1, -1.0
			for k in 0 ..< 3 {
				o := opp[3 * f + k]
				if o < 0 || linalg.dot(tri_normal[f], tri_normal[int(o) / 3]) < 0.999 do continue
				l := linalg.length(pos(m, 3 * f + (k + 1) % 3) - pos(m, 3 * f + k))
				if l > bl { best, bl = 3 * f + k, l }
			}
			return best
		}
		for f in 0 ..< nf do elem[f] = i32(f)
		for f in 0 ..< nf {
			c := longest(m, f, opp, tri_normal)
			if c < 0 do continue
			g := int(opp[c]) / 3
			if g < f || longest(m, g, opp, tri_normal) != int(opp[c]) do continue
			elem[g] = i32(f)
		}
	}
	inner := make([]bool, nc, context.temp_allocator)
	for c in 0 ..< nc do if o := opp[c]; o >= 0 && elem[c / 3] == elem[int(o) / 3] do inner[c] = true

	// Shape of every element: plane, long direction, extents.
	// (Indexed by the element's first face; aspect 0: no element there.)
	els := make([]Bar_Element, nf, context.temp_allocator)
	{
		// Faces grouped by element (counting sort).
		start := make([]i32, nf + 1, context.temp_allocator)
		for f in 0 ..< nf do start[elem[f] + 1] += 1
		for i in 0 ..< nf do start[i + 1] += start[i]
		order := make([]i32, nf, context.temp_allocator)
		fill := make([]i32, nf, context.temp_allocator)
		copy(fill, start[:nf])
		for f in 0 ..< nf { order[fill[elem[f]]] = i32(f); fill[elem[f]] += 1 }
		vs := make([dynamic][3]f64, context.temp_allocator)
		for e in 0 ..< nf {
			if start[e] == start[e + 1] do continue
			clear(&vs)
			nsum: [3]f64
			for i in start[e] ..< start[e + 1] {
				f := int(order[i])
				for k in 0 ..< 3 {
					p := pos(m, 3 * f + k)
					dup := false
					for q in vs do if q == p { dup = true; break }
					if !dup do append(&vs, p)
				}
				nsum += linalg.cross(pos(m, 3 * f + 1) - pos(m, 3 * f), pos(m, 3 * f + 2) - pos(m, 3 * f))
			}
			n := linalg.normalize0(nsum)
			if n == {} || len(vs) < 3 do continue
			// Two directions in the plane; 2D covariance of the corners.
			u := linalg.normalize0(linalg.cross(n, abs(n.x) < 0.9 ? [3]f64{1, 0, 0} : [3]f64{0, 1, 0}))
			v := linalg.cross(n, u)
			mean: [2]f64
			for p in vs do mean += {linalg.dot(p, u), linalg.dot(p, v)}
			mean /= f64(len(vs))
			sxx, sxy, syy: f64
			for p in vs {
				d := [2]f64{linalg.dot(p, u), linalg.dot(p, v)} - mean
				sxx += d.x * d.x; sxy += d.x * d.y; syy += d.y * d.y
			}
			ang := 0.5 * math.atan2(2 * sxy, sxx - syy)
			a2 := [2]f64{math.cos(ang), math.sin(ang)}
			axis := linalg.normalize0(a2.x * u + a2.y * v)
			across := linalg.cross(n, axis)
			lo, hi := [2]f64{1e300, 1e300}, [2]f64{-1e300, -1e300}
			for p in vs {
				x := [2]f64{linalg.dot(p, axis), linalg.dot(p, across)}
				lo = {min(lo.x, x.x), min(lo.y, x.y)}
				hi = {max(hi.x, x.x), max(hi.y, x.y)}
			}
			long, short := hi.x - lo.x, hi.y - lo.y
			if short > long { long, short = short, long; axis = across }
			els[e] = Bar_Element{normal = n, axis = axis, aspect = long / max(short, 1e-30), long = long, short = short}
		}
	}
	bar :: proc(els: []Bar_Element, e: i32) -> (Bar_Element, bool) {
		b := els[e]
		return b, b.aspect >= BAR_ASPECT
	}

	bars_debug := os.get_env("OZONE_BARS", context.temp_allocator) != ""
	cut = make([]bool, nc)
	join = make([]bool, nc)
	jointed := make([]bool, nf, context.temp_allocator) // elements that end in a joint
	min_long := BAR_MIN_LENGTH * mesh_size(m)
	cos_fold := math.cos(f64(BAR_FOLD) * math.PI / 180)
	cos_turn := math.cos(f64(BAR_TURN) * math.PI / 180)
	for c in 0 ..< nc {
		o := opp[c]
		if o < 0 || int(o) < c || inner[c] do continue
		ea, eb := elem[c / 3], elem[int(o) / 3]
		a, oka := bar(els, ea)
		b, okb := bar(els, eb)
		if !oka || !okb do continue
		if linalg.dot(a.normal, b.normal) < cos_fold do continue
		if abs(linalg.dot(a.axis, b.axis)) > cos_turn do continue
		l := linalg.length(pos(m, int(o)) - pos(m, c))
		if l > 0.5 * min(a.long, b.long) || min(a.long, b.long) < min_long do continue
		dir := (pos(m, int(o)) - pos(m, c)) / max(l, 1e-30)
		da, db := abs(linalg.dot(dir, a.axis)), abs(linalg.dot(dir, b.axis))
		if da < BAR_MITRE_COS[0] || da > BAR_MITRE_COS[1] || db < BAR_MITRE_COS[0] || db > BAR_MITRE_COS[1] do continue
		cut[c] = true; cut[o] = true
		count += 1
		if bars_debug do fmt.eprintfln("joint: edge %v-%v  length %.4f  faces %d / %d  aspect %.1f / %.1f  turn %.0f°  fold %.0f°", pos(m, c), pos(m, int(o)), l, c / 3, int(o) / 3, a.aspect, b.aspect, math.acos(abs(linalg.dot(a.axis, b.axis))) * 180 / math.PI, math.acos(clamp(linalg.dot(a.normal, b.normal), -1, 1)) * 180 / math.PI)
		jointed[ea] = true; jointed[eb] = true
	}
	if count == 0 do return
	// Faces walled in on every side (a border, a joint or a hard edge over
	// SHARP_ANGLE): a strip that would be a chart of its own, such as the inner
	// face of a corner post. Faces that run on into smooth surface (a roof
	// meeting the frame's top) are not part of a bar.
	walled := make([]bool, nf, context.temp_allocator)
	for f in 0 ..< nf do walled[elem[f]] = true
	cos_sharp := math.cos(f64(SHARP_ANGLE))
	for c in 0 ..< nc {
		if inner[c] || cut[c] do continue
		o := opp[c]
		if o < 0 do continue
		if linalg.dot(els[elem[c / 3]].normal, els[elem[int(o) / 3]].normal) > cos_sharp do walled[elem[c / 3]] = false
	}
	// Long sides of jointed bars: the edge runs along both faces' long
	// direction and covers most of their length; both faces end in a joint,
	// or one does and the other is walled in.
	for c in 0 ..< nc {
		o := opp[c]
		if o < 0 || int(o) < c || inner[c] || cut[c] do continue
		ea, eb := elem[c / 3], elem[int(o) / 3]
		if !jointed[ea] && !jointed[eb] do continue
		if !(jointed[ea] || walled[ea]) || !(jointed[eb] || walled[eb]) do continue
		a, oka := bar(els, ea)
		b, okb := bar(els, eb)
		if !oka || !okb do continue
		d := pos(m, int(o)) - pos(m, c)
		l := linalg.length(d)
		if l <= 0 do continue
		d /= l
		if abs(linalg.dot(d, a.axis)) < BAR_SIDE_COS || abs(linalg.dot(d, b.axis)) < BAR_SIDE_COS do continue
		if l < 0.6 * min(a.long, b.long) do continue
		join[c] = true; join[o] = true
		if bars_debug do fmt.eprintfln("join: faces %d / %d  length %.3f  mid %v", c / 3, int(o) / 3, l, (pos(m, c) + pos(m, int(o))) / 2)
	}
	return
}
