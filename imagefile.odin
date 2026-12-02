package ozone

// The images OzoneUV writes (UV layouts, baked chart textures) as PNG (8 bit),
// TIFF (16 bit per channel, RGBA, uncompressed) or OpenEXR (half float, RGBA,
// uncompressed scanlines, linear colour). The format follows the file's
// extension; Image_Format picks the extension for the GUI's Save (FILE:
// Images) and the command line (--image-format). Studios' publish checks often
// want 16-bit TIFF or EXR instead of PNG. Both writers are our own, after the
// TIFF 6.0 specification and OpenEXR's file layout document.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import stbi "vendor:stb/image"

Image_Format :: enum i32 { PNG, TIFF16, EXR }
IMAGE_FORMAT_NAMES := []string{"PNG", "TIFF 16", "EXR"}
IMAGE_FORMAT_EXTS := [Image_Format]string{.PNG = ".png", .TIFF16 = ".tif", .EXR = ".exr"}

image_format: Image_Format // the format of the images Save writes (GUI and command line)

// Writes RGBA8 pixels (rows top to bottom) in the format of the path's extension.
save_image_rgba :: proc(path: string, px: []u8, w, h: int) -> bool {
	ext := strings.to_lower(path[strings.last_index_byte(path, '.') + 1:], context.temp_allocator)
	switch ext {
	case "tif", "tiff": return write_tiff16(path, px, w, h)
	case "exr": return write_exr(path, px, w, h)
	}
	return stbi.write_png(strings.clone_to_cstring(path, context.temp_allocator), i32(w), i32(h), 4, raw_data(px), auto_cast (w * 4)) != 0
}

@(private = "file")
put_u16 :: proc(b: ^[dynamic]u8, v: u16) { append(b, u8(v), u8(v >> 8)) }
@(private = "file")
put_u32 :: proc(b: ^[dynamic]u8, v: u32) { append(b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)) }
@(private = "file")
put_u64 :: proc(b: ^[dynamic]u8, v: u64) { put_u32(b, u32(v)); put_u32(b, u32(v >> 32)) }
@(private = "file")
put_f32 :: proc(b: ^[dynamic]u8, v: f32) { put_u32(b, transmute(u32)v) }
@(private = "file")
put_str :: proc(b: ^[dynamic]u8, s: string) { append(b, ..transmute([]u8)s); append(b, 0) }

// TIFF, little endian: header, the pixels in one strip, then the directory.
write_tiff16 :: proc(path: string, px: []u8, w, h: int) -> bool {
	b := make([dynamic]u8, 0, 8 + w * h * 8 + 256, context.temp_allocator)
	append(&b, 'I', 'I')
	put_u16(&b, 42)
	data_off := 8
	data_len := w * h * 8
	put_u32(&b, u32(data_off + data_len)) // the directory comes after the pixels
	for i in 0 ..< w * h * 4 do put_u16(&b, u16(px[i]) * 257) // 8 bit -> 16 bit: 255 -> 65535
	// The directory: 11 entries in tag order, then the BitsPerSample values.
	ifd := len(b)
	n_entries :: 11
	extra := ifd + 2 + n_entries * 12 + 4
	entry :: proc(b: ^[dynamic]u8, tag, typ: u16, count, value: u32) {
		put_u16(b, tag); put_u16(b, typ); put_u32(b, count)
		if typ == 3 && count == 1 { put_u16(b, u16(value)); put_u16(b, 0) } else do put_u32(b, value)
	}
	SHORT :: 3
	LONG :: 4
	put_u16(&b, n_entries)
	entry(&b, 256, LONG, 1, u32(w)) // ImageWidth
	entry(&b, 257, LONG, 1, u32(h)) // ImageLength
	entry(&b, 258, SHORT, 4, u32(extra)) // BitsPerSample: 16, 16, 16, 16 (at `extra`)
	entry(&b, 259, SHORT, 1, 1) // Compression: none
	entry(&b, 262, SHORT, 1, 2) // PhotometricInterpretation: RGB
	entry(&b, 273, LONG, 1, u32(data_off)) // StripOffsets
	entry(&b, 277, SHORT, 1, 4) // SamplesPerPixel
	entry(&b, 278, LONG, 1, u32(h)) // RowsPerStrip: all
	entry(&b, 279, LONG, 1, u32(data_len)) // StripByteCounts
	entry(&b, 284, SHORT, 1, 1) // PlanarConfiguration: interleaved
	entry(&b, 338, SHORT, 1, 2) // ExtraSamples: unassociated alpha
	put_u32(&b, 0) // no next directory
	for _ in 0 ..< 4 do put_u16(&b, 16)
	return os.write_entire_file(path, b[:]) == nil
}

// f32 -> IEEE half (round to nearest even; overflow to infinity).
f32_to_half :: proc(f: f32) -> u16 {
	x := transmute(u32)f
	sign := u16((x >> 16) & 0x8000)
	e := i32((x >> 23) & 0xff) - 127 + 15
	m := x & 0x7fffff
	if (x & 0x7fffffff) > 0x7f800000 do return sign | 0x7e00 // NaN
	if e >= 31 do return sign | 0x7c00
	if e <= 0 {
		if e < -10 do return sign
		m |= 0x800000
		shift := u32(14 - e)
		half := u16(m >> shift)
		rest := m & ((1 << shift) - 1)
		mid := u32(1) << (shift - 1)
		if rest > mid || (rest == mid && half & 1 == 1) do half += 1
		return sign | half
	}
	half := sign | u16(e << 10) | u16(m >> 13)
	rest := m & 0x1fff
	if rest > 0x1000 || (rest == 0x1000 && half & 1 == 1) do half += 1 // may carry into the exponent: still right
	return half
}

