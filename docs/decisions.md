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
   - cut lines on the void box sides, moved within Â±5% to the shortest cut;
   - cuts along existing mesh edges (the paper's "shortest-path" variant,
     with no new triangles);
   - every candidate executed and packed before one is chosen;
   - pieces under 1% of the atlas side are not cut off;
   - weighted seam length, the paper's per-vertex "importance";
   - the budget limits from the paper's tables (+30% and +50%).
2. **Score:** the formula came out of the PDF garbled ("s = b p", Î» = 0.2).
   It was read as *s = p Â· b^(âˆ’Î»)*, packing efficiency times the boundary
   length ratio to the power âˆ’0.2:
   - it is the only reading in which Î» = 0.2 makes sense with p â‰¤ 1 and
     b â‰ˆ 10â€“30;
   - p is our fill: the scale squared, because the square's size is fixed;
   - b is the seam cost relative to the start.

   To undo or change: `BC_LAMBDA` and `score` in `boxcut.odin`.
3. **Our seam cost as the weight:** the paper's "importance" weights are the
   cutter's per-edge seam cost (length Ã— crease factor Ã— visibility, Ã—1000 on
   faces painted Keep). New cuts therefore prefer creases and hidden places,
   and avoid Keep areas, like the cutter's own seams.
4. **Our own addition, "long charts":** a chart longer than half the square
   gets a candidate cut across its middle. The paper's void boxes don't catch
   this case: a band around a lid leaves no void inside its own box, and the
   global voids next to it give lines in the wrong direction. Needed for the
   Kompass (30% â†’ 72%).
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
     72 â†’ 61%, strip 85 â†’ 39%).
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
     nothing in 9â€“11 s: with that many small charts the packer already fills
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
  5â€“37% of the UV area is mirrored (`OZONE_MIRROR=1`). The OzoneUV pipeline has
  none. That's one more reason xatlas stays only for comparison. Not fixed.
- **The mirrored "N" on the Kompass:** the winding test reports no mirrored
  charts in the OzoneUV result. The letter is probably modelled mirrored or
  seen from behind. Not investigated further.
- **Diagnostics added:** `OZONE_MIRROR=1` (mirrored charts) and
  `OZONE_EDGES=1` (edge sharpness, hard edges, seams on them).

## Repository

- `*.pdf` is now ignored by git: research papers (the Box Cutter PDF) stay
  in the folder for reading, but are not committed (copyright, and 34 MB).

## Seams along colour edges of the texture, `texedges.odin`

The user found this idea the most interesting of the edge-guided seams. The
research review (REFERENCES.md, section 5) found no paper that does exactly
this, so it is built from established parts.

