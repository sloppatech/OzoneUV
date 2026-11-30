package ozone

// The seam brush's marks, kept with the mesh: <model file>.ozoneuv next to
// it, written when an unwrap starts and when the result is saved, read when
// the model is opened again (GUI and CLI). Edges and faces are named by their
// corners' positions, matched within 1e-5 of the model's size, so they are
// found again whatever order a loader gives the vertices, after the model is
// saved with UVs (split vertices share their position) and after a format
// rounds the positions (OBJ keeps 6 decimals).
//   cut  x y z  x y z          a painted seam
//   keep x y z  x y z  x y z   a face painted Keep

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

seam_marks_path :: proc(mesh_path: string, allocator := context.temp_allocator) -> string {
	return strings.concatenate({mesh_path, ".ozoneuv"}, allocator)
}

// Writes the marks, and `extra` lines (the GUI's pinned charts, chartedit.odin);
// with nothing to write, removes the file (if any). False on a write error.
seam_marks_save :: proc(path: string, m: Mesh, marks: Seam_Marks, extra := "") -> bool {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, "# OzoneUV seam brush marks\n")
	P :: proc(sb: ^strings.Builder, p: [3]f32) { fmt.sbprintf(sb, " %.9g %.9g %.9g", p.x, p.y, p.z) }
	any := false
	seen := make(map[[2]u32]bool, 64, context.temp_allocator)
	if len(marks.cut) == len(m.indices) do for c in 0 ..< len(m.indices) {
		if !marks.cut[c] do continue
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		k := [2]u32{min(va, vb), max(va, vb)}
		if k in seen do continue
		seen[k] = true
		strings.write_string(&sb, "cut")
		P(&sb, m.positions[va]); P(&sb, m.positions[vb])
		strings.write_byte(&sb, '\n')
		any = true
	}
	if len(marks.keep) == triangle_count(m) do for t in 0 ..< triangle_count(m) {
		if !marks.keep[t] do continue
		strings.write_string(&sb, "keep")
		for k in 0 ..< 3 do P(&sb, m.positions[m.indices[3 * t + k]])
		strings.write_byte(&sb, '\n')
		any = true
	}
	if extra != "" {
		strings.write_string(&sb, extra)
		any = true
	}
	if !any {
		if os.exists(path) do _ = os.remove(path)
		return true
	}
	return os.write_entire_file(path, sb.buf[:]) == nil
}

// Vertices that share a position (within tol) get one id; points are looked up the same way.
@(private = "file")
Welder :: struct {
	tol:   f64,
	cells: map[[3]i64][dynamic]i32, // cell -> ids
	rep:   [dynamic][3]f64,         // id -> position
}

@(private = "file")
weld_find :: proc(w: ^Welder, p: [3]f64, add: bool) -> i32 {
	k := [3]i64{i64(math.floor(p.x / w.tol)), i64(math.floor(p.y / w.tol)), i64(math.floor(p.z / w.tol))}
	best, best_d := i32(-1), w.tol
	for dx in -1 ..= 1 do for dy in -1 ..= 1 do for dz in -1 ..= 1 {
		if list, ok := w.cells[{k.x + i64(dx), k.y + i64(dy), k.z + i64(dz)}]; ok do for id in list {
			if d := linalg.length(w.rep[id] - p); d <= best_d { best, best_d = id, d }
		}
	}
	if best >= 0 || !add do return best
	id := i32(len(w.rep))
	append(&w.rep, p)
	if !(k in w.cells) do w.cells[k] = make([dynamic]i32, context.temp_allocator)
	append(&w.cells[k], id)
	return id
}

