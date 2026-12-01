package ozone

// Packing flattened charts into the square: OzoneUV's own packer (packer.odin),
// or, for comparison, xatlas's packer in UV-mesh mode (the charts are taken
// as given).

import "core:fmt"
import "core:math"
import "core:os"
import "core:math/linalg"
import "core:path/filepath"

// Flattened charts in model units (each chart keeps its 3D area), not yet
// placed: charts may overlap each other.
Uv_Charts :: struct {
	uvs:         [dynamic][2]f32, // per chart vertex
	src:         [dynamic]u32,    // chart vertex -> mesh vertex
	uv_index:    []u32,           // per mesh corner -> chart vertex
	face_chart:  []i32,           // per triangle
	chart_count: int,
	edge_cost:   []f32,  // per corner: seam cost of its edge (length x crease/visibility factor); nil = plain length
	no_cut:      []bool, // per triangle: no new seam may touch it (round objects); may be nil
	stack_of:    []i32,  // per chart: the chart it is a stacked copy of (-1: none); nil = no stacking (stack.odin)
	stack_overlap: bool, // stacked copies exactly on their original (else moved by U + 1 for baking)
	forced_cuts: int,    // "Only my seams": pieces that needed a cut to lie flat at all (closed, or rings)
	straight:    []bool, // per triangle: its chart was straightened into a strip; packed horizontal (straighten.odin); may be nil
}

uv_charts_destroy :: proc(c: ^Uv_Charts) {
	delete(c.uvs); delete(c.src); delete(c.uv_index); delete(c.face_chart)
	delete(c.edge_cost); delete(c.no_cut); delete(c.stack_of); delete(c.straight)
	c^ = {}
}

uv_charts_clone :: proc(c: Uv_Charts) -> (o: Uv_Charts) {
	o.uvs = make([dynamic][2]f32, len(c.uvs)); copy(o.uvs[:], c.uvs[:])
	o.src = make([dynamic]u32, len(c.src)); copy(o.src[:], c.src[:])
	o.uv_index = make([]u32, len(c.uv_index)); copy(o.uv_index, c.uv_index)
	o.face_chart = make([]i32, len(c.face_chart)); copy(o.face_chart, c.face_chart)
	o.chart_count = c.chart_count
	o.stack_overlap = c.stack_overlap
	if c.edge_cost != nil { o.edge_cost = make([]f32, len(c.edge_cost)); copy(o.edge_cost, c.edge_cost) }
	if c.no_cut != nil { o.no_cut = make([]bool, len(c.no_cut)); copy(o.no_cut, c.no_cut) }
	if c.stack_of != nil { o.stack_of = make([]i32, len(c.stack_of)); copy(o.stack_of, c.stack_of) }
	if c.straight != nil { o.straight = make([]bool, len(c.straight)); copy(o.straight, c.straight) }
	return
}

// Materials whose texel weight can be set (Unwrap_Params.material_weight).
MAX_MATERIAL_WEIGHTS :: 32

// Each material on its own (the "Multi-UV" layout: one texture per material).
Material_Squares :: enum i32 {
	Off,     // all charts share the squares
	Overlap, // each material fills its own 0-1 square (they overlap in UV; separate textures)
	Udim,    // each material in its own UDIM tile(s), side by side (1001, 1002, ...)
}
MATERIAL_SQUARES_NAMES := []string{"Shared", "Own square", "UDIM"}

// Where stacked copies go when they are offset (Unwrap_Params.stack_offset).
Stack_Tile :: enum i32 {
	Right, // U + 1 (past the last tile column used)
	Up,    // V + 1 (above the last tile row used)
}
STACK_TILE_NAMES := []string{"U + 1", "V + 1"}

// The texel weight of a face: its material's (1 when not set).
face_weight :: #force_inline proc(m: Mesh, params: Unwrap_Params, f: int) -> f64 {
	if f >= len(m.face_material) do return 1
	mat := m.face_material[f]
	if mat < 0 || int(mat) >= MAX_MATERIAL_WEIGHTS do return 1
	w := params.material_weight[mat]
	return w > 0 ? f64(w) : 1
}

