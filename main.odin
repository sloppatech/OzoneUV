package ozone

// OzoneUV: a UV unwrapper in the spirit of tileit. Drop a mesh in, press
// Unwrap, see the seams on the model and the charts in the square, save.
//
// This is build step 1 of UnwrapIT-design.md: xatlas does seams, flattening
// and packing; OzoneUV adds the viewer, the quality numbers and the export.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"

main :: proc() {
	all := utf8_args()
	if all == nil do all = os.args
	args := all[1:]
	if len(args) == 0 { gui(); return }
	if len(args) == 1 && !strings.has_prefix(args[0], "-") { gui(args[0]); return }
	if len(args) >= 2 && args[0] == "--autotest" { gui(len(args) > 2 ? args[2] : "", args[1], len(args) > 3 ? args[3] : ""); return }
	os.exit(cli(args))
}

USAGE :: `OzoneUV [FILE]                open the GUI (optionally with a mesh or texture loaded)
OzoneUV IN OUT.obj [options]  unwrap IN (.obj, .gltf, .glb) and write OUT.obj
  --res N          atlas size in texels (default 2048)
  --padding P      texels between charts (default 4)
  --quality Q      0 = fewest seams .. 1 = least stretch (default 0.4)
  --no-rotate      keep charts unrotated when packing
  --upright        turn charts so the model's up points up in the UV map
                   (bricks, wood grain, text); flat-lying charts turn freely
  --pack-cuts C    off, few (default) or more: cut charts that hold the
                   packing back (Box Cutter); seams grow by at most 30%
                   (few) or 50% (more)
  --pack P         ozoneuv (default: own packer, one texel density for all
                   charts) or xatlas (xatlas's packer, for comparison)
  --seams M        seam search: standard (xatlas as published), fast (xatlas,
                   grown incrementally) or ozoneuv (own cutting: few seams in
                   creases, round objects one seam or two halves; SLIM)
  --flatten F      xatlas (default), lscm or slim: OzoneUV's own LSCM, or
                   LSCM followed by SLIM, on its own sparse solver
  --hide H         0..1: pull seams into occluded and downward-facing places
                   (default 0.6; OzoneUV seam search)
  --hidden H       normal (default), shrink or stack: faces nobody can see
                   (lying against another surface, like the bottom of a
                   letter on a dial) get 1% of the space, or stack onto a
                   visible chart of the same outline
  --mirror         also split symmetric pieces into mirrored halves that
                   stack (implies --stack; mirrors their texture too)
  --only-my-seams  no seams but the painted ones (<model>.ozoneuv, from the GUI)
                   and the file's own (with --file-seams and/or --hard-edges):
                   nothing for stretch, packing, parts, plates or halves; a
                   piece that can't lie flat at all (closed, a ring, a handle)
                   gets only the cut it needs
  --file-seams     keep the file's own UV seams as seams (OzoneUV adds more
                   only where a chart would stretch too much)
  --hard-edges     the file's hard edges (split normals, smoothing groups)
                   become seams, as game normal-map baking needs; ignored for
                   flat-shaded files (every edge hard)
  --cross-field F  0..1: seams follow the cross field (along and around the
                   shape, as in pattern making; default 0.5, 0 = off)
  --no-keep-polygons  seams may run along the diagonals of the file's quads and
                   polygons (they are written as triangles there); can pack tighter
  --no-plates      don't give thin plates (a pull tab, a card, a blade)
                   separate front, back and edge charts
  --stack          identical pieces (buttons, rivets, mirrored parts) share
                   their UV space; copies lie exactly on their original,
                   inside the square
  --stack-offset   like --stack, but copies are moved by U + 1 (outside the
                   square), so bakers see only one of them
  --stack-overlap  the same as --stack (kept for older scripts)
  --parts P        off (default), main or all: cut the model into the parts
                   an artist textures on their own first (colour regions of
                   the texture, feature lines, materials); "all" down to
                   buttons and belt loops
  --feature-lines F  0..1: pull seams onto valleys and ridges of the surface
                   (default 0.5)
                   (curvature feature lines, e.g. where a belt meets the body)
  --texture-edges T  0..1: pull seams onto colour edges of the model's own
                   texture (default 0: off; needs a base colour texture and
                   the file's UVs)
  --up y|z         which axis points up (default y; z for many OBJ exports)
  --layout PNG     also write the UV layout as an image
OzoneUV --selftest            unwrap test meshes and check the results
OzoneUV --make-test OUT.obj [cube|sphere] [N]
`

