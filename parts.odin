package ozone

// Parts: the pieces an artist textures on their own (a belt, a bra, an arm
// gizmo, boots, buttons). Their borders become seams before the cutter
// starts, so every part gets charts of its own; inside a part the cutter
// works as before (distortion, hidden places, the round-object rule).
//
// Found as regions of the surface with one colour (the model's own texture)
// and bounded by feature lines (valleys, ridges) or material borders:
//
//   - The face adjacency graph (one node per triangle, edges between
//     neighbours), the usual basis of mesh segmentation (A. Shamir, "A
//     Survey on Mesh Segmentation Techniques", Computer Graphics Forum 27(6),
//     2008).
//   - Edge weight: the larger of the colour difference of the two faces
//     (CIELAB ΔE*ab, CIE 1976; face colour = mean texture colour over the
//     face, sampled with the file's UVs) and the feature-line strength of
//     their edge (featurelines.odin), scaled to the same range. Material
//     borders always separate.
//   - Segmentation: P. Felzenszwalb, D. Huttenlocher, "Efficient Graph-Based
//     Image Segmentation", IJCV 59(2), 2004: edges in increasing weight;
//     two regions merge if the edge is no stronger than the internal
//     variation of both plus k / size. Size is the share of the surface, so
//     the result doesn't depend on how dense the mesh is. Regions under a
//     minimum size are then merged across their weakest border, as in the
//     paper.
//   - Which regions are parts: size relative to the whole and the strength
//     of the boundary are two of the factors of part salience (D. Hoffman,
//     M. Singh, "Salience of Visual Parts", Cognition 63, 1997). The setting
//     chooses the minimum size: main parts, or every accessory down to
//     buttons and belt loops (small repeated pieces then stack).

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strconv"

Parts_Mode :: enum i32 { Off, Main, All }
PARTS_NAMES := []string{"Off", "Main", "All"} // All: every accessory, down to buttons

