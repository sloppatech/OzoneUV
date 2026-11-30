package ozone

// The library interface (docs/dll.md): a host application (Blender, Max,
// Maya, Houdini, Unity, Unreal...) hands over its mesh in its own shape -
// positions, polygon sizes, corner vertex indices - and gets one UV per
// corner back, in exactly its corner order. Triangulation, welding and the
// cutter's triangle corners stay inside. The exported C procedures live in
// dll/ (package ozoneuv); they only call host_unwrap. The layouts below match
// include/ozoneuv.h field for field.
//
// The caller allocates every output; nothing allocated here crosses the
// boundary. Calls are serialised (the core keeps some global state).

import "core:fmt"
import "core:math/linalg"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

HOST_API_MAJOR :: 1
HOST_API_MINOR :: 0

Host_Error :: enum i32 {
	None         = 0,
	Bad_Argument = 1, // the mesh or the output description is invalid
	Bad_Options  = 2, // the option string has an unknown option or a bad value
	Cancelled    = 3, // the progress callback asked to stop
	Failed       = 4, // the unwrap itself failed
}

HOST_EDGE_SEAM :: 1 // corner_edge_flags: the host's seam (Blender "Mark Seam"): always cut
HOST_EDGE_HARD :: 2 // corner_edge_flags: a hard / sharp edge: cut with --hard-edges
HOST_POLY_KEEP :: 1 // polygon_flags: no seam through or around this polygon

Host_Mesh :: struct {
	struct_size:       u32,
	vertex_count:      i32,
	polygon_count:     i32,
	corner_count:      i32,
	positions:         [^]f32, // 3 per vertex
	polygon_sizes:     [^]i32, // corners per polygon (>= 3); polygons' corners are consecutive
	corner_vertices:   [^]i32, // per corner: its vertex
	// Optional (nil: absent).
	corner_uvs:        [^]f32, // 2 per corner: the existing UVs (for --file-seams)
	corner_normals:    [^]f32, // 3 per corner: split normals (for --hard-edges)
	corner_edge_flags: [^]u8,  // per corner: HOST_EDGE_* for the edge from this corner to the next of its polygon
	polygon_flags:     [^]u8,  // per polygon: HOST_POLY_*
	polygon_materials: [^]i32, // per polygon: material id (part borders with --parts)
	polygon_objects:   [^]i32, // per polygon: object id; vertices of different objects never weld
}

Host_Output :: struct {
	struct_size:            u32,
	error_message_capacity: i32,     // bytes at error_message
	corner_uvs:             [^]f32,  // required: 2 per corner, written in corner order
	polygon_charts:         [^]i32,  // optional: per polygon, its chart (0 .. chart_count-1)
	corner_seams:           [^]u8,   // optional: per corner, 1 if the edge from it to the next corner is a seam
	error_message:          [^]u8,   // optional: the reason for an error, NUL-terminated
	// Filled by the call.
	chart_count:            i32,
	seam_edges:             i32,  // edges cut
	seam_length:            f32,  // model units
	stretch:                f32,  // area-weighted L2 stretch, 1 = none
	stretch_max:            f32,  // worst triangle
	distorted:              f32,  // share of the surface more than 10% off
	packed:                 f32,  // share of the square covered by charts
	milliseconds:           f64,
}

Host_Progress :: #type proc "c" (fraction: f32, user: rawptr) -> i32

@(private = "file")
host_mutex: sync.Mutex

// The triangle corner that holds input corner i of a polygon of n corners
// whose first triangle is t0 (fan triangulation from the polygon's corner 0).
// The triangle edge from that corner is the polygon edge from corner i.
host_tri_corner :: #force_inline proc(t0, i, n: int) -> int {
	if i == 0 do return 3 * t0
	if i == n - 1 do return 3 * (t0 + n - 3) + 2
	return 3 * (t0 + i - 1) + 1
}

