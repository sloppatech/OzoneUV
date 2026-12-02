package ozone

// Writing the unwrapped mesh: OBJ, glTF 2.0 (.gltf / .glb) and binary FBX
// 7.4 (.fbx). The format follows the file extension.
//
// Every format gets positions, per-corner normals and the new UVs, split
// into the source's objects with their materials (exportmeta.odin):
//   - OBJ: "o" / "g" lines as the source had them, "usemtl" per face, and
//     "mtllib" pointing at the source's .mtl (or a new <name>.mtl with the
//     base colour and texture when the source was not an OBJ). One UV set:
//     a lightmap set goes into <name>_lightmap.obj.
//   - glTF: a node and mesh per object (the node keeps the object's
//     transform), a primitive per material, materials with base colour and
//     base colour texture (file reference, or the embedded image).
//   - FBX: a model and geometry per object (the model keeps the transform
//     as translation / rotation / scaling when it has no shear), materials
//     with diffuse colour and texture; the lightmap set as UV layer 1.
// UV entries no written corner uses are left out.

import "core:encoding/base64"
import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strings"

save_mesh :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32, opt: Export_Options = {}) -> bool {
	switch strings.to_lower(filepath.ext(path), context.temp_allocator) {
	case ".gltf": return save_gltf(path, m, uvs, uv_index, binary = false, opt = opt)
	case ".glb":  return save_gltf(path, m, uvs, uv_index, binary = true, opt = opt)
	case ".fbx":  return save_fbx(path, m, uvs, uv_index, opt)
	case ".abc":  return save_abc(path, m, uvs, uv_index, opt)
	}
	return save_obj(path, m, uvs, uv_index, opt)
}

// The lightmap companion of an OBJ: <stem>_lightmap.obj next to it.
lightmap_obj_path :: proc(path: string) -> string {
	return strings.concatenate({strings.trim_suffix(path, filepath.ext(path)), "_lightmap.obj"}, context.temp_allocator)
}

@(private = "file")
json_str :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for r in s {
		switch r {
		case '"':  strings.write_string(sb, `\"`)
		case '\\': strings.write_string(sb, `\\`)
		case '\n': strings.write_string(sb, `\n`)
		case '\r': strings.write_string(sb, `\r`)
		case '\t': strings.write_string(sb, `\t`)
		case:
			if r < 0x20 do fmt.sbprintf(sb, `\u%04x`, int(r))
			else do strings.write_rune(sb, r)
		}
	}
	strings.write_byte(sb, '"')
}

// "image/png" or "image/jpeg" from the first bytes, "" for anything else.
@(private = "file")
image_mime :: proc(b: []u8) -> string {
	if len(b) >= 8 && b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G' do return "image/png"
	if len(b) >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF do return "image/jpeg"
	return ""
}

// A relative file reference as a URI (spaces and other unsafe bytes escaped).
@(private = "file")
uri_escape :: proc(s: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '-', '_', '.', '~', '/', ':':
			strings.write_byte(&sb, c)
		case:
			fmt.sbprintf(&sb, "%%%02X", c)
		}
	}
	return strings.to_string(sb)
}

// Which texture a material shows ("" none): materials with the same key
// share one image (glTF) or video (FBX).
@(private = "file")
texture_key :: proc(p: Export_Prep, mt: Mesh_Material) -> string {
	if mt.embedded > 0 && mt.embedded <= len(p.embedded) do return fmt.tprintf("embedded %d", mt.embedded)
	return mt.texture
}

// Per object: positions and normals in the object's own space when its
// transform is kept (else world space).
@(private = "file")
local_position :: #force_inline proc(fr: Object_Frame, p: [3]f32) -> [3]f32 {
	if fr.identity do return p
	q := fr.to_local * [4]f32{p.x, p.y, p.z, 1}
	return q.xyz
}

@(private = "file")
local_normal :: #force_inline proc(fr: Object_Frame, n: [3]f32) -> [3]f32 {
	if fr.identity do return n
	return linalg.normalize0(fr.normal_to_local * n)
}

// ---------------------------------------------------------------------------
// glTF 2.0

