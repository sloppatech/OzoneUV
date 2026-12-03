package ozone

// What the export writes besides positions, normals and UVs (export.odin,
// mesh.odin): the source file's objects and materials as the loaders
// recorded them, and the export options (a second UV set for lightmaps,
// leaving stacked copies out). Export_Prep is the part every writer shares:
// the triangles to write in object order, and the UV arrays compacted to the
// entries those triangles use (unused UV entries are not written).

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strings"

// One object of the source file. The mesh is in world space; `world` is the
// transform the loader applied, so writers that keep transforms (glTF, FBX)
// write positions in the object's own space and the transform on its node.
Mesh_Object :: struct {
	name:  string,           // OBJ "o" / glTF node / FBX model / Collada node name ("" if none)
	group: string,           // OBJ "g" group; glTF / FBX / Collada: the mesh or geometry name
	world: matrix[4, 4]f32,  // identity for OBJ
}

Mesh_Material :: struct {
	name:      string,
	color:     [4]f32, // base colour factor (RGBA)
	texture:   string, // base colour texture file: the path found, else as the file wrote it ("" none)
	embedded:  int,    // the texture embedded in the source (glTF / FBX): 1 + index into Mesh.embedded; 0: none
}

mesh_export_info_destroy :: proc(m: ^Mesh) {
	for o in m.objects { delete(o.name); delete(o.group) }
	for mt in m.materials { delete(mt.name); delete(mt.texture) }
	for s in m.mtllibs do delete(s)
	for b in m.embedded do delete(b)
	delete(m.embedded)
	m.embedded = nil
	delete(m.objects); delete(m.face_object); delete(m.materials); delete(m.face_mat); delete(m.mtllibs)
	m.objects, m.face_object, m.materials, m.face_mat, m.mtllibs = nil, nil, nil, nil, nil
}

// Keeps an embedded texture once (materials sharing an image share it);
// returns the value for Mesh_Material.embedded.
mesh_add_embedded :: proc(m: ^Mesh, b: []u8) -> int {
	if len(b) == 0 do return 0
	for e, i in m.embedded do if len(e) == len(b) && (raw_data(e) == raw_data(b) || string(e) == string(b)) do return i + 1
	out := make([]u8, len(b))
	copy(out, b)
	append(&m.embedded, out)
	return len(m.embedded)
}

// The texture file a model names, found as image_near_model looks for it.
// Returns the path found (found = true), else the name as written; owned.
texture_path_near_model :: proc(model_path, name: string) -> (path: string, found: bool) {
	n := name
	n = strings.trim_prefix(n, "file:///")
	n = strings.trim_prefix(n, "file://")
	n, _ = strings.replace_all(n, "%20", " ", context.temp_allocator)
	n, _ = strings.replace_all(n, "\\", "/", context.temp_allocator)
	if n == "" do return "", false
	dir := filepath.dir(model_path)
	base := filepath.base(n)
	tries := [4]string{
		n,
		filepath.join({dir, n}, context.temp_allocator) or_else "",
		filepath.join({dir, base}, context.temp_allocator) or_else "",
		filepath.join({dir, "textures", base}, context.temp_allocator) or_else "",
	}
	for t in tries do if t != "" && os.exists(t) && !os.is_dir(t) do return strings.clone(t), true
	return strings.clone(n), false
}

// `target` as a path relative to the folder `dir` (forward slashes), or as it
// is when no relative path exists (another drive).
relative_to :: proc(dir, target: string, allocator := context.temp_allocator) -> string {
	if target == "" do return ""
	// On Linux and macOS filepath.abs opens the file, so it fails for one not
	// written yet (a texture baked after the model), and on macOS it resolves
	// symlinks (/var -> /private/var). So the target's folder, which exists,
	// is resolved the same way as dir, and the file name added to it.
	lexical_abs :: proc(p: string) -> string {
		if a, err := filepath.abs(p, context.temp_allocator); err == nil do return a
		if filepath.is_abs(p) {
			c, _ := filepath.clean(p, context.temp_allocator)
			return c
		}
		cwd, _ := os.get_working_directory(context.temp_allocator)
		j, _ := filepath.join({cwd, p}, context.temp_allocator)
		return j
	}
	t_dir, t_name := filepath.split(target)
	abs_t, _ := filepath.join({lexical_abs(t_dir == "" ? "." : t_dir), t_name}, context.temp_allocator)
	abs_d := lexical_abs(dir)
	rel, err := filepath.rel(abs_d, abs_t, context.temp_allocator)
	out := err == nil ? rel : target
	s, _ := strings.replace_all(out, "\\", "/", allocator)
	return s
}

