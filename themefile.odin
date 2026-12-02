package ozone

// The GUI's colours and sizes from a theme file (docs/gui.md lists the keys).
// Where it is looked for: theme.ini next to the program, else theme.ini in
// the user's settings folder (the folder of gui.ini, guiprefs.odin). Without
// one, the built-in themes: Dark (themes/dark.ini) and Light (themes/light.ini,
// built into the program). A file starts from Dark, or from Light with
// "base = light"; it sets only the keys it names. Unknown keys are ignored;
// bad values are reported (the status line shows them) and keep the default.
//   key = value        # comment (also ";"); [sections] are ignored
// Colours: #RRGGBB, #RRGGBBAA, or "r g b" / "r g b a" (0..255).

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

Theme :: struct {
	background:    rl.Color, // window background
	panel:         rl.Color, // controls and the views' background
	panel_hover:   rl.Color, // control under the mouse, tooltips
	text:          rl.Color, // text, active choice fill
	text_bright:   rl.Color, // hover text, values
	border:        rl.Color, // borders, section titles
	text_dim:      rl.Color, // disabled text, hints
	line_dim:      rl.Color, // disabled borders, rules, UV grid
	text_on_text:  rl.Color, // text on an active (filled) choice
	seam:          rl.Color, // seams on the model, chart outlines in UV
	selection:     rl.Color, // the selected charts' outline
	painted:       rl.Color, // painted seams, Cut brush
	keep_brush:    rl.Color, // Keep brush cursor
	wire:          rl.Color, // wireframe
	uv_square:     rl.Color, // the 0..1 square's fill
	field_lines:   rl.Color, // Field view crosses
	checker_line:  rl.Color, // checker cell borders
	checker_saturation: f32,
	checker_dark:   f32, // brightness of the bottom row of cells (0..1)
	checker_bright: f32, // and of the top row
	chart_saturation: f32, // Charts view colours (golden-ratio hues)
	chart_value:      f32,
	stretch_squashed: rl.Color, // Stretch view: fully squashed (x 1/1.5)
	stretch_even:     rl.Color, //   within 2 %
	stretch_stretched: rl.Color, //  fully stretched (x 1.5)
	font_size:   f32, // UI text (px)
	small_size:  f32, // view titles, hints, notes
	row_height:  f32, // one settings line
	panel_width: f32, // the settings panel's default width
	font:        string, // a .ttf/.otf file; empty: Cascadia Mono, Consolas, else the pixel font
	panel_image: string, // a picture behind the settings panel (a path; relative: to the theme file); empty: none
	panel_image_dim: f32, // how much the panel's background colour covers it, 0..1 (text stays readable)
}

THEME_DARK :: Theme{
	background = {2, 4, 10, 255},
	panel = {7, 12, 22, 255},
	panel_hover = {18, 34, 60, 255},
	text = {100, 185, 255, 255},
	text_bright = {185, 225, 255, 255},
	border = {70, 140, 220, 255},
	text_dim = {95, 130, 180, 255},
	line_dim = {28, 52, 88, 255},
	text_on_text = {2, 4, 10, 255},
	seam = {255, 150, 40, 255},
	selection = {255, 220, 120, 255},
	painted = {255, 60, 200, 255},
	keep_brush = {90, 160, 255, 255},
	wire = {0, 0, 0, 255},
	uv_square = {2, 4, 10, 255},
	field_lines = {255, 235, 160, 255},
	checker_line = {20, 20, 20, 255},
	checker_saturation = 0.45,
	checker_dark = 0.45,
	checker_bright = 0.95,
	chart_saturation = 0.55,
	chart_value = 0.85,
	stretch_squashed = {25, 102, 255, 255},
	stretch_even = {255, 255, 255, 255},
	stretch_stretched = {255, 38, 25, 255},
	font_size = 18,
	small_size = 15,
	row_height = 27,
	panel_width = 410,
	panel_image_dim = 0.7,
}

THEME_DARK_INI :: #load("themes/dark.ini", string)
THEME_LIGHT_INI :: #load("themes/light.ini", string)

