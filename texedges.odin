package ozone

// Colour edges of the model's own texture, as a guide for seams.
//
// Seams placed where the colour changes anyway (skin against cloth, hair
// against face, paint against metal) are hidden by that change. The model's
// base colour texture is read with the file's own UVs; its colour edges are
// found with Canny's detector, and each mesh edge gets a strength in 0..1:
// how much of it runs along a colour edge. The cutter lowers the seam cost
// there (cut.odin), the same way it does for creases and hidden places.
//
//   - Gradient of a colour image: Di Zenzo's structure tensor (S. Di Zenzo,
//     "A Note on the Gradient of a Multi-Image", Computer Vision, Graphics,
//     and Image Processing 33, 1986): the direction and size of the largest
//     change over all three channels together.
//   - Edges: J. Canny, "A Computational Approach to Edge Detection", IEEE
//     PAMI 8(6), 1986: Gaussian smoothing, gradient, thinning by non-maximum
//     suppression, and hysteresis with a high:low threshold ratio of 2.5
//     (Canny recommends 2:1 to 3:1).
//   - Edges between different materials always count as colour edges.
//
// See docs/decisions.md for the choices that are ours (thresholds, sampling).

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:c"

when ODIN_OS == .Windows {
	foreign import image_lib "lib/ozone_image.lib"
} else {
	foreign import image_lib "lib/ozone_image.a" // built by build_deps.sh
}

@(default_calling_convention = "c")
foreign image_lib {
	ozone_image_load :: proc(data: [^]u8, len: c.int, w, h: ^c.int) -> [^]u8 ---
	ozone_image_free :: proc(pixels: rawptr) ---
	ozone_image_error :: proc() -> cstring ---
}

// A base colour image, RGBA8, row 0 at the top (v = 1).
Material_Image :: struct {
	w, h: int,
	rgba: []u8,
}

material_image_destroy :: proc(img: ^Material_Image) {
	delete(img.rgba)
	img^ = {}
}

// Decodes PNG, JPEG (also progressive), BMP, TGA, GIF, PSD, HDR or PNM bytes
// (stb_image, our own copy: native/ozone_image.c). An empty image if it can't.
image_from_bytes :: proc(bytes: []byte) -> (img: Material_Image) {
	if len(bytes) == 0 do return
	x, y: c.int
	px := ozone_image_load(raw_data(bytes), c.int(len(bytes)), &x, &y)
	if px == nil || x <= 0 || y <= 0 {
		if os.get_env("OZONE_TEXDEBUG", context.temp_allocator) != "" do fmt.printfln("image: cannot decode (%s)", ozone_image_error())
		return
	}
	defer ozone_image_free(px)
	img.w, img.h = int(x), int(y)
	img.rgba = make([]u8, img.w * img.h * 4)
	copy(img.rgba, px[:img.w * img.h * 4])
	return
}

image_from_file :: proc(path: string) -> Material_Image {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return {}
	defer delete(data)
	return image_from_bytes(data)
}

// A texture a model file names, found the way artists move files around: as
// written (absolute or relative to the model), by its name next to the
// model, or in a "textures" folder there. Accepts file:// URIs and %20.
image_near_model :: proc(model_path, name: string) -> Material_Image {
	n := name
	n = strings.trim_prefix(n, "file:///")
	n = strings.trim_prefix(n, "file://")
	n, _ = strings.replace_all(n, "%20", " ", context.temp_allocator)
	n, _ = strings.replace_all(n, "\\", "/", context.temp_allocator)
	if n == "" do return {}
	dir := filepath.dir(model_path)
	base := filepath.base(n)
	tries := [4]string{
		n,
		filepath.join({dir, n}, context.temp_allocator) or_else "",
		filepath.join({dir, base}, context.temp_allocator) or_else "",
		filepath.join({dir, "textures", base}, context.temp_allocator) or_else "",
	}
	for t in tries do if t != "" && os.exists(t) {
		if img := image_from_file(t); img.w > 0 do return img
	}
	return {}
}

