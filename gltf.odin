package ozone

// glTF 2.0 (.gltf with .bin or embedded data, and .glb) - just what an
// unwrapper needs: triangle positions, normals and the first UV set, with
// node transforms applied. Written on core:encoding/json because raylib
// already contains its own copy of cgltf, and linking vendor:cgltf as well
// gives duplicate symbols.

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:math/linalg"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private = "file")
Gltf :: struct {
	scene:              Maybe(int),
	scenes:             []struct { nodes: []int },
	nodes:              []Gltf_Node,
	meshes:             []struct { primitives: []Gltf_Primitive, name: string },
	accessors:          []Gltf_Accessor,
	bufferViews:        []Gltf_View,
	buffers:            []struct { uri: string, byteLength: int },
	materials:          []struct { name: string, pbrMetallicRoughness: struct { baseColorTexture: Maybe(struct { index: int }), baseColorFactor: Maybe([4]f32) } },
	textures:           []struct { source: Maybe(int) },
	images:             []struct { uri: string, bufferView: Maybe(int), mimeType: string },
	extensionsRequired: []string,
}

@(private = "file")
Gltf_Node :: struct {
	name:        string,
	mesh:        Maybe(int),
	children:    []int,
	matrix_:     Maybe([16]f32) `json:"matrix"`,
	translation: Maybe([3]f32),
	rotation:    Maybe([4]f32),
	scale:       Maybe([3]f32),
}

@(private = "file")
Gltf_Primitive :: struct {
	attributes: map[string]int,
	indices:    Maybe(int),
	mode:       Maybe(int),
	material:   Maybe(int),
}

@(private = "file")
Gltf_Accessor :: struct {
	bufferView:    Maybe(int),
	byteOffset:    int,
	componentType: int,
	normalized:    bool,
	count:         int,
	type:          string,
	sparse:        Maybe(struct { count: int }),
}

@(private = "file")
Gltf_View :: struct {
	buffer:     int,
	byteOffset: int,
	byteLength: int,
	byteStride: int,
}

// Reads glTF accessors as floats or indices.
@(private = "file")
Reader :: struct {
	doc:     ^Gltf,
	buffers: [][]byte,
}

@(private = "file")
component_size :: proc(t: int) -> int {
	switch t {
	case 5120, 5121: return 1
	case 5122, 5123: return 2
	case 5125, 5126: return 4
	}
	return 0
}

@(private = "file")
type_width :: proc(t: string) -> int {
	switch t {
	case "SCALAR": return 1
	case "VEC2": return 2
	case "VEC3": return 3
	case "VEC4": return 4
	}
	return 0
}

// The bytes of element i of an accessor, or nil if out of range.
@(private = "file")
element :: proc(r: Reader, acc: Gltf_Accessor, i: int) -> []byte {
	view_i, has_view := acc.bufferView.?
	if !has_view || view_i < 0 || view_i >= len(r.doc.bufferViews) do return nil
	view := r.doc.bufferViews[view_i]
	if view.buffer < 0 || view.buffer >= len(r.buffers) do return nil
	elem := component_size(acc.componentType) * type_width(acc.type)
	stride := view.byteStride > 0 ? view.byteStride : elem
	start := view.byteOffset + acc.byteOffset + i * stride
	buf := r.buffers[view.buffer]
	if elem == 0 || start < 0 || start + elem > len(buf) do return nil
	return buf[start:][:elem]
}

@(private = "file")
read_component :: proc(b: []byte, t: int, k: int, normalized: bool) -> f32 {
	switch t {
	case 5126: return f32((cast(^f32le)&b[4 * k])^)
	case 5121: v := f32(b[k]); return normalized ? v / 255 : v
	case 5120: v := f32(i8(b[k])); return normalized ? max(v / 127, -1) : v
	case 5123: v := f32((cast(^u16le)&b[2 * k])^); return normalized ? v / 65535 : v
	case 5122: v := f32((cast(^i16le)&b[2 * k])^); return normalized ? max(v / 32767, -1) : v
	case 5125: return f32((cast(^u32le)&b[4 * k])^)
	}
	return 0
}

