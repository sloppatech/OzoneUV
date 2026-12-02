package ozone

// Alembic (.abc) import and export, our own code (no Alembic library): the
// Ogawa container that Alembic 1.5 and later write, and the parts of the
// AbcGeom schemas a UV unwrapper needs.
//
// Read: every PolyMesh and SubD in the object tree, at the first sample of an
// animated file: positions (P), polygons (.faceIndices, .faceCounts) and the
// "uv" parameter (indexed or not; face-varying or per vertex), put into world
// space through the Xform objects above them (translate, rotate, scale,
// matrix ops; .inherits). Normals, face sets, other UV sets and HDF5-based
// files (Alembic before 1.5) are not read.
//
// Write: one PolyMesh per object under the root, in world space (as OBJ),
// with P, .faceIndices, .faceCounts, .selfBnds, an indexed face-varying "uv"
// and face-varying normals "N". Alembic's polygons wind clockwise, so faces
// are reversed both ways.
//
// Ogawa: a 16-byte header ("Ogawa", frozen byte 0xff, version 0 1, the root
// group's offset), then groups (child count, child offsets; the high bit of an
// offset marks data) and data blocks (size, bytes). All little endian.
// An archive's root group: file version (int32 0), library version (int32),
// the top object, archive metadata, time samplings, indexed metadata. An
// object group: its properties (a compound), its child objects, then the
// children's headers (and 32 bytes of hashes). A compound group: its
// properties, then their headers. A scalar property: one data block per
// sample; an array property: two per sample (values, dimensions); each value
// block starts with a 16-byte key.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private = "file") OG_DATA :: u64(1) << 63

// ---------------------------------------------------------------------------
// Reading

@(private = "file")
Og :: struct { data: []u8 }

@(private = "file")
og_u64 :: proc(o: Og, off: u64) -> (v: u64, ok: bool) {
	if off > u64(len(o.data)) || u64(len(o.data)) - off < 8 do return 0, false
	for k in 0 ..< 8 do v |= u64(o.data[off + u64(k)]) << (8 * uint(k))
	return v, true
}

// A group's children (empty for the empty group, offset 0).
@(private = "file")
og_children :: proc(o: Og, ref: u64) -> []u64 {
	if ref & OG_DATA != 0 || ref == 0 do return nil
	n, ok := og_u64(o, ref)
	if !ok || n > (u64(len(o.data)) - ref) / 8 do return nil
	out := make([]u64, int(n), context.temp_allocator)
	for i in 0 ..< int(n) do out[i], _ = og_u64(o, ref + 8 + 8 * u64(i))
	return out
}

@(private = "file")
og_bytes :: proc(o: Og, ref: u64) -> []u8 {
	if ref & OG_DATA == 0 do return nil
	off := ref & ~OG_DATA
	if off == 0 do return nil
	n, ok := og_u64(o, off)
	if !ok || n > u64(len(o.data)) - off - 8 do return nil
	return o.data[off + 8:][:n]
}

@(private = "file")
Abc_Prop :: struct {
	name, meta: string,
	kind:       int, // 0 compound, 1 scalar, 2 array
	pod, extent: int,
	samples:    int,
	ref:        u64, // its group
}

@(private = "file")
Rd :: struct { b: []u8, pos: int, ok: bool }

@(private = "file")
rd_uint :: proc(r: ^Rd, size: int) -> int {
	if r.pos + size > len(r.b) { r.ok = false; return 0 }
	v := 0
	for k in 0 ..< size do v |= int(r.b[r.pos + k]) << (8 * uint(k))
	r.pos += size
	return v
}

@(private = "file")
rd_str :: proc(r: ^Rd, n: int) -> string {
	if n < 0 || r.pos + n > len(r.b) { r.ok = false; return "" }
	s := string(r.b[r.pos:][:n])
	r.pos += n
	return s
}

@(private = "file")
Abc_File :: struct {
	og:   Og,
	meta: []string, // indexed metadata (0: empty)
}

@(private = "file")
abc_meta_at :: proc(f: ^Abc_File, i: int) -> string { return i >= 0 && i < len(f.meta) ? f.meta[i] : "" }

