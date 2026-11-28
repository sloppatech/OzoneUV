# Decisions made without the user

The user asked for work to go on overnight (2026-11-28/29), with sensible
decisions made alone, research preferred over home-made solutions, and every
decision recorded here. Each entry says what was decided, why, and how to
undo it.

## Box Cutter (cuts to pack tighter), `boxcut.odin`

Source: M. Limper, N. Vining, A. Sheffer, *Box Cutter: Atlas Refinement for
Efficient Packing via Void Elimination*, ACM TOG 37(4), SIGGRAPH 2018. The
user put the PDF into the project folder, and its text was read with
`pdftotext`.

1. **Followed from the paper:**
   - the iterative cut-and-repack loop;
   - void boxes in the packed atlas (global) and in each chart's own box
     (local), n = 4 of each;
   - the local frame from the smallest L1 length of the boundary edges;
   - cut lines on the void box sides, moved within ±5% to the shortest cut;
   - cuts along existing mesh edges (the paper's "shortest-path" variant,
     with no new triangles);
   - every candidate executed and packed before one is chosen;
   - pieces under 1% of the atlas side are not cut off;
   - weighted seam length, the paper's per-vertex "importance";
   - the budget limits from the paper's tables (+30% and +50%).
2. **Score:** the formula came out of the PDF garbled ("s = b p", λ = 0.2).
   It was read as *s = p · b^(−λ)*, packing efficiency times the boundary
   length ratio to the power −0.2:
   - it is the only reading in which λ = 0.2 makes sense with p ≤ 1 and
     b ≈ 10–30;
   - p is our fill: the scale squared, because the square's size is fixed;
   - b is the seam cost relative to the start.

   To undo or change: `BC_LAMBDA` and `score` in `boxcut.odin`.
3. **Our seam cost as the weight:** the paper's "importance" weights are the
   cutter's per-edge seam cost (length × crease factor × visibility, ×1000 on
   faces painted Keep). New cuts therefore prefer creases and hidden places,
   and avoid Keep areas, like the cutter's own seams.
4. **Our own addition, "long charts":** a chart longer than half the square
   gets a candidate cut across its middle. The paper's void boxes don't catch
   this case: a band around a lid leaves no void inside its own box, and the
   global voids next to it give lines in the wrong direction. Needed for the
   Kompass (30% → 72%).
5. **Round objects:** their charts are never cut by void cuts. They may get
   *one* cut exactly across the middle of a long chart: on a closed band that
   is the mirror of its existing seam, which the artist's rule allows (one
   seam, or two mirrored). Only once per chart (`halved`).
6. **Default "Few"** (+30% seam cost at most). This is the smallest budget
   in the paper's tables. The artists want few seams; the cut must also pay
   for itself in the score.
7. **Simplifications:**
   - the local void raster marks each triangle's bounding box (coarse but
     conservative);
   - only the largest void per chart is used;
   - the rounds stop when no candidate improves the score by 0.5% (the paper:
     a fixed number of attempts without enough improvement).
8. **Candidates per void box: the two cheapest sides.**
   - Every side of every box as a candidate was too slow: about 35 packs per
     round, so the Lion took +29 s.
   - Only the cheapest side was fast, but lost much of the gain (Kompass
     72 → 61%, strip 85 → 39%).
   - The two cheapest sides keep the full gain at about a third of the work.
     This is close to the paper, which evaluates a pair of lines per box.
9. **Minimum gain:** a cut is kept only if the estimated fill grows by at
   least 2% (the paper's "minimum improvement"). Without it, the Spyglass got
   2 more charts for no visible gain.
10. **Final check with the full packer:** the cuts are chosen with the quick
    estimate (6 strategies, coarse grid), which can underrate the uncut
    charts. On the teapot the full search (48 strategies) packed them just as
    well. So both versions are packed in full, and the cuts are kept only if
    they still win on the same score. Cost: one more full pack, only when
    cuts were made.
11. **Limits for speed:**
   - not run above 600 charts. Poulpe (1,101 charts) and Reloj (1,335) gained
     nothing in 9–11 s: with that many small charts the packer already fills
     the gaps;
   - at most 16 rounds;
   - not run on a stable repack (after a brush stroke the layout must not
     change).
12. **Pack-only changes now change charts:** with cuts on, Size, Padding and
   Rotate can change the charts, because cuts depend on the packing. The
   selftest for the cache ("same charts after padding/size/rotate change")
   now runs with cuts off; Box Cutter has its own test.

## Smaller findings

- **xatlas mirrors charts:** with the xatlas seam search and flattener,
  5–37% of the UV area is mirrored (`OZONE_MIRROR=1`). The Ozone pipeline has
  none. That's one more reason xatlas stays only for comparison. Not fixed.
- **The mirrored "N" on the Kompass:** the winding test reports no mirrored
  charts in the Ozone result. The letter is probably modelled mirrored or
  seen from behind. Not investigated further.
- **Diagnostics added:** `OZONE_MIRROR=1` (mirrored charts) and
  `OZONE_EDGES=1` (edge sharpness, hard edges, seams on them).

## Repository

- `*.pdf` is now ignored by git: research papers (the Box Cutter PDF) stay
  in the folder for reading, but are not committed (copyright, and 34 MB).
