package ozone

// FBX import through ufbx (third_party/ufbx, MIT) and OzoneUV's C shim
// (native/ozone_fbx.c), both in lib/ufbx.lib (see build_deps.bat). The shim
// returns world-space triangle corners with normals and the first UV set,
// converted to Y up; here they are welded into a Mesh like every other format.

import "core:fmt"
import "core:strings"

when ODIN_OS == .Windows {
	foreign import ufbx_lib "lib/ufbx.lib"
}

@(private = "file")
Fbx_Mesh :: struct {
	positions:   [^]f32,
	normals:     [^]f32,
	uvs:         [^]f32,
	face_ids:    [^]u32, // per triangle: the file's polygon
	corners:     u32,
	has_uvs:     i32,
	has_normals: i32,
	error:       [512]u8,
}

@(private = "file", default_calling_convention = "c")
foreign ufbx_lib {
	ozone_fbx_load :: proc(path: cstring, out: ^Fbx_Mesh) -> i32 ---
	ozone_fbx_free :: proc(m: ^Fbx_Mesh) ---
}

load_fbx :: proc(path: string) -> (m: Mesh, ok: bool) {
	fm: Fbx_Mesh
	if ozone_fbx_load(strings.clone_to_cstring(path, context.temp_allocator), &fm) == 0 {
		mesh_load_error = fmt.tprintf("FBX: %s", strings.trim_right_null(string(fm.error[:])))
		return
	}
	defer ozone_fbx_free(&fm)
	b: Builder
	defer delete(b.index)
	for c in 0 ..< int(fm.corners) {
		p := [3]f32{fm.positions[3 * c], fm.positions[3 * c + 1], fm.positions[3 * c + 2]}
		append(&b.mesh.indices, builder_add(&b, p))
		append(&b.mesh.normals, [3]f32{fm.normals[3 * c], fm.normals[3 * c + 1], fm.normals[3 * c + 2]})
		if fm.has_uvs != 0 do append(&b.mesh.uvs, [2]f32{fm.uvs[2 * c], fm.uvs[2 * c + 1]})
	}
	for t in 0 ..< int(fm.corners) / 3 do append(&b.mesh.face_poly, i32(fm.face_ids[t]))
	return b.mesh, true
}
