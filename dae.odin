package ozone

// Collada (.dae) import, on Odin's XML parser. Reads what an unwrapper needs:
// the geometries of the visual scene (triangles, polylist, polygons), their
// node transforms (matrix, translate, rotate, scale, nested nodes and
// instance_node), positions, normals and the first texture-coordinate set,
// and the file's up axis (converted to Y up).

import "core:encoding/xml"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:strconv"
import "core:strings"

@(private = "file")
Dae :: struct {
	doc:   ^xml.Document,
	by_id: map[string]xml.Element_ID,
	b:     ^Builder,
	has_uv, normals_ok, any: bool,
	depth: int,
	poly_count: i32, // polygons read so far (Mesh.face_poly)
	mat_index: map[string]i32, // material id -> index into Mesh.images (Mesh.face_material)
	mat_ids:   [dynamic]string,
}

@(private = "file")
dae_text :: proc(d: ^Dae, id: xml.Element_ID) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for v in d.doc.elements[id].value {
		if s, is_text := v.(string); is_text do strings.write_string(&sb, s)
	}
	return strings.to_string(sb)
}

@(private = "file")
dae_floats :: proc(text: string) -> []f64 {
	out := make([dynamic]f64, context.temp_allocator)
	rest := text
	for f in strings.fields_iterator(&rest) {
		v, _ := strconv.parse_f64(f)
		append(&out, v)
	}
	return out[:]
}

@(private = "file")
dae_ints :: proc(text: string) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	rest := text
	for f in strings.fields_iterator(&rest) {
		v, _ := strconv.parse_int(f)
		append(&out, v)
	}
	return out[:]
}

@(private = "file")
attr :: proc(d: ^Dae, id: xml.Element_ID, key: string) -> string {
	v, _ := xml.find_attribute_val_by_key(d.doc, id, key)
	return v
}

// Children of an element with the given name.
@(private = "file")
children :: proc(d: ^Dae, id: xml.Element_ID, ident: string = "") -> []xml.Element_ID {
	out := make([dynamic]xml.Element_ID, context.temp_allocator)
	for v in d.doc.elements[id].value {
		if c, is_el := v.(xml.Element_ID); is_el && d.doc.elements[c].kind == .Element {
			if ident == "" || d.doc.elements[c].ident == ident do append(&out, c)
		}
	}
	return out[:]
}

@(private = "file")
lookup :: proc(d: ^Dae, url: string) -> (xml.Element_ID, bool) {
	return d.by_id[strings.trim_prefix(url, "#")]
}

// A <source>: its float array and stride (from the accessor).
@(private = "file")
Source :: struct { data: []f64, stride: int }

@(private = "file")
read_source :: proc(d: ^Dae, url: string) -> (s: Source, ok: bool) {
	id, found := lookup(d, url)
	if !found do return
	arr := children(d, id, "float_array")
	if len(arr) == 0 do return
	s.data = dae_floats(dae_text(d, arr[0]))
	s.stride = 3
	for tc in children(d, id, "technique_common") do for acc in children(d, tc, "accessor") {
		if st := attr(d, acc, "stride"); st != "" do s.stride, _ = strconv.parse_int(st)
	}
	if s.stride <= 0 do s.stride = 1
	return s, true
}

