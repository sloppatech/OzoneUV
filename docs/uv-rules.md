# Rules for good game-asset UV maps

2026-11-28. These are the rules OzoneUV aims to follow, collected from engine
documentation (Unreal, Unity), tool documentation (Substance 3D Painter,
Autodesk Maya, NVIDIA Omniverse) and artist guides (Frozenbyte, Blender
Studio, Polycount). There is no single industry standard, and figures differ
between engines and studios. Where sources disagree, both figures are given.

Status: **done**, **partly** or **planned** (with where it is planned).

## Texture UVs (the main UV set)

| #   | Rule                                                                                                                                 | Why                                                                                                                                                                                       | OzoneUV status                                                                                                                                                                                                                |
| --- | ------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | **Even texel density**: every chart gets the same number of texels per metre, unless an artist deliberately gives hidden parts less. | Uneven density shows as blurry and sharp patches next to each other. Several guides call stretch and uneven density a bigger problem than where the seams are.                            | **Done.** Own packer: one scale for every chart (Datsun: 96% → 10% of the surface off by more than 10%).                                                                                                                     |
| 2   | **Low distortion**: no visible stretching or squashing inside a chart.                                                               | A checker pattern must stay square; stretched textures look smeared. (For some use cases streched textures make sense)                                                                    | **Done.** SLIM with the Seams/stretch slider; "over 10%" and worst triangle are measured. A local polish step evens out triangles stretched more than 2× (`polish.odin`). |
| 3   | **Seams where the mesh has hard edges.** Where normals are split (hard edge, smoothing-group border), the UVs must be split too.     | Otherwise the baked normal map jumps across the edge with no UV room for it, which gives baking artefacts. A seam there costs no extra vertices, since the hard edge already splits them. | **Done.** OzoneUV cuts edges sharper than 80° and sharp feature lines; "From the file" (`--hard-edges`) makes the file's own hard edges (split normals) seams. |
| 4   | **Seams hidden** in creases, on hard edges, underneath, behind, and in occluded places.                                              | Seams can show as colour or lighting breaks in game.                                                                                                                                      | **Done.** Crease-weighted seam cost, ambient occlusion and the facing term (Hide slider), seam brush.                                                                                                                         |
| 5   | **As few seams and islands as the distortion allows.**                                                                               | Every UV seam duplicates vertices in the game mesh, and many small islands waste padding and are hard to paint.                                                                           | **Done.** One seam (or two mirrored halves) on round objects, merging of small pieces.                                                                                                                                        |
| 6   | **Enough padding between charts**, sized to the texture resolution.                                                                  | Texture filtering, mipmaps and block compression (DXT/BC works in 4×4 blocks) mix in neighbouring texels. Too little padding bleeds colour across seams at a distance.                    | **Done** (Padding setting, default 4 texels at 2048). Unity's minimum is 2 texels; older Epic docs say 4 for compression. Lower mip levels need more padding; texture painters also dilate colour into the gaps, which helps. |
| 7   | **Power-of-two texture sizes** (512, 1024, 2048, 4096).                                                                              | Some engines build no mipmaps for other sizes (Unreal), or resize the texture first (Unity).                                                                                              | **Done.** The Size choices are all powers of two.                                                                                                                                                                             |
| 8   | **Use the space well**: little empty area, large charts on the main parts.                                                           | Empty texture area is wasted memory.                                                                                                                                                      | **Partly.** Own packer: 63–82% fill, better than xatlas's on most test models (`docs/packing.md`). Long thin charts still limit the scale.                                                                                     |
| 9   | **Charts oriented sensibly**: upright for things with a direction (bricks, wood grain, text); straight edges on hard-surface parts.  | Easier to paint; straight edges pack tighter and line up with the texel grid.                                                                                                             | **Partly.** Upright option done (costs 0–6% fill); "Straighten" lays strips straight and horizontal (`docs/straighten.md`, off by default). Straight edges on other hard-surface charts: todo.                                                                                                                                      |
| 10  | **All charts inside the 0–1 square**, except mirrored copies offset on purpose (rule 12).                                            | Bakers and painters only read the 0–1 square.                                                                                                                                             | **Done.**                                                                                                                                                                                                                     |
| 11  | **No flipped triangles** inside a chart.                                                                                             | A flipped triangle shows the texture mirrored and breaks the normal map's tangent space.                                                                                                  | **Done.** SLIM never flips triangles.                                                                                                                                                                                         |

## Mirroring and stacking

