# Texel density, weights and UDIM tiles

Code: `pack.odin` (weights, tile check, per-tile layout PNGs), `packer.odin`
(`pack_tiled`), test: `density_test.odin` (`--selftest`, "texel density,
weights, UDIM tiles"). All of it is off by default; default results are
unchanged (byte-identical output on Spyglass, Laterne and Kompass, with and
without stacked offset copies).

## Fixed texel density

- **Setting:** `--density T` / Unwrap > Density > Fixed. T is texels per
  model unit at the packing size (`--res`). A file in metres with T = 1024
  gives 1024 px/m (10.24 px/cm).
- **What it does:** the chart scale is fixed at T instead of searched for the
  largest that fits. If everything fits, the room is left empty (charts sit
  at the bottom left). If not, the charts that don't fit spill into the next
  UDIM tile to the right: 1002, 1003, ... (ten per row, at most 100 tiles).
- **How a tile is filled:** largest charts first. The six plain strategies
  (three sort orders x two placement rules) and, up to 300 charts, the 42
  seeded variants are tried in turn (the seeded ones only while the charts
  left could all fit this tile by area); the first that places every
  remaining chart wins, else the one that placed the most chart area. The rest
  goes on to the next tile.
- **Charts larger than a tile:** a chart that doesn't fit an empty tile at T on
  its own gets a tile of its own after the others, scaled down to the largest
  size that fits it (found by halving). Only these charts lose density; the
  result counts them ("Shrunk"). A seam across them, a lower density or a
  larger size keeps the density.
- **Fits in:** when everything lies on one tile, the charts are packed again at
  half the size, a quarter and so on; the smallest power of two that holds them
  all at T is reported (`fits_size`). In the GUI a click on "Fits in" sets
  Size to it.
- **Errors:** more than 100 tiles.
- **Game asset (one square):** with Target Game asset (`--target game`, then
  `--density T`; parameter `one_square`) nothing spills into tiles. If every
  chart fits the 0-1 square at T, T is kept (Fits in as above). If not, the
  charts are packed as without a fixed density, at the largest scale that
  fits, and the result reports the density asked for (`density_lowered`, the
  result line's "Lowered") next to the one used. Turning Fixed on with Game
  asset takes the power of two below the current density, so it fits.
- **Switching target:** each target keeps its settings and its last result
  while the model is loaded; switching back with nothing else changed (other
  settings, painted seams) shows that result at once, with its chart edits.
- **GUI:** turning Fixed on takes the current result's density (rounded to
  the nearest power of two; the slider steps through powers of two), so the next prop can be unwrapped at the same density. The
  slider is logarithmic (4 to 65536 px/unit). The status line shows the
  density and the number of tiles.
- **Not used with it:** cuts to pack tighter (Box Cutter) and the stable
  layout for painted seams.

## Texel weights per material

- **Setting:** `--weight MAT=W` (repeatable). MAT is a material name (OBJ
  `usemtl`) or its index; the first 32 materials can be weighted. No GUI
  control yet.
- **What it does:** a chart of weight W gets W times the texel area (its
  side grows by sqrt(W)) relative to the common density. A chart's weight is
  the area-weighted mean of its faces' weights; stacked copies take their
  original's. The charts are scaled before packing, so it works with every
  packing mode, including Box Cutter cuts and xatlas's packer.
- **Measuring:** with weights (or one square per material), the stretch
  figures are measured against each chart's intended density, so a weighted
  chart is not reported as stretched.
- **Painted weights (brush):** not done. It is feasible: a per-face
  weight array in `Seam_Marks` (like `keep`), two brush modes (More, Less),
  one more line type in `.ozoneuv`, and `face_weight` reading it. The cost is
  that marks are part of the chart cache key, so a density stroke would
  re-cut the charts; the weight would need its own version number to only
  repack.

## One square per material (Multi-UV)

- **Setting:** `--material-squares own|udim` / Unwrap > Materials (enabled
  for models with two or more materials).
- **Own square:** each material's charts fill their own 0-1 square at their
  own largest scale; the squares overlap in UV (one texture per material).
- **UDIM:** the same, but each material in its own tile, side by side
  (1001, 1002, ...).
- A chart belongs to the material with the most of its area. With a fixed
  density each material fills its own tile(s) at that density and spills on
  its own.
- "Packed" is the charts' area over the number of squares in use.

## Stacked copies: which tile

- **Setting:** `--stack-tile right|up` / Stack > Offset, then U + 1
  or V + 1. UDIMs only grow right and up (as in Blender), so there is no V - 1.
- Right (default, as before): one tile past the last tile column in use.
  Up: one tile above the last tile row in use.

## Layout PNGs

With more than one tile, `--layout X.png` (and Save in the GUI) writes one
image per tile in use, numbered: `X.1001.png`, `X.1002.png`, ... (the sequence
Mari, Substance Painter, Blender's `<UDIM>` token and renderers read). With one
tile it is just `X.png`. The tiles are the ones the charts lie in when saving,
so charts moved to other tiles in the GUI count. Textures baked from charts
(texbake.odin) follow the same naming. With own squares per material all
materials are drawn into the same image.

## Check (`OZONE_TILECHECK=1`, and the selftest)

Per chart: its tile (from its first triangle), whether any UV leaves it;
texels drawn by two charts of the same tile (per material with own squares;
triangles sampled twice per texel); texel density over the expected one
(the result's density x sqrt(weight)), the share of the surface within 2% of
its group's largest chart.

| Model | Mode | Tiles | Outside | Shared texels | Density | Packed | Time |
|---|---|---|---|---|---|---|---|
| Spyglass | `--density 3973` (the searched maximum) | 1 | 0 | 0 | 1.0000 | 82% | 0.1 s |
| Spyglass | `--density 5000` | 2 | 0 | 0 | 1.0000 | 65% per tile | 0.6 s |
| Spyglass | `--density 2000` | 1 | 0 | 0 | 1.0000 | 21% (room left) | 0.02 s |
| Poulpe (1057 charts, 3 materials) | default | 1 | 0 | 0 | 99.9% within 2% | 82% | 34 s |
| Poulpe | `--material-squares udim` | 3 | 0 | 0 | 99.9% within 2% per material | 68% | 45 s |
| Poulpe | `--material-squares own` | 3 squares | 0 | 0 | 99.9% within 2% per material | 68% | 44 s |
| Poulpe | `--weight Yeux=4` | 1 | 0 | 0 | 99.9% within 2% of density x 2 | 82% | 35 s |
| Poulpe | `--density 60` | 1 | 0 | 0 | 99.9% within 2% | 52% | 27 s |
| Poulpe | `--density 100` | 2 (1001, 1002) | 0 | 0 | 99.9% within 2% | 72% | 33 s; two runs give identical files |
| Poulpe | `--density 90 --material-squares udim` | 4 | 0 | 0 | 99.9% within 2% | 29% | 26 s |
| Poulpe | `--density 150` | (before: an error, one chart larger than a 2048 tile; now that chart is shrunk onto a tile of its own) | | | | | |

- The 0.1% of Poulpe's surface off by more than 2% is the same with the
  default packing: a few charts whose flattened area differs from their 3D
  area (worst 0.56x), not the packer.
- Selftest (cube of six faces at 512): density 40 kept exactly (40.000 on
  every chart) in one tile; density 150 spreads over 6 tiles at exactly 150;
  2000 is an error; weight 4 on the top face gives it 2.000x the density of
  the rest, measured stretch 1.0000; UDIM per material puts each material in
  its own tile and the lone top face fills tile 1002; own squares keep all
  UVs in 0..1 with no shared texels within a material; offset copies go to
  V 1..2 with Up.

## Not done

- Packing into an existing layout (keep the file's charts fixed, pack only
  new pieces into the free space).
- A GUI control for per-material weights, and the density brush.
- Box Cutter cuts with a fixed density or per material.
- The UV view draws only the 0-1 square's frame; charts in other tiles show
  outside it.
