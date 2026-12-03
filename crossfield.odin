package ozone

// A cross field on the surface: per triangle, two perpendicular directions
// (a "4-RoSy" field: four directions 90° apart) that follow the main
// curvature directions where the shape has clear ones (along and around a
// limb, a sleeve, a tube) and vary as smoothly as possible elsewhere; along
// open borders (hems, cuffs) they follow the border. Seams traced along it
// run straight and meet each other and the borders at right angles, the
// basis of pattern-making seam layouts (N. Pietroni, C. Dumery, R. Falque,
// M. Liu, T. Vidal-Calleja, O. Sorkine-Hornung, "Computational Pattern Making
// from 3D Garment Models", SIGGRAPH 2022, section 4.1).
//
// The smoothest field with soft alignment, as one sparse linear solve
// (F. Knöppel, K. Crane, U. Pinkall, P. Schröder, "Globally Optimal Direction
// Fields", SIGGRAPH 2013): per face a complex number z in the face's own frame
// whose 4th-root angle is the cross (raising to the 4th power removes the 90°
// ambiguity). Energy
//     sum over interior edges  w |z_f - r_fg z_g|^2       (smoothness)
//   + lambda sum over faces    c_f |z_f - q_f|^2          (alignment)
// with r_fg carrying g's frame over the shared edge into f's (the angle
// between the edge in the two frames, times 4), q_f the principal curvature
// direction (times 4) and c_f its anisotropy |k1 - k2| / (|k1| + |k2|),
// squared: alignment counts where the curvature is clearly directional and
// fades on spheres and flat parts (as in D. Bommes, H. Zimmer, L. Kobbelt,
// "Mixed-Integer Quadrangulation", SIGGRAPH 2009). Faces on open borders are
// pulled towards the border edge with full weight.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:time"

FIELD_LAMBDA :: 0.5  // alignment weight against smoothness (OZONE_FIELD_LAMBDA to try others)
FIELD_C_MIN :: 0.01  // every face is pulled a little, so the solve never collapses to zero
FIELD_DRIFT_COST :: 8 // a seam edge at 45 degrees to the field costs up to 1 + 8 times as much (at Cross field 1)

Cross_Field :: struct {
	dir:   [][3]f32, // per face: one of the cross's directions (unit, in the face plane); the other is normal x dir
	aniso: []f32,    // per face: how directional the curvature is there (0..1)
}

cross_field_destroy :: proc(f: ^Cross_Field) {
	delete(f.dir); delete(f.aniso)
	f^ = {}
}