cli :: proc(args: []string) -> int {
	switch args[0] {
	case "--help", "-h", "/?":
		fmt.print(USAGE)
		return 0
	case "--selftest":
		return selftest()
	case "--bench-solver":
		bench_solver()
		return 0
	case "--make-test":
		if len(args) < 2 { fmt.eprint(USAGE); return 2 }
		kind := len(args) > 2 ? args[2] : "sphere"
		n := 12
		if len(args) > 3 do n, _ = strconv.parse_int(args[3])
		m := kind == "cube" ? make_test_cube(max(n, 1)) : make_test_sphere(max(n, 1))
		defer mesh_destroy(&m)
		ids := make([]u32, len(m.indices))
		defer delete(ids)
		uvs := [][2]f32{{0, 0}}
		if !save_obj(args[1], m, uvs, ids) { fmt.eprintln("cannot write", args[1]); return 1 }
		fmt.printf("wrote %s: %d vertices, %d triangles\n", args[1], len(m.positions), triangle_count(m))
		return 0
	}
	if len(args) < 2 || strings.has_prefix(args[1], "-") { fmt.eprint(USAGE); return 2 }
	in_path, out_path := args[0], args[1]
	params := DEFAULT_UNWRAP
	layout := ""
	for i := 2; i < len(args); i += 1 {
		next :: proc(args: []string, i: ^int) -> string {
			i^ += 1
			return i^ < len(args) ? args[i^] : ""
		}
		switch args[i] {
		case "--res":     params.resolution, _ = strconv.parse_int(next(args, &i))
		case "--padding": params.padding, _ = strconv.parse_int(next(args, &i))
		case "--quality":
			q, _ := strconv.parse_f32(next(args, &i))
			params.quality = q
		case "--no-rotate": params.rotate = false
		case "--upright":   params.upright = true
		case "--pack-cuts":
			switch next(args, &i) {
			case "off":  params.pack_cuts = .Off
			case "few":  params.pack_cuts = .Few
			case "more": params.pack_cuts = .More
			case:
				fmt.eprintln("--pack-cuts takes off, few or more")
				return 2
			}
		case "--pack":
			switch next(args, &i) {
			case "ozoneuv", "OzoneUV", "ozone":  params.packer = .Ozone // "ozone": the old name
			case "xatlas": params.packer = .Xatlas
			case:
				fmt.eprintln("--pack takes ozoneuv or xatlas")
				return 2
			}
		case "--seams":
			switch next(args, &i) {
			case "standard":  params.mode = .Standard
			case "fast":      params.mode = .Fast
			case "ozoneuv", "OzoneUV", "ozone":     params.mode = .Ozone // "ozone": the old name
			case:
				fmt.eprintln("--seams takes standard, fast or ozoneuv")
				return 2
			}
		case "--flatten":
			switch next(args, &i) {
			case "xatlas": params.flatten = .Xatlas
			case "lscm":   params.flatten = .Lscm
			case "slim":   params.flatten = .Slim
			case:
				fmt.eprintln("--flatten takes xatlas, lscm or slim")
				return 2
			}
		case "--hide":
			h, _ := strconv.parse_f32(next(args, &i))
			params.hide = clamp(h, 0, 1)
		case "--stack":     params.stack = true
		case "--stack-overlap": params.stack, params.stack_offset = true, false
		case "--stack-offset": params.stack, params.stack_offset = true, true
		case "--hidden":
			switch next(args, &i) {
			case "normal": params.hidden = .Normal
			case "shrink": params.hidden = .Shrink
			case "stack":  params.hidden = .Stack
			case:
				fmt.eprintln("--hidden takes normal, shrink or stack")
				return 2
			}
		case "--mirror":    params.stack, params.mirror = true, true
		case "--no-plates": params.plates = false
		case "--file-seams": params.file_uv_seams = true
		case "--only-my-seams": params.only_my_seams = true
		case "--hard-edges": params.hard_edges = true
		case "--no-keep-polygons": params.keep_polygons = false
		case "--cross-field": v, _ := strconv.parse_f32(next(args, &i)); params.follow_field = clamp(v, 0, 1)
		case "--parts":
			switch next(args, &i) {
			case "off":  params.parts = .Off
			case "main": params.parts = .Main
			case "all":  params.parts = .All
			case:
				fmt.eprintln("--parts takes off, main or all")
				return 2
			}
		case "--feature-lines":
			fl, _ := strconv.parse_f32(next(args, &i))
			params.feature_lines = clamp(fl, 0, 1)
		case "--texture-edges":
			e, _ := strconv.parse_f32(next(args, &i))
			params.texture_edges = clamp(e, 0, 1)
		case "--up":
			switch next(args, &i) {
			case "y", "Y": params.up = .Y
			case "z", "Z": params.up = .Z
			case:
				fmt.eprintln("--up takes y or z")
				return 2
			}
		case "--layout":    layout = next(args, &i)
		case:
			fmt.eprintf("unknown option %s\n%s", args[i], USAGE)
			return 2
		}
	}
	params.resolution = clamp(params.resolution, 64, 16384)
	params.padding = clamp(params.padding, 0, 64)

	m, ok := mesh_load(in_path)
	if !ok { fmt.eprintf("%s: %s\n", in_path, mesh_load_error); return 1 }
	defer mesh_destroy(&m)
	fmt.printf("%s: %d vertices, %d triangles\n", filepath.base(in_path), len(m.positions), triangle_count(m))
	if mesh_load_welded > 0 do fmt.printfln("cracks closed: %d duplicated vertices merged", mesh_load_welded)
	if len(m.images) > 0 {
		textured := 0
		for img in m.images do if img.w > 0 do textured += 1
		fmt.printfln("materials: %d, %d with a base colour texture", len(m.images), textured)
	}
	if os.get_env("OZONE_PARTSONLY", context.temp_allocator) != "" {
		// Debug: only the part segmentation (quick tuning).
		lines := feature_line_strength(m)
		for mode in ([]Parts_Mode{.Main, .All}) { part, _ := find_parts(m, mode, lines); delete(part) }
		return 0
	}
	if own, has_own := result_from_mesh_uvs(m); has_own {
		// The file's own UVs, measured the same way (to compare with an artist's map).
		fmt.printfln("file's own UVs: %d charts  seams %.3g  stretch %.3f, %.0f%% over 10%%, worst %.2f",
			own.chart_count, own.seam_length, own.stretch_l2, own.distorted * 100, own.stretch_max)
		unwrap_result_destroy(&own)
	}

	t0 := time.tick_now()
	// Seams painted in the GUI (<file>.ozoneuv next to the model).
	painted: ^Seam_Marks
	saved, found, total, has_marks := seam_marks_load(seam_marks_path(in_path), m)
	defer seam_marks_destroy(&saved)
	if has_marks { painted = &saved; fmt.printfln("painted marks: %d of %d found (%s)", found, total, filepath.base(seam_marks_path(in_path))) }
	r, err := unwrap(m, params, painted)
	if err != "" { fmt.eprintln(err); return 1 }
	defer unwrap_result_destroy(&r)
	r.ms = time.duration_milliseconds(time.tick_since(t0))
	fmt.println(describe_result(r))
	if fs := r.file_seams; fs.uv_edges + fs.hard_edges > 0 do fmt.printfln("seams from the file: %d UV seam edges, %d hard edges", fs.uv_edges, fs.hard_edges)
	if r.file_seams.flat_shaded do fmt.println("hard edges ignored: the file is flat-shaded (most edges are hard)")
	if r.forced_cuts > 0 do fmt.printfln("only my seams: %d piece(s) needed a seam to lie flat (closed, rings or handles)", r.forced_cuts)
	if os.get_env("OZONE_WORST", context.temp_allocator) != "" do debug_worst_faces(m, r)
	if os.get_env("OZONE_EDGES", context.temp_allocator) != "" { debug_edges(m, r); debug_texture_edges(m, r); debug_feature_lines(m, r) }
	if os.get_env("OZONE_MIRROR", context.temp_allocator) != "" do debug_mirrored(m, r)
	if os.get_env("OZONE_SCALES", context.temp_allocator) != "" do debug_chart_scales(m, r)
	{
		// How visible the seams are: their length-weighted visibility (1 = all
		// in plain view; lower = better hidden).
		vis := seam_visibility(m, up_vector(params.up))
		defer delete(vis)
		num, den: f64
		for s in r.seams {
			l := f64(linalg.length(m.positions[s[0]] - m.positions[s[1]]))
			num += l * f64(vis[s[0]] + vis[s[1]]) / 2
			den += l
		}
		surface, total: f64
		for t in 0 ..< triangle_count(m) do for k in 0 ..< 3 {
			a, b := m.indices[3 * t + k], m.indices[3 * t + (k + 1) % 3]
			l := f64(linalg.length(m.positions[a] - m.positions[b]))
			surface += l * f64(vis[a] + vis[b]) / 2
			total += l
		}
		if den > 0 do fmt.printfln("seam exposure %.2f (surface average %.2f; lower = seams better hidden)", num / den, surface / max(total, 1e-30))
	}
	if r.slim_iterations > 0 do fmt.printfln("SLIM: %d iterations over all charts, %d started from Tutte", r.slim_iterations, r.slim_tutte)
	if r.lscm_failed > 0 do fmt.printfln("LSCM could not flatten %d chart(s); they keep xatlas's shape", r.lscm_failed)

	if !save_mesh(out_path, m, r.uvs, r.uv_index) { fmt.eprintln("cannot write", out_path); return 1 }
	fmt.println("wrote", out_path)
	if layout != "" {
		if !save_layout_png(m, r, min(params.resolution, 4096), layout) { fmt.eprintln("cannot write", layout); return 1 }
		fmt.println("wrote", layout)
	}
	return 0
}

