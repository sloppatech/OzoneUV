# OzoneUV

A UV unwrapper in the spirit of [tileit](https://github.com/sloppatech/TileIT):
drop a mesh in, press **Unwrap**, check the seams on the model and the
charts in the square, and save. Written in [Odin](https://odin-lang.org) as a
single executable: nothing to install beyond the Visual C++ runtime that
Windows already has (the same as tileit).

**Status: build step 2** of the plan in `../TileIT/UnwrapIT-design.md`.
OzoneUV places the seams itself (`docs/cutting.md`), flattens with SLIM on its
own sparse solver (`docs/solver-research.md`) and packs with its own packer
(`docs/packing.md`), all in pure Odin. xatlas is left only as an alternative
seam search and packer, for comparison.

## Building

Needs an Odin compiler (any recent nightly). raylib and stb ship with Odin.
`lib\xatlas.lib`, `lib\ufbx.lib` and `lib\ozone_image.lib` are prebuilt and
kept in the repository.

```
odin build . -out:OzoneUV.exe -o:speed -resource:assets/OzoneUV.rc   # or build_release.bat
```

`-resource` puts the logo in as the program's icon (it needs the Windows SDK's resource compiler,
which comes with Visual Studio). The logo is `OzoneUV_Logo.svg`; after changing it, run
`powershell -File tools\make_logo.ps1` to redraw `assets\logo_256.png` and `assets\OzoneUV.ico`.

`build_deps.bat` rebuilds `lib\xatlas.lib` from `third_party\xatlas` with
Visual Studio's C++ compiler (static CRT). You only need it when xatlas
changes.

## Using it

**GUI**: run `OzoneUV.exe`, or `OzoneUV.exe model.glb`. Drop files into the window
or use **Open…**:
- **A mesh**: `.obj`, `.gltf`, `.glb`, `.fbx` and `.dae` are read directly;
  `.blend` and USD (`.usd`, `.usda`, `.usdc`, `.usdz`) through Blender in the
  background (it must be installed; see `converters.ini`), and any other
  format you add a converter for in `converters.ini`. If it already has UVs,
  they are shown and measured, so you can compare them with a fresh unwrap.
- **A texture** (`.png`, `.jpg`, …), for example a tileit result: it is shown
  on the model and in the UV square. Dropped onto a chart (in either view), it
  goes on that chart only, which is then selected: it turns warm, with a yellow
  border in the UV view. Dropped onto empty space in a view, it goes on the
  whole model; dropped anywhere else, on the selected chart (click a chart to
  select it). Del removes a chart's own texture, Esc or a click on empty space
  selects none. Chart textures stay on the same triangles after another
  unwrap, and are a preview only: saving writes the UVs, not the textures.

All settings are in the panel on the left, grouped as FILE, UNWRAP, SEAMS,
FOLLOW and VIEW. Rest the mouse on any setting or option for a moment to see
what it does; a greyed-out one also says what it needs. If the window is too
short for the panel, the mouse wheel scrolls it. Drag the gaps between the panel,
the 3D view and the UV view to resize them (double-click a gap to reset it); the window size and the panes are remembered for the next start. When a chart is selected, the
top of the UV view shows its texture, with **Remove texture** and **Select
none**.

| Control | What it does |
|---|---|
| Unwrap / Space | Run in the background; the window stays responsive |
| Save / Ctrl+S | Write `<name>_uv.<ext>` (same format as the input if OzoneUV can write it, else `.glb`) and `<name>_uv_layout.png` next to the mesh; turn off **Layout PNG** to save only the model file |
| Save as… | Choose where and the format: `.glb`, `.gltf`, `.fbx` (binary FBX 7.4) or `.obj`; the layout PNG goes next to it |
| Size 512 / 1K / 2K / 4K | Texture size the charts are packed for |
| Padding | Texels between charts, so mipmaps don't bleed |
| Seams/stretch | Left: fewer seams, right: less stretch. How much distortion a piece may keep before it is split: fewer, larger charts or more, flatter ones |
| Rotate | Let the packer rotate charts to fit tighter |
| Upright | Turn charts so the model's up points up in the UV map (bricks, wood grain, text). Flat-lying charts (tops, floors) still turn freely. Costs some packing density |
| Pack cuts: Off / Few / More | Cut charts that hold the packing back (after Box Cutter, SIGGRAPH 2018): long bands and charts that leave big empty spaces. Every triangle keeps its UVs, so distortion stays the same. Seam cost grows by at most 30% (Few, the default) or 50% (More). Round objects get at most one cut, mirroring their seam |
| Hide seams (0..1) | Pulls OzoneUV's seams into occluded and downward-facing places (ambient occlusion + facing). Default 0.6 |
| Cross field (0..1) | Seams follow the cross field (View > Field), as in garment pattern making: along and around the shape, so a limb becomes one piece with a lengthwise seam, cut off by a ring. Combine with Parts (Main) for garment-like pieces. Default 0.5; 0 turns it off. Takes a few seconds more on large models. CLI `--cross-field F`. See `docs/pattern-seams.md` |
| Parts: Off / Main / All | Cut the model into the parts an artist textures on their own (a belt, a bra, boots, an arm gizmo) before anything else, from the colour regions of its texture, feature lines and materials; each part gets charts of its own. Main: the larger parts; All: every accessory down to buttons and belt loops. Default Off. See `docs/parts.md` |
| Stack: Copies, Offset | Identical pieces (buttons, rivets, mirrored halves) share their UV space: the copies get the original's UVs exactly, on top of it inside the square. Charts of the same outline within one piece stack too (a letter's top and bottom). "Offset" (off by default) moves copies by one whole unit (U + 1), outside the square: a repeating texture reads the same texels and bakers see one copy. Default off. See `docs/stacking.md` |
| Stack: Halves | With Copies: a mirror-symmetric piece (one welded mesh) is split along its plane of symmetry and the halves stack as mirrored copies. The texture then mirrors too (lettering reads backwards on one side). Default off |
| Hidden faces: Normal / Shrink / Stack | Faces nobody can see because they lie against another surface (the bottom of a letter on a dial, the underside of a glued-on part) get charts of their own. Shrink: 1% of the texture space. Stack: stacked onto a visible chart of the same outline (the letter's top), else shrunk. Default Normal. See `docs/hidden.md` |
| Feature lines (0..1) | Pulls OzoneUV's seams onto valleys and ridges of the surface (where a belt meets the body, hems, rims, folds), found from its curvature. Default 0.5. See `docs/feature-lines.md` |
| Texture edges (0..1) | Pulls OzoneUV's seams onto colour edges of the model's own texture (skin against cloth, paint against metal), where the colour change hides them. Needs a base colour texture (glTF/GLB, OBJ with `map_Kd`, FBX, Collada; found as written, next to the model, or in a `textures` folder there) and the file's UVs. Default 0 (off); 0.5 works well. See `docs/texture-edges.md` |
| Up: Y / Z | Which axis points up: for "facing down", and to stand Z-up files upright in the view |
| Cut by: xatlas / xatlas fast / OzoneUV | Who places the seams. **OzoneUV** (default): OzoneUV's own cutting, few seams in creases, round objects one seam or two mirrored halves (`docs/cutting.md`). xatlas: many small charts; "fast" is our quicker patch of it |
| From the file: UV seams, Hard edges | **UV seams**: keep the file's own UV seams (a previous unwrap) as seams; OzoneUV only adds seams where a chart would stretch too much. **Hard edges**: edges where the file's normals are split (smoothing groups) become seams, so baked normal maps show no line there; ignored for flat-shaded files. Both off by default. CLI `--file-seams`, `--hard-edges` |
| Extra seams: None, only mine | Unwrap with exactly the seams you placed: the ones painted with the brush, and the file's UV seams and hard edges if taken (From the file). OzoneUV adds none for stretch, packing (Box Cutter), parts, plates or halves; those settings are greyed out. A piece that can't lie flat at all (closed like a ball, a ring open at both ends, a handle) still gets the one cut it needs, counted in the status bar. Off by default. CLI `--only-my-seams` |
| Keep quads | The file's quads and other polygons (OBJ, FBX, Collada) stay whole: no seam along their diagonals, the wireframe shows polygon edges, and OBJ / FBX are saved with the polygons. On by default; off lets seams cut through them, which sometimes packs tighter. CLI `--no-keep-polygons` |
| Thin plates: Front, back, edge | Thin flat pieces (a pull tab, a card, a blade, a gear) get three charts: front, back and the strip around the edge, so front and back have the same outline. Default on; more seams on models with many plates. See `docs/plates.md` |
| Flatten: xatlas / LSCM / SLIM | Who flattens the charts: xatlas, OzoneUV's own LSCM (keeps angles), or SLIM (keeps angles *and* areas, never flips; the best quality) |
| Brush: Off / Cut (S) / Keep (P) / Erase (E) | Paint on the model. **Cut**: drag across the surface; the stroke snaps to the cheapest edge path (creases) and becomes a seam (magenta). **Keep**: paint an area where no seam may go (tinted blue). **Erase**: clear both. Brush on: left-drag paints, right-drag orbits, middle-drag pans, Ctrl + wheel or `+` `-` size (on any keyboard layout), Ctrl+Z undo, Esc off. Strokes collect until you press **Unwrap** (Space), marked `Unwrap *` while some are waiting, so you can paint several first. The marks are kept next to the model as `<model>.ozoneuv` (written when you unwrap and when you save) and come back when you open it again; the CLI uses them too |
| Show: Checker / Texture / Stretch / Charts / Hidden / Lines / Field (C) | What the views show. Stretch: blue = squashed, white = even, red = stretched. Hidden: dark = occluded or facing down, where seams are cheap. Lines: green = valleys and ridges, cyan = colour edges of the texture. Field: the cross field that pattern-making seams will follow (work in progress; brighter = clearly directional curvature) |
| Tiles | How often the checker or texture repeats |
| Overlay: Wireframe (W), Seams | Lines over the views |
| 3D view | Click: select the chart. Drag: orbit. Right-drag: pan. Wheel: zoom. F: reset |
| UV view | Click: select the chart (the 3D view jumps to it). Drag: pan. Wheel: zoom at the cursor |

Changing a setting re-runs the unwrap when you let go of the control; brush
strokes wait for **Unwrap**. After painting, the charts that didn't change keep their place in the square,
so a texture you've already painted still fits them.

The status line shows, for example:
`8 charts  seams 22.2  stretch 1.003, 0% over 10%, worst 1.08  packed 67%  0.71s`
- **seams**: total length of the cuts, in model units.
- **stretch**: Sander's L2 stretch, where 1.000 means no distortion.
- **over 10%**: share of the surface stretched or squashed by more than 10%.
- **worst**: the most stretched triangle.
- **packed**: how much of the square the charts' triangles cover. Every chart
  has the same texel density, so this is also how sharp the texture can be.

**CLI**:

```
OzoneUV IN OUT [options]        unwrap IN (.obj .gltf .glb .fbx .dae, or via a converter)
                              and write OUT (.glb .gltf .fbx .obj, by extension)
  --res N          atlas size in texels (default 2048)
  --padding P      texels between charts (default 4)
  --quality Q      0 = fewest seams .. 1 = least stretch (default 0.4)
  --no-rotate      keep charts unrotated when packing
  --upright        turn charts so the model's up points up in the UV map
  --pack-cuts C    off | few (default) | more: cut charts to pack tighter
  --parts P        off (default) | main | all: charts per texturable part
  --stack          identical pieces share UV space (copies on the original)
  --stack-offset   the same, copies at U + 1 (outside the square, for bakers)
  --mirror         also split symmetric pieces into halves that stack
  --feature-lines F  0..1: seams onto valleys and ridges (default 0.5)
  --texture-edges T  0..1: seams onto colour edges of the model's texture
  --pack P         OzoneUV (default) | xatlas
  --layout PNG     also write the UV layout as an image
  --seams M        OzoneUV (default) | standard | fast
  --flatten F      xatlas | lscm | slim
OzoneUV --selftest              unwrap test meshes and check the results
OzoneUV --bench-solver          time the sparse solver on growing meshes
OzoneUV --make-test OUT.obj [cube|sphere] [N]
```

## GPU

On Windows, OzoneUV uses the graphics card (Direct3D 11) where it gives
exactly the same result as the processor: drawing big charts into the
packer's grid, in exact integer arithmetic. The result never depends on the
machine, and a PC without a suitable GPU just takes a little longer. Before
use, a test set is drawn on both and compared bit for bit. `OZONE_GPU=0`
switches it off; `OZONE_TRACE=1` shows whether it is used. Flattening and
seam placement stay on the processor: there a GPU would round differently and
change the seams. See `docs/decisions.md`.

## Limits (step 1)

- **Speed:** xatlas slows down sharply as charts grow on smooth, dense meshes.
  A 120k-triangle sphere takes about 47 s with Seam search: Standard, and
  about 10 s with Fast. See `docs/speed-research.md`.
- **Seams** are xatlas's: many jagged charts on organic shapes. Our own cutting
  comes next, on the new sparse solver (`docs/solver-research.md`).
- **Export:** one combined mesh with positions, normals and the new UVs.
  Materials, the original object split and extra UV sets are not written
  back yet. FBX export reads back correctly in ufbx; check it in your DCC.
- **Converters:** a .blend or USD file is converted by Blender, which takes a
  few seconds and blocks the window meanwhile.
- **Cuts to pack tighter** run only up to 600 charts and take a few
  seconds on small models (each candidate cut is packed to judge it).
- **Materials:** OBJ materials are not written back. The mesh is welded by
  position, so the original vertex order is not kept; cracks (open borders
  running along each other within 1e-5 of the model size, from float noise)
  are closed on load.
- **glTF:** Draco and meshopt compression are not supported.

## Licence

MIT, see `LICENSE`. Third-party code and its licences: `THIRD_PARTY_NOTICES.md`.
