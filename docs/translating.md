# Translating OzoneUV

The interface is written in English. Every other language is a gettext
`.po` file in the `lang` folder. Translations can be partial: any text a
file does not translate stays English.

## Where language files go

- The languages that come with OzoneUV (`lang/*.po` in the repository) are
  built into the program, so they work without a `lang` folder.
- `lang/<code>.po` next to `OzoneUV.exe` (shipped with the release) is read
  too, and wins over the built-in file of the same language.
- Also read: the `lang` folder in the settings folder
  (`%LOCALAPPDATA%\OzoneUV\lang` on Windows, `~/.config/OzoneUV/lang` on
  Linux, `~/Library/Application Support/OzoneUV/lang` on macOS). There you
  can add a language without touching the program's folder. When both
  folders have the same language, the one next to the program wins.
- OzoneUV looks for the files at start and each time the Language menu opens,
  so a file added meanwhile shows up without a restart. The choice is
  remembered.

## Starting a language

1. Language > Add a language... writes `new_language.po` (every text,
   untranslated) into the settings folder's `lang` folder and opens that
   folder. Rename it to `<code>.po`; the code is the language's code, such as
   `ru`, `zh_CN` or `ko`. (Or copy `lang/ozoneuv.pot` to `lang/<code>.po`.)
2. Fill in the header:
   - `Language: ru`
   - `X-OzoneUV-Name: Русский`: the name in the Language menu, in the
     language itself.
   - `X-OzoneUV-Font:` (optional): a font file that has the language's
     letters. See Fonts below.
3. Write each translation into its `msgstr ""`. Any .po editor works
   (Poedit, Weblate, Lokalize, a text editor). Save the file as UTF-8.
4. Open the Language menu and choose the language.

## Rules

- `%s`, `%d`, `%.2f` and similar codes are filled in by the program. Keep
  each one, in the same order.
- `\n` is a line break.
- `  -  ` separates parts of a status line.
- An entry marked `#, fuzzy` is not used. Editors mark entries fuzzy when
  the English text changed and the translation should be checked.
- Key names (G, R, T, Q, L, Ctrl+Z, Esc, Space) are the keys on the
  keyboard. Keep them as they are.
- Names on buttons should stay short. A setting's name that is too wide for
  the label column is drawn smaller, down to the size of the notes.
- English plurals are built as `chart%s` with an added "s". A translation can
  pick its arguments by number instead (`%[0]d`, `%[1]s`, counting from 0) and
  leave such an argument out: `Turned %d chart%s` -> `Käännetty: %[0]d`. In
  status messages the unused argument is then dropped without a trace.

## Updating after a new version

New English texts appear in `lang/ozoneuv.pot`. In Poedit, use Translation >
Update from POT file; with gettext, run `msgmerge -U lang/ru.po
lang/ozoneuv.pot`. Both keep existing translations and add the new texts
empty.

To make the template after changing the source:

```
odin run tools/potgen -- . lang/ozoneuv.pot
```

The tool collects the texts written directly in `tr(...)`, in the panel
controls, which translate their own texts (`panel_field`, `panel_check`,
`panel_button`, `panel_choice`, `panel_section`, `panel_note`,
`panel_slider`, `panel_number`, `ui_tip`, `set_status`, `result_item`), in the `*_NAMES` and `*_LABELS` lists, after `label =` and `title =` (the menu
bar), and in tooltip variables (names ending in `tip`, `ui_why`, `why_free`). A new text
anywhere else needs `tr(...)` where it is drawn.

## Fonts

- The built-in choice is a monospace system font (Cascadia Mono, Consolas).
  It covers Latin and Cyrillic letters.
- For other scripts, OzoneUV takes a system font that has the letters:
  - Chinese: Microsoft YaHei, SimHei; PingFang on macOS; Noto Sans CJK on
    Linux.
  - Japanese: Yu Gothic, Meiryo, MS Gothic; Hiragino on macOS.
  - Korean: Malgun Gothic, Gulim; Apple SD Gothic Neo on macOS.
  - Devanagari: Nirmala UI, Mangal; Kohinoor on macOS; Noto Sans Devanagari
    on Linux.
- `X-OzoneUV-Font` overrides that choice. `.ttf`, `.otf` and `.ttc` files
  work; of a `.ttc` collection, the first font is used.
- Only the letters the translation uses are loaded, so a large font costs
  little.

## Limits

- Right-to-left languages (Arabic, Hebrew, Persian, Urdu) work. Write
  translations in normal (reading) order, as any editor does; all text is put
  into display order when drawn (bidi.odin): right-to-left runs reversed,
  Latin words and numbers inside them left to right, brackets mirrored, and
  Arabic letters in their joined forms (isolated, initial, medial, final; lam
  + alef as one ligature). File names and filled-in values show the same way.
- The interface is laid out mirrored for them: the settings panel on the
  right with its labels on the right, sliders running right to left, the menu
  bar, result line and status line from the right. Known by the language code
  (ar, he, fa, ur, yi, ps...), or set with `X-OzoneUV-Direction: rtl` (or
  `ltr`) in the header. Layout > Mirror layout overrides it for anyone
  (Automatic, Left to right, Right to left).
- Devanagari (Sanskrit, Hindi, Marathi, Nepali) is shaped by OzoneUV's own
  OpenType shaper (`shape.odin`, no HarfBuzz): conjuncts, half forms, reph and
  rakar, the i-sign before its consonant, vowel signs and marks placed by the
  font's GPOS anchors, drawn from the system's Devanagari font (Nirmala UI,
  Kohinoor, Noto Sans Devanagari). Other Indic scripts (Bengali, Tamil...) are
  not shaped yet.
- Complete: Finnish (`lang/fi.po`) and, as a joke, reconstructed Proto-Germanic
  (`lang/gem.po`, *Þiudiskaz). Started (the main labels): German, Japanese, Chinese (simplified), Sanskrit,
  Vietnamese, Arabic, Hebrew, Ukrainian, Russian, French, Spanish.
- Command-line messages (`OzoneUV --help`, errors in a terminal) stay
  English.