Theme_Choice :: enum i32 { Dark, Light, File }
THEME_NAMES := []string{"Dark", "Light", "File"}

@(private = "file")
Key_Kind :: enum { Color, Number, Text }

@(private = "file")
Theme_Key :: struct { name: string, kind: Key_Kind, offset: uintptr, lo, hi: f32 }

@(private = "file")
theme_keys := [?]Theme_Key{
	{"background", .Color, offset_of(Theme, background), 0, 0},
	{"panel", .Color, offset_of(Theme, panel), 0, 0},
	{"panel_hover", .Color, offset_of(Theme, panel_hover), 0, 0},
	{"text", .Color, offset_of(Theme, text), 0, 0},
	{"text_bright", .Color, offset_of(Theme, text_bright), 0, 0},
	{"border", .Color, offset_of(Theme, border), 0, 0},
	{"text_dim", .Color, offset_of(Theme, text_dim), 0, 0},
	{"line_dim", .Color, offset_of(Theme, line_dim), 0, 0},
	{"text_on_text", .Color, offset_of(Theme, text_on_text), 0, 0},
	{"seam", .Color, offset_of(Theme, seam), 0, 0},
	{"selection", .Color, offset_of(Theme, selection), 0, 0},
	{"painted", .Color, offset_of(Theme, painted), 0, 0},
	{"keep_brush", .Color, offset_of(Theme, keep_brush), 0, 0},
	{"wire", .Color, offset_of(Theme, wire), 0, 0},
	{"uv_square", .Color, offset_of(Theme, uv_square), 0, 0},
	{"field_lines", .Color, offset_of(Theme, field_lines), 0, 0},
	{"checker_line", .Color, offset_of(Theme, checker_line), 0, 0},
	{"checker_saturation", .Number, offset_of(Theme, checker_saturation), 0, 1},
	{"checker_dark", .Number, offset_of(Theme, checker_dark), 0, 1},
	{"checker_bright", .Number, offset_of(Theme, checker_bright), 0, 1},
	{"chart_saturation", .Number, offset_of(Theme, chart_saturation), 0, 1},
	{"chart_value", .Number, offset_of(Theme, chart_value), 0, 1},
	{"stretch_squashed", .Color, offset_of(Theme, stretch_squashed), 0, 0},
	{"stretch_even", .Color, offset_of(Theme, stretch_even), 0, 0},
	{"stretch_stretched", .Color, offset_of(Theme, stretch_stretched), 0, 0},
	{"font_size", .Number, offset_of(Theme, font_size), 10, 40},
	{"small_size", .Number, offset_of(Theme, small_size), 8, 40},
	{"row_height", .Number, offset_of(Theme, row_height), 16, 80},
	{"panel_width", .Number, offset_of(Theme, panel_width), 330, 1200},
	{"font", .Text, offset_of(Theme, font), 0, 0},
	{"panel_image", .Text, offset_of(Theme, panel_image), 0, 0},
	{"panel_image_dim", .Number, offset_of(Theme, panel_image_dim), 0, 1},
}

// A colour: #RRGGBB, #RRGGBBAA, or 3 or 4 numbers 0..255 (spaces or commas).
parse_theme_color :: proc(text: string) -> (c: rl.Color, ok: bool) {
	s := strings.trim_space(text)
	if strings.has_prefix(s, "#") {
		h := s[1:]
		if len(h) != 6 && len(h) != 8 do return
		v, vok := strconv.parse_u64_of_base(h, 16)
		if !vok do return
		if len(h) == 6 do v = v << 8 | 0xff
		return {u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)}, true
	}
	parts := strings.fields(strings.trim_space(strings.join(strings.split(s, ",", context.temp_allocator), " ", context.temp_allocator)), context.temp_allocator)
	if len(parts) != 3 && len(parts) != 4 do return
	out := [4]u8{0, 0, 0, 255}
	for p, i in parts {
		x, xok := strconv.parse_int(p, 10)
		if !xok || x < 0 || x > 255 do return
		out[i] = u8(x)
	}
	return {out[0], out[1], out[2], out[3]}, true
}

