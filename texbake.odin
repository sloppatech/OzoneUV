package ozone

// Textures dropped on charts (GUI) baked into one atlas image on Save:
// <name>_uv_texture.png at the packing size. Each texel of a chart takes the
// colour its chart's texture shows there in the preview: the preview samples
// a chart's texture at the chart's own UVs (times Tiles, repeating), so the
// texel at (u, v) gets the texture's pixel at (u * tiles, (1 - v) * tiles).
// Charts without a texture of their own get the texture dropped on the whole
// model, if any; the rest stays transparent. Charts are then grown by the
// padding (each empty texel next to a chart takes its neighbour's colour),
// so filtering and mip levels don't pull in the transparent background.

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import rl "vendor:raylib"

Bake_Image :: struct {
	w, h: int,
	rgba: []u8, // row 0 at the top
}

// Bilinear, repeating; (s, t) in image units (0..1 = the whole image once).
@(private = "file")
sample_repeat :: proc(img: Bake_Image, s, t: f32) -> [4]f32 {
	x := s * f32(img.w) - 0.5
	y := t * f32(img.h) - 0.5
	x0, y0 := math.floor(x), math.floor(y)
	fx, fy := x - x0, y - y0
	px :: proc(img: Bake_Image, x, y: int) -> [4]f32 {
		xi := ((x % img.w) + img.w) % img.w
		yi := ((y % img.h) + img.h) % img.h
		i := 4 * (yi * img.w + xi)
		return {f32(img.rgba[i]), f32(img.rgba[i + 1]), f32(img.rgba[i + 2]), f32(img.rgba[i + 3])}
	}
	ix, iy := int(x0), int(y0)
	a, b := px(img, ix, iy), px(img, ix + 1, iy)
	c, d := px(img, ix, iy + 1), px(img, ix + 1, iy + 1)
	return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
}

// The atlas, size x size RGBA (row 0 at v = 1). face_tex: per triangle an
// index into `charts`, -1 = `model` (may have no pixels: transparent).
bake_chart_textures :: proc(m: Mesh, r: Unwrap_Result, face_tex: []i32, charts: []Bake_Image, model: Bake_Image, tiles: f32, size, padding: int, allocator := context.allocator) -> []u8 {
	px := make([]u8, size * size * 4, allocator)
	S := f32(size)
	for t in 0 ..< triangle_count(m) {
		img := model
		if t < len(face_tex) && face_tex[t] >= 0 && int(face_tex[t]) < len(charts) do img = charts[face_tex[t]]
		if img.w == 0 do continue
		p: [3][2]f32
		for k in 0 ..< 3 { uv := r.uvs[r.uv_index[3 * t + k]]; p[k] = {uv.x * S, (1 - uv.y) * S} }
		area := edge(p[0], p[1], p[2])
		if area == 0 do continue
		x0 := max(int(math.floor(min(p[0].x, p[1].x, p[2].x))), 0)
		x1 := min(int(math.ceil(max(p[0].x, p[1].x, p[2].x))), size - 1)
		y0 := max(int(math.floor(min(p[0].y, p[1].y, p[2].y))), 0)
		y1 := min(int(math.ceil(max(p[0].y, p[1].y, p[2].y))), size - 1)
		for y in y0 ..= y1 do for x in x0 ..= x1 {
			q := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
			w0, w1, w2 := edge(p[1], p[2], q), edge(p[2], p[0], q), edge(p[0], p[1], q)
			if !(area > 0 ? (w0 >= 0 && w1 >= 0 && w2 >= 0) : (w0 <= 0 && w1 <= 0 && w2 <= 0)) do continue
			col := sample_repeat(img, q.x / S * tiles, q.y / S * tiles)
			i := 4 * (y * size + x)
			for k in 0 ..< 4 do px[i + k] = u8(clamp(math.round(col[k]), 0, 255))
			if px[i + 3] == 0 do px[i + 3] = 1 // covered: counts as chart for the growing below
		}
	}
	// Grow the charts by the padding, one texel ring at a time.
	covered := make([]bool, size * size, context.temp_allocator)
	for i in 0 ..< size * size do covered[i] = px[4 * i + 3] > 0
	next := make([]bool, size * size, context.temp_allocator)
	for _ in 0 ..< max(padding, 1) {
		copy(next, covered)
		any := false
		for y in 0 ..< size do for x in 0 ..< size {
			i := y * size + x
			if covered[i] do continue
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nx, ny := x + d.x, y + d.y
				if nx < 0 || ny < 0 || nx >= size || ny >= size do continue
				j := ny * size + nx
				if !covered[j] do continue
				copy(px[4 * i:][:4], px[4 * j:][:4])
				next[i] = true
				any = true
				break
			}
		}
		copy(covered, next)
		if !any do break
	}
	return px
}

@(private = "file")
edge :: proc(a, b, p: [2]f32) -> f32 { return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }

