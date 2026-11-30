package ozone

// Blue on near-black (the complement of tileit's amber) and a tiny auto-layout
// for the toolbar. Contrast first, checked against WCAG: text is bright blue
// on near-black (9.7:1), the active choice is inverted (black on blue,
// 9.9:1), values and borders stay above 4.5:1, and disabled controls stay
// readable (5:1) instead of fading to grey. Seams keep a warm orange, which
// stands out against the blue interface.

import "core:math"
import "core:strings"
import rl "vendor:raylib"

// Palette: the current theme's colours (themefile.odin; the built-in Dark
// values, contrast on BLACK, in brackets). Set by theme_set.
ACCENT        := THEME_DARK.text        // main text, active fill (9.7:1)
ACCENT_BRIGHT := THEME_DARK.text_bright // hover text (14.9:1)
ACCENT_MID    := THEME_DARK.border      // borders, values (5.9:1)
ACCENT_DIM    := THEME_DARK.text_dim    // disabled text, faint outlines (5.2:1)
ACCENT_DARK   := THEME_DARK.line_dim    // disabled borders, faint lines
PANEL         := THEME_DARK.panel       // control and pane background
PANEL_HOVER   := THEME_DARK.panel_hover
BLACK         := THEME_DARK.background  // window background (near-black navy)
SEAM          := THEME_DARK.seam        // seams and chart outlines (9.4:1)
WHITE        :: rl.Color{255, 255, 255, 255}

FONT_SIZE  := THEME_DARK.font_size
ROW_H      := THEME_DARK.row_height
SMALL_SIZE := THEME_DARK.small_size // view titles, hints, notes

// The whole current theme (the colours above are copies of its fields).
theme := THEME_DARK
theme_choice: Theme_Choice

ui_font: rl.Font
ui_font_loaded: bool
@(private = "file") font_loaded_size: f32
@(private = "file") font_loaded_name: string

@(private = "file")
col :: proc(c: rl.Color) -> i32 { return i32(rl.ColorToInt(c)) }

// Makes `t` the current theme (copies its colours and sizes, reloads the
// font if its file or size changed, sets raygui's style).
theme_set :: proc(t: Theme) {
	font := strings.clone(t.font)
	delete(theme.font)
	theme = t
	theme.font = font
	ACCENT, ACCENT_BRIGHT, ACCENT_MID, ACCENT_DIM, ACCENT_DARK = t.text, t.text_bright, t.border, t.text_dim, t.line_dim
	PANEL, PANEL_HOVER, BLACK, SEAM = t.panel, t.panel_hover, t.background, t.seam
	FONT_SIZE, ROW_H, SMALL_SIZE = t.font_size, t.row_height, t.small_size
	ROW_STEP = ROW_H + 2
	theme_apply()
}

