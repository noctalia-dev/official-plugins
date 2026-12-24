# Notes

Quick notes in a panel attached to its bar widget, stored as plain text files in
a directory you control - yours to sync, edit externally, and grep.

Clicking the notes widget opens the panel next to that widget: the note list on
the left with the editor column beside it. The caret starts in the filter, so
the whole thing works without leaving the keyboard: type a few letters and press
Enter. A filter that matches nothing offers to turn what you typed into a note,
which makes the same field the way to find an old note and to start a new one.

Picking a row shows the note in the editor column beside the list. There is only
one panel entry, so the surface never closes or reopens when you pick a note:
the editor simply fills the column while the list keeps its place, filter and
scroll position. Until a note is picked, that column shows a short hint. The
editor column's back arrow saves the note and returns the column to the hint.

## Plugin

| Field | Value |
| --- | --- |
| ID | `noctalia/notes` |
| Entries | Panel: `panel` (the list with the editor beside it); bar widget: `notes`; launcher provider: `launcher` |
| Launcher Prefix | `/nt` |

## Usage

1. Enable the plugin in Settings → Plugins.
2. Add the `notes` bar widget and click it, or run:

```sh
noctalia msg panel-toggle noctalia/notes:panel
```

3. The panel drops from the widget you clicked, attached to its bar. It holds
   the header (**+**, the sort switch that names the order it is showing, **✕**),
   the filter field, your notes, and the editor column beside them. The
   unfiltered list is grouped: pinned notes sit under **Pinned** (the Scratchpad
   always first), and the rest under **All notes**. Switch to **Date** and the
   rest becomes **Today**, **Yesterday**, **Past 7 days** and **Earlier**, with
   clock times for today and yesterday and dates for the older groups. Each row
   shows the note name, a one-line preview of its first line and when it last
   changed, with its pin and delete buttons on hover. Outside clicks do not
   close the panel, so a stray click cannot interrupt a note you are writing.
4. Type in the filter to narrow the list - it matches the note name and the
   text inside each note. Several words are an AND: every one has to appear,
   in any order, so `plugins noctalia` finds a note whose title says it the
   other way round. While the filter is on, the section headings disappear and a
   row previews the line it matched (preferring a line with every word) instead
   of the note's first line, so the results say why they are there.
   Press Enter to open the first match. When nothing matches, the list offers
   **Create "…"** with what you typed and Enter opens an empty note with that
   name: the file appears on your first edit, not before. The ✕ in the filter
   clears it and puts the caret back. The scratchpad is matched like any note
   and, being the first row, is what Enter opens when it matches.
5. Click a row to open that note. The editor appears in the right column in
   place, without the panel closing or moving. Clicking another row switches the
   note in place; the editor column's **‹** arrow saves the note and clears the
   column back to the hint.

   **+** (or Ctrl+N) does the same with a note named after the current time;
   rename it from the editor header (press Enter to apply). Renaming rejects
   names that are empty, start with a dot, contain a path separator or control
   character, exceed 255 bytes with the extension, or collide with another note.
   The sort choice persists while the plugin is loaded. The editor autosaves a
   couple of seconds after you stop typing, when you switch notes, and when the
   panel closes; Ctrl+Enter saves immediately.
6. Deleting asks for an inline confirmation, both in the list and in the
   editor; deleting the note that is open saves nothing back and clears the
   editor column to the hint. The file is staged in `.notes-trash/` for a few seconds
   and an **Undo** bar appears under the filter: restoring puts the note and its
   pin back. Once the bar expires, the panel closes, or another note is deleted,
   the staged copy is removed. A note deleted or renamed outside the panel clears
   the column too; any unsaved text is first copied to `.conflicts`.

## Links between notes

Write `[[Another note]]` in a note to link to it; `[[Another note|label]]` and
`[[Another note#heading]]` also resolve to the note named before the `|` or `#`.
The editor shows the links in the open note as chips under the text, together
with the notes that link *to* it (its backlinks). Clicking a chip opens the
target note in the editor column; a target that does not exist yet opens a draft
under that name and is created on the first edit. Each row shows three chips and
a clickable `+N` button to show the rest. The backlink index is rebuilt from the
cached note bodies only when the notes folder changes, so typing in a note does
not rescan the folder.

The panel header's ✕ closes the whole panel, as do the bar widget and
`noctalia msg panel-close noctalia/notes:panel`. The panel always opens on the
list: closing it while a note was open saves that note and forgets the view, so
the next open starts on the list with the caret in the filter.

## One fixed panel

The shell gives each panel entry a fixed size and no way to resize it at
runtime, so the plugin uses a single panel entry instead of swapping between a
compact list and a wider editor entry. That is what makes opening a note
instant: there is no second surface to create, no close/open transition, and no
anchor hand-off through the widget. The editor column keeps its 380px width
and the list takes the rest, so the list does not reflow when a note opens. A
pinned **Scratchpad** note always sits at the top of the list - the place to dump
text instantly without naming anything.

The panel is a regular attached panel, so the host's standard panel settings
apply (Settings → Plugins → gear → **Placement**, **Position**, **Open near
click**, **Layer**). Keep **Placement** on *Attached* (the default) for the
panel to follow its widget; *Floating* pins it to a screen anchor instead.

Notes are plain files, so another editor, a sync tool or a script can change
them while the panel is open. With `watch` on (the default) the panel checks the
folder about once a second and folds those changes into the editor: new,
renamed and deleted notes show up in the list right away, an appended edit is
merged with what you are typing, and when both sides changed the same note in
incompatible ways nothing is overwritten - the editor tells you and saves your
unsaved text as a copy in the `.conflicts` folder inside the notes directory.