@(private = "file")
read_floats :: proc(r: Reader, acc: Gltf_Accessor, i: int, out: []f32) -> bool {
	b := element(r, acc, i)
	if b == nil do return false
	for k in 0 ..< min(len(out), type_width(acc.type)) do out[k] = read_component(b, acc.componentType, k, acc.normalized)
	return true
}

@(private = "file")
read_index :: proc(r: Reader, acc: Gltf_Accessor, i: int) -> (int, bool) {
	b := element(r, acc, i)
	if b == nil do return 0, false
	switch acc.componentType {
	case 5121: return int(b[0]), true
	case 5123: return int((cast(^u16le)&b[0])^), true
	case 5125: return int((cast(^u32le)&b[0])^), true
	}
	return 0, false
}

@(private = "file")
node_local :: proc(n: Gltf_Node) -> matrix[4, 4]f32 {
	if m, ok := n.matrix_.?; ok do return transmute(matrix[4, 4]f32)m // column-major, like Odin's matrix
	t := n.translation.? or_else {0, 0, 0}
	q := n.rotation.? or_else {0, 0, 0, 1}
	s := n.scale.? or_else {1, 1, 1}
	rot := linalg.matrix4_from_quaternion(quaternion(w = q[3], x = q[0], y = q[1], z = q[2]))
	return linalg.matrix4_translate(t) * rot * linalg.matrix4_scale(s)
}

