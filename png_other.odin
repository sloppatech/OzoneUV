#+build !darwin
package ozone

// PNG through Odin's vendor:stb (stb_image_write). On macOS see png_darwin.odin.

import stbi "vendor:stb/image"

write_png_rgba :: proc(path: cstring, px: []u8, w, h: int) -> bool {
	return stbi.write_png(path, i32(w), i32(h), 4, raw_data(px), auto_cast (w * 4)) != 0
}