// Applies "key = value" lines over `t`. Returns the problems found, one per
// line ("" when none; temp-allocated). `source` names the file in them.
theme_parse :: proc(t: ^Theme, text: string, source: string) -> string {
	problems := make([dynamic]string, context.temp_allocator)
	text := text
	line_no := 0
	for raw in strings.split_lines_iterator(&text) {
		line_no += 1
		line := strip_theme_comment(raw)
		if line == "" || strings.has_prefix(line, "[") do continue
		eq := strings.index_byte(line, '=')
		if eq < 0 {
			append(&problems, fmt.tprintf("%s:%d: no '=' in \"%s\"", source, line_no, line))
			continue
		}
		key := strings.to_lower(strings.trim_space(line[:eq]), context.temp_allocator)
		value := strings.trim_space(line[eq + 1:])
		if len(value) >= 2 && value[0] == '"' && value[len(value) - 1] == '"' do value = value[1:len(value) - 1]
		if key == "base" {
			switch strings.to_lower(value, context.temp_allocator) {
			case "dark": font := t.font; t^ = THEME_DARK; t.font = font
			case "light": _ = theme_parse(t, THEME_LIGHT_INI, "light.ini")
			case: append(&problems, fmt.tprintf("%s:%d: base must be dark or light, not \"%s\"", source, line_no, value))
			}
			continue
		}
		found := false
		for k in theme_keys do if k.name == key {
			found = true
			ptr := rawptr(uintptr(t) + k.offset)
			switch k.kind {
			case .Color:
				c, ok := parse_theme_color(value)
				if ok do (^rl.Color)(ptr)^ = c
				else do append(&problems, fmt.tprintf("%s:%d: %s: \"%s\" is not a colour (#RRGGBB or r g b)", source, line_no, key, value))
			case .Number:
				x, ok := strconv.parse_f32(value)
				if ok && x >= k.lo && x <= k.hi do (^f32)(ptr)^ = x
				else do append(&problems, fmt.tprintf("%s:%d: %s: \"%s\" is not a number from %g to %g", source, line_no, key, value, k.lo, k.hi))
			case .Text:
				(^string)(ptr)^ = value // temp-allocated; theme_set clones it
			}
		}
		_ = found // unknown keys are ignored (newer or older versions' keys)
	}
	return strings.join(problems[:], "; ", context.temp_allocator)
}

// A line without its comment: from ";" or "#", except the "#" of a colour
// value right after "=" (a comment after the value needs a space before it).
@(private = "file")
strip_theme_comment :: proc(line: string) -> string {
	line := line
	if i := strings.index_byte(line, ';'); i >= 0 do line = line[:i]
	eq := strings.index_byte(line, '=')
	start := 0
	if eq >= 0 {
		start = eq + 1
		for start < len(line) && (line[start] == ' ' || line[start] == '\t') do start += 1
		if start < len(line) && line[start] == '#' do start += 1 // the colour's own "#"
	}
	if i := strings.index_byte(line[start:], '#'); i >= 0 do line = line[:start + i]
	return strings.trim_space(line)
}

// A theme file picked in the Theme menu (one of theme_files, or loaded from
// anywhere); "" = theme.ini as found by theme_ini_path. Owned; remembered in gui.ini.
theme_path: string
// The theme files in the themes folders (next to the program and in the
// settings folder), found when the Theme menu opens. Owned.
theme_files: [dynamic]string

// theme.ini next to the program, else in the settings folder. "" when none.
theme_ini_path :: proc(allocator := context.temp_allocator) -> string {
	if p, _ := filepath.join({exe_dir(), "theme.ini"}, allocator); os.exists(p) do return p
	if dir, err := os.user_config_dir(context.temp_allocator); err == nil && dir != "" {
		if p, _ := filepath.join({dir, "OzoneUV", "theme.ini"}, allocator); os.exists(p) do return p
	}
	return ""
}

// The theme file in use: the one picked, else theme.ini. "" when none.
theme_file_path :: proc(allocator := context.temp_allocator) -> string {
	if theme_path != "" && os.exists(theme_path) do return theme_path
	return theme_ini_path(allocator)
}

