// Writes the translation template: every English text of the interface, as
// a gettext .pot file that translators start a language from (lang.odin).
//
//   odin run tools/potgen -- . lang/ozoneuv.pot
//
// The texts are the string literals the interface translates: those written
// directly inside a call of tr or of a panel control that translates its own
// texts (CALLS; not those inside a nested call such as fmt.tprintf, which are
// formatted first), in the *_NAMES / *_LABELS lists, after label = and title =
// (menus), and in variables that
// hold tooltips or reasons (names ending in "tip", ui_why, why_free).
// Literals without a letter ("%s", "512") are left out.
package potgen

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

CALLS :: []string{"tr", "panel_field", "panel_check", "panel_button", "panel_choice", "panel_section", "panel_note", "panel_slider", "panel_number", "ui_tip", "set_status", "result_item"}

Entry :: struct { text: string, refs: [dynamic]string }

main :: proc() {
	if len(os.args) < 3 {
		fmt.eprintln("usage: potgen <source folder> <output .pot>")
		os.exit(2)
	}
	dir, out_path := os.args[1], os.args[2]
	files, err := os.read_all_directory_by_path(dir, context.allocator)
	if err != nil { fmt.eprintln("can't read", dir); os.exit(1) }
	slice.sort_by(files, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	entries: [dynamic]Entry
	index: map[string]int
	for f in files {
		if !strings.has_suffix(f.name, ".odin") || strings.has_suffix(f.name, "_test.odin") do continue
		data, rerr := os.read_entire_file(f.fullpath, context.allocator)
		if rerr != nil do continue
		for lit in scan(string(data)) {
			if !has_letter(lit.text) || len(strings.trim_space(lit.text)) < 2 do continue // "%s", "512", the plural "s"
			ref := fmt.aprintf("%s:%d", f.name, lit.line)
			if i, ok := index[lit.text]; ok { append(&entries[i].refs, ref); continue }
			index[lit.text] = len(entries)
			e := Entry{text = lit.text}
			append(&e.refs, ref)
			append(&entries, e)
		}
	}
	b := strings.builder_make()
	strings.write_string(&b, "# OzoneUV interface texts: the template for a language file (lang/<code>.po).\n")
	strings.write_string(&b, "# Made by tools/potgen; docs/translating.md says how to use it.\n")
	strings.write_string(&b, "msgid \"\"\nmsgstr \"\"\n\"Project-Id-Version: OzoneUV\\n\"\n\"Language: \\n\"\n\"X-OzoneUV-Name: \\n\"\n\"X-OzoneUV-Font: \\n\"\n\"MIME-Version: 1.0\\n\"\n\"Content-Type: text/plain; charset=UTF-8\\n\"\n\"Content-Transfer-Encoding: 8bit\\n\"\n")
	for e in entries {
		strings.write_string(&b, "\n#:")
		for r in e.refs { strings.write_byte(&b, ' '); strings.write_string(&b, r) }
		strings.write_byte(&b, '\n')
		if strings.contains(e.text, "%") do strings.write_string(&b, "#, c-format\n")
		strings.write_string(&b, "msgid ")
		write_po_string(&b, e.text)
		strings.write_string(&b, "\nmsgstr \"\"\n")
	}
	if werr := os.write_entire_file(out_path, transmute([]u8)strings.to_string(b)); werr != nil {
		fmt.eprintln("can't write", out_path)
		os.exit(1)
	}
	fmt.printfln("%d texts -> %s", len(entries), out_path)
}

has_letter :: proc(s: string) -> bool {
	for r in s do if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') do return true
	return false
}

write_po_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		switch s[i] {
		case '"': strings.write_string(b, `\"`)
		case '\\': strings.write_string(b, `\\`)
		case '\n': strings.write_string(b, `\n`)
		case '\t': strings.write_string(b, `\t`)
		case: strings.write_byte(b, s[i])
		}
	}
	strings.write_byte(b, '"')
}

Lit :: struct { text: string, line: int }