// Export options. Defaults write what the unwrap made, nothing more.
Export_Options :: struct {
	lightmap_uvs:   [][2]f32, // a second UV set (UV1 / TEXCOORD_1); nil: none
	lightmap_index: []u32,    // per corner, into lightmap_uvs
	drop_faces:     []bool,   // per triangle: leave it out (stacked copies); nil keeps all
	texture:        string,   // the baked chart texture (texbake.odin): one material with it on every face; "" keeps the file's materials
}

// One object as written: its polygons are prep.polys[first:end].
Export_Object :: struct {
	name:      string,
	group:     string,
	world:     matrix[4, 4]f32,
	first, end: int,
}

Export_Prep :: struct {
	uvs:      [][2]f32, // compacted: only entries the written corners use, in their original order
	uv_index: []u32,    // per corner, into uvs (dropped corners: 0)
	lm_uvs:   [][2]f32, // the same for the lightmap set (nil: none)
	lm_index: []u32,
	polys:    [][2]int, // polygons to write (face ranges, quads.odin), grouped by object
	objects:  []Export_Object,
	face_mat: []i32,    // per triangle: material (-1 none); nil without materials
	materials: []Mesh_Material,
	embedded:  [][]u8,
	keep_vertex: []bool, // per mesh vertex: used by a written corner
	own_materials: bool, // materials made here (the baked texture), not the file's: OBJ writes its own .mtl
}

// Everything is in the temp allocator.
export_prepare :: proc(m: Mesh, uvs: [][2]f32, uv_index: []u32, opt: Export_Options) -> (p: Export_Prep) {
	nf := triangle_count(m)
	keep := make([]bool, nf, context.temp_allocator)
	for f in 0 ..< nf do keep[f] = !(len(opt.drop_faces) == nf && opt.drop_faces[f])
	compact :: proc(keep: []bool, uvs: [][2]f32, index: []u32) -> ([][2]f32, []u32) {
		used := make([]i32, len(uvs), context.temp_allocator)
		for &u in used do u = -1
		for f in 0 ..< len(keep) do if keep[f] do for k in 0 ..< 3 do used[index[3 * f + k]] = 0
		out := make([dynamic][2]f32, 0, len(uvs), context.temp_allocator)
		for &u, i in used do if u == 0 { u = i32(len(out)); append(&out, uvs[i]) }
		idx := make([]u32, len(index), context.temp_allocator)
		for f in 0 ..< len(keep) do if keep[f] do for k in 0 ..< 3 do idx[3 * f + k] = u32(used[index[3 * f + k]])
		return out[:], idx
	}
	p.uvs, p.uv_index = compact(keep, uvs, uv_index)
	has_lm := len(opt.lightmap_index) == len(m.indices) && len(opt.lightmap_uvs) > 0
	if has_lm do p.lm_uvs, p.lm_index = compact(keep, opt.lightmap_uvs, opt.lightmap_index)
	p.keep_vertex = make([]bool, len(m.positions), context.temp_allocator)
	for f in 0 ..< nf do if keep[f] do for k in 0 ..< 3 do p.keep_vertex[m.indices[3 * f + k]] = true

	// Polygons by object (stable: file order within an object).
	has_obj := len(m.face_object) == nf && len(m.objects) > 0
	nobj := has_obj ? len(m.objects) : 1
	buckets := make([][dynamic][2]int, nobj, context.temp_allocator)
	for r in polygon_ranges(m) {
		if !keep[r.x] do continue // a polygon's triangles all belong to one chart
		o := has_obj ? int(m.face_object[r.x]) : 0
		if o < 0 || o >= nobj do o = 0
		if buckets[o] == nil do buckets[o] = make([dynamic][2]int, context.temp_allocator)
		append(&buckets[o], r)
	}
	polys := make([dynamic][2]int, 0, nf, context.temp_allocator)
	objects := make([dynamic]Export_Object, context.temp_allocator)
	for b, o in buckets {
		if len(b) == 0 do continue
		eo := Export_Object{world = linalg.MATRIX4F32_IDENTITY, first = len(polys)}
		if has_obj {
			src := m.objects[o]
			eo.name, eo.group, eo.world = src.name, src.group, src.world
		}
		append(&polys, ..b[:])
		eo.end = len(polys)
		append(&objects, eo)
	}
	p.polys, p.objects = polys[:], objects[:]
	if opt.texture != "" {
		// The baked texture replaces the file's materials: it holds every chart's texture.
		p.face_mat = make([]i32, nf, context.temp_allocator)
		p.materials = make([]Mesh_Material, 1, context.temp_allocator)
		p.materials[0] = {name = "ozoneuv_texture", color = {1, 1, 1, 1}, texture = opt.texture}
		p.own_materials = true
	} else if len(m.face_mat) == nf && len(m.materials) > 0 {
		p.face_mat = m.face_mat[:]
		p.materials = m.materials[:]
		p.embedded = m.embedded[:]
	}
	return
}