// The properties of a compound group.
@(private = "file")
abc_props :: proc(f: ^Abc_File, ref: u64) -> []Abc_Prop {
	ch := og_children(f.og, ref)
	if len(ch) == 0 || ch[len(ch) - 1] & OG_DATA == 0 do return nil
	r := Rd{b = og_bytes(f.og, ch[len(ch) - 1]), ok = true}
	out := make([dynamic]Abc_Prop, context.temp_allocator)
	for r.ok && r.pos < len(r.b) {
		info := rd_uint(&r, 4)
		hints := [4]int{1, 2, 4, 4}
		hint := hints[(info >> 2) & 3]
		p: Abc_Prop
		ptype := info & 3
		p.kind = ptype == 0 ? 0 : ptype == 1 ? 1 : 2
		if p.kind != 0 {
			p.pod = (info >> 4) & 0xf
			p.extent = (info >> 12) & 0xff
			p.samples = rd_uint(&r, hint)
			if info & 0x200 != 0 { _ = rd_uint(&r, hint); _ = rd_uint(&r, hint) } // first / last changed
			if info & 0x100 != 0 do _ = rd_uint(&r, hint) // time sampling index
		}
		p.name = rd_str(&r, rd_uint(&r, hint))
		mi := (info >> 20) & 0xff
		p.meta = mi == 0xff ? rd_str(&r, rd_uint(&r, hint)) : abc_meta_at(f, mi)
		if !r.ok do break
		i := len(out)
		if i < len(ch) - 1 do p.ref = ch[i]
		append(&out, p)
	}
	return out[:]
}

@(private = "file")
abc_find :: proc(props: []Abc_Prop, name: string) -> (Abc_Prop, bool) {
	for p in props do if p.name == name do return p, true
	return {}, false
}

// The first sample's values (after the 16-byte key).
@(private = "file")
abc_sample0 :: proc(f: ^Abc_File, p: Abc_Prop) -> []u8 {
	if p.kind == 0 || p.samples == 0 do return nil
	ch := og_children(f.og, p.ref)
	if len(ch) == 0 do return nil
	b := og_bytes(f.og, ch[0])
	return len(b) >= 16 ? b[16:] : nil
}

@(private = "file")
meta_get :: proc(meta, key: string) -> string {
	rest := meta
	for kv in strings.split_iterator(&rest, ";") {
		eq := strings.index_byte(kv, '=')
		if eq > 0 && kv[:eq] == key do return kv[eq + 1:]
	}
	return ""
}

@(private = "file")
le_f32 :: proc(b: []u8, i: int) -> f32 { return transmute(f32)(u32(b[4 * i]) | u32(b[4 * i + 1]) << 8 | u32(b[4 * i + 2]) << 16 | u32(b[4 * i + 3]) << 24) }
@(private = "file")
le_i32 :: proc(b: []u8, i: int) -> i32 { return i32(u32(b[4 * i]) | u32(b[4 * i + 1]) << 8 | u32(b[4 * i + 2]) << 16 | u32(b[4 * i + 3]) << 24) }
@(private = "file")
le_f64 :: proc(b: []u8, i: int) -> f64 {
	v: u64
	for k in 0 ..< 8 do v |= u64(b[8 * i + k]) << (8 * uint(k))
	return transmute(f64)v
}