// The translatable literals of one source file (see the top).
scan :: proc(src: string) -> []Lit {
	out: [dynamic]Lit
	Frame :: struct { depth: int, keep: bool } // an open call: its paren depth, whether its texts count
	calls: [dynamic]Frame
	depth := 0 // parentheses
	brace := 0 // braces
	names_brace := -1 // inside a *_NAMES list: the brace depth it opened at
	names_pending := false // a *_NAMES declaration seen, its { not yet
	line_rule := -1 // a tip / why assignment: its texts count until this line ends
	last_ident := ""
	after_eq := false // the last token was = (for "widest = ...")
	line := 1
	i := 0
	for i < len(src) {
		c := src[i]
		switch {
		case c == '\n':
			line += 1
			line_rule = -1
			names_pending = false
			i += 1
		case c == '/' && i + 1 < len(src) && src[i + 1] == '/':
			for i < len(src) && src[i] != '\n' do i += 1
		case c == '/' && i + 1 < len(src) && src[i + 1] == '*':
			nest := 0
			for i + 1 < len(src) {
				if src[i] == '/' && src[i + 1] == '*' { nest += 1; i += 2; continue }
				if src[i] == '*' && src[i + 1] == '/' { nest -= 1; i += 2; if nest == 0 do break; continue }
				if src[i] == '\n' do line += 1
				i += 1
			}
		case c == '\'':
			// A rune: '"' must not start a string.
			i += 1
			for i < len(src) && src[i] != '\'' { if src[i] == '\\' do i += 1; i += 1 }
			i += 1
		case c == '"' || c == '`':
			start_line := line
			text: string
			text, i, line = read_string(src, i, line)
			keep := false
			if len(calls) > 0 {
				top := calls[len(calls) - 1]
				keep = top.keep && depth == top.depth + 1
			}
			if names_brace >= 0 do keep = true
			if line_rule >= 0 && depth == line_rule do keep = true
			if after_eq && (last_ident == "label" || last_ident == "title") do keep = true // menu items and titles (menubar.odin)
			if after_eq && last_ident == "widest" do keep = false // a slider's sizing text
			if keep do append(&out, Lit{text, start_line})
			after_eq = false
		case is_ident_start(c):
			j := i
			for j < len(src) && is_ident_char(src[j]) do j += 1
			last_ident = src[i:j]
			after_eq = false
			i = j
			// A *_NAMES or *_LABELS declaration (not a use): name :: or name :=
			if strings.has_suffix(last_ident, "_NAMES") || strings.has_suffix(last_ident, "_LABELS") {
				k := j
				for k < len(src) && (src[k] == ' ' || src[k] == '	') do k += 1
				if k + 1 < len(src) && src[k] == ':' && (src[k + 1] == ':' || src[k + 1] == '=') do names_pending = true
			}
		case c == '(':
			keep := false
			for name in CALLS do if last_ident == name do keep = true
			append(&calls, Frame{depth, keep})
			depth += 1
			last_ident = ""
			i += 1
		case c == ')':
			depth -= 1
			if len(calls) > 0 do pop(&calls)
			i += 1
		case c == '{':
			if names_pending { names_brace = brace; names_pending = false }
			brace += 1
			i += 1
		case c == '}':
			brace -= 1
			if brace == names_brace do names_brace = -1
			i += 1
		case c == '=':
			// name := / name = with a tooltip or a reason: the rest of the line.
			if strings.has_suffix(last_ident, "tip") || last_ident == "ui_why" || last_ident == "why_free" do line_rule = depth
			if i > 0 && src[i - 1] != ':' && src[i - 1] != '=' && src[i - 1] != '!' && src[i - 1] != '<' && src[i - 1] != '>' do after_eq = true
			i += 1
		case c == ';':
			names_pending = false
			i += 1
		case:
			if c != ' ' && c != '\t' && c != '\r' && c != ':' do after_eq = false
			if c == ',' do last_ident = ""
			i += 1
		}
	}
	return out[:]
}

is_ident_start :: proc(c: u8) -> bool { return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') }
is_ident_char :: proc(c: u8) -> bool { return is_ident_start(c) || (c >= '0' && c <= '9') }

// A string literal starting at src[i] ("..." with escapes, or `raw`): its
// value, and where scanning goes on.
read_string :: proc(src: string, start, line_in: int) -> (text: string, next, line: int) {
	line = line_in
	q := src[start]
	i := start + 1
	b := strings.builder_make()
	for i < len(src) && src[i] != q {
		ch := src[i]
		if ch == '\n' do line += 1
		if q == '"' && ch == '\\' && i + 1 < len(src) {
			i += 1
			switch src[i] {
			case 'n': strings.write_byte(&b, '\n')
			case 't': strings.write_byte(&b, '\t')
			case 'r': strings.write_byte(&b, '\r')
			case: strings.write_byte(&b, src[i])
			}
			i += 1
			continue
		}
		strings.write_byte(&b, ch)
		i += 1
	}
	return strings.to_string(b), i + 1, line
}