@(private = "file")
srgb_to_linear :: proc(v: u8) -> f32 {
	c := f32(v) / 255
	return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4)
}

// OpenEXR, single part, scanlines, no compression, half RGBA (linear colour,
// straight alpha as the PNG has it).
write_exr :: proc(path: string, px: []u8, w, h: int) -> bool {
	b := make([dynamic]u8, 0, 400 + h * 8 + h * (8 + w * 8), context.temp_allocator)
	put_u32(&b, 20000630) // magic 76 2f 31 01
	put_u32(&b, 2) // version 2, single-part scanline
	attr :: proc(b: ^[dynamic]u8, name, typ: string, size: int) { put_str(b, name); put_str(b, typ); put_u32(b, u32(size)) }
	// channels: A, B, G, R (alphabetical), each HALF, sampling 1 1.
	attr(&b, "channels", "chlist", 4 * (2 + 16) + 1)
	for ch in ([]string{"A", "B", "G", "R"}) {
		put_str(&b, ch)
		put_u32(&b, 1) // HALF
		append(&b, 0, 0, 0, 0) // pLinear, reserved
		put_u32(&b, 1); put_u32(&b, 1)
	}
	append(&b, 0)
	attr(&b, "compression", "compression", 1); append(&b, 0) // NO_COMPRESSION
	box :: proc(b: ^[dynamic]u8, w, h: int) { put_u32(b, 0); put_u32(b, 0); put_u32(b, u32(w - 1)); put_u32(b, u32(h - 1)) }
	attr(&b, "dataWindow", "box2i", 16); box(&b, w, h)
	attr(&b, "displayWindow", "box2i", 16); box(&b, w, h)
	attr(&b, "lineOrder", "lineOrder", 1); append(&b, 0) // INCREASING_Y
	attr(&b, "pixelAspectRatio", "float", 4); put_f32(&b, 1)
	attr(&b, "screenWindowCenter", "v2f", 8); put_f32(&b, 0); put_f32(&b, 0)
	attr(&b, "screenWindowWidth", "float", 4); put_f32(&b, 1)
	append(&b, 0) // end of header
	// Line offset table, then one block per scanline: y, size, A row, B row, G row, R row.
	table := len(b)
	for _ in 0 ..< h do put_u64(&b, 0)
	row_bytes := w * 4 * 2
	lut: [256]u16
	for v in 0 ..< 256 do lut[v] = f32_to_half(srgb_to_linear(u8(v)))
	for y in 0 ..< h {
		off := u64(len(b))
		for k in 0 ..< 8 do b[table + 8 * y + k] = u8(off >> (8 * uint(k)))
		put_u32(&b, u32(y))
		put_u32(&b, u32(row_bytes))
		row := px[y * w * 4:]
		for x in 0 ..< w do put_u16(&b, f32_to_half(f32(row[4 * x + 3]) / 255)) // A: linear already
		for c := 2; c >= 0; c -= 1 do for x in 0 ..< w do put_u16(&b, lut[row[4 * x + c]]) // B, G, R
	}
	return os.write_entire_file(path, b[:]) == nil
}

imagefile_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("image files")
	check(failures, f32_to_half(1) == 0x3c00 && f32_to_half(0.5) == 0x3800 && f32_to_half(-2) == 0xc000 && f32_to_half(0) == 0 && f32_to_half(65504) == 0x7bff && f32_to_half(1e6) == 0x7c00 && f32_to_half(5.960464e-8) == 1,
		"half floats: 1, 0.5, -2, 0, 65504, overflow, smallest subnormal")
	px := []u8{255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 255, 255, 255, 255} // 2 x 2
	dir := os.temp_directory(context.temp_allocator) or_else "."
	tif := strings.concatenate({dir, "/ozone_img_test.tif"}, context.temp_allocator)
	exr := strings.concatenate({dir, "/ozone_img_test.exr"}, context.temp_allocator)
	defer { os.remove(tif); os.remove(exr) }
	ok1 := save_image_rgba(tif, px, 2, 2)
	ok2 := save_image_rgba(exr, px, 2, 2)
	t, _ := os.read_entire_file(tif, context.temp_allocator)
	e, _ := os.read_entire_file(exr, context.temp_allocator)
	// TIFF: the first pixel's red is 65535, the second pixel's alpha 128 * 257.
	tok := ok1 && len(t) > 40 && t[0] == 'I' && t[2] == 42 && t[8] == 0xff && t[9] == 0xff && u16(t[8 + 14]) | u16(t[8 + 15]) << 8 == 128 * 257
	eok := ok2 && len(e) > 300 && e[0] == 0x76 && e[1] == 0x2f && e[2] == 0x31 && e[3] == 0x01 && strings.contains(string(e[:300]), "dataWindow")
	check(failures, tok && eok, "16-bit TIFF and half-float EXR written (%d and %d bytes)", len(t), len(e))
}
