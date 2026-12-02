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

USAGE :: `OzoneUV [FILE]                  open the GUI (optionally with a mesh or texture)
OzoneUV IN OUT [options]        unwrap IN and write OUT
    IN:  .obj .gltf .glb .fbx .dae .abc (others through converters.ini, e.g. .blend)
    OUT: .glb .gltf .fbx .obj .abc (by extension)
OzoneUV --selftest              run the built-in tests
OzoneUV --describe FILE         list a model's objects and materials
OzoneUV --make-test OUT.obj [cube|sphere] [N]   write a test mesh

Packing
  --res N              texture size in texels (default 2048)
  --padding P          texels between charts (default 4)
  --no-rotate          don't rotate charts when packing
  --upright            turn charts so the model's up points up in the UV map
  --pack-cuts C        off | few (default) | more: cut charts that hold the
                       packing back; seams grow by at most 30% / 50%
  --layout PNG         also write the UV layout as an image
  --target game|udim   game: one UV map, all charts in 0-1 (materials share the
                       square; with --density after it, that density where
                       the charts fit the square, else the largest that fits);
                       udim: VFX tiles, a fixed density (512 unless --density
                       says) and each material in its own UDIM tiles
  --density T          fixed texel density: T texels per model unit at --res
                       (e.g. 1024 for 10.24 px/cm in a metre-scale file);
                       charts that don't fit spill into UDIM tiles 1002, 1003...
  --weight MAT=W       material MAT (name or index) gets W times the texels
                       (its charts grow by sqrt(W)); may be repeated
  --material-squares S off (default) | own: each material its own 0-1 square
                       | udim: each material its own UDIM tile(s), side by side

Export
  --lightmap [RES]     also write a second UV set for lightmaps (UV1 /
                       TEXCOORD_1 / FBX UV layer 1; OBJ: <OUT>_lightmap.obj):
                       no overlaps, packed for RES texels (default 128)
  --lightmap-padding P texels between lightmap charts (default 2, at least 2)
  --drop-stacked-copies  leave the faces of stacked copies out of the file
                       (e.g. for a bake mesh)
  --uv-hash            print SHA-256 hashes of the UVs, UV indices and charts
                       (to compare builds and machines bit for bit)

Seams
  --quality Q          0 = fewest seams .. 1 = least stretch (default 0.4)
  --hide H             0..1: pull seams into hidden places (default 0.6)
  --up y|z             which axis points up (default y)
  --file-seams         keep the file's own UV seams
  --hard-edges         make the file's hard edges seams (ignored if flat-shaded)
  --only-my-seams      no seams but the file's (above) and painted ones
                       (<model>.ozoneuv from the GUI); a piece that can't lie
                       flat at all gets only the one cut it needs
  --no-keep-polygons   seams may cut through quads and polygons
  --straighten [L]     lay strips (walls, bevels, rims) straight and pack them
                       horizontal if that adds at most L stretch (default 5%;
                       5 or 0.05); --no-straighten: off
  --no-plates          no separate front, back and edge charts for thin plates,
                       and frames not cut at their mitred joints
  --darts              a slit towards the stretched place instead of a split,
                       where that is enough and shorter
  --sym-seams          mirror-symmetric pieces get mirrored seams (cuts twice)

Follow
  --feature-lines F    0..1: seams onto valleys and ridges (default 0.5)
  --texture-edges T    0..1: seams onto colour edges of the model's texture
                       (default 0; needs a base colour texture and UVs)
  --cross-field F      0..1: seams follow the cross field, as in pattern
                       making (default 0.5)
  --parts P            off (default) | main | all: charts per texturable part

Stacking
  --stack              identical pieces share UV space (copies on the original)
  --stack-offset       the same, copies moved by U + 1 (outside the square)
  --stack-tile T       right (default, U + 1) | up (V + 1):
                       where offset copies go
  --mirror             also split symmetric pieces into halves that stack
  --hidden H           normal (default) | shrink | stack: faces lying against
                       another surface

For comparison
  --seams M            ozoneuv (default) | standard | fast (xatlas)
  --flatten F          slim (default) | lscm | xatlas (with xatlas seams)
  --pack P             ozoneuv (default) | xatlas
`

