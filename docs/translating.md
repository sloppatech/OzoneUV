# Translating OzoneUV

The interface is written in English. Every other language is a gettext
`.po` file in the `lang` folder. Translations can be partial: any text a
file does not translate stays English.

## Where language files go

- `lang/<code>.po` next to `OzoneUV.exe` (shipped with the release).
- Also read: the `lang` folder in the settings folder
  (`%LOCALAPPDATA%\OzoneUV\lang` on Windows, `~/.config/OzoneUV/lang` on
  Linux, `~/Library/Application Support/OzoneUV/lang` on macOS). There you
  can add a language without touching the program's folder. When both
  folders have the same language, the one next to the program wins.
- OzoneUV finds the files at start. The Language menu lists them, and the
  choice is remembered.

## Starting a language

1. Copy `lang/ozoneuv.pot` to `lang/<code>.po`. The code is the language's
   code, such as `ru`, `zh_CN` or `ko`.
2. Fill in the header:
   - `Language: ru`
   - `X-OzoneUV-Name: Русский`: the name in the Language menu, in the
     language itself.
   - `X-OzoneUV-Font:` (optional): a font file that has the language's
     letters. See Fonts below.
3. Write each translation into its `msgstr ""`. Any .po editor works
   (Poedit, Weblate, Lokalize, a text editor). Save the file as UTF-8.
4. Restart OzoneUV and choose the language in the Language menu.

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
- English plurals are built as `chart%s` with an added "s". Write the
  sentence so it reads right for any number, where the language allows it.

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

- Text is drawn letter by letter, without text shaping. Scripts that join
  or reorder letters show them unjoined. This affects Devanagari (Sanskrit,
  Hindi) conjuncts and vowel signs, and Arabic letters. Right-to-left text
  runs left to right.
- Command-line messages (`OzoneUV --help`, errors in a terminal) stay
  English.