// The display name of an object (glTF node, FBX model).
export_object_name :: proc(o: Export_Object, i: int) -> string {
	if o.name != "" do return o.name
	if o.group != "" do return o.group
	return fmt.tprintf("object_%d", i)
}

// The corners of polygon r to write as one face (both UV sets must keep it
// whole), else nil: write its triangles.
export_polygon :: proc(m: Mesh, p: Export_Prep, r: [2]int) -> []int {
	corners, ok := polygon_outline(m, r, p.uv_index)
	if !ok do return nil
	if p.lm_index != nil {
		c2, ok2 := polygon_outline(m, r, p.lm_index)
		if !ok2 || len(c2) != len(corners) do return nil
		for c, i in corners do if c2[i] != c do return nil
	}
	return corners
}

// How an object's transform is kept: positions go through `to_local`,
// normals through `normal_to_local` (then normalised); a mirroring
// transform (det < 0) reverses the winding the loader had turned back.
// ok = false: not invertible; the writer keeps world space.
Object_Frame :: struct {
	to_local:        matrix[4, 4]f32,
	normal_to_local: matrix[3, 3]f32,
	flip:            bool,
	identity:        bool,
}

object_frame :: proc(world: matrix[4, 4]f32) -> (fr: Object_Frame, ok: bool) {
	if world == linalg.MATRIX4F32_IDENTITY do return {to_local = linalg.MATRIX4F32_IDENTITY, normal_to_local = linalg.MATRIX3F32_IDENTITY, identity = true}, true
	m3 := linalg.matrix3_from_matrix4(world)
	det := linalg.determinant(m3)
	scale: f32
	for i in 0 ..< 3 do for j in 0 ..< 3 do scale = max(scale, abs(m3[i, j]))
	if !(abs(det) > 1e-9 * scale * scale * scale) || math.is_nan(det) do return {}, false
	fr.to_local = linalg.inverse(world)
	fr.normal_to_local = linalg.transpose(m3)
	fr.flip = det < 0
	return fr, true
}

