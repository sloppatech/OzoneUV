# Seams on feature lines of the geometry

2026-11-29. Code: `featurelines.odin`. Setting: "Feature lines" (GUI,
FOLLOW row) and `--feature-lines F`, 0..1, **default 0.5**. View: "Lines"
(green).

## Why

Artists cut along the visible lines of a model: where a belt meets the
body, the hem of a garment, the rim of a boot, the fold of a sleeve. On a
dense sculpt such a line is a groove spread over several edges, each only
slightly bent, so the cutter's per-edge crease angle doesn't see it. Here the
lines come from the surface's curvature.

## How (sources in `REFERENCES.md`)

1. **Denoise** a copy of the surface with Taubin's λ|μ smoothing (1995),
   over a radius of 0.5% of the model size.
2. **Curvature tensor per face** from the vertex normals along its edges
   (Rusinkiewicz 2004). The tensors are averaged at the vertices, then
   smoothed over the 1-ring (the filtering of Hildebrandt et al. 2005).
3. **Valley and ridge bands:** the sign of the principal curvature that is
   largest in absolute value (the definition of Ohtake et al. 2004 and
   Yoshizawa et al. 2005). As in mesh scissoring (Lee et al. 2004, after
   the minima rule), the strongly curved band is made cheap, and the
   cutter's cheapest path finds its middle.
4. **Strength by rank:**
   - among vertices curved at least twice the model's median, the weakest
     60% don't count and the strongest 10% count fully;
   - valleys count fully, ridges half.
5. **Hysteresis** (as in Canny): strong vertices start a line, and connected
   vertices curved at least 1.5 times the median continue it. Lines shorter
   than 3% of the model size are dropped.
6. **Seam cost:** cost × (1 − 0.95·strength)^(2·setting), the same form as
   Hide seams and Texture edges.

## Results (default settings otherwise)

| Model | Feature lines | Charts | Seams | Over 10% | Worst | Packed | Seams on lines |
|---|---|---|---|---|---|---|---|
| Lion | 0 | 45 | 392 | 51% | 21.9 | 73% | 29% |
| Lion | **0.5** | 40 | 384 | 52% | 17.8 | 73% | 32% |
| waifu026 | 0 | 136 | 25.7 | 27% | 78 | 75% | 35% |
| waifu026 | **0.5** | 116 | 25.7 | 24% | 61 | 72% | 39% |
| waifu026 | 1 | 88 | 23.1 | 30% | 30 | 73% | 47% |
| Teapot, Kompass, Hammer | 0 / 0.5 | identical | | | | | |
| Reloj | 0 / 0.5 | 1332 / 1345 | same | 15 / 16% | same | 74% | |

- **Organic models improve:** fewer charts and a better worst triangle,
  for a few points of fill.
- **Hard-surface models don't change:** their lines are sharp edges, which
  the cutter already uses.
- **What the view shows** on waifu026: lines along the top and bottom of the
  belt, the hem of the shorts, the edges of the top, the collar, the
  armband, the boot rims and hair strands. On the Lion: the serpent's coils
  and the strands of the mane.
- **The belt on waifu026:** it is drawn more sharply in its colour texture
  than in its geometry (the model comes from an image-to-3D pipeline). So
  Texture edges helps it too: cyan in the Lines view runs exactly along the
  belt.

## Test

`--selftest`, "feature lines": a tube with a narrow groove around it (like
the top of a belt). All detected line length lies at the groove, and the
valley runs all the way round. A unit sphere has no lines (curvature 1
everywhere).

## Limits

- The strength is a band, not an exact line. The cutter finds the middle,
  but a seam may run along either side of a very wide groove.
- **Thin details that are fine but real** (hair strands, fingers) count as
  lines too. That's usually right for hair. Where it isn't, Keep painting
  (the seam brush) overrides it.
- **Cost:** about 1–3 s on a 650k-triangle mesh.
