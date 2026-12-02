package ozone

// A picture behind the settings panel: picked in the Theme menu (remembered
// in gui.ini), else the theme's panel_image. It fills the panel (cropped, not
// stretched) under the theme's background colour at panel_image_dim, so the
// controls stay readable.

import "core:strings"
import rl "vendor:raylib"

panel_bg_user: string // Theme > Panel background image...; "" = the theme's. Owned

@(private = "file") bg_tex: rl.Texture2D
@(private = "file") bg_loaded: string // the path bg_tex was loaded from (owned); "" = none
@(private = "file") bg_failed: string // a path that couldn't be loaded (not tried again every frame)

panel_bg_path :: proc() -> string { return panel_bg_user != "" ? panel_bg_user : theme.panel_image }

panel_bg_set :: proc(path: string) {
	delete(panel_bg_user)
	panel_bg_user = strings.clone(path)
}

// Draws the picture in `area` (inside the panel's scissor). False when the
// picture can't be loaded (the status line says so once).
panel_bg_draw :: proc(app: ^App, area: rl.Rectangle) {
	path := panel_bg_path()
	if path != bg_loaded {
		if bg_tex.id != 0 do rl.UnloadTexture(bg_tex)
		bg_tex = {}
		delete(bg_loaded)
		bg_loaded = strings.clone(path)
		if path != "" && path != bg_failed {
			// Our own stb_image (texedges.odin): JPG too (raylib's loader has no JPG).
			img := image_from_file(path)
			if img.w > 0 do bg_tex = rl.LoadTextureFromImage(rl.Image{raw_data(img.rgba), i32(img.w), i32(img.h), 1, .UNCOMPRESSED_R8G8B8A8})
			material_image_destroy(&img)
			if bg_tex.id == 0 {
				delete(bg_failed)
				bg_failed = strings.clone(path)
				set_status(app, "Can't load the panel background image %s", path)
			} else do rl.SetTextureFilter(bg_tex, .BILINEAR)
		}
	}
	if bg_tex.id == 0 do return
	// Cover: scaled to fill the area, centred, the overflow cropped.
	tw, th := f32(bg_tex.width), f32(bg_tex.height)
	s := max(area.width / tw, area.height / th)
	sw, sh := area.width / s, area.height / s
	src := rl.Rectangle{(tw - sw) / 2, (th - sh) / 2, sw, sh}
	rl.DrawTexturePro(bg_tex, src, area, {}, 0, rl.WHITE)
	c := BLACK
	c.a = u8(clamp(theme.panel_image_dim, 0, 1) * 255)
	rl.DrawRectangleRec(area, c)
}
