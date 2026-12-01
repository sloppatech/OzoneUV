package ozone

// Converter plugins: formats OzoneUV does not read itself are converted by an
// external program into a temporary .glb, which OzoneUV then loads.
//
// Built in: .blend and USD (.usd, .usda, .usdc, .usdz) through Blender, run
// in the background. Blender is found automatically (Program Files, Steam),
// or from OZONE_BLENDER, or from a `blender = ...` line in converters.ini.
//
// converters.ini (next to OzoneUV.exe, or the file OZONE_CONVERTERS names) can
// add or replace converters, one line per group of extensions:
//     blender = C:\Tools\Blender 4.5\blender.exe
//     .3ds .lwo = "C:\Tools\assimp.exe" export "{in}" "{out}"
// {in} is the file to read, {out} the .glb the converter must write,
// {blender} the Blender executable. Lines starting with # are comments.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

Converter :: struct {
	exts:    []string, // lower case, with the dot
	command: string,
}

@(private = "file")
BLEND_TO_GLB :: `"{blender}" -b "{in}" --python-expr "import bpy; bpy.ops.export_scene.gltf(filepath=r'{out}', export_format='GLB', export_apply=True)"`
@(private = "file")
USD_TO_GLB :: `"{blender}" -b --factory-startup --python-expr "import bpy; bpy.ops.wm.read_factory_settings(use_empty=True); bpy.ops.wm.usd_import(filepath=r'{in}'); bpy.ops.export_scene.gltf(filepath=r'{out}', export_format='GLB', export_apply=True)"`

// The built-in converters' extensions: globals, as a slice literal inside
// load_converters would point into its stack frame after it returns.
@(private = "file") BLEND_EXTS := [?]string{".blend"}
@(private = "file") USD_EXTS := [?]string{".usd", ".usda", ".usdc", ".usdz"}

// The converters in effect (built-in, then converters.ini) and the Blender
// executable ("" if none was found).
load_converters :: proc(allocator := context.temp_allocator) -> (list: [dynamic]Converter, blender: string) {
	context.allocator = allocator
	list = make([dynamic]Converter)
	append(&list, Converter{exts = BLEND_EXTS[:], command = BLEND_TO_GLB})
	append(&list, Converter{exts = USD_EXTS[:], command = USD_TO_GLB})

	ini := os.get_env("OZONE_CONVERTERS", allocator)
	if ini == "" {
		exe := utf8_args()
		exe_dir := filepath.dir(len(exe) > 0 ? exe[0] : os.args[0])
		ini, _ = filepath.join({exe_dir, "converters.ini"})
	}
	if data, err := os.read_entire_file(ini, allocator); err == nil {
		text := string(data)
		for line_raw in strings.split_lines_iterator(&text) {
			line := strings.trim_space(line_raw)
			if line == "" || line[0] == '#' do continue
			eq := strings.index_byte(line, '=')
			if eq < 0 do continue
			key := strings.trim_space(line[:eq])
			value := strings.trim_space(line[eq + 1:])
			if strings.to_lower(key) == "blender" { blender = strings.trim(value, `"`); continue }
			exts := make([dynamic]string)
			rest := key
			for e in strings.fields_iterator(&rest) {
				ext := strings.to_lower(e)
				if !strings.has_prefix(ext, ".") do ext = strings.concatenate({".", ext})
				append(&exts, ext)
			}
			// A later line for the same extension wins (find_converter searches backwards).
			append(&list, Converter{exts = exts[:], command = value})
		}
	}
	if blender == "" do blender = os.get_env("OZONE_BLENDER", allocator)
	if blender == "" do blender = find_blender()
	return
}

