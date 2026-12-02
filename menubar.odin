package ozone

// The menu bar at the top of the window: File, Theme, Language, Layout. A click on a
// title opens its menu; while one is open, moving over another title opens
// that one. A click on an item runs it, a click elsewhere or Esc closes the
// menu. While the mouse is over the bar or an open menu, the panel and the
// views below don't see it (ui_mouse_blocked), and while a menu is open the
// keyboard shortcuts wait.
//
// menu_frame runs at the start of a frame (input, actions); menu_draw near
// its end, over everything but the tooltips.

import "core:math"
import "core:os"
import "core:path/filepath"
import rl "vendor:raylib"

@(private = "file")
Menu_Action :: enum { None, Open, Save, Save_As, Quit, Theme, Theme_File, Theme_Load, Theme_Folder, Panel_Image, Panel_Image_None, Language, Add_Language, Mirror, Pane_Move, Pane_Reset, Pane_Arrows }

@(private = "file")
Menu_Item :: struct {
	label, shortcut: string, // English (translated when drawn)
	action:          Menu_Action,
	arg:             int,
	enabled, checked, radio: bool,
	check:           bool, // an on / off item (a tick when checked)
	separator:       bool, // a line, not an item
	raw:             bool, // the label is a name of its own (a language), not translated
}

@(private = "file")
Menu :: struct { title: string, items: []Menu_Item }

@(private = "file") menu_open := -1 // the menu shown, -1: none
@(private = "file") menu_holds_mouse: bool // a click the menu took: the mouse stays its until the button is released
menu_quit: bool // File > Quit was chosen

// The bar's height.
menu_bar_h :: proc() -> f32 { return math.round(FONT_SIZE + 12) }

