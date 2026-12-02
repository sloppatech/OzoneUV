package ozone

// Text shaping for scripts whose letters join and reorder: our own OpenType
// shaper (no HarfBuzz), for Devanagari (Sanskrit, Hindi, Marathi, Nepali).
// raylib draws one picture per character, which can't show conjuncts
// (क्ष, त्र), half forms, the reph (र् above the next letter) or vowel signs in
// their place; so text with Devanagari letters is shaped here and drawn
// glyph by glyph from the font (shape_draw, shape_width; theme.odin's
// draw_text and text_width call them).
//
// What it does, after Microsoft's "Developing OpenType Fonts for Devanagari
// Script" and the OpenType specification:
// - Syllables: consonant clusters (C [N] H)* C [N] with their vowel signs,
//   nukta, virama and vowel modifiers; independent vowels with theirs.
// - The base consonant is the last one, except a final Ra after a virama
//   (rakar: below-base form). A leading Ra + virama before a consonant is the
//   reph. Masks per glyph: rphf on the reph pair, half on the consonants and
//   viramas before the base, blwf on a below-base Ra pair; the other
//   features on everything.
// - Initial reordering: the pre-base vowel sign ि (and ॎ) moves to the
//   syllable's start (after a reph).
// - GSUB features in order: locl ccmp | nukt akhn | rphf | rkrf | blwf | half
//   | pstf vatu cjct | (final reordering: the reph moves after the vowel signs,
//   before the vowel modifiers ँ ं ः) | pres abvs blws psts haln calt liga clig.
// - GPOS: kern dist abvm blwm mark mkmk (pair adjustment, mark to base,
//   mark to ligature, mark to mark, contextual positioning).
// GSUB lookups: single, multiple, alternate (the first), ligature, context
// and chained context (formats 1 to 3), extension. GDEF glyph classes, mark
// attachment classes and mark filtering sets for the lookup flags.
//
// Fonts: the first Devanagari font script_fonts (lang.odin) names that
// exists (Nirmala UI on Windows, Kohinoor on macOS, Noto Sans Devanagari on
// Linux). Shaped strings are cached; glyph pictures too (per size).

import "core:c"
import "core:os"
import "core:slice"
import "core:strings"
import rl "vendor:raylib"
import stbtt "vendor:stb/truetype"

// ---------------------------------------------------------------------------
// The font

@(private = "file")
Ot_Font :: struct {
	data:             []u8, // the whole file (owned)
	info:             stbtt.fontinfo,
	gsub, gpos, gdef: []u8, // table slices (empty: none)
	upem:             f32,
	ascent, descent:  f32, // font units
	ok:               bool,
}

@(private = "file") shape_font: Ot_Font
@(private = "file") shape_font_tried: bool

@(private = "file")
u16be :: proc(t: []u8, off: int) -> int {
	if off < 0 || off + 2 > len(t) do return 0
	return int(t[off]) << 8 | int(t[off + 1])
}
@(private = "file")
i16be :: proc(t: []u8, off: int) -> int { return int(i16(u16(u16be(t, off)))) }
@(private = "file")
u32be :: proc(t: []u8, off: int) -> int {
	if off < 0 || off + 4 > len(t) do return 0
	return int(t[off]) << 24 | int(t[off + 1]) << 16 | int(t[off + 2]) << 8 | int(t[off + 3])
}

@(private = "file")
font_load :: proc(path: string) -> (f: Ot_Font) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return
	f.data = data
	start := c.int(0)
	if len(data) >= 4 && string(data[:4]) == "ttcf" do start = stbtt.GetFontOffsetForIndex(raw_data(data), 0)
	if start < 0 || !stbtt.InitFont(&f.info, raw_data(data), start) { delete(data); return {} }
	n := u16be(data, int(start) + 4)
	for i in 0 ..< n {
		rec := int(start) + 12 + 16 * i
		tag := string(data[rec:][:4]) if rec + 16 <= len(data) else ""
		off, length := u32be(data, rec + 8), u32be(data, rec + 12)
		if off < 0 || off + length > len(data) do continue
		switch tag {
		case "GSUB": f.gsub = data[off:][:length]
		case "GPOS": f.gpos = data[off:][:length]
		case "GDEF": f.gdef = data[off:][:length]
		case "head": f.upem = f32(u16be(data, off + 18))
		}
	}
	a, d, g: c.int
	stbtt.GetFontVMetrics(&f.info, &a, &d, &g)
	f.ascent, f.descent = f32(a), f32(d)
	if f.upem <= 0 do f.upem = 1000
	f.ok = true
	return
}

// The Devanagari font, loaded on first use. False when there is none.
@(private = "file")
shape_font_ready :: proc() -> bool {
	if shape_font_tried do return shape_font.ok
	shape_font_tried = true
	for p in script_fonts({0x0915}, "sa") {
		if !os.exists(p) do continue
		shape_font = font_load(p)
		if shape_font.ok do break
	}
	return shape_font.ok
}

