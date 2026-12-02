package ozone

// The busy spinner beside the progress bar: the ozone radical, i.e. the
// ozonide radical anion O3•− (ball and stick, turning about its vertical
// axis). Bent like ozone: O–O 1.34 Å, angle 114° (O3 itself: 1.278 Å,
// 116.8°). The two bonds are equal (the extra electron pair and the unpaired
// electron are spread over both), so each is drawn as one and a half bonds:
// a solid stick and a dashed one. Oxygen in its CPK colour (red); the
// unpaired electron as a dot by the central atom, the charge as a minus sign.

import "core:math"
import "core:math/linalg"
import rl "vendor:raylib"

ozone_spinner_draw :: proc(cx, cy, size: f32, t: f64) {
	BOND :: 1.34 // Å
	ANGLE :: 114.0 * math.PI / 180
	half := f32(ANGLE / 2)
	// In the molecule's plane (x, y), the central atom on top, centred on the middle.
	atoms := [3][3]f32{
		{-f32(BOND) * math.sin(half), -f32(BOND) * math.cos(half), 0},
		{0, 0, 0},
		{f32(BOND) * math.sin(half), -f32(BOND) * math.cos(half), 0},
	}
	mid := (atoms[0] + atoms[1] + atoms[2]) / 3
	for &a in atoms do a -= mid
	// Turn about the vertical axis, tilted a little towards the viewer.
	yaw := f32(math.mod(t * 1.6, 2 * math.PI))
	tilt: f32 = 0.35
	cyw, syw := math.cos(yaw), math.sin(yaw)
	ct, st := math.cos(tilt), math.sin(tilt)
	scale := size / 2.6
	proj :: proc(p: [3]f32, cyw, syw, ct, st, scale, cx, cy: f32) -> (s: [2]f32, depth: f32) {
		x := p.x * cyw + p.z * syw
		z := -p.x * syw + p.z * cyw
		y := p.y * ct - z * st
		z2 := p.y * st + z * ct
		persp := 1 / (1 - z2 * 0.12) // a little perspective
		return {cx + x * scale * persp, cy - y * scale * persp}, z2
	}
	scr: [3][2]f32
	dep: [3]f32
	for a, i in atoms do scr[i], dep[i] = proj(a, cyw, syw, ct, st, scale, cx, cy)
	O_RED :: rl.Color{255, 13, 13, 255} // CPK oxygen
	bond_col := ACCENT_MID
	// Bonds first (behind the atoms): solid stick plus a dashed second line,
	// offset in screen space across the bond.
	for k in ([2]int{0, 2}) {
		a, b := scr[1], scr[k]
		d := b - a
		l := linalg.length(d)
		if l < 1e-3 do continue
		nrm := [2]f32{-d.y, d.x} / l * (size * 0.05)
		rl.DrawLineEx(a - nrm, b - nrm, size * 0.06, bond_col)
		dashes :: 5
		for s in 0 ..< dashes {
			t0 := (f32(s) + 0.2) / dashes
			t1 := (f32(s) + 0.7) / dashes
			rl.DrawLineEx(a + nrm + d * t0, a + nrm + d * t1, size * 0.035, bond_col)
		}
	}
	// Atoms back to front, each a shaded ball with a highlight.
	order := [3]int{0, 1, 2}
	for i in 0 ..< 3 do for j in i + 1 ..< 3 do if dep[order[j]] < dep[order[i]] do order[i], order[j] = order[j], order[i]
	r := size * 0.115
	for i in order {
		p := scr[i]
		shade := 0.75 + 0.25 * clamp(dep[i] / 1.0, -1, 1) // nearer: brighter
		c := O_RED
		c.r = u8(f32(c.r) * shade); c.g = u8(f32(c.g) * shade + 10); c.b = u8(f32(c.b) * shade + 10)
		rl.DrawCircleV(p, r, c)
		rl.DrawCircleV(p + {-r * 0.32, -r * 0.32}, r * 0.38, {255, 170, 170, 200})
		rl.DrawCircleLinesV(p, r, {120, 0, 0, 255})
	}
	// The unpaired electron by the central atom, and the charge.
	e := scr[1] + {0, -r * 1.6}
	rl.DrawCircleV(e, size * 0.04, ACCENT_BRIGHT)
	// The charge: a minus sign (drawn; the interface font may lack the glyph).
	m0 := [2]f32{cx + size * 0.55, cy - size * 0.6}
	rl.DrawLineEx(m0, m0 + {size * 0.16, 0}, max(size * 0.035, 1.5), ACCENT)
}
