# OzoneUV's own cutting ("Seam search: OzoneUV")

2026-11-28. Replaces xatlas's chart search, which makes many jagged charts
(1314 on the lion). Code: `cut.odin`. Flattening: `slim.odin`. Packing is
still xatlas's (`pack.odin`).

## Rules

- **Round objects** (closed and nearly spherical: sphericity above 0.9) get
  **one seam**, or **two mirrored halves**. A closed shape is first opened by
  one slit; if that is too distorted it may be split once, never more. This
  is the artists' rule for games, so the seam can be hidden.
- **Seams prefer creases.** Each edge costs its length × 1/(1 + 4·angle),
  doubled for concave edges, so seams follow concave and sharp edges where
  they are easiest to hide. Edges sharper than 80° are always seams
  (hard-surface corners).
- **Quality slider = how much distortion a piece may keep** before it is
  split. The measure is the symmetric Dirichlet energy, where 1 is perfect
  and 1.035 is roughly ±15% local scale:

| Quality | Allowed energy | Meaning |
|---|---|---|
| 0 | 1.25 | fewest seams |
| 0.4 (default) | 1.05 | balanced |
| 1 | 1.005 | least stretch |

## Algorithm, per piece

1. **Make it a disk.** A closed piece gets one slit between its two farthest
   points (weighted shortest paths). Several boundary loops are joined by
   shortest paths. Any handles left are opened by a tree–cotree cut graph.
2. **Flatten** it: LSCM, then SLIM (stops when a step gains less than 0.1%).
   If the energy is within the bound, the piece is accepted.
3. **Otherwise split it in two:**
   - The split is the best level set of one of seven fields: x, y, z, the
     three principal axes, and the Fiedler vector of a crease-weighted
     Laplacian.
   - Score: seam cost / √(smaller half's area), so seams are short and halves
     balanced. Axis fields give straight seams on modelled objects, such as
     the exact equator of a sphere.
   - Stair-steps are smoothed, and islands join their surroundings.
   - Both halves go back to step 1.

Pieces over 40k triangles that aren't round are split without a trial
(organic pieces that big are never flat enough, and flattening them is slow).
`OZONE_TRACE=1` prints every decision with timings. `OZONE_THREADS=n` sets the number of
worker threads.

## Results

| Mesh | xatlas + SLIM | **OzoneUV** |
|---|---|---|
| Sphere | 8–9 jagged charts | **1 piece (Quality 0) or 2 mirrored halves along the equator**, 1.8 s at 120k triangles |
| Cube | 6 charts | 6 charts (its faces), worst stretch 1.003 |
| Gazebo | 304 charts, 1% over 10% | 293 charts, 1% over 10%, 0.4 s |
| Lion, Quality 0 | 1314 charts, seams 2550, 1% over 10% | 25 charts, seams 431, 72% over 10% |
| Lion, Quality 0.4 | | 63 charts, seams 495, 57% over 10% |
| Lion, Quality 0.7 | | 236 charts, seams 876, 19% over 10%, packed 80% |
| Lion, Quality 1 | | 1140 charts, seams 1850, 4% over 10% |

The lion row is the trade-off the slider controls: a third of xatlas's seam
length at Quality 0.7.

## Known limits and next steps

- **Lion timing:** pieces are cut on all cores (one worker per core, own
  scratch per worker). Results are byte-identical to a one-thread run
  (`OZONE_THREADS=1`). Lion: 26 s on one thread, 9.4 s on 12 (Quality 0.4).
  The first seconds are the sequential splits of the whole mesh. Parallel
  factorization inside one big piece would be the next speed-up.
- **Tiny slivers** can still be badly stretched (worst 29× on the lion at
  Quality 0.4). The energy weights by area, so slivers count little. A
  per-triangle cap would catch them.
- **Cracked meshes** (unwelded duplicate vertices) look open, so a cracked
  sphere is not "round". Load-time welding with a tolerance would fix this.
  The test sphere had exactly this problem until its generator was fixed.
- **Seam brush (added, `brush.odin`):** painted seams are seams from the
  start and are never reopened by the merge pass. Kept faces make their edges
  cost 1000×, so slits, splits, the min-cut and merges route around them.
  Strokes snap to the cheapest edge path (A* over edge length × seam cost).
  Tests: a painted pole-to-pole seam on a sphere is used as its one seam
  (seam 3.14 = painted 3.14); a kept cap gets no seam; picking rays hit the
  right point with Y or Z up.
  Not yet: the marks are not saved with the mesh (only while the file is
  open), and there is no CLI input for them.
- **Fewer islands (added):**
  - Sharp edges are pre-cut only where they form feature lines (chains at
    least 3% of the model size), not on sculpted spikes.
  - A merge pass (up to three rounds, in parallel) joins every piece under
    200 triangles to the neighbour it shares the longest seam with. A merge
    is kept only if the result is a disk within the distortion bound (or 2%
    of the neighbour's own).
  - Lion: 57 → 38 charts, 55 → 17 small pieces. About 5 of those are separate
    shells in the mesh; the rest would add much distortion if merged.
- **Smarter split fields (added):** besides the axes and the Fiedler vector,
  each split tries distance fields from up to four extremities of the piece
  (farthest-point sampling). Their level sets are rings around protrusions,
  allowed to cut off 10–90% of the piece, so the best seam is a short ring at
  a narrow place. Lion: 40 charts in recognisable parts (head and mane, body,
  base, serpent); seam length 383 → 364; exposure 0.43 → 0.37 (surface
  0.62); packing 68% → 74%; distortion a little higher (53% → 62% over 10%).
- **Hiding seams (added):** per-vertex ambient occlusion (BVH, 48 fixed
  rays, all cores) times a facing term (downward surfaces count as hidden)
  scales each edge's seam cost by (0.05 + 0.95·visibility)^(2·Hide). Each
  split is then refined by a min-cut in a band around the seam (Katz & Tal
  2003, Dinic max-flow), so the seam follows the cheapest nearby edges:
  creases and hidden places. Round objects skip the refinement so their
  halves stay mirrored.
  - Lion, Hide 0 → 1: seam exposure (length-weighted visibility) 0.44 → 0.40,
    against a surface average of 0.62. The refinement also cut the lion's
    distortion (58% → 40% over 10% at Hide 0) and the worst triangle
    (28.7 → 10.7). The hiding effect is modest: most seam positions come
    from the split fields.
- **Seam placement for games** isn't there yet:
  - ambient occlusion (seams under the chin, between legs),
  - the artist's seam brush,
  - choosing *where* a sphere's slit or equator goes (for example facing
    away from the camera, or on the underside).
- **Packing** of large, ragged pieces is 50–60% at low Quality. Our own
  packer is a later step.