// The host's mesh as OzoneUV's Mesh, built like the OBJ loader builds it
// (fan triangles, positions welded bitwise in corner order, cracks closed,
// smooth normals when none are given), so the same model gives the same
// UVs as the command line. err is set for invalid input.
host_mesh_build :: proc(h: ^Host_Mesh) -> (m: Mesh, err: string) {
	nv, np, nc := int(h.vertex_count), int(h.polygon_count), int(h.corner_count)
	if nv <= 0 || np <= 0 || nc <= 0 do return {}, "the mesh is empty"
	if h.positions == nil || h.polygon_sizes == nil || h.corner_vertices == nil do return {}, "positions, polygon_sizes and corner_vertices are required"
	total := 0
	for p in 0 ..< np {
		n := int(h.polygon_sizes[p])
		if n < 3 do return {}, fmt.tprintf("polygon %d has %d corners (at least 3 needed)", p, n)
		total += n
	}
	if total != nc do return {}, fmt.tprintf("the polygon sizes add up to %d corners, corner_count is %d", total, nc)
	for c in 0 ..< nc do if h.corner_vertices[c] < 0 || int(h.corner_vertices[c]) >= nv {
		return {}, fmt.tprintf("corner %d uses vertex %d (vertex_count %d)", c, h.corner_vertices[c], nv)
	}

	Key :: struct { p: [3]f32, object: i32 }
	index := make(map[Key]u32, nv)
	defer delete(index)
	weld :: proc(m: ^Mesh, index: ^map[Key]u32, p: [3]f32, object: i32) -> u32 {
		key := Key{p, object}
		for &k in key.p do if k == 0 do k = 0 // -0 and +0 are the same position
		if i, found := index[key]; found do return i
		i := u32(len(m.positions))
		append(&m.positions, p)
		index[key] = i
		return i
	}
	nt := nc - 2 * np
	reserve(&m.indices, 3 * nt)
	reserve(&m.face_poly, nt)
	if h.corner_uvs != nil do reserve(&m.uvs, 3 * nt)
	if h.corner_normals != nil do reserve(&m.normals, 3 * nt)
	if h.polygon_materials != nil do reserve(&m.face_material, nt)
	o := 0
	for p in 0 ..< np {
		n := int(h.polygon_sizes[p])
		object := h.polygon_objects != nil ? h.polygon_objects[p] : 0
		for k in 1 ..< n - 1 {
			append(&m.face_poly, i32(p))
			if h.polygon_materials != nil do append(&m.face_material, h.polygon_materials[p])
			for c in ([3]int{o, o + k, o + k + 1}) {
				v := int(h.corner_vertices[c])
				append(&m.indices, weld(&m, &index, {h.positions[3 * v], h.positions[3 * v + 1], h.positions[3 * v + 2]}, object))
				if h.corner_uvs != nil do append(&m.uvs, [2]f32{h.corner_uvs[2 * c], h.corner_uvs[2 * c + 1]})
				if h.corner_normals != nil do append(&m.normals, linalg.normalize0([3]f32{h.corner_normals[3 * c], h.corner_normals[3 * c + 1], h.corner_normals[3 * c + 2]}))
			}
		}
		o += n
	}
	weld_cracks(&m)
	if len(m.normals) != len(m.indices) do compute_smooth_normals(&m)
	polygons_finish(&m)
	return m, ""
}

// Writes msg into the caller's buffer (cut short to fit, always terminated).
@(private = "file")
host_set_error :: proc(out: ^Host_Output, code: Host_Error, msg: string) -> Host_Error {
	if out != nil && out.error_message != nil && out.error_message_capacity > 0 {
		n := min(len(msg), int(out.error_message_capacity) - 1)
		for i in 0 ..< n do out.error_message[i] = msg[i]
		out.error_message[n] = 0
	}
	return code
}

@(private = "file")
Host_Job :: struct {
	m:      ^Mesh,
	params: Unwrap_Params,
	marks:  ^Seam_Marks,
	r:      Unwrap_Result,
	err:    string,
	done:   bool,
}

@(private = "file")
host_job_run :: proc(job: ^Host_Job) {
	job.r, job.err = unwrap(job.m^, job.params, job.marks)
	job.err = strings.clone(job.err) // may be temp-allocated on this thread
	free_all(context.temp_allocator)
	sync.atomic_store(&job.done, true)
}