// An Xform object's local matrix (column vectors) and whether it inherits.
@(private = "file")
abc_xform :: proc(f: ^Abc_File, props: []Abc_Prop) -> (m: matrix[4, 4]f64, inherits: bool) {
	m, inherits = linalg.MATRIX4F64_IDENTITY, true
	xf, ok := abc_find(props, ".xform")
	if !ok || xf.kind != 0 do return
	xp := abc_props(f, xf.ref)
	if ih, has := abc_find(xp, ".inherits"); has {
		if b := abc_sample0(f, ih); len(b) >= 1 do inherits = b[0] != 0
	}
	opp, has_ops := abc_find(xp, ".ops")
	valp, has_vals := abc_find(xp, ".vals")
	if !has_ops || !has_vals do return
	ops := abc_sample0(f, opp)
	vb := abc_sample0(f, valp)
	nv := len(vb) / 8
	at := 0
	val :: proc(vb: []u8, nv: int, i: int) -> f64 { return i < nv ? le_f64(vb, i) : 0 }
	for op in ops {
		t: matrix[4, 4]f64 = linalg.MATRIX4F64_IDENTITY
		switch op >> 4 {
		case 0: // scale
			t[0, 0], t[1, 1], t[2, 2] = val(vb, nv, at), val(vb, nv, at + 1), val(vb, nv, at + 2); at += 3
		case 1: // translate
			t[0, 3], t[1, 3], t[2, 3] = val(vb, nv, at), val(vb, nv, at + 1), val(vb, nv, at + 2); at += 3
		case 2: // rotate: axis, angle in degrees
			axis := [3]f64{val(vb, nv, at), val(vb, nv, at + 1), val(vb, nv, at + 2)}
			ang := val(vb, nv, at + 3) * math.PI / 180
			at += 4
			if linalg.length(axis) > 0 do t = linalg.matrix4_rotate_f64(ang, linalg.normalize(axis))
		case 3: // matrix: 16 values, row-vector convention (Imath) -> transposed
			for row in 0 ..< 4 do for col in 0 ..< 4 do t[col, row] = val(vb, nv, at + 4 * row + col)
			at += 16
		case 4, 5, 6: // rotate X / Y / Z
			axis: [3]f64
			axis[(op >> 4) - 4] = 1
			t = linalg.matrix4_rotate_f64(val(vb, nv, at) * math.PI / 180, axis)
			at += 1
		}
		m = m * t // the first op is outermost
	}
	return
}

@(private = "file")
Abc_Load :: struct {
	b:       ^Builder,
	has_uv:  bool,
	any_uv:  bool,
	polys:   i32,
	meshes:  int,
}

@(private = "file")
abc_mesh :: proc(f: ^Abc_File, ld: ^Abc_Load, name: string, props: []Abc_Prop, world: matrix[4, 4]f64) {
	geom, ok := abc_find(props, ".geom")
	if !ok || geom.kind != 0 do return
	gp := abc_props(f, geom.ref)
	pp, ok1 := abc_find(gp, "P")
	fip, ok2 := abc_find(gp, ".faceIndices")
	fcp, ok3 := abc_find(gp, ".faceCounts")
	if !ok1 || !ok2 || !ok3 do return
	P := abc_sample0(f, pp)
	FI := abc_sample0(f, fip)
	FC := abc_sample0(f, fcp)
	np, nfi, nfc := len(P) / 12, len(FI) / 4, len(FC) / 4
	if np == 0 || nfc == 0 do return
	// UVs: "uv", an array (values) or a compound (.vals and .indices); per
	// face corner (fvr / fv) or per vertex (vtx / var).
	uv_vals: []u8
	uv_idx: []u8
	per_vertex := false
	if up, has := abc_find(gp, "uv"); has {
		scope := meta_get(up.meta, "geoScope")
		per_vertex = scope == "vtx" || scope == "var"
		if up.kind == 0 {
			cp := abc_props(f, up.ref)
			if vp, hv := abc_find(cp, ".vals"); hv do uv_vals = abc_sample0(f, vp)
			if ip, hi := abc_find(cp, ".indices"); hi do uv_idx = abc_sample0(f, ip)
		} else if up.kind == 2 {
			uv_vals = abc_sample0(f, up)
		}
	}
	n_uv := len(uv_vals) / 8
	uv_count := uv_idx != nil ? len(uv_idx) / 4 : n_uv
	if uv_count != (per_vertex ? np : nfi) do n_uv = 0 // doesn't match the mesh: none
	has_uv := n_uv > 0
	if has_uv do ld.any_uv = true
	else do ld.has_uv = false
	m := &ld.b.mesh
	obj := i32(len(m.objects))
	append(&m.objects, Mesh_Object{name = strings.clone(name), group = strings.clone(name), world = (matrix[4, 4]f32)(world)})
	uv_at :: proc(uv_vals, uv_idx: []u8, n_uv, i: int) -> [2]f32 {
		j := i
		if uv_idx != nil do j = int(le_i32(uv_idx, i))
		if j < 0 || j >= n_uv do return {}
		return {le_f32(uv_vals, 2 * j), le_f32(uv_vals, 2 * j + 1)}
	}
	at := 0
	for fc in 0 ..< nfc {
		cnt := int(le_i32(FC, fc))
		if cnt < 0 || at + cnt > nfi do break
		defer at += cnt
		if cnt < 3 do continue
		ld.polys += 1
		// Clockwise in the file: corners taken in reverse.
		corner :: proc(at, cnt, k: int) -> int { return at + (cnt - 1 - k) }
		for k in 1 ..< cnt - 1 {
			append(&m.face_poly, ld.polys)
			append(&m.face_object, obj)
			for c in ([3]int{0, k, k + 1}) {
				ci := corner(at, cnt, c)
				vi := int(le_i32(FI, ci))
				p: [3]f64
				if vi >= 0 && vi < np do p = {f64(le_f32(P, 3 * vi)), f64(le_f32(P, 3 * vi + 1)), f64(le_f32(P, 3 * vi + 2))}
				wp := world * [4]f64{p.x, p.y, p.z, 1}
				append(&m.indices, builder_add(ld.b, {f32(wp.x), f32(wp.y), f32(wp.z)}))
				append(&m.uvs, has_uv ? uv_at(uv_vals, uv_idx, n_uv, per_vertex ? vi : ci) : [2]f32{})
			}
		}
	}
	ld.meshes += 1
}

