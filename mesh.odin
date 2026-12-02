package ozone

// Triangle meshes: loading (OBJ, glTF/GLB), welding, normals, OBJ export.
//
// One Mesh holds the whole model: every glTF node/primitive is transformed
// into world space and appended, so the atlas covers everything that was in
// the file. Positions are welded (one vertex per distinct position), because
// glTF and many OBJ exporters split vertices at old UV seams, and the
// unwrapper must see the surface as connected to place its own seams.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

Mesh :: struct {
	positions: [dynamic][3]f32, // welded: one per distinct position
	indices:   [dynamic]u32,    // 3 per triangle, into positions
	normals:   [dynamic][3]f32, // per corner (len == len(indices)); hard edges survive
	uvs:       [dynamic][2]f32, // per corner, the file's own UVs; empty if it had none
	face_material: [dynamic]i32,            // per triangle: index into images (-1: none); empty if unknown
	images:        [dynamic]Material_Image, // per material: its base colour texture (empty if it has none)
	face_poly:     [dynamic]i32, // per triangle: the file's polygon it came from (consecutive); empty if all were triangles (quads.odin)
	material_names: [dynamic]string, // per material, where the format names them (OBJ usemtl); may be shorter than images
	// For the export only (exportmeta.odin): the file's objects and materials.
	objects:       [dynamic]Mesh_Object,   // empty if unknown
	face_object:   [dynamic]i32,           // per triangle: index into objects; empty if unknown
	materials:     [dynamic]Mesh_Material, // every material of the file (unlike images, kept without textures)
	face_mat:      [dynamic]i32,           // per triangle: index into materials (-1: none); empty if unknown
	mtllibs:       [dynamic]string,        // OBJ: the mtllib files, as resolved paths
	embedded:      [dynamic][]u8,          // textures embedded in the source (Mesh_Material.embedded), each once
}

mesh_destroy :: proc(m: ^Mesh) {
	mesh_export_info_destroy(m)
	delete(m.positions)
	delete(m.indices)
	delete(m.normals)
	delete(m.uvs)
	delete(m.face_material)
	delete(m.face_poly)
	for n in m.material_names do delete(n)
	delete(m.material_names)
	for &img in m.images do material_image_destroy(&img)
	delete(m.images)
	m^ = {}
}

triangle_count :: proc(m: Mesh) -> int { return len(m.indices) / 3 }

mesh_load_error: string // why the last load failed (static or temp-allocated text)
mesh_load_welded: int   // vertices the last load merged to close cracks (weld_cracks)

mesh_load :: proc(path: string) -> (m: Mesh, ok: bool) {
	ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	switch ext {
	case ".obj":
		m, ok = load_obj(path)
	case ".gltf", ".glb":
		m, ok = load_gltf(path)
	case ".fbx":
		m, ok = load_fbx(path)
	case ".dae":
		m, ok = load_dae(path)
	case ".abc":
		m, ok = load_abc(path)
	case:
		// Everything else goes through a converter plugin (converters.odin):
		// .blend and USD via Blender, or whatever converters.ini adds.
		glb, cerr := convert_to_glb(path)
		if cerr != "" {
			mesh_load_error = fmt.tprintf("%s (OzoneUV reads .obj, .gltf, .glb, .fbx, .dae, .abc itself)", cerr)
			return
		}
		m, ok = load_gltf(glb)
		os.remove(glb)
	}
	if !ok do return
	if triangle_count(m) == 0 {
		mesh_destroy(&m)
		mesh_load_error = "no triangles in the file"
		return {}, false
	}
	mesh_load_welded = weld_cracks(&m) // vertices a hair apart (float noise) join
	if len(m.normals) != len(m.indices) do compute_smooth_normals(&m)
	polygons_finish(&m)
	return m, true
}

// ---------------------------------------------------------------------------
// Welding

// Builds a mesh from unwelded corners: positions per corner are merged when
// they are bitwise equal.
Builder :: struct {
	mesh:  Mesh,
	index: map[[3]f32]u32,
}

builder_add :: proc(b: ^Builder, p: [3]f32) -> u32 {
	key := p
	for &k in key do if k == 0 do k = 0 // -0 and +0 are the same position
	if i, found := b.index[key]; found do return i
	i := u32(len(b.mesh.positions))
	append(&b.mesh.positions, p)
	b.index[key] = i
	return i
}