// One unwrap for a host. options: the command line's unwrap options
// ("--quality 0.6 --stack"...). progress (may be nil) is called on the
// calling thread about every 20 ms with 0..1; a nonzero return stops the
// unwrap at its next check and the call returns .Cancelled.
host_unwrap :: proc(h: ^Host_Mesh, options: string, progress: Host_Progress, user: rawptr, out: ^Host_Output) -> Host_Error {
	if out == nil || out.struct_size < u32(size_of(Host_Output)) do return host_set_error(nil, .Bad_Argument, "")
	if h == nil || h.struct_size < u32(size_of(Host_Mesh)) do return host_set_error(out, .Bad_Argument, "the mesh is missing or its struct_size is too small")
	if out.corner_uvs == nil do return host_set_error(out, .Bad_Argument, "corner_uvs (the output) is required")
	out.chart_count, out.seam_edges = 0, 0
	out.seam_length, out.stretch, out.stretch_max, out.distorted, out.packed, out.milliseconds = 0, 0, 0, 0, 0, 0

	sync.mutex_lock(&host_mutex)
	defer sync.mutex_unlock(&host_mutex)
	t0 := time.tick_now()

	params, layout, perr, _, weights := parse_unwrap_options(strings.fields(options, context.temp_allocator))
	defer delete(weights)
	if perr != "" do return host_set_error(out, .Bad_Options, perr)
	// --weight MAT=W: the host's material ids (numbers) only.
	for w in weights {
		eq := strings.index_byte(w, '=')
		k, kok := strconv.parse_int(w[:eq])
		x, xok := strconv.parse_f32(w[eq + 1:])
		if !kok || !xok || k < 0 || k >= MAX_MATERIAL_WEIGHTS || x <= 0 do return host_set_error(out, .Bad_Options, fmt.tprintf("--weight %s: needs a material id 0..%d and a weight above 0", w, MAX_MATERIAL_WEIGHTS - 1))
		params.material_weight[k] = x
	}
	if layout != "" do return host_set_error(out, .Bad_Options, "--layout is for the command line only")

	m, merr := host_mesh_build(h)
	if merr != "" do return host_set_error(out, .Bad_Argument, merr)
	defer mesh_destroy(&m)

	np, nc := int(h.polygon_count), int(h.corner_count)
	// First triangle of each polygon.
	first_tri := make([]int, np + 1)
	defer delete(first_tri)
	for p in 0 ..< np do first_tri[p + 1] = first_tri[p] + int(h.polygon_sizes[p]) - 2
	// Input corner -> triangle corner.
	tc := make([]int, nc)
	defer delete(tc)
	{
		o := 0
		for p in 0 ..< np {
			n := int(h.polygon_sizes[p])
			for i in 0 ..< n do tc[o + i] = host_tri_corner(first_tri[p], i, n)
			o += n
		}
	}

	// The host's seams and keep flags as painted marks (both sides of an edge).
	marks: Seam_Marks
	defer seam_marks_destroy(&marks)
	has_marks := false
	{
		edge_of :: proc(m: Mesh, c: int) -> [2]u32 {
			a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
			return {min(a, b), max(a, b)}
		}
		flagged := make(map[[2]u32]bool, 64, context.temp_allocator)
		if h.corner_edge_flags != nil do for c in 0 ..< nc {
			f := h.corner_edge_flags[c]
			if f & HOST_EDGE_SEAM != 0 || (f & HOST_EDGE_HARD != 0 && params.hard_edges) do flagged[edge_of(m, tc[c])] = true
		}
		any_keep := false
		if h.polygon_flags != nil do for p in 0 ..< np do if h.polygon_flags[p] & HOST_POLY_KEEP != 0 { any_keep = true; break }
		if len(flagged) > 0 || any_keep {
			marks = {cut = make([]bool, len(m.indices)), keep = make([]bool, triangle_count(m)), version = 1}
			if len(flagged) > 0 do for c in 0 ..< len(m.indices) do if edge_of(m, c) in flagged do marks.cut[c] = true
			if any_keep do for p in 0 ..< np do if h.polygon_flags[p] & HOST_POLY_KEEP != 0 {
				for t in first_tri[p] ..< first_tri[p + 1] do marks.keep[t] = true
			}
			has_marks = true
		}
	}

	// The unwrap, on a thread of its own when there is a progress callback
	// (which is then called on this thread).
	sync.atomic_store(&unwrap_cancel, false)
	sync.atomic_store(&unwrap_progress, 0)
	job := Host_Job{m = &m, params = params, marks = has_marks ? &marks : nil}
	cancelled := false
	if progress == nil {
		host_job_run(&job)
	} else {
		if progress(0, user) != 0 do return host_set_error(out, .Cancelled, UNWRAP_CANCELLED)
		th := thread.create_and_start_with_poly_data(&job, host_job_run)
		for !sync.atomic_load(&job.done) {
			time.sleep(20 * time.Millisecond)
			if !cancelled && progress(min(sync.atomic_load(&unwrap_progress), 0.99), user) != 0 {
				cancelled = true
				sync.atomic_store(&unwrap_cancel, true)
			}
		}
		thread.join(th)
		thread.destroy(th)
	}
	sync.atomic_store(&unwrap_cancel, false)
	defer unwrap_result_destroy(&job.r)
	defer delete(job.err)
	if cancelled || job.err == UNWRAP_CANCELLED do return host_set_error(out, .Cancelled, UNWRAP_CANCELLED)
	if job.err != "" do return host_set_error(out, .Failed, job.err)
	r := &job.r

	// Outputs, in the host's corner and polygon order.
	for c in 0 ..< nc {
		uv := r.uvs[r.uv_index[tc[c]]]
		out.corner_uvs[2 * c], out.corner_uvs[2 * c + 1] = uv.x, uv.y
	}
	if out.polygon_charts != nil do for p in 0 ..< np do out.polygon_charts[p] = r.face_chart[first_tri[p]]
	if out.corner_seams != nil {
		seam := make(map[[2]u32]bool, len(r.seams), context.temp_allocator)
		for s in r.seams do seam[{min(s[0], s[1]), max(s[0], s[1])}] = true
		for c in 0 ..< nc {
			t := tc[c]
			a, b := m.indices[t], m.indices[t - t % 3 + (t + 1) % 3]
			out.corner_seams[c] = [2]u32{min(a, b), max(a, b)} in seam ? 1 : 0
		}
	}
	out.chart_count = i32(r.chart_count)
	out.seam_edges = i32(len(r.seams))
	out.seam_length, out.stretch, out.stretch_max = r.seam_length, r.stretch_l2, r.stretch_max
	out.distorted, out.packed = r.distorted, r.utilization
	out.milliseconds = time.duration_milliseconds(time.tick_since(t0))
	if progress != nil do progress(1, user)
	return host_set_error(out, .None, "")
}
