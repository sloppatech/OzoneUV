package ozone

// The UV layout as an image: every chart filled in its own colour, its
// outline drawn on top. Useful as a guide when painting by hand, and as a
// quick visual check in the CLI.

import "core:math"
import "core:strings"
import stbi "vendor:stb/image"

// A distinct, not too saturated colour per chart (golden-ratio hue steps).
chart_color :: proc(i: i32) -> [4]u8 {
	h := math.mod(f32(i) * 0.618034, 1)
	return hsv_to_rgb(h, 0.55, 0.85)
}

hsv_to_rgb :: proc(h, s, v: f32) -> [4]u8 {
	k := [3]f32{5, 3, 1}
	rgb: [3]f32
	for i in 0 ..< 3 {
		x := math.mod(k[i] + h * 6, 6)
		rgb[i] = v - v * s * max(0, min(x, 4 - x, 1))
	}
	return {u8(rgb[0] * 255), u8(rgb[1] * 255), u8(rgb[2] * 255), 255}
}

// Heat colour: blue (compressed) - white (ideal) - red (stretched); h is log2,
// white up to 2% off, full colour at a factor of 1.5.
heat_color :: proc(h: f32) -> [4]u8 {
	DEAD :: 0.0286 // log2(1.02)
	FULL :: 0.585 // log2(1.5)
	t := clamp((abs(h) - DEAD) / (FULL - DEAD), 0, 1)
	if h >= 0 do return {255, u8(255 * (1 - t * 0.85)), u8(255 * (1 - t * 0.9)), 255}
	return {u8(255 * (1 - t * 0.9)), u8(255 * (1 - t * 0.6)), 255, 255}
}

// Pixels of the layout, size x size, RGBA, row 0 at the top (v = 1).
render_layout :: proc(m: Mesh, r: Unwrap_Result, size: int, allocator := context.allocator) -> []u8 {
	px := make([]u8, size * size * 4, allocator)
	for i in 0 ..< size * size do px[4 * i + 3] = 255 // opaque black background
	s := f32(size)
	to_px :: proc(uv: [2]f32, s: f32) -> [2]f32 { return {uv.x * s, (1 - uv.y) * s} }

	for t in 0 ..< triangle_count(m) {
		a := to_px(r.uvs[r.uv_index[3 * t]], s)
		b := to_px(r.uvs[r.uv_index[3 * t + 1]], s)
		c := to_px(r.uvs[r.uv_index[3 * t + 2]], s)
		col := chart_color(r.face_chart[t])
		fill_triangle(px, size, a, b, c, col)
	}
	// Outlines: edges that only one triangle of the atlas uses.
	count := make(map[[2]u32]int, context.temp_allocator)
	for t in 0 ..< triangle_count(m) do for k in 0 ..< 3 {
		e := [2]u32{r.uv_index[3 * t + k], r.uv_index[3 * t + (k + 1) % 3]}
		if e[0] > e[1] do e[0], e[1] = e[1], e[0]
		count[e] += 1
	}
	for e, n in count do if n == 1 {
		draw_line(px, size, to_px(r.uvs[e[0]], s), to_px(r.uvs[e[1]], s), {255, 176, 0, 255})
	}
	return px
}

save_layout_png :: proc(m: Mesh, r: Unwrap_Result, size: int, path: string) -> bool {
	px := render_layout(m, r, size, context.temp_allocator)
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	return stbi.write_png(cpath, i32(size), i32(size), 4, raw_data(px), i32(size * 4)) != 0
}

@(private = "file")
fill_triangle :: proc(px: []u8, size: int, a, b, c: [2]f32, col: [4]u8) {
	x0 := max(int(math.floor(min(a.x, b.x, c.x))), 0)
	x1 := min(int(math.ceil(max(a.x, b.x, c.x))), size - 1)
	y0 := max(int(math.floor(min(a.y, b.y, c.y))), 0)
	y1 := min(int(math.ceil(max(a.y, b.y, c.y))), size - 1)
	area := edge_fn(a, b, c)
	if area == 0 do return
	for y in y0 ..= y1 do for x in x0 ..= x1 {
		p := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
		w0, w1, w2 := edge_fn(b, c, p), edge_fn(c, a, p), edge_fn(a, b, p)
		inside := area > 0 ? (w0 >= 0 && w1 >= 0 && w2 >= 0) : (w0 <= 0 && w1 <= 0 && w2 <= 0)
		if !inside do continue
		i := 4 * (y * size + x)
		px[i], px[i + 1], px[i + 2], px[i + 3] = col[0], col[1], col[2], col[3]
	}
}

@(private = "file")
edge_fn :: proc(a, b, p: [2]f32) -> f32 { return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }

@(private = "file")
draw_line :: proc(px: []u8, size: int, a, b: [2]f32, col: [4]u8) {
	steps := int(max(abs(b.x - a.x), abs(b.y - a.y))) + 1
	for i in 0 ..= steps {
		t := f32(i) / f32(steps)
		x, y := int(a.x + (b.x - a.x) * t), int(a.y + (b.y - a.y) * t)
		if x < 0 || y < 0 || x >= size || y >= size do continue
		j := 4 * (y * size + x)
		px[j], px[j + 1], px[j + 2], px[j + 3] = col[0], col[1], col[2], col[3]
	}
}
