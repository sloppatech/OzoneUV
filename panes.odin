package ozone

// The window's three panes, side by side in any order the artist likes: the
// settings panel, the model view and the UV view. Each view has small ← →
// buttons in its title row, and the Layout menu moves any pane, including the
// panel. Mirroring (Layout > Mirror layout: automatic for right-to-left
// languages, or on / off for anyone) shows the order reversed and lays the
// panel's controls, the menu bar, the result line and the status line out
// from the right. The order and the mirror choice are remembered (guiprefs.odin).
//
// Widths: the panel keeps its own (pane_panel_w); the two views share the
// rest, pane_split being the share of the one that comes first. The gap
// between two panes is dragged to resize: next to the panel it sets the
// panel's width, between the views their split.

import "core:fmt"
import "core:math"
import rl "vendor:raylib"

Pane :: enum u8 { Panel, Model, UV }
PANE_NAMES := [Pane]string{.Panel = "Settings panel", .Model = "Model view", .UV = "UV view"}
DEFAULT_PANES :: [3]Pane{.Panel, .Model, .UV}
pane_order := DEFAULT_PANES // left to right, before mirroring

Mirror_Mode :: enum u8 { Auto, Off, On }
mirror_mode: Mirror_Mode
pane_arrows_hidden: bool // Layout > Hide movement arrows: the views' ← → buttons not shown (the menu still moves panes)

// Called once per frame: whether the layout is mirrored now.
ui_mirror_update :: proc() {
	switch mirror_mode {
	case .Auto: ui_rtl = lang_rtl
	case .Off: ui_rtl = false
	case .On: ui_rtl = true
	}
}

// The panes from left to right as shown (reversed when mirrored).
shown_panes :: proc() -> [3]Pane {
	o := pane_order
	if ui_rtl do o[0], o[2] = o[2], o[0]
	return o
}

@(private = "file")
gap_between :: proc(a, b: Pane) -> f32 { return a == .Panel || b == .Panel ? 18 : 12 }

// Each pane's rectangle, and the two gaps between them (gaps[k] lies between
// shown_panes()[k] and [k + 1]).
pane_layout :: proc() -> (rects: [Pane]rl.Rectangle, gaps: [2]rl.Rectangle) {
	sw, sh := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
	top := menu_bar_h()
	o := shown_panes()
	gw := gap_between(o[0], o[1]) + gap_between(o[1], o[2])
	views := sw - 14 - 12 - pane_panel_w - gw // the two views' widths together
	first_view := true
	x: f32 = 14
	for p, i in o {
		w: f32
		if p == .Panel do w = pane_panel_w
		else if first_view { w = math.floor(views * pane_split); first_view = false }
		else do w = views - math.floor(views * pane_split)
		if p == .Panel do rects[p] = {x, top + 10, w, sh - FOOT_H - 18 - top}
		else do rects[p] = {x, top + 12, w, sh - FOOT_H - 20 - top}
		x += w
		if i < 2 {
			g := gap_between(p, o[i + 1])
			// Beside the panel, the gap starts past its scroll bar.
			gx := x + (p == .Panel ? 8 : 0)
			ge := x + g - (o[i + 1] == .Panel ? 8 : 0)
			gaps[i] = {gx, top + 12, ge - gx, sh - FOOT_H - 20 - top}
			x += g
		}
	}
	return
}

// Dragging gap k to mouse x: the panel's width, or the views' split.
pane_gap_drag :: proc(k: int, mx: f32) {
	rects, _ := pane_layout()
	o := shown_panes()
	a, b := o[k], o[k + 1]
	sw := f32(rl.GetScreenWidth())
	max_panel := max(sw - 14 - 18 - 12 - 12 - 2 * 260, 330) // each view at least 260 px
	switch {
	case a == .Panel: pane_panel_w = clamp(mx - rects[a].x - 12, 330, max_panel)
	case b == .Panel: pane_panel_w = clamp(rects[b].x + rects[b].width - mx - 12, 330, max_panel)
	case:
		total := rects[a].width + rects[b].width
		pane_split = clamp((mx - rects[a].x - 6) / max(total, 1), 260 / max(total, 1), 1 - 260 / max(total, 1))
	}
}