1. **Research parts:**
   - Canny (1986) for the edges: Gaussian Ïƒ = 1.4, non-maximum suppression,
     hysteresis with high:low = 2.5. Canny recommends 2:1 to 3:1.
   - Di Zenzo (1986) for the gradient of a colour image: the largest
     eigenvalue of the summed structure tensor. This is the standard
     multi-channel gradient; we use it instead of converting to grey first,
     so a red/green edge of equal brightness is still found.
   - The cost factor has the same form as the ambient-occlusion factor
     (Seamster's idea: seams where they are inconspicuous):
     cost Ã— (1 âˆ’ 0.95Â·strength)^(2Â·setting).
2. **Our choices:**
   - **High threshold:** the 85th percentile of the thinned gradient, but at
     least 0.25. The floor keeps the detector from finding "edges" in smooth
     or noisy textures.
   - **Downscaling:** textures larger than 2048 are halved for edge
     detection.
   - **Sampling:** each mesh edge is sampled along its own UVs, one sample per
     pixel (2â€“256). A sample counts 1 on an edge pixel and 0.5 next to one,
     so the mesh edge that lies exactly on the colour edge wins. With a plain
     "within one pixel" test, the tube test put the slit on the neighbouring
     column.
   - **Material borders:** edges between two different materials count as
     colour edges (strength 1).
   - **Both sides:** an edge takes the stronger value of its two sides.
3. **Off by default** (`--texture-edges 0`, GUI "Texture edges" 0). It is
   new and not yet judged by the artist. A wrong default would change every
   textured model.
4. **Only glTF/GLB and OBJ** read textures for now: the base colour texture,
   `TEXCOORD_0` and `map_Kd`. FBX and Collada textures come later.
5. **Image decoding:** stb_image through the vendor binding read no JPEG
   ("unknown image type"): the linker resolves the symbols to raylib's built-in
   copy, which is compiled for PNG only. Odin's own `core:image/jpeg` can't
   read progressive JPEGs, and the Schooner's textures are progressive. So
   OzoneUV compiles its own copy of stb_image v2.27 (taken from the Odin
   installation, not downloaded; public domain / MIT) with every symbol
   static, behind a three-function shim (`native/ozone_image.c`,
   `lib/ozone_image.lib`, built by `build_deps.bat`).

## Determinism of the cutting

- **Found:** the merge pass for small pieces broke ties by piece number, and
  pieces were numbered in the order the threads finished them, so the Lion
  gave 40 or 41 charts.
- **Fix:** the pieces are sorted by their first face before the merge pass
  too, not only after it.
- **Checked:** four runs on all cores and one on a single thread give
  byte-identical OBJ files; the same holds with pack cuts on (Luger).

## Order of work overnight

1. Box Cutter, then seams along colour edges of the texture (the user's
   choice: "Box Cutter first", and colour edges "interesting").
2. Fixes found on the way: the "repacked" flag lost when the final check
   dropped the cuts (the GUI autotest hung on it), and the nondeterminism
   above.
3. Feature lines in the geometry (Hildebrandt et al. 2005) are left for
   when the user is back: a larger piece of curvature code whose result needs
   the artist's eye.

## Corrections after the user's review (2026-11-29)

- **The Box Cutter score:** the user showed the paper's formula, s = p / b^Î±
  with Î± = 0.2, where b is the boundary length relative to the longest side
  of the initial atlas. That is the reading used in decision 2 above (there
  wrongly called Î»). Dividing b by the starting boundary length instead of
  the atlas side changes s only by a constant factor, so the same cuts win.
  The code now says `BC_ALPHA`.
- **Boundary smoothing:** the paper averages each boundary edge vector with
  its immediate neighbours before minimising E(Î¸) (section 3.2.1). This was
  missing and is now done. Kompass: 72% â†’ 78% packed, with seams 2.19 â†’
  2.15.
- **PDFCraft:** the user has PDFCraft (with an MCP server) for reading
  papers. It wasn't connected in this session, which is why `pdftotext` was
  used.

## Seams on feature lines of the geometry, `featurelines.odin` (2026-11-29)

The user asked for this after the belt on waifu026: "I would expect the top
of the belt to be sectioned off as well". Researched first (REFERENCES.md,
section 1 and section 5), then built and tuned on screenshots of the new
"Lines" view.

1. **Curvature:**
   - Rusinkiewicz 2004 per face, averaged at the vertices as 3D tensors,
     projected into each vertex's tangent plane. The paper rotates frames
     instead; projecting is the common simplification.
   - Checked on a unit sphere: |k| = 1.
2. **Denoising:**
   - Taubin Î»|Î¼ smoothing (Î» 0.5, Î¼ âˆ’0.53) of a copy of the surface,
     radius 0.5% of the model size.
   - 1.5% was tried and smoothed away the belt (the groove is narrower). It
     also didn't lower waifu026's median curvature, so that curvature isn't
     noise but fine real detail (hair, fingers).
3. **Exact lines vs bands:**
   - The exact ridge/valley test (Ohtake, Yoshizawa: an extremum along the
     curvature direction, per vertex) broke lines into fragments on these
     irregular meshes, and the 3% length rule then dropped them.
   - Replaced with curvature bands, as mesh scissoring does (Lee et al.
     2004, minima rule): the strongly curved band is made cheap, and the
     cutter's cheapest path finds its middle.
4. **Strength by rank**, not by an absolute threshold, because the scale of
   detail differs between models:
   - among vertices curved at least twice the median, the weakest 60% count
     nothing and the strongest 10% count fully;
   - valleys count fully, ridges half (minima rule);
   - the guard "at least twice the median" keeps a sphere free of lines.
5. **Hysteresis (Canny):** strong vertices start a line, and connected ones
   of the same kind, curved at least 1.5 times the median, continue it. This
   turned the Lion's short streaks into whole lines along the coils and the
   mane, and gave waifu026 its belt, hems, collar and boot rims.
6. **Lines shorter than 3% of the model size** are dropped (as for sharp
   feature lines in cut.odin).