// Whether a string needs the shaper (it has Devanagari letters, and there is a font).
needs_shaping :: proc(s: string) -> bool {
	for r in s do if r >= 0x0900 && r <= 0x097F do return shape_font_ready()
	return false
}

// ---------------------------------------------------------------------------
// OpenType common tables

@(private = "file")
coverage_index :: proc(t: []u8, off: int, g: int) -> int {
	switch u16be(t, off) {
	case 1:
		n := u16be(t, off + 2)
		lo, hi := 0, n - 1
		for lo <= hi {
			mid := (lo + hi) / 2
			v := u16be(t, off + 4 + 2 * mid)
			if v == g do return mid
			if v < g do lo = mid + 1
			else do hi = mid - 1
		}
	case 2:
		n := u16be(t, off + 2)
		lo, hi := 0, n - 1
		for lo <= hi {
			mid := (lo + hi) / 2
			r := off + 4 + 6 * mid
			s, e := u16be(t, r), u16be(t, r + 2)
			if g < s do hi = mid - 1
			else if g > e do lo = mid + 1
			else do return u16be(t, r + 4) + g - s
		}
	}
	return -1
}

@(private = "file")
class_of :: proc(t: []u8, off: int, g: int) -> int {
	if off <= 0 do return 0
	switch u16be(t, off) {
	case 1:
		start, n := u16be(t, off + 2), u16be(t, off + 4)
		if g >= start && g < start + n do return u16be(t, off + 6 + 2 * (g - start))
	case 2:
		n := u16be(t, off + 2)
		lo, hi := 0, n - 1
		for lo <= hi {
			mid := (lo + hi) / 2
			r := off + 4 + 6 * mid
			s, e := u16be(t, r), u16be(t, r + 2)
			if g < s do hi = mid - 1
			else if g > e do lo = mid + 1
			else do return u16be(t, r + 4)
		}
	}
	return 0
}

// GDEF: 1 base, 2 ligature, 3 mark, 4 component; 0 unknown.
@(private = "file")
glyph_class :: proc(g: int) -> int {
	t := shape_font.gdef
	if len(t) == 0 do return 0
	return class_of(t, u16be(t, 4), g)
}

@(private = "file")
mark_attach_class :: proc(g: int) -> int {
	t := shape_font.gdef
	if len(t) == 0 do return 0
	return class_of(t, u16be(t, 10), g)
}

@(private = "file")
in_mark_set :: proc(set: int, g: int) -> bool {
	t := shape_font.gdef
	if len(t) < 14 || u16be(t, 2) < 2 do return false // GDEF 1.2 has mark glyph sets
	sets := u16be(t, 12)
	if sets == 0 || set >= u16be(t, sets + 2) do return false
	cov := sets + u32be(t, sets + 4 + 4 * set)
	return coverage_index(t, cov, g) >= 0
}

// ---------------------------------------------------------------------------
// The glyph buffer

@(private = "file")
Sg :: struct {
	gid:      int,
	cls:      Dclass, // the Devanagari class of the character it came from
	mask:     u32,
	syllable: int,
	x_adv, x_off, y_off: i32, // font units (GPOS adds to them)
	attach:   int, // a mark: the glyph it hangs on (-1: none)
	ax, ay:   i32, // and the anchor offset from that glyph
}

@(private = "file")
Dclass :: enum u8 { Other, Consonant, Ra, Nukta, Halant, Vowel, Matra, Pre_Matra, Modifier, Zwj, Zwnj }

@(private = "file")
dclass :: proc(r: rune) -> Dclass {
	switch r {
	case 0x0930: return .Ra
	case 0x0915 ..= 0x0939, 0x0958 ..= 0x095F, 0x0978 ..= 0x097F: return .Consonant
	case 0x093C: return .Nukta
	case 0x094D: return .Halant
	case 0x0904 ..= 0x0914, 0x0960, 0x0961, 0x0972 ..= 0x0977: return .Vowel
	case 0x093F, 0x094E: return .Pre_Matra
	case 0x093A, 0x093B, 0x093E, 0x0940 ..= 0x094C, 0x094F, 0x0955 ..= 0x0957, 0x0962, 0x0963: return .Matra
	case 0x0900 ..= 0x0903: return .Modifier
	case 0x200D: return .Zwj
	case 0x200C: return .Zwnj
	}
	return .Other
}

is_cons :: proc(c: Dclass) -> bool { return c == .Consonant || c == .Ra }

// Feature mask bits.
@(private = "file") M_GLOBAL :: u32(1)
@(private = "file") M_RPHF :: u32(2)
@(private = "file") M_HALF :: u32(4)
@(private = "file") M_BLWF :: u32(8)

