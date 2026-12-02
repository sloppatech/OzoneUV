package ozone

// GUI: drop a mesh in, press Unwrap (or Space), see the seams on the model
// on the left and the charts in the square on the right, save.
//
// Both views draw the same triangles with one small shader: the 3D view with
// a headlight, the UV view flat with the triangles placed at their UVs. The
// window has 4x MSAA, so both are drawn straight to the screen inside their
// own viewport.

import "core:c"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

View :: enum i32 { Checker, Texture, Stretch, Charts, Hidden, Lines, Field }
VIEW_NAMES := []string{"Checker", "Texture", "Stretch", "Charts", "Hidden", "Lines", "Field"}

LOGO_PNG :: #load("assets/logo_256.png") // tools/make_logo.ps1

RESOLUTIONS := []int{512, 1024, 2048, 4096}
RESOLUTION_NAMES := []string{"512", "1K", "2K", "4K"}

// One unwrap on a background thread, so the window stays responsive.
Job :: struct {
	mesh:   ^Mesh, // the app's mesh; not changed while a job runs
	cache:  ^Atlas_Cache, // the app's charted atlas; only this job touches it while it runs
	marks:  Seam_Marks,   // a copy: painting goes on while the job runs
	params: Unwrap_Params,
	result: Unwrap_Result,
	err:    string,
	done:   bool, // set atomically by the worker
	thread: ^thread.Thread,
}

App :: struct {
	mesh:          Mesh,
	mesh_path:     string,
	has_mesh:      bool,
	center:        [3]f32, // display normalisation: the mesh fits a unit sphere
	radius:        f32,
	result:        Unwrap_Result, // the last unwrap
	has_result:    bool,
	original:      Unwrap_Result, // the file's own UVs, measured
	has_original:  bool,
	vis:           []f32,   // seam visibility per vertex (Hidden view), for vis_up
	vis_up:        Up_Axis,
	lines:         []f32,   // per corner: feature-line strength (Lines view)
	tex_lines:     []f32,   // per corner: texture colour-edge strength (Lines view; nil if no texture)
	have_lines:    bool,
	field:         Cross_Field, // the cross field (Field view), computed on first use
	field_lines:   [dynamic][2][3]f32, // its crosses, display space
	cache:         Atlas_Cache, // charts of the current mesh, so packing-only changes are quick
	params:        Unwrap_Params,
	last_params:   Unwrap_Params,
	job:           ^Job,
	rerun:         bool,
	auto_unwrap:   bool, // a changed setting unwraps again by itself (FILE: Auto unwrap)
	target_mem:    [Target]Target_Memory, // each target's last settings and result (targets.odin)
	pending_drop:  []string, // meshes dropped while a job was running
	view:          View,
	tiles:         f32,
	wire:          bool,
	show_seams:    bool,
	checker:       rl.Texture2D,
	user_tex:      rl.Texture2D,
	has_user_tex:  bool,
	user_tex_name: string,
	shader:        rl.Shader,
	loc_light:     c.int,
	loc_tiles:     c.int,
	loc_flat:      c.int,
	material:      rl.Material,
	gpu:           [dynamic]Gpu_Part, // one per texture in use
	gpu_ready:     bool,
	part_tex:      [dynamic]Part_Texture, // textures put on single charts
	face_tex:      []i32, // per triangle: index into part_tex, -1 = the model's texture
	sel_face:      int,   // a face of the selected chart, -1 = none (a face, so it survives re-unwraps)
	edit:          Chart_Edit, // more selected charts, UV edits, pins (chartedit.odin)
	sel_outline:   [dynamic][2][2]f32, // the selected chart's border in UV space
	sel_lines:     [dynamic][2][3]f32, // and on the model, display space
	poly_wire3d:   [dynamic][2][3]f32, // wireframe of the file's polygons (no diagonals), display space; empty: triangles
	poly_wire_uv:  [dynamic][2][2]f32, // the same in UV space
	press_pos:     [2]f32, // where the last mouse button went down (click or drag?)
	panel_scroll:  f32, // settings panel: how far it is scrolled (only when the window is too short)
	save_png:      bool, // Save also writes the UV layout as <name>_layout.png
	straighten_limit: f32, // the Straighten slider (kept while Straighten is off)
	save_lightmap: bool, // Save also writes a second UV set for lightmaps (exportmeta.odin)
	drop_copies:   bool, // Save leaves the faces of stacked copies out
	panel_h:       f32, // and how tall its content was last frame
	seam_lines:    [dynamic][2][3]f32, // display space
	outline:       [dynamic][2][2]f32, // chart borders in UV space
	outline_dim:   [dynamic][2][2]f32, // with a layer shown: the other layers' chart borders
	layer_of:      []i32, // per chart its layer (layers.odin)
	layer_count:   int,
	layer:         i32, // the layer shown in front, -1: all
	uv_extent:     [2]int, // UDIM tile columns / rows the UV view was last framed for (udim.odin)
	layer_drag:    bool, // the Layers slider is being dragged
	corner_slot:   [][2]i32, // per corner: its GPU part and vertex there (build_gpu), so G / R / T can update just the moving ones
	yaw, pitch:    f32,
	dist:          f32,
	target:        [3]f32,
	uv_zoom:       f32,
	uv_pan:        [2]f32,
	drag:          enum { None, Orbit, Pan, UV_Pan, Paint, Gap_Left, Gap_Middle },
	gap_click:     f64, // time of the last press on a gap (double-click resets it)
	brush:         Brush,
	marks:         Seam_Marks, // painted seams and kept areas (seam brush)
	last_marks:    int,        // marks.version of the last unwrap
	mark_lines:    [dynamic][2][3]f32, // painted seams, display space
	hover_ok:      bool,       // brush cursor
	hover_point:   [3]f32,
	hover_normal:  [3]f32,
	status:        string,
	logo:          rl.Texture2D, // the OzoneUV logo (assets/logo_256.png, built into the program)
}

// The triangles that show one texture: the corners of the model, normalised,
// and the same corners at their UVs.
Gpu_Part :: struct {
	g3, guv: rl.Mesh,
	tex:     i32, // index into part_tex, -1 = the model's texture
}

Part_Texture :: struct {
	tex:  rl.Texture2D,
	name: string,
}

// The chart the selected face belongs to in the shown UVs, -1 = none.
selected_chart :: proc(app: ^App) -> i32 {
	r, ok := displayed(app)
	if !ok || app.sel_face < 0 || app.sel_face >= len(r.face_chart) do return -1
	return r.face_chart[app.sel_face]
}

set_status :: proc(app: ^App, format: string, args: ..any) {
	delete(app.status)
	// Translated (lang.odin); the arguments as they are. A translation may pick
	// its arguments by number (%[0]d) and leave one out, such as the English
	// plural "s": the note fmt adds for an unused argument is dropped then.
	f := tr(format)
	s := fmt.tprintf(f, ..args)
	if f != format do if i := strings.index(s, "%!(EXTRA"); i >= 0 do s = s[:i]
	app.status = strings.clone(s)
}

// The UVs currently shown: the last unwrap, else the file's own.
displayed :: proc(app: ^App) -> (^Unwrap_Result, bool) {
	if app.has_result do return &app.result, true
	if app.has_original do return &app.original, true
	return nil, false
}

// ---------------------------------------------------------------------------
// Shader

