package ozone

// Bindings for xatlas's C API (third_party/xatlas/source/xatlas/xatlas_c.h),
// linked statically from lib/xatlas.lib (see build_deps.bat).

import "core:c"

when ODIN_OS == .Windows {
	foreign import xatlas_lib "lib/xatlas.lib"
} else when ODIN_OS == .Darwin {
	foreign import xatlas_lib {"lib/xatlas.a", "system:c++"} // built by build_deps.sh
} else {
	foreign import xatlas_lib {"lib/xatlas.a", "system:stdc++", "system:pthread"} // built by build_deps.sh
}

xatlasChartType :: enum c.int {
	PLANAR,
	ORTHO,
	LSCM,
	PIECEWISE,
	INVALID,
}

xatlasChart :: struct {
	faceArray:  [^]u32,
	atlasIndex: u32,
	faceCount:  u32,
	type:       xatlasChartType,
	material:   u32,
}

xatlasVertex :: struct {
	atlasIndex: i32,
	chartIndex: i32,
	uv:         [2]f32,
	xref:       u32,
}

xatlasMesh :: struct {
	chartArray:  [^]xatlasChart,
	indexArray:  [^]u32,
	vertexArray: [^]xatlasVertex,
	chartCount:  u32,
	indexCount:  u32,
	vertexCount: u32,
}

xatlasAtlas :: struct {
	image:         [^]u32,
	meshes:        [^]xatlasMesh,
	utilization:   [^]f32,
	width:         u32,
	height:        u32,
	atlasCount:    u32,
	chartCount:    u32,
	meshCount:     u32,
	texelsPerUnit: f32,
}

xatlasIndexFormat :: enum c.int {
	UINT16,
	UINT32,
}

xatlasMeshDecl :: struct {
	vertexPositionData:   rawptr,
	vertexNormalData:     rawptr,
	vertexUvData:         rawptr,
	indexData:            rawptr,
	faceIgnoreData:       [^]bool,
	faceMaterialData:     [^]u32,
	faceVertexCount:      [^]u8,
	vertexCount:          u32,
	vertexPositionStride: u32,
	vertexNormalStride:   u32,
	vertexUvStride:       u32,
	indexCount:           u32,
	indexOffset:          i32,
	faceCount:            u32,
	indexFormat:          xatlasIndexFormat,
	epsilon:              f32,
}

xatlasUvMeshDecl :: struct {
	vertexUvData:     rawptr,
	indexData:        rawptr,
	faceMaterialData: [^]u32,
	vertexCount:      u32,
	vertexStride:     u32,
	indexCount:       u32,
	indexOffset:      i32,
	indexFormat:      xatlasIndexFormat,
}

xatlasAddMeshError :: enum c.int {
	SUCCESS,
	ERROR,
	INDEXOUTOFRANGE,
	INVALIDFACEVERTEXCOUNT,
	INVALIDINDEXCOUNT,
}

xatlasParameterizeFunc :: proc "c" (positions: [^]f32, texcoords: [^]f32, vertexCount: u32, indices: [^]u32, indexCount: u32)

xatlasChartOptions :: struct {
	paramFunc:             xatlasParameterizeFunc,
	maxChartArea:          f32,
	maxBoundaryLength:     f32,
	normalDeviationWeight: f32,
	roundnessWeight:       f32,
	straightnessWeight:    f32,
	normalSeamWeight:      f32,
	textureSeamWeight:     f32,
	maxCost:               f32,
	maxIterations:         u32,
	useInputMeshUvs:       bool,
	fixWinding:            bool,
	incrementalGrowing:    bool, // OzoneUV patch, see third_party/xatlas/OZONE_PATCH.md
}

xatlasPackOptions :: struct {
	maxChartSize:       u32,
	padding:            u32,
	texelsPerUnit:      f32,
	resolution:         u32,
	bilinear:           bool,
	blockAlign:         bool,
	bruteForce:         bool,
	createImage:        bool,
	rotateChartsToAxis: bool,
	rotateCharts:       bool,
}

xatlasProgressCategory :: enum c.int {
	ADDMESH,
	COMPUTECHARTS,
	PACKCHARTS,
	BUILDOUTPUTMESHES,
}

xatlasProgressFunc :: proc "c" (category: xatlasProgressCategory, progress: c.int, userData: rawptr) -> bool

@(default_calling_convention = "c")
foreign xatlas_lib {
	xatlasCreate :: proc() -> ^xatlasAtlas ---
	xatlasDestroy :: proc(atlas: ^xatlasAtlas) ---
	xatlasAddMesh :: proc(atlas: ^xatlasAtlas, meshDecl: ^xatlasMeshDecl, meshCountHint: u32) -> xatlasAddMeshError ---
	xatlasAddMeshJoin :: proc(atlas: ^xatlasAtlas) ---
	xatlasAddUvMesh :: proc(atlas: ^xatlasAtlas, decl: ^xatlasUvMeshDecl) -> xatlasAddMeshError ---
	xatlasUvMeshDeclInit :: proc(decl: ^xatlasUvMeshDecl) ---
	xatlasComputeCharts :: proc(atlas: ^xatlasAtlas, chartOptions: ^xatlasChartOptions) ---
	xatlasPackCharts :: proc(atlas: ^xatlasAtlas, packOptions: ^xatlasPackOptions) ---
	xatlasSetProgressCallback :: proc(atlas: ^xatlasAtlas, progressFunc: xatlasProgressFunc, progressUserData: rawptr) ---
	xatlasAddMeshErrorString :: proc(error: xatlasAddMeshError) -> cstring ---
	xatlasMeshDeclInit :: proc(meshDecl: ^xatlasMeshDecl) ---
	xatlasChartOptionsInit :: proc(chartOptions: ^xatlasChartOptions) ---
	xatlasPackOptionsInit :: proc(packOptions: ^xatlasPackOptions) ---
}
