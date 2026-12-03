[![build](https://github.com/sloppatech/OzoneUV/actions/workflows/build.yml/badge.svg)](https://github.com/sloppatech/OzoneUV/actions/workflows/build.yml)
[![release](https://img.shields.io/github/v/release/sloppatech/OzoneUV?include_prereleases)](https://github.com/sloppatech/OzoneUV/releases)
[![license](https://img.shields.io/github/license/sloppatech/OzoneUV)](LICENSE)

# OzoneUV

A UV unwrapper for game assets. Drop a mesh in, press **Unwrap**, check the
seams on the model and the charts in the square, save.

- Places seams itself: few seams, in creases and hidden places, along
  feature lines, or exactly where you paint them.
- Flattens with SLIM (low stretch, no flipped triangles) and packs with one
  texel density for every chart.
- Keeps quads whole, stacks identical and mirrored pieces, reads the seams
  already in a file.
- One executable for Windows/Linux/macOS, written in [Odin](https://odin-lang.org).
  Results are deterministic: the same file and settings give the same UVs
  every time, with or without a GPU.

## Quick start

1. Download `OzoneUV-windows-x64.zip` from the releases and unzip it.
2. Run `OzoneUV.exe` and drop a model into the window (`.obj`, `.gltf`,
   `.glb`, `.fbx`, `.dae`).
3. Press **Unwrap** (or Space). Change settings on the left; the unwrap runs
   again by itself (turn **Auto unwrap** off to change several first).
4. **Save** (Ctrl+S) writes `<name>_uv.<ext>` next to the model, plus
   `<name>_uv_layout.png` if **Layout PNG** is on. **Lightmap UVs** adds a
   second UV set for lightmaps; **Drop copies** leaves stacked copies out.

Rest the mouse on any setting for a moment to see what it does.

## Settings

Grouped as in the panel. Details are in `docs/`.

**Unwrap**

| Setting | What it does | Default |
|---|---|---|
| Size | Texture size the charts are packed for | 2K |
| Padding | Texels between charts | 4 |
| Density: Fixed | Texels per model unit (4 to 65536) instead of the largest that fits, so props match. UDIM: charts that don't fit spill into tiles 1002, 1003...; Game asset: lowered where the charts wouldn't fit the square | Off |
| Materials | Each material packed on its own: Own square (overlapping 0-1 squares) or UDIM (side by side) | Shared |
| Seams/stretch | Fewer seams (left) or less stretch (right) | 0.4 |
| Rotate, Upright | Let the packer turn charts; Upright keeps the model's up pointing up (bricks, wood grain, text) | Rotate on |
| Strips: Straighten | Lay long thin charts (walls, bevels, rims, pipes) out as straight rectangles, packed horizontal, where that adds at most the set stretch (5%) | Off |

**Seams**

| Setting | What it does | Default |
|---|---|---|
| Cut by | OzoneUV's own cutter, or xatlas for comparison | OzoneUV |
| Extra seams: None, only mine | Use only your painted seams and the file's seams; nothing is added except the one cut a closed piece needs to lie flat | Off |
| Pack cuts | Cut charts that waste space (Box Cutter); seams grow by at most 30% (Few) or 50% (More) | Few |
| Hide seams | Pull seams into occluded and downward-facing places | 0.6 |
| Up | Which axis points up in the file | Y |
| Thin plates | Front, back and edge charts for thin pieces (a tab, a blade, a coin); frames of mitred bars cut at their joints | On |
| Pattern: Darts | A slit towards the stretched place instead of cutting a chart in two | Off |
| Pattern: Mirrored seams | Symmetric pieces get the same seams on both halves (cuts twice) | Off |
| From the file | Keep the file's UV seams; make its hard edges seams (for normal-map baking) | Off |
| Keep quads | No seams through quads and polygons; saved with the polygons | On |

**Follow**

| Setting | What it does | Default |
|---|---|---|
| Feature lines | Pull seams onto valleys and ridges (hems, belts, rims) | 0.5 |
| Texture edges | Pull seams onto colour edges of the model's own texture | 0 |
| Cross field | Seams along and around the shape, as in garment patterns | 0.5 |
| Parts | Separate charts for parts textured on their own (Main: clothes, boots; All: down to buttons) | Off |
| Stack: Copies | Identical pieces share texture space, lying on top of each other | Off |
| Stack: Halves | Also split mirror-symmetric pieces into two stacked halves (the texture mirrors) | Off |
| Stack: Offset | Move stacked copies one tile right (U + 1) or up (V + 1), outside the squares in use, for bakers | Off, U + 1 |
| Hidden faces | Faces lying against another surface: unwrap normally, shrink, or stack them | Normal |

**View**: Checker, Texture, Stretch (blue squashed, red stretched), Charts,
Hidden, Lines and Field views; tiling, wireframe and seam overlays; the seam
brush.

## Controls

| | |
|---|---|
| Space / Enter | Unwrap |
| Ctrl+O | Open |
| Ctrl+S | Save |
| C | Next view |
| W | Wireframe |
| F | Reset the 3D view |
| 3D view | Click: select a chart. Ctrl+click: add or remove a chart. Drag: orbit. Right-drag: pan. Wheel: zoom |
| UV view | Click: select a chart (the 3D view jumps to it). Ctrl+click: add or remove a chart. Drag: pan. Wheel: zoom |
| G / R / T | With charts selected, mouse over the UV view: move / rotate / scale them with the mouse. Left click or Enter keeps it, right click or Esc cancels. Ctrl while rotating: 15° steps |
| Q / Shift+Q | Turn the selected charts 90° counter-clockwise / clockwise |
| L | Pin or unpin the selected charts: the next unwrap puts them back in place (if their faces are unchanged) and moves other charts out of their way |
| Re-pack selection | Button above the UV view: pack only the selected charts into free space; the others stay |
| Ctrl+Z | Undo the last brush stroke or chart edit |
| Brush | S: Cut (paint a seam), P: Keep (no seams here), E: Erase, Esc: off. Ctrl + wheel or `+` `-`: size. Strokes apply on the next Unwrap |
| Textures | Drop an image on the model to preview it; dropped on a chart, it goes on the selected charts only. Del removes the selected charts' textures. Save bakes chart textures into `<name>_uv_texture.png` |

Chart edits change the last unwrap's UVs, stay inside the square, and are
what Save writes; the next unwrap starts afresh except for pinned charts.
Painted seams and pins are kept next to the model as `<model>.ozoneuv` and
come back when it is opened again. Window and pane sizes and the theme are
remembered. Colours and sizes come from a theme (the Theme menu: Dark, Light,
any `.ini` in a `themes` folder or loaded from anywhere, `theme.ini`; Theme >
Open themes folder gives an example to copy; Theme > Panel background image...
puts a picture behind the settings panel); see `docs/gui.md`. The interface language is chosen
in the Language menu: English is built in, other languages are `.po` files in
`lang/` (built in, so they need no folder; Finnish and, as a joke, Proto-Germanic are complete; 11 more have a start: German, Japanese, Chinese, Vietnamese, Arabic, Hebrew,
Ukrainian, Russian, French, Spanish, Sanskrit;
right-to-left, Arabic letters and Devanagari (our own OpenType shaper) are
handled). `docs/translating.md` says how to
add or finish one (Language > Add a language... makes a starter file). Every slider has a box with its value: click it to type a
number (Enter applies it, Esc cancels). Size takes any size from 64 to 16384
texels in its box (8192, 3000...). When charts overlap in UV space (stacked
copies, mirrored halves, materials in their own squares), the UV view shows a
Layers slider on its right: each layer holds charts that don't overlap; the one
picked is drawn in front and the others dark, also on the model. The
last unwrap's numbers stay in the result line above the status line; hover one
for what it means (a loaded file's own UVs get the same numbers until the first
unwrap). With UDIM tiles (fixed density, or one tile per material)
the UV view shows every tile with its number; a click on the number selects
its charts, Ctrl+arrow keys move a selection to the next tile (charts a moved
selection lands on move out of its way, also after G / R / T; afterwards the
tiles in use are renumbered 1001, 1002, 1003... without gaps, each with its
charts), and Save writes
one layout per tile (`<name>_uv_layout.1001.png`, `.1002` ...). The
Target buttons at the top of UNWRAP set things up for either use: **Game asset**
(one UV map, every chart in 0-1, also at a fixed density) or **UDIM (VFX)** (a fixed density spilling
over tiles, each material in its own); `--target game|udim` on the command line.
Each target keeps its last result: switching back with nothing else changed
shows it at once.
The Layout menu sets the panes' order (settings panel, model view, UV view, in
any order; also the small ← → buttons in each view's title row) and mirrors the
layout (automatic for right-to-left languages, or on / off for anyone); both
are remembered.

## The status line

`8 charts  seams 22.2  stretch 1.003, 0% over 10%, worst 1.08  packed 67%  0.71s`

- **seams**: total length of the cuts, in model units.
- **stretch**: Sander's L2 stretch; 1.000 means no distortion.
- **over 10%**: share of the surface stretched or squashed by more than 10%.
- **worst**: the most stretched triangle.
- **packed**: how much of the square the charts cover.

## Command line

```
OzoneUV-cli IN OUT [options]
```

Same settings as the GUI. Common options:

```
--res N              texture size (default 2048)
--padding P          texels between charts (default 4)
--file-seams         keep the file's UV seams
--hard-edges         make hard edges seams
--only-my-seams      no seams but the file's and painted ones
--parts main|all     charts per texturable part
--stack              stack identical pieces
--mirror             also stack mirrored halves
--layout PNG         also write the UV layout as an image (one PNG per UDIM tile)
--density T          fixed texel density: T texels per model unit
--weight MAT=W       material MAT (name or index) gets W times the texels
--material-squares own|udim   each material its own square or UDIM tile
--stack-tile right|up         where offset stacked copies go
--straighten [L]     straight, horizontal strips (at most L stretch, default 5)
--lightmap [RES]     also write a lightmap UV set (default 128 texels)
--drop-stacked-copies  leave stacked copies out of the file
```

`OzoneUV --help` lists them all. In the Windows release, `OzoneUV.exe` is the
GUI (no console window) and `OzoneUV-cli.exe` the same program for the
command line and scripts.

With UDIM tiles or a fixed density, Save and the command line also write
`<model>.udim.json`: the tiles in use, whether their numbering has gaps, the
texel density, the file name patterns with `<UDIM>` and each chart's tile, for
publish validators. `docs/vfx.md` has the keys, and how to keep seams out of
sight on deforming models.

## Formats

- **Read:** OBJ, glTF/GLB, FBX, Collada, Alembic (Ogawa; the first frame of
  animated files, through its Xform transforms). `.blend` and USD through
  Blender (see `converters.ini`).
- **Write:** GLB, glTF, FBX (binary 7.4), OBJ, Alembic: the source's objects and
  per-face materials, positions, normals and the new UVs; glTF and FBX keep
  each object's transform. A lightmap set is UV1 / `TEXCOORD_1` / FBX UV
  layer 1, and for OBJ a second file `<name>_lightmap.obj`. See
  `docs/export.md`. Alembic gets one PolyMesh per object in world space, with
  indexed face-varying `uv` and normals `N` (`docs/vfx.md`).
- **Images:** UV layouts and baked chart textures as 8-bit PNG, 16-bit TIFF
  or half-float EXR (FILE: Images; `--layout out.tif` / `.exr`).
- Not supported: Draco and meshopt compression in glTF; node hierarchies
  (objects are written flat, each with its world transform).

## GPU

On Windows the graphics card (Direct3D 11) draws big charts into the
packer's grid, in exact integer arithmetic, so the result is the same with or
without it. `OZONE_GPU=0` switches it off. Everything else runs on the CPU.
See `docs/decisions.md`.

## Library (DLL)

`ozoneuv.dll` is the unwrapper behind a plain C interface for host plugins
(Blender, 3ds Max, Maya, Houdini, Unity, Unreal): the host passes its mesh
(positions, polygon sizes, corner vertex indices, optional seam flags) and
gets one UV per corner back in its own corner order. The settings are the
command line's options as a string. Header: `include/ozoneuv.h`; examples:
`examples/minimal.c`, `examples/blender_ozoneuv.py`; details: `docs/dll.md`.
`build_dll.bat` builds it into `release\`.

## Building

Needs a recent Odin compiler. The C libraries (`lib\xatlas.lib`,
`lib\ufbx.lib`, `lib\ozone_image.lib`) are prebuilt in the repository.

```
odin build . -out:OzoneUV.exe -o:speed -resource:assets/OzoneUV.rc
```

`build_release.bat` makes the release build in `release\`.
`build_deps.bat` rebuilds the C libraries (needs Visual Studio's C++ tools).
`tools\make_logo.ps1` redraws the icon from `OzoneUV_Logo.svg`.

### Building on Linux and macOS

Needs the Odin compiler, a C and C++ compiler (`cc`, `c++`) and, on Linux,
the X11 development files (`libx11-dev` on Debian and Ubuntu).

```
./build_deps.sh     # lib/xatlas.a, lib/ufbx.a, lib/ozone_image.a
./build.sh          # out/OzoneUV  (./build.sh release: release/OzoneUV)
./out/OzoneUV --selftest
```

On Linux `build_deps.sh` also builds Odin's `vendor:stb` libraries when they
are missing, which writes into the Odin installation. The file dialogs use
zenity or kdialog on Linux and osascript on macOS. Differences from Windows:
[docs/platforms.md](docs/platforms.md). `.github/workflows/build.yml` builds
and runs the self-test on Windows, Linux and macOS.

## Licence

MIT, see `LICENSE`. Third-party code and its licences:
`THIRD_PARTY_NOTICES.md`.
