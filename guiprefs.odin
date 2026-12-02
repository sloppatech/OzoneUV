package ozone

// The GUI's layout between sessions: window size, the settings panel's width
// and the split between the model and UV views, in the user's settings folder
// (%LOCALAPPDATA%\OzoneUV\gui.ini on Windows, $XDG_CONFIG_HOME or ~/.config on
// Linux, ~/Library/Application Support on macOS), the Theme choice and the language. Plain
// "key value" lines.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

Gui_Prefs :: struct {
	window:  [2]f32, // 0: not stored
	panel_w: f32,
	split:   f32,
	theme:   f32, // the Theme choice + 1 (themefile.odin); 0: not stored
	language: string, // the language's code (lang.odin); "" = English. Temp-allocated when loaded
	mirror:  f32, // Layout > Mirror layout + 1 (panes.odin); 0: not stored
	panes:   [3]f32, // the panes' order (Pane values + 1); 0: not stored
	arrows:  f32, // the views' ← → buttons: 1 shown, 2 hidden (Layout > Hide movement arrows); 0: not stored
	auto_unwrap: f32, // FILE: Auto unwrap: 1 on, 2 off; 0: not stored
	images: f32, // FILE: Images: the format + 1 (imagefile.odin); 0: not stored
	theme_file: string, // Theme menu: the theme file picked ("" = theme.ini). Temp-allocated when loaded
	background: string, // Theme menu: the settings panel's background picture ("" = the theme's). Temp-allocated when loaded
}

@(private = "file")
prefs_path :: proc(allocator := context.temp_allocator) -> string {
	dir, err := os.user_config_dir(allocator)
	if err != nil || dir == "" do return ""
	p, _ := filepath.join({dir, "OzoneUV", "gui.ini"}, allocator)
	return p
}

gui_prefs_load :: proc() -> (p: Gui_Prefs, ok: bool) {
	path := prefs_path()
	if path == "" do return
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.fields(line, context.temp_allocator)
		if len(f) < 2 do continue
		if f[0] == "language" { p.language = f[1]; continue }
		// Paths: the rest of the line (they may hold spaces).
		if f[0] == "theme_file" { p.theme_file = strings.trim_space(strings.trim_space(line)[len(f[0]):]); continue }
		if f[0] == "background" { p.background = strings.trim_space(strings.trim_space(line)[len(f[0]):]); continue }
		v := make([]f32, len(f) - 1, context.temp_allocator)
		bad := false
		for s, i in f[1:] { x, xok := strconv.parse_f32(s); if !xok do bad = true; v[i] = x }
		if bad do continue // a line this version can't read
		switch f[0] {
		case "window": if len(v) >= 2 do p.window = {v[0], v[1]}
		case "panel_width": p.panel_w = v[0]
		case "split": p.split = v[0]
		case "theme": p.theme = v[0]
		case "mirror": p.mirror = v[0]
		case "panes": if len(v) >= 3 do p.panes = {v[0], v[1], v[2]}
		case "arrows": p.arrows = v[0]
		case "auto_unwrap": p.auto_unwrap = v[0]
		case "images": p.images = v[0]
		}
	}
	return p, true
}

gui_prefs_save :: proc(p: Gui_Prefs) {
	path := prefs_path()
	if path == "" do return
	_ = os.make_directory_all(filepath.dir(path))
	text := fmt.tprintf("window %.0f %.0f\npanel_width %.1f\nsplit %.4f\ntheme %.0f\nlanguage %s\nmirror %.0f\npanes %.0f %.0f %.0f\narrows %.0f\nauto_unwrap %.0f\nimages %.0f\ntheme_file %s\nbackground %s\n",
		p.window.x, p.window.y, p.panel_w, p.split, p.theme, p.language == "" ? "en" : p.language, p.mirror, p.panes[0], p.panes[1], p.panes[2], p.arrows, p.auto_unwrap, p.images, p.theme_file, p.background)
	_ = os.write_entire_file(path, transmute([]u8)text)
}