@(private = "file")
abc_object :: proc(f: ^Abc_File, ld: ^Abc_Load, ref: u64, name, meta: string, parent: matrix[4, 4]f64, depth: int) {
	if depth > 64 do return
	ch := og_children(f.og, ref)
	if len(ch) == 0 do return
	props := abc_props(f, ch[0])
	world := parent
	schema := meta_get(meta, "schema")
	switch {
	case strings.has_prefix(schema, "AbcGeom_Xform"):
		local, inherits := abc_xform(f, props)
		world = inherits ? parent * local : local
	case strings.has_prefix(schema, "AbcGeom_PolyMesh"), strings.has_prefix(schema, "AbcGeom_SubD"):
		abc_mesh(f, ld, name, props, world)
	}
	// The children's headers: the last child, without its 32 bytes of hashes.
	if len(ch) < 2 || ch[len(ch) - 1] & OG_DATA == 0 do return
	hb := og_bytes(f.og, ch[len(ch) - 1])
	if len(hb) < 32 do return
	r := Rd{b = hb[:len(hb) - 32], ok = true}
	i := 0
	for r.ok && r.pos < len(r.b) {
		cname := rd_str(&r, rd_uint(&r, 4))
		mi := rd_uint(&r, 1)
		cmeta := mi == 0xff ? rd_str(&r, rd_uint(&r, 4)) : abc_meta_at(f, mi)
		if !r.ok || 1 + i >= len(ch) - 1 do break
		abc_object(f, ld, ch[1 + i], cname, cmeta, world, depth + 1)
		i += 1
	}
}

