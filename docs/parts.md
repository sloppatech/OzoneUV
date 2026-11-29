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
   the larger of their colour difference (ΔE) and 40 × the feature-line
   strength of the shared edge. Borders between two materials always
   separate.
3. **Felzenszwalb–Huttenlocher segmentation,** with sizes as shares of the
   surface:
   - **Main:** k = 100, at least 1% of the surface;
   - **All:** k = 30, at least 0.03%, so buttons and belt loops count.
4. **A part needs a body:** regions thinner than a minimum mean width
   (2 × area / border length; Main 1%, All 0.3% of the model size) join the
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
| waifu026 | Off | — | 116 | 25.7 | 24% | 61 | 72% |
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
