# Stacking: identical pieces share UV space

2026-11-29. Code: `stack.odin`. Setting: "Stack copies" (GUI, FOLLOW row) and
`--stack`, **default off**.

## What it does

Buttons, rivets, bolts, belt loops and mirrored halves of a model are
textured once: their charts lie on top of each other, so they take the
texture space of one. This is the "stack identical islands" of DCC packers.
Each copy lies exactly on its original, inside the 0–1 square. With Offset,
it is placed one whole UV unit to the right (U + 1) instead: a repeating
texture lookup reads the same texels, and bakers and painters, which only
look inside the square, see one copy (rule 12 in `docs/uv-rules.md`).
The packer reserves the space of the original and all its copies together.

## How (sources in `REFERENCES.md`)

1. **Units:** pieces that are cut apart anyway, meaning separate shells of
   the mesh, also split at part borders when Parts are on.
2. **Candidates:** the same number of faces and vertices, area within 0.5%,
   and the same principal moments (orientation-independent invariants of the
   covariance). Units that touch are never stacked (rule 13).
3. **Matching** (signature, alignment, verification, as in Mitra et al.'s
   symmetry detection):
   - **In vertex order** (copy and paste, arrays, mirror modifiers,
     instances): the best rigid motion by Horn's quaternion method, also for
     the mirrored copy. Every vertex must lie within 0.1% of the size.
   - **Otherwise:** principal axes aligned (8 sign choices, mirrored ones
     included), every vertex paired with the nearest original vertex (within
     1% of the size), and faces matched through their vertices.
4. **Copying:** the copy gets the original's charts and UVs exactly, corner
   by corner. The packer places only the original; copies take its place +1
   in U. Box Cutter leaves stacked charts alone (their charts must stay
   equal).

## Results

| Model | Parts | Copies (mirrored) | Packed |
|---|---|---|---|
| Ju 52 | Off | 112 (57) | 72% → 75% |
| Ju 52 | All | 335 (95) | — |
| Luger | Off | 2 | 82% |
| Reloj | Off | 2 | 74% |
| Monster can | All | 8 (1) | 76% |

The packed figure counts each stack once.

## Test

`--selftest`, "stacking": a lumpy shape and a copy that is mirrored, turned
90° and has its faces and corners in another order. The copy takes exactly
the original's UVs, moved by U + 1, and an unrelated cube is left alone.

## Limits

- **One connected mesh with two symmetric halves** (a body made with a
  mirror modifier and then welded) is a single unit. Its halves only stack
  if Parts splits them, or after a later step that detects the symmetry
  plane and splits along it.
- **Rotationally symmetric shapes** with vertices in another order (a
  re-modelled button) have no distinct principal axes and are only found
  when their vertices are in the same order.
- **Similar but not identical shapes** (more than 1% apart) are not stacked.
- **With "Parts: All", printed graphics split parts:** the Monster can's
  label is divided into strips along its design. Use "Main" or Off for such
  models.

## Mirror halves (added 2026-11-29)

Setting: "Mirror halves" (needs "Stack copies") and `--mirror`, default off.

A piece that is one welded mesh but mirror-symmetric (a body made with a
mirror modifier) is split along its plane of symmetry before cutting. The
two halves then stack as mirrored copies.

- **Candidate planes:** the three planes through the piece's centre,
  perpendicular to its principal axes.
- **A plane counts** if at least 95% of the vertices, mirrored across it,
  lie within 1% of the piece's size of its surface (any triangle, not only a
  vertex, so halves triangulated differently count). Centre and axes are
  area-weighted. That allows a sculpt's small asymmetries.
- **Only clean splits:** both halves 35–65% of the area, each half one
  connected piece, and the border at most three times the piece's size. A
  plane through fine structure, such as the Kompass's letters, zig-zags and
  would make hundreds of small charts.
- **Touching allowed:** the two halves touch at the plane, which rule 13
  normally forbids. The user switches this on knowingly. With tangent-space
  normal maps the mirror line can show a seam, especially where the surface
  there isn't flat.
- **Mirrored texture:** both halves show the same texture, mirrored, so
  lettering or other asymmetric details read backwards on one side. Keep it
  off for such models.

Results:
- **Teapot:** 5 symmetric pieces split, 1 pair stacked, packed 81% → 85%.
- **Ju 52:** 141 copies.
- **Kompass:** 1 plane, no change.
- **Test** (`--selftest`, "mirror halves"): a welded, mirror-symmetric shape
  is split at its plane, and one half stacks onto the other.

**Halves triangulated differently** (added 2026-11-30, `mirrortransfer.odin`):
where the halves don't mirror each other vertex for vertex (a sculpt, a
retopology, the dog), the second half takes the first half's charts:

- **Charts:** each triangle, mirrored, lands on the first half (the nearest
  triangle facing the same way) and takes its chart. A majority filter keeps
  the chart borders from zig-zagging.
- **UVs:** each corner gets the first half's UV at its mirror point, looked
  up per triangle among the first-half triangles joined to the landing one,
  so a corner can't jump to another layer close by (fur shells, a fin's two
  sides). Past a chart border the UVs are extended linearly.
- **Seams:** a corner is one UV vertex where its triangles agree, and split
  where the first half's chart meets itself across its own seam.
- **Asymmetric bits** (more than their own size off the mirrored surface),
  and triangles the lookup left collapsed or turned over, keep their shape
  through the landing triangle's map. Where even that collapses (the landing
  triangle stands across the face), the triangle keeps the UVs of its own
  half's unwrap, as a small chart of its own (the Kompass had one).
- **Copies may reach past the original's outline** (extended UVs): the packer
  reserves the original's and its copies' triangles together, so nothing
  overlaps or leaves the square.
- **Only where the halves match:** the copies' chart areas must match the
  first half's within 10% of the half, and at most 5% of the triangles may lie
  off the surface. Otherwise (the Ju 52's coarse pieces, cut through their
  triangles) the piece keeps its own charts.
- The copies stack like any other (on the original; U + 1 with Offset).
- **Test** (`--selftest`, "mirror halves, triangulated differently"): the same
  shape with every triangle of one half split at its centre. All 2112 corners
  land on their mirror point's UV, and none is flipped or collapsed.

## Charts of the same outline within a piece, and exact overlap (added 2026-11-29)

The user expected the Kompass letters to appear once: the two W charts (the
letter's top and its bottom) laid on top of each other.

- **Within a piece:** "Stack copies" now also compares the charts within a
  piece, not only separate pieces. Two charts of the same outline,
  mirrored or not, stack: a letter's top and bottom, a card's front and
  back, a cube's opposite faces. Charts that touch never stack (rule 13).
  A chart that is already an original is never made a copy, so stacks don't
  chain.
- **"Offset copies"** (off by default since 2026-11-30, when the user ruled
  that no part may lie outside the UV square; CLI `--stack-offset` turns it on):
  - **off:** copies lie exactly on their original inside the 0–1 square;
  - **on:** copies are moved by U + 1, so bakers see one copy.

**Kompass** (`--stack`): 8 charts stacked, and each letter appears once in
the UV map.

**Test:** an L-shaped prism's top and bottom stack, and with the overlap
option everything stays inside 0–1.
