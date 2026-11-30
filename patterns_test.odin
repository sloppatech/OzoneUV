package ozone

// Self-tests of the pattern-making seams: frames apart at their joints
// (bars.odin), symmetric seams (symseams.odin). Run by --selftest.

import "core:fmt"
import "core:math"

bars_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("frames: bars apart at their joints")
	// A flat picture frame of four mitred bars (triangles only, no polygons).
	b: Builder
	defer delete(b.index)
	tri :: proc(b: ^Builder, p0, p1, p2: [3]f32) { for p in ([3][3]f32{p0, p1, p2}) do append(&b.mesh.indices, builder_add(b, p)) }
	quad :: proc(b: ^Builder, p0, p1, p2, p3: [3]f32) { tri(b, p0, p1, p2); tri(b, p0, p2, p3) }
	outer := [4][3]f32{{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0}}
	inner := [4][3]f32{{-0.8, -0.8, 0}, {0.8, -0.8, 0}, {0.8, 0.8, 0}, {-0.8, 0.8, 0}}
	for k in 0 ..< 4 {
		n := (k + 1) % 4
		quad(&b, outer[k], outer[n], inner[n], inner[k])
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	cut, join, joints := bar_joints(m)
	delete(cut); delete(join)
	p := DEFAULT_UNWRAP
	p.resolution, p.pack_cuts = 512, .Off
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	check(failures, joints == 4 && err == "" && r.chart_count == 4, "mitred frame: %d joints (4), %d charts (4, one per bar)", joints, r.chart_count)

	// A ring of 16 segments turns by 22.5° per joint: no joints.
	rb: Builder
	defer delete(rb.index)
	for k in 0 ..< 16 {
		a0, a1 := f32(k) * math.TAU / 16, f32(k + 1) * math.TAU / 16
		quad(&rb, {math.cos(a0), math.sin(a0), 0}, {math.cos(a1), math.sin(a1), 0}, {0.9 * math.cos(a1), 0.9 * math.sin(a1), 0}, {0.9 * math.cos(a0), 0.9 * math.sin(a0), 0})
	}
	rm := rb.mesh
	defer mesh_destroy(&rm)
	rc, rj, ring_joints := bar_joints(rm)
	delete(rc); delete(rj)
	check(failures, ring_joints == 0, "a flat ring of 16 segments: %d joints (0)", ring_joints)
}

symmetric_seams_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("symmetric seams")
	// A welded, mirror-symmetric lumpy shape (as in the mirror halves test).
	base := make_test_sphere(16)
	defer mesh_destroy(&base)
	shape :: proc(p: [3]f32) -> [3]f32 { return {p.x * 1.4, p.y * 0.9 + 0.3 * p.z, p.z * 0.7 + 0.2 * p.y * p.y + 0.3 * p.x * p.x} }
	b: Builder
	defer delete(b.index)
	n := triangle_count(base)
	for t in 0 ..< n {
		a, bb, c := base.positions[base.indices[3 * t]], base.positions[base.indices[3 * t + 1]], base.positions[base.indices[3 * t + 2]]
		if (a.x + bb.x + c.x) / 3 <= 0 do continue
		for q in ([3][3]f32{a, bb, c}) do append(&b.mesh.indices, builder_add(&b, shape(q)))
		for q in ([3][3]f32{a, c, bb}) { s := shape(q); s.x = -s.x; append(&b.mesh.indices, builder_add(&b, s)) }
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	p := DEFAULT_UNWRAP
	p.resolution, p.pack_cuts, p.quality, p.sym_seams = 512, .Off, 1, true
	r, err := unwrap(m, p)
	defer unwrap_result_destroy(&r)
	side: []i8
	plane_of: []i32
	planes: [dynamic]Mirror_Plane
	defer { delete(side); delete(plane_of); delete(planes) }
	sym, n_planes := symmetry_borders(m, nil, &side, &plane_of, &planes)
	delete(sym)
	ratio := 0.0
	if n_planes > 0 && err == "" {
		view := Uv_Charts{uv_index = r.uv_index, face_chart = r.face_chart}
		ratio = seam_symmetry(m, &view, side, plane_of, planes[:])
	}
	check(failures, err == "" && n_planes == 1 && ratio >= 0.95, "symmetric shape, Quality 1: %d plane (1), %.0f%% of the seams mirrored (at least 95%%), %d charts", n_planes, 100 * ratio, r.chart_count)
}

darts_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("darts")
	// A spherical cap a little too curved to lie flat in one piece at the
	// default Quality: a split makes two charts, a dart keeps one.
	base := make_test_sphere(24)
	defer mesh_destroy(&base)
	b: Builder
	defer delete(b.index)
	for t in 0 ..< triangle_count(base) {
		a, bb, c := base.positions[base.indices[3 * t]], base.positions[base.indices[3 * t + 1]], base.positions[base.indices[3 * t + 2]]
		if min(a.y, bb.y, c.y) < DART_TEST_CAP do continue
		for q in ([3][3]f32{a, bb, c}) do append(&b.mesh.indices, builder_add(&b, q))
	}
	m := b.mesh
	defer mesh_destroy(&m)
	compute_smooth_normals(&m)
	p := DEFAULT_UNWRAP
	p.resolution, p.pack_cuts, p.hide, p.feature_lines, p.follow_field = 512, .Off, 0, 0, 0
	r0, e0 := unwrap(m, p)
	defer unwrap_result_destroy(&r0)
	p.darts = true
	r1, e1 := unwrap(m, p)
	defer unwrap_result_destroy(&r1)
	check(failures, e0 == "" && e1 == "" && r0.chart_count == 2 && r1.chart_count == 1 && r1.seam_length < r0.seam_length,
		"spherical cap: %d charts without darts (2), %d with (1); seams %.3f -> %.3f (shorter)", r0.chart_count, r1.chart_count, r0.seam_length, r1.seam_length)
}

DART_TEST_CAP :: f32(-0.22)