// Charts scaled by their texel weight before packing: a chart of weight w
// gets w times the texels (its side grows by sqrt(w)) relative to the common
// density. A chart's weight is the area-weighted mean of its faces'; stacked
// copies take their original's. ok = false when no weight is set (use `c`).
weighted_charts :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params) -> (out: Uv_Charts, ok: bool) {
	any := false
	for w in params.material_weight do if w > 0 && w != 1 do any = true
	if !any || len(m.face_material) != len(c.face_chart) do return
	n := c.chart_count
	sum := make([]f64, n, context.temp_allocator)
	area := make([]f64, n, context.temp_allocator)
	for ch, f in c.face_chart do if ch >= 0 && int(ch) < n {
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		a := f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2 + 1e-30
		sum[ch] += a * face_weight(m, params, f)
		area[ch] += a
	}
	k := make([]f32, n, context.temp_allocator)
	for ch in 0 ..< n do k[ch] = area[ch] > 0 ? f32(math.sqrt(sum[ch] / area[ch])) : 1
	if c.stack_of != nil do for ch in 0 ..< min(n, len(c.stack_of)) do if s := c.stack_of[ch]; s >= 0 && int(s) < n do k[ch] = k[s]
	out = uv_charts_clone(c)
	chart_of_vertex := make([]i32, len(c.uvs), context.temp_allocator)
	for &x in chart_of_vertex do x = -1
	for ch, f in c.face_chart do if ch >= 0 && int(ch) < n do for j in 0 ..< 3 do chart_of_vertex[c.uv_index[3 * f + j]] = ch
	for &uv, v in out.uvs do if ch := chart_of_vertex[v]; ch >= 0 do uv *= k[ch]
	return out, true
}

// Packs the charts and fills the UV parts of `r` (then measures it).
// `layout` (may be nil) keeps the layout for stable repacks (OzoneUV packer).
pack_uv_charts :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result, layout: ^Pack_Layout = nil, stable := false) -> string {
	// Texel weights per material: the charts are scaled first, then packed as usual.
	c := c
	weighted, has_weights := weighted_charts(m, c, params)
	defer if has_weights do uv_charts_destroy(&weighted)
	if has_weights do c = weighted
	if params.packer == .Ozone {
		cache: Shape_Cache
		defer shape_cache_destroy(&cache)
		shared_shapes = &cache
		defer shared_shapes = nil
		return pack_ozone(m, c, params, r, layout, stable)
	}	return pack_xatlas(m, c, params, r)
}