// A transform as FBX translation, rotation (Euler XYZ, degrees) and scaling.
// ok = false when it has shear (no exact TRS).
matrix_to_trs :: proc(w: matrix[4, 4]f32) -> (t, r_deg, s: [3]f64, ok: bool) {
	m: matrix[4, 4]f64
	for i in 0 ..< 4 do for j in 0 ..< 4 do m[i, j] = f64(w[i, j])
	t = {m[0, 3], m[1, 3], m[2, 3]}
	col := [3][3]f64{{m[0, 0], m[1, 0], m[2, 0]}, {m[0, 1], m[1, 1], m[2, 1]}, {m[0, 2], m[1, 2], m[2, 2]}}
	for k in 0 ..< 3 do s[k] = linalg.length(col[k])
	if s.x == 0 || s.y == 0 || s.z == 0 do return
	if linalg.dot(linalg.cross(col[0], col[1]), col[2]) < 0 do s.x = -s.x
	rm: matrix[3, 3]f64
	for k in 0 ..< 3 do for j in 0 ..< 3 do rm[j, k] = col[k][j] / s[k]
	// R = Rz * Ry * Rx (FBX's default rotation order, X first).
	sy := clamp(-rm[2, 0], -1, 1)
	ry := math.asin(sy)
	rx, rz: f64
	if abs(sy) < 0.99999 {
		rx = math.atan2(rm[2, 1], rm[2, 2])
		rz = math.atan2(rm[1, 0], rm[0, 0])
	} else {
		rx = math.atan2(-rm[1, 2], rm[1, 1])
		rz = 0
	}
	r_deg = {math.to_degrees(rx), math.to_degrees(ry), math.to_degrees(rz)}
	// Check: put it back together.
	cx, sx := math.cos(rx), math.sin(rx)
	cy, sny := math.cos(ry), math.sin(ry)
	cz, sz := math.cos(rz), math.sin(rz)
	Rx := matrix[3, 3]f64{1, 0, 0, 0, cx, -sx, 0, sx, cx}
	Ry := matrix[3, 3]f64{cy, 0, sny, 0, 1, 0, -sny, 0, cy}
	Rz := matrix[3, 3]f64{cz, -sz, 0, sz, cz, 0, 0, 0, 1}
	back := Rz * Ry * Rx * matrix[3, 3]f64{s.x, 0, 0, 0, s.y, 0, 0, 0, s.z}
	worst: f64
	big := max(abs(s.x), abs(s.y), abs(s.z))
	for k in 0 ..< 3 do for j in 0 ..< 3 do worst = max(worst, abs(back[j, k] - m[j, k]))
	return t, r_deg, s, worst <= 1e-4 * big
}

// ---------------------------------------------------------------------------
// Lightmap UVs (docs/export.md): a second unwrap made for lightmaps. No
// overlaps at all (stacking and hidden-face stacking off), padding in
// lightmap texels, fewer and rounder charts (lower quality), no pack cuts.

LIGHTMAP_RES :: 128
LIGHTMAP_PADDING :: 2

lightmap_params :: proc(p: Unwrap_Params, res := LIGHTMAP_RES, padding := LIGHTMAP_PADDING) -> Unwrap_Params {
	q := p
	q.resolution = clamp(res, 64, 16384)
	q.padding = clamp(max(padding, 2), 2, 64)
	q.stack, q.mirror, q.stack_offset = false, false, false
	if q.hidden == .Stack do q.hidden = .Shrink // shrunk hidden charts still have their own space
	q.quality = min(q.quality, 0.2)
	return q
}

// Overlap check for the selftest: lightmap UV triangles sampled on a grid
// `n` x `n` (sample points at cell centres); returns the samples covered by
// two different charts, and the texels (at `res`) a conservative footprint
// of two different charts shares (0 with padding >= 2 texels).
lightmap_overlaps :: proc(m: Mesh, r: Unwrap_Result, res: int) -> (shared_samples, shared_texels: int) {
	n := 4 * res
	owner := make([]i32, n * n, context.temp_allocator)
	tex_owner := make([]i32, res * res, context.temp_allocator)
	for &o in owner do o = -1
	for &o in tex_owner do o = -1
	shared_s := make([]bool, n * n, context.temp_allocator)
	shared_t := make([]bool, res * res, context.temp_allocator)
	for t in 0 ..< triangle_count(m) {
		ch := r.face_chart[t]
		a, b, c := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
		lo := linalg.min(a, linalg.min(b, c))
		hi := linalg.max(a, linalg.max(b, c))
		// Samples strictly inside.
		area := linalg.cross(b - a, c - a)
		if area != 0 {
			x0, x1 := max(int(lo.x * f32(n)) - 1, 0), min(int(hi.x * f32(n)) + 1, n - 1)
			y0, y1 := max(int(lo.y * f32(n)) - 1, 0), min(int(hi.y * f32(n)) + 1, n - 1)
			for y in y0 ..= y1 do for x in x0 ..= x1 {
				q := [2]f32{(f32(x) + 0.5) / f32(n), (f32(y) + 0.5) / f32(n)}
				w0 := linalg.cross(b - q, c - q) / area
				w1 := linalg.cross(c - q, a - q) / area
				w2 := 1 - w0 - w1
				if w0 <= 1e-6 || w1 <= 1e-6 || w2 <= 1e-6 do continue
				i := y * n + x
				if owner[i] >= 0 && owner[i] != ch do shared_s[i] = true
				owner[i] = ch
			}
		}
		// Texels the triangle's bounding box touches (conservative).
		x0, x1 := max(int(lo.x * f32(res)), 0), min(int(hi.x * f32(res)), res - 1)
		y0, y1 := max(int(lo.y * f32(res)), 0), min(int(hi.y * f32(res)), res - 1)
		for y in y0 ..= y1 do for x in x0 ..= x1 {
			// Only texels the triangle really reaches: distance from the texel's
			// square to the triangle, tested with the corners and centre.
			if !tri_touches_cell(a * f32(res), b * f32(res), c * f32(res), f32(x), f32(y)) do continue
			i := y * res + x
			if tex_owner[i] >= 0 && tex_owner[i] != ch do shared_t[i] = true
			tex_owner[i] = ch
		}
	}
	for s in shared_s do if s do shared_samples += 1
	for s in shared_t do if s do shared_texels += 1
	return
}

