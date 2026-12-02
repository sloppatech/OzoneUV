#+build windows
package ozone

// Native Open / Save As dialogs (Win32 common dialogs). Same as tileit's.

import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"
import rl "vendor:raylib"

@(private = "file")
ascii_w :: proc(s: string, allocator := context.temp_allocator) -> []u16 {
	out := make([]u16, len(s) + 1, allocator) // + terminating 0
	for c, i in transmute([]u8)s do out[i] = u16(c)
	return out
}

OPEN_FILTER :: "Meshes and textures\x00*.obj;*.gltf;*.glb;*.fbx;*.dae;*.abc;*.blend;*.usd;*.usda;*.usdc;*.usdz;*.png;*.jpg;*.jpeg;*.tga;*.bmp\x00Meshes\x00*.obj;*.gltf;*.glb;*.fbx;*.dae;*.abc;*.blend;*.usd;*.usda;*.usdc;*.usdz\x00Textures (preview)\x00*.png;*.jpg;*.jpeg;*.tga;*.bmp\x00All files\x00*.*\x00"

SAVE_FILTER :: "glTF binary (.glb)\x00*.glb\x00glTF (.gltf)\x00*.gltf\x00FBX (.fbx)\x00*.fbx\x00Wavefront OBJ (.obj)\x00*.obj\x00Alembic (.abc)\x00*.abc\x00"

// Lets the user pick one or more files. Returned paths are allocated.
open_files_dialog :: proc(filter := OPEN_FILTER, title := "Open a mesh (or a texture to preview on it)") -> (paths: [dynamic]string, ok: bool) {
	buf := make([]u16, 64 * 1024, context.temp_allocator)
	filter_w := ascii_w(filter)
	title_w := ascii_w(title)
	ofn := win.OPENFILENAMEW {
		lStructSize = size_of(win.OPENFILENAMEW),
		hwndOwner   = win.HWND(rl.GetWindowHandle()),
		lpstrFilter = cstring16(raw_data(filter_w)),
		lpstrFile   = raw_data(buf),
		nMaxFile    = u32(len(buf)),
		lpstrTitle  = cstring16(raw_data(title_w)),
		Flags       = win.OPEN_FLAGS_MULTI | win.OFN_NOCHANGEDIR,
	}
	if !win.GetOpenFileNameW(&ofn) do return
	// Either "full path\0\0", or "folder\0name1\0name2\0...\0\0".
	parts: [dynamic]string
	defer delete(parts)
	start := 0
	for i in 0 ..< len(buf) {
		if buf[i] != 0 do continue
		if i == start do break // double zero: end
		s, _ := win.utf16_to_utf8(buf[start:i], context.temp_allocator)
		append(&parts, s)
		start = i + 1
	}
	if len(parts) == 1 {
		append(&paths, strings.clone(parts[0]))
	} else if len(parts) > 1 {
		for name in parts[1:] {
			p, _ := filepath.join({parts[0], name}, context.allocator)
			append(&paths, p)
		}
	}
	return paths, len(paths) > 0
}

// Asks where to save; `suggested` is the initial file name/path. Allocated.
save_file_dialog :: proc(suggested: string, filter := SAVE_FILTER, defext := "glb", title := "Save unwrapped mesh - the layout PNG goes next to it") -> (path: string, ok: bool) {
	buf := make([]u16, 4096, context.temp_allocator)
	w := ([^]u16)(rawptr(win.utf8_to_wstring(suggested, context.temp_allocator)))
	for i := 0; i < len(buf) - 1 && w[i] != 0; i += 1 do buf[i] = w[i]
	filter_w := ascii_w(filter)
	defext_w := ascii_w(defext)
	title_w := ascii_w(title)
	ofn := win.OPENFILENAMEW {
		lStructSize = size_of(win.OPENFILENAMEW),
		hwndOwner   = win.HWND(rl.GetWindowHandle()),
		lpstrFilter = cstring16(raw_data(filter_w)),
		lpstrFile   = raw_data(buf),
		nMaxFile    = u32(len(buf)),
		lpstrTitle  = cstring16(raw_data(title_w)),
		lpstrDefExt = cstring16(raw_data(defext_w)),
		Flags       = win.SAVE_FLAGS | win.OFN_NOCHANGEDIR,
	}
	if !win.GetSaveFileNameW(&ofn) do return
	s, _ := win.wstring_to_utf8(win.wstring(raw_data(buf)), -1, context.allocator)
	return s, true
}

// Why the file dialogs can't open ("" if they can): always available here.
dialog_unavailable :: proc() -> string { return "" }

// Lets the user pick one file of the given extensions (no dots). Allocated.
pick_file_dialog :: proc(kind: string, exts: []string, title: string) -> (path: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, kind)
	strings.write_byte(&b, 0)
	for e, i in exts {
		if i > 0 do strings.write_byte(&b, ';')
		strings.write_string(&b, "*.")
		strings.write_string(&b, e)
	}
	strings.write_string(&b, "\x00All files\x00*.*\x00")
	paths, got := open_files_dialog(strings.to_string(b), title)
	if !got do return
	defer delete(paths)
	for p in paths[1:] do delete(p)
	return paths[0], true
}
