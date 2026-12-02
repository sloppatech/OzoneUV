# Platforms

OzoneUV is developed on Windows. The same source builds for Linux and macOS
(amd64 and arm64); the unwrap, packing, import and export code is shared and
gives the same results everywhere. The differences are listed here.

## Building

| | Windows | Linux, macOS |
|---|---|---|
| C libraries | `lib/*.lib`, prebuilt in the repository (`build_deps.bat` rebuilds them with MSVC) | `lib/*.a`, built by `build_deps.sh` with `cc` / `c++`; not in the repository |
| App | `odin build . -out:OzoneUV.exe -o:speed -resource:assets/OzoneUV.rc` | `build.sh` (`out/OzoneUV`), `build.sh release` (`release/OzoneUV`) |
| C++ runtime | MSVC's, through `xatlas.lib` | `libstdc++` (Linux) or `libc++` (macOS), named in `xatlas.odin` |

The foreign imports in `xatlas.odin`, `fbx.odin` and `texedges.odin` pick
`.lib` on Windows and `.a` elsewhere.

Odin ships its `vendor:stb` libraries (used for the layout PNG) for Windows
and macOS, but not for Linux. `build_deps.sh` runs Odin's
`vendor/stb/src/build_stb.sh` when `vendor/stb/lib/stb_image_write.a` is
missing, which writes into the Odin installation.

Linux also needs the X11 development files for raylib (`libx11-dev`).
With some Odin versions on Linux (seen with `dev-2026-07` and `dev-2026-12`)
the `vendor:raylib` library had to be built by hand before OzoneUV linked.

Odin versions differ in the type of `stbi.write_png`'s stride (`c.int` in
older ones, `c.ptrdiff_t` in newer ones); `layout.odin` and `texbake.odin`
pass it with `auto_cast`, which builds with both.

## Continuous integration

`.github/workflows/build.yml` builds on `windows-latest`, `ubuntu-latest` and
`macos-latest` with Odin `dev-2026-10` (commit 84bc3fc, the version used on
Windows), runs `--selftest` and uploads the executable with the licence
files. On macOS this is an arm64 build: Odin's release has no amd64 macOS
download.

## Differences at run time

| | Windows | Linux | macOS |
|---|---|---|---|
| GPU rasteriser (`gpu.odin`) | Direct3D 11 | none: the CPU (`gpu_other.odin`), same result | same as Linux |
| Open / Save As dialogs | Win32 common dialogs (`dialogs.odin`) | zenity, else kdialog (`dialogs_other.odin`) | osascript (`dialogs_other.odin`) |
| No dialog program | - | the status line says so; drop files into the window or pass them on the command line | same |
| Command line | UTF-16 from Windows, converted (`args_windows.odin`) | UTF-8 as given (`args_other.odin`) | same |
| UI font | Cascadia Mono, Consolas | DejaVu Sans Mono, Liberation Mono | Andale Mono, Courier New Bold |
| GUI settings file | `%LOCALAPPDATA%\OzoneUV\gui.ini` | `$XDG_CONFIG_HOME/OzoneUV/gui.ini` (`~/.config` by default) | `~/Library/Application Support/OzoneUV/gui.ini` |
| Blender (for .blend, USD) | Program Files, Steam | `/usr/bin`, `/usr/local/bin`, `/snap/bin`, then the PATH | `/Applications/Blender.app`, then the PATH |

Without a font file the built-in raylib font is used. `OZONE_BLENDER` and
`converters.ini` (next to the executable) work the same on every platform.

## What has been checked

- Windows: built and `--selftest` passes.
- Linux (amd64, arm64) and macOS (arm64, amd64): `odin check -vet` passes.
  The C libraries, the link and the self-test there are run only by the CI
  workflow.

## Bit identity between machines

`--uv-hash` prints SHA-256 hashes of an unwrap: the UVs' raw float bits
(`uvs`), the UV index of every corner (`index`), the chart of every triangle
(`charts`), and all three (`all`). Equal `charts` with different `uvs` means
the same seams, with the flattening or packing differing in its floats.

`tools/determinism.ps1` (Windows) and `tools/determinism.sh` (Linux, macOS)
run the cases in `tools/determinism_cases.txt` (two sample models; default,
stacking, UDIM, fixed density, feature lines, straightening, lightmap, LSCM,
xatlas; GLB and FBX output) and write `out/determinism/hashes-<label>.txt`:
the models' hashes, each case's UV hashes and its output file's hash.

    powershell -File tools\determinism.ps1 [-Exe PATH] [-Label NAME] [-NoGpu]
    sh tools/determinism.sh [EXE] [LABEL]
    diff hashes-windows.txt hashes-linux.txt

The first lines compare the models: they must be byte-identical copies.
Checked on Windows (2026-12-02): two runs, and one with `-NoGpu`, gave the same
72 hashes. Windows against Linux has not been compared yet.