`watch` only controls that poll. The merge check before every save and the
handling of launcher quick-captures run whether it is on or off. Deleting or
renaming a note outside the panel while it is open clears the editor column
instead of leaving an empty note behind; unsaved text is copied to `.conflicts`
first.

Nothing on the typing path touches the disk or rebuilds the list: the editor
reuses the list's last tree, both columns share one directory read per second,
and previews are re-read only for notes that changed.

Notes larger than 256 KiB (262,144 bytes) still appear in the list and match by
name, but their text is not read for previews, filtering or backlinks; the row
says so instead of showing an empty preview. A note that exists but cannot be
read is likewise shown without pretending it is empty.

The `/nt` launcher command writes down a thought without opening the note list:
type it, press Enter, done.

- `/nt buy milk` → **Add to scratchpad** appends the line to the scratchpad
  file; **New note** creates a note from it and opens it in the panel.
- The text also fuzzy-matches existing note names and searches the text inside
  notes (several words are an AND, like the panel filter); activating a match
  opens it in the editor column, and each result shows the matched line or the
  note's first line. Notes over the 256 KiB search budget are matched by name
  only, like in the panel.
- Bare `/nt` lists the scratchpad, your notes, and **New note from clipboard**.
  Up to eight note matches are shown; if more match, a final row tells you how
  many remain so you can type another word to narrow the list, and selecting
  that row opens the full notes list.
- **Add to scratchpad** is safe even if the scratchpad was left open in the
  editor: the appended line shows up there instead of being lost.

## IPC

```sh
noctalia msg panel-toggle noctalia/notes:panel
noctalia msg panel-close noctalia/notes:panel
```

`panel-toggle` and `panel-open` accept an optional context:

| Context | Result |
| --- | --- |
| `scratchpad` | Opens the scratchpad note in the editor column. |
| `home` / `list` | Clears the editor column and focuses the filter. |
| `note:<name>` | Opens the note called `<name>` in the editor column (with or without the file extension; case-insensitive). An unknown name starts an empty note that is created on the first edit, using the first configured extension. |
| `<name>` | Opens the note called `<name>`, or the list when no note matches. |

```sh
noctalia msg panel-open noctalia/notes:panel scratchpad
noctalia msg panel-open noctalia/notes:panel home
noctalia msg panel-open noctalia/notes:panel "note:buy milk"
```

A context is applied when the panel opens. While it is already open, the
plugin's own launcher provider does not reopen it: results leave the request in
the plugin's `notes_open` state and the open panel switches notes in place.
`note:<name>` contexts, search drafts and wiki-link targets follow the same
validation as rename; an invalid name (path separator, control character,
leading dot or too long) shows an error instead of being rewritten into a
different note. A bare context with no matching note falls back to the list.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `notes_dir` | `folder` | `$XDG_DOCUMENTS_DIR/Notes` | Where the note files live. `$XDG_DOCUMENTS_DIR` expands to your localized Documents folder, or `~/Documents` if none is set. If that folder has no `Notes` yet but `~/Documents/Notes` (the pre-1.1.0 default) exists, the old folder keeps being used. Created on first open if missing. |
| `extension` | `string` | `md` | Comma-separated extensions for note files, without the dot (e.g. `md, txt, org`). Only files with these extensions are listed. New notes and the scratchpad use the first one; renaming a note keeps its extension. A token with a path separator, control character, leading dot or over 64 bytes invalidates the setting and falls back to `md`. |
| `glyph` | `glyph` | `notes` | Bar widget icon (a widget setting). |
| `watch` | `bool` | `true` | Poll the notes folder for outside changes and merge them into the open note instead of overwriting your text. The merge check on save applies even when this is off. |
| `panel_placement` | panel placement | `attached` | `attached` drops the panel from its bar widget; `floating` pins it to a screen anchor instead. |
| `panel_position` | panel position | `auto` | Where the panel sits: `auto`, `center` or a screen anchor. Pins a floating panel to that anchor; an attached panel stays on its bar or aligns to the matching end of the bar when the anchor lies on the bar's edge. |
| `panel_open_near_click` | `bool` | `true` | Open the panel near the bar widget that toggled it instead of at its configured position. Pinned screen positions disable it. |
| `panel_layer` | layer | `top` | Layer of the floating panel surface (`top` or `overlay`); attached panels follow their bar's layer and ignore this setting. |

## Notes

- Pins are stored in a hidden `.pinned.json` sidecar inside the notes
  directory, so they sync with the notes. If the sidecar is invalid or
  unreadable, the plugin warns and refuses to overwrite it instead of losing
  its contents.
- A directory whose name ends with a configured note extension is ignored by
  the list, launcher and folder signature.
- Opening the panel starts on the list, with the caret in the filter. The last
  note you had open is one click away; closing the panel saves it first.
- Ctrl+N and Ctrl+F are captured by the panel while it holds the keyboard, so a
  new note or the filter is one chord away from anywhere in the surface. Escape
  is left to the shell: it closes the panel, and a panel can never trap you in
  it.
- Saves are atomic: a note or the `.pinned.json` sidecar is written to a hidden
  `.notes-tmp-*` sibling file and renamed into place, so a failed write leaves
  the old file intact. Leftover temp files from a crash are removed when the
  panel next opens; opening a note never rewrites it.
- `.notes-trash/` holds only the last deleted note while its Undo bar is live;
  `.conflicts/` holds lost-race text; both stay hidden from the note list.