theme_apply :: proc() {
	// A crisp monospace system font if there is one (or the theme's); the
	// built-in pixel font otherwise. ASCII plus the few symbols the status line uses.
	if !ui_font_loaded || font_loaded_size != FONT_SIZE || font_loaded_name != theme.font {
		if ui_font_loaded do rl.UnloadFont(ui_font)
		ui_font_loaded = false
		delete(font_loaded_name)
		font_loaded_name = strings.clone(theme.font)
		font_loaded_size = FONT_SIZE
		codepoints: [dynamic]rune
		defer delete(codepoints)
		for r in rune(32) ..= 126 do append(&codepoints, r)
		append(&codepoints, '°', '×', '…', '→', '–') // ° × … → –
		names := make([dynamic]string, context.temp_allocator)
		if theme.font != "" do append(&names, theme.font)
		when ODIN_OS == .Windows {
			append(&names, "C:/Windows/Fonts/CascadiaMono.ttf", "C:/Windows/Fonts/consolab.ttf", "C:/Windows/Fonts/consola.ttf")
		} else when ODIN_OS == .Darwin {
			append(&names, "/System/Library/Fonts/Supplemental/Andale Mono.ttf", "/System/Library/Fonts/Supplemental/Courier New Bold.ttf")
		} else {
			append(&names, "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
				"/usr/share/fonts/dejavu-sans-mono-fonts/DejaVuSansMono.ttf", "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf")
		}
		for name in names {
			if !rl.FileExists(strings.clone_to_cstring(name, context.temp_allocator)) do continue
			f := rl.LoadFontEx(strings.clone_to_cstring(name, context.temp_allocator), i32(FONT_SIZE * 2), raw_data(codepoints), i32(len(codepoints)))
			if f.glyphCount > 0 {
				ui_font = f
				ui_font_loaded = true
				rl.SetTextureFilter(ui_font.texture, .BILINEAR)
				break
			}
		}
		if !ui_font_loaded do ui_font = rl.GetFontDefault()
		rl.GuiSetFont(ui_font)
	}

	S :: proc(p: rl.GuiControlProperty, v: i32) { rl.GuiSetStyle(.DEFAULT, i32(p), v) }
	D :: proc(p: rl.GuiDefaultProperty, v: i32) { rl.GuiSetStyle(.DEFAULT, i32(p), v) }
	S(.BORDER_COLOR_NORMAL, col(ACCENT_MID))
	S(.BASE_COLOR_NORMAL, col(PANEL))
	S(.TEXT_COLOR_NORMAL, col(ACCENT))
	S(.BORDER_COLOR_FOCUSED, col(ACCENT_BRIGHT))
	S(.BASE_COLOR_FOCUSED, col(PANEL_HOVER))
	S(.TEXT_COLOR_FOCUSED, col(ACCENT_BRIGHT))
	S(.BORDER_COLOR_PRESSED, col(ACCENT))
	S(.BASE_COLOR_PRESSED, col(ACCENT))
	S(.TEXT_COLOR_PRESSED, col(theme.text_on_text))
	S(.BORDER_COLOR_DISABLED, col(ACCENT_DARK))
	S(.BASE_COLOR_DISABLED, col(BLACK))
	S(.TEXT_COLOR_DISABLED, col(ACCENT_DIM))
	S(.BORDER_WIDTH, 1)
	D(.TEXT_SIZE, i32(FONT_SIZE))
	D(.TEXT_SPACING, 0)
	D(.LINE_COLOR, col(ACCENT_MID))
	D(.BACKGROUND_COLOR, col(BLACK))
	// Slider: a solid amber bar on black reads better than a thin handle.
	rl.GuiSetStyle(.SLIDER, i32(rl.GuiSliderProperty.SLIDER_WIDTH), 12)
	rl.GuiSetStyle(.TOGGLE, i32(rl.GuiToggleProperty.GROUP_PADDING), 3)
	rl.GuiSetStyle(.CHECKBOX, i32(rl.GuiCheckBoxProperty.CHECK_PADDING), 3)
}

theme_unload :: proc() {
	if ui_font_loaded do rl.UnloadFont(ui_font)
}

// ---------------------------------------------------------------------------
// Text

text_width :: proc(text: string, size: f32 = FONT_SIZE) -> f32 {
	return rl.MeasureTextEx(ui_font, strings.clone_to_cstring(text, context.temp_allocator), size, 0).x
}

draw_text :: proc(text: string, x, y: f32, size: f32 = FONT_SIZE, color := ACCENT) {
	rl.DrawTextEx(ui_font, strings.clone_to_cstring(text, context.temp_allocator), {x, y}, size, 0, color)
}

draw_text_centred :: proc(text: string, cx, cy: f32, size: f32 = FONT_SIZE, color := ACCENT) {
	w := text_width(text, size)
	draw_text(text, cx - w / 2, cy - size / 2, size, color)
}

// ---------------------------------------------------------------------------
// Settings panel: one labelled line per setting, grouped in sections, with
// a tooltip on every control. A control that doesn't fit the rest of its
// line wraps to the next one (indented to the control column), or to a full
// line of its own if it is wider than the control column.

Panel :: struct {
	x0, w: f32, // left edge and width
	col:   f32, // where controls start (labels to the left of it)
	x, y:  f32, // cursor
	used:  bool, // something is on the current line
}

ROW_STEP := THEME_DARK.row_height + 2
GAP :: f32(10) // between controls on a line

panel_begin :: proc(x, y, w: f32, label_w: f32 = -1) -> Panel {
	label_w := label_w < 0 ? math.round(124 * FONT_SIZE / 18) : label_w // default: the label column grows with the font
	return {x0 = x, w = w, col = x + label_w, x = x, y = y}
}

panel_newline :: proc(p: ^Panel) {
	if p.used do p.y += ROW_STEP
	p.x = p.x0
	p.used = false
}