7. **GUI:**
   - a new toolbar row "FOLLOW" holds "Feature lines" and "Texture edges"
     (the SEAMS row overflowed at 1440 px);
   - a new view "Lines": green for feature lines, cyan for colour edges;
   - `OZONE_VIEW=lines` and `OZONE_LINES=features` for autotest screenshots.
8. **Default 0.5.** At 0.5 it improves both organic models (fewer charts,
   a better worst triangle; the Lion's share over 10% rises by one point, and
   fill drops a few points), and changes nothing on hard-surface models,
   whose lines are sharp edges the cutter already uses:
   - Lion: 45 â†’ 40 charts, worst triangle 21.9 â†’ 17.8;
   - waifu026: 136 â†’ 116 charts, 27% â†’ 24% over 10%, worst 78 â†’ 61;
   - Teapot, Kompass, Hammer: identical; Reloj: +13 of 1,332 charts.

   Texture edges stays off by default: its results were mixed (teapot at 1:
   57% packed). See `docs/feature-lines.md`.

## Parts: charts per texturable part, `parts.odin` (2026-11-29)

The user saw that the belt, the bra and the arm gizmo on waifu026 still
shared charts with the body, and asked whether we were solving the right
problem. Agreed: the cutter only cuts where distortion forces it to, while
artists want parts they texture on their own to be separate charts. The
user decided: make it an option; small repeated pieces (belt loops,
buttons) separate, so stacking can use them later.

1. **Research:**
   - the face adjacency graph (Shamir 2008);
   - Felzenszwalbâ€“Huttenlocher graph segmentation (2004), also used on
     meshes;
   - part salience (Hoffman & Singh 1997).

   No paper segments a textured mesh by its colours for UV unwrapping
   (texture-aware remeshing 2025 comes closest; the learned part unwrappers
   can't ship in one executable).
2. **Edge weight:**
   - the larger of the face colour difference (CIELAB Î”E, from the mean
     texture colour of each face) and 40 Ã— feature-line strength, so a
     full-strength line weighs like a clear colour change;
   - material borders always separate.
3. **Sizes as shares of the surface,** so the result doesn't depend on mesh
   density:
   - "Main parts": k = 100, minimum 1% of the surface, minimum width 1% of
     the model size;
   - "Every accessory": k = 30, minimum 0.03%, minimum width 0.3%.

   These were tuned on waifu026 (k = 3000 gave 1 part, 300 gave 7, 100 gave
   11 garment-like parts).
4. **Minimum width** (salience: a part has a body): without it, "Every
   accessory" turned painted hair strokes into sliver charts (seams 26 â†’ 42,
   worst triangle 100). Width = 2 Ã— area / border length.
5. **Majority filter on the borders:**
   - colour edges often run through a row of triangles, which left a
     zig-zag border;
   - a triangle whose neighbours across two of its three edges agree joins
     them;
   - it is updated in place, in face order: a simultaneous update made the
     two triangles of a quad swap forever (found by the selftest).
6. **Part borders are seams from the start,** like painted seams (never
   through faces painted Keep). The cutter then works inside each part.
7. **Off by default** (the user's decision). GUI: "Parts: Off / Main / All"
   in the FOLLOW row. CLI: `--parts off|main|all`.

## Stacking, `stack.odin` (2026-11-29)

The user decided: add stacking; small repeated pieces separate (Parts
"All"), so they can stack.

1. **Copies at U + 1, always:**
   - a repeating lookup reads the same texels, and bakers and painters
     (Substance) see only one copy, which avoids the known glitches with
     overlapping islands (Polycount);
   - this is rule 12 of `docs/uv-rules.md`;
   - engines need wrap/repeat sampling, which is the default.
2. **Matching:**
   - exact copies are matched by vertex order first: copy-pasted, arrayed,
     mirrored or instanced pieces keep it, and this is exact and fast;
   - otherwise principal axes and nearest vertices, within 1% of the size;
   - rotationally symmetric shapes in another order are not found
     (ambiguous axes). Recorded as a limit.
3. **Touching units are never stacked** (rule 13).
4. **Stacked charts are excluded from Box Cutter,** so original and copies
   stay equal.
5. **"Packed" counts each stack once.**
6. **Off by default.**
7. **The GUI's FOLLOW row** lost its "Lines view" hint to make room; the
   README explains the view.

## Mirror halves (2026-11-29)

The user chose this over smoothing the part borders, before the usage
limit.

1. **Planes from the principal axes, verified by mirroring the vertices:**
   at least 95% must land within 1% of the size (the signature, align,
   verify scheme of the stacking).
2. **Only clean splits:** each side 35–65% of the area, each side
   connected, and the border at most three times the piece's size. Without
   the last two rules the Kompass went from 42 to 507 charts (planes through
   its letters and rings).
3. **Touching halves may stack** when Mirror halves is on, despite rule 13.
   The user opts in; the possible seam on the mirror line is documented.
4. **Off by default, and a separate checkbox** from Stack copies: mirrored
   halves mirror the texture, which is wrong for lettering (the Kompass) and
   right for characters.


## Mirror halves triangulated differently, `mirrortransfer.odin` (2026-11-30)

The artist's requirement for game assets: on a symmetric model (an aircraft
of two halves, a person in symmetric clothing) both halves get exactly the
same UV charts, laid on top of each other. Normals are always baked, and a
mirrored texture on one half is fine.

