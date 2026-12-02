package ozone

// Languages of the interface. English is built in (the texts in the source
// are the English ones); every other language is a gettext .po file in a
// "lang" folder next to OzoneUV.exe (else in the settings folder, as for
// theme.ini). A .po file maps each English text (msgid) to its translation
// (msgstr), so it can be written in any .po editor (Poedit, Weblate, a text
// editor); lang/ozoneuv.pot lists every text, made by tools/potgen.
//
// tr(english) looks a text up. The panel's controls (panel_field, _check,
// _button, _choice, _section, _note, _slider, _number, ui_tip, set_status) call it
// themselves, so most texts need no tr() where they are written. A text
// without a translation (or a fuzzy one) stays English.
//
// The .po header names the language; two OzoneUV fields are optional:
//   "Language: ja\n"                  the code (also the file's name: ja.po)
//   "X-OzoneUV-Name: 日本語\n"          the name in the Language menu
//   "X-OzoneUV-Font: C:/Windows/Fonts/meiryo.ttc\n"   a font with its letters
//   "X-OzoneUV-Direction: rtl\n"     right to left, laid out mirrored (else
//                                     known by the code: ar, he, fa, ur...)
// Without a font of its own, a language whose letters the interface font
// lacks (Chinese, Japanese, Korean, Devanagari...) gets a system font that
// has them (lang_fonts). raylib draws each letter on its own: Devanagari is
// shaped by shape.odin and drawn from its font; Arabic letter forms and
// right-to-left runs are handled by bidi.odin.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

Lang_Info :: struct {
	code, name: string, // name: as shown in the Language menu
	path:       string,
}

langs: [dynamic]Lang_Info // the .po files found (English not included)
lang_code: string // the language in use; "" = English
lang_font: string // the language's own font (X-OzoneUV-Font), "" = none
lang_runes: [dynamic]rune // the letters its translations use beyond ASCII (for the font)
lang_version: int // changes when the language does (the font is reloaded)
lang_rtl: bool // the language is written right to left (Layout > Mirror layout: Automatic mirrors it)
ui_rtl: bool // the layout is mirrored now (panes.odin: ui_mirror_update)
@(private = "file") lang_table: map[string]string
@(private = "file") lang_arena: [dynamic]string // owned strings of the table

// The translation of an English text ("" and unknown texts stay as they are).
tr :: proc(english: string) -> string {
	if len(lang_table) == 0 || english == "" do return english
	if t, ok := lang_table[english]; ok do return t
	return english
}

// The folder the program lives in (not the folder it was started from; any
// letters in the path).
exe_dir :: proc(allocator := context.temp_allocator) -> string {
	if d, err := os.get_executable_directory(allocator); err == nil && d != "" do return d
	a := utf8_args()
	return filepath.dir(len(a) > 0 ? a[0] : os.args[0])
}

// The languages that come with OzoneUV are built into the program, so they
// work without a lang folder. A file with the same code in a lang folder wins.
@(private = "file") BUILTIN_PO := #load_directory("lang")
BUILTIN_PREFIX :: "builtin:"

// The folder for languages the user adds: lang/ in the settings folder (writable everywhere).
lang_user_dir :: proc(allocator := context.temp_allocator) -> string {
	dir, err := os.user_config_dir(allocator)
	if err != nil || dir == "" do return ""
	p, _ := filepath.join({dir, "OzoneUV", "lang"}, allocator)
	return p
}

// Where language files are looked for: lang/ next to the program, then in the settings folder.
lang_dirs :: proc(allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	if p, _ := filepath.join({exe_dir(allocator), "lang"}, allocator); os.exists(p) do append(&out, p)
	if p := lang_user_dir(allocator); p != "" && os.exists(p) do append(&out, p)
	return out[:]
}

@(private = "file")
lang_add_found :: proc(name, data, path: string) {
	if !strings.has_suffix(strings.to_lower(name, context.temp_allocator), ".po") do return
	h := po_header(data)
	code := h.code != "" ? h.code : strings.trim_suffix(name, filepath.ext(name))
	if code == "en" || code == "" do return
	for l in langs do if l.code == code do return
	// The name as written (put into display order when drawn: bidi.odin).
	append(&langs, Lang_Info{strings.clone(code), strings.clone(h.name != "" ? h.name : code), strings.clone(path)})
}

