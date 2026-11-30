package ozone

// Local polish after flattening: single triangles left badly squashed or
// stretched in big charts (SLIM stops after a few steps on a 20,000-face
// piece; the Lion's worst triangle was 24x) are relaxed in place. The vertices
// of every triangle over 2x, and two rings around them, move one at a time
// downhill on the same energy SLIM minimises (symmetric Dirichlet, weighted by
// area), with a backtracking step that never lets the energy rise. The energy
// is infinite for a flipped or collapsed triangle, so none can flip, and
// nothing outside the neighbourhood moves.

import "core:math"
import "core:math/linalg"

@(private = "file")
Polish_Tri :: struct {
	v:    [3]u32,
	pinv: matrix[2, 2]f64, // inverse of the rest shape [e1 e2] in the triangle's own plane
	area: f64,
}

@(private = "file")
tri_energy :: proc(t: Polish_Tri, uvs: [][2]f32, moved: u32, at: [2]f64) -> f64 {
	q: [3][2]f64
	for k in 0 ..< 3 do q[k] = t.v[k] == moved ? at : linalg.array_cast(uvs[t.v[k]], f64)
	Q := matrix[2, 2]f64{q[1].x - q[0].x, q[2].x - q[0].x, q[1].y - q[0].y, q[2].y - q[0].y}
	J := Q * t.pinv
	det := linalg.determinant(J)
	if det <= 1e-12 do return math.inf_f64(1) // flipped or collapsed
	fro := J[0, 0] * J[0, 0] + J[0, 1] * J[0, 1] + J[1, 0] * J[1, 0] + J[1, 1] * J[1, 1]
	return t.area * (fro + fro / (det * det)) // ||J||^2 + ||J^-1||^2 (= 4 when isometric)
}

// Relaxes the worst triangles of a flattened piece (uvs per vertex of m, in
// model units). Returns how many triangles were over 2x before.
polish_flat :: proc(m: Mesh, uvs: [][2]f32, sweeps := 40) -> (bad: int) {
	nf := triangle_count(m)
	nv := len(m.positions)
	if nf == 0 || len(uvs) != nv do return
	tris := make([]Polish_Tri, nf, context.temp_allocator)
	for t in 0 ..< nf {
		v := [3]u32{m.indices[3 * t], m.indices[3 * t + 1], m.indices[3 * t + 2]}
		p0, p1, p2 := linalg.array_cast(m.positions[v[0]], f64), linalg.array_cast(m.positions[v[1]], f64), linalg.array_cast(m.positions[v[2]], f64)
		e1, e2 := p1 - p0, p2 - p0
		l1 := linalg.length(e1)
		n := linalg.cross(e1, e2)
		area := linalg.length(n) / 2
		tris[t] = {v = v, area = area}
		if l1 <= 0 || area <= 1e-300 do continue
		x := e1 / l1
		y := linalg.normalize(linalg.cross(n, e1))
		P := matrix[2, 2]f64{l1, linalg.dot(e2, x), 0, linalg.dot(e2, y)}
		if abs(linalg.determinant(P)) <= 1e-300 do continue
		tris[t].pinv = linalg.inverse(P)
	}
	// Bad triangles: over 2x stretched or squashed.
	worst_of :: proc(t: Polish_Tri, uvs: [][2]f32) -> f64 {
		q0, q1, q2 := linalg.array_cast(uvs[t.v[0]], f64), linalg.array_cast(uvs[t.v[1]], f64), linalg.array_cast(uvs[t.v[2]], f64)
		Q := matrix[2, 2]f64{q1.x - q0.x, q2.x - q0.x, q1.y - q0.y, q2.y - q0.y}
		J := Q * t.pinv
		s1, s2 := singular_values_2x2_f64(J)
		if s2 <= 1e-12 do return math.inf_f64(1)
		return max(s1, 1 / s2)
	}
	// The pieces' scale: SLIM keeps model units, but a chart may sit at another overall size.
	area3, areauv: f64
	for t in tris {
		area3 += t.area
		q0, q1, q2 := uvs[t.v[0]], uvs[t.v[1]], uvs[t.v[2]]
		areauv += f64(abs(linalg.cross(q1 - q0, q2 - q0))) / 2
	}
	if area3 <= 0 || areauv <= 0 do return
	scale := math.sqrt(areauv / area3)
	for &t in tris do t.pinv = t.pinv * matrix[2, 2]f64{1 / scale, 0, 0, 1 / scale} // rest shape at the chart's own size
	active := make([]bool, nv, context.temp_allocator)
	any := false
	for t in tris do if t.area > 0 && worst_of(t, uvs) > 2 {
		bad += 1
		for v in t.v do active[v] = true
		any = true
	}
	if !any do return
	// Vertex -> triangles, and two rings around the bad ones.
	inc := make([][dynamic]i32, nv, context.temp_allocator)
	for t, i in tris do for v in t.v do append(&inc[v], i32(i))
	for _ in 0 ..< 2 {
		grow := make([]bool, nv, context.temp_allocator)
		for v in 0 ..< nv do if active[v] do for t in inc[v] do for w in tris[t].v do grow[w] = true
		for v in 0 ..< nv do active[v] ||= grow[v]
	}
	list := make([dynamic]u32, context.temp_allocator)
	for v in 0 ..< nv do if active[v] do append(&list, u32(v))
	local_energy :: proc(tris: []Polish_Tri, inc: []i32, uvs: [][2]f32, v: u32, at: [2]f64) -> f64 {
		e: f64
		for t in inc do e += tri_energy(tris[t], uvs, v, at)
		return e
	}
	for _ in 0 ..< sweeps {
		moved := 0
		for v in list {
			x := linalg.array_cast(uvs[v], f64)
			e0 := local_energy(tris, inc[v][:], uvs, v, x)
			if math.is_inf(e0) do continue
			// Size of the neighbourhood, for the finite differences and the first step.
			span: f64
			for t in inc[v] do for w in tris[t].v do span = max(span, linalg.length(linalg.array_cast(uvs[w], f64) - x))
			if span <= 0 do continue
			h := 1e-4 * span
			g := [2]f64{
				(local_energy(tris, inc[v][:], uvs, v, x + {h, 0}) - local_energy(tris, inc[v][:], uvs, v, x - {h, 0})) / (2 * h),
				(local_energy(tris, inc[v][:], uvs, v, x + {0, h}) - local_energy(tris, inc[v][:], uvs, v, x - {0, h})) / (2 * h),
			}
			gl := linalg.length(g)
			if gl <= 0 || math.is_inf(gl) || math.is_nan(gl) do continue
			step := 0.25 * span / gl
			for _ in 0 ..< 20 {
				y := x - g * step
				if e := local_energy(tris, inc[v][:], uvs, v, y); e < e0 - 1e-12 * e0 {
					uvs[v] = linalg.array_cast(y, f32)
					moved += 1
					break
				}
				step *= 0.5
			}
		}
		if moved == 0 do break
	}
	return
}

@(private = "file")
singular_values_2x2_f64 :: proc(J: matrix[2, 2]f64) -> (s1, s2: f64) {
	a, b, c, d := J[0, 0], J[0, 1], J[1, 0], J[1, 1]
	e, f := (a + d) / 2, (a - d) / 2
	g, h := (c + b) / 2, (c - b) / 2
	q := math.sqrt(e * e + h * h)
	r := math.sqrt(f * f + g * g)
	return q + r, abs(q - r)
}
