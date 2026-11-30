#+build windows
package ozone

// The command line as UTF-8. Odin's os.args comes from the C runtime's argv,
// which Windows fills in the ANSI code page: "Säbel_LP.fbx" arrives with the
// "ä" as one non-UTF-8 byte and the loaders can't find the file. The wide
// command line has it right.

import win32 "core:sys/windows"

utf8_args :: proc() -> []string {
	n: i32
	argv := win32.CommandLineToArgvW(win32.GetCommandLineW(), &n)
	if argv == nil do return nil
	defer win32.LocalFree(argv)
	out := make([]string, n)
	for i in 0 ..< int(n) {
		s, err := win32.wstring_to_utf8(argv[i], -1, context.allocator)
		if err != nil do return nil
		out[i] = s
	}
	return out
}