// Canny edges of an image (true = edge pixel). Images over 2048 pixels are
// halved first (colour edges don't need more, and it keeps memory down).
@(private = "file")
canny :: proc(src: Material_Image) -> (edges: []bool, w, h: int) {
	// Down to at most 2048 on the longer side (box filter).
	img := src
	owned := false
	for max(img.w, img.h) > 2048 {
		nw, nh := max(img.w / 2, 1), max(img.h / 2, 1)
		small := Material_Image{w = nw, h = nh, rgba = make([]u8, nw * nh * 4)}
		for y in 0 ..< nh do for x in 0 ..< nw do for k in 0 ..< 4 {
			s := 0
			for dy in 0 ..< 2 do for dx in 0 ..< 2 {
				xx, yy := min(2 * x + dx, img.w - 1), min(2 * y + dy, img.h - 1)
				s += int(img.rgba[(yy * img.w + xx) * 4 + k])
			}
			small.rgba[(y * nw + x) * 4 + k] = u8(s / 4)
		}
		if owned do delete(img.rgba)
		img, owned = small, true
	}
	defer if owned do delete(img.rgba)
	w, h = img.w, img.h
	n := w * h

	// Gaussian smoothing (sigma 1.4, a common choice for Canny), per channel,
	// separable; the texture repeats at its borders.
	SIGMA :: 1.4
	R :: 4
	kern: [2 * R + 1]f32
	ksum: f32
	for i in -R ..= R { kern[i + R] = math.exp(-f32(i * i) / (2 * SIGMA * SIGMA)); ksum += kern[i + R] }
	for &k in kern do k /= ksum
	chan := make([][3]f32, n, context.temp_allocator)
	tmp := make([][3]f32, n, context.temp_allocator)
	for i in 0 ..< n do for k in 0 ..< 3 do chan[i][k] = f32(img.rgba[i * 4 + k]) / 255
	wrap :: #force_inline proc(a, n: int) -> int { return ((a % n) + n) % n }
	for y in 0 ..< h do for x in 0 ..< w {
		s: [3]f32
		for i in -R ..= R do s += chan[y * w + wrap(x + i, w)] * kern[i + R]
		tmp[y * w + x] = s
	}
	for y in 0 ..< h do for x in 0 ..< w {
		s: [3]f32
		for i in -R ..= R do s += tmp[wrap(y + i, h) * w + x] * kern[i + R]
		chan[y * w + x] = s
	}

	// Di Zenzo gradient: Sobel per channel, summed into the structure tensor;
	// its largest eigenvalue gives the size, its eigenvector the direction.
	mag := make([]f32, n, context.temp_allocator)
	dir := make([]u8, n, context.temp_allocator) // 0: horizontal gradient, 1: 45°, 2: vertical, 3: 135°
	for y in 0 ..< h do for x in 0 ..< w {
		at :: #force_inline proc(chan: [][3]f32, w, h, x, y: int) -> [3]f32 { return chan[wrap(y, h) * w + wrap(x, w)] }
		gx := (at(chan, w, h, x + 1, y - 1) + 2 * at(chan, w, h, x + 1, y) + at(chan, w, h, x + 1, y + 1)) - (at(chan, w, h, x - 1, y - 1) + 2 * at(chan, w, h, x - 1, y) + at(chan, w, h, x - 1, y + 1))
		gy := (at(chan, w, h, x - 1, y + 1) + 2 * at(chan, w, h, x, y + 1) + at(chan, w, h, x + 1, y + 1)) - (at(chan, w, h, x - 1, y - 1) + 2 * at(chan, w, h, x, y - 1) + at(chan, w, h, x + 1, y - 1))
		gxx := gx.r * gx.r + gx.g * gx.g + gx.b * gx.b
		gyy := gy.r * gy.r + gy.g * gy.g + gy.b * gy.b
		gxy := gx.r * gy.r + gx.g * gy.g + gx.b * gy.b
		lmax := 0.5 * (gxx + gyy + math.sqrt((gxx - gyy) * (gxx - gyy) + 4 * gxy * gxy))
		mag[y * w + x] = math.sqrt(max(lmax, 0))
		theta := 0.5 * math.atan2(2 * gxy, gxx - gyy) // gradient direction
		deg := math.to_degrees(theta)
		if deg < 0 do deg += 180
		d: u8 = 0
		if deg >= 22.5 && deg < 67.5 do d = 1
		else if deg >= 67.5 && deg < 112.5 do d = 2
		else if deg >= 112.5 && deg < 157.5 do d = 3
		dir[y * w + x] = d
	}

	// Thin edges: keep a pixel only where it is a maximum across the edge.
	thin := make([]f32, n, context.temp_allocator)
	offs := [4][2]int{{1, 0}, {1, 1}, {0, 1}, {-1, 1}}
	for y in 0 ..< h do for x in 0 ..< w {
		m := mag[y * w + x]
		if m <= 0 do continue
		o := offs[dir[y * w + x]]
		a := mag[wrap(y + o.y, h) * w + wrap(x + o.x, w)]
		b := mag[wrap(y - o.y, h) * w + wrap(x - o.x, w)]
		if m >= a && m >= b do thin[y * w + x] = m
	}

	// Hysteresis. High threshold: the 85th percentile of the thinned
	// magnitudes, but at least a clear colour step (0.25 in 0..1 per channel
	// across the Sobel stencil); low = high / 2.5.
	vals := make([dynamic]f32, context.temp_allocator)
	for v in thin do if v > 0 do append(&vals, v)
	edges = make([]bool, n)
	if len(vals) == 0 do return
	slice.sort(vals[:])
	high := max(vals[int(f32(len(vals) - 1) * 0.85)], 0.25)
	low := high / 2.5
	stack := make([dynamic]int, context.temp_allocator)
	for v, i in thin do if v >= high && !edges[i] {
		edges[i] = true
		append(&stack, i)
		for len(stack) > 0 {
			j := pop(&stack)
			jx, jy := j % w, j / w
			for dy in -1 ..= 1 do for dx in -1 ..= 1 {
				k := wrap(jy + dy, h) * w + wrap(jx + dx, w)
				if !edges[k] && thin[k] >= low { edges[k] = true; append(&stack, k) }
			}
		}
	}
	return
}