VS :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in vec3 vertexNormal;
in vec4 vertexColor;
uniform mat4 mvp;
out vec2 fragTexCoord;
out vec3 fragNormal;
out vec4 fragColor;
void main() {
	fragTexCoord = vertexTexCoord;
	fragNormal = vertexNormal;
	fragColor = vertexColor;
	gl_Position = mvp * vec4(vertexPosition, 1.0);
}`

FS :: `#version 330
in vec2 fragTexCoord;
in vec3 fragNormal;
in vec4 fragColor;
uniform sampler2D texture0;
uniform vec4 colDiffuse;
uniform vec3 lightDir;
uniform float tiles;
uniform float flatShade;
out vec4 finalColor;
void main() {
	vec4 t = texture(texture0, fragTexCoord * tiles);
	float l = mix(0.25 + 0.75 * abs(dot(normalize(fragNormal), lightDir)), 1.0, flatShade);
	finalColor = vec4(t.rgb * fragColor.rgb * colDiffuse.rgb * l, 1.0);
}`

// A checker in which every cell is different: hue runs along u, brightness
// along v, so stretched, flipped or rotated charts are easy to spot.
make_checker :: proc() -> rl.Texture2D {
	SIZE :: 1024
	CELLS :: 16
	px := make([]u8, SIZE * SIZE * 4)
	defer delete(px)
	for y in 0 ..< SIZE do for x in 0 ..< SIZE {
		i, j := x * CELLS / SIZE, (SIZE - 1 - y) * CELLS / SIZE // j counts up with v
		v := theme.checker_dark + (theme.checker_bright - theme.checker_dark) * f32(j) / (CELLS - 1)
		if (i + j) % 2 == 1 do v *= 0.72
		col := hsv_to_rgb(f32(i) / CELLS, theme.checker_saturation, v)
		if x % (SIZE / CELLS) == 0 || y % (SIZE / CELLS) == 0 do col = ([4]u8)(theme.checker_line)
		copy(px[4 * (y * SIZE + x):][:4], col[:])
	}
	tex := rl.LoadTextureFromImage(rl.Image{raw_data(px), SIZE, SIZE, 1, .UNCOMPRESSED_R8G8B8A8})
	rl.GenTextureMipmaps(&tex)
	rl.SetTextureFilter(tex, .TRILINEAR)
	rl.SetTextureWrap(tex, .REPEAT)
	return tex
}

white_texture :: proc() -> rl.Texture2D {
	return {id = rlgl.GetTextureIdDefault(), width = 1, height = 1, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
}

// ---------------------------------------------------------------------------
// GPU meshes

@(private = "file")
rl_array :: proc($T: typeid, count: int) -> [^]T {
	return cast([^]T)rl.MemAlloc(c.uint(count * size_of(T)))
}

// Model position -> view space: centred, unit size, and turned so the
// chosen up axis points up on screen (Z-up files would lie on their side).
display_pos :: proc(app: ^App, p: [3]f32) -> [3]f32 {
	return display_dir(app, (p - app.center) / app.radius)
}

display_dir :: proc(app: ^App, d: [3]f32) -> [3]f32 {
	return app.params.up == .Z ? [3]f32{d.x, d.z, -d.y} : d
}

// Rebuilds what the views draw from the mesh, the shown UVs and the view.
build_gpu :: proc(app: ^App) {
	if !rl.IsWindowReady() do return // selftests edit without a window: nothing to draw
	if app.gpu_ready {
		for &g in app.gpu { rl.UnloadMesh(g.g3); rl.UnloadMesh(g.guv) }
		clear(&app.gpu)
		app.gpu_ready = false
	}
	clear(&app.seam_lines)
	clear(&app.outline)
	clear(&app.outline_dim)
	clear(&app.sel_outline)
	clear(&app.sel_lines)
	clear(&app.poly_wire3d)
	clear(&app.poly_wire_uv)
	if !app.has_mesh do return
	m := &app.mesh
	r, has_uv := displayed(app)
	// Layers: charts that don't overlap each other share one (layers.odin).
	// Not while charts are being moved (G / R / T): every frame would redo it (the
	// layers stay as they were); the build when the edit ends does.
	if app.edit.mode == .None {
		delete(app.layer_of)
		app.layer_of, app.layer_count = nil, 0
		if has_uv do app.layer_of, app.layer_count = chart_layers(m^, r^)
	}
	if app.layer_count >= 2 && app.layer >= i32(app.layer_count) do app.layer = -1 // kept while there are no layers (unwrapping), so it survives a re-unwrap
	if app.view == .Hidden && (app.vis == nil || app.vis_up != app.params.up) {
		delete(app.vis)
		app.vis = seam_visibility(m^, up_vector(app.params.up))
		app.vis_up = app.params.up
	}
	if app.view == .Lines && !app.have_lines {
		app.lines = feature_line_strength(m^)
		if os.get_env("OZONE_LINES", context.temp_allocator) != "features" do app.tex_lines = texture_edge_strength(m^)
		app.have_lines = true
	}
	if app.view == .Field && app.field.dir == nil do app.field = cross_field(m^)

	make_mesh :: proc(n: int) -> rl.Mesh {
		return {
			vertexCount = c.int(n), triangleCount = c.int(n / 3),
			vertices = rl_array(f32, 3 * n), texcoords = rl_array(f32, 2 * n),
			normals = rl_array(f32, 3 * n), colors = rl_array(u8, 4 * n),
		}
	}
	// One pair of meshes per texture in use: the model's, then each chart texture.
	nf := triangle_count(m^)
	if len(app.face_tex) != nf {
		delete(app.face_tex)
		app.face_tex = make([]i32, nf)
		for &x in app.face_tex do x = -1
	}
	sel := chart_selection(app) // per chart (chartedit.odin), nil: none
	if len(app.corner_slot) != len(m.indices) { delete(app.corner_slot); app.corner_slot = make([][2]i32, len(m.indices)) }
	for tex in -1 ..< i32(len(app.part_tex)) {
		count := 0
		for x in app.face_tex do if x == tex do count += 1
		if count == 0 do continue
		g3, guv := make_mesh(3 * count), make_mesh(3 * count)
		gi := 0
		// With a layer shown, its triangles come last: drawn over the other layers.
		for front in ([]bool{false, true}) do for t in 0 ..< nf do if app.face_tex[t] == tex && in_layer(app, r, has_uv, t) == front {
			for k in 0 ..< 3 {
				build_corner(app, r, has_uv, &g3, &guv, 3 * t + k, gi, sel)
				if 3 * t + k < len(app.corner_slot) do app.corner_slot[3 * t + k] = {i32(len(app.gpu)), i32(gi)}
				gi += 1
			}
		}
		rl.UploadMesh(&g3, false)
		rl.UploadMesh(&guv, false)
		append(&app.gpu, Gpu_Part{g3, guv, tex})
	}
	app.gpu_ready = true

	// Field view: a cross on (up to ~20000) faces.
	clear(&app.field_lines)
	if app.view == .Field && app.field.dir != nil {
		step := max(1, nf / 20000)
		for f := 0; f < nf; f += step {
			p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
			cr := linalg.cross(p1 - p0, p2 - p0)
			n := linalg.normalize0(cr)
			h := 0.35 * math.sqrt(linalg.length(cr) / 2)
			c := (p0 + p1 + p2) / 3
			u := app.field.dir[f] * h
			v := linalg.cross(n, app.field.dir[f]) * h
			append(&app.field_lines, [2][3]f32{display_pos(app, c - u), display_pos(app, c + u)})
			append(&app.field_lines, [2][3]f32{display_pos(app, c - v), display_pos(app, c + v)})
		}
	}

	// The file's polygon edges, for the wireframe (each edge once in 3D; in UV
	// space only once there are UVs, so a file without UVs shows them too).
	build_poly_wire(app, r, has_uv)
	if !has_uv do return
	for s in r.seams {
		a := display_pos(app, m.positions[s[0]])
		b := display_pos(app, m.positions[s[1]])
		append(&app.seam_lines, [2][3]f32{a, b})
	}
	// Chart borders: atlas edges used by one triangle only.
	count := make(map[[2]u32]int, context.temp_allocator)
	front := make(map[[2]u32]bool, context.temp_allocator) // with a layer shown: the edge belongs to it
	for t in 0 ..< triangle_count(m^) do for k in 0 ..< 3 {
		e := [2]u32{r.uv_index[3 * t + k], r.uv_index[3 * t + (k + 1) % 3]}
		if e[0] > e[1] do e[0], e[1] = e[1], e[0]
		count[e] += 1
		if in_layer(app, r, has_uv, t) do front[e] = true
	}
	// While G / R / T moves the selection, its borders are left out here: they
	// follow the mouse as sel_outline (gpu_move_selection).
	moving: map[[2]u32]bool
	if app.edit.mode != .None && sel != nil {
		moving = make(map[[2]u32]bool, 256, context.temp_allocator)
		for t in 0 ..< nf do if ch := r.face_chart[t]; ch >= 0 && sel[ch] do for k in 0 ..< 3 {
			e := [2]u32{r.uv_index[3 * t + k], r.uv_index[3 * t + (k + 1) % 3]}
			if e[0] > e[1] do e[0], e[1] = e[1], e[0]
			moving[e] = true
		}
	}
	for e, k in count do if k == 1 && !(e in moving) do append(front[e] ? &app.outline : &app.outline_dim, [2][2]f32{r.uvs[e[0]], r.uvs[e[1]]})
	// The selected charts' borders, drawn brighter.
	clear(&app.edit.sel_edges)
	if sel != nil {
		for t in 0 ..< nf do if ch := r.face_chart[t]; ch >= 0 && sel[ch] do for k in 0 ..< 3 {
			e := [2]u32{r.uv_index[3 * t + k], r.uv_index[3 * t + (k + 1) % 3]}
			if e[0] > e[1] do e[0], e[1] = e[1], e[0]
			if count[e] == 1 {
				append(&app.edit.sel_edges, e)
				append(&app.sel_outline, [2][2]f32{r.uvs[e[0]], r.uvs[e[1]]})
				a, b := m.positions[m.indices[3 * t + k]], m.positions[m.indices[3 * t + (k + 1) % 3]]
				append(&app.sel_lines, [2][3]f32{display_pos(app, a), display_pos(app, b)})
			}
		}
	}
}

// The wireframe of the file's polygons (no diagonals): in 3D always, in UV
// space when there are UVs. Empty without polygons (the triangles are drawn).
@(private = "file")
build_poly_wire :: proc(app: ^App, r: ^Unwrap_Result, has_uv: bool) {
	m := &app.mesh
	if !app.params.keep_polygons do return
	inner := polygon_inner_edges(m^, context.temp_allocator)
	if inner == nil do return
	seen := make(map[[2]u32]bool, len(m.indices) / 2, context.temp_allocator)
	for c in 0 ..< len(m.indices) do if !inner[c] {
		c2 := c - c % 3 + (c + 1) % 3
		va, vb := m.indices[c], m.indices[c2]
		key := [2]u32{min(va, vb), max(va, vb)}
		if !(key in seen) {
			seen[key] = true
			append(&app.poly_wire3d, [2][3]f32{display_pos(app, m.positions[va]), display_pos(app, m.positions[vb])})
		}
		if has_uv do append(&app.poly_wire_uv, [2][2]f32{r.uvs[r.uv_index[c]], r.uvs[r.uv_index[c2]]})
	}
}

// Corner ci of the model into slot gi of a part's two meshes.
@(private = "file")
build_corner :: proc(app: ^App, r: ^Unwrap_Result, has_uv: bool, g3_, guv_: ^rl.Mesh, ci, gi: int, sel: []bool) {
	m := &app.mesh
	g3, guv := g3_, guv_
	{
		t := ci / 3
		p := display_pos(app, m.positions[m.indices[ci]])
		nrm := display_dir(app, m.normals[ci])
		uv: [2]f32
		if has_uv do uv = r.uvs[r.uv_index[ci]]
		col := [4]u8{255, 255, 255, 255}
		switch app.view {
		case .Checker, .Texture:
		case .Stretch: col = has_uv ? theme_heat_color(r.face_heat[t]) : {128, 128, 128, 255}
		case .Charts: col = has_uv ? theme_chart_color(r.face_chart[t]) : {128, 128, 128, 255}
		case .Hidden:
			g := u8(40 + 215 * clamp(app.vis[m.indices[ci]], 0, 1))
			col = {g, g, g, 255}
		case .Lines:
			// Green: valleys and ridges of the surface; cyan: colour edges of the texture.
			fl, te: f32
			for k in 0 ..< 3 {
				if app.lines != nil do fl = max(fl, app.lines[3 * t + k])
				if app.tex_lines != nil do te = max(te, app.tex_lines[3 * t + k])
			}
			col = {u8(70 + 40 * fl), u8(70 + 160 * fl + 150 * te), u8(70 + 20 * fl + 185 * te), 255}
		case .Field:
			// Brighter where the curvature is clearly directional (the field follows it there).
			a := app.field.aniso != nil ? app.field.aniso[t] : 0
			col = {u8(60 + 60 * a), u8(60 + 120 * a), u8(80 + 150 * a), 255}
		}
		// Kept (painted "no seam") areas are tinted blue.
		if len(app.marks.keep) == triangle_count(m^) && app.marks.keep[t] {
			col = {u8(f32(col.r) * 0.55), u8(f32(col.g) * 0.75), u8(min(f32(col.b) * 0.8 + 70, 255)), 255}
		}
		// The selected chart is tinted warm, except where a texture is shown (the
		// tint would change its colours; the outline marks it there).
		if sel != nil && has_uv && r.face_chart[t] >= 0 && sel[r.face_chart[t]] && app.view != .Checker && app.view != .Texture {
			col = {u8(f32(col.r) * 0.6 + 102), u8(f32(col.g) * 0.6 + 80), u8(f32(col.b) * 0.6 + 20), 255}
		}
		// With a layer shown, the other layers' triangles are dark, in both views.
		if !in_layer(app, r, has_uv, t) do col = {u8(f32(col.r) * 0.2), u8(f32(col.g) * 0.2), u8(f32(col.b) * 0.25), 255}
		for k in 0 ..< 3 {
			g3.vertices[3 * gi + k] = p[k]
			g3.normals[3 * gi + k] = nrm[k]
		}
		guv.vertices[3 * gi], guv.vertices[3 * gi + 1], guv.vertices[3 * gi + 2] = uv.x, uv.y, 0
		guv.normals[3 * gi], guv.normals[3 * gi + 1], guv.normals[3 * gi + 2] = 0, 0, 1
		// Texture rows run top to bottom; v runs bottom to top.
		for g in ([]^rl.Mesh{g3, guv}) {
			g.texcoords[2 * gi], g.texcoords[2 * gi + 1] = uv.x, 1 - uv.y
			for k in 0 ..< 4 do g.colors[4 * gi + k] = col[k]
		}
	}
}

// ---------------------------------------------------------------------------
// Loading, unwrapping, saving

frame_model :: proc(app: ^App) {
	app.yaw, app.pitch, app.dist, app.target = 0.6, 0.35, 2.8, {}
	app.uv_zoom, app.uv_pan = 1, {}
}

is_image_path :: proc(path: string) -> bool {
	ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	return ext == ".png" || ext == ".jpg" || ext == ".jpeg" || ext == ".tga" || ext == ".bmp"
}

load_texture :: proc(app: ^App, path: string) {
	// Our own stb_image (texedges.odin): also progressive JPEGs, always RGBA.
	img := image_from_file(path)
	defer material_image_destroy(&img)
	tex: rl.Texture2D
	if img.w > 0 do tex = rl.LoadTextureFromImage(rl.Image{raw_data(img.rgba), c.int(img.w), c.int(img.h), 1, .UNCOMPRESSED_R8G8B8A8})
	if tex.id == 0 {
		set_status(app, "Could not load texture %s", filepath.base(path))
		return
	}
	rl.GenTextureMipmaps(&tex)
	rl.SetTextureFilter(tex, .TRILINEAR)
	rl.SetTextureWrap(tex, .REPEAT)
	// Charts are selected: the texture goes on those charts only.
	if sel := chart_selection(app); sel != nil && len(app.face_tex) == triangle_count(app.mesh) {
		r, _ := displayed(app)
		append(&app.part_tex, Part_Texture{tex, strings.clone(filepath.base(path))})
		idx := i32(len(app.part_tex) - 1)
		faces := 0
		for ch, f in r.face_chart do if ch >= 0 && sel[ch] { app.face_tex[f] = idx; faces += 1 }
		free_unused_part_textures(app)
		app.view = .Texture
		build_gpu(app)
		charts, _ := selection_size(app)
		set_status(app, "Texture %s (%dx%d) on %d chart%s (%d triangles)  -  Del removes it; drop onto empty space for the whole model; Save bakes it into <name>_uv_texture.png",
			filepath.base(path), tex.width, tex.height, charts, charts == 1 ? "" : "s", faces)
		return
	}
	if app.has_user_tex do rl.UnloadTexture(app.user_tex)
	app.user_tex = tex
	app.has_user_tex = true
	delete(app.user_tex_name)
	app.user_tex_name = strings.clone(filepath.base(path))
	app.view = .Texture
	build_gpu(app)
	set_status(app, "Texture %s (%dx%d) on the model  -  Tiles sets how often it repeats", app.user_tex_name, tex.width, tex.height)
}

// Unloads chart textures no face uses any more, and renumbers the rest.
free_unused_part_textures :: proc(app: ^App) {
	n := len(app.part_tex)
	if n == 0 do return
	used := make([]bool, n, context.temp_allocator)
	for x in app.face_tex do if x >= 0 do used[x] = true
	remap := make([]i32, n, context.temp_allocator)
	kept := 0
	for i in 0 ..< n {
		if used[i] {
			remap[i] = i32(kept)
			app.part_tex[kept] = app.part_tex[i]
			kept += 1
		} else {
			rl.UnloadTexture(app.part_tex[i].tex)
			delete(app.part_tex[i].name)
		}
	}
	resize(&app.part_tex, kept)
	for &x in app.face_tex do if x >= 0 do x = remap[x]
}

// Removes the selected charts' own textures: they show the model's again.
clear_chart_texture :: proc(app: ^App) {
	sel := chart_selection(app)
	if sel == nil || len(app.face_tex) != triangle_count(app.mesh) do return
	r, _ := displayed(app)
	any := false
	for ch, f in r.face_chart do if ch >= 0 && sel[ch] && app.face_tex[f] >= 0 { app.face_tex[f] = -1; any = true }
	if !any do return
	free_unused_part_textures(app)
	build_gpu(app)
	set_status(app, "The selected charts show the model's texture again")
}

// Selects the chart under the mouse in the UV view, or none. add (Ctrl):
// adds it to the selection, or removes it.
pick_chart_uv :: proc(app: ^App, area: rl.Rectangle, mouse: [2]f32, add := false) {
	r, ok := displayed(app)
	face := -1
	if ok {
		p := screen_to_uv(app, area, mouse)
		for t in 0 ..< len(r.face_chart) {
			a, b, c := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
			cross2 :: proc(o, x, y: [2]f32) -> f32 { return (x.x - o.x) * (y.y - o.y) - (x.y - o.y) * (y.x - o.x) }
			d1, d2, d3 := cross2(a, b, p), cross2(b, c, p), cross2(c, a, p)
			if (d1 >= 0 && d2 >= 0 && d3 >= 0) || (d1 <= 0 && d2 <= 0 && d3 <= 0) { face = t; break }
		}
	}
	select_face(app, face, add)
	if app.sel_face >= 0 && !add do frame_chart(app) // the 3D view jumps to it
	after_pick(app)
}

// Turns the 3D view to the selected chart: centred, zoomed to fit, seen from
// the side it faces (a chart wrapped all round, like a tube, keeps the angle).
frame_chart :: proc(app: ^App) {
	sel := selected_chart(app)
	r, ok := displayed(app)
	if sel < 0 || !ok do return
	m := &app.mesh
	lo, hi := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{min(f32), min(f32), min(f32)}
	nrm: [3]f32
	area: f32
	for ch, f in r.face_chart do if ch == sel {
		p0 := display_pos(app, m.positions[m.indices[3 * f]])
		p1 := display_pos(app, m.positions[m.indices[3 * f + 1]])
		p2 := display_pos(app, m.positions[m.indices[3 * f + 2]])
		for p in ([3][3]f32{p0, p1, p2}) { lo = linalg.min(lo, p); hi = linalg.max(hi, p) }
		cr := linalg.cross(p1 - p0, p2 - p0)
		nrm += cr // area-weighted
		area += linalg.length(cr)
	}
	if area <= 0 do return
	app.target = (lo + hi) / 2
	radius := max(linalg.length(hi - lo) / 2, 0.01)
	app.dist = clamp(radius / math.tan(math.to_radians(f32(20))) * 1.3, 0.05, 50)
	// Facing direction only if the chart mostly faces one way.
	if linalg.length(nrm) > 0.3 * area {
		n := linalg.normalize(nrm)
		app.yaw = math.atan2(n.x, n.z)
		app.pitch = clamp(math.asin(clamp(n.y, -1, 1)), -1.5, 1.5)
	}
}
// Selects the chart of the face under the mouse in the 3D view, or none.
pick_chart_3d :: proc(app: ^App, area: rl.Rectangle, mouse: [2]f32, add := false) {
	face := -1
	if _, ok := displayed(app); ok && app.has_mesh {
		brush_prepare(&app.brush, app.mesh)
		origin, dir := view_ray(app, {area.x, area.y, area.width, area.height}, mouse)
		if f, _, _, hit := brush_pick(&app.brush, app.mesh, origin, dir); hit do face = f
	}
	select_face(app, face, add)
	after_pick(app)
}

@(private = "file")
after_pick :: proc(app: ^App) {
	build_gpu(app)
	sel := selected_chart(app)
	if sel < 0 { set_status(app, "No chart selected  -  a dropped texture goes on the whole model"); return }
	charts, faces := selection_size(app)
	if charts > 1 {
		set_status(app, "%d charts selected (%d triangles)  -  Ctrl+click adds or removes one; a dropped texture and Del apply to all; G R T Q edit them in the UV view", charts, faces)
		return
	}
	r, _ := displayed(app)
	own := ""
	for ch, f in r.face_chart do if ch == sel {
		if x := app.face_tex[f]; x >= 0 do own = app.part_tex[x].name
	}
	if own != "" do set_status(app, "Chart %d selected (%d triangles, texture %s)  -  drop a texture to replace it, Del removes it", sel, faces, own)
	else do set_status(app, "Chart %d selected (%d triangles)  -  drop a texture to put it on this chart only; Ctrl+click selects more", sel, faces)
}

load_mesh :: proc(app: ^App, path: string) {
	m, ok := mesh_load(path)
	if !ok {
		set_status(app, "Could not load %s (%s)", filepath.base(path), mesh_load_error)
		return
	}
	if app.has_mesh do mesh_destroy(&app.mesh)
	atlas_cache_destroy(&app.cache) // its charts belong to the old mesh
	delete(app.vis)
	app.vis = nil
	delete(app.lines); delete(app.tex_lines)
	cross_field_destroy(&app.field)
	app.lines, app.tex_lines, app.have_lines = nil, nil, false
	// Painted marks belong to the mesh.
	brush_destroy(&app.brush)
	seam_marks_destroy(&app.marks)
	app.marks = {cut = make([]bool, len(m.indices)), keep = make([]bool, triangle_count(m))}
	app.last_marks = 0
	clear(&app.mark_lines)
	// Chart textures and the selection belong to the mesh too.
	for &x in app.face_tex do x = -1
	free_unused_part_textures(app)
	delete(app.face_tex)
	app.face_tex = nil
	app.sel_face = -1
	chart_edit_destroy(&app.edit) // selection, UV edits and pins (chartedit.odin)
	if app.has_result do unwrap_result_destroy(&app.result)
	if app.has_original do unwrap_result_destroy(&app.original)
	target_memory_clear(app) // the targets' results were of the old model
	app.has_result = false
	app.mesh = m
	app.has_mesh = true
	delete(app.mesh_path)
	app.mesh_path = strings.clone(path)
	lo, hi := mesh_bounds(m)
	app.center = (lo + hi) / 2
	app.radius = max(linalg.length(hi - lo) / 2, 1e-6)
	app.original, app.has_original = result_from_mesh_uvs(m)
	frame_model(app)
	if app.view == .Texture && !app.has_user_tex do app.view = .Checker
	// Seams painted in an earlier session (<file>.ozoneuv, seammarks.odin).
	painted := ""
	if saved, found, total, has := seam_marks_load(seam_marks_path(path), m); has {
		seam_marks_destroy(&app.marks)
		app.marks = saved
		rebuild_mark_lines(app)
		painted = total == 0 ? "" : found == total ? fmt.tprintf(", %d painted marks loaded", found) : fmt.tprintf(", %d of %d painted marks loaded (the mesh changed)", found, total)
	}
	painted = fmt.tprintf("%s%s", painted, pins_load(app, path)) // pinned charts, same file
	build_gpu(app)
	own := app.has_original ? fmt.tprintf(tr("its own UVs: %s"), describe_uvs(app.original)) : tr("no UVs yet")
	set_status(app, "%s  %d vertices, %d triangles, %s%s  -  press Unwrap (or Space)",
		filepath.base(path), len(m.positions), triangle_count(m), own, painted)
}

describe_uvs :: proc(r: Unwrap_Result) -> string {
	return fmt.tprintf("%d charts, stretch %.3f, %.0f%% over 10%%", r.chart_count, r.stretch_l2, r.distorted * 100)
}

load_paths :: proc(app: ^App, paths: []string) {
	for p in paths {
		if is_image_path(p) do load_texture(app, p)
		else do load_mesh(app, p)
	}
}

job_run :: proc(job: ^Job) {
	t0 := time.tick_now()
	job.result, job.err = unwrap_cached(job.cache, job.mesh^, job.params, &job.marks)
	job.err = strings.clone(job.err) // was temp-allocated on this thread
	job.result.ms = time.duration_milliseconds(time.tick_since(t0))
	sync.atomic_store(&job.done, true)
}

start_job :: proc(app: ^App) {
	if app.job != nil { app.rerun = true; return }
	if !app.has_mesh do return
	job := new(Job)
	job.mesh = &app.mesh
	job.cache = &app.cache
	job.marks = seam_marks_clone(app.marks)
	// Painted marks are kept with the model (seammarks.odin); only when they
	// changed, so a model nobody painted gets no extra file.
	if app.marks.version != app.last_marks do _ = save_marks_and_pins(app, app.mesh_path) // with the pins (chartedit.odin)
	app.last_marks = app.marks.version
	job.params = app.params
	app.last_params = app.params
	job.thread = thread.create_and_start_with_poly_data(job, job_run)
	app.job = job
	app.rerun = false
}

poll_job :: proc(app: ^App) {
	job := app.job
	if job == nil || !sync.atomic_load(&job.done) do return
	thread.join(job.thread)
	thread.destroy(job.thread)
	app.job = nil
	defer { delete(job.err); seam_marks_destroy(&job.marks); free(job) }

	if app.pending_drop != nil {
		unwrap_result_destroy(&job.result) // the mesh is being replaced
		load_paths(app, app.pending_drop)
		for p in app.pending_drop do delete(p)
		delete(app.pending_drop)
		app.pending_drop = nil
		return
	}
	if job.err != "" {
		set_status(app, "Unwrap failed: %s", job.err)
		return
	}
	if app.has_result do unwrap_result_destroy(&app.result)
	app.result = job.result
	app.has_result = true
	pinned := chart_edit_new_result(app) // pinned charts back in place (chartedit.odin)
	build_gpu(app)
	udim_frame_new_result(app) // more UDIM tiles than before: the UV view frames them
	// The numbers stay in the result line (resultbar.odin); the status line says it's done.
	set_status(app, "Unwrapped in %.2fs%s  -  the line above has the numbers (hover one for what it means)  -  Ctrl+S: save", app.result.ms / 1000, pinned)
	// Settings changed meanwhile: run again. Brush strokes wait for Unwrap (the artist paints several first).
	if app.rerun || (app.auto_unwrap && app.params != app.last_params) do start_job(app)
}

// <name>_uv in the format that was loaded when OzoneUV can write it, else GLB.
default_out_path :: proc(mesh_path: string) -> string {
	dir, stem := filepath.dir(mesh_path), filepath.stem(mesh_path)
	ext := strings.to_lower(filepath.ext(mesh_path), context.temp_allocator)
	if ext != ".obj" && ext != ".gltf" && ext != ".glb" && ext != ".fbx" && ext != ".abc" do ext = ".glb"
	p, _ := filepath.join({dir, strings.concatenate({stem, "_uv", ext}, context.temp_allocator)}, context.temp_allocator)
	return p
}

// Writes the mesh with its new UVs, and (if wanted) the layout PNG next to it.
save_output :: proc(app: ^App, path: string) {
	if !app.has_result do return
	layout := strings.concatenate({strings.trim_suffix(path, filepath.ext(path)), "_layout", IMAGE_FORMAT_EXTS[image_format]}, context.temp_allocator) // FILE: Images (imagefile.odin)
	// Textures dropped on charts: baked into <name>_uv_texture.png, which the model's material uses (texbake.odin).
	tex_path, baked, ok_tex := save_chart_texture(app, path)
	opt: Export_Options
	if baked && ok_tex do opt.texture = tex_path
	if app.drop_copies do opt.drop_faces = app.result.face_stacked
	lm: Unwrap_Result
	defer unwrap_result_destroy(&lm)
	if app.save_lightmap {
		// A second unwrap for the lightmap set (runs here, while saving).
		err: string
		lm, err = unwrap(app.mesh, lightmap_params(app.last_params), &app.marks)
		if err != "" { set_status(app, "FAILED: lightmap UVs: %s", err); return }
		opt.lightmap_uvs, opt.lightmap_index = lm.uvs, lm.uv_index
	}
	ok := save_mesh(path, app.mesh, app.result.uvs, app.result.uv_index, opt)
	// The painted marks go with the saved model too (opening it later brings them back).
	if ok && (app.marks.version > 0 || len(app.edit.pins) > 0) do _ = save_marks_and_pins(app, path)
	tex_note := baked ? (ok_tex ? fmt.tprintf(", %s", filepath.base(tex_path)) : fmt.tprintf("  (FAILED to write %s)", filepath.base(tex_path))) : ""
	// UDIM tiles or a fixed density: a report for pipelines (<model>.udim.json, udimreport.odin).
	if ok && udim_report_wanted(app.result, app.last_params) {
		rep := write_udim_report(&app.result, app.last_params, app.mesh_path, path, app.save_png ? layout : "")
		tex_note = rep != "" ? fmt.tprintf("%s, %s", tex_note, filepath.base(rep)) : fmt.tprintf("%s  (FAILED to write the UDIM report)", tex_note)
	}
	if !app.save_png {
		if ok do set_status(app, "Saved %s%s", filepath.base(path), tex_note)
		else do set_status(app, "FAILED to save %s", path)
		return
	}
	// One layout per UDIM tile in use: <name>_uv_layout.1001.png, .1002... (pack.odin).
	ok_png, n_png := false, 0
	if ok do ok_png, n_png = save_tile_layouts(app.mesh, app.result, min(app.params.resolution, 4096), layout)
	if ok && ok_png && n_png > 1 do set_status(app, "Saved %s and %d UDIM tile layouts (%s ...)%s", filepath.base(path), n_png, filepath.base(udim_path(layout, 1001)), tex_note)
	else if ok && ok_png do set_status(app, "Saved %s and %s%s", filepath.base(path), filepath.base(layout), tex_note)
	else do set_status(app, "FAILED to save %s", ok ? layout : path)
}

// ---------------------------------------------------------------------------
// Views

// Like BeginMode3D, but inside `area` of the window.
@(private = "file")
begin_view :: proc(area: rl.Rectangle) {
	rlgl.DrawRenderBatchActive()
	rlgl.Viewport(c.int(area.x), rl.GetRenderHeight() - c.int(area.y + area.height), c.int(area.width), c.int(area.height))
	rlgl.MatrixMode(rlgl.PROJECTION)
	rlgl.PushMatrix()
	rlgl.LoadIdentity()
}

@(private = "file")
end_view :: proc() {
	rlgl.DrawRenderBatchActive()
	rlgl.MatrixMode(rlgl.PROJECTION)
	rlgl.PopMatrix()
	rlgl.MatrixMode(rlgl.MODELVIEW)
	rlgl.LoadIdentity()
	rlgl.DisableDepthTest()
	rlgl.EnableBackfaceCulling()
	rlgl.Viewport(0, 0, rl.GetRenderWidth(), rl.GetRenderHeight())
}

@(private = "file")
current_texture :: proc(app: ^App, part: i32) -> rl.Texture2D {
	switch app.view {
	case .Checker: return app.checker
	case .Texture:
		if part >= 0 && int(part) < len(app.part_tex) do return app.part_tex[part].tex
		return app.has_user_tex ? app.user_tex : app.checker
	case .Stretch, .Charts, .Hidden, .Lines, .Field: return white_texture()
	}
	return app.checker
}

@(private = "file")
draw_mesh_with :: proc(app: ^App, mesh: rl.Mesh, part: i32, light: [3]f32, flat: f32, wire: bool) {
	l := light
	tiles := app.view == .Texture || app.view == .Checker ? app.tiles : 1
	fl := flat
	rl.SetShaderValue(app.shader, app.loc_light, &l, .VEC3)
	rl.SetShaderValue(app.shader, app.loc_tiles, &tiles, .FLOAT)
	rl.SetShaderValue(app.shader, app.loc_flat, &fl, .FLOAT)
	app.material.maps[0].texture = current_texture(app, part)
	app.material.maps[0].color = rl.WHITE
	rl.DrawMesh(mesh, app.material, rl.Matrix(1))
	if wire {
		rlgl.DrawRenderBatchActive()
		rlgl.EnableWireMode()
		app.material.maps[0].texture = white_texture()
		app.material.maps[0].color = theme.wire
		one: f32 = 1
		rl.SetShaderValue(app.shader, app.loc_flat, &one, .FLOAT)
		rl.DrawMesh(mesh, app.material, rl.Matrix(1))
		rlgl.DrawRenderBatchActive()
		rlgl.DisableWireMode()
		app.material.maps[0].color = rl.WHITE
	}
}

eye_position :: proc(app: ^App) -> [3]f32 {
	cp := math.cos(app.pitch)
	return app.target + app.dist * [3]f32{cp * math.sin(app.yaw), math.sin(app.pitch), cp * math.cos(app.yaw)}
}

draw_view_3d :: proc(app: ^App, area: rl.Rectangle) {
	rl.DrawRectangleRec(area, PANEL)
	if !app.gpu_ready do return
	begin_view(area)
	near, far: f64 = 0.01, 100
	top := near * math.tan(f64(math.to_radians(f32(40))) / 2)
	right := top * f64(area.width / area.height)
	rlgl.Frustum(-right, right, -top, top, near, far)
	eye := eye_position(app)
	rlgl.MatrixMode(rlgl.MODELVIEW)
	rlgl.LoadIdentity()
	view := rl.MatrixToFloatV(rl.MatrixLookAt(eye, app.target, {0, 1, 0}))
	rlgl.MultMatrixf(raw_data(view[:]))
	rlgl.EnableDepthTest()
	rlgl.DisableBackfaceCulling() // open meshes are seen from both sides

	// With the file's polygons, the wireframe is their edges (no diagonals).
	poly_wire := len(app.poly_wire3d) > 0
	for g in app.gpu do draw_mesh_with(app, g.g3, g.tex, linalg.normalize(eye - app.target), 0, app.wire && !poly_wire)
	if app.wire && poly_wire do for s in app.poly_wire3d {
		a := s[0] + (eye - s[0]) * 0.002
		b := s[1] + (eye - s[1]) * 0.002
		rl.DrawLine3D(a, b, theme.wire)
	}
	if app.show_seams {
		// Pulled slightly towards the eye so they win against the surface.
		for s in app.seam_lines {
			a := s[0] + (eye - s[0]) * 0.004
			b := s[1] + (eye - s[1]) * 0.004
			rl.DrawLine3D(a, b, SEAM)
		}
	}
	// The cross field (Field view).
	for s in app.field_lines {
		a := s[0] + (eye - s[0]) * 0.003
		b := s[1] + (eye - s[1]) * 0.003
		rl.DrawLine3D(a, b, theme.field_lines)
	}
	// The selected chart's border (yellow).
	for s in app.sel_lines {
		a := s[0] + (eye - s[0]) * 0.005
		b := s[1] + (eye - s[1]) * 0.005
		rl.DrawLine3D(a, b, theme.selection)
	}
	// Painted seams (magenta) and the brush cursor.
	PAINTED := theme.painted
	for s in app.mark_lines {
		a := s[0] + (eye - s[0]) * 0.006
		b := s[1] + (eye - s[1]) * 0.006
		rl.DrawLine3D(a, b, PAINTED)
	}
	if app.hover_ok {
		p := display_pos(app, app.hover_point)
		n := display_dir(app, app.hover_normal)
		p += (eye - p) * 0.004
		lo, hi := mesh_bounds(app.mesh)
		radius := app.brush.mode == .Cut ? 0.008 : app.brush.radius * linalg.length(hi - lo) / app.radius
		// DrawCircle3D draws in the XY plane: turn z onto the normal.
		axis := linalg.cross([3]f32{0, 0, 1}, n)
		angle := math.to_degrees(math.acos(clamp(n.z, -1, 1)))
		if linalg.length(axis) < 1e-6 do axis = {1, 0, 0}
		colour := app.brush.mode == .Cut ? PAINTED : app.brush.mode == .Keep ? theme.keep_brush : theme.text_bright
		rl.DrawCircle3D(p, radius, linalg.normalize(axis), angle, colour)
	}
	end_view()
}

// UV space shown in the UV view: centre and half-size.
uv_window :: proc(app: ^App, area: rl.Rectangle) -> (centre, half: [2]f32) {
	s := 0.56 / app.uv_zoom
	aspect := area.width / area.height
	half = aspect >= 1 ? {s * aspect, s} : {s, s / aspect}
	return [2]f32{0.5, 0.5} + app.uv_pan, half
}

screen_to_uv :: proc(app: ^App, area: rl.Rectangle, p: [2]f32) -> [2]f32 {
	centre, half := uv_window(app, area)
	return {
		centre.x - half.x + (p.x - area.x) / area.width * 2 * half.x,
		centre.y + half.y - (p.y - area.y) / area.height * 2 * half.y,
	}
}

draw_view_uv :: proc(app: ^App, area: rl.Rectangle) {
	rl.DrawRectangleRec(area, PANEL)
	if !app.gpu_ready do return
	centre, half := uv_window(app, area)
	begin_view(area)
	rlgl.Ortho(f64(centre.x - half.x), f64(centre.x + half.x), f64(centre.y - half.y), f64(centre.y + half.y), -10, 10)
	rlgl.MatrixMode(rlgl.MODELVIEW)
	rlgl.LoadIdentity()
	rlgl.DisableBackfaceCulling() // mirrored charts face the other way

	// The UDIM tiles in use (1001 = the 0..1 square): black, with a faint grid (udim.odin).
	udim_draw_tiles(app)
	rlgl.DrawRenderBatchActive() // the square is batched; DrawMesh is not, so flush first
	_, has_uv := displayed(app)
	if has_uv {
		poly_wire := len(app.poly_wire_uv) > 0
		for g in app.gpu do draw_mesh_with(app, g.guv, g.tex, {0, 0, 1}, 1, app.wire && !poly_wire)
		if app.wire && poly_wire do for e in app.poly_wire_uv do rl.DrawLine3D({e[0].x, e[0].y, 0.3}, {e[1].x, e[1].y, 0.3}, theme.wire)
		for e in app.outline_dim do rl.DrawLine3D({e[0].x, e[0].y, 0.5}, {e[1].x, e[1].y, 0.5}, ACCENT_DARK)
		for e in app.outline do rl.DrawLine3D({e[0].x, e[0].y, 0.5}, {e[1].x, e[1].y, 0.5}, SEAM)
		for e in app.sel_outline do rl.DrawLine3D({e[0].x, e[0].y, 0.6}, {e[1].x, e[1].y, 0.6}, theme.selection)
		chart_edit_draw_uv(app, 2 * half.x / area.width) // pinned charts (chartedit.odin)
	}
	udim_draw_borders(app)
	end_view()
}

// ---------------------------------------------------------------------------
// Main loop

gui :: proc(initial_file := "", autotest_out := "", autotest_texture := "") {
	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT, .MSAA_4X_HINT})
	rl.InitWindow(1440, 900, "OzoneUV - UV unwrapper")
	defer rl.CloseWindow()
	rl.SetTargetFPS(60)
	rl.SetWindowMinSize(1100, 640)
	rl.SetExitKey(.KEY_NULL)
	theme_problems := strings.clone(gui_theme_start(autotest_out != "")) // themefile.odin
	defer delete(theme_problems)
	defer theme_unload()

	app := App{params = DEFAULT_UNWRAP, layer = -1, tiles = 1, show_seams = true, brush = {radius = 0.03}, sel_face = -1, save_png = true, straighten_limit = STRAIGHTEN_LIMIT, auto_unwrap = true}
	frame_model(&app)
	app.checker = make_checker()
	// The logo: window icon, and drawn in the empty model view and the status bar.
	{
		img := rl.LoadImageFromMemory(".png", raw_data(LOGO_PNG), c.int(len(LOGO_PNG)))
		rl.SetWindowIcon(img)
		app.logo = rl.LoadTextureFromImage(img)
		rl.GenTextureMipmaps(&app.logo)
		rl.SetTextureFilter(app.logo, .TRILINEAR)
		rl.UnloadImage(img)
	}
	app.shader = rl.LoadShaderFromMemory(VS, FS)
	app.loc_light = rl.GetShaderLocation(app.shader, "lightDir")
	app.loc_tiles = rl.GetShaderLocation(app.shader, "tiles")
	app.loc_flat = rl.GetShaderLocation(app.shader, "flatShade")
	app.material = rl.LoadMaterialDefault()
	app.material.shader = app.shader
	set_status(&app, "Drop a mesh (.obj, .gltf, .glb) into the window - or a texture to preview on it")
	if theme_problems != "" do set_status(&app, "Theme: %s", theme_problems)
	defer atlas_cache_destroy(&app.cache)
	defer if app.job != nil do thread.join(app.job.thread) // runs first: the job may still be using the cache
	if initial_file != "" do load_paths(&app, {initial_file})
	if autotest_texture != "" do load_paths(&app, {autotest_texture}) // autotest: preview this texture

	autotest := autotest_out != ""
	spinner_test := autotest && os.get_env("OZONE_SPINNER", context.temp_allocator) != ""
	autotest_stem := strings.trim_suffix(autotest_out, ".png")
	// The layout of the last session (not in autotests: their pictures stay the same).
	if !autotest {
		if prefs, ok := gui_prefs_load(); ok {
			if prefs.window.x >= 1100 && prefs.window.y >= 640 {
				mon := rl.GetCurrentMonitor()
				w := min(prefs.window.x, f32(rl.GetMonitorWidth(mon)))
				h := min(prefs.window.y, f32(rl.GetMonitorHeight(mon)))
				rl.SetWindowSize(i32(w), i32(h))
			}
			if prefs.panel_w >= 330 do pane_panel_w = prefs.panel_w
			if prefs.split > 0 && prefs.split < 1 do pane_split = prefs.split
			if prefs.mirror >= 1 && prefs.mirror <= 3 do mirror_mode = Mirror_Mode(int(prefs.mirror) - 1)
			if prefs.arrows >= 1 do pane_arrows_hidden = prefs.arrows >= 2
			if prefs.auto_unwrap >= 1 do app.auto_unwrap = prefs.auto_unwrap < 2
			if prefs.images >= 1 && prefs.images <= 3 do image_format = Image_Format(int(prefs.images) - 1)
			// The panes' order: each pane once.
			if prefs.panes[0] >= 1 {
				o: [3]Pane
				seen: [Pane]bool
				valid := true
				for v, i in prefs.panes {
					k := int(v) - 1
					if k < 0 || k > 2 || seen[Pane(k)] { valid = false; break }
					o[i] = Pane(k)
					seen[Pane(k)] = true
				}
				if valid do pane_order = o
			}
		}
	}
	defer if !autotest do gui_prefs_save({window = {f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())}, panel_w = pane_panel_w, split = pane_split, theme = f32(theme_choice) + 1, language = lang_code, mirror = f32(mirror_mode) + 1, panes = {f32(pane_order[0]) + 1, f32(pane_order[1]) + 1, f32(pane_order[2]) + 1}, arrows = pane_arrows_hidden ? 2 : 1, auto_unwrap = app.auto_unwrap ? 1 : 2, images = f32(image_format) + 1, theme_file = theme_path, background = panel_bg_user})
	frame, phase := 0, 0

	for !rl.WindowShouldClose() {
		free_all(context.temp_allocator)
		ui_mirror_update() // the layout mirrored or not (panes.odin)
		poll_job(&app)

		shot: cstring
		quit := false
		if autotest {
			frame += 1
			switch {
			case phase == 0 && frame == 3:
				if os.get_env("OZONE_UP", context.temp_allocator) == "z" { app.params.up = .Z; build_gpu(&app) }
				// OZONE_WINDOW="w h": the window's size.
				if ws := os.get_env("OZONE_WINDOW", context.temp_allocator); ws != "" {
					v: [2]f32
					for s, i in strings.fields(ws, context.temp_allocator) do if i < 2 { x, _ := strconv.parse_f32(s); v[i] = x }
					rl.SetWindowSize(i32(v[0]), i32(v[1]))
				}
				if os.get_env("OZONE_WIRE", context.temp_allocator) != "" do app.wire = true
				if fs := os.get_env("OZONE_FIELD", context.temp_allocator); fs != "" { v, _ := strconv.parse_f32(fs); app.params.follow_field = v }
				// OZONE_PANES="panel_width split": the panes' sizes.
				if ps := os.get_env("OZONE_PANES", context.temp_allocator); ps != "" {
					v: [2]f32
					for s, i in strings.fields(ps, context.temp_allocator) do if i < 2 { x, _ := strconv.parse_f32(s); v[i] = x }
					pane_panel_w, pane_split = v[0], v[1]
				}
				// OZONE_MENU=i: menu i of the menu bar open (0 File, 1 Theme, 2 Language).
				if mo := os.get_env("OZONE_MENU", context.temp_allocator); mo != "" { v, _ := strconv.parse_int(mo); menu_show(v) }
				// OZONE_DENSITY=px: a fixed texel density (UDIM tiles when the charts need more than one).
				if ds := os.get_env("OZONE_DENSITY", context.temp_allocator); ds != "" { v, _ := strconv.parse_f32(ds); app.params.density = v }
				// OZONE_LAYER=n: layer n of the UV layout shown in front (layers.odin).
				if ly := os.get_env("OZONE_LAYER", context.temp_allocator); ly != "" { v, _ := strconv.parse_int(ly); app.layer = i32(v) }
				// OZONE_PANEORDER="uv panel model": the panes' order; OZONE_MIRROR=on|off: Layout > Mirror layout.
				if po := os.get_env("OZONE_PANEORDER", context.temp_allocator); po != "" {
					for name, i in strings.fields(po, context.temp_allocator) do if i < 3 {
						switch name { case "panel": pane_order[i] = .Panel; case "model": pane_order[i] = .Model; case "uv": pane_order[i] = .UV }
					}
				}
				switch os.get_env("OZONE_MIRROR", context.temp_allocator) { case "on": mirror_mode = .On; case "off": mirror_mode = .Off }
				// OZONE_SCROLL=px: the settings panel scrolled down this far.
				if sc := os.get_env("OZONE_SCROLL", context.temp_allocator); sc != "" { v, _ := strconv.parse_f32(sc); app.panel_scroll = v }
				// OZONE_TIPAT="x y": tooltips as if the mouse rested there.
				if at := os.get_env("OZONE_TIPAT", context.temp_allocator); at != "" {
					v: [2]f32
					for s, i in strings.fields(at, context.temp_allocator) do if i < 2 { x, _ := strconv.parse_f32(s); v[i] = x }
					tip_mouse_at = v
				}
				// OZONE_CAM="yaw pitch dist x y z": a close look (display space: unit size, y up).
				if cam := os.get_env("OZONE_CAM", context.temp_allocator); cam != "" {
					v: [6]f32
					for s, i in strings.fields(cam, context.temp_allocator) do if i < 6 { x, _ := strconv.parse_f32(s); v[i] = x }
					app.yaw, app.pitch, app.dist, app.target = v[0], v[1], v[2], {v[3], v[4], v[5]}
				}
				// OZONE_FIELDONLY=1: only the cross field on the model (no unwrap).
				if os.get_env("OZONE_FIELDONLY", context.temp_allocator) != "" && app.has_mesh {
					app.view = .Field; app.show_seams = false; build_gpu(&app)
					shot = strings.clone_to_cstring(autotest_out, context.temp_allocator); quit = true
				}
				// OZONE_PARTSVIEW=main|all: only the parts, coloured on the model (no unwrap).
				if pv := os.get_env("OZONE_PARTSVIEW", context.temp_allocator); pv != "" && app.has_original {
					lines := feature_line_strength(app.mesh)
					tex := texture_edge_strength(app.mesh)
					part, _ := find_parts(app.mesh, pv == "all" ? .All : .Main, lines, tex)
					delete(lines); delete(tex)
					if part != nil { copy(app.original.face_chart, part); delete(part) }
					delete(app.original.seams); app.original.seams = nil
					app.view = .Charts; app.wire = os.get_env("OZONE_WIRE", context.temp_allocator) != ""; build_gpu(&app)
					shot = strings.clone_to_cstring(autotest_out, context.temp_allocator); quit = true
				}
				// OZONE_NOUNWRAP=1: the model as loaded (no unwrap).
				if os.get_env("OZONE_NOUNWRAP", context.temp_allocator) != "" { shot = strings.clone_to_cstring(autotest_out, context.temp_allocator); quit = true }
				if os.get_env("OZONE_VIEW", context.temp_allocator) == "lines" { app.view = .Lines; app.show_seams = false; build_gpu(&app) }
				if os.get_env("OZONE_VIEW", context.temp_allocator) == "charts" { app.view = .Charts; build_gpu(&app) }
				if os.get_env("OZONE_VIEW", context.temp_allocator) == "field" { app.view = .Field; app.show_seams = false; build_gpu(&app) }
				switch os.get_env("OZONE_PARTS", context.temp_allocator) { case "main": app.params.parts = .Main; case "all": app.params.parts = .All }
				if os.get_env("OZONE_ONLYMINE", context.temp_allocator) != "" do app.params.only_my_seams = true
				if os.get_env("OZONE_STACK", context.temp_allocator) != "" do app.params.stack = true
				if os.get_env("OZONE_STACK", context.temp_allocator) == "mirror" do app.params.mirror = true
				if os.get_env("OZONE_STACK", context.temp_allocator) == "overlap" do app.params.stack_offset = false
				if os.get_env("OZONE_STACK", context.temp_allocator) == "offset" do app.params.stack_offset = true
				switch os.get_env("OZONE_HIDDEN", context.temp_allocator) { case "shrink": app.params.hidden = .Shrink; case "stack": app.params.hidden = .Stack }
				if paint := os.get_env("OZONE_PAINT", context.temp_allocator); paint != "" && paint != "wait" && app.has_mesh {
					// Paint a seam from the highest to the lowest vertex, as a stroke would.
					top, bottom: i32
					for p, i in app.mesh.positions {
						if p.y > app.mesh.positions[top].y do top = i32(i)
						if p.y < app.mesh.positions[bottom].y do bottom = i32(i)
					}
					app.brush.mode = .Cut
					brush_prepare(&app.brush, app.mesh)
					brush_push_undo(&app.brush, app.marks)
					app.brush.last_vertex = top
					paint_at(&app, 0, app.mesh.positions[bottom], bottom)
					app.params.quality = 0
				}
				if quit {} else if app.has_mesh { start_job(&app); phase = 1 } else { shot = strings.clone_to_cstring(autotest_out, context.temp_allocator); quit = true } // no mesh: the empty window
			case phase == 1 && app.job == nil && app.has_result:
				// OZONE_SELECT=<image>: drop that texture onto the first face's chart in the UV view.
				if sel_tex := os.get_env("OZONE_SELECT", context.temp_allocator); sel_tex != "" {
					r := &app.result
					uv := (r.uvs[r.uv_index[0]] + r.uvs[r.uv_index[1]] + r.uvs[r.uv_index[2]]) / 3
					_, auv := view_areas()
					centre, half := uv_window(&app, auv)
					pos := [2]f32{
						auv.x + (uv.x - centre.x + half.x) / (2 * half.x) * auv.width,
						auv.y + (centre.y + half.y - uv.y) / (2 * half.y) * auv.height,
					}
					pick_drop_target(&app, pos)
					load_texture(&app, sel_tex)
				}
				// OZONE_SAVE=<model path>: Save there (with any chart textures baked).
				if sp := os.get_env("OZONE_SAVE", context.temp_allocator); sp != "" { save_output(&app, sp); fmt.printfln("autotest: %s", app.status) }
				if os.get_env("OZONE_GTIMING", context.temp_allocator) != "" do edit_timing_test(&app, 20) // G on the largest chart, timed (chartedit.odin)
				if gs := os.get_env("OZONE_GSTRESS", context.temp_allocator); gs != "" { n, _ := strconv.parse_int(gs); edit_stress_test(&app, n) }
				// OZONE_EDITTEST=1: two charts selected (Ctrl+click), turned, re-packed, pinned (chartedit.odin).
				if os.get_env("OZONE_EDITTEST", context.temp_allocator) != "" {
					r := &app.result
					// The two charts with the fewest triangles.
					count := make([]int, r.chart_count + 1, context.temp_allocator)
					for ch in r.face_chart do if ch >= 0 do count[ch] += 1
					a, b := -1, -1
					for ch in 0 ..< len(count) do if count[ch] > 0 {
						if a < 0 || count[ch] < count[a] { b = a; a = ch } else if b < 0 || count[ch] < count[b] do b = ch
					}
					fa, fb := -1, -1
					for ch, f in r.face_chart { if int(ch) == a && fa < 0 do fa = f; if int(ch) == b && fb < 0 do fb = f }
					select_face(&app, fa, false)
					select_face(&app, fb, true)
					edit_rotate90(&app, 1)
					repack_selection(&app)
					fmt.printfln("autotest: %s", app.status)
					pin_toggle(&app)
					fmt.printfln("autotest: %s", app.status)
					app.view = .Charts
					build_gpu(&app)
				}
				shot = strings.clone_to_cstring(autotest_out, context.temp_allocator); phase = 2
			case phase == 2 && os.get_env("OZONE_PAINT", context.temp_allocator) == "wait":
				// A stroke after the result: it must wait for Unwrap, not start a job.
				top, bottom: i32
				for p, i in app.mesh.positions {
					if p.y > app.mesh.positions[top].y do top = i32(i)
					if p.y < app.mesh.positions[bottom].y do bottom = i32(i)
				}
				app.brush.mode = .Cut
				brush_prepare(&app.brush, app.mesh)
				brush_push_undo(&app.brush, app.marks)
				app.brush.last_vertex = top
				paint_at(&app, 0, app.mesh.positions[bottom], bottom)
				build_gpu(&app)
				phase = 20; frame = 0
			case phase == 20 && frame == 30:
				fmt.printfln("autotest: after a stroke, a job started: %v (false)", app.job != nil)
				shot = fmt.ctprintf("%s_wait.png", autotest_stem); quit = true
			case phase == 2:
				// A packing-only change: keeps the seams.
				app.params.padding = 12; phase = 3
			case phase == 3 && app.job == nil && app.has_result && app.result.repacked:
				if autotest_texture == "" { app.view = .Stretch; app.wire = true }
				build_gpu(&app); phase = 4
			case phase == 4:
				shot = fmt.ctprintf("%s_repacked.png", autotest_stem); phase = 5
			case phase == 5:
				app.view = .Hidden; app.wire = false; build_gpu(&app); phase = 6
			case phase == 6:
				shot = fmt.ctprintf("%s_hidden.png", autotest_stem); quit = true
			}
		}

		if rl.IsFileDropped() {
			files := rl.LoadDroppedFiles()
			paths := make([]string, files.count)
			for i in 0 ..< int(files.count) do paths[i] = strings.clone(string(files.paths[i]))
			rl.UnloadDroppedFiles(files)
			meshes_while_busy := false
			if app.job != nil do for p in paths do if !is_image_path(p) do meshes_while_busy = true
			// A texture dropped over a view goes on the chart under the mouse (or,
			// over empty space, on the whole model). GLFW moves the cursor to the
			// drop point. Dropped elsewhere, it goes on the selected chart.
			all_images := true
			for p in paths do if !is_image_path(p) do all_images = false
			if all_images do pick_drop_target(&app, rl.GetMousePosition())
			if meshes_while_busy {
				for p in app.pending_drop do delete(p)
				delete(app.pending_drop)
				app.pending_drop = paths
				set_status(&app, "Will load %s when the current unwrap finishes", filepath.base(paths[0]))
			} else {
				load_paths(&app, paths)
				for p in paths do delete(p)
				delete(paths)
			}
		}

		// The menu bar first: a click on it, or on an open menu, is not for the panel or the views.
		menu_busy := menu_frame(&app) // menubar.odin
		if menu_quit do quit = true
		ctrl := rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL)
		// Chart editing in the UV view (chartedit.odin): G R T Q L; while a G / R / T
		// edit follows the mouse, the mouse, Space, Enter and Esc belong to it.
		editing := false
		// While a number is typed into a slider's box, the keys belong to it.
		if !ui_typing() && !menu_busy {
			{
				_, auv := view_areas()
				m := rl.GetMousePosition()
				if ui_mouse_blocked do m = {-1e6, -1e6}
				editing = chart_edit_frame(&app, auv, m, rl.CheckCollisionPointRec(m, auv), ctrl, false)
			}
			if !editing && (rl.IsKeyPressed(.SPACE) || rl.IsKeyPressed(.ENTER)) do start_job(&app)
			if ctrl && rl.IsKeyPressed(.O) do gui_open(&app)
			if ctrl && rl.IsKeyPressed(.S) && app.has_result do save_output(&app, default_out_path(app.mesh_path))
			if !ctrl && rl.IsKeyPressed(.C) { app.view = View((i32(app.view) + 1) % len(View)); build_gpu(&app) }
			if !ctrl && rl.IsKeyPressed(.W) do app.wire = !app.wire
			if !ctrl && rl.IsKeyPressed(.F) do frame_model(&app)
			// Seam brush: S cut, P keep, E erase, Esc off, [ ] size, Ctrl+Z undo.
			if !ctrl && rl.IsKeyPressed(.S) do app.brush.mode = .Cut
			if !ctrl && rl.IsKeyPressed(.P) do app.brush.mode = .Keep
			if !ctrl && rl.IsKeyPressed(.E) do app.brush.mode = .Erase
			if !editing && rl.IsKeyPressed(.ESCAPE) {
				// Esc: brush off first, then the selection.
				if app.brush.mode != .Off do app.brush.mode = .Off
				else if app.sel_face >= 0 { select_none(&app); build_gpu(&app); set_status(&app, "No chart selected") }
			}
			if rl.IsKeyPressed(.DELETE) || rl.IsKeyPressed(.BACKSPACE) do clear_chart_texture(&app)
			// Brush size: the characters typed, not key positions, so it works on any keyboard
			// layout (on a German one [ ] need AltGr; + and - are plain keys there, numpad too).
			for ch := rl.GetCharPressed(); ch != 0; ch = rl.GetCharPressed() {
				switch ch {
				case '-', '[': app.brush.radius = max(app.brush.radius * 0.8, 0.002)
				case '+', ']': app.brush.radius = min(app.brush.radius * 1.25, 0.3)
				}
			}
			if ctrl && rl.IsKeyPressed(.Z) && !editing do undo_last(&app) // brush strokes and UV edits, newest first
		}

		// Re-run automatically once a control is released.
		// Brush strokes don't count: they wait for Unwrap (Space), so several can be painted first.
		changed := app.params != app.last_params
		if app.auto_unwrap && app.has_result && app.job == nil && changed && !rl.IsMouseButtonDown(.LEFT) do start_job(&app)

		sw, sh := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
		pane_panel_w = clamp(pane_panel_w, 330, max(sw - 14 - 18 - 12 - 12 - 2 * 260, 330)) // the window may have shrunk
		foot := STATUS_H
		area3, area_uv := view_areas()

		// Mouse in the views: orbit / pan / zoom.
		mouse := rl.GetMousePosition()
		delta := rl.GetMouseDelta()
		wheel := rl.GetMouseWheelMove()
		if ui_mouse_blocked { mouse = {-1e6, -1e6}; wheel = 0 }
		// The Layers slider in the UV view (layers.odin) takes the mouse over it.
		// A view's ← → buttons (panes.odin) move it.
		if pane_buttons_input(mouse) do mouse = {-1e6, -1e6}
		// A tile's number in the UV view (udim.odin): a click selects that tile's charts.
		if udim_label_input(&app, area_uv, mouse) do mouse = {-1e6, -1e6}
		if layer_slider_input(&app, area_uv, mouse, wheel) { mouse = {-1e6, -1e6}; wheel = 0 }
		in3 := rl.CheckCollisionPointRec(mouse, area3)
		in_uv := rl.CheckCollisionPointRec(mouse, area_uv)
		brushing := app.brush.mode != .Off && app.has_mesh
		// The gaps between the panes: drag to resize, double-click to reset.
		gap_left, gap_middle := pane_gaps()
		on_left, on_middle := rl.CheckCollisionPointRec(mouse, gap_left), rl.CheckCollisionPointRec(mouse, gap_middle)
		if app.drag == .None && (on_left || on_middle) && rl.IsMouseButtonPressed(.LEFT) {
			now := rl.GetTime()
			if now - app.gap_click < 0.35 {
				pane_gap_reset(on_left ? 0 : 1)
			} else {
				app.drag = on_left ? .Gap_Left : .Gap_Middle
			}
			app.gap_click = now
		}
		rl.SetMouseCursor(on_left || on_middle || app.drag == .Gap_Left || app.drag == .Gap_Middle ? .RESIZE_EW : .DEFAULT)
		on_buttons := rl.CheckCollisionPointRec(mouse, app.edit.header) // the selection's buttons in the UV view
		if app.drag == .None && !editing && !on_buttons {
			if brushing {
				// Brush on: left paints, right orbits, middle pans.
				if in3 && rl.IsMouseButtonPressed(.LEFT) {
					brush_prepare(&app.brush, app.mesh)
					brush_push_undo(&app.brush, app.marks)
					edit_note_brush(&app)
					app.brush.last_vertex = -1
					app.drag = .Paint
				}
				if in3 && rl.IsMouseButtonPressed(.RIGHT) do app.drag = .Orbit
				if in3 && rl.IsMouseButtonPressed(.MIDDLE) do app.drag = .Pan
			} else {
				if in3 && rl.IsMouseButtonPressed(.LEFT) do app.drag = .Orbit
				if in3 && (rl.IsMouseButtonPressed(.RIGHT) || rl.IsMouseButtonPressed(.MIDDLE)) do app.drag = .Pan
			}
			if in_uv && (rl.IsMouseButtonPressed(.LEFT) || rl.IsMouseButtonPressed(.RIGHT) || rl.IsMouseButtonPressed(.MIDDLE)) do app.drag = .UV_Pan
		}
		if app.drag == .Paint && !rl.IsMouseButtonDown(.LEFT) {
			// Stroke done: show kept areas, then the auto re-unwrap picks it up.
			build_gpu(&app)
		}
		if rl.IsMouseButtonPressed(.LEFT) || rl.IsMouseButtonPressed(.RIGHT) || rl.IsMouseButtonPressed(.MIDDLE) do app.press_pos = mouse
		// A left click that didn't move selects the chart under the mouse (or none).
		if rl.IsMouseButtonReleased(.LEFT) && linalg.length(mouse - app.press_pos) < 4 {
			if app.drag == .UV_Pan do pick_chart_uv(&app, area_uv, mouse, ctrl)
			else if app.drag == .Orbit && !brushing do pick_chart_3d(&app, area3, mouse, ctrl)
		}
		if !rl.IsMouseButtonDown(.LEFT) && !rl.IsMouseButtonDown(.RIGHT) && !rl.IsMouseButtonDown(.MIDDLE) do app.drag = .None
		// Brush cursor and painting.
		app.hover_ok = false
		if brushing && in3 && app.drag != .Orbit && app.drag != .Pan {
			brush_prepare(&app.brush, app.mesh)
			origin, dir := view_ray(&app, {area3.x, area3.y, area3.width, area3.height}, mouse)
			if face, point, vertex, ok := brush_pick(&app.brush, app.mesh, origin, dir); ok {
				app.hover_ok = true
				app.hover_point = app.brush.mode == .Cut ? app.mesh.positions[vertex] : point
				app.hover_normal = app.brush.topo.normal[face]
				if app.drag == .Paint do paint_at(&app, face, point, vertex)
			}
		}
		switch app.drag {
		case .Orbit:
			app.yaw -= delta.x * 0.008
			app.pitch = clamp(app.pitch + delta.y * 0.008, -1.5, 1.5)
		case .Pan:
			eye := eye_position(&app)
			fwd := linalg.normalize(app.target - eye)
			right := linalg.normalize(linalg.cross(fwd, [3]f32{0, 1, 0}))
			up := linalg.cross(right, fwd)
			k := app.dist * 0.0015
			app.target += (-right * delta.x + up * delta.y) * k
		case .Paint:
		case .UV_Pan:
			_, half := uv_window(&app, area_uv)
			app.uv_pan -= {delta.x / area_uv.width * 2 * half.x, -delta.y / area_uv.height * 2 * half.y}
		case .Gap_Left: pane_gap_drag(0, mouse.x) // the gap left of the middle pane (panes.odin)
		case .Gap_Middle: pane_gap_drag(1, mouse.x) // and right of it
		case .None:
		}
		if wheel != 0 && in3 && ctrl && app.brush.mode != .Off {
			// Ctrl + wheel over the model: brush size.
			app.brush.radius = clamp(app.brush.radius * math.pow(f32(1.15), wheel), 0.002, 0.3)
		} else if wheel != 0 && in3 {
			app.dist = clamp(app.dist * math.pow(f32(0.88), wheel), 0.05, 50)
		}
		if wheel != 0 && in_uv {
			// Zoom about the point under the cursor.
			before := screen_to_uv(&app, area_uv, mouse)
			app.uv_zoom = clamp(app.uv_zoom * math.pow(f32(1.15), wheel), 0.25 / f32(max(app.uv_extent.x, app.uv_extent.y, 1)), 200) // out far enough for every UDIM tile
			after := screen_to_uv(&app, area_uv, mouse)
			app.uv_pan += before - after
		}

		rl.BeginDrawing()
		rl.ClearBackground(BLACK)

		// Settings panel (left): every option on screen, each with a tooltip.
		// Scrolls only if the window is too short for it.
		area_p := panel_area()
		if app.panel_h > area_p.height {
			if wheel != 0 && rl.CheckCollisionPointRec(mouse, area_p) do app.panel_scroll -= wheel * 60
			app.panel_scroll = clamp(app.panel_scroll, 0, app.panel_h - area_p.height)
		} else {
			app.panel_scroll = 0
		}
		rl.BeginScissorMode(i32(area_p.x), i32(area_p.y), i32(area_p.width), i32(area_p.height))
		panel_blocked_before := ui_mouse_blocked
		panel_bg_draw(&app, area_p) // a picture behind the panel (Theme menu, or the theme's panel_image)
		if !rl.CheckCollisionPointRec(mouse, area_p) { rl.GuiLock(); ui_mouse_blocked = true } // parts scrolled out of sight (under the result line too): no hover, no tooltips
		p := panel_begin(area_p.x, area_p.y - app.panel_scroll, area_p.width)
		ozone := app.params.mode == .Ozone
		free := ozone && !app.params.only_my_seams // automatic seams allowed
		why_free := ozone ? "off with Only my seams (SEAMS, Extra seams)" : "needs OzoneUV seams (SEAMS, Cut by)"
		tex := free && mesh_has_texture(app.mesh)

		ui_why = "load a mesh first"
		panel_section(&p, "FILE")
		strokes_waiting := app.has_mesh && app.marks.version != app.last_marks
		settings_waiting := app.has_result && !app.auto_unwrap && app.params != app.last_params
		if panel_button(&p, strokes_waiting || settings_waiting ? "Unwrap *" : "Unwrap", "Unwrap the model with the settings below (Space or Enter). With Auto unwrap on, changing a setting unwraps again by itself; brush strokes always wait for this button (marked * when something is waiting), so you can paint several first.", app.has_mesh) do start_job(&app)
		if panel_button(&p, "Open...", "Open a mesh (.obj, .gltf, .glb, .fbx, .dae, .abc) or a texture (.png, .jpg, .tga, .bmp). You can also drop files into the window.") do gui_open(&app)
		if panel_button(&p, "Save", "Save the mesh with its new UVs next to the original, as <name>_uv in the same format (GLB for formats OzoneUV can't write), and, with Layout PNG on, the UV layout as <name>_uv_layout.png (Ctrl+S).", app.has_result) do save_output(&app, default_out_path(app.mesh_path))
		if panel_button(&p, "Save as...", "Choose where to save the mesh with its new UVs; the layout PNG goes next to it.", app.has_result) do gui_save_as(&app)
		// The Save options in two columns under the buttons, Auto unwrap first.
		panel_newline(&p)
		p.x = p.col
		panel_check(&p, "Auto unwrap", &app.auto_unwrap, "On (default): a changed setting unwraps again by itself. Off: changes wait for Unwrap (Space), for large models or to change several settings first.")
		panel_check(&p, "Layout image", &app.save_png, "Save also writes the UV layout as an image next to the model (<name>_uv_layout.png, or .tif / .exr as Images says; one per UDIM tile). Off: only the model file (FBX, OBJ, glTF).")
		panel_check(&p, "Lightmap UVs", &app.save_lightmap, "Save also writes a second UV set for lightmaps: no overlaps (no stacking), packed for 128 texels with 2 texels between charts. FBX: UV layer 1, glTF: TEXCOORD_1; OBJ holds one set, so it goes into <name>_lightmap.obj. Saving takes as long as one more unwrap.")
		panel_check(&p, "Drop copies", &app.drop_copies, "Save leaves out the faces of stacked copies (Copies, hidden faces stacked), e.g. for a bake mesh where only the originals should be baked.", app.has_result && app.result.face_stacked != nil)
		panel_field(&p, "Images", "The format of the images Save writes (UV layouts, baked chart textures): PNG (8 bit), TIFF with 16 bits per channel, or OpenEXR (half float, linear colour), as many studio publish checks want. Baked textures for glTF stay PNG (glTF materials name only PNG and JPEG).")
		{
			f := i32(image_format)
			panel_choice(&p, IMAGE_FORMAT_NAMES, &f, {"8-bit PNG (default).", "16-bit RGBA TIFF, uncompressed.", "OpenEXR, half float RGBA, uncompressed, linear colour."})
			image_format = Image_Format(f)
		}
		panel_section(&p, "UNWRAP")
		ui_why = "needs OzoneUV seams and packer"
		own_packer := ozone && app.params.packer == .Ozone
		// What the UVs are for: one square for a game engine, or UDIM tiles for VFX.
		panel_field(&p, "Target", "What the UVs are for. Game asset: one UV map, every chart in the 0-1 square (one texture set; what game engines expect). UDIM (VFX): a fixed texel density, so the charts spill over tiles 1001, 1002... for more texels where needed; each material in its own tiles. The settings below stay editable.", own_packer)
		{
			t := i32(target_of(app.params))
			if panel_choice(&p, TARGET_NAMES, &t, {
				"One UV map: all charts in the 0-1 square (materials share it, stacked copies stay inside). As large as fits, or a fixed density (Density) that is lowered only where the charts wouldn't fit.",
				"UDIM tiles for VFX: a fixed texel density (twice the current one, a power of two, unless one is set), charts spill into 1002, 1003...; each material in its own tiles.",
			}, own_packer) {
				apply_target(&app, Target(t))
			}
		}
		panel_field(&p, "Size", "The texture size the charts are packed for. Padding and the packing grid are in texels of this size.")
		{
			sel: i32 = -1 // a custom size: no button lit
			for v, i in RESOLUTIONS do if v == app.params.resolution do sel = i32(i)
			if panel_choice(&p, RESOLUTION_NAMES, &sel) do app.params.resolution = RESOLUTIONS[sel]
			// Any other size, typed (64..16384, as --res; need not be a power of two).
			size := f32(app.params.resolution)
			panel_number(&p, &size, 64, 16384, fmt.tprintf("%d px", app.params.resolution), "Any texture size from 64 to 16384 texels, also sizes that aren't a power of two (3000, 8K = 8192). The layout PNG and the baked chart texture stop at 4096.", widest = "16384 px", step = 1)
			app.params.resolution = int(size)
		}
		panel_field(&p, "Padding", "Empty texels between charts, so filtering and smaller mip levels don't bleed one chart into the next. About 4 px suits 2K; more for textures that are viewed from far away.")
		{
			pad := f32(app.params.padding)
			panel_slider(&p, &pad, 0, 16, fmt.tprintf("%d px", app.params.padding), "Empty texels between charts.", widest = "16 px", step = 1)
			app.params.padding = int(math.round(pad))
		}
		ui_why = "needs OzoneUV seams and packer"
		panel_field(&p, "Density", "Fixed texel density: texels per model unit at this size, instead of the largest that fits. Props unwrapped separately then match. Target UDIM: charts that don't fit spill into tiles to the right (1002, 1003...); Game asset: everything stays in the square, at a lower density where it wouldn't fit (the result line says so). From 4 to 65536. Turning it on takes the current result's density, rounded to a power of two.", own_packer)
		{
			fixed := app.params.density > 0
			was := fixed
			panel_check(&p, "Fixed", &fixed, "Off (default): charts are as large as fits one square. On: this many texels per model unit (per metre in a metre-scale file).", own_packer)
			if fixed && !was {
				d := app.has_result && app.result.texel_density > 0 ? app.result.texel_density : 512
				if target_of(app.params) == .Game {
					// A game asset stays in its square: the power of two below the density that fills it.
					app.params.one_square = true
					app.params.density = max(math.pow(2, math.floor(math.log2(d))), 4)
				} else do app.params.density = max(math.pow(2, math.round(math.log2(d))), 4) // the nearest power of two
			}
			if !fixed do app.params.density = 0
			if fixed {
				panel_slider(&p, &app.params.density, 4, 65536, fmt.tprintf("%.6g px/unit", app.params.density), "Texels per model unit at this size. The slider steps through powers of two (32, 64, 128...); a typed number is kept as it is.", own_packer, widest = "65536 px/unit", step = 1, log = true)
			}
		}
		ui_why = "the model has fewer than two materials"
		many_mats := app.has_mesh && len(app.mesh.images) > 1 && len(app.mesh.face_material) == triangle_count(app.mesh)
		panel_field(&p, "Materials", "Each material packed on its own, for one texture per material: its own 0-1 square (they overlap in UV), or its own UDIM tile side by side (1001, 1002...).", own_packer && many_mats)
		{
			ms := i32(app.params.material_squares)
			panel_choice(&p, MATERIAL_SQUARES_NAMES, &ms, {
				"All materials share the square (default).",
				"Each material fills its own 0-1 square: separate textures, overlapping UVs.",
				"Each material in its own UDIM tile, side by side.",
			}, own_packer && many_mats)
			app.params.material_squares = Material_Squares(ms)
		}
		ui_why = "off with Only my seams (SEAMS, Extra seams)"
		panel_field(&p, "Seams/stretch", "Left: fewer, longer seams, charts may stretch more. Right: less stretch, more and smaller charts.", !(ozone && app.params.only_my_seams))
		panel_slider(&p, &app.params.quality, 0, 1, fmt.tprintf("%.2f", app.params.quality), "0 = fewest seams, 1 = least stretch.", !(ozone && app.params.only_my_seams))
		app.params.quality = math.round(app.params.quality * 20) / 20
		panel_field(&p, "Charts", "How the packer may place charts.")
		panel_check(&p, "Rotate", &app.params.rotate, "Let the packer turn charts (any angle that packs tighter). Off: every chart keeps the direction it was flattened in.")
		ui_why = "needs Rotate"
		panel_check(&p, "Upright", &app.params.upright, "Turn charts so the model's up points up in the UV map: for bricks, wood grain, text. Charts lying flat (tops, bottoms) still turn freely.", app.params.rotate)
		ui_why = "needs OzoneUV seams (SEAMS, Cut by)"
		panel_field(&p, "Strips", "Long thin charts (walls, bevels, rims cut open, pipes) are laid out straight, as rectangles, and packed horizontal, for trim sheets and tiling textures. Only where it adds little stretch: a strip from a leaning wall unrolls as an arc. OzoneUV seams.", ozone)
		{
			on := app.params.straighten > 0
			panel_check(&p, "Straighten", &on, "Lay strips straight where that adds at most the stretch below; the others keep their arc.", ozone)
			ui_why = ozone ? "needs Straighten" : ui_why
			panel_slider(&p, &app.straighten_limit, 0.01, 0.2, fmt.tprintf("%.0f%%", app.straighten_limit * 100), "The most stretch straightening may add (a strip's width over twice its arc radius). 5% is hard to see.", ozone && on, widest = "20%", step = 0.01, scale = 100)
			app.straighten_limit = math.round(app.straighten_limit * 100) / 100
			app.params.straighten = on ? app.straighten_limit : 0
		}

		panel_section(&p, "SEAMS")
		panel_field(&p, "Cut by", "Who decides where the seams go.")
		{
			mode := i32(app.params.mode)
			panel_choice(&p, SEAM_MODE_NAMES, &mode, {
				"xatlas as published: grows charts face by face. For comparison.",
				"xatlas, grown incrementally: faster, nearly the same charts.",
				"OzoneUV's own cutter: few seams, placed in creases and hidden places, round objects one seam or two halves; flattened with SLIM. Needed for most options below.",
			})
			app.params.mode = Seam_Mode(mode)
		}
		ui_why = "needs OzoneUV seams (SEAMS, Cut by)"
		panel_field(&p, "Extra seams", "Whether OzoneUV may add seams of its own. With None, only the seams you painted with the brush, and the file's UV seams and hard edges if taken (From the file), cut the model.", ozone)
		{
			none := app.params.only_my_seams
			panel_check(&p, "None, only mine", &none, "Unwrap with exactly the seams you placed: painted ones, and the file's (From the file). No seams for stretch, packing, parts, plates or halves. A piece that can't lie flat at all (closed like a ball, a ring with two open ends, a handle) still gets the one cut it needs; the status bar counts them.", ozone)
			app.params.only_my_seams = none
		}
		ui_why = why_free
		panel_field(&p, "Pack cuts", "Cut charts that hold the packing back (Box Cutter, Limper et al. 2018): long or L-shaped charts are split where it packs tighter. OzoneUV seams only.", free)
		{
			pc := i32(app.params.pack_cuts)
			panel_choice(&p, PACK_CUT_NAMES, &pc, {
				"No extra cuts.",
				"Cuts that pack tighter, adding at most 30% seam length (default).",
				"More cuts, adding at most 50% seam length.",
			}, free)
			app.params.pack_cuts = Pack_Cuts(pc)
		}
		ui_why = why_free
		panel_field(&p, "Hide seams", "How hard seams are pulled into places that are rarely seen: occluded, facing down, in creases. 0 = ignore visibility.", free)
		panel_slider(&p, &app.params.hide, 0, 1, fmt.tprintf("%.2f", app.params.hide), "0 = ignore where seams are seen, 1 = hide them as much as possible.", free)
		app.params.hide = math.round(app.params.hide * 20) / 20
		panel_field(&p, "Up", "Which axis points up in the file: Y (glTF, most tools) or Z (Blender, 3ds Max exports). Hiding seams underneath and Upright use it.")
		{
			u := i32(app.params.up)
			if panel_choice(&p, UP_NAMES, &u, {"Y is up (glTF, Maya, most game engines).", "Z is up (Blender, 3ds Max, CAD)."}) {
				app.params.up = Up_Axis(u)
				build_gpu(&app) // the view turns with it
			}
		}
		ui_why = why_free
		panel_field(&p, "Thin plates", "Thin flat pieces (a can's pull tab, a card, a blade, a coin) get three charts: front, back, and the strip around the edge. Front and back then have the same outline.", free)
		panel_check(&p, "Front, back, edge", &app.params.plates, "Cut thin plates where their faces turn from front or back to the edge (over 45°). More seams on models with many plates (gears), but front and back match. Frames of mitred bars (a window or picture frame) are also cut at their joints, so each bar is a chart of its own.", free)
		ui_why = why_free
		panel_field(&p, "Pattern", "Seams as a pattern maker places them.", free)
		panel_check(&p, "Darts", &app.params.darts, "Where a chart is too stretched, first try a slit (a dart) from its edge towards the stretched place, as in sewing, instead of cutting the chart in two. Kept only if it is enough and shorter than the cut. Fewer charts on organic models; on hard-surface models charts can come out larger and more stretched.", free)
		ui_why = why_free
		panel_check(&p, "Mirrored seams", &app.params.sym_seams, "On mirror-symmetric pieces, the seams of one half are mirrored onto the other (the halves are not stacked; for that use Stack: Halves). Cuts twice, so it takes longer.", free && !(app.params.stack && app.params.mirror))
		ui_why = why_free
		panel_field(&p, "From the file", "Seams that are already in the file become seams here too. OzoneUV still adds seams where a chart would stretch too much, unless Extra seams is None.", ozone)
		has_file_uvs := app.has_mesh && len(app.mesh.uvs) == len(app.mesh.indices)
		if ozone do ui_why = "the file has no UVs"
		panel_check(&p, "UV seams", &app.params.file_uv_seams, "Keep the file's own UV seams (from a previous unwrap, by an artist or another tool) as seams.", ozone && has_file_uvs)
		ui_why = why_free
		panel_check(&p, "Hard edges", &app.params.hard_edges, "Edges where the file's normals are split (hard edges, smoothing groups) become seams, so a baked normal map shows no line along them. Ignored for flat-shaded files, where every edge is hard.", ozone)
		has_polys := app.has_mesh && mesh_has_polygons(app.mesh)
		if ozone do ui_why = "the file has only triangles"
		panel_check(&p, "Keep quads", &app.params.keep_polygons, "The file's quads and polygons stay whole: no seam runs along their diagonals, the wireframe shows polygon edges, and OBJ / FBX are saved with the polygons. Off: seams may cut through them (sometimes packs tighter), and cut polygons are saved as triangles.", ozone && has_polys)
		ui_why = why_free
		ui_why = "OzoneUV seams always flatten with SLIM"
		panel_field(&p, "Flatten", "How xatlas's charts are flattened. OzoneUV seams always use SLIM.", !ozone)
		{
			fl := i32(app.params.flatten)
			panel_choice(&p, FLATTEN_NAMES, &fl, {
				"xatlas's own flattening.",
				"OzoneUV's LSCM (conformal): angles kept, areas may vary.",
				"LSCM followed by SLIM: the least stretch, a little slower.",
			}, !ozone)
			app.params.flatten = Flatten(fl)
		}

		ui_why = why_free
		panel_section(&p, "FOLLOW")
		panel_field(&p, "Feature lines", "Pull seams onto valleys and ridges of the surface (curvature feature lines), e.g. where a belt meets the body. OzoneUV seams.", free)
		panel_slider(&p, &app.params.feature_lines, 0, 1, fmt.tprintf("%.2f", app.params.feature_lines), "0 = off, 1 = seams follow feature lines strongly.", free)
		app.params.feature_lines = math.round(app.params.feature_lines * 20) / 20
		tex_tip := tex ? "Pull seams onto colour edges of the model's own texture (where one colour region meets another), sampled with the file's UVs." : "Pull seams onto colour edges of the model's own texture. Needs OzoneUV seams and a model with a base colour texture and its own UVs."
		panel_field(&p, "Texture edges", tex_tip, tex)
		panel_slider(&p, &app.params.texture_edges, 0, 1, fmt.tprintf("%.2f", app.params.texture_edges), tex_tip, tex)
		app.params.texture_edges = math.round(app.params.texture_edges * 20) / 20
		panel_field(&p, "Cross field", "Seams follow the cross field (View > Field): along and around the shape, like the seams of a sewing pattern - a limb becomes one piece with a lengthwise seam, cut off by a ring. 0 = off. Takes a few seconds more on large models.", free)
		panel_slider(&p, &app.params.follow_field, 0, 1, fmt.tprintf("%.2f", app.params.follow_field), "0 = off, 1 = seams follow the field strongly.", free)
		app.params.follow_field = math.round(app.params.follow_field * 20) / 20
		ui_why = why_free
		panel_field(&p, "Parts", "Cut the model into the parts an artist textures on their own first (a belt, gloves, boots), found from the texture's colour regions, feature lines and materials. Each part gets charts of its own.", free)
		{
			pm := i32(app.params.parts)
			panel_choice(&p, PARTS_NAMES, &pm, {
				"No parts: the cutter decides alone.",
				"Main parts only (at least 1% of the surface): clothes, limbs, boots.",
				"Every accessory, down to buttons and belt loops (repeated ones can stack).",
			}, free)
			app.params.parts = Parts_Mode(pm)
		}
		panel_field(&p, "Stack", "Charts of the same shape share texture space: Copies, mirrored Halves, and whether copies are Offset by one UV unit.", ozone)
		panel_check(&p, "Copies", &app.params.stack, "Identical pieces (buttons, rivets, copies) and charts of the same outline (a letter's top and bottom) are laid on top of each other, so they are textured once.", ozone)
		ui_why = ozone ? "needs Copies" : "needs OzoneUV seams (SEAMS, Cut by)"
		panel_check(&p, "Halves", &app.params.mirror, "Also split mirror-symmetric pieces at their plane, so both halves stack. Their texture is mirrored too: lettering reads backwards on one side.", free && app.params.stack)
		panel_check(&p, "Offset", &app.params.stack_offset, "Off (default): copies lie exactly on their original, inside the square. On: stacked copies are moved one UV unit (right or up: the choice next to it), outside the square; same texels when the texture repeats, and bakers see only one.", ozone && app.params.stack)
		{
			st := i32(app.params.stack_tile)
			panel_choice(&p, STACK_TILE_NAMES, &st, {
				"Copies one tile to the right, past the last tile column in use (default).",
				"Copies one tile up, above the last tile row in use.",
			}, ozone && app.params.stack && app.params.stack_offset)
			app.params.stack_tile = Stack_Tile(st)
		}
		ui_why = why_free
		panel_field(&p, "Hidden faces", "Faces nobody can see because they lie against another surface (the bottom of a letter on a dial).", free)
		{
			hm := i32(app.params.hidden)
			panel_choice(&p, HIDDEN_NAMES, &hm, {
				"Hidden faces are unwrapped like all others.",
				"Hidden faces get charts of their own, packed at a tenth of their size (1% of the space).",
				"Hidden faces stack onto a visible chart of the same outline; shrunk if there is none.",
			}, free)
			app.params.hidden = Hidden_Mode(hm)
		}

		panel_section(&p, "VIEW")
		panel_field(&p, "Show", "What the model and the UV square are coloured with (C: next).")
		{
			v := i32(app.view)
			if panel_choice(&p, VIEW_NAMES, &v, {
				"A checker in which every cell is different: stretched, flipped or turned charts are easy to spot.",
				"A texture you dropped in (on the whole model, or on single charts).",
				"Stretch per triangle: blue = squashed, white = even, red = stretched.",
				"Every chart in its own colour.",
				"How visible each place is: dark = occluded or facing down, where seams are cheap.",
				"Green: valleys and ridges of the surface (feature lines). Cyan: colour edges of the model's texture.",
				"The cross field that pattern-making seams will follow: along and around the shape where it clearly bends one way (brighter), smooth elsewhere, square to open borders.",
			}) { app.view = View(v); build_gpu(&app) }
		}
		ui_why = "only for the Checker and Texture views"
		panel_field(&p, "Tiles", "How often the checker or texture repeats across the UV square.", app.view == .Checker || app.view == .Texture)
		panel_slider(&p, &app.tiles, 1, 8, fmt.tprintf("%dx", int(app.tiles)), "How often the checker or texture repeats.", app.view == .Checker || app.view == .Texture, widest = "8x", step = 1)
		app.tiles = math.round(app.tiles)
		panel_field(&p, "Overlay", "Lines drawn over the views.")
		panel_check(&p, "Wireframe", &app.wire, "Show the triangles (W).")
		panel_check(&p, "Seams", &app.show_seams, "Show the seams on the model (orange).")
		ui_why = "load a mesh first"
		panel_field(&p, "Brush", "Paint on the model: seams where you want them, areas that must not be cut. The next unwrap follows them. Right-drag orbits while a brush is on.", app.has_mesh)
		{
			bm := i32(app.brush.mode)
			panel_choice(&p, BRUSH_NAMES, &bm, {
				"No brush: dragging orbits, clicking selects a chart (Esc).",
				"Cut (S): drag across the surface to paint a seam; it follows the cheapest edges between the points.",
				"Keep (P): paint areas that must not be cut (tinted blue).",
				"Erase (E): remove painted seams and kept areas.",
			}, app.has_mesh)
			app.brush.mode = Brush_Mode(bm)
		}

		app.panel_h = panel_end(&p) - (area_p.y - app.panel_scroll)
		ui_why = ""
		rl.GuiUnlock(); ui_mouse_blocked = panel_blocked_before
		rl.EndScissorMode()
		if app.panel_h > area_p.height {
			// Scroll bar.
			frac := area_p.height / app.panel_h
			bh := area_p.height * frac
			by := area_p.y + (area_p.height - bh) * app.panel_scroll / max(app.panel_h - area_p.height, 1)
			rl.DrawRectangleRec({shown_panes()[2] == .Panel ? area_p.x - 7 : area_p.x + area_p.width + 4, by, 3, bh}, ACCENT_MID) // on the views' side
		}

		// Views
		draw_view_3d(&app, area3)
		draw_view_uv(&app, area_uv)
		rl.DrawRectangleLinesEx(area3, 1, ACCENT_DARK)
		rl.DrawRectangleLinesEx(area_uv, 1, ACCENT_DARK)
		draw_text(app.has_mesh ? fmt.tprintf("%s   %s", tr("MODEL"), filepath.base(app.mesh_path)) : tr("MODEL"), area3.x + 10, area3.y + 8, SMALL_SIZE, ACCENT_MID)
		// What the colours mean, in the views that need it.
		legend := ""
		#partial switch app.view {
		case .Stretch: legend = tr("blue = squashed   white = even   red = stretched")
		case .Hidden: legend = tr("dark = hidden (occluded or facing down): seams are cheap there")
		case .Lines: legend = tr("green = valleys and ridges   cyan = colour edges of the texture")
		case .Field: legend = tr("crosses: the field seams will follow   brighter = clearly directional curvature")
		case .Texture: if !app.has_user_tex && len(app.part_tex) == 0 do legend = tr("drop a texture into the window (onto a chart: that chart only)")
		}
		if legend != "" && app.has_mesh do draw_text(legend, area3.x + 10, area3.y + 28, SMALL_SIZE, ACCENT_DIM)
		if app.has_mesh && app.marks.version != app.last_marks && app.job == nil do draw_text(tr("painted seams waiting: press Unwrap (Space) to apply them"), area3.x + 10, area3.y + (legend != "" ? 48 : 28), SMALL_SIZE, theme.painted)
		uv_title := tr(app.has_result ? "UV" : app.has_original ? "UV  (the file's own)" : "UV")
		draw_text(uv_title, area_uv.x + 10, area_uv.y + 8, SMALL_SIZE, ACCENT_MID)
		// The selected charts: what they carry, and their buttons, at the top of the UV view.
		chart_edit_header(&app, area_uv) // chartedit.odin
		udim_label_draw(&app, area_uv)
		pane_buttons_draw()
		layer_slider_draw(&app, area_uv)
		if !app.has_mesh {
			ls := min(f32(220), area3.width * 0.4)
			rl.DrawTexturePro(app.logo, {0, 0, f32(app.logo.width), f32(app.logo.height)}, {area3.x + area3.width / 2 - ls / 2, area3.y + area3.height / 2 - ls - 30, ls, ls}, {}, 0, rl.WHITE)
			draw_text_centred(tr("Drop a mesh here (.obj, .gltf, .glb, .fbx, .dae, .abc)"), area3.x + area3.width / 2, area3.y + area3.height / 2, 20, ACCENT_MID)
		} else {
			hint := tr(brushing ? "drag: paint   right-drag: orbit   Ctrl+wheel or + -: size   Ctrl+Z: undo   Esc: off" : "click: select   drag: orbit   right-drag: pan   wheel: zoom   F: reset")
			// Each hint stays inside its own view.
			rl.BeginScissorMode(i32(area3.x), i32(area3.y), i32(area3.width), i32(area3.height))
			draw_text(hint, area3.x + 10, area3.y + area3.height - 24, SMALL_SIZE, ACCENT_DIM)
			rl.EndScissorMode()
			rl.BeginScissorMode(i32(area_uv.x), i32(area_uv.y), i32(area_uv.width), i32(area_uv.height))
			uv_hint := tr(app.sel_face >= 0 && app.has_result ? "Ctrl+click: add   G move   R rotate   T scale   Q 90°   L pin   Ctrl+arrows: tile   Ctrl+Z undo" : "click: select   Ctrl+click: add   drag: pan   wheel: zoom")
			draw_text(uv_hint, area_uv.x + 10, area_uv.y + area_uv.height - 24, SMALL_SIZE, ACCENT_DIM)
			rl.EndScissorMode()
		}
		if app.job != nil || spinner_test { // spinner_test: autotest OZONE_SPINNER=1 shows this overlay
			rl.DrawRectangleRec(area_uv, {0, 0, 0, 190})
			cx, cy := area_uv.x + area_uv.width / 2, area_uv.y + area_uv.height / 2
			draw_text_centred(tr("Unwrapping..."), cx, cy - 30, 24, ACCENT)
			p := sync.atomic_load(&unwrap_progress)
			bw: f32 = 320
			rl.DrawRectangleLinesEx({cx - bw / 2, cy, bw, 18}, 1, ACCENT_MID)
			rl.DrawRectangleRec({cx - bw / 2 + 3, cy + 3, (bw - 6) * clamp(p, 0, 1), 12}, ACCENT)
			// The ozone radical turns beside the bar while the unwrap runs (spinner.odin).
			spin_t := rl.GetTime()
			if spinner_test do if v, vok := strconv.parse_f64(os.get_env("OZONE_SPINNER", context.temp_allocator)); vok do spin_t = v // a fixed moment
			ozone_spinner_draw(cx, cy - 100, 72, spin_t)
		}

		// Status bar
		result_bar_draw(&app, {0, sh - FOOT_H, sw, RESULT_H}) // the last unwrap's numbers, with tooltips
		rl.DrawRectangleRec({0, sh - foot, sw, foot}, PANEL)
		rl.DrawRectangleRec({0, sh - foot, sw, 1}, ACCENT_DARK)
		draw_text(app.status, ui_rtl ? sw - 14 - text_width(app.status) : 14, sh - foot + (foot - FONT_SIZE) / 2, FONT_SIZE, ACCENT)
		// The logo at the end of the line (right; left in a right-to-left language), over any status text that runs that far.
		{
			ls := foot - 8
			lx := ui_rtl ? f32(8) : sw - ls - 8
			rl.DrawRectangleRec({lx - 8, sh - foot + 1, ls + 16, foot - 1}, PANEL)
			rl.DrawTexturePro(app.logo, {0, 0, f32(app.logo.width), f32(app.logo.height)}, {lx, sh - foot + 4, ls, ls}, {}, 0, rl.WHITE)
		}
		menu_draw(&app)
		ui_tooltip_draw()
		ui_frame_end()
		if shot != nil {
			rlgl.DrawRenderBatchActive()
			rl.TakeScreenshot(shot)
		}
		rl.EndDrawing()
		if quit do break
	}
}

// A texture dropped at `pos`: over a view, select the chart under it (none
// over empty space, so the texture goes on the whole model). Elsewhere the
// selection stays.
pick_drop_target :: proc(app: ^App, pos: [2]f32) {
	if !app.has_mesh do return
	a3, auv := view_areas()
	if rl.CheckCollisionPointRec(pos, auv) do pick_chart_uv(app, auv, pos)
	else if rl.CheckCollisionPointRec(pos, a3) do pick_chart_3d(app, a3, pos)
}

PANEL_W :: f32(410) // the settings panel's default width
STATUS_H :: f32(34) // the status line
FOOT_H :: STATUS_H + RESULT_H // with the result line above it (resultbar.odin)
SPLIT :: f32(0.55) // default share of the 3D view in the width right of the panel

// Resizable panes: dragged at the gaps between them (double-click resets).
pane_panel_w := PANEL_W
pane_split := SPLIT

// The two draggable gaps: panel | 3D view, and 3D view | UV view.
pane_gaps :: proc() -> (left, middle: rl.Rectangle) {
	_, gaps := pane_layout() // panes.odin: in the order the artist set
	return gaps[0], gaps[1]
}

// The settings panel.
panel_area :: proc() -> rl.Rectangle {
	rects, _ := pane_layout()
	return rects[.Panel]
}

// Where the 3D view and the UV view are in the window, right of the panel.
view_areas :: proc() -> (area3, area_uv: rl.Rectangle) {
	rects, _ := pane_layout()
	return rects[.Model], rects[.UV]
}

// In a right-to-left language (ui_rtl) the window is laid out mirrored: the
// settings panel on the right, the views to its left.
window_mirror :: proc(r: rl.Rectangle) -> rl.Rectangle {
	if !ui_rtl do return r
	return {f32(rl.GetScreenWidth()) - r.x - r.width, r.y, r.width, r.height}
}

// One step of a brush stroke at the point under the cursor.
paint_at :: proc(app: ^App, face: int, point: [3]f32, vertex: i32) {
	b := &app.brush
	m := app.mesh
	switch b.mode {
	case .Off:
	case .Cut:
		// Join the previous point to this one along the cheapest edges.
		if b.last_vertex >= 0 && b.last_vertex != vertex {
			for c in brush_path(b, m, b.last_vertex, vertex) do brush_set_cut(b, &app.marks, c, true)
			app.marks.version += 1
			rebuild_mark_lines(app)
		}
		b.last_vertex = vertex
	case .Keep, .Erase:
		lo, hi := mesh_bounds(m)
		radius := b.radius * linalg.length(hi - lo)
		brush_paint_area(b, &app.marks, brush_area(b, m, face, point, radius), b.mode == .Keep)
		app.marks.version += 1
		rebuild_mark_lines(app)
	}
}

// Painted seams as display-space line segments.
rebuild_mark_lines :: proc(app: ^App) {
	clear(&app.mark_lines)
	m := app.mesh
	for on, c in app.marks.cut {
		if !on do continue
		// Each edge once: skip the second half-edge.
		if app.brush.ready {
			if o := app.brush.topo.opp[c]; o >= 0 && int(o) < c do continue
		}
		a := m.positions[m.indices[c]]
		z := m.positions[m.indices[c - c % 3 + (c + 1) % 3]]
		append(&app.mark_lines, [2][3]f32{display_pos(app, a), display_pos(app, z)})
	}
}

// File > Open... (and the Open button): meshes and textures from a file dialog.
gui_open :: proc(app: ^App) {
	if paths, ok := open_files_dialog(); ok {
		if app.job != nil {
			for p in app.pending_drop do delete(p)
			delete(app.pending_drop)
			app.pending_drop = paths[:]
		} else {
			load_paths(app, paths[:])
			for p in paths do delete(p)
			delete(paths)
		}
	} else if why := dialog_unavailable(); why != "" {
		set_status(app, "%s", why)
	}
}

// File > Save as... (and the Save as button).
gui_save_as :: proc(app: ^App) {
	if path, ok := save_file_dialog(default_out_path(app.mesh_path)); ok {
		save_output(app, path)
		delete(path)
	} else if why := dialog_unavailable(); why != "" {
		set_status(app, "%s", why)
	}
}

// Whether triangle t is drawn in front: always, unless a layer is shown and
// the triangle's chart lies on another one.
in_layer :: proc(app: ^App, r: ^Unwrap_Result, has_uv: bool, t: int) -> bool {
	if app.layer < 0 || app.layer_count < 2 || !has_uv || t >= len(r.face_chart) do return true
	ch := r.face_chart[t]
	return ch >= 0 && int(ch) < len(app.layer_of) && app.layer_of[ch] == app.layer
}


// During G / R / T, each frame: the moving corners' new UVs into the GPU
// meshes (positions in the UV view, texture coordinates in both views) and
// the selection's outline; nothing else changes. build_gpu rebuilt every
// triangle, which took ~100 ms a frame on a 160k-triangle model.
gpu_move_selection :: proc(app: ^App) {
	if !rl.IsWindowReady() || !app.gpu_ready || !app.has_result do return
	r := &app.result
	touched := make([]bool, len(app.gpu), context.temp_allocator)
	for c in app.edit.corners {
		if c >= len(app.corner_slot) do continue
		slot := app.corner_slot[c]
		if slot.x < 0 || int(slot.x) >= len(app.gpu) do continue
		g := &app.gpu[slot.x]
		gi := int(slot.y)
		uv := r.uvs[r.uv_index[c]]
		g.guv.vertices[3 * gi], g.guv.vertices[3 * gi + 1] = uv.x, uv.y
		g.guv.texcoords[2 * gi], g.guv.texcoords[2 * gi + 1] = uv.x, 1 - uv.y
		g.g3.texcoords[2 * gi], g.g3.texcoords[2 * gi + 1] = uv.x, 1 - uv.y
		touched[slot.x] = true
	}
	for &g, i in app.gpu do if touched[i] {
		n := g.guv.vertexCount
		rl.UpdateMeshBuffer(g.guv, 0, g.guv.vertices, n * 3 * size_of(f32), 0) // positions
		rl.UpdateMeshBuffer(g.guv, 1, g.guv.texcoords, n * 2 * size_of(f32), 0) // texture coordinates
		rl.UpdateMeshBuffer(g.g3, 1, g.g3.texcoords, n * 2 * size_of(f32), 0)
	}
	clear(&app.sel_outline)
	for e in app.edit.sel_edges do append(&app.sel_outline, [2][2]f32{r.uvs[e[0]], r.uvs[e[1]]})
}