save_gltf :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32, binary: bool, opt: Export_Options = {}) -> bool {
	p := export_prepare(m, uvs, uv_index, opt)
	out_dir := filepath.dir(path)
	bin := make([dynamic]u8, context.temp_allocator)
	put_f32 :: proc(b: ^[dynamic]u8, v: f32) { x := v; bs := transmute([4]u8)x; append(b, ..bs[:]) }
	put_u32 :: proc(b: ^[dynamic]u8, v: u32) { x := u32le(v); bs := transmute([4]u8)x; append(b, ..bs[:]) }
	align :: proc(b: ^[dynamic]u8) { for len(b) % 4 != 0 do append(b, 0) }
	views := strings.builder_make(context.temp_allocator)
	accs := strings.builder_make(context.temp_allocator)
	nviews, naccs := 0, 0
	add_view :: proc(views: ^strings.Builder, n: ^int, off, length: int, target: int) -> int {
		if n^ > 0 do strings.write_byte(views, ',')
		if target > 0 do fmt.sbprintf(views, `{{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":%d}}`, off, length, target)
		else do fmt.sbprintf(views, `{{"buffer":0,"byteOffset":%d,"byteLength":%d}}`, off, length)
		n^ += 1
		return n^ - 1
	}

	// Images and textures (one per distinct base colour texture).
	images := strings.builder_make(context.temp_allocator)
	nimages := 0
	tex_of := make([]int, len(p.materials), context.temp_allocator)
	image_of := make(map[string]int, 16, context.temp_allocator)
	for mt, i in p.materials {
		tex_of[i] = -1
		key := texture_key(p, mt)
		if key == "" do continue
		if img, seen := image_of[key]; seen { tex_of[i] = img; continue }
		bytes := mt.embedded > 0 ? p.embedded[mt.embedded - 1] : nil
		mime := image_mime(bytes)
		if bytes != nil && mime != "" {
			align(&bin)
			off := len(bin)
			append(&bin, ..bytes)
			v := add_view(&views, &nviews, off, len(bytes), 0)
			if nimages > 0 do strings.write_byte(&images, ',')
			fmt.sbprintf(&images, `{{"bufferView":%d,"mimeType":"%s"}}`, v, mime)
		} else if mt.texture != "" {
			if nimages > 0 do strings.write_byte(&images, ',')
			strings.write_string(&images, `{"uri":`)
			json_str(&images, uri_escape(relative_to(out_dir, mt.texture)))
			strings.write_byte(&images, '}')
		} else do continue
		tex_of[i] = nimages
		image_of[key] = nimages
		nimages += 1
	}

	meshes := strings.builder_make(context.temp_allocator)
	nodes := strings.builder_make(context.temp_allocator)
	Key :: struct { v: u32, n: [3]f32, uv, lm: u32 }
	for o, oi in p.objects {
		fr, ok := object_frame(o.world)
		if !ok do fr = {identity = true}
		// Materials of this object, in id order (none last).
		used := make(map[i32]bool, 8, context.temp_allocator)
		for r in p.polys[o.first:o.end] do used[p.face_mat != nil ? p.face_mat[r.x] : -1] = true
		mats := make([dynamic]i32, context.temp_allocator)
		for k in used do append(&mats, k)
		for i in 1 ..< len(mats) do for j := i; j > 0 && (mats[j - 1] < 0 || (mats[j] >= 0 && mats[j] < mats[j - 1])); j -= 1 do mats[j - 1], mats[j] = mats[j], mats[j - 1]
		if oi > 0 { strings.write_byte(&meshes, ','); strings.write_byte(&nodes, ',') }
		strings.write_string(&meshes, `{"name":`)
		json_str(&meshes, o.group != "" ? o.group : export_object_name(o, oi))
		strings.write_string(&meshes, `,"primitives":[`)
		for mat, mi in mats {
			ids := make(map[Key]u32, 1024, context.temp_allocator)
			verts := make([dynamic]int, context.temp_allocator) // a corner per vertex
			index := make([dynamic]u32, context.temp_allocator)
			for r in p.polys[o.first:o.end] {
				if (p.face_mat != nil ? p.face_mat[r.x] : -1) != mat do continue
				for t in r.x ..< r.y {
					order := fr.flip ? [3]int{0, 2, 1} : [3]int{0, 1, 2}
					for k in order {
						c := 3 * t + k
						key := Key{m.indices[c], m.normals[c], p.uv_index[c], p.lm_index != nil ? p.lm_index[c] : 0}
						id, found := ids[key]
						if !found {
							id = u32(len(verts))
							ids[key] = id
							append(&verts, c)
						}
						append(&index, id)
					}
				}
			}
			n := len(verts)
			lo := [3]f32{max(f32), max(f32), max(f32)}
			hi := -lo
			align(&bin)
			pos_off := len(bin)
			for c in verts {
				q := local_position(fr, m.positions[m.indices[c]])
				for k in 0 ..< 3 { put_f32(&bin, q[k]); lo[k] = min(lo[k], q[k]); hi[k] = max(hi[k], q[k]) }
			}
			nrm_off := len(bin)
			for c in verts { nn := local_normal(fr, m.normals[c]); for k in 0 ..< 3 do put_f32(&bin, nn[k]) }
			uv_off := len(bin)
			for c in verts { t := p.uvs[p.uv_index[c]]; put_f32(&bin, t.x); put_f32(&bin, 1 - t.y) } // glTF's v points down
			lm_off := len(bin)
			if p.lm_index != nil do for c in verts { t := p.lm_uvs[p.lm_index[c]]; put_f32(&bin, t.x); put_f32(&bin, 1 - t.y) }
			idx_off := len(bin)
			for i in index do put_u32(&bin, i)
			vp := add_view(&views, &nviews, pos_off, 12 * n, 34962)
			vn := add_view(&views, &nviews, nrm_off, 12 * n, 34962)
			vt := add_view(&views, &nviews, uv_off, 8 * n, 34962)
			vl := p.lm_index != nil ? add_view(&views, &nviews, lm_off, 8 * n, 34962) : -1
			vi := add_view(&views, &nviews, idx_off, 4 * len(index), 34963)
			if naccs > 0 do strings.write_byte(&accs, ',')
			a0 := naccs
			fmt.sbprintf(&accs, `{{"bufferView":%d,"componentType":5126,"count":%d,"type":"VEC3","min":[%.9g,%.9g,%.9g],"max":[%.9g,%.9g,%.9g]}},`, vp, n, lo.x, lo.y, lo.z, hi.x, hi.y, hi.z)
			fmt.sbprintf(&accs, `{{"bufferView":%d,"componentType":5126,"count":%d,"type":"VEC3"}},`, vn, n)
			fmt.sbprintf(&accs, `{{"bufferView":%d,"componentType":5126,"count":%d,"type":"VEC2"}},`, vt, n)
			if vl >= 0 do fmt.sbprintf(&accs, `{{"bufferView":%d,"componentType":5126,"count":%d,"type":"VEC2"}},`, vl, n)
			fmt.sbprintf(&accs, `{{"bufferView":%d,"componentType":5125,"count":%d,"type":"SCALAR"}}`, vi, len(index))
			naccs += vl >= 0 ? 5 : 4
			if mi > 0 do strings.write_byte(&meshes, ',')
			fmt.sbprintf(&meshes, `{{"attributes":{{"POSITION":%d,"NORMAL":%d,"TEXCOORD_0":%d`, a0, a0 + 1, a0 + 2)
			if vl >= 0 do fmt.sbprintf(&meshes, `,"TEXCOORD_1":%d`, a0 + 3)
			fmt.sbprintf(&meshes, `}},"indices":%d`, vl >= 0 ? a0 + 4 : a0 + 3)
			if mat >= 0 && int(mat) < len(p.materials) do fmt.sbprintf(&meshes, `,"material":%d`, mat)
			strings.write_byte(&meshes, '}')
		}
		strings.write_string(&meshes, "]}")
		strings.write_string(&nodes, `{"name":`)
		json_str(&nodes, export_object_name(o, oi))
		fmt.sbprintf(&nodes, `,"mesh":%d`, oi)
		if !fr.identity {
			w := o.world
			strings.write_string(&nodes, `,"matrix":[`)
			for k in 0 ..< 4 do for j in 0 ..< 4 do fmt.sbprintf(&nodes, "%s%.9g", k + j == 0 ? "" : ",", w[j, k]) // column-major
			strings.write_byte(&nodes, ']')
		}
		strings.write_byte(&nodes, '}')
	}

	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `{"asset":{"version":"2.0","generator":"OzoneUV (UV unwrapper)"},"scene":0,"scenes":[{"nodes":[`)
	for i in 0 ..< len(p.objects) do fmt.sbprintf(&sb, "%s%d", i == 0 ? "" : ",", i)
	strings.write_string(&sb, "]}],\n\"nodes\":[")
	strings.write_string(&sb, strings.to_string(nodes))
	strings.write_string(&sb, "],\n\"meshes\":[")
	strings.write_string(&sb, strings.to_string(meshes))
	strings.write_string(&sb, "]")
	if len(p.materials) > 0 {
		strings.write_string(&sb, ",\n\"materials\":[")
		for mt, i in p.materials {
			if i > 0 do strings.write_byte(&sb, ',')
			strings.write_string(&sb, `{"name":`)
			json_str(&sb, mt.name)
			c := mt.color
			fmt.sbprintf(&sb, `,"pbrMetallicRoughness":{{"baseColorFactor":[%.6g,%.6g,%.6g,%.6g],"metallicFactor":0,"roughnessFactor":1`, c.r, c.g, c.b, c.a)
			if tex_of[i] >= 0 do fmt.sbprintf(&sb, `,"baseColorTexture":{{"index":%d}}`, tex_of[i])
			strings.write_string(&sb, "}}")
		}
		strings.write_string(&sb, "]")
		if nimages > 0 {
			strings.write_string(&sb, ",\n\"textures\":[")
			for i in 0 ..< nimages do fmt.sbprintf(&sb, `%s{{"source":%d}}`, i == 0 ? "" : ",", i)
			strings.write_string(&sb, "],\n\"images\":[")
			strings.write_string(&sb, strings.to_string(images))
			strings.write_string(&sb, "]")
		}
	}
	align(&bin)
	strings.write_string(&sb, ",\n\"accessors\":[")
	strings.write_string(&sb, strings.to_string(accs))
	strings.write_string(&sb, "],\n\"bufferViews\":[")
	strings.write_string(&sb, strings.to_string(views))
	fmt.sbprintf(&sb, "],\n\"buffers\":[{{\"byteLength\":%d", len(bin))
	if !binary do fmt.sbprintf(&sb, `,"uri":"data:application/octet-stream;base64,%s"`, base64.encode(bin[:], allocator = context.temp_allocator))
	strings.write_string(&sb, "}]}")
	json := strings.to_string(sb)
	if !binary do return os.write_entire_file(path, transmute([]u8)json) == nil
	// GLB: header, JSON chunk (padded with spaces), BIN chunk (padded with zeros).
	out := make([dynamic]u8, context.temp_allocator)
	jpad := (4 - len(json) % 4) % 4
	bpad := (4 - len(bin) % 4) % 4
	total := 12 + 8 + len(json) + jpad + 8 + len(bin) + bpad
	put_u32(&out, 0x46546C67)
	put_u32(&out, 2)
	put_u32(&out, u32(total))
	put_u32(&out, u32(len(json) + jpad))
	put_u32(&out, 0x4E4F534A)
	append(&out, ..transmute([]u8)json)
	for _ in 0 ..< jpad do append(&out, ' ')
	put_u32(&out, u32(len(bin) + bpad))
	put_u32(&out, 0x004E4942)
	append(&out, ..bin[:])
	for _ in 0 ..< bpad do append(&out, 0)
	return os.write_entire_file(path, out[:]) == nil
}