load_gltf :: proc(path: string) -> (m: Mesh, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		mesh_load_error = "cannot read the file"
		return
	}
	defer delete(data)

	// GLB: a JSON chunk and an optional binary chunk.
	json_bytes := data
	bin: []byte
	if len(data) >= 20 && (cast(^u32le)&data[0])^ == 0x46546C67 {
		json_len := int((cast(^u32le)&data[12])^)
		if (cast(^u32le)&data[16])^ != 0x4E4F534A || 20 + json_len > len(data) {
			mesh_load_error = "broken .glb file"
			return
		}
		json_bytes = data[20:][:json_len]
		at := 20 + json_len
		if at + 8 <= len(data) && (cast(^u32le)&data[at + 4])^ == 0x004E4942 {
			bin_len := int((cast(^u32le)&data[at])^)
			bin = data[at + 8:][:min(bin_len, len(data) - at - 8)]
		}
	}

	// Everything the JSON needs lives in one arena, freed at the end.
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	alloc := mem.dynamic_arena_allocator(&arena)
	doc: Gltf
	if e := json.unmarshal(json_bytes, &doc, allocator = alloc); e != nil {
		mesh_load_error = fmt.tprintf("glTF JSON error (%v)", e)
		return
	}
	for ext in doc.extensionsRequired {
		mesh_load_error = fmt.tprintf("needs the %s extension, which OzoneUV cannot read", ext)
		return
	}

	// Buffers: the GLB chunk, embedded base64, or files next to the .gltf.
	r := Reader{doc = &doc, buffers = make([][]byte, len(doc.buffers), alloc)}
	dir := filepath.dir(path)
	for buf, i in doc.buffers {
		switch {
		case buf.uri == "":
			r.buffers[i] = bin
		case strings.has_prefix(buf.uri, "data:"):
			comma := strings.index_byte(buf.uri, ',')
			if comma < 0 do continue
			decoded, derr := base64.decode(buf.uri[comma + 1:], allocator = alloc)
			if derr == nil do r.buffers[i] = decoded
		case:
			uri, _ := strings.replace_all(buf.uri, "%20", " ", alloc)
			p, _ := filepath.join({dir, uri}, alloc)
			bytes, rerr := os.read_entire_file(p, alloc)
			if rerr != nil {
				mesh_load_error = fmt.tprintf("missing buffer file %s", buf.uri)
				return
			}
			r.buffers[i] = bytes
		}
	}

	b: Builder
	defer delete(b.index)
	has_uv := true
	normals_ok := true
	missing_buffer := false

	Ctx :: struct { r: Reader, b: ^Builder, has_uv, normals_ok, missing: ^bool, depth: int }
	add_node :: proc(ctx: Ctx, ni: int, parent: matrix[4, 4]f32) {
		doc := ctx.r.doc
		if ni < 0 || ni >= len(doc.nodes) || ctx.depth > 64 do return
		node := doc.nodes[ni]
		world := parent * node_local(node)
		if mi, has_mesh := node.mesh.?; has_mesh && mi >= 0 && mi < len(doc.meshes) {
			normal_m := linalg.transpose(linalg.inverse(linalg.matrix3_from_matrix4(world)))
			flip := linalg.determinant(world) < 0 // mirrored: winding reverses
			// One object per node that shows a mesh (for the export).
			obj := i32(len(ctx.b.mesh.objects))
			name := node.name != "" ? node.name : doc.meshes[mi].name != "" ? doc.meshes[mi].name : fmt.tprintf("mesh_%d", mi)
			append(&ctx.b.mesh.objects, Mesh_Object{name = strings.clone(name), group = strings.clone(doc.meshes[mi].name), world = world})
			for prim in doc.meshes[mi].primitives {
				if (prim.mode.? or_else 4) != 4 do continue // triangles only
				p_i, has_p := prim.attributes["POSITION"]
				if !has_p || p_i >= len(doc.accessors) do continue
				p_acc := doc.accessors[p_i]
				n_i, has_n := prim.attributes["NORMAL"]
				t_i, has_t := prim.attributes["TEXCOORD_0"]
				has_n = has_n && n_i < len(doc.accessors)
				has_t = has_t && t_i < len(doc.accessors)
				if !has_t do ctx.has_uv^ = false
				if !has_n do ctx.normals_ok^ = false
				idx_acc: Gltf_Accessor
				idx_i, indexed := prim.indices.?
				if indexed && idx_i < len(doc.accessors) do idx_acc = doc.accessors[idx_i]
				count := indexed ? idx_acc.count : p_acc.count
				order := flip ? [3]int{0, 2, 1} : [3]int{0, 1, 2}
				mat := i32(prim.material.? or_else -1)
				for c0 := 0; c0 + 2 < count; c0 += 3 {
					append(&ctx.b.mesh.face_material, mat)
					append(&ctx.b.mesh.face_mat, mat)
					append(&ctx.b.mesh.face_object, obj)
					for k in order {
						vi := c0 + k
						if indexed {
							ok: bool
							vi, ok = read_index(ctx.r, idx_acc, c0 + k)
							if !ok { ctx.missing^ = true; return }
						}
						p := [4]f32{0, 0, 0, 1}
						if !read_floats(ctx.r, p_acc, vi, p[:3]) { ctx.missing^ = true; return }
						append(&ctx.b.mesh.indices, builder_add(ctx.b, (world * p).xyz))
						n: [3]f32
						if has_n && read_floats(ctx.r, doc.accessors[n_i], vi, n[:]) do n = linalg.normalize0(normal_m * n)
						append(&ctx.b.mesh.normals, n)
						t: [2]f32
						if has_t do read_floats(ctx.r, doc.accessors[t_i], vi, t[:])
						append(&ctx.b.mesh.uvs, [2]f32{t.x, 1 - t.y}) // glTF's v points down
					}
				}
			}
		}
		for child in node.children do add_node({ctx.r, ctx.b, ctx.has_uv, ctx.normals_ok, ctx.missing, ctx.depth + 1}, child, world)
	}

	ctx := Ctx{r, &b, &has_uv, &normals_ok, &missing_buffer, 0}
	roots: [dynamic]int
	defer delete(roots)
	if len(doc.scenes) > 0 {
		s := clamp(doc.scene.? or_else 0, 0, len(doc.scenes) - 1)
		for n in doc.scenes[s].nodes do append(&roots, n)
	} else {
		// No scene: every node that is nobody's child.
		is_child := make([]bool, len(doc.nodes), alloc)
		for n in doc.nodes do for ch in n.children do if ch >= 0 && ch < len(is_child) do is_child[ch] = true
		for c, i in is_child do if !c do append(&roots, i)
	}
	for n in roots do add_node(ctx, n, linalg.MATRIX4F32_IDENTITY)

	if missing_buffer {
		mesh_destroy(&b.mesh)
		mesh_load_error = "glTF data is missing or compressed (Draco/meshopt are not supported)"
		return {}, false
	}
	// Base colour textures, one per material (from the GLB chunk, a data URI
	// or a file next to the .gltf), for seams along colour edges.
	for mat, mi in doc.materials {
		img: Material_Image
		// For the export: name, base colour, and the texture's file or bytes.
		em := Mesh_Material{name = strings.clone(mat.name != "" ? mat.name : fmt.tprintf("material_%d", mi)), color = mat.pbrMetallicRoughness.baseColorFactor.? or_else 1}
		tex, has_tex := mat.pbrMetallicRoughness.baseColorTexture.?
		if has_tex && tex.index >= 0 && tex.index < len(doc.textures) {
			if s, has_s := doc.textures[tex.index].source.?; has_s && s >= 0 && s < len(doc.images) {
				im := doc.images[s]
				if vi, has_v := im.bufferView.?; has_v && vi >= 0 && vi < len(doc.bufferViews) {
					v := doc.bufferViews[vi]
					if v.buffer >= 0 && v.buffer < len(r.buffers) && v.byteOffset + v.byteLength <= len(r.buffers[v.buffer]) {
						bytes := r.buffers[v.buffer][v.byteOffset:][:v.byteLength]
						img = image_from_bytes(bytes)
						em.embedded = mesh_add_embedded(&b.mesh, bytes)
					}
				} else if strings.has_prefix(im.uri, "data:") {
					if comma := strings.index_byte(im.uri, ','); comma >= 0 {
						decoded, derr := base64.decode(im.uri[comma + 1:], allocator = alloc)
						if derr == nil {
							img = image_from_bytes(decoded)
							em.embedded = mesh_add_embedded(&b.mesh, decoded)
						}
					}
				} else if im.uri != "" {
					uri, _ := strings.replace_all(im.uri, "%20", " ", alloc)
					p, _ := filepath.join({dir, uri}, alloc)
					img = image_from_file(p)
					em.texture = strings.clone(p)
				}
			}
		}
		append(&b.mesh.images, img)
		append(&b.mesh.materials, em)
	}
	for &fm in b.mesh.face_material do if int(fm) >= len(b.mesh.images) do fm = -1
	for &fm in b.mesh.face_mat do if int(fm) >= len(b.mesh.materials) do fm = -1

	if !has_uv do clear(&b.mesh.uvs)
	if !normals_ok do clear(&b.mesh.normals) // computed by mesh_load
	return b.mesh, true
}

