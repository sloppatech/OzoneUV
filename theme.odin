package ozone

// Blue on near-black (the complement of tileit's amber) and a tiny auto-layout
// for the toolbar. Contrast first, checked against WCAG: text is bright blue
// on near-black (9.7:1), the active choice is inverted (black on blue,
// 9.9:1), values and borders stay above 4.5:1, and disabled controls stay
// readable (5:1) instead of fading to grey. Seams keep a warm orange, which
// stands out against the blue interface.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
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
@(private = "file") font_loaded_lang: int

@(private = "file")
col :: proc(c: rl.Color) -> i32 { return i32(rl.ColorToInt(c)) }

// Makes `t` the current theme (copies its colours and sizes, reloads the
// font if its file or size changed, sets raygui's style).
theme_set :: proc(t: Theme) {
	font, image := strings.clone(t.font), strings.clone(t.panel_image)
	delete(theme.font); delete(theme.panel_image)
	theme = t
	theme.font, theme.panel_image = font, image
	ACCENT, ACCENT_BRIGHT, ACCENT_MID, ACCENT_DIM, ACCENT_DARK = t.text, t.text_bright, t.border, t.text_dim, t.line_dim
	PANEL, PANEL_HOVER, BLACK, SEAM = t.panel, t.panel_hover, t.background, t.seam
	FONT_SIZE, ROW_H, SMALL_SIZE = t.font_size, t.row_height, t.small_size
	ROW_STEP = ROW_H + 2
	theme_apply()
}