// The folder for the user's theme files: themes/ in the settings folder.
theme_user_dir :: proc(allocator := context.temp_allocator) -> string {
	dir, err := os.user_config_dir(allocator)
	if err != nil || dir == "" do return ""
	p, _ := filepath.join({dir, "OzoneUV", "themes"}, allocator)
	return p
}

// Finds the .ini files in themes/ next to the program and in the settings
// folder (dark.ini and light.ini are built in and left out).
theme_scan :: proc() {
	for f in theme_files do delete(f)
	clear(&theme_files)
	dirs: [2]string
	dirs[0], _ = filepath.join({exe_dir(), "themes"}, context.temp_allocator)
	dirs[1] = theme_user_dir()
	for dir in dirs {
		if dir == "" || !os.exists(dir) do continue
		files, err := os.read_all_directory_by_path(dir, context.temp_allocator)
		if err != nil do continue
		for f in files {
			name := strings.to_lower(f.name, context.temp_allocator)
			if !strings.has_suffix(name, ".ini") || name == "dark.ini" || name == "light.ini" do continue
			append(&theme_files, strings.clone(f.fullpath))
		}
	}
}

// Theme > Open themes folder: makes the user's themes folder with an example
// to copy (my_theme.ini, the Dark theme with every key) and opens it.
theme_open_folder :: proc() -> string {
	dir := theme_user_dir()
	if dir == "" do return ""
	_ = os.make_directory_all(dir)
	example, _ := filepath.join({dir, "my_theme.ini"}, context.temp_allocator)
	has_ini := false
	if files, err := os.read_all_directory_by_path(dir, context.temp_allocator); err == nil {
		for f in files do if strings.has_suffix(strings.to_lower(f.name, context.temp_allocator), ".ini") do has_ini = true
	}
	if !has_ini do _ = os.write_entire_file(example, transmute([]u8)string(THEME_DARK_INI))
	open_in_file_manager(dir)
	return dir
}

// The theme for a choice: built-in Dark or Light, or the theme file (Dark if
// there is none). `problems`: what was wrong in the file ("" if nothing).
theme_for :: proc(choice: Theme_Choice) -> (t: Theme, problems: string) {
	t = THEME_DARK
	switch choice {
	case .Dark:
	case .Light: _ = theme_parse(&t, THEME_LIGHT_INI, "light.ini")
	case .File:
		path := theme_file_path()
		if path == "" do return t, "no theme file found (theme.ini next to the program or in the settings folder, or Theme > Load theme file)"
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil do return t, fmt.tprintf("cannot read %s", path)
		problems = theme_parse(&t, string(data), filepath.base(path))
		// A picture named relative to the theme file.
		if t.panel_image != "" && !filepath.is_abs(t.panel_image) do t.panel_image, _ = filepath.join({filepath.dir(path), t.panel_image}, context.temp_allocator)
	}
	return
}

// Charts view colour of chart i with the theme's saturation and brightness.
theme_chart_color :: proc(i: i32) -> [4]u8 {
	h := math.mod(f32(i) * 0.618034, 1)
	return hsv_to_rgb(h, theme.chart_saturation, theme.chart_value)
}

// Stretch view colour (h: log2 of the stretch): even up to 2 % off, the
// squashed or stretched colour at a factor of 1.5.
theme_heat_color :: proc(h: f32) -> [4]u8 {
	DEAD :: 0.0286 // log2(1.02)
	FULL :: 0.585 // log2(1.5)
	t := clamp((abs(h) - DEAD) / (FULL - DEAD), 0, 1)
	a := theme.stretch_even
	b := h >= 0 ? theme.stretch_stretched : theme.stretch_squashed
	out: [4]u8
	for k in 0 ..< 4 do out[k] = u8(math.round(f32(a[k]) + (f32(b[k]) - f32(a[k])) * t))
	return out
}

// Sets the theme for `choice`; returns what was wrong in a theme file ("" if nothing).
theme_choose :: proc(choice: Theme_Choice) -> string {
	t, problems := theme_for(choice)
	theme_choice = choice
	theme_set(t)
	return problems
}

