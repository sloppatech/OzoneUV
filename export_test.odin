package ozone

// Selftest for the export of objects, materials, the lightmap UV set,
// compacted UVs and leaving stacked copies out (exportmeta.odin).

import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Two separate, identical cubes: object "A" (material "red") as it is, object
// "B" (material "blue") with a transform that moves, turns and mirrors it.
@(private = "file")
two_cubes :: proc() -> Mesh {
	c := make_test_cube(2)
	defer mesh_destroy(&c)
	b: Builder
	defer delete(b.index)
	world := linalg.matrix4_translate([3]f32{5, 1, 0}) * linalg.matrix4_rotate(f32(0.7), [3]f32{0, 1, 0}) * linalg.matrix4_scale([3]f32{-1, 1, 1})
	for o in 0 ..< 2 {
		w := o == 0 ? linalg.MATRIX4F32_IDENTITY : world
		order := o == 0 ? [3]int{0, 1, 2} : [3]int{0, 2, 1} // mirrored: winding turned, as the loaders do
		for t in 0 ..< triangle_count(c) {
			for k in order {
				p := c.positions[c.indices[3 * t + k]]
				q := w * [4]f32{p.x, p.y, p.z, 1}
				append(&b.mesh.indices, builder_add(&b, q.xyz))
				append(&b.mesh.normals, linalg.normalize0(linalg.transpose(linalg.inverse(linalg.matrix3_from_matrix4(w))) * c.normals[3 * t + k]))
			}
			append(&b.mesh.face_object, i32(o))
			append(&b.mesh.face_mat, i32(o))
		}
	}
	append(&b.mesh.objects, Mesh_Object{name = strings.clone("A"), group = strings.clone("A_mesh"), world = linalg.MATRIX4F32_IDENTITY})
	append(&b.mesh.objects, Mesh_Object{name = strings.clone("B"), group = strings.clone("B_mesh"), world = world})
	append(&b.mesh.materials, Mesh_Material{name = strings.clone("red"), color = {1, 0, 0, 1}})
	append(&b.mesh.materials, Mesh_Material{name = strings.clone("blue"), color = {0, 0, 1, 1}})
	return b.mesh
}