// Reads marks for `m` (cut per corner, keep per face). ok is false when there
// is no file; `found` of `total` marks matched the mesh.
seam_marks_load :: proc(path: string, m: Mesh) -> (marks: Seam_Marks, found, total: int, ok: bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	lo, hi := mesh_bounds(m)
	w := Welder{tol = max(1e-5 * f64(linalg.length(hi - lo)), 1e-6)}
	w.cells = make(map[[3]i64][dynamic]i32, len(m.positions), context.temp_allocator)
	w.rep = make([dynamic][3]f64, context.temp_allocator)
	id_of := make([]i32, len(m.positions), context.temp_allocator)
	for p, v in m.positions do id_of[v] = weld_find(&w, linalg.array_cast(p, f64), true)
	cuts := make(map[[2]i32]bool, 256, context.temp_allocator)
	keeps := make(map[[3]i32]bool, 256, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.fields(line, context.temp_allocator)
		if len(f) == 0 || strings.has_prefix(f[0], "#") do continue
		n := f[0] == "cut" ? 2 : f[0] == "keep" ? 3 : 0
		if n == 0 || len(f) != 3 * n + 1 do continue
		total += 1
		ids: [3]i32
		good := true
		for i in 0 ..< n {
			q: [3]f64
			for j in 0 ..< 3 { x, xok := strconv.parse_f64(f[1 + 3 * i + j]); if !xok do good = false; q[j] = x }
			ids[i] = good ? weld_find(&w, q, false) : -1
			if ids[i] < 0 do good = false
		}
		if !good do continue
		if n == 2 do cuts[{min(ids[0], ids[1]), max(ids[0], ids[1])}] = true
		else { s := ids; slice.sort(s[:]); keeps[s] = true }
	}
	marks = {cut = make([]bool, len(m.indices)), keep = make([]bool, triangle_count(m)), version = 1}
	hit := make(map[[2]i32]bool, len(cuts), context.temp_allocator)
	for c in 0 ..< len(m.indices) {
		a, b := id_of[m.indices[c]], id_of[m.indices[c - c % 3 + (c + 1) % 3]]
		key := [2]i32{min(a, b), max(a, b)}
		if key in cuts { marks.cut[c] = true; hit[key] = true }
	}
	hit_keep := make(map[[3]i32]bool, len(keeps), context.temp_allocator)
	for t in 0 ..< triangle_count(m) {
		s := [3]i32{id_of[m.indices[3 * t]], id_of[m.indices[3 * t + 1]], id_of[m.indices[3 * t + 2]]}
		slice.sort(s[:])
		if s in keeps { marks.keep[t] = true; hit_keep[s] = true }
	}
	found = len(hit) + len(hit_keep)
	ok = true
	return
}

// The GUI's pinned charts (chartedit.odin) from the same file: lines
//   pin <n>  x y z u v  x y z u v  x y z u v
// one per face of pin n. A face is found by its corners' positions (as for
// "keep"); each corner gets the UV stored with its position. A pin keeps the
// faces that were found. `found` of `total` face lines matched.
chart_pins_load :: proc(path: string, m: Mesh) -> (pins: [dynamic]Chart_Pin, found, total: int) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	lo, hi := mesh_bounds(m)
	w := Welder{tol = max(1e-5 * f64(linalg.length(hi - lo)), 1e-6)}
	w.cells = make(map[[3]i64][dynamic]i32, len(m.positions), context.temp_allocator)
	w.rep = make([dynamic][3]f64, context.temp_allocator)
	id_of := make([]i32, len(m.positions), context.temp_allocator)
	for p, v in m.positions do id_of[v] = weld_find(&w, linalg.array_cast(p, f64), true)
	// Faces of the mesh by their sorted corner ids.
	face_of := make(map[[3]i32]i32, triangle_count(m), context.temp_allocator)
	for t in 0 ..< triangle_count(m) {
		s := [3]i32{id_of[m.indices[3 * t]], id_of[m.indices[3 * t + 1]], id_of[m.indices[3 * t + 2]]}
		slice.sort(s[:])
		face_of[s] = i32(t)
	}
	Face_Uv :: struct { face: i32, uvs: [3][2]f32 }
	groups := make(map[int][dynamic]Face_Uv, 16, context.temp_allocator)
	order := make([dynamic]int, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.fields(line, context.temp_allocator)
		if len(f) != 17 || f[0] != "pin" do continue
		total += 1
		n, nok := strconv.parse_int(f[1])
		if !nok do continue
		ids: [3]i32
		uv_of_id: [3][2]f32
		good := true
		for i in 0 ..< 3 {
			v: [5]f64
			for j in 0 ..< 5 { x, xok := strconv.parse_f64(f[2 + 5 * i + j]); if !xok do good = false; v[j] = x }
			if !good do break
			ids[i] = weld_find(&w, {v[0], v[1], v[2]}, false)
			uv_of_id[i] = {f32(v[3]), f32(v[4])}
			if ids[i] < 0 do good = false
		}
		if !good do continue
		s := ids
		slice.sort(s[:])
		face, has := face_of[s]
		if !has do continue
		fu := Face_Uv{face = face}
		for k in 0 ..< 3 {
			id := id_of[m.indices[3 * int(face) + k]]
			for i in 0 ..< 3 do if ids[i] == id do fu.uvs[k] = uv_of_id[i]
		}
		if !(n in groups) { groups[n] = make([dynamic]Face_Uv, context.temp_allocator); append(&order, n) }
		append(&groups[n], fu)
		found += 1
	}
	for n in order {
		g := groups[n]
		slice.sort_by(g[:], proc(a, b: Face_Uv) -> bool { return a.face < b.face })
		p := Chart_Pin{faces = make([]i32, len(g)), uvs = make([][2]f32, 3 * len(g))}
		for fu, i in g {
			p.faces[i] = fu.face
			for k in 0 ..< 3 do p.uvs[3 * i + k] = fu.uvs[k]
		}
		append(&pins, p)
	}
	return
}