// Per triangle: its part (0..count-1). nil if parts can't be found (no
// texture, no lines, no materials) or the mode is Off.
// `lines`: feature-line strength per corner; `tex_edges`: colour-edge
// strength of the texture per corner (texedges.odin), used to lay borders
// exactly on the colour edge. Either may be nil.
find_parts :: proc(m: Mesh, mode: Parts_Mode, lines: []f32, tex_edges: []f32 = nil) -> (part: []i32, count: int) {
	if mode == .Off do return
	nf := triangle_count(m)
	nc := len(m.indices)
	if nf == 0 do return

	// Face colours (CIELAB), where the face has a texture.
	lab := make([][3]f32, nf, context.temp_allocator)
	has_col := make([]bool, nf, context.temp_allocator)
	textured := len(m.uvs) == nc && len(m.face_material) == nf
	if textured {
		for f in 0 ..< nf {
			mat := m.face_material[f]
			if mat < 0 || int(mat) >= len(m.images) || m.images[mat].w == 0 do continue
			img := m.images[mat]
			q0, q1, q2 := m.uvs[3 * f], m.uvs[3 * f + 1], m.uvs[3 * f + 2]
			// Seven samples: the centre, and halfway to each corner and edge middle.
			W :: [7][3]f32{{1.0 / 3, 1.0 / 3, 1.0 / 3}, {2.0 / 3, 1.0 / 6, 1.0 / 6}, {1.0 / 6, 2.0 / 3, 1.0 / 6}, {1.0 / 6, 1.0 / 6, 2.0 / 3}, {0.5, 0.25, 0.25}, {0.25, 0.5, 0.25}, {0.25, 0.25, 0.5}}
			lin: [3]f32
			for w in W {
				uv := q0 * w[0] + q1 * w[1] + q2 * w[2]
				x := ((int(math.floor(uv.x * f32(img.w))) % img.w) + img.w) % img.w
				y := ((int(math.floor((1 - uv.y) * f32(img.h))) % img.h) + img.h) % img.h
				for k in 0 ..< 3 do lin[k] += srgb_to_linear(f32(img.rgba[(y * img.w + x) * 4 + k]) / 255)
			}
			lab[f] = linear_to_lab(lin / 7)
			has_col[f] = true
		}
	}

	// Graph edges: neighbouring faces and their weight.
	Edge :: Part_Edge
	edges := make([dynamic]Edge, 0, nc / 2, context.temp_allocator)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	LINE_SCALE :: 40 // a full-strength feature line weighs like a ΔE of 40 (a clear colour change)
	any_signal := false
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		f, g := c / 3, o / 3
		w: f32
		if has_col[f] && has_col[g] do w = linalg.length(lab[f] - lab[g])
		if lines != nil do w = max(w, LINE_SCALE * max(lines[c], lines[o]))
		if textured && m.face_material[f] != m.face_material[g] do w = max(f32)
		if w > 0 do any_signal = true
		t: f32
		if len(tex_edges) == nc do t = max(tex_edges[c], tex_edges[o])
		append(&edges, Edge{i32(f), i32(g), w, linalg.length(m.positions[vb] - m.positions[va]), t})
	}
	if !any_signal do return

	// Face areas as shares of the surface (in 1/10000).
	area := make([]f64, nf, context.temp_allocator)
	total: f64
	for f in 0 ..< nf {
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		area[f] = f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
		total += area[f]
	}
	if total <= 0 do return
	for &a in area do a = a / total * 10000

	// Felzenszwalb-Huttenlocher.
	slice.stable_sort_by(edges[:], proc(a, b: Edge) -> bool { return a.w < b.w })
	parent := make([]i32, nf, context.temp_allocator)
	size := make([]f64, nf, context.temp_allocator)
	internal := make([]f32, nf, context.temp_allocator)
	for f in 0 ..< nf { parent[f] = i32(f); size[f] = area[f] }
	find :: proc(parent: []i32, x: i32) -> i32 {
		x := x
		for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
		return x
	}
	// k: how much more a border must stand out than the regions' own
	// variation; per mode (sizes in 1/10000 of the surface).
	k: f64 = mode == .Main ? 100 : 30
	min_size: f64 = mode == .Main ? 100 : 3 // 1% of the surface, or 0.03% (a button)
	if s := os.get_env("OZONE_PARTS_K", context.temp_allocator); s != "" { v, _ := strconv.parse_f64(s); k = v }
	for e in edges {
		if e.w == max(f32) do continue // material borders never merge
		a, b := find(parent, e.a), find(parent, e.b)
		if a == b do continue
		ta := f64(internal[a]) + k / size[a]
		tb := f64(internal[b]) + k / size[b]
		if f64(e.w) <= min(ta, tb) {
			parent[b] = a
			size[a] += size[b]
			internal[a] = max(internal[a], internal[b], e.w)
		}
	}
	// Regions under the minimum size join a neighbour across their weakest
	// border (edges are still sorted). Material borders stay.
	for e in edges {
		if e.w == max(f32) do continue
		a, b := find(parent, e.a), find(parent, e.b)
		if a == b do continue
		if size[a] < min_size || size[b] < min_size {
			parent[b] = a
			size[a] += size[b]
			internal[a] = max(internal[a], internal[b], e.w)
		}
	}

	// Salience (Hoffman & Singh: a part has a body): a region thinner than a
	// minimum mean width, 2 x area / border length (exact for strips), is a
	// stroke or a line in the texture, not a part, and joins the neighbour it
	// shares the longest border with. Main parts: 1% of the model size; every
	// accessory: 0.3% (a button is still a part, a hair stroke is not).
	{
		blo, bhi := mesh_bounds(m)
		min_width := (mode == .Main ? 0.01 : 0.003) * f64(linalg.length(bhi - blo))
		area_abs := make([]f64, nf, context.temp_allocator)
		for f in 0 ..< nf do area_abs[f] = area[f] * total / 10000
		for _ in 0 ..< 8 {
			reg_area := make(map[i32]f64, 256, context.temp_allocator)
			reg_border := make(map[i32]f64, 256, context.temp_allocator)
			shared := make(map[[2]i32]f64, 256, context.temp_allocator)
			for f in 0 ..< nf do reg_area[find(parent, i32(f))] += area_abs[f]
			for e in edges {
				a, b := find(parent, e.a), find(parent, e.b)
				if a == b do continue
				l := f64(face_edge_length(m, e.a, e.b))
				reg_border[a] += l; reg_border[b] += l
				if e.w != max(f32) { shared[{a, b}] += l; shared[{b, a}] += l }
			}
			merged := 0
			// Thinnest first, in a fixed order (the same on every run).
			Thin :: struct { r: i32, width: f64 }
			thin := make([dynamic]Thin, context.temp_allocator)
			for r, a in reg_area {
				bl := reg_border[r] or_else 0
				if bl <= 0 do continue
				w := 2 * a / bl
				if w < min_width do append(&thin, Thin{r, w})
			}
			slice.sort_by(thin[:], proc(a, b: Thin) -> bool { return a.width < b.width || (a.width == b.width && a.r < b.r) })
			for t in thin {
				r := find(parent, t.r)
				if r != t.r do continue // already merged this round
				best, best_len := i32(-1), 0.0
				for key, l in shared do if key[0] == r {
					q := find(parent, key[1])
					if q != r && (l > best_len || (l == best_len && q < best)) { best, best_len = q, l }
				}
				if best < 0 do continue
				parent[r] = best
				merged += 1
			}
			if merged == 0 do break
		}
	}

	// Smooth the borders: a triangle whose neighbours across at least two of
	// its three edges agree on another part joins it (a majority filter; the
	// colour edge often runs through a row of triangles, which would leave a
	// zig-zag seam). Material borders stay.
	{
		label := make([]i32, nf, context.temp_allocator)
		for f in 0 ..< nf do label[f] = find(parent, i32(f))
		nb := make([][3]i32, nf, context.temp_allocator)
		nb_count := make([]u8, nf, context.temp_allocator)
		for e in edges {
			if e.w == max(f32) do continue
			if nb_count[e.a] < 3 { nb[e.a][nb_count[e.a]] = e.b; nb_count[e.a] += 1 }
			if nb_count[e.b] < 3 { nb[e.b][nb_count[e.b]] = e.a; nb_count[e.b] += 1 }
		}
		for _ in 0 ..< 3 {
			changed := 0
			for f in 0 ..< nf {

				if nb_count[f] < 3 do continue
				l0, l1, l2 := label[nb[f][0]], label[nb[f][1]], label[nb[f][2]]
				maj := i32(-1)
				if l0 == l1 || l0 == l2 do maj = l0
				else if l1 == l2 do maj = l1
				if maj >= 0 && maj != label[f] { label[f] = maj; changed += 1 } // in place, in face order: settles (a simultaneous update makes pairs swap forever)
			}

			if os.get_env("OZONE_PARTSDEBUG", context.temp_allocator) != "" do fmt.printfln("parts: majority filter changed %d faces", changed)
			if changed == 0 do break
		}
		if os.get_env("OZONE_PARTS_NOREFINE", context.temp_allocator) == "" do refine_part_borders(m, label, edges[:])
		// Back into the union-find: one representative face per label (the first
		// face that carries it), every face pointing straight to it.
		rep := make(map[i32]i32, 256, context.temp_allocator)
		for f in 0 ..< nf do if !(label[f] in rep) do rep[label[f]] = i32(f)
		for f in 0 ..< nf do parent[f] = rep[label[f]]
	}

	// Number the parts in face order (the same on every run).
	part = make([]i32, nf)
	ids := make(map[i32]i32, 64, context.temp_allocator)
	for f in 0 ..< nf {
		r := find(parent, i32(f))
		id, found := ids[r]
		if !found { id = i32(len(ids)); ids[r] = id }
		part[f] = id
	}
	count = len(ids)
	if os.get_env("OZONE_TRACE", context.temp_allocator) != "" || os.get_env("OZONE_PARTSDEBUG", context.temp_allocator) != "" {
		sizes := make([dynamic]f64, context.temp_allocator)
		acc := make([]f64, count, context.temp_allocator)
		for f in 0 ..< nf do acc[part[f]] += area[f]
		for s in acc do append(&sizes, s / 100)
		slice.sort(sizes[:])
		slice.reverse(sizes[:])
		fmt.printfln("parts: %d (largest %v %% of the surface)", count, sizes[:min(len(sizes), 12)])
	}
	return
}