export_meta_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("export: objects, materials, lightmap UVs, stacked copies")
	m := two_cubes()
	defer mesh_destroy(&m)
	nf := triangle_count(m)
	p := DEFAULT_UNWRAP
	p.resolution = 512
	p.stack = true // the cubes are identical: B stacks on A (exactly on it)
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	if err != "" { check(failures, false, "unwrap: %s", err); return }
	dir := os.temp_directory(context.temp_allocator) or_else "."

	// Objects and materials survive every format; positions come back in
	// world space (glTF and FBX through the kept, mirroring node transform).
	for ext in ([]string{".obj", ".glb", ".gltf", ".fbx"}) {
		path, _ := filepath.join({dir, strings.concatenate({"ozone_export_meta", ext}, context.temp_allocator)}, context.temp_allocator)
		saved := save_mesh(path, m, r.uvs, r.uv_index)
		m2, loaded := mesh_load(path)
		defer mesh_destroy(&m2)
		os.remove(path)
		if ext == ".obj" do os.remove(strings.concatenate({strings.trim_suffix(path, ".obj"), ".mtl"}, context.temp_allocator))
		same := saved && loaded && triangle_count(m2) == nf && len(m2.face_object) == nf && len(m2.face_mat) == nf && len(m2.objects) == 2
		names_ok, mats_ok := false, false
		worst_pos, worst_uv: f32
		if same {
			names_ok = (m2.objects[0].name == "A" || m2.objects[0].group == "A") && (m2.objects[1].name == "B" || m2.objects[1].group == "B")
			mats_ok = true
			for f in 0 ..< nf {
				mt := m2.face_mat[f]
				if m2.face_object[f] != m.face_object[f] || mt < 0 || int(mt) >= len(m2.materials) || m2.materials[mt].name != m.materials[m.face_mat[f]].name { mats_ok = false; break }
			}
			for c in 0 ..< len(m.indices) {
				worst_pos = max(worst_pos, linalg.length(m2.positions[m2.indices[c]] - m.positions[m.indices[c]]))
				if len(m2.uvs) == len(m2.indices) do worst_uv = max(worst_uv, linalg.length(m2.uvs[c] - r.uvs[r.uv_index[c]]))
			}
		}
		check(failures, same && names_ok && mats_ok && worst_pos < 1e-4 && worst_uv < 1e-5,
			"%s: %d objects (names %v), materials per face %v, max position error %.1e, max UV error %.1e", ext, len(m2.objects), names_ok, mats_ok, worst_pos, worst_uv)
	}

	// Unused UV entries are not written.
	{
		extra := make([][2]f32, len(r.uvs) + 5, context.temp_allocator)
		copy(extra, r.uvs)
		path, _ := filepath.join({dir, "ozone_export_compact.obj"}, context.temp_allocator)
		_ = save_obj(path, m, extra, r.uv_index)
		data, _ := os.read_entire_file(path, context.temp_allocator)
		os.remove(path)
		os.remove(strings.concatenate({strings.trim_suffix(path, ".obj"), ".mtl"}, context.temp_allocator))
		used := make(map[u32]bool, 1024, context.temp_allocator)
		for i in r.uv_index do used[i] = true
		vt := strings.count(string(data), "\nvt ")
		check(failures, vt == len(used), "unused UV entries left out: %d written, %d used (of %d)", vt, len(used), len(extra))
	}

	// Lightmap UVs: no overlaps even though the main set stacks, inside the
	// square; written as TEXCOORD_1 / UV layer 1 / <name>_lightmap.obj.
	{
		lp := lightmap_params(p)
		lm, lerr := unwrap(m, lp)
		defer unwrap_result_destroy(&lm)
		s_main, _ := lightmap_overlaps(m, r, 128)
		s, tx := lightmap_overlaps(m, lm, lp.resolution)
		inside := true
		for uv in lm.uvs do if uv.x < 0 || uv.x > 1 || uv.y < 0 || uv.y > 1 do inside = false
		check(failures, lerr == "" && r.stacked > 0 && s_main > 0 && s == 0 && tx == 0 && inside && lm.stacked == 0,
			"lightmap set: %d charts, %d overlapping samples (main set with %d stacked: %d), %d shared texels at %d with padding %d, inside %v",
			lm.chart_count, s, r.stacked, s_main, tx, lp.resolution, lp.padding, inside)
		opt := Export_Options{lightmap_uvs = lm.uvs, lightmap_index = lm.uv_index}
		obj, _ := filepath.join({dir, "ozone_export_lm.obj"}, context.temp_allocator)
		glb, _ := filepath.join({dir, "ozone_export_lm.gltf"}, context.temp_allocator)
		fbx, _ := filepath.join({dir, "ozone_export_lm.fbx"}, context.temp_allocator)
		ok := save_mesh(obj, m, r.uvs, r.uv_index, opt) && save_mesh(glb, m, r.uvs, r.uv_index, opt) && save_mesh(fbx, m, r.uvs, r.uv_index, opt)
		m3, loaded := mesh_load(lightmap_obj_path(obj))
		defer mesh_destroy(&m3)
		worst: f32 = loaded && len(m3.uvs) == len(m.indices) ? 0 : 1
		if worst == 0 do for c in 0 ..< len(m.indices) do worst = max(worst, linalg.length(m3.uvs[c] - lm.uvs[lm.uv_index[c]]))
		gltf_data, _ := os.read_entire_file(glb, context.temp_allocator)
		fbx_data, _ := os.read_entire_file(fbx, context.temp_allocator)
		has1 := strings.contains(string(gltf_data), `"TEXCOORD_1"`)
		layer1 := strings.contains(string(fbx_data), "Lightmap")
		for f in ([]string{obj, lightmap_obj_path(obj), glb, fbx, strings.concatenate({strings.trim_suffix(obj, ".obj"), ".mtl"}, context.temp_allocator)}) do os.remove(f)
		check(failures, ok && worst < 1e-5 && has1 && layer1, "written: OBJ companion UV error %.1e, glTF TEXCOORD_1 %v, FBX UV layer \"Lightmap\" %v", worst, has1, layer1)
	}

	// Stacked copies left out: only the originals are written.
	{
		copies := 0
		for d in r.face_stacked do if d do copies += 1
		path, _ := filepath.join({dir, "ozone_export_drop.glb"}, context.temp_allocator)
		ok := save_mesh(path, m, r.uvs, r.uv_index, {drop_faces = r.face_stacked})
		m4, loaded := mesh_load(path)
		defer mesh_destroy(&m4)
		os.remove(path)
		check(failures, ok && loaded && copies > 0 && triangle_count(m4) == nf - copies,
			"stacked copies dropped: %d of %d triangles were copies, %d written, %d object(s)", copies, nf, triangle_count(m4), len(m4.objects))
	}
}