// ---------------------------------------------------------------------------
// OBJ

@(private = "file")
obj_index :: proc(s: string, count: int) -> (int, bool) {
	if s == "" do return -1, true
	v, ok := strconv.parse_int(s)
	if !ok || v == 0 do return 0, false
	i := v > 0 ? v - 1 : count + v // negative = relative to the end
	if i < 0 || i >= count do return 0, false
	return i, true
}

load_obj :: proc(path: string) -> (m: Mesh, ok: bool) {
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		mesh_load_error = "cannot read the file"
		return
	}
	defer delete(data)

	pos: [dynamic][3]f32
	tex: [dynamic][2]f32
	nrm: [dynamic][3]f32
	defer { delete(pos); delete(tex); delete(nrm) }
	b: Builder
	defer delete(b.index)

	// Each face corner: position, texcoord, normal indices (-1 = absent).
	Corner :: struct { v, t, n: int }
	face: [dynamic]Corner
	defer delete(face)
	all_have_uv, all_have_normal := true, true
	corner_uv: [dynamic][2]f32
	corner_n: [dynamic][3]f32 // zero vector = "compute it"
	corner_v: [dynamic]int
	defer { delete(corner_uv); delete(corner_n); delete(corner_v) }
	// Materials: "usemtl" per face, base colour textures from the "mtllib" files.
	mat_names := make(map[string]i32)
	defer { for k in mat_names do delete(k); delete(mat_names) }
	mtl_files: [dynamic]string
	defer { for f in mtl_files do delete(f); delete(mtl_files) }
	tri_mat: [dynamic]i32
	poly_count: i32 // the polygon being added (Mesh.face_poly)
	defer delete(tri_mat)
	current_mat: i32 = -1
	// Objects ("o") and groups ("g") for the export: one Mesh_Object per pair.
	obj_ids := make(map[[2]string]i32)
	defer { for k in obj_ids { delete(k[0]); delete(k[1]) }; delete(obj_ids) }
	cur_o, cur_g := "", ""
	defer { delete(cur_o); delete(cur_g) }
	cur_obj: i32 = -1

	text := string(data)
	line_no := 0
	for line_raw in strings.split_lines_iterator(&text) {
		line_no += 1
		line := strings.trim_space(line_raw)
		if len(line) < 2 || line[0] == '#' do continue
		// Split without allocating (a face with more than 64 corners is cut short).
		field_buf: [64]string
		nf := 0
		rest := line
		for f in strings.fields_iterator(&rest) {
			if nf < len(field_buf) { field_buf[nf] = f; nf += 1 }
		}
		fields := field_buf[:nf]
		switch fields[0] {
		case "v":
			if len(fields) < 4 do continue
			p: [3]f32
			for k in 0 ..< 3 do p[k], _ = strconv.parse_f32(fields[1 + k])
			append(&pos, p)
		case "vt":
			if len(fields) < 3 do continue
			t: [2]f32
			for k in 0 ..< 2 do t[k], _ = strconv.parse_f32(fields[1 + k])
			append(&tex, t)
		case "usemtl":
			name := strings.trim_space(line[len("usemtl"):])
			current_mat = obj_material(&mat_names, &b.mesh, name)
		case "mtllib":
			append(&mtl_files, strings.clone(strings.trim_space(line[len("mtllib"):])))
		case "o", "g":
			name := strings.trim_space(line[1:])
			if fields[0] == "o" { delete(cur_o); cur_o = strings.clone(name) }
			else { delete(cur_g); cur_g = strings.clone(name) }
			cur_obj = -1 // looked up at the next face
		case "vn":
			if len(fields) < 4 do continue
			n: [3]f32
			for k in 0 ..< 3 do n[k], _ = strconv.parse_f32(fields[1 + k])
			append(&nrm, n)
		case "f":
			clear(&face)
			for f in fields[1:] {
				part_buf: [3]string
				nparts := 0
				f_rest := f
				for p in strings.split_iterator(&f_rest, "/") {
					if nparts < 3 { part_buf[nparts] = p; nparts += 1 }
				}
				parts := part_buf[:nparts]
				c := Corner{-1, -1, -1}
				good: bool
				c.v, good = obj_index(parts[0], len(pos))
				if !good || c.v < 0 {
					mesh_load_error = fmt.tprintf("bad face index on line %d", line_no)
					mesh_destroy(&b.mesh)
					return {}, false
				}
				if len(parts) > 1 do c.t, good = obj_index(parts[1], len(tex))
				if good && len(parts) > 2 do c.n, good = obj_index(parts[2], len(nrm))
				if !good {
					mesh_load_error = fmt.tprintf("bad face index on line %d", line_no)
					mesh_destroy(&b.mesh)
					return {}, false
				}
				append(&face, c)
			}
			if cur_obj < 0 {
				key := [2]string{cur_o, cur_g}
				found: bool
				if cur_obj, found = obj_ids[key]; !found {
					cur_obj = i32(len(b.mesh.objects))
					obj_ids[{strings.clone(cur_o), strings.clone(cur_g)}] = cur_obj
					append(&b.mesh.objects, Mesh_Object{name = strings.clone(cur_o), group = strings.clone(cur_g), world = linalg.MATRIX4F32_IDENTITY})
				}
			}
			// Fan triangulation (fine for the convex polygons OBJ files hold).
			for k in 1 ..< len(face) - 1 {
				append(&b.mesh.face_object, cur_obj)
				append(&tri_mat, current_mat)
				append(&b.mesh.face_poly, poly_count)
				for c in ([3]Corner{face[0], face[k], face[k + 1]}) {
					append(&corner_v, c.v)
					if c.t >= 0 do append(&corner_uv, tex[c.t])
					else { append(&corner_uv, [2]f32{}); all_have_uv = false }
					if c.n >= 0 do append(&corner_n, nrm[c.n])
					else { append(&corner_n, [3]f32{}); all_have_normal = false }
				}
			}
			poly_count += 1
		}
	}

	// OBJ positions are already shared by index; weld them anyway, since some
	// exporters write duplicates at UV seams.
	for v in corner_v do append(&b.mesh.indices, builder_add(&b, pos[v]))
	if all_have_uv do for t in corner_uv do append(&b.mesh.uvs, t)
	if all_have_normal do for n in corner_n do append(&b.mesh.normals, linalg.normalize0(n))
	if len(mat_names) > 0 {
		for t in tri_mat do append(&b.mesh.face_material, t)
		// For the export: the material names (in id order) and every triangle's.
		resize(&b.mesh.materials, len(mat_names))
		for name, id in mat_names do b.mesh.materials[id] = Mesh_Material{name = strings.clone(name), color = 1}
		for t in tri_mat do append(&b.mesh.face_mat, t)
		load_mtl_textures(path, mtl_files[:], mat_names, &b.mesh)
	}
	for f in mtl_files {
		p, _ := filepath.join({filepath.dir(path), f}, context.temp_allocator)
		append(&b.mesh.mtllibs, strings.clone(p))
	}
	return b.mesh, true
}