@(private = "file")
pack_xatlas :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result) -> string {
	uvs := make([][2]f32, len(c.uvs))
	defer delete(uvs)
	copy(uvs, c.uvs[:])
	if os.get_env("OZONE_PREPACK", context.temp_allocator) != "" do debug_prepack(m, c)
	// One scale for all charts (texel density stays even) so that the total
	// area is about 1e4: xatlas drops triangles whose UV area is below its
	// epsilon, which happens on small models (a 5 cm compass in metres).
	{
		total: f64
		for t in 0 ..< len(c.face_chart) {
			q0, q1, q2 := uvs[c.uv_index[3 * t]], uvs[c.uv_index[3 * t + 1]], uvs[c.uv_index[3 * t + 2]]
			total += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		}
		if total > 0 {
			s := f32(math.sqrt(1e4 / total))
			for &uv in uvs do uv *= s
		}
	}

	// Charts smaller than a few texels (bolts, wires on a big model) get that
	// minimum size: xatlas drops charts with a tiny area altogether, and below
	// a texel their texel density does not matter anyway.
	{
		res := f32(max(params.resolution, 64))
		min_area := f64(1e4 / (res * res) * 16) // ~16 texels
		n := c.chart_count
		area := make([]f64, n, context.temp_allocator)
		centre := make([][2]f64, n, context.temp_allocator)
		count := make([]int, n, context.temp_allocator)
		for t in 0 ..< len(c.face_chart) {
			ch := c.face_chart[t]
			q0, q1, q2 := uvs[c.uv_index[3 * t]], uvs[c.uv_index[3 * t + 1]], uvs[c.uv_index[3 * t + 2]]
			area[ch] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		}
		chart_of_vertex := make([]i32, len(uvs), context.temp_allocator)
		for ch, t in c.face_chart do for k in 0 ..< 3 do chart_of_vertex[c.uv_index[3 * t + k]] = ch
		// Extent per chart: the enlargement is capped so the longest side stays
		// near the minimum (a needle with almost no area must not be stretched
		// across the whole atlas).
		lo := make([][2]f32, n, context.temp_allocator)
		hi := make([][2]f32, n, context.temp_allocator)
		for i in 0 ..< n { lo[i] = max(f32); hi[i] = -max(f32) }
		for uv, v in uvs { ch := chart_of_vertex[v]; lo[ch] = linalg.min(lo[ch], uv); hi[ch] = linalg.max(hi[ch], uv) }
		max_side := 4 * math.sqrt(min_area)
		for uv, v in uvs { ch := chart_of_vertex[v]; centre[ch] += {f64(uv.x), f64(uv.y)}; count[ch] += 1 }
		for &uv, v in uvs {
			ch := chart_of_vertex[v]
			if area[ch] <= 0 || area[ch] >= min_area do continue
			m := centre[ch] / f64(max(count[ch], 1))
			side := f64(max(hi[ch].x - lo[ch].x, hi[ch].y - lo[ch].y))
			s := math.sqrt(min_area / area[ch])
			if side > 0 do s = min(s, max(1, max_side / side))
			uv = {f32(m.x + (f64(uv.x) - m.x) * s), f32(m.y + (f64(uv.y) - m.y) * s)}
		}
	}

	// Charts side by side: xatlas joins UV vertices at identical coordinates,
	// and flattened charts all start near the origin.
	{
		n := c.chart_count
		lo := make([][2]f32, n, context.temp_allocator)
		hi := make([][2]f32, n, context.temp_allocator)
		used := make([]bool, n, context.temp_allocator)
		for i in 0 ..< n { lo[i] = max(f32); hi[i] = -max(f32) }
		chart_of_vertex := make([]i32, len(uvs), context.temp_allocator)
		for ch, t in c.face_chart do for k in 0 ..< 3 {
			v := c.uv_index[3 * t + k]
			chart_of_vertex[v] = ch
			lo[ch] = linalg.min(lo[ch], uvs[v])
			hi[ch] = linalg.max(hi[ch], uvs[v])
			used[ch] = true
		}
		// Rows of about sqrt(n) charts (one long row would put far charts at
		// coordinates where floats are too coarse for small charts).
		shift := make([][2]f32, n, context.temp_allocator)
		per_row := max(1, int(math.sqrt(f64(n))))
		x, y, row_h: f32
		count := 0
		gap: f32 = 0
		for i in 0 ..< n do if used[i] do gap = max(gap, max(hi[i].x - lo[i].x, hi[i].y - lo[i].y))
		gap = gap * 0.02 + 1e-6
		for i in 0 ..< n {
			if !used[i] do continue
			if count > 0 && count % per_row == 0 { x = 0; y += row_h + gap; row_h = 0 }
			shift[i] = {x - lo[i].x, y - lo[i].y}
			x += hi[i].x - lo[i].x + gap
			row_h = max(row_h, hi[i].y - lo[i].y)
			count += 1
		}
		for &uv, v in uvs do uv += shift[chart_of_vertex[v]]
	}

	atlas := xatlasCreate()
	defer xatlasDestroy(atlas)
	decl: xatlasUvMeshDecl
	xatlasUvMeshDeclInit(&decl)
	decl.vertexUvData = raw_data(uvs)
	decl.vertexStride = size_of([2]f32)
	decl.vertexCount = u32(len(uvs))
	decl.indexData = raw_data(c.uv_index)
	decl.indexCount = u32(len(c.uv_index))
	decl.indexFormat = .UINT32
	if e := xatlasAddUvMesh(atlas, &decl); e != .SUCCESS do return "xatlas could not pack the charts"
	// For a UV mesh this only groups the triangles into charts by UV connectivity.
	uv_charts: xatlasChartOptions
	xatlasChartOptionsInit(&uv_charts)
	xatlasComputeCharts(atlas, &uv_charts)
	pack: xatlasPackOptions
	xatlasPackOptionsInit(&pack)
	pack.resolution = u32(params.resolution)
	pack.padding = u32(params.padding)
	pack.bilinear = true
	pack.rotateCharts = params.rotate
	pack.rotateChartsToAxis = params.rotate
	xatlasPackCharts(atlas, &pack)
	if atlas.meshCount != 1 || atlas.width == 0 do return "packing the charts failed"

	out := atlas.meshes[0]
	// One scale for both axes: xatlas may return a non-square atlas, and
	// dividing u and v by different sizes would stretch every chart.
	side := f32(max(atlas.width, atlas.height))
	unwrap_result_destroy_uvs(r)
	r.uvs = make([][2]f32, out.vertexCount)
	r.xref = make([]u32, out.vertexCount)
	for i in 0 ..< int(out.vertexCount) {
		v := out.vertexArray[i]
		r.uvs[i] = {v.uv.x / side, 1 - v.uv.y / side}
		r.xref[i] = c.src[v.xref]
	}
	r.uv_index = make([]u32, len(m.indices))
	for i in 0 ..< len(m.indices) do r.uv_index[i] = out.indexArray[i]
	r.face_chart = make([]i32, triangle_count(m))
	for t in 0 ..< len(r.face_chart) do r.face_chart[t] = out.vertexArray[out.indexArray[3 * t]].chartIndex
	if os.get_env("OZONE_PREPACK", context.temp_allocator) != "" {
		dropped := make(map[i32]int, context.temp_allocator)
		kept_charts := make(map[i32]bool, context.temp_allocator)
		for t in 0 ..< len(r.face_chart) {
			if r.face_chart[t] < 0 do dropped[c.face_chart[t]] += 1
			else do kept_charts[c.face_chart[t]] = true
		}
		whole := 0
		area_of := make([]f64, c.chart_count, context.temp_allocator)
		for t in 0 ..< len(c.face_chart) {
			q0, q1, q2 := uvs[c.uv_index[3 * t]], uvs[c.uv_index[3 * t + 1]], uvs[c.uv_index[3 * t + 2]]
			area_of[c.face_chart[t]] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		}
		largest: f64
		for a in area_of do largest = max(largest, a)
		for ch, _ in dropped do if !(ch in kept_charts) {
			whole += 1
			if whole <= 4 do fmt.printfln("dropped chart %d: area %.3e (largest chart %.3e)", ch, area_of[ch], largest)
		}
		fmt.printfln("xatlas dropped %d whole charts, faces in %d charts", whole, len(dropped))
	}
	// xatlas leaves needle-thin triangles out of every chart; their corners keep
	// UV (0, 0) and would stretch to the corner of the atlas (the "lines from
	// the top-left corner"). Give each such corner the packed UV of the same
	// vertex of the same chart, so the needle stays a needle in its chart.
	{
		packed_of := make([]i32, len(uvs), context.temp_allocator)
		for &p in packed_of do p = -1
		for t in 0 ..< len(r.face_chart) do if r.face_chart[t] >= 0 {
			for k in 0 ..< 3 do packed_of[c.uv_index[3 * t + k]] = i32(r.uv_index[3 * t + k])
		}
		for t in 0 ..< len(r.face_chart) do if r.face_chart[t] < 0 {
			fallback: i32 = -1
			for k in 0 ..< 3 do if p := packed_of[c.uv_index[3 * t + k]]; p >= 0 do fallback = p
			if fallback < 0 do continue // an isolated needle: nothing to attach to
			for k in 0 ..< 3 {
				p := packed_of[c.uv_index[3 * t + k]]
				r.uv_index[3 * t + k] = u32(p >= 0 ? p : fallback)
			}
			r.face_chart[t] = out.vertexArray[r.uv_index[3 * t]].chartIndex
		}
	}
	r.chart_count = int(atlas.chartCount)
	measure(m, r)
	// Same figure as OzoneUV's packer: the charts' share of the whole square
	// (xatlas's own utilization is relative to its cropped atlas).
	r.utilization = r.uv_area
	return ""
}

