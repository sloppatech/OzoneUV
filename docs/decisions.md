# Decisions

What was decided, why, and how to undo it. Research is preferred over
home-made solutions; where a paper was adapted, the entry says how.

## Box Cutter (cuts to pack tighter), `boxcut.odin`

Source: M. Limper, N. Vining, A. Sheffer, *Box Cutter: Atlas Refinement for
Efficient Packing via Void Elimination*, ACM TOG 37(4), SIGGRAPH 2018.

1. **Followed from the paper:**
   - the iterative cut-and-repack loop;
   - void boxes in the packed atlas (global) and in each chart's own box
     (local), n = 4 of each;
   - the local frame from the smallest L1 length of the boundary edges, each
     boundary edge vector averaged with its immediate neighbours first
     (section 3.2.1; Kompass 72% → 78% packed);
   - cut lines on the void box sides, moved within ±5% to the shortest cut;
   - cuts along existing mesh edges (the paper's "shortest-path" variant,
     with no new triangles);
   - every candidate executed and packed before one is chosen;
   - pieces under 1% of the atlas side are not cut off;
   - weighted seam length, the paper's per-vertex "importance";
   - the budget limits from the paper's tables (+30% and +50%).
2. **Score:** s = p / b^α with α = 0.2 (`BC_ALPHA`): p is the fill (the scale
   squared, the square's size being fixed), b the boundary length relative to
   the start. The paper divides by the initial atlas's longest side instead;
   that changes s by a constant factor, so the same cuts win.
3. **The cutter's seam cost as the weight:** the paper's "importance" is the
   cutter's per-edge seam cost (length × crease factor × visibility, ×1000 on
   faces painted Keep). New cuts prefer creases and hidden places and avoid
   Keep areas.
4. **Added: "long charts":** a chart longer than half the square gets a
   candidate cut across its middle. The paper's void boxes miss this case: a
   band around a lid leaves no void in its own box, and the global voids next
   to it give lines in the wrong direction. Kompass 30% → 72%.
5. **Round objects:** never cut by void cuts. They may get one cut exactly
   across the middle of a long chart: on a closed band that mirrors its
   existing seam, which the round-object rule allows (one seam, or two
   mirrored). Once per chart (`halved`).
6. **Default "Few"** (+30% seam cost at most), the smallest budget in the
   paper's tables. A cut must also pay for itself in the score.
7. **Simplifications:**
   - the local void raster marks each triangle's bounding box (coarse but
     conservative);
   - only the largest void per chart is used;
   - the rounds stop when no candidate improves the score by 0.5% (the paper:
     a fixed number of attempts without enough improvement).
8. **Candidates per void box: the two cheapest sides.**
   - Every side of every box: about 35 packs per round, Lion +29 s.
   - Only the cheapest side: much of the gain lost (Kompass 72 → 61%,
     strip 85 → 39%).
   - The two cheapest sides keep the gain at about a third of the work, close
     to the paper's pair of lines per box.