// ---------------------------------------------------------------------------
// OBJ (one UV set: the lightmap set goes into <name>_lightmap.obj)

save_obj :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32, opt: Export_Options = {}) -> bool {
	p := export_prepare(m, uvs, uv_index, opt)
	out_dir := filepath.dir(path)
	// Materials: the source's .mtl files, or a new one next to the OBJ.
	mtllibs := make([dynamic]string, context.temp_allocator)
	if len(m.mtllibs) > 0 && !p.own_materials {
		for f in m.mtllibs do append(&mtllibs, relative_to(out_dir, f))
	} else if len(p.materials) > 0 {
		mtl := strings.concatenate({strings.trim_suffix(path, filepath.ext(path)), ".mtl"}, context.temp_allocator)
		sb := strings.builder_make(context.temp_allocator)
		fmt.sbprintln(&sb, "# Written by OzoneUV (UV unwrapper)")
		for mt in p.materials {
			fmt.sbprintf(&sb, "\nnewmtl %s\nKd %.6f %.6f %.6f\n", mt.name, mt.color.r, mt.color.g, mt.color.b)
			if mt.color.a < 1 do fmt.sbprintf(&sb, "d %.6f\n", mt.color.a)
			if mt.texture != "" do fmt.sbprintf(&sb, "map_Kd %s\n", relative_to(out_dir, mt.texture))
		}
		if os.write_entire_file(mtl, sb.buf[:]) != nil do return false
		append(&mtllibs, filepath.base(mtl))
	}
	if !write_obj(path, m, p, p.uvs, p.uv_index, mtllibs[:]) do return false
	if p.lm_uvs != nil do return write_obj(lightmap_obj_path(path), m, p, p.lm_uvs, p.lm_index, mtllibs[:])
	return true
}

