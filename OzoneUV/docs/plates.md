# Thin plates: front, back and edge

2026-11-29. Code: `plates.odin`. Setting: "Thin plates: Front, back, edge"
(GUI, SEAMS section), **default on**. CLI `--no-plates` turns it off.

## Why

The user asked why the Monster can's pull tab looks different on top and
bottom after unwrapping:
- **The tab's top meets its walls through a bevel,** which isn't sharp, so
  the cutter kept top and walls as one piece. Flattened, that made a wavy
  chart.
- **Its underside meets the walls at a sharp 90° edge,** so it was cut off
  cleanly, as an "oO" shape.

The two charts had nothing in common.

Artists give a thin flat piece (a tab, a card, a blade, a coin, a gear)
three charts: the front, the back, and the strip around the edge. Front and
back then have the same outline and can be painted alike or stacked.

## How (sources in `REFERENCES.md`)

1. **Shells:** the connected parts of the mesh.
2. **Plate test** (principal axes of the shell's surface):
   - **Two-sided:** thickness at most 25% of the middle extent, with at least
     20% of the area facing each way along the thin axis.
   - **One-sided:** thickness at most 10% of the middle extent, with one face
     covering at least half the area and walls at least 20%. The tab's top is
     modelled apart from its flat underside, so the tab is two shells.
3. **Groups by facing direction,** as in normal-based segmentation of
   hard-surface models (Variational Shape Approximation, Cohen-Steiner, Alliez
   & Desbrun 2004):
   - front: within 45° of the thin axis;
   - back: within 45° of its opposite;
   - edge: everything else.

   In a one-sided plate, the few backward-facing faces (a lip curling under)
   count as edge.
4. **Clean-up:** a region of one group smaller than 2% of the shell (a bevel
   triangle just past 45°) joins the group it shares the longest border with.
5. **Seams:** the borders between groups become seams from the start, like
   part borders. The merge pass never glues them back together.

## Results

| Model | Plates | Charts | Seams | Over 10% |
|---|---|---|---|---|
| Monster can | 1 | 6 → 11 | 0.96 → 1.35 | 12% → 12% |
| Laterne | 1 | 19 → 22 | 11.0 → 11.4 | 4% → 3% |
| Ju 52 | 35 | 1397 → 1464 | 4.9e4 → 5.3e4 | 5% → 2% |
| reloj | 163 | 1345 → 1539 | 5.5 → 8.8 | 16% → 13% |
| Kompass, Luger, hammer | 4 / 1 / 0 | unchanged | | |

- **The can's tab:** top and underside are now the same "oO" shape. The edge
  is separate strips: the outer wall comes out as three thin bands, because
  sharp edges between bevel and wall stay seams.
- **Models with many plates (the watch's gears) get many more seams,** but
  less stretch. Turn the setting off where seam count matters more.

## Test

`--selftest`, "thin plates":
- A thin slab with a steep, non-sharp bevel around its top is a plate, and
  all four outline edges of its top are seams.
- A cube is not a plate.
