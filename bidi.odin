package ozone

// Right-to-left text (Arabic, Hebrew, Persian...) for a renderer that draws
// glyphs left to right one by one (raylib): visual_text turns a string from
// logical order (as typed) into the order and glyph forms to draw.
//
// - Arabic shaping: each letter takes its isolated, final, initial or medial
//   form from Unicode's presentation forms (U+FB50..U+FEFF), as its
//   neighbours join it; lam + alef become one ligature. Harakat (vowel
//   marks) don't break the joining.
// - Ordering, a simplified Unicode bidi algorithm: the paragraph direction is
//   that of its first strong letter; runs of right-to-left letters are
//   reversed, while Latin words and numbers inside them stay left to right;
//   spaces and punctuation take the direction of the letters around them
//   (the paragraph's between two different ones); brackets mirror in
//   right-to-left runs.
//
// Translations are converted once, when a language file is read (lang.odin),
// so raygui's own labels show right too. Text the program makes up (file
// names, numbers) is drawn as it is.

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

// A letter of a right-to-left script (logical or already shaped).
is_rtl :: proc(r: rune) -> bool {
	switch r {
	case 0x0590 ..= 0x05FF, 0x0600 ..= 0x06FF, 0x0700 ..= 0x08FF, 0xFB1D ..= 0xFDFF, 0xFE70 ..= 0xFEFF: return true
	}
	return false
}

// The string in display order (and with Arabic letters shaped); unchanged
// when it holds no right-to-left letter.
visual_text :: proc(s: string, allocator := context.temp_allocator) -> string {
	has := false
	for r in s do if is_rtl(r) { has = true; break }
	if !has do return strings.clone(s, allocator)
	b := strings.builder_make(allocator)
	for line, i in strings.split(s, "\n", context.temp_allocator) {
		if i > 0 do strings.write_byte(&b, '\n')
		runes := utf8.string_to_runes(line, context.temp_allocator)
		runes = arabic_shape(runes)
		runes = bidi_reorder(runes)
		for r in runes do strings.write_rune(&b, r)
	}
	return strings.to_string(b)
}

// ---------------------------------------------------------------------------
// Arabic shaping

@(private = "file")
Join :: enum u8 { None, Right, Dual } // Right: joins only the letter before it (in reading order)

// Presentation forms: isolated, final, initial, medial (0: none).
@(private = "file")
Forms :: struct { join: Join, iso, fin, ini, med: rune }

@(private = "file")
arabic_forms :: proc(r: rune) -> (f: Forms, ok: bool) {
	R :: proc(iso: rune) -> Forms { return {.Right, iso, iso + 1, 0, 0} }
	D :: proc(iso: rune) -> Forms { return {.Dual, iso, iso + 1, iso + 2, iso + 3} }
	switch r {
	case 0x0621: return {.None, 0xFE80, 0, 0, 0}, true
	case 0x0622: return R(0xFE81), true
	case 0x0623: return R(0xFE83), true
	case 0x0624: return R(0xFE85), true
	case 0x0625: return R(0xFE87), true
	case 0x0626: return D(0xFE89), true
	case 0x0627: return R(0xFE8D), true
	case 0x0628: return D(0xFE8F), true
	case 0x0629: return R(0xFE93), true
	case 0x062A: return D(0xFE95), true
	case 0x062B: return D(0xFE99), true
	case 0x062C: return D(0xFE9D), true
	case 0x062D: return D(0xFEA1), true
	case 0x062E: return D(0xFEA5), true
	case 0x062F: return R(0xFEA9), true
	case 0x0630: return R(0xFEAB), true
	case 0x0631: return R(0xFEAD), true
	case 0x0632: return R(0xFEAF), true
	case 0x0633: return D(0xFEB1), true
	case 0x0634: return D(0xFEB5), true
	case 0x0635: return D(0xFEB9), true
	case 0x0636: return D(0xFEBD), true
	case 0x0637: return D(0xFEC1), true
	case 0x0638: return D(0xFEC5), true
	case 0x0639: return D(0xFEC9), true
	case 0x063A: return D(0xFECD), true
	case 0x0640: return {.Dual, 0x0640, 0x0640, 0x0640, 0x0640}, true // tatweel
	case 0x0641: return D(0xFED1), true
	case 0x0642: return D(0xFED5), true
	case 0x0643: return D(0xFED9), true
	case 0x0644: return D(0xFEDD), true
	case 0x0645: return D(0xFEE1), true
	case 0x0646: return D(0xFEE5), true
	case 0x0647: return D(0xFEE9), true
	case 0x0648: return R(0xFEED), true
	case 0x0649: return R(0xFEEF), true
	case 0x064A: return D(0xFEF1), true
	// Persian and Urdu letters (presentation forms A).
	case 0x067E: return D(0xFB56), true // پ
	case 0x0686: return D(0xFB7A), true // چ
	case 0x0698: return R(0xFB8A), true // ژ
	case 0x06A9: return D(0xFB8E), true // ک
	case 0x06AF: return D(0xFB92), true // گ
	case 0x06CC: return D(0xFBFC), true // ی
	}
	return {}, false
}