// ---------------------------------------------------------------------------
// Lookups

@(private = "file")
Lk :: struct { t: []u8, off: int, type, flag, mfs: int, gpos: bool }

@(private = "file")
lookup_at :: proc(t: []u8, index: int, gpos: bool) -> (lk: Lk, ok: bool) {
	list := u16be(t, 8)
	if list == 0 || index >= u16be(t, list) do return
	off := list + u16be(t, list + 2 + 2 * index)
	lk = {t = t, off = off, type = u16be(t, off), flag = u16be(t, off + 2), gpos = gpos}
	if lk.flag & 0x10 != 0 do lk.mfs = u16be(t, off + 6 + 2 * u16be(t, off + 4))
	return lk, true
}

// Whether lookup flags make it pass over glyph g.
@(private = "file")
skips :: proc(lk: Lk, g: int) -> bool {
	cls := glyph_class(g)
	if cls == 1 && lk.flag & 2 != 0 do return true
	if cls == 2 && lk.flag & 4 != 0 do return true
	if cls == 3 {
		if lk.flag & 8 != 0 do return true
		if lk.flag & 0x10 != 0 do return !in_mark_set(lk.mfs, g)
		if want := lk.flag >> 8; want != 0 && mark_attach_class(g) != want do return true
	}
	return false
}

@(private = "file")
next_of :: proc(buf: []Sg, lk: Lk, i: int) -> int {
	for j := i + 1; j < len(buf); j += 1 do if !skips(lk, buf[j].gid) do return j
	return -1
}
@(private = "file")
prev_of :: proc(buf: []Sg, lk: Lk, i: int) -> int {
	for j := i - 1; j >= 0; j -= 1 do if !skips(lk, buf[j].gid) do return j
	return -1
}

// A sequence to match: glyph ids, classes of a class table, or coverages.
@(private = "file")
Seq :: struct { kind: int, t: []u8, arr, count, base, classdef: int }

@(private = "file")
seq_ok :: proc(s: Seq, k: int, g: int) -> bool {
	v := u16be(s.t, s.arr + 2 * k)
	switch s.kind {
	case 0: return g == v
	case 1: return class_of(s.t, s.classdef, g) == v
	}
	return coverage_index(s.t, s.base + v, g) >= 0
}

// Matches the input (after its first glyph, at i), backtrack and lookahead;
// positions: where the input glyphs are.
@(private = "file")
match_context :: proc(buf: []Sg, lk: Lk, mask: u32, i: int, input: Seq, input_from: int, back, ahead: Seq) -> (positions: [dynamic]int, ok: bool) {
	positions = make([dynamic]int, 0, 8, context.temp_allocator)
	append(&positions, i)
	j := i
	for k in input_from ..< input.count {
		j = next_of(buf, lk, j)
		if j < 0 || buf[j].mask & mask == 0 || !seq_ok(input, k, buf[j].gid) do return
		append(&positions, j)
	}
	b := i
	for k in 0 ..< back.count {
		b = prev_of(buf, lk, b)
		if b < 0 || !seq_ok(back, k, buf[b].gid) do return
	}
	a := j
	for k in 0 ..< ahead.count {
		a = next_of(buf, lk, a)
		if a < 0 || !seq_ok(ahead, k, buf[a].gid) do return
	}
	return positions, true
}

@(private = "file")
Shaper :: struct {
	buf:   [dynamic]Sg,
	depth: int,
}

// Runs the nested lookups of a context match.
@(private = "file")
apply_records :: proc(s: ^Shaper, lk: Lk, positions: [dynamic]int, recs, nrec: int, mask: u32) {
	pos := positions
	for r in 0 ..< nrec {
		si := u16be(lk.t, recs + 4 * r)
		li := u16be(lk.t, recs + 4 * r + 2)
		if si >= len(pos) do continue
		before := len(s.buf)
		at := pos[si]
		if sub, ok := lookup_at(lk.t, li, lk.gpos); ok {
			s.depth += 1
			if s.depth < 8 do apply_lookup_once(s, sub, at, mask)
			s.depth -= 1
		}
		if d := len(s.buf) - before; d != 0 do for &p in pos do if p > at do p += d
	}
}