// The theme at start: the stored choice (prefs: 0 = none stored, else
// choice + 1), else the theme file if there is one, else Dark.
theme_startup_choice :: proc(stored: f32) -> Theme_Choice {
	if stored >= 1 && stored <= 3 do return Theme_Choice(i32(stored) - 1)
	return theme_file_path() != "" ? .File : .Dark
}

theme_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("theme files")
	t := THEME_DARK
	problems := theme_parse(&t, THEME_DARK_INI, "dark.ini")
	check(failures, problems == "" && t == THEME_DARK, "themes/dark.ini is the built-in theme (%s)", problems)
	l := THEME_DARK
	problems = theme_parse(&l, THEME_LIGHT_INI, "light.ini")
	check(failures, problems == "" && l != THEME_DARK && l.text == {0x14, 0x46, 0x8c, 255}, "themes/light.ini reads without problems (%s)", problems)
	b := THEME_DARK
	problems = theme_parse(&b, "[x]\nbase = light\nunknown_key = 3\nseam = #12345678 # c\ntext = 1 2 3\nborder = nope\nfont_size = 99\nrow_height = 30 ; c\n", "test.ini")
	ok := b.seam == {0x12, 0x34, 0x56, 0x78} && b.text == {1, 2, 3, 255} && b.border == l.border && b.font_size == l.font_size && b.row_height == 30 && b.panel == l.panel
	check(failures, ok && strings.count(problems, "; ") == 1 && strings.contains(problems, "border") && strings.contains(problems, "font_size"), "a theme: base, colours, unknown key ignored, two bad values reported (%s)", problems)
}

// A theme file was found at start (the Theme choice offers "File" then).
theme_file_found: bool

// The GUI's theme at start. Autotests: Dark, or OZONE_THEME=light|file.
// Returns what was wrong in a theme file ("" if nothing).
gui_theme_start :: proc(autotest: bool) -> string {
	choice := Theme_Choice.Dark
	if autotest {
		switch os.get_env("OZONE_THEME", context.temp_allocator) {
		case "light": choice = .Light
		case "file": choice = .File
		}
	} else {
		prefs, _ := gui_prefs_load()
		if prefs.theme_file != "" do theme_path = strings.clone(prefs.theme_file)
		if prefs.background != "" do panel_bg_set(prefs.background)
		choice = theme_startup_choice(prefs.theme)
	}
	theme_file_found = theme_file_path() != ""
	// The language first: the theme's font is loaded with its letters.
	lang_scan()
	prefs, _ := gui_prefs_load()
	lang := autotest ? os.get_env("OZONE_LANG", context.temp_allocator) : prefs.language
	lang_problem := lang_set(lang)
	problems := theme_choose(choice)
	pane_panel_w = theme.panel_width
	if lang_problem != "" do return problems == "" ? lang_problem : strings.concatenate({problems, "; ", lang_problem}, context.temp_allocator)
	return problems
}

// Switches the theme (the View menu). "File" is offered when a theme file
// was found at start.
theme_switch :: proc(app: ^App, choice: Theme_Choice) {
	rlgl.DrawRenderBatchActive() // text drawn so far still uses the old font
	problems := theme_choose(choice)
	rl.UnloadTexture(app.checker)
	app.checker = make_checker()
	build_gpu(app)
	if problems != "" do set_status(app, "Theme: %s", problems)
	else if choice == .File do set_status(app, "Theme: %s", filepath.base(theme_file_path()))
	else do set_status(app, "Theme: %s", tr(THEME_NAMES[choice]))
}

// Switches the interface language (the Language menu): "" = English, else a
// code of `langs` (lang.odin).
lang_switch :: proc(app: ^App, code: string) {
	rlgl.DrawRenderBatchActive() // text drawn so far still uses the old font
	problem := lang_set(code)
	theme_apply() // the font, with the language's letters
	if problem != "" do set_status(app, "Language: %s", problem)
	else do set_status(app, "Language: %s", lang_name())
}

// Theme menu: use a theme file ("" = theme.ini), reloaded also when already in use.
theme_use_file :: proc(app: ^App, path: string) {
	p := strings.clone(path) // path may be theme_path itself
	delete(theme_path)
	theme_path = p
	theme_switch(app, .File)
}