// Looks for blender.exe in the usual install places (newest version first).
@(private = "file")
find_blender :: proc() -> string {
	when ODIN_OS != .Windows {
		// The macOS app bundle, the usual Linux places, then `blender` on the PATH.
		for p in ([]string{"/Applications/Blender.app/Contents/MacOS/Blender", "/usr/bin/blender", "/usr/local/bin/blender", "/snap/bin/blender"}) {
			if os.exists(p) do return p
		}
		for dir in strings.split(os.get_env("PATH", context.temp_allocator), ":", context.temp_allocator) {
			if dir == "" do continue
			p, _ := filepath.join({dir, "blender"}, context.temp_allocator)
			if os.exists(p) do return p
		}
		return ""
	}
	candidates := make([dynamic]string, context.temp_allocator)
	for root in ([]string{`C:\Program Files\Blender Foundation`, `C:\Program Files (x86)\Blender Foundation`}) {
		if entries, err := os.read_all_directory_by_path(root, context.temp_allocator); err == nil {
			for e in entries {
				p, _ := filepath.join({root, e.name, "blender.exe"}, context.temp_allocator)
				if os.exists(p) do append(&candidates, p)
			}
		}
	}
	slice.sort(candidates[:]) // "Blender 4.2" < "Blender 4.5": the last is the newest
	if len(candidates) > 0 do return candidates[len(candidates) - 1]
	for p in ([]string{`C:\Program Files (x86)\Steam\steamapps\common\Blender\blender.exe`, `C:\Program Files\Steam\steamapps\common\Blender\blender.exe`}) {
		if os.exists(p) do return p
	}
	return ""
}

// The converter for a file's extension (the last matching one wins).
find_converter :: proc(list: []Converter, path: string) -> (Converter, bool) {
	ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	#reverse for c in list do for e in c.exts do if e == ext do return c, true
	return {}, false
}

// Splits a command line into arguments: spaces separate them, double quotes
// group them (the quotes are removed).
@(private = "file")
split_command :: proc(cmd: string) -> []string {
	args := make([dynamic]string, context.temp_allocator)
	sb := strings.builder_make(context.temp_allocator)
	quoted, have := false, false
	for r in cmd {
		switch {
		case r == '"':
			quoted = !quoted
			have = true
		case (r == ' ' || r == '\t') && !quoted:
			if have { append(&args, strings.clone(strings.to_string(sb), context.temp_allocator)); strings.builder_reset(&sb); have = false }
		case:
			strings.write_rune(&sb, r)
			have = true
		}
	}
	if have do append(&args, strings.clone(strings.to_string(sb), context.temp_allocator))
	return args[:]
}

// Runs the converter for `path`; returns the .glb it wrote (delete it after
// loading). On failure, err says why.
convert_to_glb :: proc(path: string) -> (glb: string, err: string) {
	list, blender := load_converters()
	conv, found := find_converter(list[:], path)
	if !found do return "", "no converter for this file type (add one to converters.ini)"
	if strings.contains(conv.command, "{blender}") && blender == "" {
		return "", "needs Blender: install it, or set `blender = <path to blender.exe>` in converters.ini"
	}
	stem := filepath.stem(path)
	tmp := os.temp_directory(context.temp_allocator) or_else "."
	out, _ := filepath.join({tmp, fmt.tprintf("ozone_convert_%d_%s.glb", os.get_pid(), stem)}, context.temp_allocator)
	os.remove(out)
	args := split_command(conv.command)
	for &a in args {
		a, _ = strings.replace_all(a, "{in}", path, context.temp_allocator)
		a, _ = strings.replace_all(a, "{out}", out, context.temp_allocator)
		a, _ = strings.replace_all(a, "{blender}", blender, context.temp_allocator)
	}
	if len(args) == 0 do return "", "empty converter command"
	state, stdout, stderr, perr := os.process_exec({command = args}, context.temp_allocator)
	if perr != nil do return "", fmt.tprintf("could not run %s (%v)", filepath.base(args[0]), perr)
	if !os.exists(out) {
		tail := strings.trim_space(string(stderr))
		if tail == "" do tail = strings.trim_space(string(stdout))
		if len(tail) > 300 do tail = tail[len(tail) - 300:]
		return "", fmt.tprintf("%s exited with code %d and wrote no file. %s", filepath.base(args[0]), state.exit_code, tail)
	}
	return out, ""
}