// Context (GSUB 5, GPOS 7) and chained context (GSUB 6, GPOS 8) subtables.
@(private = "file")
apply_context :: proc(s: ^Shaper, lk: Lk, st: int, i: int, mask: u32, chained: bool) -> bool {
	t := lk.t
	buf := s.buf[:]
	g := buf[i].gid
	none := Seq{t = t}
	switch u16be(t, st) {
	case 1, 2:
		format := u16be(t, st)
		ci := coverage_index(t, st + u16be(t, st + 2), g)
		if ci < 0 do return false
		set_idx := ci
		cls_in, cls_back, cls_ahead := 0, 0, 0
		sets: int
		if format == 2 {
			if chained {
				cls_back, cls_in, cls_ahead = st + u16be(t, st + 4), st + u16be(t, st + 6), st + u16be(t, st + 8)
				sets = st + 10
			} else {
				cls_in = st + u16be(t, st + 4)
				sets = st + 6
			}
			set_idx = class_of(t, cls_in, g)
		} else do sets = st + 4
		if set_idx >= u16be(t, sets) do return false
		so := u16be(t, sets + 2 + 2 * set_idx)
		if so == 0 do return false
		set := st + so
		kind := format == 2 ? 1 : 0
		for r in 0 ..< u16be(t, set) {
			rule := set + u16be(t, set + 2 + 2 * r)
			p := rule
			back, ahead := none, none
			if chained {
				back = {kind = kind, t = t, arr = p + 2, count = u16be(t, p), classdef = cls_back}
				p += 2 + 2 * back.count
			}
			in_count := u16be(t, p)
			nrec_pos: int
			input := Seq{kind = kind, t = t, count = in_count, classdef = cls_in}
			if chained {
				input.arr = p + 2 - 2 // components start at index 1
				p += 2 + 2 * max(in_count - 1, 0)
				ahead = {kind = kind, t = t, arr = p + 2, count = u16be(t, p), classdef = cls_ahead}
				p += 2 + 2 * ahead.count
				nrec_pos = p
			} else {
				nrec := u16be(t, p + 2)
				input.arr = p + 4 - 2
				_ = nrec
				nrec_pos = p + 2
				p += 4 + 2 * max(in_count - 1, 0)
			}
			positions, ok := match_context(buf, lk, mask, i, input, 1, back, ahead)
			if !ok do continue
			if chained do apply_records(s, lk, positions, nrec_pos + 2, u16be(t, nrec_pos), mask)
			else do apply_records(s, lk, positions, p, u16be(t, nrec_pos), mask)
			return true
		}
	case 3:
		if chained {
			p := st + 2
			back := Seq{kind = 2, t = t, arr = p + 2, count = u16be(t, p), base = st}
			p += 2 + 2 * back.count
			input := Seq{kind = 2, t = t, arr = p + 2, count = u16be(t, p), base = st}
			p += 2 + 2 * input.count
			ahead := Seq{kind = 2, t = t, arr = p + 2, count = u16be(t, p), base = st}
			p += 2 + 2 * ahead.count
			if input.count == 0 || !seq_ok(input, 0, g) do return false
			positions, ok := match_context(buf, lk, mask, i, input, 1, back, ahead)
			if !ok do return false
			apply_records(s, lk, positions, p + 2, u16be(t, p), mask)
			return true
		}
		count, nrec := u16be(t, st + 2), u16be(t, st + 4)
		input := Seq{kind = 2, t = t, arr = st + 6, count = count, base = st}
		if count == 0 || !seq_ok(input, 0, g) do return false
		positions, ok := match_context(buf, lk, mask, i, input, 1, none, none)
		if !ok do return false
		apply_records(s, lk, positions, st + 6 + 2 * count, nrec, mask)
		return true
	}
	return false
}

// ---------------------------------------------------------------------------
// GSUB

@(private = "file")
apply_gsub_sub :: proc(s: ^Shaper, lk: Lk, type: int, st: int, i: int, mask: u32) -> bool {
	t := lk.t
	g := s.buf[i].gid
	switch type {
	case 1:
		ci := coverage_index(t, st + u16be(t, st + 2), g)
		if ci < 0 do return false
		if u16be(t, st) == 1 do s.buf[i].gid = (g + i16be(t, st + 4)) & 0xffff
		else do s.buf[i].gid = u16be(t, st + 6 + 2 * ci)
		return true
	case 2, 3: // multiple; alternate: the first alternate
		ci := coverage_index(t, st + u16be(t, st + 2), g)
		if ci < 0 || ci >= u16be(t, st + 4) do return false
		seq := st + u16be(t, st + 6 + 2 * ci)
		n := u16be(t, seq)
		if type == 3 {
			if n > 0 do s.buf[i].gid = u16be(t, seq + 2)
			return true
		}
		if n == 0 { ordered_remove(&s.buf, i); return true }
		s.buf[i].gid = u16be(t, seq + 2)
		for k in 1 ..< n {
			x := s.buf[i]
			x.gid = u16be(t, seq + 2 + 2 * k)
			inject_at(&s.buf, i + k, x)
		}
		return true
	case 4:
		ci := coverage_index(t, st + u16be(t, st + 2), g)
		if ci < 0 || ci >= u16be(t, st + 4) do return false
		set := st + u16be(t, st + 6 + 2 * ci)
		for l in 0 ..< u16be(t, set) {
			lig := set + u16be(t, set + 2 + 2 * l)
			comp := u16be(t, lig + 2)
			parts := make([dynamic]int, 0, comp, context.temp_allocator)
			j := i
			ok := true
			for k in 1 ..< comp {
				j = next_of(s.buf[:], lk, j)
				if j < 0 || s.buf[j].mask & mask == 0 || s.buf[j].gid != u16be(t, lig + 4 + 2 * (k - 1)) { ok = false; break }
				append(&parts, j)
			}
			if !ok do continue
			s.buf[i].gid = u16be(t, lig)
			for k := len(parts) - 1; k >= 0; k -= 1 do ordered_remove(&s.buf, parts[k])
			return true
		}
	case 5: return apply_context(s, lk, st, i, mask, false)
	case 6: return apply_context(s, lk, st, i, mask, true)
	case 7:
		return apply_gsub_sub(s, lk, u16be(t, st + 2), st + u32be(t, st + 4), i, mask)
	}
	return false
}

