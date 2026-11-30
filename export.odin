package ozone

// Writing the unwrapped mesh: OBJ (mesh.odin), glTF 2.0 (.gltf / .glb) and
// binary FBX 7.4 (.fbx). The format follows the file extension.
//
// Every format gets positions, per-corner normals and the new UVs. The mesh
// is OzoneUV's welded mesh (one object); materials and the original object
// split are not written back yet.

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// `texture` (optional): an image file next to the model (a name, no folder)
// that a material of the saved model uses as its base colour: OBJ (an .mtl
// with map_Kd) and glTF (an image by URI). FBX gets no material.
save_mesh :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32, texture := "") -> bool {
	switch strings.to_lower(filepath.ext(path), context.temp_allocator) {
	case ".gltf": return save_gltf(path, m, uvs, uv_index, binary = false, texture = texture)
	case ".glb":  return save_gltf(path, m, uvs, uv_index, binary = true, texture = texture)
	case ".fbx":  return save_fbx(path, m, uvs, uv_index)
	}
	return save_obj(path, m, uvs, uv_index, texture)
}

// ---------------------------------------------------------------------------
// glTF 2.0

// One glTF vertex per distinct (position, normal, UV) corner.
@(private = "file")
split_corners :: proc(m: Mesh, uv_index: []u32) -> (verts: [dynamic][3]u32, index: []u32) {
	Key :: struct { v: u32, n: [3]f32, uv: u32 }
	ids := make(map[Key]u32, len(m.indices), context.temp_allocator)
	index = make([]u32, len(m.indices), context.temp_allocator)
	verts = make([dynamic][3]u32, context.temp_allocator) // (position index, corner for the normal, uv index)
	for c in 0 ..< len(m.indices) {
		k := Key{m.indices[c], m.normals[c], uv_index[c]}
		id, found := ids[k]
		if !found {
			id = u32(len(verts))
			ids[k] = id
			append(&verts, [3]u32{m.indices[c], u32(c), uv_index[c]})
		}
		index[c] = id
	}
	return
}