@(private = "file")
menus :: proc(app: ^App) -> []Menu {
	file := make([dynamic]Menu_Item, context.temp_allocator)
	append(&file,
		Menu_Item{label = "Open...", shortcut = "Ctrl+O", action = .Open, enabled = true},
		Menu_Item{label = "Save", shortcut = "Ctrl+S", action = .Save, enabled = app.has_result},
		Menu_Item{label = "Save as...", action = .Save_As, enabled = app.has_result},
		Menu_Item{separator = true},
		Menu_Item{label = "Quit", action = .Quit, enabled = true})
	themes := make([dynamic]Menu_Item, context.temp_allocator)
	// Dark, Light, theme.ini if there is one, then the theme files of the
	// themes folders (and one loaded from elsewhere), by name.
	append(&themes,
		Menu_Item{label = "Dark", action = .Theme, arg = int(Theme_Choice.Dark), enabled = true, radio = true, checked = theme_choice == .Dark},
		Menu_Item{label = "Light", action = .Theme, arg = int(Theme_Choice.Light), enabled = true, radio = true, checked = theme_choice == .Light})
	file_on := theme_choice == .File
	if theme_ini_path() != "" do append(&themes, Menu_Item{label = "File (theme.ini)", action = .Theme_File, arg = -1, enabled = true, radio = true, checked = file_on && theme_path == ""})
	listed := false
	for f, i in theme_files {
		append(&themes, Menu_Item{label = filepath.stem(f), action = .Theme_File, arg = i, enabled = true, radio = true, checked = file_on && theme_path == f, raw = true})
		if f == theme_path do listed = true
	}
	if theme_path != "" && !listed && os.exists(theme_path) do append(&themes, Menu_Item{label = filepath.stem(theme_path), action = .Theme_File, arg = -2, enabled = true, radio = true, checked = file_on, raw = true})
	append(&themes,
		Menu_Item{separator = true},
		Menu_Item{label = "Load theme file...", action = .Theme_Load, enabled = true},
		Menu_Item{label = "Open themes folder", action = .Theme_Folder, enabled = true},
		Menu_Item{separator = true},
		Menu_Item{label = "Panel background image...", action = .Panel_Image, enabled = true},
		Menu_Item{label = "No background image", action = .Panel_Image_None, enabled = panel_bg_user != "", check = true, checked = panel_bg_path() == ""})
	languages := make([dynamic]Menu_Item, context.temp_allocator)
	append(&languages, Menu_Item{label = "English", action = .Language, arg = 0, enabled = true, radio = true, checked = lang_code == "", raw = true})
	for l, i in langs do append(&languages, Menu_Item{label = l.name, action = .Language, arg = i + 1, enabled = true, radio = true, checked = lang_code == l.code, raw = true})
	append(&languages, Menu_Item{separator = true}, Menu_Item{label = "Add a language...", action = .Add_Language, enabled = true})
	// Layout: mirroring (for anyone; automatic for right-to-left languages) and the panes' order (panes.odin).
	layout := make([dynamic]Menu_Item, context.temp_allocator)
	MIRROR_LABELS := [Mirror_Mode]string{.Auto = "Mirror layout: automatic (by language)", .Off = "Left to right", .On = "Right to left (mirrored)"}
	for mm in Mirror_Mode do append(&layout, Menu_Item{label = MIRROR_LABELS[mm], action = .Mirror, arg = int(mm), enabled = true, radio = true, checked = mirror_mode == mm})
	append(&layout, Menu_Item{separator = true})
	MOVE_LABELS := [Pane][2]string{.Panel = {"Move settings panel left", "Move settings panel right"}, .Model = {"Move model view left", "Move model view right"}, .UV = {"Move UV view left", "Move UV view right"}}
	shown := shown_panes()
	for p in Pane do for side in 0 ..< 2 {
		at_end := side == 0 ? shown[0] == p : shown[2] == p
		append(&layout, Menu_Item{label = MOVE_LABELS[p][side], action = .Pane_Move, arg = 2 * int(p) + side, enabled = !at_end})
	}
	append(&layout, Menu_Item{label = "Default pane order", action = .Pane_Reset, enabled = pane_order != DEFAULT_PANES})
	append(&layout, Menu_Item{separator = true}, Menu_Item{label = "Hide movement arrows", action = .Pane_Arrows, enabled = true, check = true, checked = pane_arrows_hidden})
	out := make([]Menu, 4, context.temp_allocator)
	out[0] = {title = "File", items = file[:]}
	out[1] = {title = "Theme", items = themes[:]}
	out[2] = {title = "Language", items = languages[:]}
	out[3] = {title = "Layout", items = layout[:]}
	return out
}

@(private = "file")
item_label :: proc(it: Menu_Item) -> string { return it.raw ? it.label : tr(it.label) }

@(private = "file")
title_rects :: proc(ms: []Menu) -> []rl.Rectangle {
	out := make([]rl.Rectangle, len(ms), context.temp_allocator)
	x: f32 = 6
	for m, i in ms {
		w := text_width(tr(m.title)) + 20
		out[i] = window_mirror({x, 0, w, menu_bar_h()}) // from the right in a right-to-left language
		x += w
	}
	return out
}

SEPARATOR_H :: 9

// The open menu's box and each item's line in it.
@(private = "file")
dropdown :: proc(ms: []Menu, titles: []rl.Rectangle, i: int) -> (box: rl.Rectangle, rows: []rl.Rectangle) {
	w: f32 = 200
	for it in ms[i].items do if !it.separator do w = max(w, 34 + text_width(item_label(it)) + (it.shortcut != "" ? 30 + text_width(it.shortcut) : 0) + 16)
	rows = make([]rl.Rectangle, len(ms[i].items), context.temp_allocator)
	y := menu_bar_h() + 4
	for it, k in ms[i].items {
		h := it.separator ? SEPARATOR_H : ROW_H
		bx := ui_rtl ? titles[i].x + titles[i].width - w : titles[i].x // under its title, aligned to the reading side
		rows[k] = {bx + 1, y, w - 2, h}
		y += h
	}
	box = {ui_rtl ? titles[i].x + titles[i].width - w : titles[i].x, menu_bar_h(), w, y - menu_bar_h() + 4}
	return
}