// ---------------------------------------------------------------------------
// GPOS

@(private = "file")
value_len :: proc(format: int) -> int { return 2 * int(card(transmute(bit_set[0 ..< 16; u16])u16(format))) }

@(private = "file")
apply_value :: proc(t: []u8, base, off, format: int, g: ^Sg) {
	p := off
	if format & 1 != 0 { g.x_off += i32(i16be(t, p)); p += 2 }
	if format & 2 != 0 { g.y_off += i32(i16be(t, p)); p += 2 }
	if format & 4 != 0 { g.x_adv += i32(i16be(t, p)); p += 2 }
	_ = base
}

@(private = "file")
anchor :: proc(t: []u8, off: int) -> (x, y: i32) { return i32(i16be(t, off + 2)), i32(i16be(t, off + 4)) }

@(private = "file")
apply_gpos_sub :: proc(s: ^Shaper, lk: Lk, type: int, st: int, i: int, mask: u32) -> bool {
	t := lk.t
	buf := s.buf[:]
	g := buf[i].gid
	switch type {
	case 1:
		ci := coverage_index(t, st + u16be(t, st + 2), g)
		if ci < 0 do return false
		vf := u16be(t, st + 4)
		if u16be(t, st) == 1 do apply_value(t, st, st + 6, vf, &buf[i])
		else do apply_value(t, st, st + 8 + ci * value_len(vf), vf, &buf[i])
		return true
	case 2:
		ci := coverage_index(t, st + u16be(t, st + 2), g)
		if ci < 0 do return false
		j := next_of(buf, lk, i)
		if j < 0 do return false
		vf1, vf2 := u16be(t, st + 4), u16be(t, st + 6)
		l1, l2 := value_len(vf1), value_len(vf2)
		if u16be(t, st) == 1 {
			if ci >= u16be(t, st + 8) do return false
			set := st + u16be(t, st + 10 + 2 * ci)
			for k in 0 ..< u16be(t, set) {
				rec := set + 2 + k * (2 + l1 + l2)
				if u16be(t, rec) == buf[j].gid {
					apply_value(t, set, rec + 2, vf1, &buf[i])
					apply_value(t, set, rec + 2 + l1, vf2, &buf[j])
					return true
				}
			}
			return false
		}
		c1 := class_of(t, st + u16be(t, st + 8), g)
		c2 := class_of(t, st + u16be(t, st + 10), buf[j].gid)
		n1, n2 := u16be(t, st + 12), u16be(t, st + 14)
		if c1 >= n1 || c2 >= n2 do return false
		rec := st + 16 + (c1 * n2 + c2) * (l1 + l2)
		apply_value(t, st, rec, vf1, &buf[i])
		apply_value(t, st, rec + l1, vf2, &buf[j])
		return true
	case 4, 5, 6: // mark to base / ligature / mark
		mi := coverage_index(t, st + u16be(t, st + 2), g)
		if mi < 0 do return false
		// The glyph it attaches to: the previous non-mark (to base, ligature), or the previous mark (to mark).
		j := -1
		for k := i - 1; k >= 0; k -= 1 {
			c := glyph_class(buf[k].gid)
			if type == 6 { if !skips(lk, buf[k].gid) { j = k; break } } else if c != 3 { j = k; break }
		}
		if j < 0 || (type == 6 && glyph_class(buf[j].gid) != 3) do return false
		bi := coverage_index(t, st + u16be(t, st + 4), buf[j].gid)
		if bi < 0 do return false
		classes := u16be(t, st + 6)
		marks := st + u16be(t, st + 8)
		bases := st + u16be(t, st + 10)
		if mi >= u16be(t, marks) do return false
		mrec := marks + 2 + 4 * mi
		mclass := u16be(t, mrec)
		mx, my := anchor(t, marks + u16be(t, mrec + 2))
		aoff: int
		if type == 5 {
			if bi >= u16be(t, bases) do return false
			la := bases + u16be(t, bases + 2 + 2 * bi)
			comps := u16be(t, la)
			if comps == 0 do return false
			aoff = u16be(t, la + 2 + 2 * ((comps - 1) * classes + mclass)) // the last component
			if aoff == 0 do return false
			aoff += la
		} else {
			if bi >= u16be(t, bases) do return false
			aoff = u16be(t, bases + 2 + 2 * (bi * classes + mclass))
			if aoff == 0 do return false
			aoff += bases
		}
		bx, by := anchor(t, aoff)
		buf[i].attach = j
		buf[i].ax, buf[i].ay = bx - mx, by - my
		return true
	case 7: return apply_context(s, lk, st, i, mask, false)
	case 8: return apply_context(s, lk, st, i, mask, true)
	case 9:
		return apply_gpos_sub(s, lk, u16be(t, st + 2), st + u32be(t, st + 4), i, mask)
	}
	return false
}

