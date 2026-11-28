package ozone

// Packing flattened charts into the square. For now this hands the charts to
// xatlas's packer in UV-mesh mode (the charts are taken as given); our own
// packer (skyline + TABI-style compaction) is a later step.

import "core:math/linalg"

// Flattened charts in model units (each chart keeps its 3D area), not yet
// placed: charts may overlap each other.
Uv_Charts :: struct {
	uvs:         [dynamic][2]f32, // per chart vertex
	src:         [dynamic]u32,    // chart vertex -> mesh vertex
	uv_index:    []u32,           // per mesh corner -> chart vertex
	face_chart:  []i32,           // per triangle
	chart_count: int,
}

uv_charts_destroy :: proc(c: ^Uv_Charts) {
	delete(c.uvs); delete(c.src); delete(c.uv_index); delete(c.face_chart)
	c^ = {}
}

// Packs the charts and fills the UV parts of `r` (then measures it).
pack_uv_charts :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result) -> string {
	uvs := make([][2]f32, len(c.uvs))
	defer delete(uvs)
	copy(uvs, c.uvs[:])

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
		shift := make([][2]f32, n, context.temp_allocator)
		cursor: f32 = 0
		for i in 0 ..< n {
			if !used[i] do continue
			shift[i] = {cursor - lo[i].x, -lo[i].y}
			cursor += (hi[i].x - lo[i].x) * 1.1 + 1e-3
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
	w, h := f32(atlas.width), f32(atlas.height)
	unwrap_result_destroy_uvs(r)
	r.uvs = make([][2]f32, out.vertexCount)
	r.xref = make([]u32, out.vertexCount)
	for i in 0 ..< int(out.vertexCount) {
		v := out.vertexArray[i]
		r.uvs[i] = {v.uv.x / w, 1 - v.uv.y / h}
		r.xref[i] = c.src[v.xref]
	}
	r.uv_index = make([]u32, len(m.indices))
	for i in 0 ..< len(m.indices) do r.uv_index[i] = out.indexArray[i]
	r.face_chart = make([]i32, triangle_count(m))
	for t in 0 ..< len(r.face_chart) do r.face_chart[t] = out.vertexArray[out.indexArray[3 * t]].chartIndex
	r.chart_count = int(atlas.chartCount)
	if atlas.atlasCount > 0 do r.utilization = atlas.utilization[0]
	measure(m, r)
	return ""
}