@(private = "file")
write_obj :: proc(path: string, m: Mesh, p: Export_Prep, uvs: [][2]f32, uv_index: []u32, mtllibs: []string) -> bool {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	fmt.sbprintln(&sb, "# Written by OzoneUV (UV unwrapper)")
	for f in mtllibs do fmt.sbprintfln(&sb, "mtllib %s", f)
	// Positions the written faces use, in their order.
	vid := make([]int, len(m.positions), context.temp_allocator)
	nv := 0
	for pos, i in m.positions do if p.keep_vertex[i] {
		nv += 1
		vid[i] = nv
		fmt.sbprintf(&sb, "v %.6f %.6f %.6f\n", pos.x, pos.y, pos.z)
	}
	for t in uvs do fmt.sbprintf(&sb, "vt %.6f %.6f\n", t.x, t.y)
	// Normals deduplicated, so hard edges survive without a normal per corner.
	normal_ids := make(map[[3]f32]int, 1024, context.temp_allocator)
	nidx := make([]int, len(m.normals), context.temp_allocator)
	for r in p.polys do for c in 3 * r.x ..< 3 * r.y {
		n := m.normals[c]
		id, found := normal_ids[n]
		if !found {
			id = len(normal_ids)
			normal_ids[n] = id
			fmt.sbprintf(&sb, "vn %.5f %.5f %.5f\n", n.x, n.y, n.z)
		}
		nidx[c] = id
	}
	// The file's polygons again (quads.odin); a polygon that can't be written
	// whole (a seam inside it) as its triangles.
	write_face :: proc(sb: ^strings.Builder, m: Mesh, vid: []int, uv_index: []u32, nidx: []int, corners: []int) {
		fmt.sbprint(sb, "f")
		for c in corners do fmt.sbprintf(sb, " %d/%d/%d", vid[m.indices[c]], uv_index[c] + 1, nidx[c] + 1)
		fmt.sbprintln(sb)
	}
	for o in p.objects {
		if o.name != "" do fmt.sbprintfln(&sb, "o %s", o.name)
		if o.group != "" do fmt.sbprintfln(&sb, "g %s", o.group)
		cur_mat: i32 = -2
		for r in p.polys[o.first:o.end] {
			if p.face_mat != nil {
				if mat := p.face_mat[r.x]; mat != cur_mat && mat >= 0 && int(mat) < len(p.materials) {
					fmt.sbprintfln(&sb, "usemtl %s", p.materials[mat].name)
					cur_mat = mat
				}
			}
			if corners := export_polygon(m, p, r); corners != nil {
				write_face(&sb, m, vid, uv_index, nidx, corners)
			} else {
				for t in r.x ..< r.y do write_face(&sb, m, vid, uv_index, nidx, {3 * t, 3 * t + 1, 3 * t + 2})
			}
		}
	}
	return os.write_entire_file(path, sb.buf[:]) == nil
}

// ---------------------------------------------------------------------------
// Binary FBX 7.4 (version 7400), the format Blender, Maya, Max, Unity,
// Unreal and Substance all read. Written from the published layout of the
// format: node records (end offset, property count, property bytes, name,
// properties, children, 13-byte null terminator) with typed properties.

@(private = "file")
Fbx_Writer :: struct {
	buf:   [dynamic]u8,
	stack: [dynamic]int, // offsets of open node records
}

@(private = "file")
fw_u8 :: proc(w: ^Fbx_Writer, v: u8) { append(&w.buf, v) }
@(private = "file")
fw_u32 :: proc(w: ^Fbx_Writer, v: u32) { x := u32le(v); bs := transmute([4]u8)x; append(&w.buf, ..bs[:]) }
@(private = "file")
fw_raw :: proc(w: ^Fbx_Writer, b: []u8) { append(&w.buf, ..b) }

// Opens a node; properties follow, then children, then fbx_end.
@(private = "file")
fbx_begin :: proc(w: ^Fbx_Writer, name: string) {
	append(&w.stack, len(w.buf))
	fw_u32(w, 0) // end offset (patched)
	fw_u32(w, 0) // number of properties (patched)
	fw_u32(w, 0) // property bytes (patched)
	fw_u8(w, u8(len(name)))
	fw_raw(w, transmute([]u8)name)
	append(&w.stack, len(w.buf)) // where properties start
	append(&w.stack, 0)          // property count
	append(&w.stack, 0)          // children written?
}

@(private = "file")
fbx_props_done :: proc(w: ^Fbx_Writer) {
	n := len(w.stack)
	if w.stack[n - 1] != 0 do return
	start := w.stack[n - 3]
	node := w.stack[n - 4]
	count := w.stack[n - 2]
	patch(w, node + 4, u32(count))
	patch(w, node + 8, u32(len(w.buf) - start))
	w.stack[n - 1] = 1
}

@(private = "file")
patch :: proc(w: ^Fbx_Writer, at: int, v: u32) {
	x := u32le(v)
	b := transmute([4]u8)x
	copy(w.buf[at:at + 4], b[:])
}

@(private = "file")
fbx_end :: proc(w: ^Fbx_Writer) {
	n := len(w.stack)
	children := w.stack[n - 1] == 2
	fbx_props_done(w)
	// A child list ends with a null record; a leaf ends at its end offset.
	if children do for _ in 0 ..< 13 do fw_u8(w, 0)
	patch(w, w.stack[n - 4], u32(len(w.buf)))
	resize(&w.stack, n - 4)
}

// Marks the current node as having children (called before the first child).
@(private = "file")
fbx_children :: proc(w: ^Fbx_Writer) {
	fbx_props_done(w)
	w.stack[len(w.stack) - 1] = 2
}

@(private = "file")
prop_count :: proc(w: ^Fbx_Writer) { w.stack[len(w.stack) - 2] += 1 }

