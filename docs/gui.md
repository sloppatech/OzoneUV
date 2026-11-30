# GUI

## Themes

The interface's colours and sizes come from a theme. Dark (the default) and
Light are built into the program; their files are `themes/dark.ini` and
`themes/light.ini` in the repository. VIEW > Theme switches between them; the
choice is kept in `gui.ini` (`%LOCALAPPDATA%\OzoneUV`).

Your own theme is a file named `theme.ini`, looked for in this order:

1. next to `OzoneUV.exe`;
2. in `%LOCALAPPDATA%\OzoneUV\` (the folder of `gui.ini`).

When one is found at start, Theme offers a third choice, File, and File is
used as long as no other choice was stored. Switching to File re-reads the
file.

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

The layout PNG written by Save keeps its fixed colours; the theme only
changes the screen.

Autotest: `OZONE_THEME=light` or `OZONE_THEME=file` picks the theme (default
Dark; the stored choice is not read in autotests).