// One lookup at position i (also nested from a context).
@(private = "file")
apply_lookup_once :: proc(s: ^Shaper, lk: Lk, i: int, mask: u32) -> bool {
	if i < 0 || i >= len(s.buf) || skips(lk, s.buf[i].gid) do return false
	n := u16be(lk.t, lk.off + 4)
	for k in 0 ..< n {
		st := lk.off + u16be(lk.t, lk.off + 6 + 2 * k)
		ok := lk.gpos ? apply_gpos_sub(s, lk, lk.type, st, i, mask) : apply_gsub_sub(s, lk, lk.type, st, i, mask)
		if ok do return true
	}
	return false
}

// A lookup over the whole buffer, at the glyphs that have `mask`.
@(private = "file")
apply_lookup :: proc(s: ^Shaper, lk: Lk, mask: u32) {
	for i := 0; i < len(s.buf); i += 1 {
		if s.buf[i].mask & mask == 0 do continue
		before := len(s.buf)
		if apply_lookup_once(s, lk, i, mask) {
			if d := len(s.buf) - before; d > 0 do i += d // past glyphs a multiple substitution made
		}
	}
}

// The lookups of features (tags) for the script, by lookup index, each with
// the mask of its feature.
@(private = "file")
Feat :: struct { tag: string, mask: u32 }

@(private = "file")
run_features :: proc(s: ^Shaper, t: []u8, gpos: bool, feats: []Feat) {
	if len(t) < 10 do return
	scripts := u16be(t, 4)
	feature_list := u16be(t, 6)
	// The script: dev2, else deva, else DFLT, else latn.
	langsys := -1
	for want in ([]string{"dev2", "deva", "DFLT", "latn"}) {
		for k in 0 ..< u16be(t, scripts) {
			rec := scripts + 2 + 6 * k
			if string(t[rec:][:4]) == want {
				sc := scripts + u16be(t, rec + 4)
				if d := u16be(t, sc); d != 0 do langsys = sc + d
				break
			}
		}
		if langsys >= 0 do break
	}
	if langsys < 0 do return
	Item :: struct { lookup: int, mask: u32 }
	items := make([dynamic]Item, context.temp_allocator)
	for k in 0 ..< u16be(t, langsys + 4) {
		fi := u16be(t, langsys + 6 + 2 * k)
		rec := feature_list + 2 + 6 * fi
		tag := string(t[rec:][:4]) if rec + 6 <= len(t) else ""
		for f in feats {
			if f.tag != tag do continue
			fo := feature_list + u16be(t, rec + 4)
			for l in 0 ..< u16be(t, fo + 2) do append(&items, Item{u16be(t, fo + 4 + 2 * l), f.mask})
		}
	}
	slice.sort_by(items[:], proc(a, b: Item) -> bool { return a.lookup < b.lookup })
	for it in items {
		if lk, ok := lookup_at(t, it.lookup, gpos); ok do apply_lookup(s, lk, it.mask)
	}
}

// ---------------------------------------------------------------------------
// Devanagari syllables and reordering

@(private = "file")
gsub_stage :: proc(s: ^Shaper, feats: ..Feat) { run_features(s, shape_font.gsub, false, feats) }

@(private = "file")
syllables :: proc(buf: []Sg) {
	n := len(buf)
	syl := 0
	i := 0
	for i < n {
		syl += 1
		start := i
		c := buf[i].cls
		if is_cons(c) {
			// (C [N] H [ZWJ|ZWNJ])* C [N]
			for {
				i += 1
				if i < n && buf[i].cls == .Nukta do i += 1
				if i + 1 < n && buf[i].cls == .Halant {
					j := i + 1
					if j < n && (buf[j].cls == .Zwj || buf[j].cls == .Zwnj) do j += 1
					if j < n && is_cons(buf[j].cls) { i = j; continue }
				}
				break
			}
		} else if c == .Vowel {
			i += 1
		} else {
			i += 1
			for k in start ..< i do buf[k].syllable = syl
			continue
		}
		// Vowel signs, nukta, virama, modifiers.
		for i < n && (buf[i].cls == .Matra || buf[i].cls == .Pre_Matra || buf[i].cls == .Nukta || buf[i].cls == .Halant || buf[i].cls == .Modifier || buf[i].cls == .Zwj) do i += 1
		for k in start ..< i do buf[k].syllable = syl
	}
}