// A section heading with a rule.
panel_section :: proc(p: ^Panel, title: string) {
	panel_newline(p)
	if p.y > 0 do p.y += 2
	draw_text(title, p.x0, p.y + 1, SMALL_SIZE, ACCENT_MID)
	tw := text_width(title, SMALL_SIZE)
	rl.DrawRectangleRec({p.x0 + tw + 10, p.y + math.round(SMALL_SIZE * 0.6), p.w - tw - 10, 1}, ACCENT_DARK)
	p.y += SMALL_SIZE + 5
}

// A setting's name in the label column; the controls for it follow.
panel_field :: proc(p: ^Panel, label: string, tip: string, enabled := true) {
	panel_newline(p)
	ly := p.y + (ROW_H - FONT_SIZE) / 2
	draw_text(label, p.x0, ly, FONT_SIZE, enabled ? ACCENT : ACCENT_DIM)
	ui_tip({p.x0, p.y, p.col - p.x0 - 6, ROW_H}, tip, enabled)
	p.x = p.col
	p.used = true
}

// Room for a control `w` wide: on this line, else the next (control column),
// else a full line.
@(private = "file")
panel_place :: proc(p: ^Panel, w: f32) -> rl.Rectangle {
	right := p.x0 + p.w
	if p.used && p.x + w > right + 0.5 {
		p.y += ROW_STEP
		p.x = p.col
		if p.x + w > right + 0.5 do p.x = p.x0
	} else if !p.used && p.x + w > right + 0.5 {
		p.x = p.x0
	}
	p.used = true
	r := rl.Rectangle{p.x, p.y, w, ROW_H}
	p.x += w + GAP
	return r
}

panel_button :: proc(p: ^Panel, label: string, tip: string, enabled := true, w: f32 = 0) -> bool {
	bw := w > 0 ? w : text_width(label) + 28
	r := panel_place(p, bw)
	if !enabled do rl.GuiDisable()
	hit := rl.GuiButton(r, strings.clone_to_cstring(label, context.temp_allocator))
	rl.GuiEnable()
	ui_tip(r, tip, enabled)
	return hit && enabled
}

// Exclusive choice, each option as wide as its label; returns true when the
// selection changed. `tips`: one per option (or nil).
panel_choice :: proc(p: ^Panel, labels: []string, active: ^i32, tips: []string = nil, enabled := true) -> bool {
	PAD :: 16
	total: f32 = -3
	for l in labels do total += text_width(l) + PAD + 3
	right := p.x0 + p.w
	// The whole group on this line if it fits, else from the control column on
	// the next; options that still don't fit wrap one by one.
	if p.used && p.x + total > right + 0.5 && p.x > p.col + 0.5 { p.y += ROW_STEP; p.x = p.col }
	p.used = true
	before := active^
	if !enabled do rl.GuiDisable()
	for l, i in labels {
		bw := text_width(l) + PAD
		if p.x + bw > right + 0.5 && p.x > p.col + 0.5 { p.y += ROW_STEP; p.x = p.col }
		on := active^ == i32(i)
		b := rl.Rectangle{p.x, p.y, bw, ROW_H}
		rl.GuiToggle(b, strings.clone_to_cstring(l, context.temp_allocator), &on)
		if on && active^ != i32(i) && enabled do active^ = i32(i) // clicking the active one keeps it
		if i < len(tips) do ui_tip(b, tips[i], enabled)
		p.x += bw + 3
	}
	p.x += GAP - 3
	rl.GuiEnable()
	return active^ != before
}

panel_check :: proc(p: ^Panel, label: string, value: ^bool, tip: string, enabled := true) {
	box: f32 = 20
	r := panel_place(p, box + 8 + text_width(label) + 6)
	if !enabled do rl.GuiDisable()
	rl.GuiCheckBox({r.x, r.y + (ROW_H - box) / 2, box, box}, strings.clone_to_cstring(label, context.temp_allocator), value)
	rl.GuiEnable()
	ui_tip(r, tip, enabled)
}

