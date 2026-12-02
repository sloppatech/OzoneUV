# VFX production

What OzoneUV offers for VFX pipelines, and what is not done yet.

## UDIM tiles

- **Target UDIM (VFX)** (`--target udim`): a fixed texel density, charts that
  don't fit spill into 1002, 1003... (ten per row), each material in its own
  tiles. See `density.md`.
- **Gapless numbering:** the packer fills tile after tile, so a fresh unwrap
  has no gaps. After every chart edit in a UDIM layout (Ctrl+arrows, G / R /
  T, pins put back after an unwrap) the tiles in use are renumbered in UDIM
  order as 1001, 1002, 1003... (ten per row), each with its charts
  (`compact_tiles`, chartedit.odin); stacked copies moved outside on purpose
  stay where they are.
- **File names:** the layout images are `<name>_uv_layout.<UDIM>.png` (or `.tif`, `.exr`)
  (`.1001.png`, `.1002.png`...), the `name.1001.ext` convention that Mari,
  Substance Painter, Maya, Houdini and render farms expect.

## UDIM report (`<model>.udim.json`)

Save (GUI and command line) writes it next to the model when the result uses
UDIM tiles or a fixed density, so a publish validator can check the asset
without opening it:

| Key | What |
|---|---|
| `source`, `asset` | The file that was unwrapped and the file written. |
| `resolution`, `padding_px` | Texture size per tile and padding, in texels. |
| `texel_density_px_per_unit` | Texels per model unit at `resolution`. |
| `texel_density_px_per_cm_if_metres` | The same per centimetre, for a file in metres. |
| `density_fixed` | Whether the density was fixed (else the largest that fits). |
| `density_requested_px_per_unit` | Game asset only: the density asked for, when it didn't fit the square. |
| `charts_shrunk` | Charts larger than a tile, scaled down onto a tile of their own (lower density). |
| `tiles`, `tile_count`, `tile_range`, `tile_columns`, `tile_rows` | The tiles in use, in UDIM order. |
| `gapless`, `missing_tiles` | Whether every row in use is filled from its first column, and every row up to the last is in use; the tiles that break it. |
| `texture_pattern`, `layout_pattern` | File names with the `<UDIM>` token. |
| `charts_per_tile`, `charts` | How many charts each tile holds; each chart's tile and triangle count. |

## Seams on deforming models (creatures, characters)

Automatic unwrappers are most often criticised in VFX for seams that show
once the model deforms and is subdivided: across muscles that stretch, over
joints, on the silhouette. A seam's texels are filtered on both sides
separately, so a seam that bends or stretches with the rig shows as a line.
What helps in OzoneUV:

- **Hide seams** pulls seams into occluded, downward-facing places and into
  creases (armpits, the inside of limbs, under the jaw).
- **Feature lines** pulls seams onto valleys and ridges: hems, belts, the
  boundaries of armour plates, where a line is expected anyway.
- **Cross field** lays seams along and around limbs, as in garment patterns:
  a cylinder of a limb gets one seam along its inside.
- **The seam brush** places seams exactly (Cut) or keeps them off a region
  (Keep): paint Keep over faces, joints and other places that deform a lot,
  and Cut along the inner leg, the inner arm, the back of the head.
- **Mirrored seams** gives symmetric creatures the same seams on both halves.
- **Stretch view** shows where the texture would stretch before it is
  painted.

Unwrap the base mesh (the subdivision cage), not the subdivided one; the
subdivision interpolates the UVs.

## Alembic (.abc)

Our own reader and writer of the Ogawa container (Alembic 1.5 and later), no
Alembic library (`alembic.odin`).

- **Import:** every PolyMesh and SubD in the object tree at the first
  sample (animated files: their first frame): `P`, `.faceIndices`,
  `.faceCounts`, and the `uv` parameter (indexed or not, face-varying or per
  vertex), in world space through the Xform objects above them (scale,
  translate, rotate, matrix ops, `.inherits`). Not read: normals (computed
  again), face sets, other UV sets, HDF5 files (Alembic before 1.5: re-export
  them).
- **Export:** one PolyMesh per object under the root, in world space (as
  OBJ), named after the object: `P`, `.faceIndices`, `.faceCounts`,
  `.selfBnds`, an indexed face-varying `uv` (`.vals`, `.indices`) and
  face-varying normals `N`. Quads and polygons stay whole where no seam runs
  through them. Alembic's faces wind clockwise; both ways reverse them.
- **Checked against Blender 5.3:** a gazebo written by OzoneUV imports with
  the same position and UV at every corner as OzoneUV's GLB of the same
  unwrap; a Blender scene (a rotated, scaled cube with a sphere parented to
  it) reads back with Blender's world-space bounds to four decimals.

## 16-bit TIFF and EXR

FILE: Images (GUI) picks the format of the UV layouts and baked chart
textures; on the command line `--layout` takes the format from its extension
(`.png`, `.tif`, `.exr`). Both writers are our own (`imagefile.odin`):

- **TIFF:** RGBA, 16 bits per channel, uncompressed, one strip, unassociated
  alpha (8-bit values times 257).
- **EXR:** single-part scanline, no compression, half float A B G R, linear
  colour (the sRGB values converted), straight alpha.
- Baked textures for glTF / GLB stay PNG: glTF materials can name only PNG and
  JPEG.