// Writes a test .gltf with an embedded buffer (used by the selftest).
save_test_gltf :: proc(path: string, m: Mesh) -> bool {
	n := len(m.indices)
	raw := make([]byte, n * 12 + n * 4, context.temp_allocator)
	for c in 0 ..< n {
		p := m.positions[m.indices[c]]
		mem.copy(&raw[12 * c], &p, 12)
		i := u32le(c)
		mem.copy(&raw[12 * n + 4 * c], &i, 4)
	}
	lo, hi := mesh_bounds(m)
	b64, _ := base64.encode(raw, allocator = context.temp_allocator)
	text := fmt.tprintf(`{{"asset":{{"version":"2.0"}},"scene":0,"scenes":[{{"nodes":[0]}}],
"nodes":[{{"children":[1],"scale":[2,2,2]}},{{"mesh":0,"translation":[1,0,0]}}],
"meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}},"indices":1}}]}}],
"accessors":[{{"bufferView":0,"componentType":5126,"count":%d,"type":"VEC3","min":[%f,%f,%f],"max":[%f,%f,%f]}},
{{"bufferView":1,"componentType":5125,"count":%d,"type":"SCALAR"}}],
"bufferViews":[{{"buffer":0,"byteOffset":0,"byteLength":%d}},{{"buffer":0,"byteOffset":%d,"byteLength":%d}}],
"buffers":[{{"byteLength":%d,"uri":"data:application/octet-stream;base64,%s"}}]}}`,
		n, lo.x, lo.y, lo.z, hi.x, hi.y, hi.z, n, 12 * n, 12 * n, 4 * n, len(raw), b64)
	return os.write_entire_file(path, transmute([]byte)text) == nil
}