1. **Planes are verified against the surface, not the vertices:** a mirrored
   vertex counts if it lies within 1% of the size of any triangle. Centre and
   axes are area-weighted. Before, a half triangulated differently (a sculpt,
   a retopology) was never found. The Teapot's body is now split too.
2. **The second half takes the first half's charts:** each triangle, mirrored,
   lands on the first half (nearest triangle facing the same way). Its chart
   is that triangle's chart, smoothed by a majority filter. Its corners take
   the UVs there.
3. **Corners are looked up per triangle, among first-half triangles joined to
   the landing one in UV and near it.** Looking each corner up across the
   whole half let the corners of one triangle land on different layers of the
   dog's fur, which folded the copies (2.2× their area).
4. **Linear extension past the triangle** (unclamped barycentric weights), at
   most about the triangle's own size, so corners past a chart border spread
   out instead of collapsing onto it.
5. **A shared corner is one UV vertex only where its triangles agree.** Where
   they don't, the first half's chart touches itself across its own seam (a
   tube cut open), and the second half gets that seam too. Averaging such
   corners flipped 100 triangles on the dog.
6. **Triangles off the first half's surface** by more than their own size (a
   small asymmetry) keep their own shape through the landing triangle's map.
   Snapping their corners collapsed them.
7. **Accepted only where the halves really match:** per chart, the 3D area
   given to the second half matches the first half's (within 10% of the half
   in all), and at most 5% of the triangles lie off the surface. The Ju 52's
   coarse pieces, cut through their triangles, keep their own charts.
   Otherwise its stretch rose from 1.05 to 1.22.

Results with Mirror halves:
- **Dog:** stretch 1.065, 27% over 10% (1.011 / 27% before; the halves were
  not stacked then).
- **Teapot:** 1.036, 63% over 10%, worst 3.8 (1.043 / 48%, worst 11.9).
- **Rowing boat:** 1.007 / 14% (unchanged).
- **Ju 52:** 1.051 / 2% (1.050 / 3%).
## Hidden faces, `hidden.odin` (2026-11-29)

The user asked why the Kompass letters appear twice, and chose to have both
options (Shrink and Stack).

1. **Hidden = in contact,** not facing down:
   - a straight ray along the normal from four points of the face hits a
     surface facing back within 0.2% of the model size;
   - or 90% of 16 hemisphere rays hit within 1%.
2. **Coplanar contact:** the rays start just inside the face and skip it,
   since a coplanar floor is otherwise missed. `bvh_raycast` got an
   optional face to skip.
3. **The gap was tuned on the Kompass:** 3% made the inner walls of narrow
   letter strokes count as hidden; 0.2% found exactly the letters' bottoms.
4. **Shrink to a tenth in each direction:** enough texels for any colour
   that bleeds there, and practically no space. Shrunk charts count as
   compressed in the stretch figures, by design.
5. **Stack reuses the stacking code** with charts as units: hidden charts
   may only be copies, visible charts only originals. Earlier stacking is
   carried through the rebuild.
6. **Default Normal.**

## Stacking within a piece; exact overlap (2026-11-29)

- **What the user meant by "lay the two W above each other":** stacking
  charts of the same outline even when they belong to one piece. "Stack
  copies" now does this at chart level after the piece-level stacking
  (roles: any chart may be original or copy; existing copies take no part;
  originals are never made copies).
