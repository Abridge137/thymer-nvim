# thymer.nvim

Search and create [Thymer](https://thymer.com) notes from Neovim. It talks to the
MCP server that the Thymer desktop app exposes on `127.0.0.1:13100`, so it needs
the app running and has no plugin dependencies besides `curl`.

## Install (lazy.nvim, local checkout)

```lua
{
  dir = "~/dev/tools/thymer.nvim",
  cmd = { "ThymerSearch", "ThymerNew", "ThymerReload" },
  keys = {
    { "<leader>Ts", function() require("thymer").search() end, desc = "Thymer: search notes" },
    { "<leader>Tn", function() require("thymer").new() end, desc = "Thymer: new note" },
  },
  opts = {},
}
```

## Commands

| Command | What it does |
| --- | --- |
| `:ThymerSearch [query]` | Full-text search limited to `collection` (title and content matches, with a snippet). With snacks.nvim it opens a **live picker**: no prompt first, results update as you type (`debounce`, 100 ms by default). Without snacks it asks for the query and uses `vim.ui.select`. Picking a result opens it in an **editable** markdown buffer `thymer://<guid>` (see *Editing*). |
| `:ThymerNew [title]` | Ask for a title, create the note in `collection` (default `Notes`) and open it for editing. |
| `:ThymerReload` | Discard your edits in the current note buffer and reload it from Thymer. |

## Options

```lua
require("thymer").setup({
  url = "http://127.0.0.1:13100/mcp",
  workspace = nil,   -- GUID; nil = the focused workspace
  limit = 50,
  debounce = 100,    -- ms after the last keystroke before the live picker searches
  collection = "Notes", -- scope of :ThymerSearch and target of :ThymerNew; false = all / ask (Journal never offered)
  on_select = function(record) end,  -- default: open the note in an editable buffer
  backup_dir = nil,                  -- default: stdpath('state')/thymer/backups
  on_created = nil,                  -- called with the new record
})
```

## Tests

```sh
nvim --headless -u tests/minimal_init.lua \
  -c "PlenaryBustedDirectory tests {minimal_init='tests/minimal_init.lua'}"
```

Tests run against `tests/fake_mcp.py`, a fake of Thymer's MCP endpoint.

## Roadmap

1. [x] Search notes
2. [x] Create notes
3. [x] Open a note as a markdown buffer
4. [x] Edit and save back to Thymer (`:w`)
5. [ ] Follow `[[links]]` with `<CR>` / `gx`
6. [ ] Toggle task checkboxes, move items (indentation), edit code blocks

## Editing

`:w` on a `thymer://` buffer writes your changes back. It diffs the buffer
against what was rendered and sends **only the lines you changed**; untouched
content is never rewritten.

| You do | Thymer gets |
| --- | --- |
| edit a line (text, `**bold**`, `` `code` ``, `[link](url)`, `[[Title]]`) | `update_line_item`; `[[Title]]` is resolved to the note's id |
| change the prefix (`- `, `1. `, `> `, `## `) | the item's type / heading level changes |
| add a line | a new item in that spot (first child under a heading or a less-indented list item) |
| delete a line | the item is deleted (bottom-up; an item with remaining children is refused) |

Safety rails, in order:

1. **Validate first.** Anything that cannot be written faithfully is refused
   with the reason, and *nothing* is written (no partial saves from bad input).
2. **Conflict check.** If the note changed in Thymer after you opened it, `:w`
   refuses. `:w!` saves your lines anyway (only the lines you changed).
3. **Backup.** Before writing, the note's current content is saved as JSON in
   `backup_dir`. Deleting items in Thymer cannot be undone from here.
4. **Reload.** After saving, the buffer is re-read from Thymer, so what you see is the truth.

Not supported yet (refused with a message): ticking/unticking a task, moving an
item by changing its indentation, editing code blocks / images / tables /
banners / link buttons, lines holding icons, mentions or dates, creating code
blocks or already-completed tasks, renaming the note (the `# Title` line).

## How notes are rendered

Thymer's own markdown export (`get_record`) loses nesting and empties code
blocks, so `lua/thymer/render.lua` rebuilds the tree from `get_line_items`.
Wiki-link names are resolved with `get_record_properties` (cached, max 30 per note).

Known limits (the Thymer API does not expose them):

- **Table cells**: shown as `[table: N rows — …]`.
- **Images and artifacts**: shown as `[image: name]` / `[artifact: name]`.
- Decorative icons are omitted; `@mentions` show their id.
