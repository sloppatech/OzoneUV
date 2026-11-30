package ozone

// Diagnostics for the CLI, switched on by environment variables:
//   OZONE_WORST=1    the most distorted faces with their areas and charts
//   OZONE_SCALES=1   every chart's UV/3D area ratio after packing
//   OZONE_PREPACK=1  charts before packing, and charts xatlas dropped
//   OZONE_EDGES=1    edge sharpness, the file's hard edges (split normals), and
//                    how many of each the seams use
//   OZONE_TRACE=1    every cutting decision with timings (cut.odin)
//   OZONE_THREADS=n  worker threads for cutting
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
debug_worst_faces :: proc(m: Mesh, r: Unwrap_Result) {
	idx := make([]int, triangle_count(m)); defer delete(idx)
	for &x, i in idx do x = i
	slice.sort_by(idx, proc(a, b: int) -> bool { return false })
	Pair :: struct { h: f32, t: int }
	ps := make([dynamic]Pair); defer delete(ps)
	for h, t in r.face_heat do append(&ps, Pair{abs(h), t})
	slice.sort_by(ps[:], proc(a, b: Pair) -> bool { return a.h > b.h })
	chart_size := make(map[i32]int); defer delete(chart_size)
	for c in r.face_chart do chart_size[c] += 1
	for p in ps[:min(8, len(ps))] {
		t := p.t
		a, b, c := m.positions[m.indices[3*t]], m.positions[m.indices[3*t+1]], m.positions[m.indices[3*t+2]]
		q0, q1, q2 := r.uvs[r.uv_index[3*t]], r.uvs[r.uv_index[3*t+1]], r.uvs[r.uv_index[3*t+2]]
		fmt.printfln("face %d heat %.2f area3 %.3e areauv %.3e chart %d (%d faces) edges3 %.2e %.2e %.2e", t, p.h,
			linalg.length(linalg.cross(b-a, c-a))/2, abs(linalg.cross(q1-q0, q2-q0))/2, r.face_chart[t], chart_size[r.face_chart[t]],
			linalg.length(b-a), linalg.length(c-b), linalg.length(a-c))
	}
}
debug_chart_scales :: proc(m: Mesh, r: Unwrap_Result) {
	a3 := make(map[i32]f64); defer delete(a3)
	au := make(map[i32]f64); defer delete(au)
	n := make(map[i32]int); defer delete(n)
	t3, tu: f64
	for t in 0 ..< triangle_count(m) {
		a, b, c := m.positions[m.indices[3*t]], m.positions[m.indices[3*t+1]], m.positions[m.indices[3*t+2]]
		q0, q1, q2 := r.uvs[r.uv_index[3*t]], r.uvs[r.uv_index[3*t+1]], r.uvs[r.uv_index[3*t+2]]
		x := f64(linalg.length(linalg.cross(b-a, c-a)))/2
		y := f64(abs(linalg.cross(q1-q0, q2-q0)))/2
		a3[r.face_chart[t]] += x; au[r.face_chart[t]] += y; n[r.face_chart[t]] += 1
		t3 += x; tu += y
	}
	for ch, x in a3 do fmt.printfln("chart %3d faces %4d  scale %.3f", ch, n[ch], (au[ch] / x) / (tu / t3))
}
debug_prepack :: proc(m: Mesh, c: Uv_Charts) {
	a3 := make([]f64, c.chart_count); defer delete(a3)
	au := make([]f64, c.chart_count); defer delete(au)
	nf := make([]int, c.chart_count); defer delete(nf)
	for t in 0 ..< len(c.face_chart) {
		a, b, d := m.positions[m.indices[3*t]], m.positions[m.indices[3*t+1]], m.positions[m.indices[3*t+2]]
		q0, q1, q2 := c.uvs[c.uv_index[3*t]], c.uvs[c.uv_index[3*t+1]], c.uvs[c.uv_index[3*t+2]]
		ch := c.face_chart[t]
		a3[ch] += f64(linalg.length(linalg.cross(b-a, d-a)))/2
		au[ch] += f64(abs(linalg.cross(q1-q0, q2-q0)))/2
		nf[ch] += 1
	}
	bad := 0
	for i in 0 ..< c.chart_count do if a3[i] > 0 && au[i] / a3[i] < 0.25 {
		bad += 1
		if bad <= 5 do fmt.printfln("pre-pack chart %d: %d faces, uv/3d area %.3e (3d area %.3e)", i, nf[i], au[i] / a3[i], a3[i])
	}
	fmt.printfln("pre-pack: %d of %d charts under a quarter of their 3D area", bad, c.chart_count)
}