@(private = "file")
p_i32 :: proc(w: ^Fbx_Writer, v: i32) { fw_u8(w, 'I'); x := i32le(v); bs := transmute([4]u8)x; fw_raw(w, bs[:]); prop_count(w) }
@(private = "file")
p_i64 :: proc(w: ^Fbx_Writer, v: i64) { fw_u8(w, 'L'); x := i64le(v); bs := transmute([8]u8)x; fw_raw(w, bs[:]); prop_count(w) }
@(private = "file")
p_f64 :: proc(w: ^Fbx_Writer, v: f64) { fw_u8(w, 'D'); x := f64le(v); bs := transmute([8]u8)x; fw_raw(w, bs[:]); prop_count(w) }
@(private = "file")
p_str :: proc(w: ^Fbx_Writer, s: string) { fw_u8(w, 'S'); fw_u32(w, u32(len(s))); fw_raw(w, transmute([]u8)s); prop_count(w) }
@(private = "file")
p_raw :: proc(w: ^Fbx_Writer, b: []u8) { fw_u8(w, 'R'); fw_u32(w, u32(len(b))); fw_raw(w, b); prop_count(w) }
@(private = "file")
p_f64s :: proc(w: ^Fbx_Writer, v: []f64) {
	fw_u8(w, 'd'); fw_u32(w, u32(len(v))); fw_u32(w, 0); fw_u32(w, u32(8 * len(v)))
	for x in v { y := f64le(x); bs := transmute([8]u8)y; fw_raw(w, bs[:]) }
	prop_count(w)
}
@(private = "file")
p_i32s :: proc(w: ^Fbx_Writer, v: []i32) {
	fw_u8(w, 'i'); fw_u32(w, u32(len(v))); fw_u32(w, 0); fw_u32(w, u32(4 * len(v)))
	for x in v { y := i32le(x); bs := transmute([4]u8)y; fw_raw(w, bs[:]) }
	prop_count(w)
}

// A node with only scalar properties and no children.
@(private = "file")
leaf_i32 :: proc(w: ^Fbx_Writer, name: string, v: i32) { fbx_begin(w, name); p_i32(w, v); fbx_end(w) }
@(private = "file")
leaf_str :: proc(w: ^Fbx_Writer, name: string, v: string) { fbx_begin(w, name); p_str(w, v); fbx_end(w) }

// One "P" entry of a Properties70 block.
@(private = "file")
p70_int :: proc(w: ^Fbx_Writer, name: string, v: i32) {
	fbx_begin(w, "P"); p_str(w, name); p_str(w, "int"); p_str(w, "Integer"); p_str(w, ""); p_i32(w, v); fbx_end(w)
}
@(private = "file")
p70_double :: proc(w: ^Fbx_Writer, name: string, v: f64) {
	fbx_begin(w, "P"); p_str(w, name); p_str(w, "double"); p_str(w, "Number"); p_str(w, ""); p_f64(w, v); fbx_end(w)
}

@(private = "file")
p70_enum :: proc(w: ^Fbx_Writer, name: string, v: i32) {
	fbx_begin(w, "P"); p_str(w, name); p_str(w, "enum"); p_str(w, ""); p_str(w, ""); p_i32(w, v); fbx_end(w)
}
@(private = "file")
p70_vec :: proc(w: ^Fbx_Writer, name: string, v: [3]f64) {
	fbx_begin(w, "P"); p_str(w, name); p_str(w, name); p_str(w, ""); p_str(w, "A")
	p_f64(w, v.x); p_f64(w, v.y); p_f64(w, v.z); fbx_end(w)
}
@(private = "file")
p_bool :: proc(w: ^Fbx_Writer, v: bool) { fw_u8(w, 'C'); fw_u8(w, v ? 1 : 0); prop_count(w) }

@(private = "file")
p70_color :: proc(w: ^Fbx_Writer, name: string, v: [3]f64) {
	fbx_begin(w, "P"); p_str(w, name); p_str(w, "Color"); p_str(w, ""); p_str(w, "A")
	p_f64(w, v.x); p_f64(w, v.y); p_f64(w, v.z); fbx_end(w)
}
@(private = "file")
p70_kstring :: proc(w: ^Fbx_Writer, name, kind, v: string) {
	fbx_begin(w, "P"); p_str(w, name); p_str(w, "KString"); p_str(w, kind); p_str(w, ""); p_str(w, v); fbx_end(w)
}
@(private = "file")
fbx_name :: proc(name, class: string) -> string {
	return strings.concatenate({name, "\x00\x01", class}, context.temp_allocator)
}