9. **Minimum gain:** a cut is kept only if the estimated fill grows by at
   least 2% (the paper's "minimum improvement"). Without it the Spyglass got
   2 more charts for no visible gain.
10. **Final check with the full packer:** cuts are chosen with the quick
    estimate (6 strategies, coarse grid), which can underrate the uncut
    charts (teapot: the full search packed them as well). Both versions are
    packed in full and the cuts kept only if they still win on the same
    score. Cost: one more full pack, only when cuts were made.
11. **Limits for speed:**
    - not run above 600 charts (Poulpe, 1,101 charts, and Reloj, 1,335,
      gained nothing in 9–11 s);
    - at most 16 rounds;
    - not run on a stable repack (after a brush stroke the layout must not
      change).
12. **Pack-only settings can change charts** with cuts on (Size, Padding,
    Rotate), because cuts depend on the packing. The cache selftest runs with
    cuts off; Box Cutter has its own test.
13. **Candidates packed two at a time** (each estimate uses six threads; two
    use a 12-thread machine). Only two trial copies exist at once, judged in
    the original order, so results are identical. waifu026: 33.5 → 23.4 s.

## Diagnostics

- `OZONE_MIRROR=1`: mirrored charts. `OZONE_EDGES=1`: edge sharpness, hard
  edges, seams on them. `OZONE_TRACE=1`: phase times, packing work, GPU use.
- The Kompass's "N" reads mirrored although the winding test finds no
  mirrored chart in the OzoneUV result: the letter is modelled that way or
  seen from behind.

## Repository

- `*.pdf` is ignored by git: papers stay in `papers/` for reading but are not
  committed (copyright, size).

## Seams along colour edges of the texture, `texedges.odin`

No paper does exactly this, so it is built from established parts.

1. **Research parts:**
   - Canny (1986) for the edges: Gaussian σ = 1.4, non-maximum suppression,
     hysteresis with high:low = 2.5 (Canny recommends 2:1 to 3:1).
   - Di Zenzo (1986) for the gradient of a colour image: the largest
     eigenvalue of the summed structure tensor, so a red/green edge of equal
     brightness is still found.
   - The cost factor has the form of the ambient-occlusion factor (Seamster:
     seams where they are inconspicuous): cost × (1 − 0.95·strength)^(2·setting).
2. **Choices:**
   - **High threshold:** the 85th percentile of the thinned gradient, at least
     0.25, so smooth or noisy textures give no "edges".
   - **Downscaling:** textures larger than 2048 are halved for edge detection.
   - **Sampling:** each mesh edge along its own UVs, one sample per pixel
     (2–256). A sample counts 1 on an edge pixel and 0.5 next to one, so the
     mesh edge exactly on the colour edge wins (a plain "within one pixel" test
     put the tube test's slit on the neighbouring column).
   - **Material borders** count as colour edges (strength 1).
   - **Both sides:** an edge takes the stronger value of its two sides.
3. **Off by default** (`--texture-edges 0`): results are mixed (teapot at 1:
   57% packed), and a default changes every textured model.
4. **Formats:** glTF/GLB (`baseColorTexture`), OBJ (`map_Kd`), FBX (PBR base
   colour or diffuse, embedded or as a file; the scene's only texture file when
   no material uses one), Collada (diffuse through sampler, surface and
   image). Files are found as written, by name next to the model, or in a
   `textures` folder there.
5. **Image decoding:** OzoneUV compiles its own copy of stb_image v2.27
   (public domain / MIT) with every symbol static, behind a three-function
   shim (`native/ozone_image.c`, `lib/ozone_image.lib`, `build_deps.bat`).
   The vendor binding resolved to raylib's copy, built for PNG only, and Odin's
   `core:image/jpeg` can't read progressive JPEGs (the Schooner's textures).

## Determinism of the cutting

- The merge pass for small pieces broke ties by piece number, and pieces were
  numbered in the order threads finished them (Lion: 40 or 41 charts). Pieces
  are now sorted by their first face before the merge pass too.
- Four runs on all cores and one on a single thread give byte-identical OBJ
  files, also with pack cuts on (Luger).

## Seams on feature lines of the geometry, `featurelines.odin` (2026-11-29)

Purpose: sections such as the top of a belt come off as their own charts.

1. **Curvature:** Rusinkiewicz 2004 per face, averaged at the vertices as 3D
   tensors, projected into each vertex's tangent plane (the paper rotates
   frames; projecting is the common simplification). Unit sphere: |k| = 1.
2. **Denoising:** Taubin λ|μ smoothing (λ 0.5, μ −0.53) of a copy, radius
   0.5% of the model size. 1.5% smoothed away the belt and didn't lower
   waifu026's median curvature (fine real detail, not noise).
3. **Bands, not exact lines:** the exact ridge/valley test (Ohtake,
   Yoshizawa) broke into fragments on irregular meshes. Curvature bands, as in
   mesh scissoring (Lee et al. 2004, minima rule): the band is made cheap and
   the cutter's cheapest path finds its middle.
4. **Strength by rank:** among vertices curved at least twice the median, the
   weakest 60% count nothing, the strongest 10% fully; valleys fully, ridges
   half (minima rule). The "twice the median" guard keeps a sphere free of
   lines.
5. **Hysteresis (Canny):** strong vertices start a line; connected ones of the
   same kind, curved at least 1.5 times the median, continue it.
6. **Lines shorter than 3% of the model size** are dropped.
7. **GUI:** "Feature lines" and "Texture edges" under FOLLOW; the "Lines"
   view (green feature lines, cyan colour edges); `OZONE_VIEW=lines`,
   `OZONE_LINES=features` for autotests.
8. **Default 0.5:** better on organic models, no change on hard-surface ones
   (their lines are sharp edges the cutter already uses):
   - Lion: 45 → 40 charts, worst triangle 21.9 → 17.8;
   - waifu026: 136 → 116 charts, 27% → 24% over 10%, worst 78 → 61;
   - Teapot, Kompass, Hammer: identical; Reloj: +13 of 1,332 charts.

## Parts: charts per texturable part, `parts.odin` (2026-11-29)

The cutter only cuts where distortion forces it to; parts textured on their
own (a belt, a bra, an arm gizmo) should be separate charts, and small
repeated pieces (belt loops, buttons) separate so they can stack.

