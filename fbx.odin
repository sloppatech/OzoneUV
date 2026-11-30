package ozone

// FBX import through ufbx (third_party/ufbx, MIT) and OzoneUV's C shim
// (native/ozone_fbx.c), both in lib/ufbx.lib (see build_deps.bat). The shim
// returns world-space triangle corners with normals and the first UV set,
// converted to Y up; here they are welded into a Mesh like every other format.

import "core:fmt"
import "core:math/linalg"
import "core:strings"

when ODIN_OS == .Windows {
	foreign import ufbx_lib "lib/ufbx.lib"
} else {
	foreign import ufbx_lib {"lib/ufbx.a", "system:m"} // built by build_deps.sh
}

@(private = "file")
Fbx_Mesh :: struct {
	positions:   [^]f32,
	normals:     [^]f32,
	uvs:         [^]f32,
	face_ids:    [^]u32, // per triangle: the file's polygon
	face_material: [^]i32, // per triangle: material (-1: none)
	corners:     u32,
	material_count: u32,
	tex_file:     [^]cstring, // per material: base colour texture file (resolved), or nil
	tex_relative: [^]cstring, // per material: as written in the file, or nil
	tex_data:     [^][^]u8,   // per material: embedded texture bytes, or nil
	tex_size:     [^]uint,
	has_uvs:     i32,
	has_normals: i32,
	error:       [512]u8,
	face_node:      [^]u32,     // per triangle: index into the mesh nodes
	node_count:     u32,
	node_names:     [^]cstring, // per node (may be nil)
	node_matrix:    [^]f64,     // per node: 12 doubles, 4 columns
	material_names: [^]cstring, // per material (may be nil)
	material_color: [^]f32,     // per material: RGBA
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
	// For the export: the mesh nodes (name, transform) and every material.
	for i in 0 ..< int(fm.node_count) {
		w := linalg.MATRIX4F32_IDENTITY
		for k in 0 ..< 4 do for j in 0 ..< 3 do w[j, k] = f32(fm.node_matrix[12 * i + 3 * k + j])
		name := fm.node_names[i] != nil ? string(fm.node_names[i]) : fmt.tprintf("object_%d", i)
		append(&b.mesh.objects, Mesh_Object{name = strings.clone(name), group = strings.clone(name), world = w})
	}
	for t in 0 ..< int(fm.corners) / 3 do append(&b.mesh.face_object, i32(fm.face_node[t]))
	for i in 0 ..< int(fm.material_count) {
		name := fm.material_names[i] != nil ? string(fm.material_names[i]) : fmt.tprintf("material_%d", i)
		em := Mesh_Material{name = strings.clone(name)}
		for k in 0 ..< 4 do em.color[k] = fm.material_color[4 * i + k]
		if fm.tex_data[i] != nil && fm.tex_size[i] > 0 do em.embedded = mesh_add_embedded(&b.mesh, fm.tex_data[i][:fm.tex_size[i]])
		found := false
		if fm.tex_relative[i] != nil do em.texture, found = texture_path_near_model(path, string(fm.tex_relative[i]))
		if !found && fm.tex_file[i] != nil {
			delete(em.texture)
			em.texture, _ = texture_path_near_model(path, string(fm.tex_file[i]))
		}
		append(&b.mesh.materials, em)
	}
	if fm.material_count > 0 do for t in 0 ..< int(fm.corners) / 3 do append(&b.mesh.face_mat, fm.face_material[t])
	// Base colour textures (for Texture edges and Parts): embedded in the FBX,
	// or files found by image_near_model (as written, next to the FBX, or in a
	// textures folder there).
	if fm.material_count > 0 {
		any := false
		for i in 0 ..< int(fm.material_count) {
			img: Material_Image
			if fm.tex_data[i] != nil && fm.tex_size[i] > 0 do img = image_from_bytes(fm.tex_data[i][:fm.tex_size[i]])
			if img.w == 0 && fm.tex_file[i] != nil do img = image_near_model(path, string(fm.tex_file[i]))
			if img.w == 0 && fm.tex_relative[i] != nil do img = image_near_model(path, string(fm.tex_relative[i]))
			if img.w > 0 do any = true
			append(&b.mesh.images, img)
		}
		if any {
			for t in 0 ..< int(fm.corners) / 3 {
				mat := fm.face_material[t]
				append(&b.mesh.face_material, mat >= 0 && int(mat) < len(b.mesh.images) && b.mesh.images[mat].w > 0 ? mat : -1)
			}
		} else {
			for &img in b.mesh.images do material_image_destroy(&img)
			clear(&b.mesh.images)
		}
	}
	return b.mesh, true
}