cross_field :: proc(m: Mesh) -> (field: Cross_Field) {
	nf := triangle_count(m)
	if nf == 0 do return
	cs := curvature_setup(m)
	lo, hi := mesh_bounds(m)
	size := f64(linalg.length(hi - lo))
	k0 := 2 / max(size, 1e-12) // curvature of a sphere twice the model's size: below this, "flat"

	// Face frames (e1 along the first edge, e2 = n x e1) and areas.
	e1 := make([][3]f64, nf, context.temp_allocator)
	e2 := make([][3]f64, nf, context.temp_allocator)
	nrm := make([][3]f64, nf, context.temp_allocator)
	area := make([]f64, nf, context.temp_allocator)
	pos :: #force_inline proc(m: Mesh, f, k: int) -> [3]f64 { return linalg.array_cast(m.positions[m.indices[3 * f + k]], f64) }
	for f in 0 ..< nf {
		p0, p1, p2 := pos(m, f, 0), pos(m, f, 1), pos(m, f, 2)
		cr := linalg.cross(p1 - p0, p2 - p0)
		area[f] = linalg.length(cr) / 2
		nrm[f] = linalg.normalize0(cr)
		e1[f] = linalg.normalize0(p1 - p0)
		e2[f] = linalg.cross(nrm[f], e1[f])
	}
	angle_in :: #force_inline proc(e1, e2, d: [3]f64) -> f64 { return math.atan2(linalg.dot(d, e2), linalg.dot(d, e1)) }

	// Alignment targets: the face's curvature tensor (mean of its vertices'),
	// in the face frame; its principal directions and anisotropy.
	q := make([][2]f64, nf, context.temp_allocator) // e^{4i theta}
	c := make([]f64, nf, context.temp_allocator)
	field.aniso = make([]f32, nf)
	for f in 0 ..< nf {
		T := scaled(cs.tens[m.indices[3 * f]] + cs.tens[m.indices[3 * f + 1]] + cs.tens[m.indices[3 * f + 2]], 1.0 / 3)
		a := linalg.dot(e1[f], T * e1[f])
		b := linalg.dot(e1[f], T * e2[f])
		d := linalg.dot(e2[f], T * e2[f])
		theta := 0.5 * math.atan2(2 * b, a - d) // direction of k1 (the larger)
		rad := math.sqrt((a - d) * (a - d) / 4 + b * b)
		k1, k2 := (a + d) / 2 + rad, (a + d) / 2 - rad
		an := abs(k1 - k2) / (abs(k1) + abs(k2) + k0)
		field.aniso[f] = f32(an)
		q[f] = {math.cos(4 * theta), math.sin(4 * theta)}
		c[f] = max(an * an, FIELD_C_MIN)
	}

	// Smoothness over interior edges; open borders as alignment targets.
	trip := make([dynamic]Triplet, 0, 16 * nf, context.temp_allocator)
	first := make(map[[2]u32]int, 3 * nf / 2, context.temp_allocator)
	for cn in 0 ..< 3 * nf {
		va, vb := m.indices[cn], m.indices[cn - cn % 3 + (cn + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		if o, found := first[key]; found {
			f, g := cn / 3, o / 3
			e := linalg.array_cast(m.positions[vb] - m.positions[va], f64)
			// The shared edge's angle in each frame: g's frame turned by
			// (alpha_f - alpha_g) lines up with f's.
			phi := 4 * (angle_in(e1[f], e2[f], e) - angle_in(e1[g], e2[g], e))
			w := linalg.dot(e, e) / max(area[f] + area[g], 1e-30)
			if f > g do f, g, phi = g, f, -phi
			// H_ff, H_gg += w; H_fg = -w e^{i phi} as the real block [[a, -b], [b, a]].
			ca, sb := -w * math.cos(phi), -w * math.sin(phi)
			append(&trip, Triplet{i32(2 * f), i32(2 * f), w}, Triplet{i32(2 * f + 1), i32(2 * f + 1), w})
			append(&trip, Triplet{i32(2 * g), i32(2 * g), w}, Triplet{i32(2 * g + 1), i32(2 * g + 1), w})
			append(&trip, Triplet{i32(2 * f), i32(2 * g), ca}, Triplet{i32(2 * f), i32(2 * g + 1), -sb})
			append(&trip, Triplet{i32(2 * f + 1), i32(2 * g), sb}, Triplet{i32(2 * f + 1), i32(2 * g + 1), ca})
			delete_key(&first, key)
		} else {
			first[key] = cn
		}
	}
	// Edges left in `first` have one face: open borders. Pull those faces
	// along the border edge, fully. In corner order, and a face with several
	// border edges follows its first: a map's iteration order depends on its
	// address, so iterating `first` itself made the field (and so the seams)
	// differ from run to run on models with such faces.
	border := make([dynamic]int, 0, len(first), context.temp_allocator)
	for _, cn in first do append(&border, cn)
	slice.sort(border[:])
	pulled := make([]bool, nf, context.temp_allocator)
	for cn in border {
		f := cn / 3
		if pulled[f] do continue // already pulled along an earlier border edge
		pulled[f] = true
		va, vb := m.indices[cn], m.indices[cn - cn % 3 + (cn + 1) % 3]
		e := linalg.array_cast(m.positions[vb] - m.positions[va], f64)
		alpha := angle_in(e1[f], e2[f], e)
		q[f] = {math.cos(4 * alpha), math.sin(4 * alpha)}
		c[f] = 1
	}
	lambda := FIELD_LAMBDA
	if s := os.get_env("OZONE_FIELD_LAMBDA", context.temp_allocator); s != "" { v, ok := strconv.parse_f64(s); if ok do lambda = v }
	rhs := make([]f64, 2 * nf, context.temp_allocator)
	for f in 0 ..< nf {
		append(&trip, Triplet{i32(2 * f), i32(2 * f), lambda * c[f]}, Triplet{i32(2 * f + 1), i32(2 * f + 1), lambda * c[f]})
		rhs[2 * f] = lambda * c[f] * q[f].x
		rhs[2 * f + 1] = lambda * c[f] * q[f].y
	}

	// Every face is pulled towards a target (FIELD_C_MIN), so the system is
	// well conditioned: conjugate gradients converge in a few hundred steps,
	// far faster than a direct factorisation on large meshes (waifu026: 1.3 M
	// unknowns). The field only needs a few digits.
	t_solve := time.tick_now()
	sa := sparse_assemble(2 * nf, trip[:])
	defer sparse_assembly_destroy(&sa)
	z := make([]f64, 2 * nf, context.temp_allocator)
	for &x, i in z do x = rhs[i] / max(lambda * c[i / 2], 1e-30) // start from the targets
	its, res := pcg_solve(sa.matrix_, rhs, z, 1e-6, 5000)

	field.dir = make([][3]f32, nf)
	for f in 0 ..< nf {
		ang := math.atan2(z[2 * f + 1], z[2 * f]) / 4
		d := e1[f] * math.cos(ang) + e2[f] * math.sin(ang)
		field.dir[f] = linalg.array_cast(d, f32)
	}
	if os.get_env("OZONE_FIELDDEBUG", context.temp_allocator) != "" {
		strong := 0
		for a in field.aniso do if a > 0.5 do strong += 1
		fmt.printfln("cross field: %d faces, %d with clearly directional curvature, %d border constraints, lambda %.3g; CG %d iterations (residual %.1e) in %.2f s", nf, strong, len(first), lambda, its, res, time.duration_seconds(time.tick_since(t_solve)))
		for f := 0; f < nf; f += max(1, nf / 8) {
			T := scaled(cs.tens[m.indices[3 * f]] + cs.tens[m.indices[3 * f + 1]] + cs.tens[m.indices[3 * f + 2]], 1.0 / 3)
			a := linalg.dot(e1[f], T * e1[f]); b := linalg.dot(e1[f], T * e2[f]); d := linalg.dot(e2[f], T * e2[f])
			fmt.printfln("  face %d: II = [%.3g %.3g; %.3g %.3g], aniso %.2f, dir %.2v, normal %.2v", f, a, b, b, d, field.aniso[f], field.dir[f], nrm[f])
		}
	}
	return
}