// Per corner: how much of its edge runs along a colour edge of the face's
// texture (0..1), sampled along the edge in the file's own UVs (the texture
// repeats). Edges between two materials get 1. nil when the mesh has no
// texture or no UVs of its own.
texture_edge_strength :: proc(m: Mesh) -> []f32 {
	if len(m.uvs) != len(m.indices) || len(m.images) == 0 || len(m.face_material) != triangle_count(m) do return nil
	Edge_Map :: struct { e: []bool, w, h: int }
	maps := make([]Edge_Map, len(m.images), context.temp_allocator)
	any := false
	for img, i in m.images {
		if img.w == 0 do continue
		e, w, h := canny(img)
		maps[i] = {e, w, h}
		any = true
	}
	defer for mp in maps do delete(mp.e)
	if !any do return nil

	nc := len(m.indices)
	strength := make([]f32, nc)
	for c in 0 ..< nc {
		f := c / 3
		mat := m.face_material[f]
		if mat < 0 || int(mat) >= len(maps) || maps[mat].w == 0 do continue
		mp := maps[mat]
		a, b := m.uvs[c], m.uvs[c - c % 3 + (c + 1) % 3]
		// Pixel coordinates (row 0 at v = 1), repeating.
		pa := [2]f32{a.x * f32(mp.w), (1 - a.y) * f32(mp.h)}
		pb := [2]f32{b.x * f32(mp.w), (1 - b.y) * f32(mp.h)}
		length := max(abs(pb.x - pa.x), abs(pb.y - pa.y))
		samples := clamp(int(length), 2, 256)
		hits: f32
		for s in 0 ..< samples {
			t := (f32(s) + 0.5) / f32(samples)
			p := pa + (pb - pa) * t
			x := ((int(math.floor(p.x)) % mp.w) + mp.w) % mp.w
			y := ((int(math.floor(p.y)) % mp.h) + mp.h) % mp.h
			// On an edge pixel: 1; next to one: 0.5 (edges are thin, and the
			// mesh edge that lies exactly on the colour edge should win).
			hit: f32 = mp.e[y * mp.w + x] ? 1 : 0
			for dy in -1 ..= 1 do for dx in -1 ..= 1 {
				xx, yy := (x + dx + mp.w) % mp.w, (y + dy + mp.h) % mp.h
				if mp.e[yy * mp.w + xx] do hit = max(hit, 0.5)
			}
			hits += hit
		}
		strength[c] = hits / f32(samples)
	}
	// Both sides of an edge get the stronger value; material borders get 1.
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		s := max(strength[c], strength[o])
		if m.face_material[c / 3] != m.face_material[o / 3] do s = 1
		strength[c], strength[o] = s, s
	}
	return strength
}

// The material of an OBJ "usemtl" name, added if new.
@(private = "package")
obj_material :: proc(names: ^map[string]i32, m: ^Mesh, name: string) -> i32 {
	if id, found := names[name]; found do return id
	id := i32(len(names))
	names[strings.clone(name)] = id
	append(&m.images, Material_Image{})
	append(&m.material_names, strings.clone(name))
	return id
}

// Whether any material of the mesh has a base colour texture to follow.
mesh_has_texture :: proc(m: Mesh) -> bool {
	if len(m.uvs) != len(m.indices) || len(m.face_material) != triangle_count(m) do return false
	for img in m.images do if img.w > 0 do return true
	return false
}