// Start of a frame: opens / closes menus and runs the chosen item. busy:
// a menu was open or opened this frame (the keyboard shortcuts wait).
menu_frame :: proc(app: ^App) -> (busy: bool) {
	// raygui buttons fire on release: a click the menu took stays blocked until then.
	if menu_holds_mouse && !rl.IsMouseButtonDown(.LEFT) && !rl.IsMouseButtonReleased(.LEFT) do menu_holds_mouse = false
	ui_mouse_blocked = menu_holds_mouse
	ms := menus(app)
	titles := title_rects(ms)
	m := rl.GetMousePosition()
	pressed := rl.IsMouseButtonPressed(.LEFT)
	busy = menu_open >= 0
	if pressed && (menu_open >= 0 || (m.y >= 0 && m.y < menu_bar_h())) do menu_holds_mouse = true // on the bar, or anywhere while a menu is open
	if m.y >= 0 && m.y < menu_bar_h() do ui_mouse_blocked = true
	for r, i in titles {
		if !rl.CheckCollisionPointRec(m, r) do continue
		if pressed {
			menu_open = menu_open == i ? -1 : i
			if menu_open == 2 do lang_scan() // the Language menu: files added meanwhile show up
			if menu_open == 1 do theme_scan() // the Theme menu: theme files added meanwhile show up
		}
		else if menu_open >= 0 do menu_open = i // moving along the bar while a menu is open
	}
	if menu_open < 0 {
		return busy || (pressed && ui_mouse_blocked)
	}
	busy = true
	box, rows := dropdown(ms, titles, menu_open)
	over := rl.CheckCollisionPointRec(m, box)
	if over do ui_mouse_blocked = true
	if rl.IsKeyPressed(.ESCAPE) { menu_open = -1; return }
	if !pressed do return
	if !over {
		on_title := false
		for r in titles do if rl.CheckCollisionPointRec(m, r) do on_title = true
		if !on_title { menu_open = -1; ui_mouse_blocked = true } // this click only closes the menu
		return
	}
	for it, k in ms[menu_open].items {
		if it.separator || !it.enabled || !rl.CheckCollisionPointRec(m, rows[k]) do continue
		menu_open = -1
		switch it.action {
		case .None:
		case .Open: gui_open(app)
		case .Save: save_output(app, default_out_path(app.mesh_path))
		case .Save_As: gui_save_as(app)
		case .Quit: menu_quit = true
		case .Theme: if Theme_Choice(it.arg) != theme_choice do theme_switch(app, Theme_Choice(it.arg))
		case .Theme_File:
			path := ""
			if it.arg >= 0 do path = theme_files[it.arg]
			else if it.arg == -2 do path = theme_path
			theme_use_file(app, path)
		case .Theme_Load:
			if path, ok := pick_file_dialog("Theme files", {"ini"}, "Load a theme file (.ini; docs/gui.md lists the keys)"); ok {
				theme_use_file(app, path)
				delete(path)
			} else if why := dialog_unavailable(); why != "" do set_status(app, "%s", why)
		case .Theme_Folder:
			if dir := theme_open_folder(); dir != "" do set_status(app, "Themes folder: %s. Each .ini there shows in the Theme menu; my_theme.ini is the Dark theme with every key, to copy and change.", dir)
			else do set_status(app, "Couldn't make the themes folder in the settings folder.")
		case .Panel_Image:
			if path, ok := pick_file_dialog("Images", {"png", "jpg", "jpeg", "bmp", "tga"}, "A picture for behind the settings panel"); ok {
				panel_bg_set(path)
				set_status(app, "Panel background: %s (a theme's panel_image_dim sets how faint it is)", path)
				delete(path)
			} else if why := dialog_unavailable(); why != "" do set_status(app, "%s", why)
		case .Panel_Image_None: panel_bg_set("")
		case .Language:
			code := it.arg == 0 ? "" : langs[it.arg - 1].code
			if code != lang_code do lang_switch(app, code)
		case .Mirror: mirror_mode = Mirror_Mode(it.arg); ui_mirror_update()
		case .Pane_Move: pane_move(Pane(it.arg / 2), it.arg % 2 == 0 ? -1 : 1)
		case .Pane_Reset: pane_order = DEFAULT_PANES
		case .Pane_Arrows: pane_arrows_hidden = !pane_arrows_hidden
		case .Add_Language:
			if path := lang_add_starter(); path != "" do set_status(app, "A new language: %s is opened. Rename it to <code>.po (pt_BR.po...), fill in its name and translations; it then shows in this menu. docs/translating.md has the details.", path)
			else do set_status(app, "Couldn't make a language file in the settings folder.")
		}
		break
	}
	return
}

