# Hidden faces

2026-11-29. Code: `hidden.odin`. Setting: "Hidden: Normal / Shrink / Stack"
(GUI, FOLLOW row) and `--hidden normal|shrink|stack`, **default Normal**.

## Why

The user asked why the Kompass's N, S, W, O letters appear twice in the UV
map. Each letter is a solid extruded shape: its top face, and its bottom
face lying on the dial floor, are both letter-shaped (the bottom mirrored).
Nobody can ever see the bottom, but it took texture space like the top.

## How

1. **Hidden** means lying against another surface. Two tests, either is
   enough:
   - **Covered:** from the centre and from three points near the corners,
     a ray straight along the face's normal hits a surface that faces back
     towards it, within 0.2% of the model's size. The rays start just inside
     the face and skip it, so a coplanar surface (a letter standing on a
     floor) is found at distance zero.
   - **Contact:** 90% of 16 fixed hemisphere rays (cosine-weighted
     Hammersley, as for ambient occlusion) hit something within 1% of the
     model's size.

   This is contact, not merely facing down: the underside of a model is
   still visible from below.
2. **Separate charts:** the border between hidden and visible faces becomes
   a seam from the start, so hidden areas get charts of their own.
3. **Shrink:** hidden charts are scaled to a tenth of their size in each
   direction (1% of the texture space).
4. **Stack:** a hidden chart is stacked onto a visible chart of the same
   outline (`stack.odin`; matched as a whole, mirrored or not), sitting at
   U + 1 like other stacked copies. Hidden charts without a match are
   shrunk.

## Results (Kompass)

- **Hidden faces found:** exactly the letters' bottoms (8, 96, 120 and 11
  faces, the same as their downward faces), and nothing else on the letters.
- **Stack:** all four letters are stacked, and each now appears once in the
  UV map.
- **The figures:** shrunk hidden charts count as compressed in the stretch
  figures (here stretch 1.40, worst 9.95), by design.

## Test

`--selftest`, "hidden faces": an L-shaped prism resting on a plate. Its six
bottom faces are found hidden and nothing else is; with Stack, the bottom is
stacked under the top.

## How the detection was tuned (see `docs/decisions.md`)

1. **Hemisphere rays alone** found nothing: the letters rest exactly on the
   floor, and rays starting just outside the bottom face started below the
   floor's surface and missed it.
2. **Straight rays from inside, skipping the face,** find coplanar contact.
3. **The gap:** at first 3% of the model's size, which made the inner walls
   of narrow letter strokes "cover" each other. Now 0.2%, which is contact
   only.