// GUI: when charts carry textures of their own, bakes the atlas next to the
// saved model (<model path without extension>_texture.png). baked is false
// when there is nothing to bake.
save_chart_texture :: proc(app: ^App, model_path: string) -> (path: string, baked, ok: bool) {
	if len(app.part_tex) == 0 || !app.has_result || len(app.face_tex) != triangle_count(app.mesh) do return
	any := false
	for x in app.face_tex do if x >= 0 do any = true
	if !any do return
	// FILE: Images; glTF materials can only name PNG or JPEG, so glTF keeps PNG.
	mext := strings.to_lower(filepath.ext(model_path), context.temp_allocator)
	ext := mext == ".gltf" || mext == ".glb" ? ".png" : IMAGE_FORMAT_EXTS[image_format]
	path = strings.concatenate({strings.trim_suffix(model_path, filepath.ext(model_path)), "_texture", ext}, context.temp_allocator)
	baked = true
	cpu :: proc(tex: rl.Texture2D) -> (b: Bake_Image, img: rl.Image) {
		img = rl.LoadImageFromTexture(tex)
		if img.data == nil do return
		if img.format != .UNCOMPRESSED_R8G8B8A8 do rl.ImageFormat(&img, .UNCOMPRESSED_R8G8B8A8)
		b = {int(img.width), int(img.height), ([^]u8)(img.data)[:img.width * img.height * 4]}
		return
	}
	charts := make([]Bake_Image, len(app.part_tex), context.temp_allocator)
	images := make([dynamic]rl.Image, context.temp_allocator)
	defer for img in images do rl.UnloadImage(img)
	for pt, i in app.part_tex { b, img := cpu(pt.tex); charts[i] = b; append(&images, img) }
	model: Bake_Image
	if app.has_user_tex { b, img := cpu(app.user_tex); model = b; append(&images, img) }
	size := min(app.params.resolution, 4096)
	rr := app.result
	_, used := chart_tiles(&rr)
	if len(used) <= 1 {
		px := bake_chart_textures(app.mesh, app.result, app.face_tex, charts, model, app.tiles, size, app.params.padding, context.temp_allocator)
		ok = save_png_rgba(path, px, size)
		return
	}
	// UDIM: one image per tile in use, <name>_texture.1001.png, .1002...; the
	// model's material names 1001 (pack.odin's udim_path).
	shifted := app.result
	shifted.uvs = make([][2]f32, len(app.result.uvs), context.temp_allocator)
	ok = true
	for t in used {
		for uv, i in app.result.uvs do shifted.uvs[i] = uv - {f32(t.x), f32(t.y)}
		px := bake_chart_textures(app.mesh, shifted, app.face_tex, charts, model, app.tiles, size, app.params.padding, context.temp_allocator)
		if !save_png_rgba(udim_path(path, tile_udim(t)), px, size) do ok = false
	}
	path = udim_path(path, 1001)
	return
}

texbake_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("chart textures baked")
	cube := make_test_cube(2)
	defer mesh_destroy(&cube)
	p := DEFAULT_UNWRAP
	p.resolution = 256
	r, err := unwrap(cube, p)
	defer unwrap_result_destroy(&r)
	if err != "" { check(failures, false, "unwrap: %s", err); return }
	// Chart of face 0: a red texture; the rest: none (transparent).
	face_tex := make([]i32, triangle_count(cube), context.temp_allocator)
	for &x, f in face_tex do x = r.face_chart[f] == r.face_chart[0] ? 0 : -1
	red := []u8{255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255}
	px := bake_chart_textures(cube, r, face_tex, {{2, 2, red}}, {}, 1, 256, 0, context.temp_allocator)
	// Centre of face 0 is red; a texel far from that chart (a face of another chart) is transparent.
	at :: proc(r: Unwrap_Result, t: int, px: []u8) -> [4]u8 {
		c := (r.uvs[r.uv_index[3 * t]] + r.uvs[r.uv_index[3 * t + 1]] + r.uvs[r.uv_index[3 * t + 2]]) / 3
		x, y := int(c.x * 256), int((1 - c.y) * 256)
		i := 4 * (y * 256 + x)
		return {px[i], px[i + 1], px[i + 2], px[i + 3]}
	}
	other := -1
	for ch, f in r.face_chart do if ch != r.face_chart[0] { other = f; break }
	a, b := at(r, 0, px), at(r, other, px)
	check(failures, a == {255, 0, 0, 255} && b[3] == 0, "the textured chart's texels carry its texture %v, another chart's are empty %v", a, b)
	// OBJ with the texture: an .mtl that names it.
	dir := os.temp_directory(context.temp_allocator) or_else "."
	obj, _ := filepath.join({dir, "ozone_bake.obj"}, context.temp_allocator)
	mtl, _ := filepath.join({dir, "ozone_bake.mtl"}, context.temp_allocator)
	defer { os.remove(obj); os.remove(mtl) }
	tex, _ := filepath.join({dir, "ozone_bake_texture.png"}, context.temp_allocator)
	saved := save_obj(obj, cube, r.uvs, r.uv_index, {texture = tex})
	data, rerr := os.read_entire_file(mtl, context.temp_allocator)
	check(failures, saved && rerr == nil && strings.contains(string(data), "map_Kd ozone_bake_texture.png"), "OBJ: material file names the baked texture")
}

save_png_rgba :: proc(path: string, px: []u8, size: int) -> bool {
	return save_image_rgba(path, px, size, size)
}