// A neighbourhood of two faces: their colour difference / feature-line weight
// (max(f32) across a material border), the shared edge's length and the
// texture's colour-edge strength along it.
@(private = "file")
Part_Edge :: struct { a, b: i32, w: f32, len: f32, t: f32 }

// Lays every border between two parts along the cheapest path near it
// (S. Katz, A. Tal, "Hierarchical Mesh Decomposition Using Fuzzy Clustering
// and Cuts", SIGGRAPH 2003: a band of undecided faces around the boundary,
// then a minimum cut through it). Faces in a band around the border may
// change between the two parts; the cut costs, per edge,
//     length / (1 + s / mean s),
// with s the edge's strength (colour difference, feature line, colour edge
// of the texture): short and along the outline, instead of the zig-zag of
// face-by-face labels.
@(private = "file")
refine_part_borders :: proc(m: Mesh, label: []i32, edges: []Part_Edge) {
	nf := len(label)
	lo, hi := mesh_bounds(m)
	size := f64(linalg.length(hi - lo))
	BAND :: 0.015 // band half-width: 1.5% of the model's size, at most
	LINE_SCALE :: 40
	// Per face: its edges (indices into `edges`).
	fe := make([][3]i32, nf, context.temp_allocator)
	fe_n := make([]u8, nf, context.temp_allocator)
	for e, i in edges {
		if fe_n[e.a] < 3 { fe[e.a][fe_n[e.a]] = i32(i); fe_n[e.a] += 1 }
		if fe_n[e.b] < 3 { fe[e.b][fe_n[e.b]] = i32(i); fe_n[e.b] += 1 }
	}
	other :: #force_inline proc(e: Part_Edge, f: i32) -> i32 { return e.a == f ? e.b : e.a }
	centre := make([][3]f32, nf, context.temp_allocator)
	area := make([]f64, nf, context.temp_allocator)
	for f in 0 ..< nf {
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		centre[f] = (p0 + p1 + p2) / 3
		area[f] = f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
	}

	// The pairs of parts that touch, in a fixed order; skip pairs split by a
	// material border (those never move).
	Pair :: struct { a, b: i32 }
	pairs := make(map[Pair]bool, 64, context.temp_allocator)
	for e in edges {
		la, lb := label[e.a], label[e.b]
		if la == lb do continue
		p := Pair{min(la, lb), max(la, lb)}
		if e.w == max(f32) do pairs[p] = false
		else if !(p in pairs) do pairs[p] = true
	}
	order := make([dynamic]Pair, context.temp_allocator)
	for p, ok in pairs do if ok do append(&order, p)
	slice.sort_by(order[:], proc(x, y: Pair) -> bool { return x.a < y.a || (x.a == y.a && x.b < y.b) })
	// Per part: area and border length (for its mean width); per pair: the
	// faces along their border (where the band grows from). From the labels
	// before refinement.
	part_area := make(map[i32]f64, 64, context.temp_allocator)
	part_border := make(map[i32]f64, 64, context.temp_allocator)
	pair_seeds := make(map[Pair][dynamic]i32, 64, context.temp_allocator)
	for f in 0 ..< nf do part_area[label[f]] += area[f]
	for e in edges {
		la, lb := label[e.a], label[e.b]
		if la == lb do continue
		part_border[la] += f64(e.len)
		part_border[lb] += f64(e.len)
		p := Pair{min(la, lb), max(la, lb)}
		if !pairs[p] do continue
		if !(p in pair_seeds) do pair_seeds[p] = make([dynamic]i32, context.temp_allocator)
		s := &pair_seeds[p]
		append(s, e.a); append(s, e.b)
	}

	dist := make([]f32, nf, context.temp_allocator)
	node := make([]i32, nf, context.temp_allocator)
	for &d in dist do d = -1
	for &n in node do n = -1
	moved := 0
	for p in order {
		// Each part's mean width (2 x area / border length) bounds the band, so
		// small parts (buttons) can't be cut away.
		seeds := pair_seeds[p]
		if len(seeds) == 0 do continue
		width := min(2 * part_area[p.a] / max(part_border[p.a], 1e-12), 2 * part_area[p.b] / max(part_border[p.b], 1e-12))
		radius := f32(min(BAND * size, 0.5 * width))

		// The band: faces of the two parts within `radius` of their border
		// (Dijkstra between face centres).
		band := make([dynamic]i32, context.temp_allocator)
		Item :: struct { d: f32, f: i32 }
		heap := make([dynamic]Item, context.temp_allocator)
		less :: proc(x, y: Item) -> bool { return x.d < y.d || (x.d == y.d && x.f < y.f) }
		for s in seeds do if dist[s] < 0 && (label[s] == p.a || label[s] == p.b) { dist[s] = 0; append(&band, s); heap_push(&heap, Item{0, s}, less) }
		for len(heap) > 0 {
			it := heap_pop(&heap, less)
			if it.d > dist[it.f] do continue
			for k in 0 ..< int(fe_n[it.f]) {
				e := edges[fe[it.f][k]]
				if e.w == max(f32) do continue
				g := other(e, it.f)
				if label[g] != p.a && label[g] != p.b do continue
				d := it.d + linalg.length(centre[g] - centre[it.f])
				if d > radius do continue
				if dist[g] < 0 do append(&band, g)
				else if d >= dist[g] do continue
				dist[g] = d
				heap_push(&heap, Item{d, g}, less)
			}
		}
		slice.sort(band[:])
		for f, i in band do node[f] = i32(i)
		nn := i32(len(band))
		S, T := nn, nn + 1

		// Mean strength in the band, for the cost scale.
		mean_s: f64
		count := 0
		strength :: #force_inline proc(e: Part_Edge) -> f64 { return f64(max(e.w, LINE_SCALE * e.t)) }
		for f in band do for k in 0 ..< int(fe_n[f]) {
			e := edges[fe[f][k]]
			if e.w == max(f32) do continue
			mean_s += strength(e); count += 1
		}
		mean_s = max(mean_s / f64(max(count, 1)), 1e-3)

		links := make([dynamic]Cut_Link, context.temp_allocator)
		anchored: [2]bool
		for f in band do for k in 0 ..< int(fe_n[f]) {
			ei := fe[f][k]
			e := edges[ei]
			if e.w == max(f32) do continue
			g := other(e, f)
			if node[g] >= 0 {
				if f < g {
					w := f64(e.len) / (1 + strength(e) / mean_s)
					append(&links, Cut_Link{node[f], node[g], w, w})
				}
			} else if label[g] == p.a {
				append(&links, Cut_Link{S, node[f], CUT_INF, 0}); anchored[0] = true
			} else if label[g] == p.b {
				append(&links, Cut_Link{node[f], T, CUT_INF, 0}); anchored[1] = true
			}
		}
		if anchored[0] && anchored[1] {
			reach := min_cut(int(nn) + 2, S, T, links[:])
			for f in band {
				l := reach[node[f]] ? p.a : p.b
				if l != label[f] { label[f] = l; moved += 1 }
			}
		}
		for f in band { dist[f] = -1; node[f] = -1 }
	}
	if os.get_env("OZONE_PARTSDEBUG", context.temp_allocator) != "" do fmt.printfln("parts: border refinement moved %d faces (%d borders)", moved, len(order))
}