cli :: proc(args: []string) -> int {
	switch args[0] {
	case "--help", "-h", "/?":
		fmt.print(USAGE)
		return 0
	case "--selftest":
		return selftest()
	case "--describe":
		if len(args) < 2 { fmt.eprint(USAGE); return 2 }
		return describe_model(args[1])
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
	// Export-only options (the library writes no files): taken out before the
	// unwrap options are parsed.
	lightmap_res, lightmap_pad := 0, LIGHTMAP_PADDING // 0: no lightmap UVs
	drop_copies := false
	uv_hash := false
	rest := make([dynamic]string, 0, len(args), context.temp_allocator)
	for i := 2; i < len(args); i += 1 {
		switch args[i] {
		case "--lightmap":
			lightmap_res = LIGHTMAP_RES
			if i + 1 < len(args) {
				if v, ok := strconv.parse_int(args[i + 1]); ok { lightmap_res = v; i += 1 }
			}
		case "--lightmap-padding":
			if i + 1 < len(args) { lightmap_pad, _ = strconv.parse_int(args[i + 1]); i += 1 }
		case "--drop-stacked-copies": drop_copies = true
		case "--uv-hash": uv_hash = true // SHA-256 of the UVs (uvhash.odin)
		case: append(&rest, args[i])
		}
	}

	params, layout, perr, usage, weights := parse_unwrap_options(rest[:])
	defer delete(weights)
	if perr != "" {
		if usage do fmt.eprintf("%s\n%s", perr, USAGE)
		else do fmt.eprintln(perr)
		return 2
	}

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
	for w in weights {
		eq := strings.index_byte(w, '=')
		name, value := w[:eq], w[eq + 1:]
		x, xok := strconv.parse_f32(value)
		if !xok || x <= 0 { fmt.eprintfln("--weight %s: the weight must be a number above 0", w); return 2 }
		mat := -1
		for n, k in m.material_names do if n == name do mat = k
		if mat < 0 do if k, kok := strconv.parse_int(name); kok && k >= 0 && k < len(m.images) do mat = k
		if mat < 0 || mat >= MAX_MATERIAL_WEIGHTS || len(m.face_material) != triangle_count(m) { fmt.eprintfln("--weight: no material %q (%d materials; the first %d can be weighted)", name, len(m.images), MAX_MATERIAL_WEIGHTS); return 2 }
		params.material_weight[mat] = x
		fmt.printfln("weight %.3g for material %d (%s)", x, mat, mat < len(m.material_names) ? m.material_names[mat] : "unnamed")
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
	if uv_hash do fmt.println(uv_hash_lines(r))
	if r.tiles > 1 || params.density > 0 || params.material_squares != .Off {
		fmt.printfln("texel density %.4g texels per unit at %d; %d texture square(s), UDIM tiles 1001..%d (%d x %d)", r.texel_density, params.resolution, r.tiles, udim_number((r.tiles_v - 1) * 10 + r.tiles_u - 1), r.tiles_u, r.tiles_v)
		if r.shrunk > 0 do fmt.printfln("%d chart(s) larger than one tile at this density, each scaled down to fill a tile of its own (lower density there)", r.shrunk)
		if r.density_lowered > 0 do fmt.printfln("--target game: at %.6g texels per unit the charts don't fit one square; %.4g used (the largest that fits)", r.density_lowered, r.texel_density)
		if r.fits_size > 0 do fmt.printfln("at this density the charts fit a %d texel texture: --res %d leaves fewer texels empty", r.fits_size, r.fits_size)
	}
	if os.get_env("OZONE_TILECHECK", context.temp_allocator) != "" {
		tc := check_tiles(m, r, params)
		fmt.printfln("tile check: density %.5g, %d squares, %d charts, %d outside their tile, %d shared texels, density / expected %.4f..%.4f, spread within a group %.4f, %d triangles in a chart of another material, %.1f%% of the surface within 2%% of its group's density", r.texel_density, r.tiles, tc.charts, tc.outside, tc.overlaps, tc.ratio_lo, tc.ratio_hi, tc.spread, tc.mixed, tc.even * 100)
	}
	if fs := r.file_seams; fs.uv_edges + fs.hard_edges > 0 do fmt.printfln("seams from the file: %d UV seam edges, %d hard edges", fs.uv_edges, fs.hard_edges)
	if r.file_seams.flat_shaded do fmt.println("hard edges ignored: the file is flat-shaded (most edges are hard)")
	if r.straightened > 0 do fmt.printfln("straightened: %d strip(s)", r.straightened)
	if r.forced_cuts > 0 do fmt.printfln("only my seams: %d piece(s) needed a seam to lie flat (closed, rings or handles)", r.forced_cuts)
	if os.get_env("OZONE_WORST", context.temp_allocator) != "" do debug_worst_faces(m, r)
	if os.get_env("OZONE_EDGES", context.temp_allocator) != "" { debug_edges(m, r); debug_texture_edges(m, r); debug_feature_lines(m, r) }
	if os.get_env("OZONE_MIRROR", context.temp_allocator) != "" do debug_mirrored(m, r)
	if os.get_env("OZONE_SCALES", context.temp_allocator) != "" do debug_chart_scales(m, r)
	if os.get_env("OZONE_CORNERS", context.temp_allocator) != "" do debug_corners(m, r)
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

	opt: Export_Options
	if drop_copies {
		opt.drop_faces = r.face_stacked
		dropped := 0
		for d in r.face_stacked do if d do dropped += 1
		fmt.printfln("stacked copies left out: %d triangles", dropped)
	}
	lm: Unwrap_Result
	defer unwrap_result_destroy(&lm)
	if lightmap_res > 0 {
		lp := lightmap_params(params, lightmap_res, lightmap_pad)
		lerr: string
		lm, lerr = unwrap(m, lp, painted)
		if lerr != "" { fmt.eprintln("lightmap:", lerr); return 1 }
		opt.lightmap_uvs, opt.lightmap_index = lm.uvs, lm.uv_index
		fmt.printfln("lightmap UVs: %d charts for %d texels, padding %d, %.0f%% used", lm.chart_count, lp.resolution, lp.padding, lm.utilization * 100)
		if lm.utilization < 0.2 do fmt.printfln("lightmap: %d charts are too many for %d texels (padding takes most of the space); try a larger --lightmap size", lm.chart_count, lp.resolution)
		if lp.resolution <= 1024 {
			s, t := lightmap_overlaps(m, lm, lp.resolution)
			fmt.printfln("lightmap check: %d overlapping samples, %d texels shared by two charts", s, t)
		}
	}
	if !save_mesh(out_path, m, r.uvs, r.uv_index, opt) { fmt.eprintln("cannot write", out_path); return 1 }
	fmt.println("wrote", out_path)
	if lightmap_res > 0 && strings.to_lower(filepath.ext(out_path), context.temp_allocator) == ".obj" do fmt.println("wrote", lightmap_obj_path(out_path))
	if layout != "" {
		wrote_ok, n_png := save_tile_layouts(m, r, min(params.resolution, 4096), layout)
		if !wrote_ok { fmt.eprintln("cannot write", layout); return 1 }
		if n_png > 1 do fmt.printfln("wrote %d UDIM tile layouts as %s (each tile in use: its number in place of 1001)", n_png, filepath.base(udim_path(layout, 1001)))
		else do fmt.println("wrote", layout)
	}
	if udim_report_wanted(r, params) {
		rep := write_udim_report(&r, params, in_path, out_path, layout)
		if rep == "" { fmt.eprintln("cannot write", udim_report_path(out_path)); return 1 }
		fmt.println("wrote", rep)
	}
	return 0
}

// The unwrap options of the command line (everything after IN OUT), also
// used by the library (dll/: the option string). err is set for a bad
// option; usage: the help text should follow it. layout: --layout's file.
parse_unwrap_options :: proc(args: []string) -> (params: Unwrap_Params, layout: string, err: string, usage: bool, weights: [dynamic]string) {
	params = DEFAULT_UNWRAP
	for i := 0; i < len(args); i += 1 {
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
				return params, layout, "--pack-cuts takes off, few or more", false, weights
			}
		case "--pack":
			switch next(args, &i) {
			case "ozoneuv", "OzoneUV", "ozone":  params.packer = .Ozone // "ozone": the old name
			case "xatlas": params.packer = .Xatlas
			case:
				return params, layout, "--pack takes ozoneuv or xatlas", false, weights
			}
		case "--seams":
			switch next(args, &i) {
			case "standard":  params.mode = .Standard
			case "fast":      params.mode = .Fast
			case "ozoneuv", "OzoneUV", "ozone":     params.mode = .Ozone // "ozone": the old name
			case:
				return params, layout, "--seams takes standard, fast or ozoneuv", false, weights
			}
		case "--flatten":
			switch next(args, &i) {
			case "xatlas": params.flatten = .Xatlas
			case "lscm":   params.flatten = .Lscm
			case "slim":   params.flatten = .Slim
			case:
				return params, layout, "--flatten takes xatlas, lscm or slim", false, weights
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
				return params, layout, "--hidden takes normal, shrink or stack", false, weights
			}
		case "--mirror":    params.stack, params.mirror = true, true
		case "--no-plates": params.plates = false
		case "--sym-seams": params.sym_seams = true
		case "--darts": params.darts = true
		case "--straighten":
			// Optional limit: a number (5 or 0.05 = 5%); 0 = off.
			params.straighten = STRAIGHTEN_LIMIT
			if i + 1 < len(args) {
				if v, vok := strconv.parse_f32(args[i + 1]); vok {
					i += 1
					params.straighten = clamp(v >= 1 ? v / 100 : v, 0, 0.5)
				}
			}
		case "--no-straighten": params.straighten = 0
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
				return params, layout, "--parts takes off, main or all", false, weights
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
				return params, layout, "--up takes y or z", false, weights
			}
		case "--layout":    layout = next(args, &i)
		case "--target":
			// As the GUI's Target buttons; options after it can change single settings.
			switch next(args, &i) {
			case "game": params.density, params.material_squares, params.stack_offset, params.one_square = 0, .Off, false, true
			case "udim":
				params.material_squares = .Udim
				params.one_square = false
				if params.density <= 0 do params.density = 512
			case: return params, layout, "--target takes game or udim", false, weights
			}
		case "--density":
			d, ok := strconv.parse_f32(next(args, &i))
			if !ok || d < 0 do return params, layout, "--density takes texels per model unit (0 = off)", false, weights
			params.density = d
		case "--weight":
			w := next(args, &i)
			if !strings.contains(w, "=") do return params, layout, "--weight takes MATERIAL=W", false, weights
			append(&weights, w)
		case "--material-squares":
			switch next(args, &i) {
			case "off":  params.material_squares = .Off
			case "own":  params.material_squares = .Overlap
			case "udim": params.material_squares = .Udim
			case:
				return params, layout, "--material-squares takes off, own or udim", false, weights
			}
		case "--stack-tile":
			switch next(args, &i) {
			case "right": params.stack_tile = .Right
			case "up":    params.stack_tile = .Up
			case:
				return params, layout, "--stack-tile takes right or up", false, weights
			}
		case:
			return params, layout, fmt.tprintf("unknown option %s", args[i]), true, weights
		}
	}
	params.resolution = clamp(params.resolution, 64, 16384)
	params.padding = clamp(params.padding, 0, 64)
	return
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
	density_selftest(check, &failures)
	boxcut_selftest(check, &failures)
	texture_edges_selftest(check, &failures)
	feature_lines_selftest(check, &failures)
	parts_selftest(check, &failures)
	stack_selftest(check, &failures)
	mirror_selftest(check, &failures)
	mirror_transfer_selftest(check, &failures)
	only_my_seams_selftest(check, &failures)
	seam_marks_selftest(check, &failures)
	theme_selftest(check, &failures)
	chart_edit_selftest(check, &failures)
	texbake_selftest(check, &failures)
	lang_selftest(check, &failures)
	bidi_selftest(check, &failures)
	layers_selftest(check, &failures)
	target_selftest(check, &failures)
	panes_selftest(check, &failures)
	udim_close_selftest(check, &failures)
	udim_report_selftest(check, &failures)
	imagefile_selftest(check, &failures)
	alembic_selftest(check, &failures)
	shape_selftest(check, &failures)
	weld_cracks_selftest(check, &failures)
	gpu_selftest(check, &failures)
	hidden_selftest(check, &failures)
	plates_selftest(check, &failures)
	straighten_selftest(check, &failures)
	bars_selftest(check, &failures)
	symmetric_seams_selftest(check, &failures)
	darts_selftest(check, &failures)
	file_seams_selftest(check, &failures)
	quads_selftest(check, &failures)
	cross_field_selftest(check, &failures)
	cross_field_seams_selftest(check, &failures)
	export_selftest(check, &failures)
	export_meta_selftest(check, &failures)
	dae_selftest(check, &failures)
	converter_selftest(check, &failures)
	host_api_selftest(check, &failures)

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
