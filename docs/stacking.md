# Stacking: identical pieces share UV space

2026-11-29. Code: `stack.odin`. Setting: "Stack copies" (GUI, FOLLOW row) and
`--stack`, **default off**.

## What it does

Buttons, rivets, bolts, belt loops and mirrored halves of a model are
textured once: their charts lie on top of each other, so they take the
texture space of one. This is the "stack identical islands" of DCC packers.
Each copy is placed one whole UV unit to the right (U + 1). With a repeating
texture lookup it reads exactly the same texels. Bakers and painters, which
only look inside the 0–1 square, see one copy (rule 12 in
`docs/uv-rules.md`).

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
