package ozone

// The interface font: one raylib font made of the letters the interface can
// show. Its letters come from the first font file that has them: the main
// font (the language's own, else the theme's, else a monospace system font),
// then system fonts for other scripts (script_fonts, lang.odin). So the
// names in the Language menu (日本語, Русский, 한국어) show in every
// language, as do the letters of a translation the main font lacks.

import "core:os"
import "core:slice"
import rl "vendor:raylib"
import stbtt "vendor:stb/truetype"

@(private = "file")
Font_File :: struct {
	data: []u8, // a plain font file (the first font of a .ttc collection)
	info: stbtt.fontinfo,
}

@(private = "file")
font_file_open :: proc(path: string) -> (f: Font_File, ok: bool) {
	if path == "" do return
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	if len(data) >= 4 && string(data[:4]) == "ttcf" {
		data = ttc_first_font(data, context.temp_allocator)
		if data == nil do return
	}
	f.data = data
	if !stbtt.InitFont(&f.info, raw_data(data), 0) do return
	return f, true
}

// The font for `wanted` letters at `size` px: from the first of `main_names`
// that opens, and letters it lacks from the first of `fallback_names` that
// has them. ok: false when no main font opened.
build_ui_font :: proc(main_names, fallback_names: []string, wanted: []rune, size: i32) -> (font: rl.Font, ok: bool) {
	files := make([dynamic]Font_File, context.temp_allocator)
	for name in main_names do if f, fok := font_file_open(name); fok { append(&files, f); break }
	if len(files) == 0 do return
	// Each letter's font: the main one if it has it, else the first fallback with it.
	owner := make([]int, len(wanted), context.temp_allocator)
	opened := make(map[string]int, context.temp_allocator) // fallback path -> files index (-1: doesn't open)
	for r, i in wanted {
		owner[i] = 0 // letters no font has: the main font (raylib draws its "?")
		if stbtt.FindGlyphIndex(&files[0].info, r) != 0 do continue
		for name in fallback_names {
			k, seen := opened[name]
			if !seen {
				k = -1
				if f, fok := font_file_open(name); fok { append(&files, f); k = len(files) - 1 }
				opened[name] = k
			}
			if k >= 0 && stbtt.FindGlyphIndex(&files[k].info, r) != 0 { owner[i] = k; break }
		}
	}
	// Each font's letters drawn by raylib, then one atlas for all of them.
	all := make([dynamic]rl.GlyphInfo, context.temp_allocator)
	for &f, k in files {
		cps := make([dynamic]rune, context.temp_allocator)
		for r, i in wanted do if owner[i] == k do append(&cps, r)
		if len(cps) == 0 do continue
		n: i32
		g := rl.LoadFontData(raw_data(f.data), i32(len(f.data)), size, raw_data(cps), i32(len(cps)), .DEFAULT, &n)
		if g == nil do continue
		append(&all, ..g[:n])
		rl.MemFree(g) // the letters' images now belong to `all`
	}
	if len(all) == 0 do return
	glyphs := ([^]rl.GlyphInfo)(rl.MemAlloc(u32(len(all) * size_of(rl.GlyphInfo)))) // freed by UnloadFont
	copy(glyphs[:len(all)], all[:])
	PADDING :: 4
	recs: [^]rl.Rectangle
	atlas := rl.GenImageFontAtlas(glyphs, &recs, i32(len(all)), size, PADDING, 0)
	font = {baseSize = size, glyphCount = i32(len(all)), glyphPadding = PADDING, texture = rl.LoadTextureFromImage(atlas), recs = recs, glyphs = glyphs}
	rl.UnloadImage(atlas)
	return font, true
}

// The letters the interface needs: ASCII, accented Latin and Cyrillic, a few symbols, the translation's
// letters and those of every language's name.
ui_letters :: proc() -> []rune {
	out := make([dynamic]rune, context.temp_allocator)
	for r in rune(32) ..= 126 do append(&out, r)
	for r in rune(0xA0) ..= 0x17F do append(&out, r) // Latin-1 and Latin Extended-A: accented letters in file names
	for r in rune(0x400) ..= 0x4FF do append(&out, r) // Cyrillic (Russian, Ukrainian: ґ є і ї, ...)
	for r in ([]rune{0x1A0, 0x1A1, 0x1AF, 0x1B0}) do append(&out, r) // Vietnamese ơ ư
	for r in rune(0x1EA0) ..= 0x1EF9 do append(&out, r) // and its letters with two accents (ế, ộ, ...)
	for r in rune(0x05D0) ..= 0x05EA do append(&out, r) // Hebrew letters, and Arabic in its drawn forms:
	for r in rune(0xFE70) ..= 0xFEFC do append(&out, r) // file names in these scripts show in any language
	add :: proc(out: ^[dynamic]rune, r: rune) { if r > 126 && !slice.contains(out[:], r) do append(out, r) }
	for r in ([]rune{'°', '×', '…', '→', '←', '↑', '↓', '–'}) do add(&out, r)
	for r in lang_runes do add(&out, r)
	for l in langs do for r in display_text(l.name) do add(&out, r) // as drawn (Arabic forms)
	return out[:]
}

// System fonts for the letters beyond the main font: for each language's
// name in its own language's style, then for the translation in use.
ui_fallback_fonts :: proc() -> []string {
	out := make([dynamic]string, context.temp_allocator)
	append(&out, ..script_fonts(lang_runes[:], lang_code))
	for l in langs {
		name_runes := make([dynamic]rune, context.temp_allocator)
		for r in l.name do append(&name_runes, r)
		append(&out, ..script_fonts(name_runes[:], l.code))
	}
	// Last: fonts with most scripts, for any letter still missing (Vietnamese
	// accents, rare Latin or Cyrillic letters the monospace font lacks).
	when ODIN_OS == .Windows {
		append(&out, "C:/Windows/Fonts/segoeui.ttf", "C:/Windows/Fonts/arial.ttf", "C:/Windows/Fonts/tahoma.ttf")
	} else when ODIN_OS == .Darwin {
		append(&out, "/System/Library/Fonts/Supplemental/Arial Unicode.ttf", "/System/Library/Fonts/Supplemental/Arial.ttf")
	} else {
		append(&out, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf")
	}
	return out[:]
}
