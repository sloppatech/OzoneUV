# Seams along colour edges of the texture

2026-11-29. Code: `texedges.odin`. Setting: "Texture edges" (GUI, SEAMS
row) and `--texture-edges T`, 0..1, default 0 (off).

## Idea

A seam where the colour changes anyway (skin against cloth, hair against
face, paint against bare metal) is hidden by that change. Models that come
with a texture already show where those places are. As far as the research
review found (`REFERENCES.md`, section 5), no published unwrapper uses this.

## How it works

1. **Textures:** each material's base colour texture is read (glTF/GLB:
   `baseColorTexture`; OBJ: `map_Kd` in the `.mtl`; FBX: the PBR base colour or
   diffuse texture, embedded or as a file, or the scene's only texture file when
   no material uses one; Collada: the diffuse texture through sampler, surface
   and image), together with the file's own UVs. Files are found as written, by
   name next to the model, or in a `textures` folder there.
2. **Colour edges** come from Canny's detector (1986), run on the colour
   gradient of Di Zenzo (1986), so edges between equally bright colours count
   too. The steps: Gaussian σ 1.4, non-maximum suppression, then hysteresis.
   The high threshold is the 85th percentile of the thinned gradient (at
   least 0.25), and the low one is high / 2.5.
3. **Edge strength:** every mesh edge is sampled along its own UVs, one
   sample per texel. A sample counts 1 on an edge pixel and 0.5 next to one.
   Edges between two materials count as 1.
4. **Seam cost:** the cutter multiplies each edge's cost by
   (1 − 0.95·strength)^(2·setting), the same form as the visibility factor of
   "Hide seams".

## Results

| Model | Texture edges | Charts | Seams on colour edges | Over 10% | Packed |
|---|---|---|---|---|---|
| Teapot | 0 | 26 | 18% | 57% | 79% |
| Teapot | **0.5** | 25 | **28%** | **34%** | 75% |
| Teapot | 1 | 22 | 38% | 64% | 57% |
| Waifu026 | 0 | 125 | 22% | 27% | 74% |
| Waifu026 | 1 | 85 | 53% | 31% | 71% |
| Reloj | 0 / 0.5 / 1 | 1335 / 1351 / 1383 | 26% / 28% / 29% | 15–18% | 74–76% |

- **0.5 is the sensible strength.** At 1, the teapot body (a round object,
  which may not be cut further) becomes one large chart that dominates the
  square.
- **Hard-surface models** (Reloj) hardly change: there, the geometry
  decides.
- **To judge:** whether seams on colour edges look better can only be seen
  on the model in 3D. That's for the artist.

## Test

`--selftest`, "seams on colour edges": an open tube whose texture is red
between two angles. Without the setting the slit lies on column 3; with it,
on column 8, one of the two colour edges.

## Not yet

- **FBX and Collada** textures are not read.
- **Only `TEXCOORD_0`** is used, not other texture coordinate sets.
- **Faint and noisy textures:** photo textures may have edges everywhere. The
  0.25 threshold floor limits that, but it hasn't been tested on
  photogrammetry.
- **A view of the colour edges** on the model in the GUI, like the "Hidden"
  view.