// Base colour textures ("map_Kd") of the materials the faces use. The file
// name is the last field (options such as -s come before it); it is looked
// for next to the .mtl, then by its bare name.
@(private = "file")
load_mtl_textures :: proc(obj_path: string, files: []string, names: map[string]i32, m: ^Mesh) {
	dir := filepath.dir(obj_path)
	for f in files {
		mtl_path, _ := filepath.join({dir, f}, context.temp_allocator)
		data, err := os.read_entire_file(mtl_path, context.temp_allocator)
		if err != nil do continue
		text := string(data)
		current: i32 = -1
		for line_raw in strings.split_lines_iterator(&text) {
			line := strings.trim_space(line_raw)
			switch {
			case strings.has_prefix(line, "newmtl"):
				current = names[strings.trim_space(line[len("newmtl"):])] or_else -1
			case strings.has_prefix(line, "Kd ") && current >= 0:
				f := strings.fields(line, context.temp_allocator)
				if len(f) >= 4 do for k in 0 ..< 3 do m.materials[current].color[k], _ = strconv.parse_f32(f[1 + k])
			case strings.has_prefix(line, "map_Kd") && current >= 0 && m.images[current].w == 0:
				rest := strings.trim_space(line[len("map_Kd"):])
				fields := strings.fields(rest, context.temp_allocator)
				if len(fields) == 0 do continue
				name := fields[len(fields) - 1]
				if !strings.has_prefix(fields[0], "-") do name = rest // a plain name may contain spaces
				name, _ = strings.replace_all(name, "\\", "/", context.temp_allocator)
				p, _ := filepath.join({dir, name}, context.temp_allocator)
				img := image_from_file(p)
				if img.w == 0 {
					p2, _ := filepath.join({dir, filepath.base(name)}, context.temp_allocator)
					img = image_from_file(p2)
					if img.w > 0 do p = p2
				}
				m.images[current] = img
				delete(m.materials[current].texture)
				m.materials[current].texture = strings.clone(p)
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Normals

// Area-weighted smooth normals, one per corner.
compute_smooth_normals :: proc(m: ^Mesh) {
	acc := make([][3]f32, len(m.positions))
	defer delete(acc)
	for t in 0 ..< triangle_count(m^) {
		a, b, c := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		n := linalg.cross(b - a, c - a) // length = 2 * area
		for k in 0 ..< 3 do acc[m.indices[3 * t + k]] += n
	}
	clear(&m.normals)
	for v in m.indices do append(&m.normals, linalg.normalize0(acc[v]))
}

face_normal :: proc(m: Mesh, t: int) -> [3]f32 {
	a, b, c := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
	return linalg.normalize0(linalg.cross(b - a, c - a))
}

mesh_bounds :: proc(m: Mesh) -> (lo, hi: [3]f32) {
	lo, hi = math.F32_MAX, -math.F32_MAX
	for p in m.positions { lo = linalg.min(lo, p); hi = linalg.max(hi, p) }
	return
}

// ---------------------------------------------------------------------------
// Test meshes (selftest, --make-test)

// A UV sphere-like closed surface: subdivided cube projected onto a sphere.
make_test_sphere :: proc(n: int, radius: f32 = 1) -> Mesh {
	m := make_test_cube(n)
	for &p in m.positions do p = linalg.normalize(p) * radius
	compute_smooth_normals(&m)
	return m
}

// A cube with each face split into n x n quads; shared edges are welded.
make_test_cube :: proc(n: int) -> Mesh {
	b: Builder
	defer delete(b.index)
	axes := [6][3][3]f32{
		{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}, {{-1, 0, 0}, {0, 1, 0}, {0, 0, -1}},
		{{0, 1, 0}, {0, 0, 1}, {1, 0, 0}}, {{0, -1, 0}, {0, 0, 1}, {-1, 0, 0}},
		{{0, 0, 1}, {1, 0, 0}, {0, 1, 0}}, {{0, 0, -1}, {1, 0, 0}, {0, -1, 0}},
	}
	for ax in axes {
		normal, u, v := ax[0], ax[1], ax[2]
		pt :: proc(normal, u, v: [3]f32, i, j, n: int) -> [3]f32 {
			// (2i - n) / n: exactly the negative of the mirrored index, so points
			// shared by two cube faces get identical bits and weld.
			s := f32(2 * i - n) / f32(n)
			t := f32(2 * j - n) / f32(n)
			return normal + u * s + v * t
		}
		for i in 0 ..< n do for j in 0 ..< n {
			p00, p10 := pt(normal, u, v, i, j, n), pt(normal, u, v, i + 1, j, n)
			p01, p11 := pt(normal, u, v, i, j + 1, n), pt(normal, u, v, i + 1, j + 1, n)
			for p in ([6][3]f32{p00, p10, p11, p00, p11, p01}) do append(&b.mesh.indices, builder_add(&b, p))
		}
	}
	// Faces must face outwards: flip any triangle whose normal points inwards.
	for t in 0 ..< len(b.mesh.indices) / 3 {
		i := b.mesh.indices[3 * t:][:3]
		a, bb, c := b.mesh.positions[i[0]], b.mesh.positions[i[1]], b.mesh.positions[i[2]]
		if linalg.dot(linalg.cross(bb - a, c - a), a + bb + c) < 0 do i[1], i[2] = i[2], i[1]
	}
	for t in 0 ..< len(b.mesh.indices) / 3 {
		n := face_normal(b.mesh, t)
		for _ in 0 ..< 3 do append(&b.mesh.normals, n)
	}
	return b.mesh
}

// ---------------------------------------------------------------------------
// Cracks

// Closes cracks: open borders that run along each other, in opposite
// directions, within 1e-5 of the model's size (vertices duplicated with a
// little float noise, so they didn't weld bitwise: a closed sphere then
// looks open). Only such edge pairs are joined: two parts that merely touch
// keep their own vertices. Returns the number of vertices merged away.
weld_cracks :: proc(m: ^Mesh) -> (merged: int) {
	nf := triangle_count(m^)
	nv := len(m.positions)
	if nf == 0 do return
	lo, hi := mesh_bounds(m^)
	tol := 1e-5 * f64(linalg.length(hi - lo))
	if tol <= 0 do return
	// Edge uses; a border edge is used once.
	uses := make(map[[2]u32]int, 3 * nf / 2, context.temp_allocator)
	for c in 0 ..< 3 * nf {
		a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		uses[{min(a, b), max(a, b)}] += 1
	}
	border := make(map[[2]u32]bool, 64, context.temp_allocator) // directed, as the triangle runs
	for c in 0 ..< 3 * nf {
		a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		if uses[{min(a, b), max(a, b)}] == 1 do border[{a, b}] = true
	}
	if len(border) == 0 do return
	// Border vertices in a grid.
	key :: proc(p: [3]f32, tol: f64) -> [3]i64 { return {i64(math.floor(f64(p.x) / tol)), i64(math.floor(f64(p.y) / tol)), i64(math.floor(f64(p.z) / tol))} }
	grid := make(map[[3]i64][dynamic]u32, 2 * len(border), context.temp_allocator)
	on_border := make(map[u32]bool, 2 * len(border), context.temp_allocator)
	for e in border do for v in e do if !(v in on_border) {
		on_border[v] = true
		k := key(m.positions[v], tol)
		if !(k in grid) do grid[k] = make([dynamic]u32, context.temp_allocator)
		append(&grid[k], v)
	}
	near :: proc(m: ^Mesh, grid: ^map[[3]i64][dynamic]u32, v: u32, tol: f64, out: ^[dynamic]u32) {
		clear(out)
		p := m.positions[v]
		k := key(p, tol)
		for dx in -1 ..= 1 do for dy in -1 ..= 1 do for dz in -1 ..= 1 {
			if list, ok := grid[{k.x + i64(dx), k.y + i64(dy), k.z + i64(dz)}]; ok do for w in list {
				if w != v && f64(linalg.length(m.positions[w] - p)) <= tol do append(out, w)
			}
		}
	}
	parent := make([]u32, nv, context.temp_allocator)
	for &p, i in parent do p = u32(i)
	find :: proc(parent: []u32, x: u32) -> u32 { x := x; for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
	na := make([dynamic]u32, context.temp_allocator)
	nb := make([dynamic]u32, context.temp_allocator)
	for e in border {
		a, b := e[0], e[1]
		if f64(linalg.length(m.positions[a] - m.positions[b])) <= 2 * tol do continue // shorter than the tolerance: ambiguous
		near(m, &grid, a, tol, &na)
		near(m, &grid, b, tol, &nb)
		// The partner runs the other way: from near b to near a.
		for c in nb do for d in na {
			partner := [2]u32{c, d}
			if !(partner in border) do continue
			ra, rd := find(parent, a), find(parent, d)
			if ra != rd do parent[max(ra, rd)] = min(ra, rd)
			rb, rc := find(parent, b), find(parent, c)
			if rb != rc do parent[max(rb, rc)] = min(rb, rc)
		}
	}
	// Renumber; a triangle that would lose a corner keeps its vertices (no merge for it).
	for t in 0 ..< nf {
		r0, r1, r2 := find(parent, m.indices[3 * t]), find(parent, m.indices[3 * t + 1]), find(parent, m.indices[3 * t + 2])
		if r0 == r1 || r1 == r2 || r0 == r2 do return 0 // a sliver thinner than the tolerance: leave the mesh as it is
	}
	new_id := make([]i32, nv, context.temp_allocator)
	for &x in new_id do x = -1
	positions := make([dynamic][3]f32, 0, nv)
	for v in 0 ..< nv {
		r := find(parent, u32(v))
		if new_id[r] < 0 { new_id[r] = i32(len(positions)); append(&positions, m.positions[r]) }
		new_id[v] = new_id[r]
	}
	merged = nv - len(positions)
	if merged == 0 { delete(positions); return }
	for &i in m.indices do i = u32(new_id[i])
	delete(m.positions)
	m.positions = positions
	return
}
