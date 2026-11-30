package ozone

// Packing flattened charts into the square: OzoneUV's own packer (packer.odin),
// or, for comparison, xatlas's packer in UV-mesh mode (the charts are taken
// as given).

import "core:fmt"
import "core:math"
import "core:os"
import "core:math/linalg"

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

// Packs the charts and fills the UV parts of `r` (then measures it).
// `layout` (may be nil) keeps the layout for stable repacks (OzoneUV packer).
pack_uv_charts :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result, layout: ^Pack_Layout = nil, stable := false) -> string {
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
