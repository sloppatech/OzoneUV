package ozoneuv

// ozoneuv.dll: OzoneUV's unwrapper behind a plain C interface
// (include/ozoneuv.h, docs/dll.md). Every procedure here is a thin wrapper
// around the main package (hostapi.odin), which this package imports. Only
// code reachable from these exports is compiled in, so the GUI and raylib
// stay out of the DLL although they share the package.
//
// Build: build_dll.bat (odin build dll -build-mode:dll -out:...ozoneuv.dll).

import "base:runtime"
import oz ".."

// The C/C++ runtime that lib/xatlas.lib, ufbx.lib and ozone_image.lib were
// built against (/MD: the DLL runtime). The program gets it through raylib's
// libraries; the DLL has no raylib, so it names it itself.
when ODIN_OS == .Windows {
	@(require) foreign import crt {"system:msvcrt.lib", "system:ucrt.lib", "system:vcruntime.lib", "system:msvcprt.lib"}
}

@(export)
ozoneuv_api_version :: proc "c" () -> u32 {
	return u32(oz.HOST_API_MAJOR) << 16 | u32(oz.HOST_API_MINOR)
}

@(export)
ozoneuv_error_string :: proc "c" (code: i32) -> cstring {
	switch oz.Host_Error(code) {
	case .None:         return "ok"
	case .Bad_Argument: return "invalid mesh or output description"
	case .Bad_Options:  return "invalid option string"
	case .Cancelled:    return "cancelled"
	case .Failed:       return "the unwrap failed"
	}
	return "unknown error code"
}

// The unwrap options the option string takes (the command line's --help).
@(export)
ozoneuv_options_help :: proc "c" () -> cstring {
	return oz.USAGE
}

@(export)
ozoneuv_unwrap :: proc "c" (mesh: ^oz.Host_Mesh, options: cstring, progress: oz.Host_Progress, user: rawptr, out: ^oz.Host_Output) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	return i32(oz.host_unwrap(mesh, options != nil ? string(options) : "", progress, user, out))
}