// Finds the language files (by code; the first folder wins, then the built-in
// ones), sorted by code. Runs again whenever the Language menu opens, so a
// file added meanwhile shows up.
lang_scan :: proc() {
	for l in langs { delete(l.code); delete(l.name); delete(l.path) }
	clear(&langs)
	for dir in lang_dirs() {
		files, err := os.read_all_directory_by_path(dir, context.temp_allocator)
		if err != nil do continue
		for f in files {
			if !strings.has_suffix(strings.to_lower(f.name, context.temp_allocator), ".po") do continue
			data, rerr := os.read_entire_file(f.fullpath, context.temp_allocator)
			if rerr == nil do lang_add_found(f.name, string(data), f.fullpath)
		}
	}
	for f in BUILTIN_PO do lang_add_found(f.name, string(f.data), strings.concatenate({BUILTIN_PREFIX, f.name}, context.temp_allocator))
	// The menu's order (after English): German, Finnish, the others by code, French last.
	slice.sort_by(langs[:], proc(a, b: Lang_Info) -> bool {
		rank :: proc(code: string) -> int {
			switch code { case "de": return 0; case "fi": return 1; case "fr": return 3 }
			return 2
		}
		ra, rb := rank(a.code), rank(b.code)
		return ra != rb ? ra < rb : a.code < b.code
	})
}

// A language file's text: from disk, or built in.
@(private = "file")
lang_read :: proc(path: string) -> (data: string, ok: bool) {
	if strings.has_prefix(path, BUILTIN_PREFIX) {
		for f in BUILTIN_PO do if f.name == path[len(BUILTIN_PREFIX):] do return string(f.data), true
		return "", false
	}
	d, err := os.read_entire_file(path, context.temp_allocator)
	return string(d), err == nil
}

// Language > Add a language: writes a starter file (every text, untranslated)
// into the user's lang folder if there is none yet, and opens the folder.
// Returns the starter file's path ("" if it couldn't be made).
lang_add_starter :: proc() -> string {
	dir := lang_user_dir()
	if dir == "" do return ""
	_ = os.make_directory_all(dir)
	path, _ := filepath.join({dir, "new_language.po"}, context.temp_allocator)
	if !os.exists(path) {
		pot := ""
		for f in BUILTIN_PO do if f.name == "ozoneuv.pot" do pot = string(f.data)
		if os.write_entire_file(path, transmute([]u8)pot) != nil do return ""
	}
	open_in_file_manager(dir)
	return path
}

// Shows a folder in Explorer / Finder / the Linux file manager (doesn't wait).
open_in_file_manager :: proc(dir: string) {
	cmd: []string
	when ODIN_OS == .Windows do cmd = {"explorer", dir}
	else when ODIN_OS == .Darwin do cmd = {"open", dir}
	else do cmd = {"xdg-open", dir}
	_, _ = os.process_start({command = cmd})
}

// Switches the interface to a language ("" or "en": English). problem: why
// it couldn't be read ("" if it was, or if it is English).
lang_set :: proc(code: string) -> (problem: string) {
	lang_clear()
	lang_version += 1
	if code == "" || code == "en" do return ""
	path := ""
	for l in langs do if l.code == code do path = l.path
	if path == "" && strings.has_suffix(strings.to_lower(code, context.temp_allocator), ".po") do path = code // a file named directly (autotests)
	if path == "" do return fmt.tprintf("no language file for \"%s\" in lang/", code)
	data, rok := lang_read(path)
	if !rok do return fmt.tprintf("can't read %s", path)
	h, n := lang_load_po(data)
	if n == 0 do return fmt.tprintf("%s has no translations", filepath.base(path))
	lang_code = strings.clone(h.code != "" ? h.code : code)
	// Right to left: as the file says (X-OzoneUV-Direction: rtl / ltr), else by the language code.
	switch h.dir {
	case "rtl": lang_rtl = true
	case "ltr": lang_rtl = false
	case:
		base := strings.to_lower(lang_code, context.temp_allocator)
		if i := strings.index_any(base, "_-"); i >= 0 do base = base[:i]
		switch base { case "ar", "he", "iw", "fa", "ur", "yi", "ps", "ckb", "dv", "sd", "ug": lang_rtl = true }
	}
	lang_font = strings.clone(h.font)
	return ""
}