// Checks a tiled packing (selftest, OZONE_TILECHECK): every chart inside one
// tile, no texel of a tile shared by two charts (per material with own
// squares), and the texel density per chart over its expected density
// (texel_density x sqrt(weight)): lo..hi, per material group without a fixed density.
Tile_Check :: struct {
	outside:    int, // charts reaching out of their tile
	overlaps:   int, // texels drawn by two charts of the same tile
	spread:     f64, // largest hi / lo of the density ratio within a group (1 = even)
	ratio_lo, ratio_hi: f64, // density / expected, over all charts
	charts:     int,
	mixed:      int, // triangles in a chart of another material (with one square per material)
	even:       f64, // share of the surface whose chart density is within 2% of its group's largest chart
}

check_tiles :: proc(m: Mesh, r: Unwrap_Result, params: Unwrap_Params) -> (out: Tile_Check) {
	n := r.chart_count
	nf := triangle_count(m)
	res := max(params.resolution, 16)
	by_mat := params.material_squares != .Off && len(m.face_material) == nf
	tile := make([][2]int, n, context.temp_allocator)
	seen := make([]bool, n, context.temp_allocator)
	group := make([]int, n, context.temp_allocator)
	a3 := make([]f64, n, context.temp_allocator)
	auv := make([]f64, n, context.temp_allocator)
	wsum := make([]f64, n, context.temp_allocator)
	mat_area := make(map[[2]i32]f64, 64, context.temp_allocator)
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		q0, q1, q2 := r.uvs[r.uv_index[3 * f]], r.uvs[r.uv_index[3 * f + 1]], r.uvs[r.uv_index[3 * f + 2]]
		if !seen[ch] {
			cen := (q0 + q1 + q2) / 3
			tile[ch] = {int(math.floor(cen.x)), int(math.floor(cen.y))}
			seen[ch] = true
		}
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		a := f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
		if by_mat do mat_area[{ch, m.face_material[f]}] += a
		a3[ch] += a
		auv[ch] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		wsum[ch] += a * face_weight(m, params, f)
	}
	// A chart's group: its material with the most area (as the packer decides).
	if by_mat {
		best := make([]f64, n, context.temp_allocator)
		for &b in best do b = -1
		for f in 0 ..< nf {
			ch := r.face_chart[f]
			if ch < 0 || int(ch) >= n do continue
			mat := m.face_material[f]
			a := mat_area[{ch, mat}]
			if a > best[ch] || (a == best[ch] && int(mat) + 1 < group[ch]) { best[ch], group[ch] = a, int(mat) + 1 }
		}
		for f in 0 ..< nf do if ch := r.face_chart[f]; ch >= 0 && int(ch) < n && group[ch] != int(m.face_material[f]) + 1 do out.mixed += 1
	}
	bad := make([]bool, n, context.temp_allocator)
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		t := tile[ch]
		for k in 0 ..< 3 {
			q := r.uvs[r.uv_index[3 * f + k]]
			if f64(q.x) < f64(t.x) - 1e-6 || f64(q.x) > f64(t.x + 1) + 1e-6 || f64(q.y) < f64(t.y) - 1e-6 || f64(q.y) > f64(t.y + 1) + 1e-6 do bad[ch] = true
		}
	}
	for b in bad do if b do out.outside += 1
	// Owner chart per texel, per (tile, group): triangles sampled at least twice per texel.
	Key :: struct { t: [2]int, g: int }
	grids := make(map[Key][]i32, 16, context.temp_allocator)
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		key := Key{tile[ch], group[ch]}
		g, found := grids[key]
		if !found {
			g = make([]i32, res * res, context.temp_allocator)
			for &o in g do o = -1
			grids[key] = g
		}
		o := [2]f32{f32(tile[ch].x), f32(tile[ch].y)}
		q0, q1, q2 := r.uvs[r.uv_index[3 * f]] - o, r.uvs[r.uv_index[3 * f + 1]] - o, r.uvs[r.uv_index[3 * f + 2]] - o
		longest := max(linalg.length(q1 - q0), linalg.length(q2 - q1), linalg.length(q0 - q2)) * f32(res)
		steps := clamp(int(math.ceil(longest * 2)), 2, 2048)
		for i in 0 ..= steps do for j in 0 ..= steps - i {
			u, v := f32(i) / f32(steps), f32(j) / f32(steps)
			q := q0 + (q1 - q0) * u + (q2 - q0) * v
			x, y := clamp(int(q.x * f32(res)), 0, res - 1), clamp(int(q.y * f32(res)), 0, res - 1)
			cell := &g[y * res + x]
			if cell^ >= 0 && cell^ != ch do out.overlaps += 1
			cell^ = ch
		}
	}
	// Density per chart over its expected one.
	n_groups := 1
	for gi in group do n_groups = max(n_groups, gi + 1)
	glo := make([]f64, n_groups, context.temp_allocator)
	ghi := make([]f64, n_groups, context.temp_allocator)
	for g in 0 ..< n_groups { glo[g] = max(f64); ghi[g] = 0 }
	out.ratio_lo, out.ratio_hi = max(f64), 0
	for ch in 0 ..< n do if a3[ch] > 0 && auv[ch] > 0 {
		w := wsum[ch] / a3[ch]
		d := math.sqrt(auv[ch] / a3[ch]) * f64(res) / math.sqrt(w)
		ratio := d / f64(max(r.texel_density, 1e-30))
		out.ratio_lo, out.ratio_hi = min(out.ratio_lo, ratio), max(out.ratio_hi, ratio)
		glo[group[ch]], ghi[group[ch]] = min(glo[group[ch]], ratio), max(ghi[group[ch]], ratio)
		out.charts += 1
	}
	out.spread = 1
	for g in 0 ..< n_groups do if ghi[g] > 0 do out.spread = max(out.spread, ghi[g] / glo[g])
	big := make([]int, n_groups, context.temp_allocator)
	for &b in big do b = -1
	for ch in 0 ..< n do if a3[ch] > 0 && auv[ch] > 0 && (big[group[ch]] < 0 || a3[ch] > a3[big[group[ch]]]) do big[group[ch]] = ch
	ratio_of :: proc(ch: int, a3, auv, wsum: []f64) -> f64 { return math.sqrt(auv[ch] / a3[ch] / (wsum[ch] / a3[ch])) }
	in_band, total: f64
	for ch in 0 ..< n do if a3[ch] > 0 && auv[ch] > 0 {
		q := ratio_of(ch, a3, auv, wsum) / ratio_of(big[group[ch]], a3, auv, wsum)
		total += a3[ch]
		if abs(q - 1) <= 0.02 do in_band += a3[ch]
	}
	out.even = total > 0 ? in_band / total : 1
	return
}
// The layout PNG per UDIM tile. One tile in use: just `path`. More: every
// tile as <name>.<UDIM>.png (<name>.1001.png, <name>.1002.png...), the
// numbered sequence Mari, Substance, Blender (<UDIM>) and renderers read.
// The tiles are those the charts lie in now (edits can move charts).
save_tile_layouts :: proc(m: Mesh, r: Unwrap_Result, size: int, path: string) -> (ok: bool, written: int) {
	rr := r
	_, used := chart_tiles(&rr)
	if len(used) <= 1 {
		if !save_layout_png(m, r, size, path) do return false, 0
		return true, 1
	}
	shifted := r
	shifted.uvs = make([][2]f32, len(r.uvs))
	defer delete(shifted.uvs)
	for t in used {
		for uv, i in r.uvs do shifted.uvs[i] = uv - {f32(t.x), f32(t.y)}
		p := udim_path(path, tile_udim(t))
		if !save_layout_png(m, shifted, size, p) do return false, written
		written += 1
	}
	return true, written
}

