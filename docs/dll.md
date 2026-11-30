# The library: ozoneuv.dll

`ozoneuv.dll` exposes OzoneUV's unwrapper through a plain C interface
(`include/ozoneuv.h`), so plugins for host applications (Blender, 3ds Max,
Maya, Houdini, Unity, Unreal) can call it. OzoneUV provides the interface
and two examples, not the plugins.

## Files

| File | What |
|---|---|
| `include/ozoneuv.h` | the C header: structs, flags, return codes, version macros |
| `dll/ozoneuv.odin` | package `ozoneuv`: the exported procedures, thin wrappers |
| `hostapi.odin` | the work: building the mesh, seam flags, the unwrap thread, outputs |
| `hostapi_test.odin` | selftest (`--selftest`, section "library interface (dll)") |
| `build_dll.bat` | builds `release\ozoneuv.dll`, `ozoneuv.lib`, copies `ozoneuv.h` |
| `examples/minimal.c` | unwraps a cube, prints the UVs |
| `examples/test_dll.c` | compares the DLL with the command line on an OBJ |
| `examples/blender_ozoneuv.py` | Blender (ctypes): active mesh, Mark Seam edges as seams, UV layer "OzoneUV" |

## How the GUI is kept out

Everything is one package (`package ozone`) in the repository root,
including the GUI (`gui.odin`, `theme.odin`, `dialogs.odin`, which import
raylib). The DLL is a second package in `dll/` that imports the root as a
library (`import oz ".."`) and is built with `odin build dll
-build-mode:dll`. Odin only generates and links code reachable from the
entry points; the exports never reach `gui()`, so no raylib code and no
raylib library end up in the DLL. Nothing had to be moved, tagged or
wrapped in `when` blocks. `dumpbin /dependents` of the DLL lists KERNEL32,
bcrypt, ntdll, d3d11 (the packer's GPU rasteriser) and the Visual C++
runtime (VCRUNTIME140, MSVCP140, api-ms-win-crt-*), the same runtime
OzoneUV.exe needs; no OpenGL, WINMM or GDI.

Two build details (both in `build_dll.bat`):

- The C libraries in `lib\` are built with `/MD` (the DLL C runtime). The
  program gets that runtime through raylib's libraries; the DLL names it
  itself (`@(require) foreign import` of msvcrt, ucrt, vcruntime, msvcprt in
  `dll/ozoneuv.odin`) and leaves Odin's static `libcmt` out
  (`/NODEFAULTLIB:libcmt`).
- `-linker:msvc`: the import library made by Odin's default linker names
  its import descriptor `__IMPORT_DESCRIPTOR_ozoneuv.dll` while its members
  refer to `__IMPORT_DESCRIPTOR_ozoneuv`, so MSVC's link.exe cannot link
  against it. Programs that load the DLL with LoadLibrary/ctypes don't
  need the import library at all.

## Interface

```c
uint32_t    ozoneuv_api_version(void);   /* (major << 16) | minor */
int32_t     ozoneuv_unwrap(const OzoneUV_Mesh*, const char* options,
                           OzoneUV_Progress, void* user, OzoneUV_Output*);
const char* ozoneuv_error_string(int32_t code);
const char* ozoneuv_options_help(void);  /* the command line's --help text */
```

### Input: the host's mesh

- `positions` (3 floats per vertex), `polygon_sizes` (each >= 3),
  `corner_vertices` (one per corner; a polygon's corners consecutive, in
  polygon order). `corner_count` must equal the sum of the sizes.
- Optional, NULL when absent:
  - `corner_uvs` (2 per corner): existing UVs, used by `--file-seams` and
    by `--parts` (material borders on textured parts).
  - `corner_normals` (3 per corner): split normals, used by `--hard-edges`
    (a hard edge is where the two sides' normals differ, with the same
    flat-shading guard as for files). Without them smooth normals are
    computed.
  - `corner_edge_flags` (1 byte per corner) for the polygon edge from that
    corner to the next corner of the same polygon (the last corner's edge
    goes back to the first). `OZONEUV_EDGE_SEAM` (1): always a seam (like a
    seam painted in the GUI; with `--only-my-seams` the only seams).
    `OZONEUV_EDGE_HARD` (2): a seam when the options contain
    `--hard-edges` (taken as given, no flat-shading guard).
  - `polygon_flags`: `OZONEUV_POLY_KEEP` (1): no seam through or around
    the polygon (the GUI's Keep brush).
  - `polygon_materials`: material id per polygon (stored per triangle as
    the loaders do; it matters for `--parts` together with UVs).
    Textures cannot be passed, so `--texture-edges` has no effect.
  - `polygon_objects`: object id per polygon. Several objects can be
    unwrapped in one call (so `--stack` finds identical pieces across
    objects and they share one square); vertices of different objects are
    never welded, even where positions coincide.

Inside, the mesh is built exactly like the OBJ loader builds one: each
polygon is split into a fan from its first corner, positions are welded
when bitwise equal (per object), cracks are closed (`weld_cracks`), the
polygon of every triangle is recorded (polygons stay whole, as with
quads from files). The same model therefore gives the same UVs as the
command line.

### Output

The caller allocates everything; the DLL never allocates memory the
caller frees, and keeps no pointer after the call returns.

- `corner_uvs` (required): 2 floats per corner, in exactly the input
  corner order. v points up (OBJ / Blender convention). Stacked copies
  with `--stack-offset` lie at U + 1.
- `polygon_charts` (optional): chart of each polygon (its first triangle's).
- `corner_seams` (optional): 1 when the polygon edge from that corner is a
  seam; both polygons at a seam edge are flagged.
- `error_message` / `error_message_capacity` (optional): the reason for a
  failure, cut to fit, NUL-terminated.
- Numbers: `chart_count`, `seam_edges`, `seam_length` (model units),
  `stretch` (area-weighted L2, 1 = none), `stretch_max`, `distorted`
  (share of the surface more than 10% off), `packed` (share of the square
  covered), `milliseconds` (whole call).

Return codes: 0 ok, 1 bad argument (mesh or output description: empty
mesh, polygon with fewer than 3 corners, sizes not adding up, a vertex
index out of range, `corner_uvs` missing, a `struct_size` smaller than
this version's struct), 2 bad options, 3 cancelled, 4 the unwrap failed.

A polygon is always kept whole by default, so its corners at one vertex
share one UV. With `--no-keep-polygons` a seam may run through a polygon;
then a corner gets the UV of the triangle that holds it (the first
triangle of the fan for corner 0, the last for the last corner).

### Options

The option string is split at spaces and parsed by the same procedure as
the command line (`parse_unwrap_options` in `main.odin`, which `cli` also
uses): `--quality 0.6 --stack --up z ...`; NULL or "" gives the defaults.
Errors read as on the command line (`unknown option --x`, `--up takes y
or z`). `--layout` is refused (it writes a file). No option takes a path,
so no quoting is needed.

### Progress and cancel

With a progress callback the unwrap runs on a thread of its own, and the
callback is called on the calling thread: once with 0 before the work,
about every 20 ms while it runs, and with 1 at the end. The fraction is the
unwrap's own progress figure (0 .. 0.9 while cutting, then packing; xatlas
modes report their own phases). A nonzero return sets a cancel flag. The
unwrap checks it before cutting, the cutter accepts every remaining piece
as it is once it is set (so cutting ends quickly), and the unwrap stops
before packing; xatlas modes stop through xatlas's own progress callback.
Packing itself is not interrupted. On Lion.obj (160,042 polygons, 35 s
total): cancel requested at 3 s returned at 5.5 s, at 15 s returned at
16.2 s, at 30 s (packing) at 31.8 s. Without a callback the unwrap runs on
the calling thread.

### Threads

Calls are serialised by a mutex inside the DLL: the core keeps some
global state (progress, cancel flag, a few debug counters). A second
thread calling at the same time waits. The unwrap itself uses all cores, as
in the program.

## Versioning and compatibility

- `OZONEUV_API_VERSION_MAJOR` / `_MINOR` in the header;
  `ozoneuv_api_version()` returns the DLL's `(major << 16) | minor`.
- A program works with a DLL when the majors are equal and the DLL's minor
  is at least the header's.
- Minor version (compatible): new procedures, new fields appended at the
  end of a struct, new flag bits, new options. Old programs pass a smaller
  `struct_size`; the DLL accepts any size at least as large as version
  1.0's structs and reads new fields only when the size includes them.
- Major version (incompatible): changed or removed fields, procedures or
  meanings. Programs built against another major must not call the DLL.
- Results may change between OzoneUV versions when the unwrapper improves
  (as in the program); for the same DLL, the same input and options give
  the same UVs.

## Results

- `examples/test_dll.c` (built with MSVC `cl`) reads an OBJ the way
  OzoneUV's loader does, unwraps it through the DLL and compares every
  corner's UV with the OBJ the command line wrote. 0 corners differ (worst
  5.1e-7, the OBJ's 6 decimals) on: a 4x4 test cube (576 corners), 
  Kompass_UV_Test.obj (2,674 corners; also with `--stack`),
  Laterne_UV_Test.obj (464), Lion.obj (480,126 corners) with the defaults
  (49 charts, stretch 1.014) and with `--quality 0.8 --stack --file-seams`
  (1,707 charts). Times are the same as the command line's.
- Selftest (`--selftest`, "library interface (dll)"): same UVs, corner for
  corner, as `mesh_load` + `unwrap` of the same quads written as an OBJ;
  corner order (UV/model edge-length ratio the same on every polygon edge
  of a cube: 0.1097 .. 0.1097); seam flags in pairs; host seams on a
  cube's 12 edges with `--only-my-seams` give its 6 sides; object ids keep
  two coincident cubes apart (8 vs 16 vertices); bad option, bad polygon,
  cancel from the callback, and a normal call after a cancel.
- `examples/minimal.c`, linked against `ozoneuv.lib`: 6 charts for the
  cube, one per quad.

## Limits

- Polygons are triangulated as a fan from their first corner, as the OBJ
  loader does: right for convex polygons, wrong for strongly concave
  n-gons (overlapping triangles).
- No textures through the interface: `--texture-edges` does nothing, and
  `--parts` only sees material and UV borders.
- Windows only for now (the build script, the import library, the
  d3d11 dependency through the packer's GPU path; `OZONE_GPU=0` in the
  host's environment switches that path off, as in the program).
- `examples/blender_ozoneuv.py` has not been run inside Blender.
- Cancel is coarse: packing runs to its end once started.
- Console output: debug environment variables (`OZONE_TRACE`, ...) still
  print to the host's console, as in the program.