load_abc :: proc(path: string) -> (m: Mesh, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil { mesh_load_error = "cannot read the file"; return }
	defer delete(data)
	if len(data) < 16 || string(data[:5]) != "Ogawa" {
		mesh_load_error = len(data) >= 8 && data[1] == 'H' && data[2] == 'D' && data[3] == 'F' ? "Alembic: an HDF5 file (Alembic before 1.5); re-export it as Ogawa" : "Alembic: not an Ogawa file"
		return
	}
	f := Abc_File{og = {data}}
	root, _ := og_u64(f.og, 8)
	top := og_children(f.og, root)
	if len(top) < 3 { mesh_load_error = "Alembic: the archive is incomplete"; return }
	// Indexed metadata: (size byte, text) each; index 0 is empty.
	metas := make([dynamic]string, context.temp_allocator)
	append(&metas, "")
	if len(top) > 5 {
		r := Rd{b = og_bytes(f.og, top[5]), ok = true}
		for r.ok && r.pos < len(r.b) do append(&metas, rd_str(&r, rd_uint(&r, 1)))
	}
	f.meta = metas[:]
	b: Builder
	defer delete(b.index)
	ld := Abc_Load{b = &b, has_uv = true}
	abc_object(&f, &ld, top[2], "ABC", "", linalg.MATRIX4F64_IDENTITY, 0)
	if ld.meshes == 0 {
		mesh_destroy(&b.mesh)
		mesh_load_error = "Alembic: no PolyMesh or SubD in the file"
		return
	}
	if !ld.any_uv || !ld.has_uv do clear(&b.mesh.uvs) // UVs only when every mesh has them
	return b.mesh, true
}

// ---------------------------------------------------------------------------
// Writing

@(private = "file")
Ow :: struct { buf: [dynamic]u8 }

@(private = "file")
ow_u64 :: proc(w: ^Ow, v: u64) { for k in 0 ..< 8 do append(&w.buf, u8(v >> (8 * uint(k)))) }
@(private = "file")
ow_u32 :: proc(b: ^[dynamic]u8, v: u32) { append(b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)) }

@(private = "file")
ow_data :: proc(w: ^Ow, parts: ..[]u8) -> u64 {
	n := 0
	for p in parts do n += len(p)
	if n == 0 do return OG_DATA
	off := u64(len(w.buf))
	ow_u64(w, u64(n))
	for p in parts do append(&w.buf, ..p)
	return off | OG_DATA
}

@(private = "file")
ow_group :: proc(w: ^Ow, children: []u64) -> u64 {
	off := u64(len(w.buf))
	ow_u64(w, u64(len(children)))
	for c in children do ow_u64(w, c)
	return off
}

// A sample's 16-byte key: two FNV-1a hashes of its type and bytes (readers
// use keys to share identical samples, so different data needs different keys).
@(private = "file")
sample_key :: proc(pod, extent: int, b: []u8) -> [16]u8 {
	h1, h2 := u64(0xcbf29ce484222325), u64(0x84222325cbf29ce4)
	mix :: proc(h: ^u64, x: u8) { h^ = (h^ ~ u64(x)) * 0x100000001b3 }
	mix(&h1, u8(pod)); mix(&h1, u8(extent)); mix(&h2, u8(extent)); mix(&h2, u8(pod))
	for x in b { mix(&h1, x); mix(&h2, x ~ 0x5a) }
	k: [16]u8
	for i in 0 ..< 8 { k[i] = u8(h1 >> (8 * uint(i))); k[8 + i] = u8(h2 >> (8 * uint(i))) }
	return k
}

@(private = "file")
POD_I32 :: 6
@(private = "file")
POD_U32 :: 5
@(private = "file")
POD_F32 :: 10
@(private = "file")
POD_F64 :: 11

// A compound being built: its properties' groups and headers.
@(private = "file")
Ow_Compound :: struct { children: [dynamic]u64, headers: [dynamic]u8 }

@(private = "file")
header_name_meta :: proc(h: ^[dynamic]u8, name, meta: string) {
	ow_u32(h, u32(len(name))); append(h, ..transmute([]u8)name)
	if meta != "" { ow_u32(h, u32(len(meta))); append(h, ..transmute([]u8)meta) }
}

// A scalar (array = false) or array property with one sample.
@(private = "file")
add_prop :: proc(w: ^Ow, c: ^Ow_Compound, name, meta: string, array: bool, pod, extent: int, values: []u8) {
	key := sample_key(pod, extent, values)
	sample: [2]u64
	n := 1
	sample[0] = len(values) == 0 ? OG_DATA : ow_data(w, key[:], values)
	if array { sample[1] = OG_DATA; n = 2 } // rank 1: dimensions follow from the size
	append(&c.children, ow_group(w, sample[:n]))
	info := u32(array ? 2 : 1) | 2 << 2 | u32(pod) << 4 | 0x200 | u32(extent) << 12 | (meta != "" ? 0xff : 0) << 20
	if array do info |= 0x400 // homogenous
	ow_u32(&c.headers, info)
	ow_u32(&c.headers, 1) // one sample
	ow_u32(&c.headers, 0); ow_u32(&c.headers, 0) // first and last changed: constant
	header_name_meta(&c.headers, name, meta)
}