- **Copies were at U + 1,** which hides them outside the square in the UV
  view. New option "Offset copies" (default on, for bakers); off lies them
  exactly on the original.
- **The hidden-faces Stack** remains for the case where only the hidden side
  should be stacked.
- **The stacking selftest's "unrelated shape"** was a cube; its opposite
  faces now stack (correct), so the test uses an irregular blob instead.

## Part borders: min-cut refinement; texture selection (2026-11-29)

- **Jagged part borders:** refined with the Katz & Tal band min-cut, as
  already used for the cutter's splits, rather than smoothing the labels
  further (a majority filter can't move a border by more than a triangle).
  Cost: length / (1 + s / mean s), Katz & Tal's capacity form, with colour
  difference, feature lines and the texture's Canny edges as s.
- **Dinic's max-flow moved to `mincut.odin`** and shared. The cutter's
  output is byte-identical before and after (Lion).
- **Texture-edge strength is computed whenever Parts is on,** not only when
  "Texture edges" is above 0, since parts need it to find the outline. It
  only changes seam costs when "Texture edges" is above 0.
- **Not done: splitting triangles along the outline** for a perfectly crisp
  line. It changes the mesh (vertex count, and any skinning or morph data
  that would come with it), which is the user's decision.
- **A selected chart is no longer tinted** in the Checker and Texture views:
  the tint multiplied into the texture and made it look darker. It gets a
  yellow border on the model instead.
- **Dropped textures are decoded with our own stb_image** (progressive
  JPEGs, always RGBA) instead of raylib's restricted copy.

## Settings panel and tooltips (2026-11-29)

- **The user asked for tooltips on hover and every option in view.** The five
  toolbar rows ran off the right edge at 1440 px. They became a panel on the
  left (410 px), one labelled line per setting under the same headings. A
  control that doesn't fit wraps onto the next line instead of leaving the
  window.
- **Tooltips on every setting and on every option of a choice** (for
  example, each of Normal / Shrink / Stack). They appear after the mouse rests
  for 0.45 s. A disabled control's tooltip adds why it is off ("needs OzoneUV
  seams", "needs Copies").
- **Everything fits at the default 1440 × 900.** In a shorter window the panel
  scrolls with the mouse wheel and shows a scroll bar, rather than hiding
  options. The minimum window size is 1100 × 640.
- **Shorter labels to fit:** the stacking checkboxes are Stack: Copies /
  Halves / Offset, and the seam search is "Cut by".
- **The selected chart's info and buttons are at the top of the UV view,**
  next to the chart. The view legends are at the top of the 3D view.
- **Autotest:** `OZONE_TIPAT="x y"` draws tooltips as if the mouse rested
  there (the real cursor isn't moved), and `OZONE_WINDOW="w h"` sets the
  window size.

## Thin plates (2026-11-29)

- **The can's pull tab had different top and bottom charts.** Its top is
  bevelled, which isn't sharp, so it stayed one piece with the walls; its
  bottom has a sharp edge and was cut off.
- **Followed the artists' convention** of front, back and edge charts for
  thin pieces. The groups come from the faces' directions, as in Variational
  Shape Approximation (Cohen-Steiner et al. 2004), but with three fixed
  proxies (front, back, edge) instead of a fitted number of planes. A plate's
  orientation is known from its thin axis, so fitting proxies isn't needed.
- **One-sided plates included,** because the tab is modelled as two shells.
  That case gets a stricter thinness limit (10% instead of 25%), so gently
  curved sheets aren't cut at 45°.
- **On by default:** it improved stretch on every model it fired on. The
  cost is more seams where there are many plates (reloj +60% seam length),
  so it is a setting.
- **The outer wall can still come out as several thin bands** where sharp
  edges cross it. That is left as it is for now.

## Seams from the file (2026-11-30)

- **The artist asked to use seams already in the file, as a toggle.** There
  are two kinds, so there are two checkboxes:
  - **UV seams:** where the file's UVs differ on an edge's two sides.
  - **Hard edges:** where its normals differ (the game rule in
    `docs/uv-rules.md`: hard edges must be UV seams for normal-map baking).
- **They are forced seams,** like part borders and painted seams. The
  cutter only adds seams where a chart would stretch too much; the merge
  pass never removes them.
- **Flat-shaded files:** a faceted export makes every edge hard. Such a file
  is recognised by hard edges on gentle folds (under 20°) making up more than
  30% of all edge length. Then hard edges are ignored and the status line says
  so. A share of *all* hard edges would misjudge a cube, whose 12 edges are
  most of its edge length but are real hard edges.
- **Both off by default:** they change the result a lot on some files. The
  Kompass's smoothing groups give 297 charts instead of 42.
- **Results with UV seams:** hammer 17 → 47 charts with stretch over 10% 25%
  → 0%; Luger 255 → 433 charts, 5% → 1%; can 11 → 18 charts, 12% → 2%.


## Only my seams (2026-11-30)

The user asked for an option that unwraps with only the artist's placed seams,
without generating new ones.

1. **The artist's seams** are the painted ones and, when taken, the file's UV
   seams and hard edges. Without "From the file" the option uses only painted
   seams; the two stay separate checkboxes.
2. **Every automatic source is off:** splitting for stretch, sharp-edge cuts,
   merges, parts, thin plates, mirror halves, hidden-face borders, the cross
   field, and Box Cutter (the packer skips it; round charts could otherwise
   still be cut once).
3. **The one exception:** a piece that can't be flattened as it is (closed,
   several boundary loops, handles) gets the minimal cut from `make_disk` (a
   slit, a path joining the loops, a cut through each handle). Not flattening
   it would leave overlapping UVs. The status bar and CLI count these pieces.
4. **Huge pieces** (over 40,000 triangles) are flattened anyway, with fewer
   SLIM steps; normally they would be split without trying.
5. **Test** (`--selftest`, "only my seams"): a cube with its top face's rim
   painted gives exactly two charts whose seams are the 16 painted edges; a
   ball with nothing painted gets one cut, counted.

Rowing boat with its file's UV seams: 221 charts (file 219), the same seam
length (331), stretch 1.000.
## Quads stay quads (2026-11-30)

- **The artist asked for quads to stay quads,** in the display and the
  export.
- **The loaders record each triangle's polygon** (`Mesh.face_poly`): OBJ and
  Collada as a fan, FBX through ufbx (its C shim now returns a polygon number
  per triangle). glTF only has triangles.
- **Polygons are kept whole by the cutter:**
  - a polygon's inner diagonals cost ×1000 and are never sharp or forced seams;
  - after every split, a polygon's triangles go to the side with most of its
    area;
  - Box Cutter gives all of a polygon's triangles the same coordinate.
- **Export** recovers each polygon's outline from its triangles, so it doesn't
  depend on how a loader split it. A polygon with a seam inside is written as
  triangles (a fallback that the tests never need).
- **"Keep quads" is a setting,** on by default. It changes Box Cutter's
  choices: the Laterne packs better (42% → 67%, but 5.8 s instead of 1.2 s),
  the Kompass worse (78% → 61%), because its best cuts ran along quad
  diagonals. Triangle meshes come out byte-identical (Lion).

## Pattern-making seams, step 1: the cross field (2026-11-30)

- **The user chose the garment pattern-making approach** (Pietroni et al.
  2022) for seam placement. Step 1 is its cross field.
- **Knöppel et al. 2013 instead of Diamanti 2014:** the same goal (the
  smoothest cross field with soft alignment), but one sparse linear solve
  instead of a nonlinear optimisation, and it runs on our own solver.
- **Curvature from the feature-line code** (Rusinkiewicz tensors, denoised
  and smoothed), moved into the shared `curvature_setup`. The feature lines
  are unchanged; the Lion's output is byte-identical.
- **Conjugate gradients instead of Cholesky:** the system is well
  conditioned, since every face is pulled towards a target. On waifu026
  (1.3 M unknowns) the solve takes 110 iterations and 2.6 s instead of 78 s.
- **Field view** in the GUI, so the field can be judged before seams depend
  on it. Seen so far: the thigh's crosses follow the leg. On faceted CAD
  parts (the spyglass's flat steps) the smoothed curvature is meaningless
  and the field is arbitrary there. That will be handled by sharp edges,
  which are seams anyway.

## Pattern-making seams, step 2: drift in the edge cost (2026-11-30)

- **Instead of a second cutter, the field's drift goes into every edge's
  seam cost.** It plays the role of the paper's tracing-graph weight. The
  existing cutter then follows the field in all of its choices, and its
  split-until-bound and merge passes play the paper's insertion and removal.
  This was much less new machinery, and it reuses the flattening, merging,
  stacking and packing that already work.
- **Factor 1 + 8 × setting × sin²(2θ)**, scaled by 0.3 + 0.7 × anisotropy,
  so the arbitrary field in isotropic areas constrains seams less.
- **Default 0 (off)** until the artist has judged it. On waifu026 it turns
  the legs into trouser-leg pieces.

## Cross field on by default (2026-11-30)

- **Default 0.5,** at the user's request after the artist's test on waifu026
  with Parts Main: the shorts came out as front and back panels, the top as a
  band and the boot cuff as its own piece.
- **The drift is now weighted purely by anisotropy** (it was 0.3 + 0.7 × that).
  Where the shape gives no direction, such as a sphere or a flat sole, the
  field is only smoothed in from the neighbours and mustn't steer seams. The
  sphere test caught this: its equator cut came out 10% long.
- **Round objects keep their own rule:** the field factor is divided back out
  on components the cutter finds round (one slit, or two halves along the
  equator).

## GPU where it gives the same answer (2026-11-30)

The user asked for the GPU "deterministically, where sensible". Profiled
first (OZONE_TRACE; waifu026, Lion, Ju 52, dog):

| Phase | Time | GPU? |
|---|---|---|
| Seam visibility (rays) | 0.3-2 s | No: too little time to matter, and float ray tests differ on a GPU |
| Cutting and flattening (SLIM) | 16-122 s | No: floating-point solves whose results steer the seams; a GPU rounds differently, so the charts would depend on the machine |
| Packing: placement search | 87 µs per search | No: a GPU round trip alone takes longer (0.18 ms) |
| Packing: rasterising chart masks | most of the packing on big charts | Yes |

1. **Exact integer rasterising first** (`raster.odin`): corners snapped to
   1/256 texel, edge tests in integers. CPU and GPU then produce the same
   bits; a machine without a GPU gets the same result. Also faster on the CPU
   (Lion: 63 -> 45 s of CPU time).
2. **Shape cache** (`packer.odin`): the strategies start at the same scale and
   step the same way, so the same chart at the same angle and scale was
   rasterised many times (boat 20x, Lion 12x). One cache per unwrap, keyed by
   chart content, angle, scale and padding, up to 512 MB. This was the big
   win: waifu026 packing 65 -> 8 s, whole unwrap 193 -> 132 s.
3. **Direct3D 11 compute** (`gpu.odin`): built into Windows, nothing to
   install; the shader compiler is loaded at runtime. Charts with at least 2048
   triangles go there; triangles up to 64 texels across are done on the GPU
   (so every product fits in 32 bits), bigger ones on the CPU; bits are set
   with atomic OR, which gives the same result in any order.
4. **Trusted only after a check:** on first use a test set is rasterised on
   both; any difference or error and the GPU is not used. `OZONE_GPU=0`
   switches it off.
5. **Gain:** about 10% of the packing at 2048 (the cache already removed most
   of the work), 35% at 4096 (Lion 4.7 -> 3.1 s). The Lion's OBJ at 4096 is
   byte-identical with and without the GPU; a selftest checks the same.

## Stacked copies inside the square by default (2026-11-30)

The user: "In Ruderboot currently some packed parts fall outside the UV map.
This is not allowed." With Copies on, 392 of the boat's 4,226 UVs lay at
U + 1 (Offset, for bakers); with Halves 1,042 of 4,602.

1. **Offset is off by default:** copies lie exactly on their original. It
   stays available (GUI "Offset", CLI `--stack-offset`).
2. **Originals reserve their copies' space:** a copy from the mirror transfer
   can reach a little past its original's outline (UVs extended past the
   border); 15 of the boat's UVs still left the square that way. The packer
   now draws an original together with its copies' triangles.
3. **Copied triangles never collapse:** one the lookup left collapsed or
   turned over is laid out with its own shape through the landing triangle's
   map; where that collapses too (the landing triangle stands across it), it
   keeps its own half's UVs as a small chart. Kompass with Halves: stretch
   13.4 -> 1.000; dog: worst triangle 160 -> 26.

Afterwards no UV is outside the square on the boat, teapot, dog, Ju 52 or
Kompass, with or without Copies and Halves.
