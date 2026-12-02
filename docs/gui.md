# GUI

## Themes

The interface's colours and sizes come from a theme. Dark (the default) and
Light are built into the program; their files are `themes/dark.ini` and
`themes/light.ini` in the repository. the Theme menu switches between them; the
choice is kept in `gui.ini` (`%LOCALAPPDATA%\OzoneUV`).

Your own themes are `.ini` files:

- every `.ini` in a `themes` folder next to `OzoneUV.exe` or in
  `%LOCALAPPDATA%\OzoneUV\themes\` is listed by name in the Theme menu
  (looked for each time the menu opens; `dark.ini` and `light.ini` are left
  out, they are built in);
- Theme > Load theme file... uses any `.ini` from anywhere;
- Theme > Open themes folder makes `%LOCALAPPDATA%\OzoneUV\themes\` with
  `my_theme.ini` (the Dark theme with every key) and opens it;
- `theme.ini` next to `OzoneUV.exe`, else in `%LOCALAPPDATA%\OzoneUV\`, is
  listed as File (theme.ini).

The theme file picked is remembered in `gui.ini` and re-read when chosen
again.

A picture behind the settings panel: Theme > Panel background image... (any
PNG, JPG, BMP or TGA; remembered in `gui.ini`; No background image removes
it), or a theme's `panel_image` key. It fills the panel, cropped to its shape,
under the window background colour at `panel_image_dim`.

Format: one `key = value` per line. `#` or `;` start a comment (a colour's
own `#` right after `=` does not; put a space before a comment after a
value). `[sections]` are ignored. Unknown keys are ignored. A bad value keeps
the default and is reported in the status line (file, line, key). Keys that
are left out keep Dark's value, or Light's after `base = light`.

Colours: `#RRGGBB`, `#RRGGBBAA`, or `r g b` / `r g b a` (0..255, spaces or
commas).

| Key | Default (Dark) | What |
|---|---|---|
| `base` | `dark` | Start from `dark` or `light`; later lines override it. |
| `background` | `#02040A` | Window background. |
| `panel` | `#070C16` | Controls and the views' background. |
| `panel_hover` | `#12223C` | Control under the mouse, tooltips. |
| `text` | `#64B9FF` | Text, the active choice's fill. |
| `text_bright` | `#B9E1FF` | Hover text, values, Erase brush cursor. |
| `border` | `#468CDC` | Borders, section titles, the square's border. |
| `text_dim` | `#5F82B4` | Disabled text, hints, legends. |
| `line_dim` | `#1C3458` | Disabled borders, rules, the UV grid. |
| `text_on_text` | `#02040A` | Text on the active (filled) choice. |
| `seam` | `#FF9628` | Seams on the model, chart outlines in the UV view. |
| `selection` | `#FFDC78` | Outline of the selected charts. |
| `painted` | `#FF3CC8` | Painted seams, Cut brush cursor. |
| `keep_brush` | `#5AA0FF` | Keep brush cursor. |
| `wire` | `#000000` | Wireframe. |
| `uv_square` | `#02040A` | Fill of the 0..1 square. |
| `field_lines` | `#FFEBA0` | Crosses of the Field view. |
| `checker_line` | `#141414` | Cell borders of the checker. |
| `checker_saturation` | `0.45` | Checker colour saturation (0..1). |
| `checker_dark` | `0.45` | Brightness of the checker's bottom row (0..1). |
| `checker_bright` | `0.95` | Brightness of its top row (0..1). |
| `chart_saturation` | `0.55` | Charts view: saturation (0..1). |
| `chart_value` | `0.85` | Charts view: brightness (0..1). |
| `stretch_squashed` | `#1966FF` | Stretch view: squashed by 1.5x or more. |
| `stretch_even` | `#FFFFFF` | Stretch view: within 2 %. |
| `stretch_stretched` | `#FF2619` | Stretch view: stretched by 1.5x or more. |
| `font_size` | `18` | UI text in pixels (10..40). The label column grows with it. |
| `small_size` | `15` | View titles, hints, section titles (8..40). |
| `row_height` | `27` | Height of one settings line (16..80). |
| `panel_width` | `410` | Default width of the settings panel (330..1200); double-clicking the gap resets to it. |
| `font` | (empty) | A `.ttf` / `.otf` file. Empty: Cascadia Mono, else Consolas, else raylib's pixel font. |
| `panel_image` | (empty) | A picture behind the settings panel (PNG, JPG, BMP, TGA); a relative path is relative to the theme file. Theme > Panel background image... overrides it. |
| `panel_image_dim` | `0.7` | How much the background colour covers that picture, 0..1 (1: not seen). |

