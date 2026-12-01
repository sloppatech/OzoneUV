package ozone

// Selftests for texel density, texel weights, one square per material and
// where stacked copies go (pack.odin, packer.odin; docs/density.md).

import "core:fmt"
import "core:math"
import "core:math/linalg"

density_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("texel density, weights, UDIM tiles")
	cube := make_test_cube(4) // side 2: six charts of area 4
	defer mesh_destroy(&cube)
	p := DEFAULT_UNWRAP
	p.mode, p.packer, p.resolution, p.padding, p.pack_cuts = .Ozone, .Ozone, 512, 4, .Off

	// Texels per model unit of every chart: min and max.
	chart_density :: proc(m: Mesh, r: Unwrap_Result, res: int) -> (lo, hi: f64) {
		a3 := make([]f64, r.chart_count, context.temp_allocator)
		auv := make([]f64, r.chart_count, context.temp_allocator)
		for t in 0 ..< triangle_count(m) {
			ch := r.face_chart[t]
			p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
			q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			a3[ch] += f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
			auv[ch] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		}
		lo, hi = max(f64), 0
		for ch in 0 ..< r.chart_count do if a3[ch] > 0 { d := math.sqrt(auv[ch] / a3[ch]) * f64(res); lo = min(lo, d); hi = max(hi, d) }
		return
	}

	{
		// Room to spare: the density is kept exactly, everything in tile 1001.
		q := p
		q.density = 40 // 80 texels per side of 512
		r, err := unwrap(cube, q)
		defer unwrap_result_destroy(&r)
		lo, hi := chart_density(cube, r, q.resolution)
		tc := check_tiles(cube, r, q)
		check(failures, err == "" && r.tiles == 1 && abs(lo / 40 - 1) < 1e-3 && abs(hi / 40 - 1) < 1e-3 && tc.outside == 0 && tc.overlaps == 0,
			"fixed density 40 px/unit: %.3f..%.3f px/unit, %d tile(s), %d outside, %d shared texels, packed %.0f%% (room left) %s",
			lo, hi, r.tiles, tc.outside, tc.overlaps, r.utilization * 100, err)
		check(failures, r.fits_size > 0 && r.fits_size < q.resolution, "room to spare: the charts fit a %d texel texture at this density (Size %d)", r.fits_size, q.resolution)
	}
	{
		// Too dense for one square: spills into 1002 (and on), same density.
		q := p
		q.density = 150 // 300 texels per side: one face per tile
		r, err := unwrap(cube, q)
		defer unwrap_result_destroy(&r)
		lo, hi := chart_density(cube, r, q.resolution)
		tc := check_tiles(cube, r, q)
		check(failures, err == "" && r.tiles > 1 && r.tiles_v == 1 && abs(lo / 150 - 1) < 1e-3 && abs(hi / 150 - 1) < 1e-3 && tc.outside == 0 && tc.overlaps == 0,
			"fixed density 150 px/unit: %.3f..%.3f px/unit over %d UDIM tiles (1001..%d), %d outside, %d shared texels %s",
			lo, hi, r.tiles, udim_number(r.tiles - 1), tc.outside, tc.overlaps, err)
		// The tiles the charts lie in, and the file names of a UDIM sequence.
		_, used := chart_tiles(&r)
		seq := len(used) == r.tiles && tile_udim(used[0]) == 1001 && tile_udim(used[len(used) - 1]) == 1000 + r.tiles
		check(failures, seq && udim_path("x/cube_layout.png", 1002) == "x/cube_layout.1002.png", "UDIM tiles in use: %d (1001..%d), named <name>.1002.png", len(used), tile_udim(used[len(used) - 1]))
		// Charts larger than a tile: each alone on a tile, scaled down to fill it.
		q.density = 2000 // 4000 texels per side of a 512 tile
		r2, err2 := unwrap(cube, q)
		defer unwrap_result_destroy(&r2)
		lo2, hi2 := chart_density(cube, r2, q.resolution)
		tc2 := check_tiles(cube, r2, q)
		check(failures, err2 == "" && r2.shrunk > 0 && r2.tiles >= r2.shrunk && hi2 < 2000 && lo2 > 0.4 * 512 / 2 && tc2.outside == 0 && tc2.overlaps == 0,
			"charts larger than a tile: %d shrunk onto tiles of their own, %.1f..%.1f px/unit (a face fills most of its tile), %d tiles, %d outside, %d shared texels %s",
			r2.shrunk, lo2, hi2, r2.tiles, tc2.outside, tc2.overlaps, err2)
		// Far beyond: a face would be millions of texels across. Never rasterised at
		// that size (it crashed: the mask couldn't be allocated); shrunk the same way.
		q.density = 1e6
		r3, err3 := unwrap(cube, q)
		defer unwrap_result_destroy(&r3)
		check(failures, err3 == "" && r3.shrunk == r2.shrunk, "density 1e6 px/unit: %d charts shrunk onto tiles of their own, no crash %s", r3.shrunk, err3)
	}

	// Two materials: the top face (y = 1) is material 1, the rest material 0.
	mats := make_test_cube(4)
	defer mesh_destroy(&mats)
	append(&mats.images, Material_Image{}, Material_Image{})
	for t in 0 ..< triangle_count(mats) do append(&mats.face_material, face_normal(mats, t).y > 0.9 ? i32(1) : 0)
	top_density :: proc(m: Mesh, r: Unwrap_Result, res: int) -> (top, rest: f64) {
		a3, auv: [2]f64
		for t in 0 ..< triangle_count(m) {
			i := m.face_material[t]
			p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
			q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			a3[i] += f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
			auv[i] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		}
		return math.sqrt(auv[1] / a3[1]) * f64(res), math.sqrt(auv[0] / a3[0]) * f64(res)
	}
	{
		// Weight 4 on the top: four times the texels, twice the side.
		q := p
		q.material_weight[1] = 4
		r, err := unwrap(mats, q)
		defer unwrap_result_destroy(&r)
		top, rest := top_density(mats, r, q.resolution)
		inside := true
		for uv in r.uvs do if uv.x < 0 || uv.y < 0 || uv.x > 1 || uv.y > 1 do inside = false
		tc := check_tiles(mats, r, q)
		check(failures, err == "" && abs(top / rest - 2) < 0.01 && inside && tc.overlaps == 0 && r.stretch_l2 < 1.001,
			"weight 4 on one material: its density %.2f vs %.2f px/unit (x%.3f, want 2), inside 0..1 %v, %d shared texels, stretch measured against the intended density %.4f %s",
			top, rest, top / rest, inside, tc.overlaps, r.stretch_l2, err)
	}
	{
		// One UDIM tile per material: the top face alone in 1002, filling it.
		q := p
		q.material_squares = .Udim
		r, err := unwrap(mats, q)
		defer unwrap_result_destroy(&r)
		in_own := true
		for t in 0 ..< triangle_count(mats) do for k in 0 ..< 3 {
			uv := r.uvs[r.uv_index[3 * t + k]]
			want := f32(mats.face_material[t])
			if uv.x < want || uv.x > want + 1 || uv.y < 0 || uv.y > 1 do in_own = false
		}
		top, rest := top_density(mats, r, q.resolution)
		tc := check_tiles(mats, r, q)
		check(failures, err == "" && r.tiles == 2 && r.tiles_u == 2 && in_own && top > 2 * rest && tc.overlaps == 0 && tc.outside == 0,
			"UDIM per material: %d tiles, each material in its own %v, the lone top face %.1f px/unit vs %.1f, %d shared texels %s",
			r.tiles, in_own, top, rest, tc.overlaps, err)
		q.material_squares = .Overlap
		r2, err2 := unwrap(mats, q)
		defer unwrap_result_destroy(&r2)
		inside := true
		for uv in r2.uvs do if uv.x < 0 || uv.y < 0 || uv.x > 1 || uv.y > 1 do inside = false
		tc2 := check_tiles(mats, r2, q)
		check(failures, err2 == "" && r2.tiles == 2 && r2.tiles_u == 1 && inside && tc2.overlaps == 0,
			"own square per material: %d squares, all in 0..1 %v, no shared texels within a material (%d) %s", r2.tiles, inside, tc2.overlaps, err2)
	}
	{
		// Stacked copies with Offset: up (V + 1) instead of right.
		b: Builder
		defer delete(b.index)
		small := make_test_cube(2)
		defer mesh_destroy(&small)
		for c in 0 ..< len(small.indices) do append(&b.mesh.indices, builder_add(&b, small.positions[small.indices[c]] * [3]f32{1, 0.5, 0.7}))
		for c in 0 ..< len(small.indices) do append(&b.mesh.indices, builder_add(&b, small.positions[small.indices[c]] * [3]f32{1, 0.5, 0.7} + {5, 0, 0}))
		m := b.mesh
		defer mesh_destroy(&m)
		compute_smooth_normals(&m)
		q := p
		q.stack, q.stack_offset, q.stack_tile = true, true, .Up
		r, err := unwrap(m, q)
		defer unwrap_result_destroy(&r)
		// Each face wholly in 0..1 (originals) or in V 1..2 (copies); both occur.
		up_ok := true
		below, above := 0, 0
		for t in 0 ..< triangle_count(m) {
			lo_y := math.floor(r.uvs[r.uv_index[3 * t]].y)
			if lo_y == 0 do below += 1
			if lo_y == 1 do above += 1
			for k in 0 ..< 3 { uv := r.uvs[r.uv_index[3 * t + k]]; if uv.x < 0 || uv.x > 1 || uv.y < lo_y || uv.y > lo_y + 1 || lo_y < 0 || lo_y > 1 do up_ok = false }
		}
		check(failures, err == "" && r.stacked > 0 && up_ok && below > 0 && above > 0, "offset copies up: %d stacked, %d faces in 0..1 and %d in V 1..2, none elsewhere %v %s", r.stacked, below, above, up_ok, err)
	}
}