// A bar filling the rest of the line, its value on the right.
panel_slider :: proc(p: ^Panel, value: ^f32, lo, hi: f32, value_text: string, tip: string, enabled := true) {
	vw := max(text_width(value_text), text_width("0.00"))
	w := p.x0 + p.w - p.x - vw - 8
	if w < 80 do w = 80
	r := panel_place(p, w + 8 + vw)
	before := value^
	if !enabled do rl.GuiDisable()
	rl.GuiSliderBar({r.x, r.y + 7, w, ROW_H - 14}, nil, nil, value, lo, hi) // filled bar: reads better than a handle
	rl.GuiEnable()
	if !enabled do value^ = before
	draw_text(value_text, r.x + w + 8, r.y + (ROW_H - FONT_SIZE) / 2, FONT_SIZE, enabled ? ACCENT_BRIGHT : ACCENT_DIM)
	ui_tip(r, tip, enabled)
}

// A line of text (smaller, wraps at the panel width).
panel_note :: proc(p: ^Panel, text: string, color := ACCENT_DIM) {
	panel_newline(p)
	lines := wrap_text(text, p.w, SMALL_SIZE)
	for l in lines {
		draw_text(l, p.x0, p.y, SMALL_SIZE, color)
		p.y += SMALL_SIZE + 3
	}
	p.y += 2
}

// The panel's bottom edge.
panel_end :: proc(p: ^Panel) -> f32 {
	panel_newline(p)
	return p.y
}

// ---------------------------------------------------------------------------
// Tooltips: every control registers its rectangle and text; after the mouse
// has rested on one for a moment, its text is drawn next to the mouse, on top
// of everything (ui_tooltip_draw, at the end of the frame).

TIP_DELAY :: 0.45 // seconds

// Autotest: where tooltips think the mouse is (the real cursor stays put).
tip_mouse_at: Maybe([2]f32)

@(private = "file")
tip_mouse :: proc() -> [2]f32 { return tip_mouse_at.? or_else rl.GetMousePosition() }

@(private = "file") tip_now: string // this frame's, temp-allocated
@(private = "file") tip_last: [dynamic]u8 // the previous frames', owned
@(private = "file") tip_since: f64

// Why disabled controls are disabled: added to their tooltips (set by the caller).
ui_why: string

ui_tip :: proc(r: rl.Rectangle, text: string, enabled := true) {
	if text == "" do return
	if !rl.CheckCollisionPointRec(tip_mouse(), r) do return
	tip_now = text
	if !enabled && ui_why != "" do tip_now = strings.concatenate({text, "\n(Off: ", ui_why, ")"}, context.temp_allocator)
}

// Call once per frame, after everything else is drawn.
ui_tooltip_draw :: proc() {
	defer tip_now = ""
	now := rl.GetTime()
	if tip_now == "" || rl.IsMouseButtonDown(.LEFT) {
		clear(&tip_last)
		return
	}
	if string(tip_last[:]) != tip_now {
		clear(&tip_last)
		append(&tip_last, ..transmute([]u8)tip_now)
		tip_since = now
	}
	if now - tip_since < TIP_DELAY do return
	MAX_W :: 440
	lines := wrap_text(tip_now, MAX_W, FONT_SIZE - 2)
	w: f32 = 0
	for l in lines do w = max(w, text_width(l, FONT_SIZE - 2))
	h := f32(len(lines)) * (FONT_SIZE + 2) + 12
	w += 20
	m := tip_mouse()
	x, y := m.x + 16, m.y + 22
	sw, sh := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
	if x + w > sw - 4 do x = sw - 4 - w
	if y + h > sh - 4 do y = m.y - 8 - h
	x, y = max(x, 4), max(y, 4)
	rl.DrawRectangleRec({x, y, w, h}, PANEL_HOVER)
	rl.DrawRectangleLinesEx({x, y, w, h}, 1, ACCENT)
	for l, i in lines do draw_text(l, x + 10, y + 6 + f32(i) * (FONT_SIZE + 2), FONT_SIZE - 2, ACCENT_BRIGHT)
}

// Splits text into lines at most `max_w` wide (at spaces; "\n" breaks).
wrap_text :: proc(text: string, max_w: f32, size: f32) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for para in strings.split(text, "\n", context.temp_allocator) {
		line := ""
		for word in strings.fields(para, context.temp_allocator) {
			try := line == "" ? word : strings.concatenate({line, " ", word}, context.temp_allocator)
			if line != "" && text_width(try, size) > max_w {
				append(&out, line)
				line = word
			} else {
				line = try
			}
		}
		append(&out, line)
	}
	return out[:]
}
