# Pattern-making seams

2026-11-30. Code: `crossfield.odin` (field), `cut.odin` (edge costs).
Settings: "Cross field" (GUI, FOLLOW) and `--cross-field F`, 0..1, default 0.5 (since 2026-11-30).
View: "Field".

## Why

Seam placement is the weakest part of the result. Our cutter splits wherever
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
- "frames" (`patterns_test.odin`): a flat frame of four mitred bars (triangles
  only) has 4 joints and unwraps into 4 charts; a flat ring of 16 segments has
  none.
- "symmetric seams": a welded symmetric shape at Quality 1 has 1 plane and
  at least 95% of its seams mirrored (a plain cut is symmetric there too, so
  this guards the code path rather than showing the gain).
- "darts": a spherical cap (down to y = −0.22 on a unit sphere) is 2 charts
  without darts and 1 with, with a shorter seam.

## Frames: each bar its own chart (2026-12-01)

Code: `bars.odin`. Part of "Thin plates" (on by default; `--no-plates` turns
it off too).

**Why:** the Laterne's sides are flat rings of four bars meeting at mitred
(45°) corners, and its corner posts are triangular prisms. A flat ring
flattens without stretch, so the cutter kept each side whole: a rectangle
with a hole and one slit. Each post's three faces meet at hard edges (90°,
135°), so they came out as separate strips joined to the rings.

**How:**
- **Elements:** the file's polygons; a mesh of triangles pairs each triangle
  with the coplanar neighbour across its longest shared edge.
- **A joint** is an edge between two elements that are bars (long side at
  least 4 times the short side, at least 2% of the model's size long), lie
  within 10° of one plane, turn by more than 70°, and meet at a mitre (the
  edge runs at 25–65° to both bars, and is short against both). Joints are
  seams from the start.
- **A bar's long sides** (a long edge running along both faces' long
  direction, covering most of their length) are not hard edges, when both
  faces end in a joint, or one does and the other is walled in by hard edges,
  joints and borders on all sides (the inner face of a corner post). Faces
  that run on into smooth surface (the roof) don't join. Such an edge is not
  sharp for the cutter (`Seam_Marks.join`), so a post becomes one chart: a
  tube open at both ends, slit along one long edge, flat without stretch.
- `OZONE_BARS=1` prints every joint and joined edge.

**Results** (Pack cuts off; the Laterne also with the default Few):

| Model | Joints | Charts | Seams | Over 10% | Packed |
|---|---|---|---|---|---|
| Laterne | 20 | 22 → 25 | 11.4 → 7.37 | 3% → 3% | 42% → 82% |
| Laterne, Pack cuts Few | 20 | 29 → 25 | 11.9 → 7.37 | 3% → 3% | 67% → 82% |
| Hammer | 4 | 18 → 15 | 79.9 → 77.2 | 17% → 17% | 68% → 68% |
| Locker | 8 | 211 → 211 | 59.5 → 54.4 | 0% → 0% | 88% → 91% |
| Luger | 2 | 254 → 256 | 1720 → 1720 | 5% → 5% | 72% → 72% |
| Ju 52 | 4 | 1462 → 1462 | 5.33e4 → 5.32e4 | 2% → 2% | 71% → 71% |
| Lion, teapot, Kompass, spyglass, monster can, Ruderboot, reloj | 0 | unchanged | | | |

The Laterne's posts, bars and the ledge on top are now one chart each; the
rings are gone. Sculpts (Lion, reloj) had sliver pairs that looked like bars
until the minimum length, the 10° plane and the mitre angle were required.

## Symmetric seams (2026-12-01)

Code: `symseams.odin`. Setting: "Pattern: Mirrored seams" (GUI, SEAMS) and
`--sym-seams`, **default off**. Off when Stack: Halves is on (that already
splits and stacks the halves).

**How:**
1. **Pass one:** the symmetric pieces are split along their planes
   (`symmetry_borders`, as for Mirror halves) and cut as usual. Only the seams
   inside the first half are kept.
2. **Mirrored:** each seam vertex goes to the nearest vertex of the other
   half (within 1% of the model's size); each seam edge becomes the shortest
   edge path between its two mirrored ends (one edge where the halves mirror
   vertex for vertex, the nearest path where they are triangulated
   differently).
3. **Pass two:** the whole mesh is cut again with that seam set as seams from
   the start and the plane open: charts that cross the plane stay whole and
   are symmetric themselves (a back piece "cut on the fold"). Where such a
   chart is too distorted, the cutter splits it as usual.

The cutter runs twice. `OZONE_SYMDEBUG=1` also runs a plain cut and prints
the share of first-half seam length whose mirror edge is a seam too.

**Results** (Pack cuts off):

| Model | Planes | Seams mirrored | Charts | Seams | Over 10% | Time |
|---|---|---|---|---|---|---|
| Dog (furry, sculpt) | 26 | 58% → 86% | 275 → 257 | 46.3 → 43.9 | 24% → 28% | 38 → 56 s |
| Teapot | 8 | 65% → 72% | 27 → 27 | 4700 → 4590 | 50% → 50% | 0.5 → 0.6 s |
| Monster can | 7 | 95% → 97% | 11 → 11 | 1.34 → 1.35 | 12% → 12% | |
| Ruderboot | 18 | 93% → 96% | 113 → 113 | 263 → 263 | 15% → 15% | |
| Kompass, spyglass | 5 / 1 | 95% / 98%, unchanged | | | | |

Hard-surface models are already nearly symmetric (their cutter seams follow
their axes); the sculpt gains most. Not measured on waifu026 and diosa (too
slow with other jobs running: two cuts of 650k triangles).

## Darts (2026-12-01)

Code: `cut.odin` (`try_darts`). Setting: "Pattern: Darts" (GUI, SEAMS) and
`--darts`, **default off**.

Fang & Ding (2014): where a garment piece can't lie flat, a dart (a slit from
its border) relieves it; the same idea as the cone points of Boundary First
Flattening. Here, where the cutter would split a piece for stretch:
1. **The tip:** the triangles' symmetric Dirichlet energy above 1, area
   weighted, summed at the vertices and spread by 8 rounds of averaging, times
   the vertex's distance from the border. So the tip goes where the stretch
   sits deep inside (the top of a cap), not at the stretched rim.