1. **Research:** the face adjacency graph (Shamir 2008);
   Felzenszwalb–Huttenlocher graph segmentation (2004); part salience
   (Hoffman & Singh 1997). No paper segments a textured mesh by colour for
   unwrapping (texture-aware remeshing 2025 comes closest; learned part
   unwrappers can't ship in one executable).
2. **Edge weight:** the larger of the face colour difference (CIELAB ΔE of the
   faces' mean texture colours) and 40 × feature-line strength; material
   borders always separate.
3. **Sizes as shares of the surface** (independent of mesh density):
   - Main: k = 100, minimum 1% of the surface, minimum width 1% of the size;
   - All: k = 30, minimum 0.03%, minimum width 0.3%.

   Tuned on waifu026 (k = 3000: 1 part; 300: 7; 100: 11 garment-like parts).
4. **Minimum width** (2 × area / border length): without it "All" turned
   painted hair strokes into sliver charts (seams 26 → 42, worst triangle 100).
5. **Majority filter on the borders,** in place in face order (a simultaneous
   update made a quad's two triangles swap forever).
6. **Part borders are seams from the start,** like painted seams, never
   through faces painted Keep.
7. **Off by default.** GUI "Parts: Off / Main / All"; CLI `--parts`.

## Stacking, `stack.odin` (2026-11-29)

1. **Placement of copies:** exactly on the original, inside the square
   (default since 2026-11-30; see below), or with "Offset" at U + 1, where a
   repeating lookup reads the same texels and bakers see one copy (rule 12).
2. **Matching:** by vertex order first (copy-pasted, arrayed, mirrored,
   instanced pieces; exact and fast), else principal axes and nearest
   vertices within 1% of the size. Rotationally symmetric shapes in another
   order are not found (ambiguous axes).
3. **Touching units are never stacked** (rule 13).
4. **Stacked charts are excluded from Box Cutter,** so original and copies
   stay equal.
5. **"Packed" counts each stack once.**
6. **Off by default.**

## Mirror halves (2026-11-29)

1. **Planes from the principal axes,** verified by mirroring (signature,
   align, verify, as in the stacking): at least 95% of the vertices must land
   within 1% of the size on the surface.
2. **Only clean splits:** each side 35–65% of the area, each side connected,
   the border at most three times the piece's size. Without the last two the
   Kompass went from 42 to 507 charts.
3. **Touching halves may stack** with Mirror halves on, despite rule 13; the
   mirror line can show a seam with tangent-space normal maps.
4. **Off by default, a separate checkbox** from Stack copies: mirrored halves
   mirror the texture (wrong for lettering, right for characters).

## Mirror halves triangulated differently, `mirrortransfer.odin` (2026-11-30)

Requirement for game assets: on a symmetric model (an aircraft of two halves,
a character in symmetric clothing) both halves get the same UV charts, laid on
top of each other. Normals are baked; a mirrored texture on one half is
acceptable.

1. **Planes are verified against the surface:** a mirrored vertex counts if
   it lies within 1% of the size of any triangle; centre and axes are
   area-weighted. Vertex matching never found halves triangulated differently
   (sculpts, retopologies). The Teapot's body is now split too.
2. **The second half takes the first half's charts:** each triangle, mirrored,
   lands on the nearest first-half triangle facing the same way and takes its
   chart (majority filter on the borders); its corners take the UVs there.
3. **Corners are looked up per triangle, among first-half triangles joined to
   the landing one in UV and near it.** A lookup across the whole half let a
   triangle's corners land on different fur layers (dog: copies at 2.2× their
   area).
4. **Linear extension past the triangle** (unclamped barycentric weights), at
   most about the triangle's own size, so corners past a chart border spread
   out instead of collapsing onto it.
5. **A shared corner is one UV vertex only where its triangles agree;**
   elsewhere the first half's chart meets itself across its own seam, and the
   copy gets that seam too. Averaging flipped 100 triangles on the dog.
6. **Triangles off the surface** by more than their own size, or left
   collapsed or turned over by the lookup, keep their own shape through the
   landing triangle's map. Where that collapses too (the landing triangle
   stands across the face), the triangle keeps its own half's UVs as a small
   chart (Kompass: stretch 13.4 → 1.000).
7. **Accepted only where the halves match:** the copies' chart areas within
   10% of the half, at most 5% of the triangles off the surface. The Ju 52's
   coarse pieces, cut through their triangles, keep their own charts
   (otherwise stretch 1.05 → 1.22).
8. **Originals reserve their copies' space** in the packer (a copy can reach
   past the original's outline).

Results with Mirror halves: dog stretch 1.013, worst triangle 26; teapot
1.034; rowing boat 1.007; Ju 52 1.022.

## Hidden faces, `hidden.odin` (2026-11-29)

Options: Normal, Shrink, Stack.

1. **Hidden = in contact,** not facing down: a ray along the normal from four
   points of the face hits a surface facing back within 0.2% of the model
   size, or 90% of 16 hemisphere rays hit within 1%.
2. **Coplanar contact:** rays start just inside the face and skip it
   (`bvh_raycast` takes a face to skip).
3. **Gap tuned on the Kompass:** 3% made the inner walls of narrow letter
   strokes hidden; 0.2% finds exactly the letters' bottoms.
4. **Shrink to a tenth in each direction:** enough texels for bleeding colour,
   practically no space. Shrunk charts count as compressed in the stretch
   figures.
5. **Stack reuses the stacking code** with charts as units: hidden charts
   only as copies, visible ones only as originals.
6. **Default Normal.**

## Stacking within a piece (2026-11-29)

- **Charts of the same outline within one piece stack** (a letter's top and
  bottom, a card's front and back), at chart level after the piece-level
  stacking. Any chart may be original or copy; existing copies take no part;
  originals are never made copies.
- **The hidden-faces Stack** remains for stacking only the hidden side.
- **The stacking selftest's unrelated shape** is an irregular blob (a cube's
  opposite faces now stack).

## Part borders: min-cut refinement; texture selection (2026-11-29)

- **Jagged part borders** are refined with the Katz & Tal band min-cut
  (already used for the cutter's splits); a majority filter can't move a
  border by more than a triangle. Capacity: length / (1 + s / mean s), with
  colour difference, feature lines and the texture's Canny edges as s.
- **Dinic's max-flow lives in `mincut.odin`,** shared. The cutter's output is
  byte-identical (Lion).
- **Texture-edge strength is computed whenever Parts is on;** it changes seam
  costs only when "Texture edges" is above 0.
- **Triangles are not split along the outline:** that changes the mesh
  (vertex count, skinning or morph data).
- **A selected chart is outlined, not tinted** (the tint darkened textures).
- **Dropped textures are decoded with our stb_image** (progressive JPEGs,
  always RGBA).

## Settings panel and tooltips (2026-11-29)

- **A panel on the left** (410 px, one labelled line per setting) replaced five
  toolbar rows that ran off the right edge at 1440 px. A control that doesn't
  fit wraps onto the next line.
- **Tooltips on every setting and every option of a choice,** after 0.45 s;
  a disabled control's tooltip says why it is off.
- **Everything fits at 1440 × 900;** a shorter window scrolls the panel.
  Minimum window size 1100 × 640.
- **Autotest:** `OZONE_TIPAT="x y"` draws tooltips as if the mouse rested
  there; `OZONE_WINDOW="w h"` sets the window size.

## Thin plates (2026-11-29)

- **Front, back and edge charts for thin pieces.** A bevelled top isn't sharp,
  so the can's pull tab top stayed one piece with the walls while its sharp
  bottom was cut off. The groups come from the faces' directions, as in
  Variational Shape Approximation (Cohen-Steiner et al. 2004), with three
  fixed proxies; a plate's orientation is known from its thin axis.
- **One-sided plates included** (the tab is two shells), with a stricter
  thinness limit (10% instead of 25%) so gently curved sheets aren't cut.
- **On by default:** better stretch on every model it fires on; more seams
  where there are many plates (Reloj +60% seam length).
- **The outer wall can come out as several thin bands** where sharp edges
  cross it.

## Seams from the file (2026-11-30)

- **Two checkboxes:** UV seams (where the file's UVs differ on an edge's two
  sides) and hard edges (where its normals differ; hard edges must be UV seams
  for normal-map baking, `docs/uv-rules.md`).
- **Forced seams,** like part borders and painted seams; the merge pass never
  removes them.
- **Flat-shaded files:** recognised by hard edges on gentle folds (under 20°)
  making up more than 30% of all edge length; then hard edges are ignored and
  the status line says so. A share of all hard edges would misjudge a cube.
- **Both off by default:** the Kompass's smoothing groups give 297 charts
  instead of 42.
- **With UV seams:** hammer 17 → 47 charts, over 10% 25% → 0%; Luger 255 →
  433, 5% → 1%; can 11 → 18, 12% → 2%.

## Only my seams (2026-11-30)

1. **Seams used:** painted ones and, when taken, the file's UV seams and hard
   edges ("From the file" stays separate).
2. **Every automatic source off:** splitting for stretch, sharp-edge cuts,
   merges, parts, thin plates, mirror halves, hidden-face borders, the cross
   field, Box Cutter (round charts could otherwise still be cut once).
3. **Exception:** a piece that can't be flattened as it is (closed, several
   boundary loops, handles) gets the minimal cut from `make_disk`; otherwise
   its UVs would overlap. The status bar and CLI count these pieces.
4. **Huge pieces** (over 40,000 triangles) are flattened anyway, with fewer
   SLIM steps.
5. **Test:** a cube with its top face's rim painted gives exactly two charts
   with exactly the 16 painted edges as seams; an unpainted ball gets one
   counted cut.

Rowing boat with its file's UV seams: 221 charts (file 219), the same seam
length (331), stretch 1.000.

## Quads stay quads (2026-11-30)

- **Loaders record each triangle's polygon** (`Mesh.face_poly`): OBJ and
  Collada as a fan, FBX through ufbx. glTF has only triangles.
- **The cutter keeps polygons whole:** inner diagonals cost ×1000 and are
  never sharp or forced seams; after every split a polygon's triangles go to
  the side with most of its area; Box Cutter gives a polygon's triangles one
  coordinate.
- **Export** recovers each polygon's outline from its triangles; a polygon
  with a seam inside is written as triangles.
- **"Keep quads" is a setting,** on by default. It changes Box Cutter's
  choices: Laterne 42% → 67% packed (5.8 s instead of 1.2 s), Kompass 78% →
  61% (its best cuts ran along quad diagonals). Triangle meshes are
  byte-identical (Lion).

## Pattern-making seams: the cross field (2026-11-30)

Approach: garment pattern making (Pietroni et al. 2022).

- **Knöppel et al. 2013 instead of Diamanti 2014:** the same goal (smoothest
  cross field with soft alignment) in one sparse linear solve on our solver.
- **Curvature from the feature-line code** (shared `curvature_setup`); the
  Lion's output is byte-identical.
- **Conjugate gradients instead of Cholesky:** well conditioned (every face
  is pulled to a target). waifu026, 1.3 M unknowns: 110 iterations, 2.6 s
  instead of 78 s.
- **Field view** in the GUI. On faceted CAD parts (the spyglass's flat steps)
  the smoothed curvature is meaningless; sharp edges are seams there anyway.
- **The field's drift goes into every edge's seam cost** instead of a second
  cutter: it plays the paper's tracing-graph weight, and the cutter's
  split-until-bound and merge passes play insertion and removal. Factor
  1 + 8 × setting × sin²(2θ) × anisotropy: where the shape gives no direction
  (a sphere, a flat sole) the field is only smoothed in and doesn't steer
  seams (with a constant part the sphere's equator cut came out 10% long).
- **Round objects keep their own rule:** the field factor is divided out on
  components the cutter finds round.
- **Default 0.5:** on waifu026 with Parts Main the shorts come out as front
  and back panels, the top as a band, the boot cuff as its own piece; the legs
  as trouser-leg pieces.

## GUI layout and painted seams kept (2026-11-30)

- **Window size, panel width and view split** are stored in
  `%LOCALAPPDATA%\OzoneUV\gui.ini` on exit and restored at start (not in
  autotests, whose pictures must stay the same).
- **Painted marks** are stored next to the model as `<model>.ozoneuv`, written
  when an unwrap starts and on Save, read on open (GUI) and by the CLI. Edges
  and faces are matched by position within 1e-5 of the model size, so they
  survive re-indexing, split vertices and OBJ's rounding. Nothing painted: no
  file.

## Loading (2026-11-30)

- **Cracks are closed:** open borders running along each other in opposite
  directions within 1e-5 of the model size are joined (float-noise
  duplicates). Borders running the same way (touching parts) stay apart.
  diosa-egicia: 8,623 vertices merged, 2,384 → 1,599 charts, same stretch.
- **Command-line arguments are read as UTF-8** (`CommandLineToArgvW`): the C
  runtime's argv uses the ANSI code page, and file names with umlauts were
  not found.

## Flattening (2026-11-30)

- **Local polish after SLIM** (`polish.odin`): the vertices of triangles over
  2× (and two rings around them) move one at a time downhill on the symmetric
  Dirichlet energy, with a backtracking step that never raises it; the energy
  is infinite for a flipped triangle, so none flips. Worst triangle: Lion
  24.4 → 6.3, dog 31.8 → 5.1, waifu026 27.5 → 7.6; averages and times
  unchanged. More sweeps or a wider neighbourhood gave no further gain.
- **xatlas pipeline:** charts that come out mirrored (37–72% of the UV area
  with xatlas's own flattening) are flipped back across their own centre line.

## GPU where it gives the same answer (2026-11-30)

Profile (OZONE_TRACE; waifu026, Lion, Ju 52, dog):

| Phase | Time | GPU |
|---|---|---|
| Seam visibility (rays) | 0.3–2 s | No: little time, and float ray tests differ on a GPU |
| Cutting and flattening (SLIM) | 16–122 s | No: floating-point solves that steer the seams; a GPU rounds differently, so charts would depend on the machine |
| Packing: placement search | 87 µs per search | No: a GPU round trip takes 0.18 ms |
| Packing: rasterising chart masks | most of the packing on big charts | Yes |

1. **Exact integer rasterising** (`raster.odin`): corners snapped to 1/256
   texel, integer edge tests. CPU and GPU give the same bits; a machine
   without a GPU gets the same result. Faster on the CPU too (Lion 63 → 45 s
   of CPU time).
2. **Shape cache** (`packer.odin`): the strategies start at the same scale and
   step the same way, so shapes repeat (boat 20×, Lion 12×). One cache per
   unwrap, keyed by chart content, angle, scale and padding, up to 512 MB.
   waifu026 packing 65 → 8 s, whole unwrap 193 → 132 s.
3. **Direct3D 11 compute** (`gpu.odin`): part of Windows; the shader compiler
   is loaded at runtime. Charts with at least 2,048 triangles go there;
   triangles up to 64 texels across on the GPU (every product fits in 32
   bits), bigger ones on the CPU; bits set with atomic OR (order-independent).
4. **Trusted only after a check:** on first use a test set is rasterised on
   both; any difference or error and the GPU is not used. `OZONE_GPU=0`
   switches it off.
5. **Gain:** about 10% of the packing at 2048 (after the cache), 35% at 4096
   (Lion 4.7 → 3.1 s). The Lion's OBJ at 4096 is byte-identical with and
   without the GPU; a selftest checks the same.

## Stacked copies inside the square (2026-11-30)

No UV may lie outside the 0–1 square. With Copies on, 392 of the boat's 4,226
UVs lay at U + 1 (Offset); with Halves 1,042 of 4,602.

1. **Offset is off by default:** copies lie exactly on their original. GUI
   "Offset" and CLI `--stack-offset` turn it on.
2. **Originals reserve their copies' space:** a mirror-transfer copy can reach
   past its original's outline (15 boat UVs left the square that way); the
   packer rasterises an original together with its copies.

Afterwards no UV is outside the square on the boat, teapot, dog, Ju 52 or
Kompass, with or without Copies and Halves.

## Linux and macOS (2026-12-01)

1. On Linux and macOS the C libraries are built by `build_deps.sh` into
   `lib/*.a`, which are not kept in the repository. The Windows `.lib` files
   stay prebuilt and committed.
2. On Linux, Odin's vendor:stb libraries are built into the Odin installation
   by `build_deps.sh` (Odin's `build_stb.sh`); Odin ships them for Windows and
   macOS only.
3. File dialogs outside Windows: zenity, else kdialog (Linux), osascript
   (macOS), as a subprocess. Without one the status line says so; files can be
   dropped into the window.
4. CI (`.github/workflows/build.yml`) pins Odin `dev-2026-10` (commit
   84bc3fc), the version used on Windows. macOS CI is arm64 only (Odin
   publishes no amd64 macOS build).
5. Outside Windows there is no GPU path; the CPU gives the same results.
6. Only type-checked so far (`odin check` for linux_amd64/arm64,
   darwin_amd64/arm64); not built or run on those systems.

## Fixed texel density, UDIM tiles, weights (2026-12-01)

1. **Weights:** a texel weight W gives a chart W times the texel area (side ×
   √W). Charts are scaled before packing; a chart's weight is the
   area-weighted mean of its faces', and stacked copies take their original's.
2. **Fixed density** spills charts that don't fit into the next UDIM tile
   (ten per row, at most 100). Each tile tries up to 48 strategies; the first
   that places everything wins, else the one that placed the most area.
3. Fixed density and one square per material skip Box Cutter cuts and the
   stable layout for painted seams.
4. **One square per material:** a chart goes to the material with most of its
   area. Stretch is measured against each chart's intended density
   (`measure_even`), as it is with weights.
5. **Offset copies** go past the tiles in use (Right: past the last column;
   Up: above the last row) or to V − 1. Right is the default.

## Themes and chart editing (2026-12-01)

1. The theme comes from `theme.ini` next to the exe, else
   `%LOCALAPPDATA%\OzoneUV\theme.ini`. Dark and Light are built in; the choice
   is kept in `gui.ini`. The layout PNG keeps fixed colours.
2. Chart edits (G/R/T/Q, Re-pack selection) change only the last unwrap's UVs
   and are clamped into the square; the next unwrap discards them except for
   pinned charts.
3. Pins are stored per face in `<model>.ozoneuv` and apply only when the
   chart's faces are unchanged; charts in their way are moved into free space
   (`pack_into_free_space`). The command line ignores pins.
4. Chart textures bake to `<name>_uv_texture.png` at the packing size. The
   baked texture replaces the file's materials in the saved model (one
   material, `Export_Options.texture`).
5. Ctrl+Z undoes brush strokes and chart edits together, newest first.

## Library (ozoneuv.dll) (2026-12-01)

1. The DLL is a separate package `dll/` that imports the root package. Odin
   links only code reachable from the exports, so the GUI and raylib stay out
   without moving or tagging files.
2. It links the /MD C runtime itself (`@(require) foreign import`,
   `/NODEFAULTLIB:libcmt`) and is built with `-linker:msvc`: the default
   linker's import library cannot be linked by MSVC.
3. The mesh is built exactly like the OBJ loader builds it (fan, bitwise weld
   per object, `weld_cracks`), so the same model and options give the same UVs
   as the CLI. Host seam flags become painted marks.
4. Options are the CLI option string, parsed by the same proc
   (`parse_unwrap_options`). Export-only options (`--lightmap`,
   `--drop-stacked-copies`, `--layout`) are not taken. `--weight` takes
   numeric material ids.
5. API version is (major << 16) | minor, starting at 1.0. Compatible: same
   major, DLL minor ≥ header minor; structs carry `struct_size` and only grow
   at the end.
6. Cancel is coarse: `unwrap_cancel` is checked between phases, the cutter
   accepts pieces as they are once it is set, packing is not interrupted.
   Calls are serialised by a mutex.

## Straightening strips (2026-12-01)

1. Strips (one outline, exactly 4 corners at 50–130°, long sides ≥ 3× the
   ends) become rectangles, kept only if the area-weighted 90th percentile and
   the mean of max(s1, 1/s2) − 1 grow by at most the limit (default 5%).
2. The start is harmonic u/v, not each side by its own arc length (that
   sheared one-triangle-wide strips by 25%). SLIM then lets outline vertices
   slide along their lines.
3. The width is 3D area / length, not the length of the ends.
4. Straight strips are packed at angle 0 only; 0° and 90° gave no consistent
   gain.
5. Off by default: packing on 9 test models ranged from −15 to +14 points,
   mostly through different Box Cutter outcomes; stretch was unchanged.

## Export: objects, materials, lightmap UVs (2026-12-01)

1. The export writes the source's objects (OBJ o/g, glTF nodes, FBX models,
   Collada instances) and per-face materials from export-only Mesh fields;
   `face_material`/`images` and unwrap results are unchanged.
2. glTF and FBX keep each object's world transform (glTF matrix; FBX TRS when
   there is no shear), written flat without a hierarchy; OBJ stays in world
   space.
3. Lightmap UVs come from a second unwrap: no stacking, hidden Stack becomes
   Shrink, quality at most 0.2, padding at least 2 texels at RES (default
   128), pack cuts kept. Written as `TEXCOORD_1`, FBX UV layer 1 "Lightmap",
   or `<name>_lightmap.obj`.
4. Unused UV entries are removed only in the writers (`export_prepare`), never
   in the unwrap result or cache.
5. `--drop-stacked-copies` uses `Unwrap_Result.face_stacked`, set by the
   OzoneUV packer; default off.

## Pattern seams: frames, mirrored seams, darts (2026-12-01)

1. Frames of mitred bars are cut at their joints, and each bar is one chart
   (its long sides are not hard edges). Part of "Thin plates", on by default.
   Laterne: 29 → 25 charts, seams 11.9 → 7.37, packed 67% → 82%.
2. Mirrored seams (`--sym-seams`) are off by default: the cutter runs twice,
   and stretch rises slightly (dog 24% → 28% over 10%).
3. Darts (`--darts`) are off by default: fewer charts and shorter seams on
   organic models, but on some hard-surface models more stretch (Monster can)
   or worse packing (Luger).
4. Corner counts per chart are measured (`OZONE_CORNERS`); no corner limit
   acts.

## Speed on large meshes (2026-12-01)

waifu026 (647k triangles): 131 s → 44 s; Lion 19.4 → 9.5 s. Same results.

1. Systems with at least 4000 unknowns use a supernodal (multifrontal)
   factorisation (`supernodal.odin`); smaller ones keep the up-looking factor
   bit for bit.
2. Its threads give the same bits for any thread count: each entry gets its
   updates in a fixed order, children are added in ascending order. It uses
   only cores the cutter leaves idle (`solver_busy`).
3. The dense kernel uses AVX where the processor has it (amd64 only), never
   FMA, so results are the same on every machine.
4. Split scoring uses running sums only to shortlist; shortlisted thresholds
   are rescored exactly, so the chosen split is unchanged.
5. Dropping Box Cutter's cuts keeps the counts set before packing (parts,
   plates, hidden, forced cuts, file seams); before, they were cleared.

## Sliders and typed values

- The settings sliders are drawn by OzoneUV (`panel_slider`, theme.odin), not by raygui.
- raygui's slider lost the drag when its value text changed width, because the bar
  moved under the mouse. Texel density showed this most.
- The new slider keeps the drag until the button is released. Its layout depends only
  on the widest value text, never on the current value.
- Each slider has a box with its value. A click on the box starts typing a number;
  Enter or a click elsewhere applies it, Esc cancels. The unit stays visible while
  typing. Keyboard shortcuts wait until typing ends.
- Density uses a logarithmic track (0.25 to 65536 px/unit) that steps through powers
  of two; a typed density is kept exactly, and switching Fixed on takes the nearest
  power of two of the current result.

## Languages

- The interface texts are the English ones in the source. Other languages are gettext
  `.po` files in `lang/`, keyed by the English text (lang.odin), so any .po editor and
  translation site can be used. A missing translation shows the English text.
- The panel controls and the status line translate their own texts, so most call
  sites need no change. `tools/potgen` writes the template `lang/ozoneuv.pot` from the
  same call sites.
- Fonts: one raylib font is built from several font files (fonts.odin). Each letter comes
  from the main font (the language's own, the theme's, else monospace) if it has it, else
  from a system font for its script (CJK, Hangul, Devanagari). Only the letters needed are
  loaded: ASCII, accented Latin, Cyrillic, the translation's letters and every language's
  name, so the Language menu shows each name in its own script in any language. raylib reads only plain
  font files; the first font of a `.ttc` collection is used by moving its table
  directory to the front (`ttc_first_font`).
- Right-to-left text (bidi.odin): translations and language names are converted once,
  when read, into display order: a simplified Unicode bidi algorithm (paragraph
  direction from the first strong letter, right-to-left runs reversed, numbers and Latin
  inside them kept left to right, neutrals take the surrounding direction, brackets
  mirrored) and Arabic shaping with the presentation forms (U+FB50..U+FEFF, lam-alef
  ligatures, vowel marks transparent). Converting at load time, not when drawing, makes
  raygui's own button labels right too; wrap_text fills right-to-left lines from the
  right. Arabic and Hebrew fonts (Segoe UI, Arial, Tahoma; Geeza Pro / Arial Hebrew on
  macOS; Noto / DejaVu on Linux) are in the fallbacks, and fonts with most scripts come
  last for any letter still missing (Vietnamese accents). Devanagari is shaped by our
  own OpenType shaper (shape.odin: GSUB / GPOS, Indic reordering; a port of HarfBuzz
  was too large) and drawn glyph by glyph from the font, raygui labels included;
  command-line messages stay English.
- Finnish (lang/fi.po) is complete; a translated status may leave out an argument by
  numbering the others (%[0]d), the fmt note for the unused one is dropped. Starter files
  with the main labels: German, Japanese, Chinese (simplified),
  Vietnamese, Arabic, Hebrew, Ukrainian, Russian, French, Spanish.
- Theme, language and the file commands are in a menu bar (File, Theme, Language;
  menubar.odin). While a menu is open, the panel and views below don't get the mouse
  and the keyboard shortcuts wait.

## Custom size and layers

- Size has a box for any size from 64 to 16384 texels (as `--res`), next to the
  512 / 1K / 2K / 4K buttons; no button is lit for another size. The layout PNG and
  the baked chart texture stay at most 4096.
- Layers (layers.odin): charts are sorted into layers so that the charts of one layer
  don't overlap. Layer 0 takes every chart it can; a chart that overlaps it goes to the
  next layer where it fits. Overlap is counted on a grid of about 1024 cells across the
  UVs, a cell belonging to a chart when its centre lies inside one of its triangles, so
  charts that only touch or lie a padding apart don't overlap; a chart overlaps a layer
  when 2 of its cells and 1% of them are taken there.
- The Layers slider (right edge of the UV view, from two layers on): All, then each
  layer. The layer picked is drawn last (in front) in the UV view; the other layers'
  triangles are dark there and on the model, and their chart borders faint. The choice
  is kept across unwraps while that layer exists.

## Result line

- The last unwrap's numbers stay in a line of their own above the status line
  (resultbar.odin) until the next unwrap or model; before any unwrap it measures the
  file's own UVs. Each number is an item with a tooltip saying what it means, and values
  worth a look (stretch over 1.05, over 10% on more than a tenth of the surface, packed
  under 50%) are drawn in the seam colour. The status line below keeps passing messages,
  so selecting a chart or picking a layer no longer hides the result.

## Fixed density: oversized charts and empty space

- A chart larger than one tile at the fixed density no longer stops the unwrap: it
  gets a tile of its own, scaled down to the largest size that fits; the result line
  counts these ("Shrunk"). Charts that might be too large (their longer side alone
  exceeds a tile) are tried alone up front, so no packing round is wasted on them.
- With everything on one tile, the smallest power-of-two size that holds all charts at
  that density is found by packing again at smaller sizes ("Fits in"; a click sets Size).
- Tiles whose remaining charts cover more than the tile by area skip the 42 shuffled
  packing variants (they can't place everything anyway): the gazebo at 512 px/unit,
  11 tiles, went from 11 s to 4.8 s.

## UDIM tiles

- Numbering as Mari introduced it: 1001 at the 0..1 square, ten tiles to the right
  (1001..1010), then the next row up (1011...); no tiles left of or below 1001, at most
  10 x 10 (udim.odin, chartedit.odin `tile_of`).
- The UV view draws every tile the charts lie in, each with its number; it frames them
  all when an unwrap uses more tiles than before. A click on a tile's number selects all
  charts on it, so tiles work as selection sets, on the model too.
- Chart edits keep charts inside the tile their centre lies in (before, every edit
  clamped them into 1001), so G moves a chart to another tile by dragging it across the
  border. Ctrl+arrow keys (or the Tile buttons above a selection) move the selection one
  tile over at the same place; where it would overlap charts there, it is packed into
  that tile's free space. Re-pack selection packs within the selection's tile.
- Saving writes one layout image (and one baked texture) per tile in use, named
  <name>.1001.png, <name>.1002.png ... With one tile the names stay as before.
- Target (GUI row, `--target`): Game asset = no fixed density, materials share the
  square, stacked copies stay inside it (one UV map in 0-1, what game engines use).
  UDIM (VFX) = a fixed density (twice the current one as a power of two, about four
  tiles, unless one is set; 512 on the command line) and each material in its own tiles.
  A button is lit while the settings match it (UDIM: any fixed density).
- Later: text is kept in reading order everywhere and converted when drawn
  (draw_text, text_width, and the labels our widgets hand to raygui), so file names
  and filled-in values in Arabic or Hebrew show right too, and lines are broken in
  reading order before each is reordered (the usual bidi order of work).
- Mirrored layout for right-to-left languages (ui_rtl, from the code or
  X-OzoneUV-Direction): the window (panel right, views left of it), the panel's
  controls (each place reflected within the panel, labels right-aligned, check
  boxes with the box on the right, sliders running right to left), the menu bar,
  result line and status line. The views' own contents (model, UV square, the
  Layers slider, tile numbers) keep their orientation.

## Pane order and mirroring

- The three panes (settings panel, model view, UV view) can be in any order
  (panes.odin): ← → buttons in each view's title row and the Layout menu (which also
  moves the panel) swap a pane with its neighbour. The panel keeps its width; the two
  views share the rest (pane_split = the share of the first). Dragging a gap next to
  the panel sets its width, between the views their split; a double click resets.
- Layout > Mirror layout: Automatic (mirrored for a right-to-left language), Left to
  right, or Right to left, for anyone. Mirrored, the panes are shown in reverse order
  and the panel's controls, menu bar, result line and status line are laid out from the
  right. Moves act on the order as shown.
- Both are kept in gui.ini (mirror, panes), as are the language (its saving had been
  left out by mistake) and the theme.