// Masks and the initial reordering of one syllable [a, b).
@(private = "file")
initial_reorder :: proc(buf: []Sg, a, b: int) {
	if !is_cons(buf[a].cls) do return
	// Consonants of the cluster.
	cons := make([dynamic]int, 0, 8, context.temp_allocator)
	for k in a ..< b do if is_cons(buf[k].cls) do append(&cons, k)
	if len(cons) == 0 do return
	base := cons[len(cons) - 1]
	// A final Ra after a virama: below-base (rakar); the base is the one before.
	if len(cons) >= 2 && buf[base].cls == .Ra && base > a && buf[base - 1].cls == .Halant {
		buf[base - 1].mask |= M_BLWF
		buf[base].mask |= M_BLWF
		base = cons[len(cons) - 2]
	}
	// Reph: Ra + virama at the start, before another consonant.
	reph := buf[a].cls == .Ra && a + 2 < b && buf[a + 1].cls == .Halant && len(cons) >= 2 && cons[1] < b && a != base
	if reph { buf[a].mask |= M_RPHF; buf[a + 1].mask |= M_RPHF }
	// Half forms: consonants (and their viramas) before the base, after the reph.
	for k in (reph ? a + 2 : a) ..< base do buf[k].mask |= M_HALF
	// The pre-base vowel sign to the start (after the reph).
	to := reph ? a + 2 : a
	for k in base + 1 ..< b do if buf[k].cls == .Pre_Matra {
		m := buf[k]
		copy(buf[to + 1:k + 1], buf[to:k])
		buf[to] = m
		break
	}
}

// After the basic features: the reph (now one glyph with the rphf mask) goes
// after the vowel signs, before the vowel modifiers.
@(private = "file")
final_reorder :: proc(buf: []Sg) {
	i := 0
	for i < len(buf) {
		syl := buf[i].syllable
		j := i
		for j < len(buf) && buf[j].syllable == syl do j += 1
		if buf[i].mask & M_RPHF != 0 && buf[i].cls == .Ra && j - i > 1 {
			to := j - 1
			for to > i && buf[to].cls == .Modifier do to -= 1
			if to > i {
				r := buf[i]
				copy(buf[i:to], buf[i + 1:to + 1])
				buf[to] = r
			}
		}
		i = j
	}
}

// ---------------------------------------------------------------------------
// Shaping, with a cache

Shaped :: struct { gid: int, x, y: f32 } // position in font units (y up)

@(private = "file") shape_cache: map[string][]Shaped
@(private = "file") shape_widths: map[string]f32

@(private = "file")
shape_uncached :: proc(text: string) -> (out: []Shaped, width: f32) {
	s: Shaper
	s.buf = make([dynamic]Sg, 0, len(text), context.temp_allocator)
	for r in text {
		gid := int(stbtt.FindGlyphIndex(&shape_font.info, r))
		append(&s.buf, Sg{gid = gid, cls = dclass(r), mask = M_GLOBAL, attach = -1})
	}
	syllables(s.buf[:])
	i := 0
	for i < len(s.buf) {
		j := i
		for j < len(s.buf) && s.buf[j].syllable == s.buf[i].syllable do j += 1
		initial_reorder(s.buf[:], i, j)
		i = j
	}
	gsub_stage(&s, {"locl", M_GLOBAL}, {"ccmp", M_GLOBAL})
	gsub_stage(&s, {"nukt", M_GLOBAL}, {"akhn", M_GLOBAL})
	gsub_stage(&s, {"rphf", M_RPHF})
	gsub_stage(&s, {"rkrf", M_GLOBAL})
	gsub_stage(&s, {"blwf", M_BLWF})
	gsub_stage(&s, {"half", M_HALF})
	gsub_stage(&s, {"pstf", M_GLOBAL}, {"vatu", M_GLOBAL}, {"cjct", M_GLOBAL})
	final_reorder(s.buf[:])
	gsub_stage(&s, {"pres", M_GLOBAL}, {"abvs", M_GLOBAL}, {"blws", M_GLOBAL}, {"psts", M_GLOBAL}, {"haln", M_GLOBAL}, {"calt", M_GLOBAL}, {"liga", M_GLOBAL}, {"clig", M_GLOBAL})
	// Advances, then GPOS.
	for &g in s.buf {
		adv, lsb: c.int
		stbtt.GetGlyphHMetrics(&shape_font.info, c.int(g.gid), &adv, &lsb)
		g.x_adv = i32(adv)
	}
	run_features(&s, shape_font.gpos, true, {{"kern", M_GLOBAL}, {"dist", M_GLOBAL}, {"abvm", M_GLOBAL}, {"blwm", M_GLOBAL}, {"mark", M_GLOBAL}, {"mkmk", M_GLOBAL}})
	out = make([]Shaped, len(s.buf))
	pen: f32
	for g, k in s.buf {
		if g.attach >= 0 && g.attach < k {
			b := out[g.attach]
			out[k] = {g.gid, b.x + f32(g.ax), b.y + f32(g.ay)}
		} else {
			out[k] = {g.gid, pen + f32(g.x_off), f32(g.y_off)}
		}
		pen += f32(g.x_adv)
	}
	return out, pen
}