@(private = "file")
add_geometry :: proc(d: ^Dae, geom: xml.Element_ID, world: matrix[4, 4]f64, bound: map[string]string = nil, node_name := "") {
	// One object per geometry instance (for the export).
	obj := i32(len(d.b.mesh.objects))
	gname := attr(d, geom, "name") != "" ? attr(d, geom, "name") : attr(d, geom, "id")
	wf: matrix[4, 4]f32
	for r in 0 ..< 4 do for k in 0 ..< 4 do wf[r, k] = f32(world[r, k])
	append(&d.b.mesh.objects, Mesh_Object{name = strings.clone(node_name != "" ? node_name : gname), group = strings.clone(gname), world = wf})
	normal_m := linalg.transpose(linalg.inverse(linalg.matrix3_from_matrix4(world)))
	flip := linalg.determinant(world) < 0
	for mesh in children(d, geom, "mesh") {
		// <vertices>: POSITION (and possibly per-vertex NORMAL / TEXCOORD).
		vert_pos, vert_nrm, vert_uv: Source
		has_vnrm, has_vuv := false, false
		for vs in children(d, mesh, "vertices") do for in_ in children(d, vs, "input") {
			switch attr(d, in_, "semantic") {
			case "POSITION": vert_pos, _ = read_source(d, attr(d, in_, "source"))
			case "NORMAL":   vert_nrm, has_vnrm = read_source(d, attr(d, in_, "source"))
			case "TEXCOORD": vert_uv, has_vuv = read_source(d, attr(d, in_, "source"))
			}
		}
		for prim in children(d, mesh) {
			kind := d.doc.elements[prim].ident
			if kind != "triangles" && kind != "polylist" && kind != "polygons" do continue
			// Inputs and their offsets into the index stream.
			v_off, n_off, t_off, t_set := -1, -1, -1, max(int)
			nrm, uv: Source
			stride := 1
			for in_ in children(d, prim, "input") {
				off, _ := strconv.parse_int(attr(d, in_, "offset"))
				stride = max(stride, off + 1)
				switch attr(d, in_, "semantic") {
				case "VERTEX": v_off = off
				case "NORMAL": n_off = off; nrm, _ = read_source(d, attr(d, in_, "source"))
				case "TEXCOORD":
					set, _ := strconv.parse_int(attr(d, in_, "set"))
					if set < t_set { t_set = set; t_off = off; uv, _ = read_source(d, attr(d, in_, "source")) }
				}
			}
			if v_off < 0 || len(vert_pos.data) == 0 do continue
			// The primitive's material: its symbol, bound to a material by the
			// instance (bind_material), or the material's own id.
			mat := i32(-1)
			if sym := attr(d, prim, "material"); sym != "" {
				id := bound[sym] or_else sym
				id = strings.trim_prefix(id, "#")
				found: bool
				if mat, found = d.mat_index[id]; !found {
					mat = i32(len(d.mat_ids))
					d.mat_index[id] = mat
					append(&d.mat_ids, id)
				}
			}
			// Polygons as index lists of corners (each corner = `stride` ints).
			polys := make([dynamic][]int, context.temp_allocator)
			switch kind {
			case "triangles":
				for p in children(d, prim, "p") {
					idx := dae_ints(dae_text(d, p))
					for i := 0; i + 3 * stride <= len(idx); i += 3 * stride do append(&polys, idx[i:i + 3 * stride])
				}
			case "polylist":
				counts: []int
				for vc in children(d, prim, "vcount") do counts = dae_ints(dae_text(d, vc))
				for p in children(d, prim, "p") {
					idx := dae_ints(dae_text(d, p))
					at := 0
					for n in counts {
						if at + n * stride > len(idx) do break
						append(&polys, idx[at:at + n * stride])
						at += n * stride
					}
				}
			case "polygons":
				for p in children(d, prim, "p") do append(&polys, dae_ints(dae_text(d, p)))
			}
			if t_off < 0 && !has_vuv do d.has_uv = false
			if n_off < 0 && !has_vnrm do d.normals_ok = false
			get :: proc(s: Source, i, n: int) -> (out: [3]f64) {
				for k in 0 ..< n do if i * s.stride + k < len(s.data) do out[k] = s.data[i * s.stride + k]
				return
			}
			for poly in polys {
				nc := len(poly) / stride
				d.poly_count += 1 // the polygon these triangles come from (Mesh.face_poly)
				for k in 1 ..< nc - 1 {
					append(&d.b.mesh.face_poly, d.poly_count)
					append(&d.b.mesh.face_material, mat)
					append(&d.b.mesh.face_mat, mat)
					append(&d.b.mesh.face_object, obj)
					order := flip ? [3]int{0, k + 1, k} : [3]int{0, k, k + 1}
					for o in order {
						corner := poly[o * stride:][:stride]
						vi := corner[v_off]
						p := get(vert_pos, vi, 3)
						wp := world * [4]f64{p.x, p.y, p.z, 1}
						append(&d.b.mesh.indices, builder_add(d.b, {f32(wp.x), f32(wp.y), f32(wp.z)}))
						n: [3]f64
						if n_off >= 0 do n = get(nrm, corner[n_off], 3)
						else if has_vnrm do n = get(vert_nrm, vi, 3)
						n = linalg.normalize0(normal_m * n)
						append(&d.b.mesh.normals, [3]f32{f32(n.x), f32(n.y), f32(n.z)})
						t: [3]f64
						if t_off >= 0 do t = get(uv, corner[t_off], 2)
						else if has_vuv do t = get(vert_uv, vi, 2)
						append(&d.b.mesh.uvs, [2]f32{f32(t.x), f32(t.y)})
					}
				}
			}
			d.any = true
		}
	}
}