The layout PNG written by Save keeps its fixed colours; the theme only
changes the screen.

Autotest: `OZONE_THEME=light` or `OZONE_THEME=file` picks the theme (default
Dark; the stored choice is not read in autotests).

## Wireframe

With Keep quads on and a file with polygons, the wireframe shows polygon
edges (no diagonals) in the 3D view from the moment the file is loaded, and
in the UV view once there are UVs.

## Selection

Click selects one chart, Ctrl+click adds a chart to the selection or removes
it, in both views. Selected charts are outlined (theme key `selection`) and
tinted in the views that show no texture. A texture dropped onto a chart goes
on every selected chart; Del and Remove texture clear them all. The selection
is kept by faces, so it survives a new unwrap. Ctrl+click on empty space
keeps the selection; a plain click there clears it.

## Editing charts (chartedit.odin)

Works on the last unwrap's result (not on the file's own UVs).

- G / R / T, mouse over the UV view: move / rotate / scale the selection
  about the centre of its bounding box, following the mouse. Left click,
  Enter or Space keeps it; right click or Esc restores it. Ctrl while
  rotating: 15° steps.
- Q: 90° counter-clockwise; Shift+Q: clockwise (also the 90° button).
- Every edit keeps the selection inside the square: it is moved back in,
  and shrunk about its centre first if it is larger than the square.
- Re-pack selection: the selected charts are placed, at their current size,
  into the space the other charts leave free (lowest, then leftmost place,
  quarter turns with Rotate on, Padding kept). Fails without changes when a
  chart does not fit. `pack_into_free_space` in packer.odin: the fixed
  charts are rasterised into the packer's grid at the texels their
  fractional position touches.
- Ctrl+Z undoes edits and brush strokes in the order they were made (up to
  40 edits). A new unwrap drops the edit history.
- Save writes the edited UVs; the layout PNG shows them.
- Utilization and stretch figures are measured again after each edit.

## Pins

L (or Pin) pins the selected charts where they are; L on pinned charts unpins
them. After each unwrap, a pinned chart whose faces form exactly one chart
again gets its pinned UVs back; charts the packer placed on it (texels
within the padding) are moved into free space as by Re-pack selection. A pin
whose chart changed is not used (the status line counts them). Editing a
pinned chart moves its pin with it.

Pins are written to `<model>.ozoneuv` next to the model (and next to a saved
model), after the seam marks, one line per face:
`pin <n>  x y z u v  x y z u v  x y z u v`. Faces are found again by their
corners' positions, as for painted marks. The command line ignores pins.

Not handled: a pinned original with stacked copies lying on it (Stack:
Copies without Offset) has its copies moved away as charts in its way.

## Chart textures on Save

When textures were dropped on charts, Save also writes
`<name>_uv_texture.png` (the model's file name without extension plus
`_texture.png`) at the packing size (at most 4096). Each texel of a chart
takes what the preview shows there: the chart's texture sampled at the
chart's UVs times Tiles, repeating, bilinear. Charts without a texture of
their own take the texture dropped on the whole model, if any; texels
outside charts are transparent. Charts are grown by Padding texels (at
least 1) into the empty space around them. OBJ gets `<name>_uv.mtl` with
`map_Kd`, glTF/GLB a material whose base colour is the PNG (by URI); FBX
gets no material.

## Autotest switches (`--autotest OUT.png [MODEL] [TEXTURE]`)

- `OZONE_GTIMING=1`: after the unwrap, G on the largest chart, moved over 20
  frames and placed; prints the time to pick it up, per frame and to place it
  (`gtiming:` line). G / R / T update only the moving corners' UVs on the GPU
  each frame (`gpu_move_selection`); the views are rebuilt when it starts and
  when it is placed.
- `OZONE_GSTRESS=<n>`: after the unwrap, n G / R / T edits on random charts
  (sometimes two), each dropped on a random place among the tiles in use and
  placed, some followed by Ctrl+arrows; prints each step.
- `OZONE_SPINNER=<seconds>`: the busy overlay over the UV view with the ozone
  radical (spinner.odin) at that moment of its turn, without an unwrap running.
- `OZONE_NOUNWRAP=1`: screenshot of the model as loaded, no unwrap.
- `OZONE_EDITTEST=1`: after the unwrap, selects the two smallest charts with
  Ctrl+click, turns them 90°, re-packs them, pins them (writes the model's
  `.ozoneuv`: use a copy of the model).
- `OZONE_SAVE=<path>`: saves there after the unwrap (after `OZONE_SELECT`'s
  texture drop, so the bake can be checked).