save_fbx :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32, opt: Export_Options = {}) -> bool {
	p := export_prepare(m, uvs, uv_index, opt)
	out_dir := filepath.dir(path)
	w: Fbx_Writer
	defer { delete(w.buf); delete(w.stack) }
	// Header: magic, 0x1A 0x00, version.
	fw_raw(&w, transmute([]u8)string("Kaydara FBX Binary  "))
	fw_u8(&w, 0); fw_u8(&w, 0x1A); fw_u8(&w, 0)
	fw_u32(&w, 7400)

	// Autodesk's FBX SDK (Maya, 3ds Max, Substance Painter) checks the footer
	// code against FileId and CreationTime, and rejects the file as corrupt if
	// they are missing or don't match. These fixed values and the footer code
	// below belong together (the same set Blender's exporter writes).
	fbx_begin(&w, "FBXHeaderExtension")
	fbx_children(&w)
	leaf_i32(&w, "FBXHeaderVersion", 1003)
	leaf_i32(&w, "FBXVersion", 7400)
	leaf_i32(&w, "EncryptionType", 0)
	fbx_begin(&w, "CreationTimeStamp")
	fbx_children(&w)
	leaf_i32(&w, "Version", 1000)
	leaf_i32(&w, "Year", 1970); leaf_i32(&w, "Month", 1); leaf_i32(&w, "Day", 1)
	leaf_i32(&w, "Hour", 10); leaf_i32(&w, "Minute", 0); leaf_i32(&w, "Second", 0); leaf_i32(&w, "Millisecond", 0)
	fbx_end(&w)
	leaf_str(&w, "Creator", "OzoneUV (UV unwrapper)")
	fbx_end(&w)
	file_id := [16]u8{0x28, 0xb3, 0x2a, 0xeb, 0xb6, 0x24, 0xcc, 0xc2, 0xbf, 0xc8, 0xb0, 0x2a, 0xa9, 0x2b, 0xfc, 0xf1}
	fbx_begin(&w, "FileId"); p_raw(&w, file_id[:]); fbx_end(&w)
	leaf_str(&w, "CreationTime", "1970-01-01 10:00:00:000")
	leaf_str(&w, "Creator", "OzoneUV (UV unwrapper)")

	// Y up, right-handed; units as in the source (UnitScaleFactor 1 = cm by
	// FBX convention; OzoneUV keeps the numbers it loaded).
	fbx_begin(&w, "GlobalSettings")
	fbx_children(&w)
	leaf_i32(&w, "Version", 1000)
	fbx_begin(&w, "Properties70")
	fbx_children(&w)
	p70_int(&w, "UpAxis", 1); p70_int(&w, "UpAxisSign", 1)
	p70_int(&w, "FrontAxis", 2); p70_int(&w, "FrontAxisSign", 1)
	p70_int(&w, "CoordAxis", 0); p70_int(&w, "CoordAxisSign", 1)
	p70_double(&w, "UnitScaleFactor", 1)
	fbx_end(&w)
	fbx_end(&w)

	// The document and its root node (id 0), which the models hang from.
	fbx_begin(&w, "Documents")
	fbx_children(&w)
	leaf_i32(&w, "Count", 1)
	fbx_begin(&w, "Document"); p_i64(&w, 1_000_000); p_str(&w, "Scene"); p_str(&w, "Scene")
	fbx_children(&w)
	fbx_begin(&w, "Properties70"); fbx_children(&w); fbx_end(&w)
	fbx_begin(&w, "RootNode"); p_i64(&w, 0); fbx_end(&w)
	fbx_end(&w)
	fbx_end(&w)
	fbx_begin(&w, "References"); fbx_children(&w); fbx_end(&w)

	// Which materials are used, and which have a texture.
	nmat := len(p.materials)
	mat_used := make([]bool, nmat, context.temp_allocator)
	if p.face_mat != nil do for r in p.polys do if mt := p.face_mat[r.x]; mt >= 0 && int(mt) < nmat do mat_used[mt] = true
	has_tex := make([]bool, nmat, context.temp_allocator)
	video_of := make([]int, nmat, context.temp_allocator) // the material whose Video holds this texture (each image once)
	first_with := make(map[string]int, 16, context.temp_allocator)
	nused, ntex, nvideo := 0, 0, 0
	for mt, i in p.materials do if mat_used[i] {
		nused += 1
		key := texture_key(p, mt)
		if key == "" do continue
		has_tex[i] = true
		ntex += 1
		if v, seen := first_with[key]; seen do video_of[i] = v
		else { first_with[key] = i; video_of[i] = i; nvideo += 1 }
	}
	nobj := len(p.objects)

	fbx_begin(&w, "Definitions")
	fbx_children(&w)
	leaf_i32(&w, "Version", 100)
	types := [?]string{"GlobalSettings", "Model", "Geometry", "Material", "Texture", "Video"}
	counts := [?]int{1, nobj, nobj, nused, ntex, nvideo}
	ntypes := 0
	for c in counts do if c > 0 do ntypes += 1
	leaf_i32(&w, "Count", i32(ntypes))
	for t, i in types do if counts[i] > 0 {
		fbx_begin(&w, "ObjectType"); p_str(&w, t)
		fbx_children(&w)
		leaf_i32(&w, "Count", i32(counts[i]))
		fbx_end(&w)
	}
	fbx_end(&w)

	GEOMETRY_ID :: i64(1_000_001) // + 2 * object
	MODEL_ID :: i64(1_000_002)
	MATERIAL_ID :: i64(5_000_000) // + 3 * material (texture + 1, video + 2)
	Link :: struct { kind: string, child, parent: i64, prop: string }
	links := make([dynamic]Link, context.temp_allocator)

	fbx_begin(&w, "Objects")
	fbx_children(&w)
	for o, oi in p.objects {
		name := export_object_name(o, oi)
		fr, fr_ok := object_frame(o.world)
		t, rot, scl, trs_ok := matrix_to_trs(o.world)
		if !fr_ok || !trs_ok || fr.identity {
			fr = {identity = true} // world space, no transform
			t, rot, scl = {}, {}, {1, 1, 1}
		}
		geom_id := GEOMETRY_ID + 2 * i64(oi)
		model_id := MODEL_ID + 2 * i64(oi)
		// This object's vertices, UVs and materials, numbered by first use.
		vmap := make(map[u32]i32, 1024, context.temp_allocator)
		verts := make([dynamic]u32, context.temp_allocator)
		uvmap := make(map[u32]i32, 1024, context.temp_allocator)
		uv_list := make([dynamic]u32, context.temp_allocator)
		lmmap := make(map[u32]i32, 1024, context.temp_allocator)
		lm_list := make([dynamic]u32, context.temp_allocator)
		local_mat := make(map[i32]i32, 8, context.temp_allocator)
		mat_list := make([dynamic]i32, context.temp_allocator)
		order := make([dynamic]int, 0, 3 * (o.end - o.first), context.temp_allocator) // corners, polygon by polygon
		ends := make([dynamic]bool, 0, 3 * (o.end - o.first), context.temp_allocator)  // the last corner of a polygon
		poly_mat := make([dynamic]i32, context.temp_allocator)
		add_poly :: proc(order: ^[dynamic]int, ends: ^[dynamic]bool, corners: []int, flip: bool) {
			n := len(corners)
			for i in 0 ..< n {
				// Mirrored: the file's own winding back (the loader turned it).
				c := flip ? corners[(n - i) % n] : corners[i]
				append(order, c); append(ends, i == n - 1)
			}
		}
		for r in p.polys[o.first:o.end] {
			mat := p.face_mat != nil ? p.face_mat[r.x] : -1
			if mat >= 0 && int(mat) < nmat {
				lm, found := local_mat[mat]
				if !found { lm = i32(len(mat_list)); local_mat[mat] = lm; append(&mat_list, mat) }
				mat = lm
			} else do mat = 0
			if corners := export_polygon(m, p, r); corners != nil {
				add_poly(&order, &ends, corners, fr.flip)
				append(&poly_mat, mat)
			} else {
				for tt in r.x ..< r.y {
					add_poly(&order, &ends, {3 * tt, 3 * tt + 1, 3 * tt + 2}, fr.flip)
					append(&poly_mat, mat)
				}
			}
		}
		number :: proc(mp: ^map[u32]i32, list: ^[dynamic]u32, key: u32) -> i32 {
			id, found := mp[key]
			if !found { id = i32(len(list)); mp[key] = id; append(list, key) }
			return id
		}
		pvi := make([]i32, len(order), context.temp_allocator)
		uvi := make([]i32, len(order), context.temp_allocator)
		lmi := make([]i32, len(order), context.temp_allocator)
		for c, i in order {
			v := number(&vmap, &verts, m.indices[c])
			pvi[i] = ends[i] ? -(v + 1) : v
			uvi[i] = number(&uvmap, &uv_list, p.uv_index[c])
			if p.lm_index != nil do lmi[i] = number(&lmmap, &lm_list, p.lm_index[c])
		}

		fbx_begin(&w, "Geometry")
		p_i64(&w, geom_id)
		p_str(&w, fbx_name(o.group != "" ? o.group : name, "Geometry"))
		p_str(&w, "Mesh")
		fbx_children(&w)
		pos := make([]f64, 3 * len(verts), context.temp_allocator)
		for v, i in verts {
			q := local_position(fr, m.positions[v])
			for k in 0 ..< 3 do pos[3 * i + k] = f64(q[k])
		}
		fbx_begin(&w, "Vertices"); p_f64s(&w, pos); fbx_end(&w)
		fbx_begin(&w, "PolygonVertexIndex"); p_i32s(&w, pvi); fbx_end(&w)
		leaf_i32(&w, "GeometryVersion", 124)

		fbx_begin(&w, "LayerElementNormal"); p_i32(&w, 0)
		fbx_children(&w)
		leaf_i32(&w, "Version", 101)
		leaf_str(&w, "Name", "")
		leaf_str(&w, "MappingInformationType", "ByPolygonVertex")
		leaf_str(&w, "ReferenceInformationType", "Direct")
		nrm := make([]f64, 3 * len(order), context.temp_allocator)
		for c, i in order { nn := local_normal(fr, m.normals[c]); for k in 0 ..< 3 do nrm[3 * i + k] = f64(nn[k]) }
		fbx_begin(&w, "Normals"); p_f64s(&w, nrm); fbx_end(&w)
		fbx_end(&w)

		write_uv_layer :: proc(w: ^Fbx_Writer, layer: i32, name: string, all: [][2]f32, list: []u32, idx: []i32) {
			fbx_begin(w, "LayerElementUV"); p_i32(w, layer)
			fbx_children(w)
			leaf_i32(w, "Version", 101)
			leaf_str(w, "Name", name)
			leaf_str(w, "MappingInformationType", "ByPolygonVertex")
			leaf_str(w, "ReferenceInformationType", "IndexToDirect")
			uv := make([]f64, 2 * len(list), context.temp_allocator)
			for e, i in list { uv[2 * i] = f64(all[e].x); uv[2 * i + 1] = f64(all[e].y) }
			fbx_begin(w, "UV"); p_f64s(w, uv); fbx_end(w)
			fbx_begin(w, "UVIndex"); p_i32s(w, idx); fbx_end(w)
			fbx_end(w)
		}
		write_uv_layer(&w, 0, "UVMap", p.uvs, uv_list[:], uvi)
		if p.lm_index != nil do write_uv_layer(&w, 1, "Lightmap", p.lm_uvs, lm_list[:], lmi)

		if len(mat_list) > 0 {
			fbx_begin(&w, "LayerElementMaterial"); p_i32(&w, 0)
			fbx_children(&w)
			leaf_i32(&w, "Version", 101)
			leaf_str(&w, "Name", "")
			leaf_str(&w, "MappingInformationType", "ByPolygon")
			leaf_str(&w, "ReferenceInformationType", "IndexToDirect")
			fbx_begin(&w, "Materials"); p_i32s(&w, poly_mat[:]); fbx_end(&w)
			fbx_end(&w)
		}

		fbx_begin(&w, "Layer"); p_i32(&w, 0)
		fbx_children(&w)
		leaf_i32(&w, "Version", 100)
		layer0 := len(mat_list) > 0 ? []string{"LayerElementNormal", "LayerElementUV", "LayerElementMaterial"} : []string{"LayerElementNormal", "LayerElementUV"}
		for lt in layer0 {
			fbx_begin(&w, "LayerElement")
			fbx_children(&w)
			leaf_str(&w, "Type", lt)
			leaf_i32(&w, "TypedIndex", 0)
			fbx_end(&w)
		}
		fbx_end(&w)
		if p.lm_index != nil {
			fbx_begin(&w, "Layer"); p_i32(&w, 1)
			fbx_children(&w)
			leaf_i32(&w, "Version", 100)
			fbx_begin(&w, "LayerElement")
			fbx_children(&w)
			leaf_str(&w, "Type", "LayerElementUV")
			leaf_i32(&w, "TypedIndex", 1)
			fbx_end(&w)
			fbx_end(&w)
		}
		fbx_end(&w) // Geometry

		fbx_begin(&w, "Model")
		p_i64(&w, model_id)
		p_str(&w, fbx_name(name, "Model"))
		p_str(&w, "Mesh")
		fbx_children(&w)
		leaf_i32(&w, "Version", 232)
		// Maya and 3ds Max attach the geometry through DefaultAttributeIndex;
		// without it the node is empty (Maya) or a placeholder (3ds Max).
		fbx_begin(&w, "Properties70")
		fbx_children(&w)
		p70_vec(&w, "Lcl Translation", t)
		p70_vec(&w, "Lcl Rotation", rot)
		p70_vec(&w, "Lcl Scaling", scl)
		p70_int(&w, "DefaultAttributeIndex", 0)
		p70_enum(&w, "InheritType", 1)
		fbx_end(&w)
		fbx_begin(&w, "Shading"); p_bool(&w, true); fbx_end(&w)
		leaf_str(&w, "Culling", "CullingOff")
		fbx_end(&w)

		append(&links, Link{"OO", geom_id, model_id, ""})
		append(&links, Link{"OO", model_id, 0, ""})
		for mt in mat_list do append(&links, Link{"OO", MATERIAL_ID + 3 * i64(mt), model_id, ""})
	}

	for mt, i in p.materials do if mat_used[i] {
		mid := MATERIAL_ID + 3 * i64(i)
		fbx_begin(&w, "Material")
		p_i64(&w, mid)
		p_str(&w, fbx_name(mt.name, "Material"))
		p_str(&w, "")
		fbx_children(&w)
		leaf_i32(&w, "Version", 102)
		leaf_str(&w, "ShadingModel", "phong")
		leaf_i32(&w, "MultiLayer", 0)
		fbx_begin(&w, "Properties70")
		fbx_children(&w)
		p70_color(&w, "DiffuseColor", {f64(mt.color.r), f64(mt.color.g), f64(mt.color.b)})
		p70_double(&w, "DiffuseFactor", 1)
		if mt.color.a < 1 do p70_double(&w, "Opacity", f64(mt.color.a))
		fbx_end(&w)
		fbx_end(&w)
		if !has_tex[i] do continue
		bytes := mt.embedded > 0 ? p.embedded[mt.embedded - 1] : nil
		file := mt.texture != "" ? mt.texture : fmt.tprintf("%s.%s", mt.name, image_mime(bytes) == "image/jpeg" ? "jpg" : "png")
		vid := MATERIAL_ID + 3 * i64(video_of[i]) + 2
		vname := fbx_name(p.materials[video_of[i]].name, "Video")
		abs_file, _ := filepath.abs(file, context.temp_allocator)
		abs_file, _ = strings.replace_all(abs_file, "\\", "/", context.temp_allocator)
		rel := relative_to(out_dir, file)
		fbx_begin(&w, "Texture")
		p_i64(&w, mid + 1)
		p_str(&w, fbx_name(mt.name, "Texture"))
		p_str(&w, "")
		fbx_children(&w)
		leaf_str(&w, "Type", "TextureVideoClip")
		leaf_i32(&w, "Version", 202)
		leaf_str(&w, "TextureName", fbx_name(mt.name, "Texture"))
		leaf_str(&w, "Media", vname)
		leaf_str(&w, "FileName", abs_file)
		leaf_str(&w, "RelativeFilename", rel)
		fbx_end(&w)
		append(&links, Link{"OO", vid, mid + 1, ""})
		append(&links, Link{"OP", mid + 1, mid, "DiffuseColor"})
		if video_of[i] != i do continue // the video is written once, with the first material that shows it
		fbx_begin(&w, "Video")
		p_i64(&w, vid)
		p_str(&w, vname)
		p_str(&w, "Clip")
		fbx_children(&w)
		leaf_str(&w, "Type", "Clip")
		fbx_begin(&w, "Properties70")
		fbx_children(&w)
		p70_kstring(&w, "Path", "XRefUrl", abs_file)
		fbx_end(&w)
		leaf_i32(&w, "UseMipMap", 0)
		leaf_str(&w, "Filename", abs_file)
		leaf_str(&w, "RelativeFilename", rel)
		if bytes != nil { fbx_begin(&w, "Content"); p_raw(&w, bytes); fbx_end(&w) }
		fbx_end(&w)
	}
	fbx_end(&w) // Objects

	fbx_begin(&w, "Connections")
	fbx_children(&w)
	for l in links {
		fbx_begin(&w, "C"); p_str(&w, l.kind); p_i64(&w, l.child); p_i64(&w, l.parent)
		if l.prop != "" do p_str(&w, l.prop)
		fbx_end(&w)
	}
	fbx_end(&w)

	// End of the top-level list, then the footer.
	for _ in 0 ..< 13 do fw_u8(&w, 0)
	footer_id := [16]u8{0xfa, 0xbc, 0xab, 0x09, 0xd0, 0xc8, 0xd4, 0x66, 0xb1, 0x76, 0xfb, 0x83, 0x1c, 0xf7, 0x26, 0x7e}
	fw_raw(&w, footer_id[:])
	for _ in 0 ..< 4 do fw_u8(&w, 0)
	// Pad to a multiple of 16, and by 16 if it already is one (as the SDK writes it).
	pad := 16 - len(w.buf) % 16
	for _ in 0 ..< pad do fw_u8(&w, 0)
	fw_u32(&w, 7400)
	for _ in 0 ..< 120 do fw_u8(&w, 0)
	magic := [16]u8{0xf8, 0x5a, 0x8c, 0x6a, 0xde, 0xf5, 0xd9, 0x7e, 0xec, 0xe9, 0x0c, 0xe3, 0x75, 0x8f, 0x29, 0x0b}
	fw_raw(&w, magic[:])
	return os.write_entire_file(path, w.buf[:]) == nil
}