// Edges by dihedral angle, and the file's own hard edges (the two faces
// have different normals at a shared vertex), with how much of each the
// seams use (by length).
debug_edges :: proc(m: Mesh, r: Unwrap_Result) {
	Side :: struct { t: int, k: int }
	first := make(map[[2]u32]Side); defer delete(first)
	seam := make(map[[2]u32]bool); defer delete(seam)
	for e in r.seams do seam[e] = true
	BINS :: [?]f32{10, 30, 60, 80, 181}
	bin_len, bin_seam: [len(BINS)]f64
	hard_len, hard_seam, all_len, seam_len: f64
	has_normals := len(m.normals) == len(m.indices)
	for t in 0 ..< triangle_count(m) do for k in 0 ..< 3 {
		va, vb := m.indices[3 * t + k], m.indices[3 * t + (k + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		other, found := first[key]
		if !found { first[key] = {t, k}; continue }
		l := f64(linalg.length(m.positions[va] - m.positions[vb]))
		n1, n2 := face_normal(m, t), face_normal(m, other.t)
		angle := math.to_degrees(math.acos(clamp(linalg.dot(n1, n2), -1, 1)))
		on_seam := key in seam
		all_len += l
		if on_seam do seam_len += l
		for b, i in BINS do if angle < b { bin_len[i] += l; if on_seam do bin_seam[i] += l; break }
		if has_normals {
			// Normals at the edge's two vertices, seen from each face.
			normal_at :: proc(m: Mesh, t: int, v: u32) -> [3]f32 {
				for k in 0 ..< 3 do if m.indices[3 * t + k] == v do return m.normals[3 * t + k]
				return {}
			}
			split := false
			for v in ([2]u32{va, vb}) do if linalg.dot(normal_at(m, t, v), normal_at(m, other.t, v)) < 0.999 do split = true
			if split { hard_len += l; if on_seam do hard_seam += l }
		}
	}
	fmt.printfln("edges: total length %.4g, on seams %.4g (%.1f%%)", all_len, seam_len, 100 * seam_len / max(all_len, 1e-30))
	lo: f32 = 0
	for b, i in BINS {
		fmt.printfln("  dihedral %3.0f-%3.0f deg: length %.4g (%.1f%% of all), %.1f%% of it on seams", lo, min(b, 180), bin_len[i], 100 * bin_len[i] / max(all_len, 1e-30), 100 * bin_seam[i] / max(bin_len[i], 1e-30))
		lo = b
	}
	if has_normals do fmt.printfln("  hard edges in the file (split normals): length %.4g (%.1f%% of all), %.1f%% of it on seams", hard_len, 100 * hard_len / max(all_len, 1e-30), 100 * hard_seam / max(hard_len, 1e-30))
	else do fmt.println("  the file has no normals: no hard edges to read")
}

// Charts that are mirrored in UV (their triangles wound the other way than
// on the model: textures and text would read mirrored there).
debug_mirrored :: proc(m: Mesh, r: Unwrap_Result) {
	area := make([]f64, r.chart_count + 1); defer delete(area)
	neg := make([]f64, r.chart_count + 1); defer delete(neg)
	for t in 0 ..< triangle_count(m) {
		ch := r.face_chart[t]
		if ch < 0 || int(ch) >= r.chart_count do continue
		q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
		s := f64(linalg.cross(q1 - q0, q2 - q0)) / 2
		area[ch] += abs(s)
		if s < 0 do neg[ch] += -s
	}
	mirrored, total := 0, 0
	m_area, t_area: f64
	for ch in 0 ..< r.chart_count {
		if area[ch] <= 0 do continue
		total += 1
		t_area += area[ch]
		if neg[ch] > area[ch] / 2 { mirrored += 1; m_area += area[ch] }
	}
	fmt.printfln("mirrored charts: %d of %d (%.1f%% of the UV area)", mirrored, total, 100 * m_area / max(t_area, 1e-30))
}

// Colour edges of the texture: their length, and how much of it the seams use.
debug_texture_edges :: proc(m: Mesh, r: Unwrap_Result) {
	g := texture_edge_strength(m)
	defer delete(g)
	if g == nil { fmt.println("texture edges: no base colour texture with the file's own UVs"); return }
	seam := make(map[[2]u32]bool); defer delete(seam)
	for e in r.seams do seam[e] = true
	col, col_seam, all, seam_len: f64
	for c in 0 ..< len(m.indices) {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		if va > vb do continue // each edge once (from its lower-to-higher corner)
		l := f64(linalg.length(m.positions[va] - m.positions[vb]))
		key := [2]u32{va, vb}
		all += l
		on := key in seam
		if on do seam_len += l
		if g[c] >= 0.5 { col += l; if on do col_seam += l }
	}
	fmt.printfln("texture edges: %.1f%% of edge length lies on colour edges; %.1f%% of the seams lie on them", 100 * col / max(all, 1e-30), 100 * col_seam / max(seam_len, 1e-30))
}

// Feature lines of the geometry: their length, and how much of it the seams use.
debug_feature_lines :: proc(m: Mesh, r: Unwrap_Result) {
	g := feature_line_strength(m)
	defer delete(g)
	if g == nil do return
	seam := make(map[[2]u32]bool); defer delete(seam)
	for e in r.seams do seam[e] = true
	fl, fl_seam, all, seam_len: f64
	for c in 0 ..< len(m.indices) {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		if va > vb do continue
		l := f64(linalg.length(m.positions[va] - m.positions[vb]))
		on := [2]u32{va, vb} in seam
		all += l
		if on do seam_len += l
		if g[c] >= 0.5 { fl += l; if on do fl_seam += l }
	}
	fmt.printfln("feature lines: %.1f%% of edge length lies on valleys/ridges; %.1f%% of the seams lie on them", 100 * fl / max(all, 1e-30), 100 * fl_seam / max(seam_len, 1e-30))
}
