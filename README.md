# thymer.nvim

Search and create [Thymer](https://thymer.com) notes from Neovim. It talks to the
MCP server that the Thymer desktop app exposes on `127.0.0.1:13100`, so it needs
the app running and has no plugin dependencies besides `curl`.

## Install (lazy.nvim, local checkout)

```lua
{
  dir = "~/dev/tools/thymer.nvim",
  cmd = { "ThymerSearch", "ThymerNew" },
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
| `:ThymerSearch [query]` | Full-text search limited to `collection` (title and content matches, with a snippet). With snacks.nvim it opens a **live picker**: no prompt first, results update as you type (`debounce`, 100 ms by default). Without snacks it asks for the query and uses `vim.ui.select`. Picking a result opens it in a **read-only** markdown buffer `thymer://<guid>`. |
| `:ThymerNew [title]` | Ask for a title and create the note in `collection` (default `Notes`). |

## Options

```lua
require("thymer").setup({
  url = "http://127.0.0.1:13100/mcp",
  workspace = nil,   -- GUID; nil = the focused workspace
  limit = 50,
  debounce = 100,    -- ms after the last keystroke before the live picker searches
  collection = "Notes", -- scope of :ThymerSearch and target of :ThymerNew; false = all / ask (Journal never offered)
  on_select = function(record) end,  -- default: open the note in a read-only buffer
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
3. [x] Open a note as a read-only markdown buffer
4. [ ] Write-back (edit and save to Thymer)
5. [ ] Follow `[[links]]` with `<CR>` / `gx`

## How notes are rendered

Thymer's own markdown export (`get_record`) loses nesting and empties code
blocks, so `lua/thymer/render.lua` rebuilds the tree from `get_line_items`.
Wiki-link names are resolved with `get_record_properties` (cached, max 30 per note).

Known limits (the Thymer API does not expose them):

- **Table cells**: shown as `[table: N rows — …]`.
- **Images and artifacts**: shown as `[image: name]` / `[artifact: name]`.
- Decorative icons are omitted; `@mentions` show their id.