2. **The dart:** the cheapest path (the cutter's seam costs) from the tip to
   the border. The piece is flattened again.
3. **Kept** if the energy is within half the allowed distortion (a split
   leaves its halves well inside the bound, and a dart just under it made
   hard-surface models more stretched), the outline doesn't cross itself, the
   chart is at most 1.5 times longer than before (no unrolled ribbons), and
   the darts cost less than the split's seam. Up to 3 darts per piece, each
   towards the worst place left; otherwise the split goes ahead.

`OZONE_TRACE=1` prints every try.

**Results** (Pack cuts off; corners: see below):

| Model | Charts | Seams | Over 10% | Worst | Packed |
|---|---|---|---|---|---|
| Spherical cap (selftest) | 2 → 1 | 3.29 → 1.74 | | | |
| Lion | 49 → 30 | 451 → 433 | 36% → 36% | 6.25 → 6.25 | 73% → 72% |
| Dog | 275 → DOG_C | 46.3 → DOG_S | 24% → DOG_O | 5.12 → DOG_W | 75% → DOG_P |
| Teapot | 27 → 22 | 4700 → 4370 | 50% → 40% | 3.39 → 1.82 | 76% → 63% |
| Hammer | 15 → 13 | 77.2 → 65.2 | 17% → 24% | 2.18 → 2.18 | 68% → 72% |
| Monster can | 11 → 10 | 1.34 → 1.16 | 12% → 27% | 1.23 → 1.24 | 74% → 75% |
| Luger | 256 → 242 | 1720 → 1720 | 5% → 5% | 4.08 → 2.27 | 72% → 28% |
| Kompass, Ruderboot, spyglass | unchanged | | | | |

- **Fewer charts and shorter seams everywhere,** as intended.
- **The cost:** on several models more of the surface is over 10% (a darted
  piece keeps more stretch than two split halves), and on the Luger one long
  piece becomes a 70 × 1 ribbon that the packer can only fit by shrinking
  everything (28%); with the default Pack cuts (Few) the Luger packs 72%
  (78% without darts). Hence off by default.

## Corners per chart (measured, 2026-12-01)

Code: `corners.odin`, `OZONE_CORNERS=1` on the command line. Pietroni et al.
keep 6–8 corners per piece. Each outline is walked by arc length; the turn at
a point is the angle between the directions to the points 3% of the loop's
length before and after it (a corner rounded over short edges counts once). A
corner is a local peak of the turn over 45°; near-right if 60–120°.

| Model (defaults, Pack cuts off) | Corners per chart | Near-right | Worst | Charts over 8 (surface) |
|---|---|---|---|---|
| Laterne | 3.5 | 2.2 | 6 | 0 |
| Teapot | 4.3 | 3.7 | 13 | 2 of 27 (18%) |
| Hammer | 6.0 | 4.7 | 14 | 2 of 15 (37%) |
| Monster can | 3.2 | 1.2 | 9 | 2 of 11 (1%) |
| Spyglass | 5.8 | 1.3 | 10 | 3 of 9 (3%) |
| Kompass | 4.1 | 2.7 | 10 | 1 of 37 (7%) |
| Luger | 4.1 | 2.8 | 19 | 22 of 256 (58%) |
| Ruderboot | 3.5 | 2.9 | 15 | 2 of 113 (19%) |
| Lion | 8.1 | 4.7 | 15 | 24 of 49 (51%) |
| Dog | 5.1 | 4.0 | 16 | 31 of 275 (55%) |

Most charts are within the limit; the ones over it are the big ones (half of
the surface on the Lion, the dog and the Luger). No rule acts on corners yet.

## Next (todo)

- **A corner limit that acts:** split or merge differently where a big chart
  has more than 8 corners (the measure is in place).
- **Darts:** a per-triangle limit as well as the piece's energy; refuse
  ribbons by their aspect, not only their growth.
- **Explicitly traced loops and border-to-border paths** as split
  candidates (the paper's tracing graph), if rings need it.
- **Curvature at a larger scale on noisy sculpts:** 90% of waifu026 counts as
  directional; meaningless curvature at sharp steps (spyglass). Not started.