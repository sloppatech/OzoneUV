# OzoneUV's own packer

2026-11-28. Replaces xatlas's packer for Seam search: OzoneUV. Code: `packer.odin`
(`pack.odin` still holds xatlas's packer, `--pack xatlas`, for comparison).

## What it does

- **One texel density for every chart** (rule 1 in `docs/uv-rules.md`). The
  scale is the largest at which all charts fit. Tiny charts are no longer
  enlarged; below a texel their size doesn't matter.
- **Grid packing.** Each chart is drawn into a texel grid: every texel a
  triangle touches, rotated and scaled. The mask is grown by the padding before
  it is tested, so two charts are always at least `padding` texels apart, and
  half the padding from the border.
- **Placement.** Largest first, each at the lowest free place (then the
  leftmost), trying the four turns of its smallest bounding box. Tiny charts
  try two turns.
  - A mask is a list of runs (row, start, length). A candidate row is searched
    by jumping from free run to free run in the grid's bit rows, never texel by
    texel.
  - Identical masks (rivets, bolts, repeated parts) start their search where
    the last one was placed. Nothing fits before that, because the grid only
    fills up.
- **Strategies.** Six combinations are searched side by side on all cores:
  three sort orders (box area, longest side, chart area) and two placement
  rules (lowest top edge, or keeping the used area square).
  - With up to 300 charts, 42 randomised variants are added. They shuffle the
    order of the biggest charts a little, and some charts take their
    second-best orientation. These variants are seeded, so every run gives the
    same result.
  - Each strategy finds its largest scale on a grid a quarter the size
    (bracket, then bisect). The three best are confirmed at full size, and the
    largest scale wins.
- **Upright** (toggle): charts whose surface has a clear up direction are
  turned so the model's up points to +V. A chart counts as having one when its
  area-weighted up vector in UV is longer than half its area. Flat-lying charts
  turn freely.
- **Stable layout.** When only painted seams changed, charts with the same
  faces and flattening keep their place and scale. Only the new ones are
  fitted in. If they don't fit, everything is packed again.

## Results

"Packed" is the share of the square covered by triangles, for both packers.
xatlas reports a figure of its own, relative to its cropped atlas. The charts
are the same: OzoneUV seams at Quality 0.4, at 2048 with 4 texels of padding.

| Model | Charts | xatlas packer | **OzoneUV packer** |
|---|---|---|---|
| Spyglass | 9 | 76% | **82%** |
| Monster | 6 | 62% | **74%** |
| Hammer | 17 | 66% | **77%** |
| Teapot | 26 | 76% | **79%** |
| Laterne | 19 | 39% | **42%** |
| Kompass | 37 | 31% | 30% |
| Luger | 245 | 28% | 28% |
| Lion | 40 | 57% | **69%** |
| Furry dog | 280 | 63% | **74%** |
| Poulpe | 1102 | 69% | **79%** |
| Reloj | 1337 | 64% | **74%** |
| Diosa | 2337 | 51% | **63%** |
| Datsun | 4303 | 63%, 87% of the surface off by more than 10% (uneven density) | **66%, 10% off** |
| Stearman | 5208 | 59% | **76%** |

- **Kompass, Laterne, Luger:** one long, thin chart (a band around a lid, a
  barrel) is about as long as the square is wide. At one density for all
  charts, it sets the scale for everything, and both packers hit the same
  limit. Splitting such charts is on the todo list.
- **Datsun:** with xatlas's packer the biggest charts were shrunk relative to
  the rest. Now every chart has the same density, and the share of the surface
  that's more than 10% off went from 87% to 10% with the same charts.
- **Time:** packing takes 0.1–0.7 s on small models, about 2 s for 5,000
  charts (Stearman), and about 20 s for Diosa, whose big charts make every
  full-size try about 2.5 s. With xatlas, Diosa took 206 s in all; now it
  takes 189 s.
- **Upright** costs 0–6 points of fill: Hammer 77 → 71%, Teapot 79 → 75%,
  Spyglass and Luger unchanged. That's why it's off by default.

## Tests (`--selftest`, "own packer")

- **Cube at 512:**
  - every UV is inside 0–1;
  - texel density is the same on all charts (spread 1.0000);
  - no texel is shared by two charts, and no other chart is closer than the
    padding.
- **Upright:** on every side face of the cube, the model's up points to +V.
- **Stable layout:** after a seam is painted into the top face, the other five
  charts keep exactly the same UVs.

## Also changed

- The measure leaves needles out of "worst" and "over 10%". These are
  triangles more than 10,000 times longer than wide, for example crack fillers
  in CAD models. Their width is far below a texel, so only float noise was
  measured. On the Datsun they read as 3529× "worst".
- xatlas's packer (`--pack xatlas`) now reports "packed" the same way, as
  triangle area over the square.

## Cuts to pack tighter (Box Cutter), added 2026-11-29

`boxcut.odin`, after Limper, Vining & Sheffer, *Box Cutter*, SIGGRAPH 2018.

- **What a cut does:** it only splits a chart. Every triangle keeps its UVs,
  so distortion is exactly the same.
- **Where cuts come from:** each round finds the largest empty boxes in the
  packed square and inside each chart's own box. The sides of those boxes are
  cut lines, moved within 5% to where the cut is cheapest (creases, hidden
  places).
- **Choosing a cut:** the candidates are packed, and the best one by
  fill × (seam cost ratio)^−0.2 is kept.
- **Long charts** (our addition): a chart longer than half the square gets a
  cut across its middle.
- **Round objects:** only that one mirrored cut.
- **Settings:** Off / Few (default, +30% seam cost at most) / More (+50%).
  Not run above 600 charts.
- **Final check:** the result is packed in full with and without the cuts,
  and the cuts are kept only if they still win.

Every decision and how to undo it: `docs/decisions.md`.

| Model | Charts | Packed, no cuts | **With cuts (Few)** | Extra time |
|---|---|---|---|---|
| Luger | 245 → 255 | 28% | **82%** | +14 s |
| Kompass | 37 → 43 | 30% | **72%** | +4.5 s |
| Lion | 40 → 48 (seams +5%) | 69% | **73%** | +26 s |
| Spyglass, Hammer, Teapot, Monster, Laterne, Furry dog | same | same | same | +1 to +8 s |
| Poulpe, Reloj (over 600 charts) | not run | | | |

Test (`--selftest`): a long strip next to a square goes from 6% to 85%
packed, with identical distortion.

## Next

- Place charts that share a seam next to each other, in matching orientation.
- Speed of the cuts: each candidate is a full coarse pack (most of the Lion's
  26 s). The paper's hierarchical buffers or packing only the changed charts
  would help.
- Diosa: confirm fewer strategies at full size when every full pack is slow.