@(private = "file")
lang_clear :: proc() {
	delete(lang_table)
	lang_table = {}
	for s in lang_arena do delete(s)
	clear(&lang_arena)
	clear(&lang_runes)
	delete(lang_code); lang_code = ""
	delete(lang_font); lang_font = ""
	lang_rtl = false
}

// The current language's name on its button ("English" for English).
lang_name :: proc() -> string {
	for l in langs do if l.code == lang_code do return l.name
	return "English"
}

// ---------------------------------------------------------------------------
// .po files: msgid "..." / msgstr "..." pairs, strings continued on the next
// lines, # comments ("#, fuzzy" marks an entry that isn't used yet).
// Plural entries use msgstr[0]; msgctxt is ignored.

Po_Header :: struct { code, name, font, dir: string } // temp-allocated

@(private = "file")
Po_Entry :: struct { id, str: string, fuzzy, plural: bool }

// Calls `each` for every entry (the header too: id "").
@(private = "file")
po_parse :: proc(text: string, each: proc(e: Po_Entry, user: rawptr), user: rawptr) {
	e: Po_Entry
	have := false
	target: ^strings.Builder
	id, str: strings.Builder
	strings.builder_init(&id, context.temp_allocator)
	strings.builder_init(&str, context.temp_allocator)
	flush :: proc(e: ^Po_Entry, have: ^bool, id, str: ^strings.Builder, each: proc(e: Po_Entry, user: rawptr), user: rawptr) {
		if have^ {
			e.id, e.str = strings.clone(strings.to_string(id^), context.temp_allocator), strings.clone(strings.to_string(str^), context.temp_allocator)
			each(e^, user)
		}
		e^ = {}
		have^ = false
		strings.builder_reset(id)
		strings.builder_reset(str)
	}
	fuzzy_next := false
	skip := false // msgctxt, msgid_plural, msgstr[1..]: read but not kept
	it := text
	for raw in strings.split_lines_iterator(&it) {
		line := strings.trim_space(raw)
		switch {
		case line == "":
		case strings.has_prefix(line, "#,"):
			if have do flush(&e, &have, &id, &str, each, user)
			if strings.contains(line, "fuzzy") do fuzzy_next = true
		case strings.has_prefix(line, "#"):
		case strings.has_prefix(line, "msgctxt"):
			if have do flush(&e, &have, &id, &str, each, user)
			skip = true
		case strings.has_prefix(line, "msgid_plural"):
			e.plural = true
			skip = true
		case strings.has_prefix(line, "msgid"):
			if have do flush(&e, &have, &id, &str, each, user)
			have = true
			e.fuzzy = fuzzy_next
			fuzzy_next = false
			target, skip = &id, false
			po_append(target, line[len("msgid"):])
		case strings.has_prefix(line, "msgstr[0]"):
			target, skip = &str, false
			po_append(target, line[len("msgstr[0]"):])
		case strings.has_prefix(line, "msgstr["):
			skip = true
		case strings.has_prefix(line, "msgstr"):
			target, skip = &str, false
			po_append(target, line[len("msgstr"):])
		case line[0] == '"':
			if !skip && target != nil do po_append(target, line)
		}
	}
	flush(&e, &have, &id, &str, each, user)
}

// Appends a quoted .po string ("a\"b\n") without its quotes, unescaped.
@(private = "file")
po_append :: proc(b: ^strings.Builder, quoted: string) {
	s := strings.trim_space(quoted)
	if len(s) < 2 || s[0] != '"' do return
	s = s[1:]
	if strings.has_suffix(s, "\"") do s = s[:len(s) - 1]
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if c == '\\' && i + 1 < len(s) {
			i += 1
			switch s[i] {
			case 'n': c = '\n'
			case 't': c = '\t'
			case 'r': c = '\r'
			case: c = s[i] // \" \\ and anything else: the character itself
			}
		}
		strings.write_byte(b, c)
	}
}

