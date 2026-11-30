package ozone

// Selftest of the library interface (hostapi.odin, dll/).

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strings"

// A cube of n x n quads per side with integer coordinates (exact in an OBJ):
// host arrays (positions, polygon sizes, corner vertices).
@(private = "file")
host_test_cube :: proc(n: int, offset: [3]f32 = {}) -> (pos: [dynamic]f32, sizes: [dynamic]i32, corners: [dynamic]i32) {
	index := make(map[[3]i32]i32)
	defer delete(index)
	vert :: proc(pos: ^[dynamic]f32, index: ^map[[3]i32]i32, p: [3]i32, offset: [3]f32) -> i32 {
		if i, ok := index[p]; ok do return i
		i := i32(len(pos) / 3)
		append(pos, f32(p.x) + offset.x, f32(p.y) + offset.y, f32(p.z) + offset.z)
		index[p] = i
		return i
	}
	N := i32(n)
	for axis in 0 ..< 3 do for side in 0 ..< 2 {
		u, v := (axis + 1) % 3, (axis + 2) % 3
		for i in 0 ..< N do for j in 0 ..< N {
			quad: [4][3]i32
			for k in 0 ..< 4 {
				du := k == 1 || k == 2 ? i32(1) : 0
				dv := k >= 2 ? i32(1) : 0
				quad[k][axis] = side == 0 ? 0 : N
				quad[k][u] = i + du
				quad[k][v] = j + dv
			}
			if side == 0 do quad[1], quad[3] = quad[3], quad[1] // outwards
			append(&sizes, 4)
			for q in quad do append(&corners, vert(&pos, &index, q, offset))
		}
	}
	return
}