@(private = "file")
heap_push :: proc(h: ^[dynamic]$T, x: T, less: proc(a, b: T) -> bool) {
	append(h, x)
	i := len(h) - 1
	for i > 0 {
		parent := (i - 1) / 2
		if !less(h[i], h[parent]) do break
		h[i], h[parent] = h[parent], h[i]
		i = parent
	}
}

@(private = "file")
heap_pop :: proc(h: ^[dynamic]$T, less: proc(a, b: T) -> bool) -> T {
	top := h[0]
	last := pop(h)
	if len(h) > 0 {
		h[0] = last
		i := 0
		for {
			l, r := 2 * i + 1, 2 * i + 2
			best := i
			if l < len(h) && less(h[l], h[best]) do best = l
			if r < len(h) && less(h[r], h[best]) do best = r
			if best == i do break
			h[i], h[best] = h[best], h[i]
			i = best
		}
	}
	return top
}

// Per corner: whether its edge is a border between two parts.
part_borders :: proc(m: Mesh, part: []i32) -> []bool {
	nc := len(m.indices)
	cut := make([]bool, nc)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		if part[c / 3] != part[o / 3] { cut[c] = true; cut[o] = true }
	}
	return cut
}

@(private = "file")
srgb_to_linear :: #force_inline proc(v: f32) -> f32 {
	return v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4)
}

// Linear sRGB -> CIELAB (D65 white).
@(private = "file")
linear_to_lab :: proc(c: [3]f32) -> [3]f32 {
	x := 0.4124 * c.r + 0.3576 * c.g + 0.1805 * c.b
	y := 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
	z := 0.0193 * c.r + 0.1192 * c.g + 0.9505 * c.b
	x /= 0.95047; z /= 1.08883
	f :: #force_inline proc(t: f32) -> f32 { return t > 0.008856 ? math.pow(t, 1.0 / 3) : 7.787 * t + 16.0 / 116 }
	fx, fy, fz := f(x), f(y), f(z)
	return {116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)}
}

// Length of the edge two neighbouring faces share.
@(private = "file")
face_edge_length :: proc(m: Mesh, f, g: i32) -> f32 {
	for k in 0 ..< 3 {
		a, b := m.indices[3 * int(f) + k], m.indices[3 * int(f) + (k + 1) % 3]
		for j in 0 ..< 3 {
			c, d := m.indices[3 * int(g) + j], m.indices[3 * int(g) + (j + 1) % 3]
			if (a == d && b == c) || (a == c && b == d) do return linalg.length(m.positions[b] - m.positions[a])
		}
	}
	return 0
}
