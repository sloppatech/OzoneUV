#+build !windows
package ozone

// Open / Save As dialogs outside Windows, through a helper program: zenity or
// kdialog on Linux (whichever is installed), osascript on macOS. Without one,
// the dialogs report why (dialog_unavailable) and files can still be dropped
// into the window or given on the command line.

import "core:os"
import "core:path/filepath"
import "core:strings"

OPEN_EXTS :: []string{"obj", "gltf", "glb", "fbx", "dae", "abc", "blend", "usd", "usda", "usdc", "usdz", "png", "jpg", "jpeg", "tga", "bmp"}

@(private = "file")
dialog_tool_state: enum { Unknown, Zenity, Kdialog, Osascript, None }

@(private = "file")
on_path :: proc(name: string) -> bool {
	for dir in strings.split(os.get_env("PATH", context.temp_allocator), ":", context.temp_allocator) {
		if dir == "" do continue
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		if os.exists(p) do return true
	}
	return false
}

@(private = "file")
dialog_tool :: proc() -> type_of(dialog_tool_state) {
	if dialog_tool_state == .Unknown {
		when ODIN_OS == .Darwin {
			dialog_tool_state = on_path("osascript") ? .Osascript : .None
		} else {
			dialog_tool_state = on_path("zenity") ? .Zenity : on_path("kdialog") ? .Kdialog : .None
		}
	}
	return dialog_tool_state
}

// Why the file dialogs can't open ("" if they can).
dialog_unavailable :: proc() -> string {
	if dialog_tool() != .None do return ""
	when ODIN_OS == .Darwin {
		return "No file dialog (osascript not found): drop files into the window instead"
	} else {
		return "No file dialog (install zenity or kdialog): drop files into the window instead"
	}
}

// Runs a dialog program; its trimmed standard output, or false if it was
// cancelled or failed.
@(private = "file")
run_dialog :: proc(args: []string) -> (out: string, ok: bool) {
	state, stdout, _, err := os.process_exec({command = args}, context.temp_allocator)
	if err != nil || !state.exited || state.exit_code != 0 do return "", false
	out = strings.trim_right(string(stdout), "\r\n")
	return out, out != ""
}

// A string inside AppleScript double quotes.
@(private = "file")
applescript_quote :: proc(s: string) -> string {
	r, _ := strings.replace_all(s, `\`, `\\`, context.temp_allocator)
	r, _ = strings.replace_all(r, `"`, `\"`, context.temp_allocator)
	return strings.concatenate({`"`, r, `"`}, context.temp_allocator)
}

// Lets the user pick one or more files. Returned paths are allocated.
open_files_dialog :: proc(title := "Open a mesh (or a texture to preview on it)") -> (paths: [dynamic]string, ok: bool) {
	out: string
	switch dialog_tool() {
	case .Zenity:
		patterns := strings.builder_make(context.temp_allocator)
		for e, i in OPEN_EXTS {
			if i > 0 do strings.write_byte(&patterns, ' ')
			strings.write_string(&patterns, "*.")
			strings.write_string(&patterns, e)
		}
		out, ok = run_dialog({"zenity", "--file-selection", "--multiple", "--separator=\n", strings.concatenate({"--title=", title}, context.temp_allocator),
			strings.concatenate({"--file-filter=Meshes and textures | ", strings.to_string(patterns)}, context.temp_allocator), "--file-filter=All files | *"})
	case .Kdialog:
		patterns := strings.builder_make(context.temp_allocator)
		for e in OPEN_EXTS { strings.write_string(&patterns, "*."); strings.write_string(&patterns, e); strings.write_byte(&patterns, ' ') }
		strings.write_string(&patterns, "|Meshes and textures\n*|All files")
		out, ok = run_dialog({"kdialog", "--title", title, "--getopenfilename", ".", strings.to_string(patterns), "--multiple", "--separate-output"})
	case .Osascript:
		script := strings.concatenate({
			"set fs to choose file with prompt ", applescript_quote(title), " with multiple selections allowed\n",
			"set out to \"\"\n",
			"repeat with f in fs\n",
			"set out to out & POSIX path of f & linefeed\n",
			"end repeat\n",
			"return out",
		}, context.temp_allocator)
		out, ok = run_dialog({"osascript", "-e", script})
	case .Unknown, .None:
		return
	}
	if !ok do return
	rest := out
	for line in strings.split_lines_iterator(&rest) {
		if line != "" do append(&paths, strings.clone(line))
	}
	return paths, len(paths) > 0
}

// Asks where to save; `suggested` is the initial file name/path. Allocated.
save_file_dialog :: proc(suggested: string, defext := "glb", title := "Save unwrapped mesh - the layout PNG goes next to it") -> (path: string, ok: bool) {
	out: string
	switch dialog_tool() {
	case .Zenity:
		out, ok = run_dialog({"zenity", "--file-selection", "--save", strings.concatenate({"--title=", title}, context.temp_allocator),
			strings.concatenate({"--filename=", suggested}, context.temp_allocator)})
	case .Kdialog:
		out, ok = run_dialog({"kdialog", "--title", title, "--getsavefilename", suggested, "*.glb *.gltf *.fbx *.obj|Meshes (.glb, .gltf, .fbx, .obj)"})
	case .Osascript:
		dir := filepath.dir(suggested)
		script := strings.concatenate({
			"POSIX path of (choose file name with prompt ", applescript_quote(title),
			" default name ", applescript_quote(filepath.base(suggested)),
			os.is_dir(dir) ? strings.concatenate({" default location (POSIX file ", applescript_quote(dir), " as alias)"}, context.temp_allocator) : "",
			")",
		}, context.temp_allocator)
		out, ok = run_dialog({"osascript", "-e", script})
	case .Unknown, .None:
		return
	}
	if !ok do return
	if filepath.ext(out) == "" do return strings.concatenate({out, ".", defext}), true
	return strings.clone(out), true
}

// Lets the user pick one file of the given extensions (no dots). Allocated.
pick_file_dialog :: proc(kind: string, exts: []string, title: string) -> (path: string, ok: bool) {
	patterns := strings.builder_make(context.temp_allocator)
	for e, i in exts {
		if i > 0 do strings.write_byte(&patterns, ' ')
		strings.write_string(&patterns, "*.")
		strings.write_string(&patterns, e)
	}
	out: string
	switch dialog_tool() {
	case .Zenity:
		out, ok = run_dialog({"zenity", "--file-selection", strings.concatenate({"--title=", title}, context.temp_allocator),
			strings.concatenate({"--file-filter=", kind, " | ", strings.to_string(patterns)}, context.temp_allocator), "--file-filter=All files | *"})
	case .Kdialog:
		out, ok = run_dialog({"kdialog", "--title", title, "--getopenfilename", ".", strings.concatenate({strings.to_string(patterns), "|", kind}, context.temp_allocator)})
	case .Osascript:
		out, ok = run_dialog({"osascript", "-e", strings.concatenate({"return POSIX path of (choose file with prompt ", applescript_quote(title), ")"}, context.temp_allocator)})
	case .Unknown, .None:
		return
	}
	if !ok do return
	p := strings.trim_space(out)
	if p == "" do return "", false
	return strings.clone(p), true
}