| # | Rule | OzoneUV status |
|---|---|---|
| 12 | Symmetric parts may share UV space (stacked or mirrored shells), which doubles their texel density. For baking, the mirrored copies are moved by a whole UV unit (for example U + 1), so only one copy is inside 0–1 when the bake runs. The texture still repeats onto them. | **Done** ("Stack copies", "Mirror halves", `docs/stacking.md`): copies lie on their original inside 0–1 by default (no UV outside the square); "Offset" (`--stack-offset`) moves them to U + 1 for baking. |
| 13 | Shells that touch each other on the model (for example the two halves of a face across the centre line) shouldn't be stacked carelessly. Tangent-space normal maps can show a seam on the mirror line, especially where the centre line isn't flat. | **Done.** Charts and pieces that touch are never stacked. Mirror halves is the one exception: the halves touch at the centre line, the seam lies there, and the setting's tooltip and `docs/stacking.md` say so. |
| 14 | Overlapping is fine for texture UVs, never for lightmap UVs (rule 15). | **Done.** Overlaps appear only with stacking on; the lightmap set (`--lightmap`, "Lightmap UVs") never stacks and is checked for overlaps. |

## Lightmap UVs (a second UV set)

| #   | Rule                                                                                                                                                                                                                                                                    | OzoneUV status                                                                                                       |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------- |
| 15  | **No overlaps at all**: every face needs its own space, because each one gets its own lighting.                                                                                                                                                                         | OzoneUV's normal output already doesn't overlap, so it is valid as a lightmap layout.                                |
| 16  | **Even density** over the whole model (Unreal normalises it).                                                                                                                                                                                                           | Same as rule 1.                                                                                                      |
| 17  | **Padding measured in lightmap texels.** Lightmaps are small (32–256 texels), so padding takes a large share. Unity: at least 2 texels between charts; Unreal sets padding from the minimum lightmap resolution; the outer border needs none, since the engine pads it. | **Done.** `--lightmap [RES]` (default 128) writes a second UV set: padding at least 2 lightmap texels, fewer rounder charts (`docs/export.md`). |

## For the export

- Engines rebuild tangents for normal maps (MikkTSpace in Unreal, Unity,
  Blender and glTF). The normal map baker and the engine must use the same
  tangent basis. OzoneUV writes no tangents, so engines compute their own.
- A seam and a hard edge in the same place cost no more vertices than either
  one alone.

## What follows for OzoneUV

Done: the own packer (rules 1, 8, part of 9), the file's hard edges as seams
(rule 3), mirroring and stacking (rules 12–13), the lightmap set (rules
14–17), straight strips (part of 9).

Open (todo):
1. Straight edges on hard-surface charts other than strips (rule 9).
2. Higher packing fill on long thin charts (rule 8).
3. Lightmaps of models with many small pieces need merged charts (ju52: 2%
   of a 128 map used).

## Sources

- [Autodesk Maya: UV mapping tips](https://help.autodesk.com/cloudhelp/2017/ENU/Maya/files/GUID-1CEF8A5B-1051-40F1-ACFE-F29AD066F56F.htm)
- [NVIDIA Omniverse SimReady: UV layout best practices](https://docs.omniverse.nvidia.com/simready/latest/simready-asset-creation/uv-best-practices.html)
- [Frozenbyte: 3D asset workflow, UV mapping](https://wiki.frozenbyte.com/index.php/3D_Asset_Workflow:_UV_Mapping)
- [Blender Studio: a UV unwrapping guide](https://studio.blender.org/blog/a-uv-unwrapping-guide)
- [BeamNG: UV unwrapping](https://documentation.beamng.com/modding/vehicle/vehicle-art/uv-unwrapping/)
- [Polycount: UV mapping for industry standard](https://polycount.com/discussion/215112/uv-mapping-for-industry-standard)
- [Polycount: hard edges and UV splits](https://polycount.com/discussion/comment/1689433)
- [Adobe Substance 3D Painter: texture dilation or padding](https://experienceleague.adobe.com/en/docs/substance-3d-painter/using/technical-support/workflow-issues/export-issues/texture-dilation-or-padding)
- [Android developers: texture optimisation (power-of-two sizes, mipmaps)](https://developer.android.com/games/optimize/textures)
- [Unreal Engine: understanding lightmapping](https://dev.epicgames.com/documentation/unreal-engine/understanding-lightmapping-in-unreal-engine)
- [Unreal Engine: generating lightmap UVs](https://dev.epicgames.com/documentation/unreal-engine/generating-lightmap-uvs-in-unreal-engine)
- [Unreal Engine 3: unwrapping UVs for lightmaps (4-texel padding)](https://docs.unrealengine.com/udk/Three/LightMapUnwrapping.html)
- [Unity: generating lightmap UVs](https://docs.unity3d.com/ru/Manual/LightingGiUvs-GeneratingLightmappingUVs.html)
- [Autodesk Maya: mirrored normal maps](https://help.autodesk.com/cloudhelp/2017/ENU/MayaLT/files/GUID-A8BE0CCD-C144-4822-853E-EDA45FE392BD.htm)
- [Polycount: offsetting mirrored UVs for baking](https://polycount.com/discussion/comment/2782475/)