save_gltf :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32, binary: bool, texture := "") -> bool {
	verts, index := split_corners(m, uv_index)
	n := len(verts)
	// Buffer: positions | normals | texcoords | indices.
	bin := make([dynamic]u8, context.temp_allocator)
	put_f32 :: proc(b: ^[dynamic]u8, v: f32) { x := v; bs := transmute([4]u8)x; append(b, ..bs[:]) }
	put_u32 :: proc(b: ^[dynamic]u8, v: u32) { x := u32le(v); bs := transmute([4]u8)x; append(b, ..bs[:]) }
	lo := [3]f32{max(f32), max(f32), max(f32)}
	hi := -lo
	for v in verts {
		p := m.positions[v[0]]
		for k in 0 ..< 3 { put_f32(&bin, p[k]); lo[k] = min(lo[k], p[k]); hi[k] = max(hi[k], p[k]) }
	}
	for v in verts do for k in 0 ..< 3 do put_f32(&bin, m.normals[v[1]][k])
	for v in verts {
		t := uvs[v[2]]
		put_f32(&bin, t.x)
		put_f32(&bin, 1 - t.y) // glTF's v points down
	}
	for i in index do put_u32(&bin, i)
	pos_off, nrm_off, uv_off, idx_off := 0, 12 * n, 24 * n, 32 * n
	json := fmt.tprintf(`{{"asset":{{"version":"2.0","generator":"OzoneUV (UV unwrapper)"}},"scene":0,"scenes":[{{"nodes":[0]}}],
"nodes":[{{"mesh":0,"name":"%s"}}],
"meshes":[{{"primitives":[{{"attributes":{{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2}},"indices":3}}]}}],
"accessors":[
{{"bufferView":0,"componentType":5126,"count":%d,"type":"VEC3","min":[%.9g,%.9g,%.9g],"max":[%.9g,%.9g,%.9g]}},
{{"bufferView":1,"componentType":5126,"count":%d,"type":"VEC3"}},
{{"bufferView":2,"componentType":5126,"count":%d,"type":"VEC2"}},
{{"bufferView":3,"componentType":5125,"count":%d,"type":"SCALAR"}}],
"bufferViews":[
{{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":34962}},
{{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":34962}},
{{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":34962}},
{{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":34963}}],
"buffers":[{{"byteLength":%d%s}}]}}`,
		filepath.stem(path), n, lo.x, lo.y, lo.z, hi.x, hi.y, hi.z, n, n, len(index),
		pos_off, 12 * n, nrm_off, 12 * n, uv_off, 8 * n, idx_off, 4 * len(index), len(bin),
		binary ? "" : fmt.tprintf(`,"uri":"data:application/octet-stream;base64,%s"`, base64.encode(bin[:], allocator = context.temp_allocator)))
	if texture != "" {
		// One material with the texture as its base colour.
		json, _ = strings.replace(json, `"indices":3}`, `"indices":3,"material":0}`, 1, context.temp_allocator)
		json, _ = strings.replace(json, `"accessors":[`, fmt.tprintf(`"materials":[{{"name":"ozoneuv_texture","pbrMetallicRoughness":{{"baseColorTexture":{{"index":0}},"metallicFactor":0}}}}],
"textures":[{{"source":0}}],
"images":[{{"uri":"%s"}}],
"accessors":[`, texture), 1, context.temp_allocator)
	}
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

save_fbx :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32) -> bool {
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

	// The document and its root node (id 0), which the model hangs from.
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

	fbx_begin(&w, "Definitions")
	fbx_children(&w)
	leaf_i32(&w, "Version", 100)
	leaf_i32(&w, "Count", 3)
	for t in ([]string{"GlobalSettings", "Model", "Geometry"}) {
		fbx_begin(&w, "ObjectType"); p_str(&w, t)
		fbx_children(&w)
		leaf_i32(&w, "Count", 1)
		fbx_end(&w)
	}
	fbx_end(&w)

	GEOMETRY_ID :: i64(1_000_001)
	MODEL_ID :: i64(1_000_002)
	name := filepath.stem(path)
	fbx_begin(&w, "Objects")
	fbx_children(&w)
	{
		fbx_begin(&w, "Geometry")
		p_i64(&w, GEOMETRY_ID)
		p_str(&w, strings.concatenate({name, "\x00\x01Geometry"}, context.temp_allocator))
		p_str(&w, "Mesh")
		fbx_children(&w)
		pos := make([]f64, 3 * len(m.positions), context.temp_allocator)
		for p, i in m.positions do for k in 0 ..< 3 do pos[3 * i + k] = f64(p[k])
		fbx_begin(&w, "Vertices"); p_f64s(&w, pos); fbx_end(&w)
		// The file's polygons again (quads.odin), as corners in order; one with a
		// seam inside is written as its triangles. The last index of each polygon
		// is stored as -(i + 1).
		order := make([dynamic]int, 0, len(m.indices), context.temp_allocator) // corners, polygon by polygon
		ends := make([dynamic]bool, 0, len(m.indices), context.temp_allocator)  // the last corner of a polygon
		for r in polygon_ranges(m) {
			if corners, ok := polygon_outline(m, r, uv_index); ok {
				for c, i in corners { append(&order, c); append(&ends, i == len(corners) - 1) }
			} else {
				for t in r.x ..< r.y do for k in 0 ..< 3 { append(&order, 3 * t + k); append(&ends, k == 2) }
			}
		}
		pvi := make([]i32, len(order), context.temp_allocator)
		for c, i in order {
			v := i32(m.indices[c])
			pvi[i] = ends[i] ? -(v + 1) : v
		}
		fbx_begin(&w, "PolygonVertexIndex"); p_i32s(&w, pvi); fbx_end(&w)
		leaf_i32(&w, "GeometryVersion", 124)

		fbx_begin(&w, "LayerElementNormal"); p_i32(&w, 0)
		fbx_children(&w)
		leaf_i32(&w, "Version", 101)
		leaf_str(&w, "Name", "")
		leaf_str(&w, "MappingInformationType", "ByPolygonVertex")
		leaf_str(&w, "ReferenceInformationType", "Direct")
		nrm := make([]f64, 3 * len(order), context.temp_allocator)
		for c, i in order do for k in 0 ..< 3 do nrm[3 * i + k] = f64(m.normals[c][k])
		fbx_begin(&w, "Normals"); p_f64s(&w, nrm); fbx_end(&w)
		fbx_end(&w)

		fbx_begin(&w, "LayerElementUV"); p_i32(&w, 0)
		fbx_children(&w)
		leaf_i32(&w, "Version", 101)
		leaf_str(&w, "Name", "UVMap")
		leaf_str(&w, "MappingInformationType", "ByPolygonVertex")
		leaf_str(&w, "ReferenceInformationType", "IndexToDirect")
		uv := make([]f64, 2 * len(uvs), context.temp_allocator)
		for t, i in uvs { uv[2 * i] = f64(t.x); uv[2 * i + 1] = f64(t.y) }
		fbx_begin(&w, "UV"); p_f64s(&w, uv); fbx_end(&w)
		uvi := make([]i32, len(order), context.temp_allocator)
		for c, i in order do uvi[i] = i32(uv_index[c])
		fbx_begin(&w, "UVIndex"); p_i32s(&w, uvi); fbx_end(&w)
		fbx_end(&w)

		fbx_begin(&w, "Layer"); p_i32(&w, 0)
		fbx_children(&w)
		leaf_i32(&w, "Version", 100)
		for t in ([]string{"LayerElementNormal", "LayerElementUV"}) {
			fbx_begin(&w, "LayerElement")
			fbx_children(&w)
			leaf_str(&w, "Type", t)
			leaf_i32(&w, "TypedIndex", 0)
			fbx_end(&w)
		}
		fbx_end(&w)
		fbx_end(&w) // Geometry
	}
	{
		fbx_begin(&w, "Model")
		p_i64(&w, MODEL_ID)
		p_str(&w, strings.concatenate({name, "\x00\x01Model"}, context.temp_allocator))
		p_str(&w, "Mesh")
		fbx_children(&w)
		leaf_i32(&w, "Version", 232)
		// Maya and 3ds Max attach the geometry through DefaultAttributeIndex;
		// without it the node is empty (Maya) or a placeholder (3ds Max).
		fbx_begin(&w, "Properties70")
		fbx_children(&w)
		p70_vec(&w, "Lcl Translation", {0, 0, 0})
		p70_vec(&w, "Lcl Rotation", {0, 0, 0})
		p70_vec(&w, "Lcl Scaling", {1, 1, 1})
		p70_int(&w, "DefaultAttributeIndex", 0)
		p70_enum(&w, "InheritType", 1)
		fbx_end(&w)
		fbx_begin(&w, "Shading"); p_bool(&w, true); fbx_end(&w)
		leaf_str(&w, "Culling", "CullingOff")
		fbx_end(&w)
	}
	fbx_end(&w) // Objects

	fbx_begin(&w, "Connections")
	fbx_children(&w)
	fbx_begin(&w, "C"); p_str(&w, "OO"); p_i64(&w, GEOMETRY_ID); p_i64(&w, MODEL_ID); fbx_end(&w)
	fbx_begin(&w, "C"); p_str(&w, "OO"); p_i64(&w, MODEL_ID); p_i64(&w, 0); fbx_end(&w)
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
