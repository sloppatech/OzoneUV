#+build darwin
package ozone

// PNG on macOS: Odin's macOS raylib library already contains stb_image_write,
// so linking vendor:stb/image as well fails with duplicate symbols. raylib's
// ExportImage uses that same encoder.

import rl "vendor:raylib"

write_png_rgba :: proc(path: cstring, px: []u8, w, h: int) -> bool {
	img := rl.Image{data = raw_data(px), width = i32(w), height = i32(h), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
	rl.SetTraceLogLevel(.WARNING) // no "image exported" line on the command line
	return bool(rl.ExportImage(img, path))
}