po_header :: proc(text: string) -> (h: Po_Header) {
	po_parse(text, proc(e: Po_Entry, user: rawptr) {
		if e.id != "" do return
		h := (^Po_Header)(user)
		for line in strings.split_lines(e.str, context.temp_allocator) {
			k, _, v := strings.partition(line, ":")
			v = strings.trim_space(v)
			switch strings.trim_space(k) {
			case "Language": h.code = v
			case "X-OzoneUV-Name": h.name = v
			case "X-OzoneUV-Font": h.font = v
			case "X-OzoneUV-Direction": h.dir = strings.to_lower(v, context.temp_allocator)
			}
		}
	}, &h)
	return
}

// Fills the table from a .po text; n: how many translations it holds.
@(private = "file")
lang_load_po :: proc(text: string) -> (h: Po_Header, n: int) {
	h = po_header(text)
	po_parse(text, proc(e: Po_Entry, user: rawptr) {
		if e.id == "" || e.str == "" || e.fuzzy do return
		id, str := strings.clone(e.id), strings.clone(e.str) // in reading order; display order when drawn (bidi.odin)
		append(&lang_arena, id, str)
		lang_table[id] = str
		(^int)(user)^ += 1
		for r in str do if r > 126 && !slice.contains(lang_runes[:], r) do append(&lang_runes, r)
		for r in display_text(str) do if r > 126 && !slice.contains(lang_runes[:], r) do append(&lang_runes, r) // the shaped Arabic forms too
	}, &n)
	return
}

// ---------------------------------------------------------------------------
// System fonts that have the letters `runes` need beyond Latin and Cyrillic
// (which the interface font has), most likely first. `code`: the language,
// to prefer its fonts where scripts share letters (Chinese / Japanese).
script_fonts :: proc(runes: []rune, code_in: string, allocator := context.temp_allocator) -> []string {
	cjk, hangul, kana, deva, arab, hebr := false, false, false, false, false, false
	for r in runes {
		switch r {
		case 0x0900 ..= 0x097F: deva = true
		case 0x0600 ..= 0x06FF, 0x0750 ..= 0x077F, 0xFB50 ..= 0xFDFF, 0xFE70 ..= 0xFEFF: arab = true // with the shaped forms (bidi.odin)
		case 0x0590 ..= 0x05FF, 0xFB1D ..= 0xFB4F: hebr = true
		case 0x3040 ..= 0x30FF: kana = true
		case 0xAC00 ..= 0xD7AF, 0x1100 ..= 0x11FF, 0x3130 ..= 0x318F: hangul = true
		case 0x2E80 ..= 0x2FFF, 0x3000 ..= 0x303F, 0x3400 ..= 0x9FFF, 0xF900 ..= 0xFAFF, 0xFF00 ..= 0xFFEF: cjk = true
		}
	}
	code := strings.to_lower(code_in, allocator)
	ja := kana || strings.has_prefix(code, "ja")
	ko := hangul || strings.has_prefix(code, "ko")
	out := make([dynamic]string, allocator)
	when ODIN_OS == .Windows {
		F :: "C:/Windows/Fonts/"
		if arab do append(&out, F + "segoeui.ttf", F + "arial.ttf", F + "tahoma.ttf")
		if hebr do append(&out, F + "segoeui.ttf", F + "arial.ttf", F + "tahoma.ttf")
		if deva do append(&out, F + "Nirmala.ttf", F + "mangal.ttf")
		if ko do append(&out, F + "malgun.ttf", F + "gulim.ttc")
		if ja do append(&out, F + "YuGothM.ttc", F + "meiryo.ttc", F + "msgothic.ttc")
		if cjk || ja || ko do append(&out, F + "msyh.ttc", F + "simhei.ttf", F + "simsun.ttc")
	} else when ODIN_OS == .Darwin {
		if arab do append(&out, "/System/Library/Fonts/GeezaPro.ttc", "/System/Library/Fonts/Supplemental/Arial.ttf")
		if hebr do append(&out, "/System/Library/Fonts/ArialHB.ttc", "/System/Library/Fonts/Supplemental/Arial.ttf")
		if deva do append(&out, "/System/Library/Fonts/Kohinoor.ttc", "/System/Library/Fonts/Supplemental/DevanagariMT.ttc")
		if ko do append(&out, "/System/Library/Fonts/AppleSDGothicNeo.ttc")
		if ja do append(&out, "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc")
		if cjk || ja || ko do append(&out, "/System/Library/Fonts/PingFang.ttc", "/System/Library/Fonts/STHeiti Light.ttc", "/System/Library/Fonts/Hiragino Sans GB.ttc")
	} else {
		if arab do append(&out, "/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf")
		if hebr do append(&out, "/usr/share/fonts/truetype/noto/NotoSansHebrew-Regular.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf")
		if deva do append(&out, "/usr/share/fonts/truetype/noto/NotoSansDevanagari-Regular.ttf", "/usr/share/fonts/noto/NotoSansDevanagari-Regular.ttf")
		if cjk || ja || ko do append(&out,
			"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
			"/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc", "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc")
	}
	return out[:]
}

