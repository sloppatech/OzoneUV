# Export: objects, materials, lightmap UVs, stacked copies

Code: `export.odin` (writers), `exportmeta.odin` (what the loaders record,
shared preparation, lightmap parameters), `export_test.odin` (selftest).

## Objects and materials

The unwrap works on one welded world-space mesh. Besides it, every loader now
records, for the export only:

- `Mesh.objects` / `Mesh.face_object`: the source's objects and which object
  each triangle belongs to. OBJ: one object per distinct (`o`, `g`) pair.
  glTF: one per node that shows a mesh (an instanced mesh gives one object per
  node). FBX: one per mesh node (from the ufbx shim). Collada: one per
  `instance_geometry`. Each object keeps the world transform the loader
  applied (identity for OBJ).
- `Mesh.materials` / `Mesh.face_mat`: every material with name, base colour
  (OBJ `Kd`, glTF `baseColorFactor`, FBX base/diffuse colour) and base colour
  texture (file path as found next to the model, else as written; embedded
  image bytes kept once in `Mesh.embedded`). `face_material` / `images` (used
  by Texture edges and Parts) are unchanged, so unwrap results are unchanged.
- `Mesh.mtllibs`: an OBJ's `mtllib` files.

The writers:

| | Objects | Materials | Transforms |
|---|---|---|---|
| OBJ | `o` / `g` lines as in the source | `usemtl` per face; `mtllib` points at the source's .mtl (relative path), or a new `<name>.mtl` (`Kd`, `d`, `map_Kd`) when the source was not an OBJ | none (world space) |
| glTF / GLB | a node and a mesh per object | a primitive per material; materials with `baseColorFactor`, `metallicFactor` 0, `roughnessFactor` 1 and the base colour texture (relative URI, or the embedded image in the buffer, each image once) | node `matrix` = the object's world transform; positions and normals in the object's space |
| FBX | a Model and Geometry per object | Material (DiffuseColor, Opacity) per used material, `LayerElementMaterial` by polygon; Texture + Video (each image once; embedded bytes as `Content`) | Lcl Translation / Rotation (Euler XYZ) / Scaling when the transform has no shear; otherwise world space |

A mirroring transform (negative determinant): the loaders turned the
triangles' winding; glTF and FBX writers turn it back, so the importer's own
turn gives the same faces. Objects are written flat: node hierarchies are not
kept (each object gets its world transform as its own).

Objects are written in object order, polygons within an object in file order.
Objects with no written faces are left out.

Not kept: other material properties (metallic/roughness of glTF sources,
normal maps, ...), vertex colours, skinning, animation, node hierarchies,
cameras and lights. OBJ and FBX output reference embedded-only textures
by name only (no image file is written); glTF/GLB embed them.

## Unused UV entries

Writers compact the UV arrays at write time (`export_prepare`): only entries a
written corner uses are written, in their original order. Lion.obj: 83 792
`vt` written, all used (before: 6 834 unused at (0, 0)). The unwrap result
itself is unchanged (cache and packing share its arrays). Kompass: per-corner
UVs identical to the previous build, 1 155 instead of 1 171 `vt`.

## Lightmap UV set

`--lightmap [RES]` (CLI, default 128) / **Lightmap UVs** (GUI checkbox next
to Layout PNG) runs a second unwrap with `lightmap_params`:

- stacking, halves and Offset off; hidden faces in Stack mode become Shrink,
  so every face has its own space (rule 15);
- resolution RES, padding `--lightmap-padding` texels (default 2, minimum 2;
  rule 17);
- quality at most 0.2 (fewer charts); everything else as the main unwrap
  (painted seams included).

Written as `TEXCOORD_1` (glTF), UV layer 1 named "Lightmap" (FBX), and for OBJ
(one UV set only) as `<name>_lightmap.obj` next to the OBJ, the same file with
the lightmap UVs. In the GUI the lightmap unwrap runs when saving (the save
takes one unwrap longer).

The CLI checks the result (`lightmap_overlaps`): UV triangles sampled at 4x
RES (samples inside two different charts) and a conservative texel footprint
at RES (texels touched by two charts).

| Model | Charts | Res | Used | Overlapping samples | Shared texels |
|---|---|---|---|---|---|
| Ruderboot_LP.fbx | 118 | 128 | 46% | 0 | 0 |
| Kompass_UV_Test.obj | 39 | 128 | 56% | 0 | 0 |
| old_soviet_teapot | 28 | 128 | 70% | 0 | 0 |
| Poulpe_all.obj | 982 | 256 | 62% | 0 | 0 |
| ju52.glb | 1454 | 128 | 2% | 0 | 0 |
| ju52.glb | 1454 | 1024 | 50% | 0 | 0 |

A model of many separate pieces needs a larger lightmap: at 128 texels and
2 texels padding, 1454 charts leave almost no room. The CLI prints a hint when
less than 20% is used. Keeping Pack cuts on matters: with them off,
Ruderboot's lightmap used 25% instead of 46% (long ring charts).

## Leaving stacked copies out

`Unwrap_Result.face_stacked` (set by the OzoneUV packer) marks the triangles
of stacked copy charts. `--drop-stacked-copies` / **Drop copies** (GUI) passes
it as `Export_Options.drop_faces`: those faces, and the vertices and UV
entries only they use, are not written. Default off.

## Tests

`export_meta_selftest`: two identical cubes as objects "A" and "B" with
materials "red" / "blue", B under a moved, turned and mirrored transform;
stacking on. Written as OBJ, GLB, glTF, FBX and read back: 2 objects with
their names, every face's object and material name, positions within 6e-7,
UVs within 6e-7. Unused UV entries: 108 of 113 written. Lightmap: 0
overlapping samples and 0 shared texels (the stacked main set: 79 707
overlapping samples), all inside the square; TEXCOORD_1, FBX layer
"Lightmap" and the OBJ companion written. Stacked copies dropped: 48 of 96
triangles were copies, 48 written.

Round trips through OzoneUV's loaders (`OzoneUV --describe FILE` prints
objects, transforms and materials): Poulpe_all.obj -> OBJ / GLB / FBX: 14
objects, 3 materials with the same triangle counts; Ruderboot_LP.fbx -> FBX:
20 objects with their transforms, its material and texture reference;
old_soviet_teapot -> GLB: 5 objects with their transforms, texture by
relative URI; ju52.glb -> FBX -> GLB: 53 objects, 66 materials, embedded
texture written once (FBX 4.5 MB, GLB 3.6 MB). Not yet checked by opening the
files in Blender or 3ds Max.