host_api_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("library interface (dll)")
	pos, sizes, corners := host_test_cube(3)
	defer { delete(pos); delete(sizes); delete(corners) }
	nc, np := len(corners), len(sizes)
	mesh := Host_Mesh{
		struct_size = size_of(Host_Mesh), vertex_count = i32(len(pos) / 3), polygon_count = i32(np), corner_count = i32(nc),
		positions = raw_data(pos), polygon_sizes = raw_data(sizes), corner_vertices = raw_data(corners),
	}
	uvs := make([]f32, 2 * nc); defer delete(uvs)
	charts := make([]i32, np); defer delete(charts)
	seams := make([]u8, nc); defer delete(seams)
	msg: [256]u8
	out := Host_Output{struct_size = size_of(Host_Output), corner_uvs = raw_data(uvs), polygon_charts = raw_data(charts), corner_seams = raw_data(seams), error_message = &msg[0], error_message_capacity = len(msg)}

	// Same UVs, corner for corner, as the command line's path (OBJ file ->
	// mesh_load -> unwrap) for the same model and options.
	code := host_unwrap(&mesh, "", nil, nil, &out)
	check(failures, code == .None, "unwrap a cube of quads: %v %s", code, cstring(&msg[0]))
	{
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< len(pos) / 3 do fmt.sbprintf(&sb, "v %v %v %v\n", pos[3 * i], pos[3 * i + 1], pos[3 * i + 2])
		o := 0
		for n in sizes {
			strings.write_string(&sb, "f")
			for k in 0 ..< int(n) do fmt.sbprintf(&sb, " %d", corners[o + k] + 1)
			strings.write_byte(&sb, '\n')
			o += int(n)
		}
		path, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "ozone_selftest_dll.obj"}, context.temp_allocator)
		_ = os.write_entire_file(path, sb.buf[:])
		m, ok := mesh_load(path)
		os.remove(path)
		defer mesh_destroy(&m)
		r, err := unwrap(m, DEFAULT_UNWRAP)
		defer unwrap_result_destroy(&r)
		same := ok && err == "" && len(m.indices) == 3 * (nc - 2 * np)
		o = 0
		t0 := 0
		if same do for n in sizes {
			for i in 0 ..< int(n) {
				uv := r.uvs[r.uv_index[host_tri_corner(t0, i, int(n))]]
				if uv.x != uvs[2 * (o + i)] || uv.y != uvs[2 * (o + i) + 1] do same = false
			}
			o += int(n)
			t0 += int(n) - 2
		}
		check(failures, same && int(out.chart_count) == r.chart_count, "same UVs as the command line, corner for corner (%d charts)", out.chart_count)
	}
	// Corner order: UV edge length / model edge length is the same on every
	// polygon edge of a cube (a mixed-up corner would put a diagonal there).
	{
		lo, hi := f32(math.F32_MAX), f32(0)
		o := 0
		for n in sizes {
			for i in 0 ..< int(n) {
				a, b := o + i, o + (i + 1) % int(n)
				pa, pb := corners[a], corners[b]
				d3 := linalg.length([3]f32{pos[3 * pb] - pos[3 * pa], pos[3 * pb + 1] - pos[3 * pa + 1], pos[3 * pb + 2] - pos[3 * pa + 2]})
				d2 := linalg.length([2]f32{uvs[2 * b] - uvs[2 * a], uvs[2 * b + 1] - uvs[2 * a + 1]})
				lo, hi = min(lo, d2 / d3), max(hi, d2 / d3)
			}
			o += int(n)
		}
		check(failures, lo > 0 && hi / lo < 1.05, "corner order kept: UV/model edge ratio %.4f .. %.4f", lo, hi)
	}
	// Seam flags come in pairs (both polygons at a seam edge).
	{
		flagged := 0
		for s in seams do flagged += int(s)
		check(failures, out.seam_edges > 0 && flagged == 2 * int(out.seam_edges), "seam flags: %d corners for %d seam edges", flagged, out.seam_edges)
	}
	// Host seams on all 12 cube edges with --only-my-seams: the 6 sides.
	{
		flags := make([]u8, nc); defer delete(flags)
		o := 0
		for n in sizes {
			for i in 0 ..< int(n) {
				a, b := corners[o + i], corners[o + (i + 1) % int(n)]
				on_edge := 0
				for k in 0 ..< 3 {
					x, y := pos[3 * a + i32(k)], pos[3 * b + i32(k)]
					if x == y && (x == 0 || x == 3) do on_edge += 1
				}
				if on_edge == 2 do flags[o + i] = HOST_EDGE_SEAM
			}
			o += int(n)
		}
		mesh.corner_edge_flags = raw_data(flags)
		code = host_unwrap(&mesh, "--only-my-seams", nil, nil, &out)
		mesh.corner_edge_flags = nil
		side_ok := true
		for p in 0 ..< np do if charts[p] != charts[p - p % 9] do side_ok = false
		check(failures, code == .None && out.chart_count == 6 && side_ok, "host seams on the cube's edges: %d charts, one per side", out.chart_count)
	}
	// Objects: two cubes in the same place stay apart only with object ids.
	{
		p2, s2, c2 := host_test_cube(1)
		defer { delete(p2); delete(s2); delete(c2) }
		nv := i32(len(p2) / 3)
		n1 := len(c2)
		np1, nf1 := len(p2), len(s2)
		for i in 0 ..< np1 do append(&p2, p2[i])
		for i in 0 ..< nf1 do append(&s2, s2[i])
		for i in 0 ..< n1 do append(&c2, c2[i] + nv)
		objects := make([]i32, len(s2)); defer delete(objects)
		for i in len(s2) / 2 ..< len(s2) do objects[i] = 1
		hm := Host_Mesh{struct_size = size_of(Host_Mesh), vertex_count = 2 * nv, polygon_count = i32(len(s2)), corner_count = i32(len(c2)), positions = raw_data(p2), polygon_sizes = raw_data(s2), corner_vertices = raw_data(c2)}
		m1, _ := host_mesh_build(&hm)
		hm.polygon_objects = raw_data(objects)
		m2, _ := host_mesh_build(&hm)
		check(failures, len(m1.positions) == 8 && len(m2.positions) == 16, "object ids keep coincident objects apart: %d -> %d vertices", len(m1.positions), len(m2.positions))
		mesh_destroy(&m1); mesh_destroy(&m2)
	}
	// Errors: bad options, bad polygons, cancel.
	{
		code = host_unwrap(&mesh, "--quality 0.5 --bogus", nil, nil, &out)
		check(failures, code == .Bad_Options && string(cstring(&msg[0])) == "unknown option --bogus", "bad option: %v \"%s\"", code, cstring(&msg[0]))
		sizes[0] = 2
		code = host_unwrap(&mesh, "", nil, nil, &out)
		sizes[0] = 4
		check(failures, code == .Bad_Argument, "bad polygon: %v \"%s\"", code, cstring(&msg[0]))
		calls := 0
		cancel :: proc "c" (fraction: f32, user: rawptr) -> i32 {
			n := (^int)(user)
			n^ += 1
			return n^ >= 2 ? 1 : 0 // let it start, then stop it
		}
		big, bs, bc := host_test_cube(40)
		defer { delete(big); delete(bs); delete(bc) }
		bm := Host_Mesh{struct_size = size_of(Host_Mesh), vertex_count = i32(len(big) / 3), polygon_count = i32(len(bs)), corner_count = i32(len(bc)), positions = raw_data(big), polygon_sizes = raw_data(bs), corner_vertices = raw_data(bc)}
		buv := make([]f32, 2 * len(bc)); defer delete(buv)
		bout := out
		bout.corner_uvs, bout.polygon_charts, bout.corner_seams = raw_data(buv), nil, nil
		code = host_unwrap(&bm, "", cancel, &calls, &bout)
		check(failures, code == .Cancelled, "progress callback cancels: %v after %d calls", code, calls)
		code = host_unwrap(&mesh, "", nil, nil, &out)
		check(failures, code == .None, "the next call runs normally: %v", code)
	}
}