// Local transform of a <node>: its transform elements multiplied in order.
@(private = "file")
node_transform :: proc(d: ^Dae, node: xml.Element_ID) -> matrix[4, 4]f64 {
	m := linalg.MATRIX4F64_IDENTITY
	for c in children(d, node) {
		v := dae_floats(dae_text(d, c))
		switch d.doc.elements[c].ident {
		case "matrix":
			if len(v) >= 16 {
				t: matrix[4, 4]f64
				for r in 0 ..< 4 do for k in 0 ..< 4 do t[r, k] = v[4 * r + k] // row-major in the file
				m = m * t
			}
		case "translate": if len(v) >= 3 do m = m * linalg.matrix4_translate([3]f64{v[0], v[1], v[2]})
		case "scale":     if len(v) >= 3 do m = m * linalg.matrix4_scale([3]f64{v[0], v[1], v[2]})
		case "rotate":
			if len(v) >= 4 do m = m * linalg.matrix4_rotate(math.to_radians(v[3]), linalg.normalize0([3]f64{v[0], v[1], v[2]}))
		}
	}
	return m
}

@(private = "file")
add_node :: proc(d: ^Dae, node: xml.Element_ID, parent: matrix[4, 4]f64) {
	if d.depth > 64 do return
	d.depth += 1
	defer d.depth -= 1
	world := parent * node_transform(d, node)
	for ig in children(d, node, "instance_geometry") {
		// bind_material: material symbols of the geometry -> material ids.
		bound := make(map[string]string, 8, context.temp_allocator)
		for bm in children(d, ig, "bind_material") do for tc in children(d, bm, "technique_common") do for im in children(d, tc, "instance_material") {
			bound[attr(d, im, "symbol")] = attr(d, im, "target")
		}
		name := attr(d, node, "name") != "" ? attr(d, node, "name") : attr(d, node, "id")
		if g, ok := lookup(d, attr(d, ig, "url")); ok do add_geometry(d, g, world, bound, name)
	}
	for inode in children(d, node, "instance_node") {
		if n, ok := lookup(d, attr(d, inode, "url")); ok do add_node(d, n, world)
	}
	for child in children(d, node, "node") do add_node(d, child, world)
}

load_dae :: proc(path: string) -> (m: Mesh, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil { mesh_load_error = "cannot read the file"; return }
	defer delete(data)
	doc, xerr := xml.parse_bytes(data, allocator = context.temp_allocator)
	if xerr != nil { mesh_load_error = fmt.tprintf("Collada: XML error (%v)", xerr); return }
	b: Builder
	defer delete(b.index)
	d := Dae{doc = doc, by_id = make(map[string]xml.Element_ID, 256, context.temp_allocator), b = &b, has_uv = true, normals_ok = true}
	d.mat_index = make(map[string]i32, 16, context.temp_allocator)
	d.mat_ids = make([dynamic]string, context.temp_allocator)
	for el, i in doc.elements {
		for a in el.attribs do if a.key == "id" do d.by_id[a.val] = xml.Element_ID(i)
	}
	root := xml.Element_ID(0)
	// Up axis: Z_UP (common from 3ds Max / Blender) and X_UP become Y up.
	base := linalg.MATRIX4F64_IDENTITY
	for asset in children(&d, root, "asset") do for ua in children(&d, asset, "up_axis") {
		switch strings.trim_space(dae_text(&d, ua)) {
		case "Z_UP": base = matrix[4, 4]f64{1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1} // (x, y, z) -> (x, z, -y)
		case "X_UP": base = matrix[4, 4]f64{0, -1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1} // (x, y, z) -> (-y, x, z)
		}
	}
	// The visual scene the file points at; else every geometry as it is.
	scene_found := false
	for sc in children(&d, root, "scene") do for ivs in children(&d, sc, "instance_visual_scene") {
		if vs, ok2 := lookup(&d, attr(&d, ivs, "url")); ok2 {
			for n in children(&d, vs, "node") do add_node(&d, n, base)
			scene_found = true
		}
	}
	if !scene_found {
		for lib in children(&d, root, "library_geometries") do for g in children(&d, lib, "geometry") do add_geometry(&d, g, base)
	}
	if !d.any { mesh_load_error = "Collada: no triangles, polylists or polygons found"; return }
	// Base colour textures (Texture edges, Parts).
	any_tex := false
	for id in d.mat_ids {
		tex := material_texture(&d, id)
		mname := id
		if el, has := d.by_id[id]; has && attr(&d, el, "name") != "" do mname = attr(&d, el, "name")
		tex_path, _ := texture_path_near_model(path, tex)
		append(&b.mesh.materials, Mesh_Material{name = strings.clone(mname), color = 1, texture = tex_path})
		img := image_near_model(path, tex)
		if img.w > 0 do any_tex = true
		append(&b.mesh.images, img)
	}
	if any_tex {
		for &fm in b.mesh.face_material do if fm >= 0 && b.mesh.images[fm].w == 0 do fm = -1
	} else {
		for &img in b.mesh.images do material_image_destroy(&img)
		clear(&b.mesh.images)
		clear(&b.mesh.face_material)
	}
	if !d.has_uv do clear(&b.mesh.uvs)
	if !d.normals_ok do clear(&b.mesh.normals)
	return b.mesh, true
}