menu_draw :: proc(app: ^App) {
	ms := menus(app)
	titles := title_rects(ms)
	sw := f32(rl.GetScreenWidth())
	h := menu_bar_h()
	m := rl.GetMousePosition()
	rl.DrawRectangleRec({0, 0, sw, h}, PANEL)
	rl.DrawRectangleRec({0, h - 1, sw, 1}, ACCENT_DARK)
	for mn, i in ms {
		r := titles[i]
		hot := menu_open == i || (menu_open < 0 && rl.CheckCollisionPointRec(m, r))
		if menu_open == i do rl.DrawRectangleRec(r, ACCENT)
		else if hot do rl.DrawRectangleRec(r, PANEL_HOVER)
		draw_text_centred(tr(mn.title), r.x + r.width / 2, r.y + h / 2, FONT_SIZE, menu_open == i ? theme.text_on_text : hot ? ACCENT_BRIGHT : ACCENT)
	}
	if menu_open < 0 do return
	box, rows := dropdown(ms, titles, menu_open)
	rl.DrawRectangleRec({box.x + 4, box.y + 4, box.width, box.height}, {0, 0, 0, 90}) // shadow
	rl.DrawRectangleRec(box, PANEL)
	rl.DrawRectangleLinesEx(box, 1, ACCENT_MID)
	for it, k in ms[menu_open].items {
		r := rows[k]
		if it.separator {
			rl.DrawRectangleRec({r.x + 8, r.y + SEPARATOR_H / 2, r.width - 16, 1}, ACCENT_DARK)
			continue
		}
		hot := it.enabled && rl.CheckCollisionPointRec(m, r)
		if hot do rl.DrawRectangleRec(r, PANEL_HOVER)
		color := !it.enabled ? ACCENT_DIM : hot ? ACCENT_BRIGHT : ACCENT
		cy := r.y + r.height / 2
		if it.check {
			dx := ui_rtl ? r.x + r.width - 16 : r.x + 16
			rl.DrawRectangleLinesEx({dx - 5, cy - 5, 10, 10}, 1, it.enabled ? ACCENT_MID : ACCENT_DARK)
			if it.checked do rl.DrawRectangleRec({dx - 3, cy - 3, 6, 6}, color)
		}
		if it.radio {
			dx := ui_rtl ? r.x + r.width - 16 : r.x + 16
			rl.DrawCircleLinesV({dx, cy}, 5, it.enabled ? ACCENT_MID : ACCENT_DARK)
			if it.checked do rl.DrawCircleV({dx, cy}, 3, color)
		}
		// Mirrored in a right-to-left language: the mark and the label on the right, the shortcut on the left.
		label := item_label(it)
		draw_text(label, ui_rtl ? r.x + r.width - 30 - text_width(label) : r.x + 30, cy - FONT_SIZE / 2, FONT_SIZE, color)
		if it.shortcut != "" do draw_text(it.shortcut, ui_rtl ? r.x + 12 : r.x + r.width - 12 - text_width(it.shortcut), cy - FONT_SIZE / 2, FONT_SIZE, ACCENT_DIM)
	}
}

// Autotests: show menu i open (-1: none).
menu_show :: proc(i: int) { menu_open = i }
