package ozone

// Diagnostics for the CLI, switched on by environment variables:
//   OZONE_WORST=1    the most distorted faces with their areas and charts
//   OZONE_SCALES=1   every chart's UV/3D area ratio after packing
//   OZONE_PREPACK=1  charts before packing, and charts xatlas dropped
//   OZONE_TRACE=1    every cutting decision with timings (cut.odin)
//   OZONE_THREADS=n  worker threads for cutting
import "core:fmt"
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