// The file of a material's diffuse texture: material -> instance_effect ->
// effect -> <diffuse><texture texture="..."> -> (Collada 1.4) a sampler2D
// newparam -> a surface newparam -> <init_from> image id, or the image id
// directly -> <image><init_from> path (1.5: <init_from><ref>). "" if none.
@(private = "file")
material_texture :: proc(d: ^Dae, material_id: string) -> string {
	mat, ok := d.by_id[material_id]
	if !ok do return ""
	effect: xml.Element_ID
	found := false
	for ie in children(d, mat, "instance_effect") do effect, found = lookup(d, attr(d, ie, "url"))
	if !found do return ""
	// The first <texture> under a <diffuse>.
	find_el :: proc(d: ^Dae, id: xml.Element_ID, ident: string, depth := 0) -> (xml.Element_ID, bool) {
		if depth > 16 do return 0, false
		for c in children(d, id) {
			if d.doc.elements[c].ident == ident do return c, true
			if r, ok := find_el(d, c, ident, depth + 1); ok do return r, true
		}
		return 0, false
	}
	diffuse, has_d := find_el(d, effect, "diffuse")
	if !has_d do return ""
	tex, has_t := find_el(d, diffuse, "texture")
	if !has_t do return ""
	name := attr(d, tex, "texture")
	// newparam with this sid inside the effect.
	by_sid :: proc(d: ^Dae, id: xml.Element_ID, sid: string, depth := 0) -> (xml.Element_ID, bool) {
		if depth > 16 do return 0, false
		for c in children(d, id) {
			if d.doc.elements[c].ident == "newparam" && attr(d, c, "sid") == sid do return c, true
			if r, ok := by_sid(d, c, sid, depth + 1); ok do return r, true
		}
		return 0, false
	}
	for _ in 0 ..< 4 {
		if img, is_id := d.by_id[name]; is_id && d.doc.elements[img].ident == "image" do return image_file(d, img)
		np, has_np := by_sid(d, effect, name)
		if !has_np do return ""
		next := ""
		if s, ok2 := find_el(d, np, "source"); ok2 do next = strings.trim_space(dae_text(d, s))                   // sampler2D -> surface sid
		else if ii, ok3 := find_el(d, np, "instance_image"); ok3 do next = strings.trim_prefix(attr(d, ii, "url"), "#") // 1.5 sampler
		else if f, ok4 := find_el(d, np, "init_from"); ok4 do next = strings.trim_space(dae_text(d, f))         // surface -> image id
		if next == "" do return ""
		name = next
	}
	return ""
}

@(private = "file")
image_file :: proc(d: ^Dae, img: xml.Element_ID) -> string {
	for f in children(d, img, "init_from") {
		if refs := children(d, f, "ref"); len(refs) > 0 do return strings.trim_space(dae_text(d, refs[0]))
		return strings.trim_space(dae_text(d, f))
	}
	return ""
}