// <name>.<UDIM><ext> for <name><ext>.
udim_path :: proc(path: string, udim: int) -> string {
	ext := filepath.ext(path)
	return fmt.tprintf("%s.%d%s", path[:len(path) - len(ext)], udim, ext)
}
// Distortion measured against each chart's intended density. With texel
// weights, or one square per material, charts are meant to differ in scale,
// but measure() takes one density for all; so it is run on UVs brought to a
// common scale (each chart divided by its weight's sqrt and its group's
// scale over `ref`). Nothing happens when every chart has the same density.
measure_even :: proc(m: Mesh, r: ^Unwrap_Result, params: Unwrap_Params, chart_scale: []f64 = nil, ref: f64 = 0) {
	n := r.chart_count
	nf := triangle_count(m)
	sum := make([]f64, n, context.temp_allocator)
	area := make([]f64, n, context.temp_allocator)
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		a := f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2 + 1e-30
		sum[ch] += a * face_weight(m, params, f)
		area[ch] += a
	}
	k := make([]f32, n, context.temp_allocator)
	any := false
	for ch in 0 ..< n {
		x := area[ch] > 0 ? math.sqrt(sum[ch] / area[ch]) : 1
		if chart_scale != nil && ref > 0 && chart_scale[ch] > 0 do x *= chart_scale[ch] / ref
		k[ch] = f32(x)
		if abs(x - 1) > 1e-9 do any = true
	}
	if !any do return
	scaled := make([][2]f32, len(r.uvs))
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		for j in 0 ..< 3 { v := r.uv_index[3 * f + j]; scaled[v] = r.uvs[v] / k[ch] }
	}
	saved, uv_area := r.uvs, r.uv_area
	delete(r.face_heat); delete(r.seams)
	r.face_heat, r.seams, r.seam_length, r.stretch_max = nil, nil, 0, 0
	r.uvs = scaled
	measure(m, r)
	r.uvs, r.uv_area = saved, uv_area
	delete(scaled)
}
// A density as set in the GUI: three significant digits.
round_density :: proc(d: f32) -> f32 {
	if d <= 0 do return 0
	e := math.pow(10, math.floor(math.log10(d)) - 2)
	return math.round(d / e) * e
}