// A double click on gap k: the panel's default width, or the default split.
pane_gap_reset :: proc(k: int) {
	o := shown_panes()
	if o[k] == .Panel || o[k + 1] == .Panel do pane_panel_w = theme.panel_width
	else do pane_split = SPLIT
}

// Moves a pane one place left (-1) or right (+1) as shown.
pane_move :: proc(p: Pane, dir: int) {
	o := shown_panes()
	i := 0
	for q, k in o do if q == p do i = k
	j := i + dir
	if j < 0 || j > 2 do return
	o[i], o[j] = o[j], o[i]
	if ui_rtl do o[0], o[2] = o[2], o[0] // stored in the order before mirroring
	pane_order = o
}

// The ← → buttons in a view's title row (at its top right).
@(private = "file")
pane_buttons :: proc(p: Pane, area: rl.Rectangle) -> (left, right: rl.Rectangle) {
	s: f32 = SMALL_SIZE + 6
	right = {area.x + area.width - s - 6, area.y + 5, s, s}
	left = {right.x - s - 3, right.y, s, s}
	return
}

// Before the views take the mouse: a click on a view's ← → moves it. True
// when the mouse is over one of the buttons.
pane_buttons_input :: proc(mouse: [2]f32) -> bool {
	if pane_arrows_hidden do return false
	rects, _ := pane_layout()
	o := shown_panes()
	for p in ([]Pane{.Model, .UV}) {
		l, r := pane_buttons(p, rects[p])
		for b, side in ([2]rl.Rectangle{l, r}) {
			if !rl.CheckCollisionPointRec(mouse, b) do continue
			first, last := o[0] == p, o[2] == p
			if rl.IsMouseButtonPressed(.LEFT) && !(side == 0 && first) && !(side == 1 && last) do pane_move(p, side == 0 ? -1 : 1)
			return true
		}
	}
	return false
}

pane_buttons_draw :: proc() {
	if pane_arrows_hidden do return
	rects, _ := pane_layout()
	o := shown_panes()
	m := rl.GetMousePosition()
	if ui_mouse_blocked do m = {-1e6, -1e6}
	for p in ([]Pane{.Model, .UV}) {
		l, r := pane_buttons(p, rects[p])
		for b, side in ([2]rl.Rectangle{l, r}) {
			can := !(side == 0 && o[0] == p) && !(side == 1 && o[2] == p)
			hot := can && rl.CheckCollisionPointRec(m, b)
			rl.DrawRectangleRec(b, hot ? PANEL_HOVER : PANEL)
			rl.DrawRectangleLinesEx(b, 1, hot ? ACCENT_MID : ACCENT_DARK)
			draw_text_centred(side == 0 ? "←" : "→", b.x + b.width / 2, b.y + b.height / 2, SMALL_SIZE, can ? (hot ? ACCENT_BRIGHT : ACCENT_MID) : ACCENT_DARK)
			ui_tip(b, side == 0 ? "Move this view one place to the left (Layout menu: any pane, also the settings panel)." : "Move this view one place to the right (Layout menu: any pane, also the settings panel).", can)
		}
	}
}

panes_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("panes")
	saved_order, saved_rtl := pane_order, ui_rtl
	defer { pane_order, ui_rtl = saved_order, saved_rtl }
	pane_order, ui_rtl = DEFAULT_PANES, false
	pane_move(.UV, -1) // panel, UV, model
	pane_move(.Panel, 1) // UV, panel, model
	a := pane_order
	ui_rtl = true // mirrored: shown model, panel, UV
	shown := shown_panes()
	pane_move(.Model, 1) // as shown: panel, model, UV -> stored UV, model, panel
	pane_move(.UV, 1) // already last as shown: nothing
	check(failures, a == {.UV, .Panel, .Model} && shown == {.Model, .Panel, .UV} && pane_order == {.UV, .Model, .Panel},
		"panes move left and right (%v), mirroring shows them reversed (%v) and moves as shown (%v)", a, shown, pane_order)
}