@(private = "file")
end_compound :: proc(w: ^Ow, c: ^Ow_Compound) -> u64 {
	append(&c.children, ow_data(w, c.headers[:]))
	return ow_group(w, c.children[:])
}

@(private = "file")
add_compound :: proc(w: ^Ow, parent: ^Ow_Compound, name, meta: string, group: u64) {
	append(&parent.children, group)
	ow_u32(&parent.headers, 2 << 2 | (meta != "" ? 0xff : 0) << 20)
	header_name_meta(&parent.headers, name, meta)
}

@(private = "file")
bytes_of :: proc(s: []$T) -> []u8 { return ([^]u8)(raw_data(s))[:len(s) * size_of(T)] }

save_abc :: proc(path: string, m: Mesh, uvs: [][2]f32, uv_index: []u32, opt: Export_Options = {}) -> bool {
	p := export_prepare(m, uvs, uv_index, opt)
	w: Ow
	defer delete(w.buf)
	append(&w.buf, 'O', 'g', 'a', 'w', 'a', 0xff, 0, 1)
	ow_u64(&w, 0) // the root group's offset, set at the end
	has_n := len(m.normals) == len(m.indices)
	objects := make([dynamic]u64, context.temp_allocator)
	child_headers := make([dynamic]u8, context.temp_allocator)
	names := make(map[string]bool, 16, context.temp_allocator)
	for o, oi in p.objects {
		// Faces: whole polygons where both UV sets allow, else triangles; reversed (clockwise).
		vmap := make(map[u32]i32, 1024, context.temp_allocator)
		umap := make(map[u32]u32, 1024, context.temp_allocator)
		P := make([dynamic][3]f32, context.temp_allocator)
		UV := make([dynamic][2]f32, context.temp_allocator)
		FI := make([dynamic]i32, context.temp_allocator)
		FC := make([dynamic]i32, context.temp_allocator)
		UI := make([dynamic]u32, context.temp_allocator)
		N := make([dynamic][3]f32, context.temp_allocator)
		lo, hi := [3]f64{math.F64_MAX, math.F64_MAX, math.F64_MAX}, [3]f64{-math.F64_MAX, -math.F64_MAX, -math.F64_MAX}
		face :: proc(m: Mesh, p: Export_Prep, corners: []int, has_n: bool, vmap: ^map[u32]i32, umap: ^map[u32]u32, P: ^[dynamic][3]f32, UV: ^[dynamic][2]f32, FI, FC: ^[dynamic]i32, UI: ^[dynamic]u32, N: ^[dynamic][3]f32, lo, hi: ^[3]f64) {
			for k := len(corners) - 1; k >= 0; k -= 1 {
				c := corners[k]
				v := m.indices[c]
				id, found := vmap[v]
				if !found {
					id = i32(len(P))
					vmap[v] = id
					pos := m.positions[v]
					append(P, pos)
					for a in 0 ..< 3 { lo[a] = min(lo[a], f64(pos[a])); hi[a] = max(hi[a], f64(pos[a])) }
				}
				append(FI, id)
				u := p.uv_index[c]
				uid, ufound := umap[u]
				if !ufound { uid = u32(len(UV)); umap[u] = uid; append(UV, p.uvs[u]) }
				append(UI, uid)
				if has_n do append(N, m.normals[c])
			}
			append(FC, i32(len(corners)))
		}
		for r in p.polys[o.first:o.end] {
			if corners := export_polygon(m, p, r); corners != nil {
				face(m, p, corners, has_n, &vmap, &umap, &P, &UV, &FI, &FC, &UI, &N, &lo, &hi)
			} else {
				for t in r.x ..< r.y do face(m, p, {3 * t, 3 * t + 1, 3 * t + 2}, has_n, &vmap, &umap, &P, &UV, &FI, &FC, &UI, &N, &lo, &hi)
			}
		}
		if len(FC) == 0 do continue
		// .geom
		geom: Ow_Compound
		geom.children = make([dynamic]u64, context.temp_allocator)
		geom.headers = make([dynamic]u8, context.temp_allocator)
		add_prop(&w, &geom, "P", "interpretation=point", true, POD_F32, 3, bytes_of(P[:]))
		add_prop(&w, &geom, ".faceIndices", "", true, POD_I32, 1, bytes_of(FI[:]))
		add_prop(&w, &geom, ".faceCounts", "", true, POD_I32, 1, bytes_of(FC[:]))
		bounds := [6]f64{lo.x, lo.y, lo.z, hi.x, hi.y, hi.z}
		add_prop(&w, &geom, ".selfBnds", "interpretation=box", false, POD_F64, 6, bytes_of(bounds[:]))
		uvc: Ow_Compound
		uvc.children = make([dynamic]u64, context.temp_allocator)
		uvc.headers = make([dynamic]u8, context.temp_allocator)
		UV_META :: "arrayExtent=1;geoScope=fvr;interpretation=vector;isGeomParam=true;podExtent=2;podName=float32_t"
		add_prop(&w, &uvc, ".vals", UV_META, true, POD_F32, 2, bytes_of(UV[:]))
		add_prop(&w, &uvc, ".indices", "", true, POD_U32, 1, bytes_of(UI[:]))
		add_compound(&w, &geom, "uv", UV_META, end_compound(&w, &uvc))
		if has_n do add_prop(&w, &geom, "N", "arrayExtent=1;geoScope=fvr;interpretation=normal;isGeomParam=true;podExtent=3;podName=float32_t", true, POD_F32, 3, bytes_of(N[:]))
		geom_group := end_compound(&w, &geom)
		props: Ow_Compound
		props.children = make([dynamic]u64, context.temp_allocator)
		props.headers = make([dynamic]u8, context.temp_allocator)
		add_compound(&w, &props, ".geom", "schema=AbcGeom_PolyMesh_v1;schemaBaseType=AbcGeom_GeomBase_v1", geom_group)
		props_group := end_compound(&w, &props)
		no_children: [32]u8 // no child objects: only the two hashes
		obj := ow_group(&w, {props_group, ow_data(&w, no_children[:])})
		append(&objects, obj)
		// A unique name without "/".
		name, _ := strings.replace_all(export_object_name(o, oi), "/", "_", context.temp_allocator)
		if name == "" do name = "mesh"
		base := name
		for k := 2; (name in names); k += 1 do name = fmt.tprintf("%s_%d", base, k)
		names[name] = true
		meta := "schema=AbcGeom_PolyMesh_v1;schemaBaseType=AbcGeom_GeomBase_v1;schemaObjTitle=AbcGeom_PolyMesh_v1:.geom"
		ow_u32(&child_headers, u32(len(name))); append(&child_headers, ..transmute([]u8)name)
		append(&child_headers, 0xff)
		ow_u32(&child_headers, u32(len(meta))); append(&child_headers, ..transmute([]u8)meta)
	}
	if len(objects) == 0 do return false
	for _ in 0 ..< 32 do append(&child_headers, 0) // hashes
	// The top object: no properties, the meshes, their headers.
	top := make([dynamic]u64, context.temp_allocator)
	append(&top, ow_group(&w, {}))
	append(&top, ..objects[:])
	append(&top, ow_data(&w, child_headers[:]))
	top_group := ow_group(&w, top[:])
	i32b :: proc(v: i32) -> [4]u8 { return transmute([4]u8)v }
	file_version, lib_version := i32b(0), i32b(10709)
	ts := make([dynamic]u8, context.temp_allocator) // one time sampling: identity (max sample 1, 1 s per cycle, time 0)
	ow_u32(&ts, 1)
	one, zero := transmute([8]u8)f64(1), transmute([8]u8)f64(0)
	append(&ts, ..one[:]); ow_u32(&ts, 1); append(&ts, ..zero[:])
	archive_meta := "_ai_Application=OzoneUV"
	root := ow_group(&w, {ow_data(&w, file_version[:]), ow_data(&w, lib_version[:]), top_group, ow_data(&w, transmute([]u8)archive_meta), ow_data(&w, ts[:]), OG_DATA})
	for k in 0 ..< 8 do w.buf[8 + k] = u8(root >> (8 * uint(k)))
	return os.write_entire_file(path, w.buf[:]) == nil
}

