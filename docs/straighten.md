# Straightening strips

`straighten.odin`. Setting: UNWRAP, Strips, Straighten (CLI `--straighten [L]`).
Off by default.

## What it does

A strip is a long, thin chart: walls, bevels and rims cut open across, a
pipe cut along its length. SLIM lays a strip cut from a cone (a leaning wall)
out as an arc, its least-stretch shape. Arcs waste packing space and can't
take trim sheets or tiling textures. Straightening lays such a chart out as a
rectangle and the packer keeps it horizontal (along U).

## Finding strips

Per chart, after cutting and flattening, before stacking:

- one outline loop (no holes), every outline vertex with one outgoing outline
  edge;
- exactly four corners: outline vertices whose interior angle (sum over the
  chart's triangles, in 3D) is between 50° and 130°; no outline vertex under
  50°;
- the four corners split the outline into sides 0..3; sides 0 and 2 are the
  pair with the larger total length;
- both long sides at least 3 times the longer end (`STRIP_MIN_ASPECT`);
- quick estimate: the long sides' length difference over their sum (strip
  width / (2 x arc radius) for a cone's slice) and the ends' difference over
  their sum (a taper) both at most the limit.

## Laying it straight

- The rectangle: length L = mean of the long sides, width W = 3D area / L
  (an end cut along a quad's diagonal is longer than the strip is wide).
- Start: two harmonic functions on the surface (cotangent weights, each edge
  weight kept above 1e-4): u = 0 on one end and 1 on the other, v = 0 on one
  long side and 1 on the other. The vertex goes to (L u, W v). On a cone's
  slice u is the angle, so the arc is unbent; across a thin strip both sides
  get the same u where they face each other. Placing each side by its own
  arc length sheared strips one triangle wide by 25% (measured on the
  Monster can's bevels).
- If that start has a flipped or zero-area triangle: Tutte's embedding
  (uniform weights) inside the same outline, which has no flips in a convex
  outline (Floater 1997). Still flipped (a triangle with all corners on one
  side): the chart keeps its arc.
- SLIM (`slim_flatten`, new `fixed` argument per vertex and coordinate):
  long-side vertices keep v and slide along U, end vertices keep u and slide
  along V, corners stay. SLIM's line search never steps across a flip.
- Every triangle is checked for positive area afterwards; any failure keeps
  the arc.

## When it is kept

Stretch per triangle d = max(s1, 1/s2) - 1 at the chart's own scale (UV area
= 3D area), area-weighted, triangles under a millionth of the mean area left
out. Kept if, against the arc, the 90th percentile of d grows by at most the
limit and the mean by at most the limit. Default limit 5%
(`STRAIGHTEN_LIMIT`), GUI slider 1-20%.

Strips whose width varies along their length (the Monster can's bevels: 1.36
to 1.74 mm) fail this: a rectangle squashes the wide parts by 20-25%. They
keep their arc.

## Packing

`Uv_Charts.straight` (per triangle; survives Box Cutter, stacking and mirror
transfer, which renumber charts) marks straightened charts. The packer
tries only angle 0 for them (also with Upright on). Box Cutter may still cut
a straight strip; the pieces stay straight and horizontal.

## Measurements

Default settings, 2048, `--straighten` (5%) against off. Packed = fill of
the square.

| Model | Strips | Packed off | Packed on |
|---|---|---|---|
| Monster can | 0 (bevels vary in width) | 74% | 74% |
| Kompass_UV_Test | 20 | 61% | 75% |
| Laterne_UV_Test | 6 | 67% | 52% |
| spyglass_UV_Test | 1 | 82% | 80% |
| old_soviet_teapot | 4 | 76% | 76% |
| Ruderboot_LP | 38 | 72% | 72% |
| Magic_Staff_LP | 8 | 76% | 71% |
| Yggdrasil_Fibel_LP | 2 | 73% | 73% |
| Lion | 0 | 73% | 73% |

Stretch (L2, share over 10%, worst) unchanged on every model at two
decimals. The losses come from the fixed orientation (a long strip that
would fit upright can't turn) and from Box Cutter choosing other cuts once
the charts changed (Laterne: the frames stay whole). Hence off by default.

Tried and dropped: straight strips allowed upright too (0° and 90°): Kompass
61%, Laterne 67%, spyglass 82% (as off), Ruderboot 68% (worse). The Kompass
gain of the horizontal-only packing is a different Box Cutter outcome, not a
general effect.

The strip count is set on the result after packing: when Box Cutter's cuts
are dropped, `pack_ozone` clears the result (`unwrap_result_destroy`), which
also clears parts, plates, hidden and forced-cut counts set before packing.

## Not done

- Cutting arcs over the limit into 2-3 straighter pieces.
- Strips of varying width (a straight centre line with the width kept).
- Straight edges on hard-surface charts where an outline segment is nearly
  straight.
- Boundary First Flattening itself (the paper is not in `papers/`); only its
  idea of a prescribed outline is used.