theme_apply :: proc() {
	// A crisp monospace system font if there is one (or the theme's, or the
	// language's), with letters it lacks from other system fonts (fonts.odin);
	// the built-in pixel font otherwise.
	if !ui_font_loaded || font_loaded_size != FONT_SIZE || font_loaded_name != theme.font || font_loaded_lang != lang_version {
		font_loaded_lang = lang_version
		if ui_font_loaded do rl.UnloadFont(ui_font)
		ui_font_loaded = false
		delete(font_loaded_name)
		font_loaded_name = strings.clone(theme.font)
		font_loaded_size = FONT_SIZE
		names := make([dynamic]string, context.temp_allocator)
		// The language's own font, then the theme's, then a monospace system font;
		// letters they lack come from system fonts for their script (fonts.odin).
		if lang_font != "" do append(&names, lang_font)
		if theme.font != "" do append(&names, theme.font)
		when ODIN_OS == .Windows {
			append(&names, "C:/Windows/Fonts/CascadiaMono.ttf", "C:/Windows/Fonts/consolab.ttf", "C:/Windows/Fonts/consola.ttf")
		} else when ODIN_OS == .Darwin {
			append(&names, "/System/Library/Fonts/Supplemental/Andale Mono.ttf", "/System/Library/Fonts/Supplemental/Courier New Bold.ttf")
		} else {
			append(&names, "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
				"/usr/share/fonts/dejavu-sans-mono-fonts/DejaVuSansMono.ttf", "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf")
		}
		if f, ok := build_ui_font(names[:], ui_fallback_fonts(), ui_letters(), i32(FONT_SIZE * 2)); ok {
			ui_font = f
			ui_font_loaded = true
			rl.SetTextureFilter(ui_font.texture, .BILINEAR)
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

// Text is kept in reading order everywhere and put into display order only
// here, when measured or drawn (right-to-left runs, Arabic letter forms:
// bidi.odin), so file names and filled-in values show right too.
text_width :: proc(text: string, size: f32 = FONT_SIZE) -> f32 {
	if needs_shaping(text) do return shape_width(text, size) // Devanagari: shape.odin
	return rl.MeasureTextEx(ui_font, strings.clone_to_cstring(display_text(text), context.temp_allocator), size, 0).x
}

draw_text :: proc(text: string, x, y: f32, size: f32 = FONT_SIZE, color := ACCENT) {
	if needs_shaping(text) { shape_draw(text, x, y, size, color); return }
	rl.DrawTextEx(ui_font, strings.clone_to_cstring(display_text(text), context.temp_allocator), {x, y}, size, 0, color)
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
panel_section :: proc(p: ^Panel, english_title: string) {
	title := tr(english_title)
	panel_newline(p)
	if p.y > 0 do p.y += 2
	tw := text_width(title, SMALL_SIZE)
	if ui_rtl {
		draw_text(title, p.x0 + p.w - tw, p.y + 1, SMALL_SIZE, ACCENT_MID)
		rl.DrawRectangleRec({p.x0, p.y + math.round(SMALL_SIZE * 0.6), p.w - tw - 10, 1}, ACCENT_DARK)
	} else {
		draw_text(title, p.x0, p.y + 1, SMALL_SIZE, ACCENT_MID)
		rl.DrawRectangleRec({p.x0 + tw + 10, p.y + math.round(SMALL_SIZE * 0.6), p.w - tw - 10, 1}, ACCENT_DARK)
	}
	p.y += SMALL_SIZE + 5
}

// A setting's name in the label column; the controls for it follow.
panel_field :: proc(p: ^Panel, english_label: string, tip: string, enabled := true) {
	label := tr(english_label)
	panel_newline(p)
	// A long name (a translation) shrinks to fit the label column, down to the small size.
	size := FONT_SIZE
	for size > SMALL_SIZE && text_width(label, size) > p.col - p.x0 - 6 do size -= 1
	ly := p.y + (ROW_H - size) / 2
	lr := panel_mirror(p, {p.x0, p.y, p.col - p.x0 - 6, ROW_H}) // the label column (on the right, right-aligned, in a right-to-left language)
	draw_text(label, ui_rtl ? lr.x + lr.width - text_width(label, size) : lr.x, ly, size, enabled ? ACCENT : ACCENT_DIM)
	ui_tip(lr, tip, enabled)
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
	return panel_mirror(p, r)
}

// In a right-to-left language (ui_rtl) the panel is laid out mirrored: a
// control's place reflected within the panel (labels on the right).
panel_mirror :: proc(p: ^Panel, r: rl.Rectangle) -> rl.Rectangle {
	if !ui_rtl do return r
	return {p.x0 + p.w - (r.x - p.x0) - r.width, r.y, r.width, r.height}
}

panel_button :: proc(p: ^Panel, english_label: string, tip: string, enabled := true, w: f32 = 0) -> bool {
	label := tr(english_label)
	bw := w > 0 ? w : text_width(label) + 28
	r := panel_place(p, bw)
	if !enabled do rl.GuiDisable()
	shape := needs_shaping(label) // raygui draws letter by letter: shaped labels are drawn here
	hit := rl.GuiButton(r, shape ? "" : strings.clone_to_cstring(display_text(label), context.temp_allocator))
	rl.GuiEnable()
	if shape do shaped_label(label, r, enabled, false, true)
	ui_tip(r, tip, enabled)
	return hit && enabled
}

// A label raygui can't draw (shape.odin) in a control's rectangle, in the
// colour raygui would give it: dim when off, dark on a filled (active or
// pressed) control, bright under the mouse.
shaped_label :: proc(text: string, r: rl.Rectangle, enabled, active, centre: bool, x: f32 = 0) {
	m := rl.GetMousePosition()
	hot := enabled && !ui_mouse_blocked && !rl.GuiIsLocked() && rl.CheckCollisionPointRec(m, r)
	col := ACCENT
	switch {
	case !enabled: col = ACCENT_DIM
	case active || (hot && rl.IsMouseButtonDown(.LEFT)): col = theme.text_on_text
	case hot: col = ACCENT_BRIGHT
	}
	w := text_width(text)
	tx := centre ? r.x + (r.width - w) / 2 : x
	draw_text(text, tx, r.y + (r.height - FONT_SIZE) / 2, FONT_SIZE, col)
}

// Exclusive choice, each option as wide as its label; returns true when the
// selection changed. `tips`: one per option (or nil).
panel_choice :: proc(p: ^Panel, labels: []string, active: ^i32, tips: []string = nil, enabled := true) -> bool {
	PAD :: 16
	total: f32 = -3
	for l in labels do total += text_width(tr(l)) + PAD + 3
	right := p.x0 + p.w
	// The whole group on this line if it fits, else from the control column on
	// the next; options that still don't fit wrap one by one.
	if p.used && p.x + total > right + 0.5 && p.x > p.col + 0.5 { p.y += ROW_STEP; p.x = p.col }
	p.used = true
	before := active^
	if !enabled do rl.GuiDisable()
	for english, i in labels {
		l := tr(english)
		bw := text_width(l) + PAD
		if p.x + bw > right + 0.5 && p.x > p.col + 0.5 { p.y += ROW_STEP; p.x = p.col }
		on := active^ == i32(i)
		b := panel_mirror(p, {p.x, p.y, bw, ROW_H})
		shape := needs_shaping(l)
		rl.GuiToggle(b, shape ? "" : strings.clone_to_cstring(display_text(l), context.temp_allocator), &on)
		if shape do shaped_label(l, b, enabled, on, true)
		if on && active^ != i32(i) && enabled do active^ = i32(i) // clicking the active one keeps it
		if i < len(tips) do ui_tip(b, tips[i], enabled)
		p.x += bw + 3
	}
	p.x += GAP - 3
	rl.GuiEnable()
	return active^ != before
}

panel_check :: proc(p: ^Panel, english_label: string, value: ^bool, tip: string, enabled := true) {
	label := tr(english_label)
	box: f32 = 20
	r := panel_place(p, box + 8 + text_width(label) + 6)
	if !enabled do rl.GuiDisable()
	if ui_rtl {
		rl.GuiSetStyle(.CHECKBOX, i32(rl.GuiControlProperty.TEXT_ALIGNMENT), i32(rl.GuiTextAlignment.TEXT_ALIGN_LEFT))
		rl.GuiCheckBox({r.x + r.width - box, r.y + (ROW_H - box) / 2, box, box}, strings.clone_to_cstring(display_text(label), context.temp_allocator), value)
		rl.GuiSetStyle(.CHECKBOX, i32(rl.GuiControlProperty.TEXT_ALIGNMENT), i32(rl.GuiTextAlignment.TEXT_ALIGN_RIGHT))
	} else if needs_shaping(label) {
		// raygui draws letter by letter: the box without its text, the label
		// drawn here, and a click on the label toggles as raygui's would.
		rl.GuiCheckBox({r.x, r.y + (ROW_H - box) / 2, box, box}, "", value)
		text_r := rl.Rectangle{r.x + box, r.y, r.width - box, ROW_H}
		if enabled && !ui_mouse_blocked && !rl.GuiIsLocked() && rl.IsMouseButtonReleased(.LEFT) && rl.CheckCollisionPointRec(rl.GetMousePosition(), text_r) do value^ = !value^
		shaped_label(label, text_r, enabled, false, false, r.x + box + 8)
	} else {
		rl.GuiCheckBox({r.x, r.y + (ROW_H - box) / 2, box, box}, strings.clone_to_cstring(display_text(label), context.temp_allocator), value)
	}
	rl.GuiEnable()
	ui_tip(r, tip, enabled)
}

// A slider filling the rest of the line: a thin track with a round handle,
// and on its right a box with the value. Once the track is grabbed, dragging
// follows the mouse anywhere until the button is released, and the layout
// never depends on the value (raygui's slider lost the drag when the value's
// text changed width and moved the bar). Clicking the value box types a
// number instead: Enter or a click elsewhere applies it, Esc cancels. The
// typed number is the shown quantity, value * scale.
// widest: the longest value text (sizes the box). step: the value snaps to
// multiples of it (on a log track: of the exponent, 1 = powers of two). log: the track is logarithmic (lo > 0).
panel_slider :: proc(p: ^Panel, value: ^f32, lo, hi: f32, value_text: string, tip: string, enabled := true, widest := "0.00", step: f32 = 0, scale: f32 = 1, log := false) {
	id := slider_id(tip)
	bw := max(text_width(widest), text_width(value_text), text_width("0000000")) + 16
	w := p.x0 + p.w - p.x - bw - 8
	if w < 100 && p.used do w = p.x0 + p.w - p.col - bw - 8 // too little room after other controls: the next line
	if w < 80 do w = 80
	r := panel_place(p, w + 8 + bw)
	// The track, then the value box; mirrored (box first, track running right
	// to left) in a right-to-left language.
	track_area := rl.Rectangle{ui_rtl ? r.x + bw + 8 : r.x, r.y, w, ROW_H}
	track := rl.Rectangle{track_area.x + 8, r.y, w - 16, ROW_H} // the handle stays inside track_area
	box := rl.Rectangle{ui_rtl ? r.x : r.x + w + 8, r.y + 2, bw, ROW_H - 4}
	m := rl.GetMousePosition()
	if ui_mouse_blocked do m = {-1e6, -1e6}

	if !enabled {
		if slider_drag == id do slider_drag = 0
		if slider_edit.id == id do slider_edit = {}
	}
	// Dragging
	over_track := rl.CheckCollisionPointRec(m, track_area)
	if enabled && over_track && rl.IsMouseButtonPressed(.LEFT) {
		slider_commit()
		slider_drag = id
	}
	dragging := slider_drag == id
	if dragging {
		if rl.IsMouseButtonDown(.LEFT) {
			tm := clamp((rl.GetMousePosition().x - track.x) / track.width, 0, 1) // the drag goes on outside the panel
			value^ = slider_from_t(ui_rtl ? 1 - tm : tm, lo, hi, step, log)
		} else do slider_drag = 0
	}
	// Track, filled up to the handle; the handle grows under the mouse.
	hot := enabled && (dragging || (over_track && slider_drag == 0))
	t := slider_to_t(value^, lo, hi, log)
	cy := r.y + ROW_H / 2
	hx := track.x + (ui_rtl ? 1 - t : t) * track.width
	rail := rl.Rectangle{track.x, cy - 2, track.width, 4}
	if enabled do rl.DrawRectangleRounded(rail, 1, 4, ACCENT_DARK)
	else do rl.DrawRectangleRoundedLinesEx(rail, 1, 4, 1, ACCENT_DARK)
	if enabled {
		fill := ui_rtl ? rl.Rectangle{hx - 2, cy - 2, track.x + track.width - hx + 2, 4} : rl.Rectangle{track.x, cy - 2, hx - track.x + 2, 4}
		rl.DrawRectangleRounded(fill, 1, 4, hot ? ACCENT : ACCENT_MID)
	}
	rad: f32 = dragging ? 8 : (hot ? 7.5 : 6.5)
	rl.DrawCircleV({hx, cy}, rad + 2, BLACK)
	rl.DrawCircleV({hx, cy}, rad, enabled ? (hot ? ACCENT_BRIGHT : ACCENT) : ACCENT_DARK)
	if enabled do rl.DrawCircleV({hx, cy}, rad * 0.35, PANEL)

	editing := value_box(id, box, value, lo, hi, log ? 0 : step, scale, value_text, enabled, m) // typed values: exact on a log track
	if !editing do ui_tip(r, strings.concatenate({tr(tip), "\n", tr("Click the number to type one.")}, context.temp_allocator), enabled)
}

// A box for typing a number, alone on the line (Size's custom size).
panel_number :: proc(p: ^Panel, value: ^f32, lo, hi: f32, value_text: string, tip: string, enabled := true, widest := "00000", step: f32 = 0) {
	id := slider_id(tip)
	bw := max(text_width(widest), text_width(value_text)) + 16
	r := panel_place(p, bw)
	box := rl.Rectangle{r.x, r.y + 2, bw, ROW_H - 4}
	m := rl.GetMousePosition()
	if ui_mouse_blocked do m = {-1e6, -1e6}
	if !enabled && slider_edit.id == id do slider_edit = {}
	editing := value_box(id, box, value, lo, hi, step, 1, value_text, enabled, m)
	if !editing do ui_tip(r, strings.concatenate({tr(tip), "\n", tr("Click the number to type one.")}, context.temp_allocator), enabled)
}

// The value box of a slider or number field: shows value_text; a click
// starts typing (Enter or a click elsewhere applies, Esc cancels). Returns
// whether it is being typed into.
@(private = "file")
value_box :: proc(id: u64, box: rl.Rectangle, value: ^f32, lo, hi, step, scale: f32, value_text: string, enabled: bool, m: [2]f32) -> bool {
	over_box := rl.CheckCollisionPointRec(m, box)
	if enabled && over_box && rl.IsMouseButtonPressed(.LEFT) && slider_edit.id != id {
		slider_commit()
		slider_edit = {id, value, lo, hi, step, scale}
		slider_seen = true // or the frame's end would take it for a hidden box and end typing
		slider_len = len(fmt.bprintf(slider_buf[:], "%.6g", value^ * scale))
		for rl.GetCharPressed() != 0 {} // nothing typed before the click
	} else if slider_edit.id == id {
		slider_seen = true
		if rl.IsKeyPressed(.ESCAPE) {
			slider_edit = {}
		} else if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) || (rl.IsMouseButtonPressed(.LEFT) && !over_box) {
			slider_commit()
		} else {
			for ch := rl.GetCharPressed(); ch != 0; ch = rl.GetCharPressed() {
				c := ch == ',' ? '.' : ch // a German keyboard's decimal comma
				if slider_len < len(slider_buf) && ((c >= '0' && c <= '9') || c == '.' || c == '-') {
					slider_buf[slider_len] = u8(c)
					slider_len += 1
				}
			}
			if (rl.IsKeyPressed(.BACKSPACE) || rl.IsKeyPressedRepeat(.BACKSPACE)) && slider_len > 0 do slider_len -= 1
			if rl.IsKeyPressed(.DELETE) do slider_len = 0
		}
	}
	editing := slider_edit.id == id

	hot_box := enabled && over_box && slider_drag == 0
	rl.DrawRectangleRec(box, editing ? PANEL_HOVER : PANEL)
	rl.DrawRectangleLinesEx(box, 1, editing ? ACCENT_BRIGHT : (hot_box ? ACCENT_MID : ACCENT_DARK))
	ty := box.y + (box.height - FONT_SIZE) / 2
	if editing {
		s := string(slider_buf[:slider_len])
		draw_text(s, box.x + 6, ty, FONT_SIZE, ACCENT_BRIGHT)
		// The unit stays on the right: the value text after its number ("4 px" -> "px").
		unit := strings.trim_space(strings.trim_left(value_text, "0123456789.-+e"))
		if unit != "" do draw_text(unit, box.x + box.width - 8 - text_width(unit), ty, FONT_SIZE, ACCENT_DIM)
		if int(rl.GetTime() * 2.5) % 2 == 0 do rl.DrawRectangleRec({box.x + 7 + text_width(s), ty + 1, 2, FONT_SIZE - 2}, ACCENT_BRIGHT)
	} else {
		draw_text(value_text, box.x + box.width - 8 - text_width(value_text), ty, FONT_SIZE, enabled ? (hot_box ? ACCENT_BRIGHT : ACCENT) : ACCENT_DIM)
	}
	if hot_box && !editing do rl.SetMouseCursor(.IBEAM)
	return editing
}

@(private = "file")
slider_to_t :: proc(v, lo, hi: f32, log: bool) -> f32 {
	if log do return clamp((math.log2(max(v, lo)) - math.log2(lo)) / (math.log2(hi) - math.log2(lo)), 0, 1)
	return clamp((v - lo) / (hi - lo), 0, 1)
}

@(private = "file")
slider_from_t :: proc(t, lo, hi, step: f32, log: bool) -> f32 {
	v := log ? math.pow(2, math.log2(lo) + t * (math.log2(hi) - math.log2(lo))) : lo + t * (hi - lo)
	if step > 0 && log do v = math.pow(2, math.round(math.log2(v) / step) * step) // log: steps of the exponent (step 1: powers of two)
	else if step > 0 do v = math.round(v / step) * step
	return clamp(v, lo, hi)
}

// Slider state: the slider being dragged and the one being typed into (id 0: none).
Slider_Edit :: struct {
	id:                   u64,
	value:                ^f32,
	lo, hi, step, scale: f32,
}
@(private = "file") slider_drag: u64
@(private = "file") slider_edit: Slider_Edit
@(private = "file") slider_seen: bool
@(private = "file") slider_buf: [24]u8
@(private = "file") slider_len: int

// Applies the typed number (if it is one) and ends typing.
@(private = "file")
slider_commit :: proc() {
	e := slider_edit
	slider_edit = {}
	if e.id == 0 || e.value == nil || e.scale == 0 do return
	n, ok := strconv.parse_f32(string(slider_buf[:slider_len]))
	if !ok do return
	v := n / e.scale
	if e.step > 0 do v = math.round(v / e.step) * e.step
	e.value^ = clamp(v, e.lo, e.hi)
}

// True while the mouse is over the menu bar or an open menu (menubar.odin):
// the panel and the views below don't react to it.
ui_mouse_blocked: bool

// True while a number is typed into a slider's box: keyboard shortcuts wait.
ui_typing :: proc() -> bool { return slider_edit.id != 0 }

// Once per frame, after the panel: a box whose setting wasn't drawn this
// frame (hidden, or the panel closed) stops taking keys.
ui_frame_end :: proc() {
	if slider_edit.id != 0 && !slider_seen do slider_edit = {}
	slider_seen = false
	if !rl.IsMouseButtonDown(.LEFT) do slider_drag = 0
}

// Identifies a slider across frames by its tooltip (the panel may scroll).
@(private = "file")
slider_id :: proc(tip: string) -> u64 {
	h: u64 = 1469598103934665603
	for b in transmute([]u8)tip do h = (h ~ u64(b)) * 1099511628211
	return h | 1
}

// A line of text (smaller, wraps at the panel width).
panel_note :: proc(p: ^Panel, text: string, color := ACCENT_DIM) {
	panel_newline(p)
	lines := wrap_text(tr(text), p.w, SMALL_SIZE)
	for l in lines {
		draw_text(l, ui_rtl ? p.x0 + p.w - text_width(l, SMALL_SIZE) : p.x0, p.y, SMALL_SIZE, color)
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
	if ui_mouse_blocked do return
	if !rl.CheckCollisionPointRec(tip_mouse(), r) do return
	tip_now = tr(text)
	if !enabled && ui_why != "" do tip_now = strings.concatenate({tip_now, "\n(", tr("Off"), ": ", tr(ui_why), ")"}, context.temp_allocator)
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
// A word wider than a line (Chinese and Japanese have no spaces) breaks between letters.
wrap_text :: proc(text: string, max_w: f32, size: f32, measure: proc(text: string, size: f32) -> f32 = text_width) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for para in strings.split(text, "\n", context.temp_allocator) {
		line := ""
		for word in strings.fields(para, context.temp_allocator) {
			word := word
			try := line == "" ? word : strings.concatenate({line, " ", word}, context.temp_allocator)
			if measure(try, size) <= max_w { line = try; continue }
			if line != "" { append(&out, line); line = "" }
			// The word alone: as many letters per line as fit.
			for measure(word, size) > max_w {
				cut := 0 // the longest start that fits
				for _, i in word {
					if i == 0 do continue
					if measure(word[:i], size) > max_w do break
					cut = i
				}
				if cut == 0 { _, n := utf8.decode_rune_in_string(word); cut = n } // at least one letter
				append(&out, word[:cut])
				word = word[cut:]
			}
			line = word
		}
		append(&out, line)
	}
	return out[:]
}
