# Pattern-making seams

2026-11-30. Code: `crossfield.odin` (field), `cut.odin` (edge costs).
Settings: "Cross field" (GUI, FOLLOW) and `--cross-field F`, 0..1, default 0.5 (since 2026-11-30, after the user's test on waifu026 with Parts Main).
View: "Field".

## Why

Seam placement is the artist's main complaint. Our cutter splits wherever
stretch demands it, by shape-blind fields (axes, spectral, distance from the
tips). A pattern maker, and a texture artist, places seams by the shape's
structure instead:
- rings where a limb or sleeve ends,
- one long seam down the least visible side,
- pieces close to rectangles.

Pietroni et al. 2022 ("Computational Pattern Making from 3D Garment Models")
do this automatically. Their seams follow a cross field that is aligned with
the principal curvature directions.

## How

1. **Cross field** (step 1, `crossfield.odin`): per face, two perpendicular
   directions.
   - **Smooth with soft alignment** (Knöppel et al. 2013, one sparse linear
     solve by conjugate gradients; waifu026 2.6 s). The pull towards the
     principal curvature directions is weighted by their anisotropy (Bommes et
     al. 2009), so a cylinder pulls fully and a sphere or flat area hardly.
   - **Open borders** pull fully, so the field meets them squarely.
2. **Seams along the field** (step 2): the paper traces seams in a graph
   that charges each step for its drift from the field. Here that drift is
   part of every edge's seam cost: 1 + 8 × Cross field × sin²(2θ), where θ
   is the angle between the edge and the field. The factor is 0 along a
   direction and highest at 45°, and is scaled by the anisotropy, so it doesn't
   steer seams where the shape gives no direction (a sphere, a flat sole).
   Round objects keep their own rule (one slit, or two halves).

   All of the cutter's seam choices then follow the field: the slit that
   opens a closed piece (lengthwise), the min-cut that settles a split (a
   ring), the joins between holes, and the merge pass. The cutter's "split
   until the stretch bound holds, then merge what isn't needed" takes the
   place of the paper's insertion and removal.

## Results (waifu026, Parts off)

| Cross field | Charts | Seams | Over 10% |
|---|---|---|---|
| 0 | 116 | 25.7 | 24% |
| 1 | 100 | 28.1 | 27% |

The pieces change in kind. Each leg becomes one trouser-leg piece with a
lengthwise seam, and the torso a band; without the field, a thigh piece was
split across the hip. Combined with Parts (rings at clothing borders), the
pieces should come out garment-like.

## Tests

`--selftest`:
- "cross field": an open tube's crosses run along and around it.
- "seams along the cross field": an open, slightly twisted tube is opened by
  a seam along its length.

## Next (todo)

- **Explicitly traced loops and border-to-border paths** as split
  candidates (the paper's tracing graph), if rings need it.
- **Darts, symmetry, and the paper's limit of 6–8 corners per piece.**
- **Curvature at a larger scale on noisy sculpts:** 90% of waifu026 counts as
  directional.