// Whether triangle abc (in texel units) overlaps the unit cell at (x, y):
// separating axes of the cell and the triangle's edges.
@(private = "file")
tri_touches_cell :: proc(a, b, c: [2]f32, x, y: f32) -> bool {
	lo := linalg.min(a, linalg.min(b, c))
	hi := linalg.max(a, linalg.max(b, c))
	if hi.x < x || lo.x > x + 1 || hi.y < y || lo.y > y + 1 do return false
	pts := [3][2]f32{a, b, c}
	cell := [4][2]f32{{x, y}, {x + 1, y}, {x + 1, y + 1}, {x, y + 1}}
	for k in 0 ..< 3 {
		e := pts[(k + 1) % 3] - pts[k]
		nrm := [2]f32{-e.y, e.x}
		tri_min, tri_max := max(f32), -max(f32)
		for q in pts { d := linalg.dot(nrm, q); tri_min = min(tri_min, d); tri_max = max(tri_max, d) }
		cmin, cmax := max(f32), -max(f32)
		for q in cell { d := linalg.dot(nrm, q); cmin = min(cmin, d); cmax = max(cmax, d) }
		if cmax < tri_min || cmin > tri_max do return false
	}
	return true
}

// --describe FILE: what a model file holds as OzoneUV reads it (objects,
// materials, UV sets), to check export round trips.
describe_model :: proc(path: string) -> int {
	m, ok := mesh_load(path)
	if !ok { fmt.eprintf("%s: %s\n", path, mesh_load_error); return 1 }
	defer mesh_destroy(&m)
	fmt.printfln("%s: %d vertices, %d triangles, UVs %v", filepath.base(path), len(m.positions), triangle_count(m), len(m.uvs) == len(m.indices))
	tris := make([]int, len(m.objects), context.temp_allocator)
	for o in m.face_object do if o >= 0 && int(o) < len(tris) do tris[o] += 1
	fmt.printfln("objects: %d", len(m.objects))
	for o, i in m.objects {
		t, r, s, trs := matrix_to_trs(o.world)
		fmt.printfln("  %q / %q: %d triangles, T %.3g R %.3g S %.3g%s", o.name, o.group, tris[i], t, r, s, trs ? "" : " (shear)")
	}
	used := make([]int, len(m.materials), context.temp_allocator)
	for mt in m.face_mat do if mt >= 0 && int(mt) < len(used) do used[mt] += 1
	fmt.printfln("materials: %d", len(m.materials))
	for mt, i in m.materials do fmt.printfln("  %q: %d triangles, colour %.3g, texture %q%s", mt.name, used[i], mt.color, mt.texture, mt.embedded > 0 ? fmt.tprintf(" (embedded, %d bytes)", len(m.embedded[mt.embedded - 1])) : "")
	if len(m.mtllibs) > 0 do fmt.printfln("mtllib: %v", m.mtllibs[:])
	return 0
}