// Vowel marks and the like: drawn on the letter, transparent to joining.
@(private = "file")
is_mark :: proc(r: rune) -> bool { return (r >= 0x064B && r <= 0x065F) || r == 0x0670 || (r >= 0x06D6 && r <= 0x06ED) }

// Lam + alef: one ligature (isolated, final), 0 when `alef` isn't one.
@(private = "file")
lam_alef :: proc(alef: rune) -> (iso, fin: rune) {
	switch alef {
	case 0x0622: return 0xFEF5, 0xFEF6
	case 0x0623: return 0xFEF7, 0xFEF8
	case 0x0625: return 0xFEF9, 0xFEFA
	case 0x0627: return 0xFEFB, 0xFEFC
	}
	return 0, 0
}

arabic_shape :: proc(in_runes: []rune) -> []rune {
	out := make([dynamic]rune, 0, len(in_runes), context.temp_allocator)
	// The joining letter before / after position i (marks skipped).
	prev_join := proc(rs: []rune, i: int) -> bool {
		for j := i - 1; j >= 0; j -= 1 {
			if is_mark(rs[j]) do continue
			f, ok := arabic_forms(rs[j])
			return ok && f.join == .Dual
		}
		return false
	}
	next_join := proc(rs: []rune, i: int) -> bool {
		for j := i + 1; j < len(rs); j += 1 {
			if is_mark(rs[j]) do continue
			f, ok := arabic_forms(rs[j])
			return ok && f.join != .None
		}
		return false
	}
	for i := 0; i < len(in_runes); i += 1 {
		r := in_runes[i]
		f, ok := arabic_forms(r)
		if !ok { append(&out, r); continue }
		p := prev_join(in_runes, i)
		// Lam followed by alef: the ligature, which joins only the letter before.
		if r == 0x0644 && i + 1 < len(in_runes) {
			if iso, fin := lam_alef(in_runes[i + 1]); iso != 0 {
				append(&out, p ? fin : iso)
				i += 1
				continue
			}
		}
		n := f.join == .Dual && next_join(in_runes, i)
		switch {
		case f.join == .None: append(&out, f.iso)
		case f.join == .Right: append(&out, p ? f.fin : f.iso)
		case p && n: append(&out, f.med)
		case p: append(&out, f.fin)
		case n: append(&out, f.ini)
		case: append(&out, f.iso)
		}
	}
	return out[:]
}

// ---------------------------------------------------------------------------
// Ordering

@(private = "file")
Dir :: enum u8 { Neutral, L, R }

@(private = "file")
dir_of :: proc(r: rune) -> Dir {
	switch {
	case is_rtl(r): return .R
	case r >= '0' && r <= '9', r >= 'A' && r <= 'Z', r >= 'a' && r <= 'z': return .L
	case r == '%': return .L // format codes (%d, %s) stay with their letter
	case r >= 0xC0 && r <= 0x24F && r != 0xD7 && r != 0xF7: return .L // accented Latin
	case r >= 0x0370 && r < 0x0590: return .L // Greek, Cyrillic, Armenian
	case r >= 0x0900 && r < 0x2000: return .L // Indic, Thai, Vietnamese letters...
	case r >= 0x3040 && r < 0xFB1D: return .L // Chinese, Japanese, Korean
	}
	return .Neutral // spaces, punctuation, symbols
}