// Checks the parts that can be checked without looking: UVs inside the
// square, no NaNs, charts cover every triangle, seams on a closed mesh, the
// OBJ round trip, and that the quality slider moves the result the right way.
selftest :: proc() -> int {
	failures := 0
	check :: proc(failures: ^int, ok: bool, what: string, args: ..any) {
		fmt.printf("  %s  ", ok ? "ok  " : "FAIL")
		fmt.printfln(what, ..args)
		if !ok do failures^ += 1
	}

	fmt.println("singular values")
	{
		s1, s2 := singular_values_2x2(matrix[2, 2]f32{3, 0, 0, 2})
		check(&failures, abs(s1 - 3) < 1e-5 && abs(s2 - 2) < 1e-5, "diag(3,2) -> %.4f %.4f", s1, s2)
		c, s := math.cos(f32(0.7)), math.sin(f32(0.7))
		s1, s2 = singular_values_2x2(matrix[2, 2]f32{c, -s, s, c} * matrix[2, 2]f32{2, 0, 0, 0.5})
		check(&failures, abs(s1 - 2) < 1e-4 && abs(s2 - 0.5) < 1e-4, "rotated diag(2,0.5) -> %.4f %.4f", s1, s2)
	}

	stretch_by_quality: [2]f32
	charts_by_quality: [2]int
	for kind in ([]string{"cube", "sphere"}) {
		fmt.println(kind)
		m := kind == "cube" ? make_test_cube(6) : make_test_sphere(16)
		defer mesh_destroy(&m)
		for q, qi in ([]f32{0.1, 0.9}) {
			p := DEFAULT_UNWRAP
			p.mode = .Standard // xatlas coverage; OzoneUV has its own tests
			p.resolution = 1024
			p.quality = q
			r, err := unwrap(m, p)
			defer unwrap_result_destroy(&r)
			check(&failures, err == "", "unwrap quality %.1f %s", q, err)
			if err != "" do continue
			inside, finite := true, true
			for uv in r.uvs {
				if math.is_nan(uv.x) || math.is_nan(uv.y) do finite = false
				if uv.x < 0 || uv.x > 1 || uv.y < 0 || uv.y > 1 do inside = false
			}
			check(&failures, finite && inside, "UVs finite and inside the square")
			all_charted := true
			for c in r.face_chart do if c < 0 || int(c) >= r.chart_count do all_charted = false
			check(&failures, r.chart_count > 0 && all_charted, "%d charts, every triangle in one", r.chart_count)
			check(&failures, len(r.seams) > 0, "closed surface needs seams: %d edges, length %.2f", len(r.seams), r.seam_length)
			check(&failures, r.stretch_l2 >= 0.999 && r.stretch_l2 < 2, "stretch %.3f (1 = none), worst %.2f", r.stretch_l2, r.stretch_max)
			check(&failures, r.utilization > 0.3, "packed %.0f%%", r.utilization * 100)
			if kind == "sphere" { stretch_by_quality[qi] = r.stretch_l2; charts_by_quality[qi] = r.chart_count }
			if kind == "cube" && qi == 0 {
				// Round trip through OBJ: same triangles, same UVs.
				path, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "ozone_selftest.obj"}, context.temp_allocator)
				saved := save_obj(path, m, r.uvs, r.uv_index)
				m2, loaded := mesh_load(path)
				defer mesh_destroy(&m2)
				os.remove(path)
				same := saved && loaded && triangle_count(m2) == triangle_count(m) && len(m2.uvs) == len(m.indices)
				if same do for c in 0 ..< len(m.indices) {
					if abs(m2.uvs[c].x - r.uvs[r.uv_index[c]].x) > 1e-5 || abs(m2.uvs[c].y - r.uvs[r.uv_index[c]].y) > 1e-5 { same = false; break }
				}
				check(&failures, same, "OBJ round trip keeps triangles and UVs")
			}
		}
	}
	fmt.println("quality slider")
	check(&failures, charts_by_quality[1] >= charts_by_quality[0], "more quality -> not fewer charts (%d -> %d)", charts_by_quality[0], charts_by_quality[1])
	check(&failures, stretch_by_quality[1] <= stretch_by_quality[0] + 1e-3, "more quality -> not more stretch (%.3f -> %.3f)", stretch_by_quality[0], stretch_by_quality[1])

	fmt.println("repack (packing-only changes keep the seams)")
	{
		m := make_test_sphere(30)
		defer mesh_destroy(&m)
		cache: Atlas_Cache
		defer atlas_cache_destroy(&cache)
		p := DEFAULT_UNWRAP
		p.mode = .Standard
		p.pack_cuts = .Off // cuts made to pack tighter depend on the size; they have their own test
		t0 := time.tick_now()
		r1, _ := unwrap_cached(&cache, m, p)
		full := time.duration_milliseconds(time.tick_since(t0))
		defer unwrap_result_destroy(&r1)
		p.padding, p.resolution, p.rotate = 8, 1024, false
		t1 := time.tick_now()
		r2, _ := unwrap_cached(&cache, m, p)
		repack := time.duration_milliseconds(time.tick_since(t1))
		defer unwrap_result_destroy(&r2)
		same_charts := r2.chart_count == r1.chart_count
		for c, t in r1.face_chart do if r2.face_chart[t] != c { same_charts = false; break }
		check(&failures, !r1.repacked && r2.repacked && same_charts, "same %d charts after padding/size/rotate change", r2.chart_count)
		check(&failures, repack < full, "repack %.0f ms vs full %.0f ms", repack, full)
		p.quality = 0.9
		r3, _ := unwrap_cached(&cache, m, p)
		defer unwrap_result_destroy(&r3)
		check(&failures, !r3.repacked, "quality change searches seams again")
	}

	solver_selftest(check, &failures)
	lscm_selftest(check, &failures)
	slim_selftest(check, &failures)
	cut_selftest(check, &failures)
	packer_selftest(check, &failures)
	boxcut_selftest(check, &failures)
	texture_edges_selftest(check, &failures)
	feature_lines_selftest(check, &failures)
	parts_selftest(check, &failures)
	stack_selftest(check, &failures)
	mirror_selftest(check, &failures)
	mirror_transfer_selftest(check, &failures)
	only_my_seams_selftest(check, &failures)
	seam_marks_selftest(check, &failures)
	weld_cracks_selftest(check, &failures)
	gpu_selftest(check, &failures)
	hidden_selftest(check, &failures)
	plates_selftest(check, &failures)
	file_seams_selftest(check, &failures)
	quads_selftest(check, &failures)
	cross_field_selftest(check, &failures)
	cross_field_seams_selftest(check, &failures)
	export_selftest(check, &failures)
	dae_selftest(check, &failures)
	converter_selftest(check, &failures)

	fmt.println("glTF")
	{
		// Embedded buffer, unwelded corners, a parent scale and a child translation.
		m := make_test_cube(3)
		defer mesh_destroy(&m)
		path, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "ozone_selftest.gltf"}, context.temp_allocator)
		saved := save_test_gltf(path, m)
		m2, loaded := mesh_load(path)
		defer mesh_destroy(&m2)
		os.remove(path)
		check(&failures, saved && loaded, "write and read back %s", loaded ? "" : mesh_load_error)
		if loaded {
			check(&failures, triangle_count(m2) == triangle_count(m) && len(m2.positions) == len(m.positions),
				"same triangles, corners welded again (%d vertices)", len(m2.positions))
			lo, hi := mesh_bounds(m2)
			check(&failures, abs(lo.x) < 1e-4 && abs(hi.x - 4) < 1e-4 && abs(lo.y + 2) < 1e-4 && abs(hi.y - 2) < 1e-4,
				"node transforms applied: x %.2f..%.2f, y %.2f..%.2f", lo.x, hi.x, lo.y, hi.y)
		}
	}

	if failures == 0 do fmt.println("all passed")
	else do fmt.printf("%d FAILED\n", failures)
	return failures == 0 ? 0 : 1
}