alembic_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("Alembic")
	// A cube of quads with a UV per corner, written and read back.
	cube: Mesh
	defer mesh_destroy(&cube)
	quads := [6][4][3]f32{
		{{0, 0, 0}, {0, 1, 0}, {1, 1, 0}, {1, 0, 0}}, {{0, 0, 1}, {1, 0, 1}, {1, 1, 1}, {0, 1, 1}},
		{{0, 0, 0}, {1, 0, 0}, {1, 0, 1}, {0, 0, 1}}, {{0, 1, 0}, {0, 1, 1}, {1, 1, 1}, {1, 1, 0}},
		{{0, 0, 0}, {0, 0, 1}, {0, 1, 1}, {0, 1, 0}}, {{1, 0, 0}, {1, 1, 0}, {1, 1, 1}, {1, 0, 1}},
	}
	b: Builder
	defer delete(b.index)
	uvs := make([dynamic][2]f32, context.temp_allocator)
	uv_index := make([dynamic]u32, context.temp_allocator)
	for qi in 0 ..< 6 do for c in 0 ..< 4 do append(&uvs, [2]f32{f32(qi) / 6 + 0.1 * f32(c % 2), 0.1 * f32(c / 2)})
	for q, qi in quads {
		for k in 1 ..< 3 {
			append(&b.mesh.face_poly, i32(qi + 1))
			for c in ([3]int{0, k, k + 1}) {
				append(&b.mesh.indices, builder_add(&b, q[c]))
				append(&uv_index, u32(4 * qi + c))

			}
		}
	}
	cube = b.mesh
	compute_smooth_normals(&cube)
	polygons_finish(&cube)
	dir := os.temp_directory(context.temp_allocator) or_else "."
	path, _ := filepath.join({dir, "ozone_abc_test.abc"}, context.temp_allocator)
	defer os.remove(path)
	saved := save_abc(path, cube, uvs[:], uv_index[:])
	back, ok := load_abc(path)
	defer mesh_destroy(&back)
	worst: f32
	if ok && len(back.uvs) == len(back.indices) && len(back.indices) == len(cube.indices) {
		// Same triangles: each read corner's UV is that of the same position in the cube.
		for c in 0 ..< len(back.indices) {
			pos := back.positions[back.indices[c]]
			best := f32(1e9)
			for c2 in 0 ..< len(cube.indices) do if cube.positions[cube.indices[c2]] == pos do best = min(best, linalg.length(uvs[uv_index[c2]] - back.uvs[c]))
			worst = max(worst, best)
		}
	} else do worst = 1e9
	same_winding := true
	if ok do for t in 0 ..< triangle_count(back) {
		a, bb, c := back.positions[back.indices[3 * t]], back.positions[back.indices[3 * t + 1]], back.positions[back.indices[3 * t + 2]]
		n := linalg.cross(bb - a, c - a)
		ctr := (a + bb + c) / 3 - {0.5, 0.5, 0.5}
		if linalg.dot(n, ctr) <= 0 do same_winding = false // outward, as written
	}
	polys := 0
	if ok do for t in 0 ..< len(back.face_poly) do if t == 0 || back.face_poly[t] != back.face_poly[t - 1] do polys += 1
	check(failures, saved && ok && len(back.positions) == 8 && polys == 6 && worst < 1e-6 && same_winding,
		"cube of quads written and read back: %d vertices, %d polygons, UV error %.1e, winding kept %v (%s)", len(back.positions), polys, worst, same_winding, ok ? "" : mesh_load_error)
}