@(private = "file")
shaped :: proc(text: string) -> ([]Shaped, f32) {
	if g, ok := shape_cache[text]; ok do return g, shape_widths[text]
	if len(shape_cache) > 4000 {
		for k, v in shape_cache { delete(k); delete(v) }
		clear(&shape_cache)
		clear(&shape_widths)
	}
	g, w := shape_uncached(text)
	key := strings.clone(text)
	shape_cache[key] = g
	shape_widths[key] = w
	return g, w
}

@(private = "file")
scale_for :: proc(size: f32) -> f32 { return size / (shape_font.ascent - shape_font.descent) }

// The width of shaped text at `size` px.
shape_width :: proc(text: string, size: f32) -> f32 {
	_, w := shaped(text)
	return w * scale_for(size)
}

// Glyph pictures, per glyph and pixel size: alpha in a texture.
@(private = "file")
Glyph_Pic :: struct { tex: rl.Texture2D, xoff, yoff: f32 }
@(private = "file") glyph_pics: map[[2]i32]Glyph_Pic

// Draws shaped text with its top at y (as raylib's text).
shape_draw :: proc(text: string, x, y, size: f32, color: rl.Color) {
	glyphs, _ := shaped(text)
	sc := scale_for(size)
	baseline := y + shape_font.ascent * sc
	px_size := i32(size * 4)
	for g in glyphs {
		key := [2]i32{i32(g.gid), px_size}
		pic, ok := glyph_pics[key]
		if !ok {
			w, h, xo, yo: c.int
			bmp := stbtt.GetGlyphBitmap(&shape_font.info, sc, sc, c.int(g.gid), &w, &h, &xo, &yo)
			if bmp != nil && w > 0 && h > 0 {
				px := make([]u8, int(w * h * 2), context.temp_allocator)
				for k in 0 ..< int(w * h) { px[2 * k] = 255; px[2 * k + 1] = bmp[k] }
				img := rl.Image{data = raw_data(px), width = w, height = h, mipmaps = 1, format = .UNCOMPRESSED_GRAY_ALPHA}
				pic.tex = rl.LoadTextureFromImage(img)
				rl.SetTextureFilter(pic.tex, .BILINEAR)
			}
			if bmp != nil do stbtt.FreeBitmap(bmp, nil)
			pic.xoff, pic.yoff = f32(xo), f32(yo)
			glyph_pics[key] = pic
		}
		if pic.tex.id == 0 do continue
		rl.DrawTexture(pic.tex, i32(x + g.x * sc + pic.xoff + 0.5), i32(baseline - g.y * sc + pic.yoff + 0.5), color)
	}
}

// The glyph ids text shapes to (selftests).
shape_glyphs :: proc(text: string) -> []int {
	if !needs_shaping(text) do return nil
	glyphs, _ := shaped(text)
	out := make([]int, len(glyphs), context.temp_allocator)
	for g, i in glyphs do out[i] = g.gid
	return out
}

shape_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	if !shape_font_ready() do return // no Devanagari font on this machine
	gid :: proc(r: rune) -> int { return int(stbtt.FindGlyphIndex(&shape_font.info, r)) }
	// कि: the i-sign moves before the consonant.
	ki := shape_glyphs("कि")
	// क्ष: a conjunct, one glyph (akhn), not क ् ष.
	ksa := shape_glyphs("क्ष")
	// धर्म: reph; र and ् are gone as separate letters.
	dharma := shape_glyphs("धर्म")
	ok1 := len(ki) == 2 && ki[1] == gid('क') && ki[0] != gid('क')
	ok2 := len(ksa) == 1
	ok3 := len(dharma) == 3 && dharma[0] == gid('ध') && dharma[1] == gid('म')
	check(failures, ok1 && ok2 && ok3, "Devanagari shaping: कि reorders (%v), क्ष is one glyph (%v), धर्म has a reph after म (%v)", ki, ksa, dharma)
}
