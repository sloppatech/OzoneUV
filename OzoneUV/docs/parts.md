# Parts: charts per texturable part

2026-11-29. Code: `parts.odin`. Setting: "Parts: Off / Main / All" (GUI,
FOLLOW row) and `--parts off|main|all`, **default Off**.

## Why

The cutter only cuts where distortion forces it to. A belt lying flat
around a waist flattens well enough together with the torso, so it stayed
in the torso's charts however cheap its edge was made. Artists texture such
pieces (a belt, a bra, an arm gizmo, boots, buttons) on their own. With
Parts on, the model is first divided into those pieces, and every part gets
charts of its own; inside a part, the cutter works as before.

## How (sources in `REFERENCES.md`)

1. **Face colour:** the mean texture colour of every triangle (7 samples
   through its own UVs), in CIELAB.
2. **Face graph:** neighbouring triangles are joined by an edge weighted by
   the larger of their colour difference (Î”E) and 40 Ã— the feature-line
   strength of the shared edge. Borders between two materials always
   separate.
3. **Felzenszwalbâ€“Huttenlocher segmentation,** with sizes as shares of the
   surface:
   - **Main:** k = 100, at least 1% of the surface;
   - **All:** k = 30, at least 0.03%, so buttons and belt loops count.
4. **A part needs a body:** regions thinner than a minimum mean width
   (2 Ã— area / border length; Main 1%, All 0.3% of the model size) join the
   neighbour they share the longest border with. Painted hair strokes are
   not parts.
5. **Smooth borders:** a triangle whose neighbours across two of its three
   edges agree joins them, so borders don't zig-zag through a row of
   triangles.
6. **Seams:** part borders become seams from the start, like painted seams
   (never through faces painted Keep).

## Results

| Model | Parts | Parts found | Charts | Seams | Over 10% | Worst | Packed |
|---|---|---|---|---|---|---|---|
| waifu026 | Off | â€” | 116 | 25.7 | 24% | 61 | 72% |
| waifu026 | Main | 11 | 101 | 26.2 | 30% | 62 | 70% |
| waifu026 | All | 37 | 104 | 29.6 | **21%** | **26** | 70% |
| Lion (no texture) | Main | 1 | 40 | 384 | 52% | 17.8 | 73% |
| Lion (no texture) | All | (feature lines) | 87 | 774 | 40% | 19.7 | 71% |

- **On waifu026:** "Main" separates the top, collar, shorts, legs, boots,
  arm, wristbands, gloves and parts of the hair. "All" also separates the
  belt, the arm gizmo, the hem and smaller pieces.
- **With "All", distortion also drops:** parts are more developable than
  the regions the cutter would choose.
- **Without a texture** only feature lines and materials can separate
  parts. On the Lion, "Main" finds none, and "All" cuts along its strongest
  lines, doubling the seam length.

## Test

`--selftest`, "parts": a tube with a red band around its middle splits into
exactly 3 parts, with borders only at the band's two edges.

## Limits and next

- **Parts come from colours and lines,** not from meaning. A belt printed
  in the same colour as the shorts stays with the shorts in "Main" (it was
  found in "All"). The seam brush adds or removes borders by hand.
- **Repeated small pieces** (buttons, belt loops) are separate parts in
  "All". Detecting that they are the same shape and stacking them in UV
  space is the next step (todo: stacking).
- **The thresholds** were tuned on waifu026; other textured models may need
  other values. They are the constants in `find_parts`.
## Border refinement (added 2026-11-29)

The user saw jagged borders where the hotpants meet the thigh. The labels
come face by face, so a border follows whichever triangles the colour edge
happens to cross.

- **Katz & Tal 2003** (the min-cut refinement the cutter already uses for
  splits): for each pair of touching parts, the faces within a band around
  their border may change between the two; the border becomes the minimum
  cut through the band. Dinic's max-flow is shared with the cutter
  (`mincut.odin`).
- **Edge cost:** length / (1 + s / mean s), with s the edge's strength: the
  colour difference of its faces, the feature line, and the texture's own
  colour edge (Canny, `texedges.odin`; computed whenever Parts is on). Short
  paths along the outline are cheapest.
- **Band:** 1.5% of the model's size on each side, at most half a part's mean
  width, so small parts (buttons) can't be cut away. Pairs split by a material
  border stay as they are.
- **waifu026, Main:** 16,873 faces move across 13 borders, and the hotpants'
  hem is clearly straighter.

**Limit: seams lie on mesh edges.** At the hem, waifu026's thigh is made of
large triangles and the shorts of small ones, so the mesh edges along the
outline are themselves jagged at the size of the large triangles. No edge
path can be perfectly smooth there. A perfectly crisp line would mean adding
vertices along the outline (splitting the triangles it crosses), which
changes the mesh.

Debug: `OZONE_PARTS_NOREFINE=1` turns the refinement off;
`OZONE_PARTSVIEW=main|all` with `--autotest` shows only the parts on the
model, and `OZONE_CAM="yaw pitch dist x y z"` and `OZONE_WIRE=1` give a close
look.