@(private = "file")
mirror :: proc(r: rune) -> rune {
	switch r {
	case '(': return ')'
	case ')': return '('
	case '[': return ']'
	case ']': return '['
	case '{': return '}'
	case '}': return '{'
	case '<': return '>'
	case '>': return '<'
	case '«': return '»'
	case '»': return '«'
	}
	return r
}

bidi_reorder :: proc(rs: []rune) -> []rune {
	n := len(rs)
	dirs := make([]Dir, n, context.temp_allocator)
	para := Dir.L
	found := false
	for r, i in rs {
		dirs[i] = dir_of(r)
		if !found && dirs[i] != .Neutral { para = dirs[i]; found = true }
	}
	// Neutrals: the direction of the letters on both sides, else the paragraph's.
	for i := 0; i < n; i += 1 {
		if dirs[i] != .Neutral do continue
		j := i
		for j < n && dirs[j] == .Neutral do j += 1
		before := i > 0 ? dirs[i - 1] : para
		after := j < n ? dirs[j] : para
		d := before == after ? before : para
		for k in i ..< j do dirs[k] = d
		i = j - 1
	}
	// Levels: right-to-left paragraph: R 1, L 2; left-to-right: L 0, R 1.
	levels := make([]u8, n, context.temp_allocator)
	for d, i in dirs {
		if para == .R do levels[i] = d == .R ? 1 : 2
		else do levels[i] = d == .R ? 1 : 0
	}
	out := make([]rune, n, context.temp_allocator)
	copy(out, rs)
	for i in 0 ..< n do if levels[i] % 2 == 1 do out[i] = mirror(out[i])
	// From the highest level down to 1: reverse every run at or above it.
	for lv := u8(2); lv >= 1; lv -= 1 {
		for i := 0; i < n; {
			if levels[i] < lv { i += 1; continue }
			j := i
			for j < n && levels[j] >= lv do j += 1
			for a, b := i, j - 1; a < b; a, b = a + 1, b - 1 {
				out[a], out[b] = out[b], out[a]
				levels[a], levels[b] = levels[b], levels[a]
			}
			i = j
		}
	}
	return out
}

bidi_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("right-to-left text")
	runes :: proc(s: string) -> []rune { return utf8.string_to_runes(s, context.temp_allocator) }
	// Hebrew: reversed; a number inside keeps its order.
	he := visual_text("גודל 512")
	check(failures, he == "512 לדוג", "Hebrew in display order, the number left to right: %q", he)
	// Arabic: shaped (lam-alef ligature, joined forms) and reversed.
	// "سلام" = seen lam alef meem: seen initial, lam-alef final, meem isolated; drawn right to left.
	ar := runes(visual_text("سلام"))
	check(failures, len(ar) == 3 && ar[0] == 0xFEE1 && ar[1] == 0xFEFC && ar[2] == 0xFEB3, "Arabic shaped (initial, lam-alef ligature, isolated) and reversed: %x", ar)
	// A Latin word after Hebrew: on its left, reading from the right.
	ub := visual_text("פריסת UV")
	check(failures, strings.has_prefix(ub, "UV "), "a Latin word after Hebrew goes on its left: %q", ub)
	// Latin stays as it is; brackets mirror in right-to-left text.
	check(failures, visual_text("Size (px)") == "Size (px)", "left-to-right text unchanged")
	br := visual_text("(א)")
	check(failures, br == "(א)", "brackets mirror in right-to-left text: %q", br)
}

// The text as drawn: unchanged (no copy) without right-to-left letters.
display_text :: proc(s: string) -> string {
	for r in s do if is_rtl(r) do return visual_text(s)
	return s
}