// A font collection (.ttc) as one plain font file raylib can read (it reads
// only the start of a file): the first font's table directory copied to the
// front. Its tables keep their offsets (counted from the file's start), and
// the directories of the collection's fonts, which come before any table,
// are all that is overwritten. nil when that doesn't hold.
ttc_first_font :: proc(data: []u8, allocator := context.allocator) -> []u8 {
	be32 :: proc(d: []u8, o: int) -> int { return int(d[o]) << 24 | int(d[o + 1]) << 16 | int(d[o + 2]) << 8 | int(d[o + 3]) }
	be16 :: proc(d: []u8, o: int) -> int { return int(d[o]) << 8 | int(d[o + 1]) }
	if len(data) < 16 || string(data[:4]) != "ttcf" do return nil
	if be32(data, 8) < 1 do return nil
	off := be32(data, 12)
	if off + 12 > len(data) do return nil
	tables := be16(data, off + 4)
	size := 12 + 16 * tables
	if off + size > len(data) do return nil
	for t in 0 ..< tables {
		at := be32(data, off + 12 + 16 * t + 8)
		if at < size || at > len(data) do return nil // a table where the directory would go
	}
	out := slice.clone(data, allocator)
	copy(out[:size], data[off:][:size])
	return out
}

lang_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("languages")
	po := `# test
msgid ""
msgstr ""
"Language: xx\n"
"X-OzoneUV-Name: Test\n"

msgid "Size"
msgstr "Größe"

#, fuzzy
msgid "Padding"
msgstr "Abstand"

msgid "Two\n"
"lines \"quoted\""
msgstr "Zwei\nZeilen"

msgid "%d px"
msgstr ""
`
	h := po_header(po)
	check(failures, h.code == "xx" && h.name == "Test", "the header names the language (%s, %s)", h.code, h.name)
	_, n := lang_load_po(po)
	look := tr // not tr(...) itself: these test texts stay out of the template (tools/potgen)
	check(failures, n == 2 && look("Size") == "Größe" && look("Two\nlines \"quoted\"") =="Zwei\nZeilen", "translations read, continued and escaped strings joined (%d)", n)
	check(failures, look("Padding") == "Padding" && look("%d px") == "%d px" && look("Unknown") == "Unknown", "fuzzy, empty and unknown texts stay English")
	check(failures, slice.contains(lang_runes[:], 'ö') && !slice.contains(lang_runes[:], 'G'), "the letters beyond ASCII are collected for the font")
	lines := wrap_text("这是一个没有空格的很长的句子这是一个没有空格的很长的句子", 100, 16, proc(t: string, s: f32) -> f32 { return f32(utf8.rune_count_in_string(t)) * s })
	check(failures, len(lines) > 1, "text without spaces wraps between letters (%d lines)", len(lines))
	// A translation that picks its arguments by number and leaves the English plural "s" out.
	lang_clear()
	_, _ = lang_load_po("msgid \"Turned %d chart%s\"\nmsgstr \"Käännetty: %[0]d\"\n")
	app: App
	set_status(&app, "Turned %d chart%s", 3, "s")
	check(failures, app.status == "Käännetty: 3", "a translated status may leave out an argument (the plural s): %q", app.status)
	delete(app.status)
	lang_clear()
	check(failures, look("Size") == "Size", "English again")
}
