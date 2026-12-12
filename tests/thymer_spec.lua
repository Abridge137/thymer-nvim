-- Run: nvim --headless -u tests/minimal_init.lua -c "PlenaryBustedDirectory tests {minimal_init='tests/minimal_init.lua'}"
local PORT = 18765
local server

local function wait_for(cond, ms)
  assert(vim.wait(ms or 3000, cond, 20), "timed out")
end

local function sync(fn, ...)
  local done, err, data
  local args = { ... }
  args[#args + 1] = function(e, d)
    done, err, data = true, e, d
  end
  fn(unpack(args))
  wait_for(function() return done end)
  return err, data
end

local function calls()
  local out = vim.system({ "curl", "-s", "http://127.0.0.1:" .. PORT .. "/" }, { text = true }):wait().stdout
  return vim.json.decode(out)
end

describe("thymer", function()
  local client, thymer

  before_each(function()
    if server then
      return
    end
    server = vim.system({ "python3", "-I", "tests/fake_mcp.py", tostring(PORT) })
    vim.wait(500)
    client = require("thymer.client")
    thymer = require("thymer")
    thymer.setup({ url = "http://127.0.0.1:" .. PORT .. "/mcp" })
    vim.api.nvim_create_autocmd("VimLeavePre", { callback = function() server:kill(15) end })
  end)

  it("handshakes and resolves the active workspace", function()
    local err, ws = sync(client.workspace)
    assert.is_nil(err)
    assert.equals("WS1", ws)
  end)

  it("injects the workspace into workspace-scoped calls", function()
    local err, data = sync(client.wcall, "search", { query = "lin" })
    assert.is_nil(err)
    assert.equals("Linux", data.matching_records[1].name)
    local last = calls()[#calls()]
    assert.equals("WS1", last.args.workspace)
    assert.equals("lin", last.args.query)
  end)

  it("surfaces tool errors", function()
    local err = sync(client.call, "boom", {})
    assert.equals("kaboom", err)
  end)

  it("re-handshakes once when Thymer drops the session", function()
    sync(client.call, "list_workspaces", {}) -- establish a session
    vim.system({ "curl", "-s", "http://127.0.0.1:" .. PORT .. "/expire" }):wait()
    local err, data = sync(client.call, "list_workspaces", {})
    assert.is_nil(err)
    assert.equals("WS1", data.active_workspace_guid)
  end)

  it("reports an unreachable server clearly", function()
    thymer.setup({ url = "http://127.0.0.1:1/mcp" })
    local err = sync(client.call, "list_workspaces", {})
    assert.matches("unreachable", err)
    thymer.setup({ url = "http://127.0.0.1:" .. PORT .. "/mcp" })
  end)

  it(":ThymerSearch lists results with their collection name", function()
    local shown
    local orig = vim.ui.select
    vim.ui.select = function(items, opts, cb)
      shown = { items = items, label = opts.format_item(items[1]) }
      cb(items[1])
    end
    local picked
    require("thymer.search").open({ query = "lin", ui = true, on_select = function(r) picked = r end })
    wait_for(function() return picked end)
    vim.ui.select = orig
    assert.equals("Linux  · Notes  — dup of title match", shown.label)
    assert.equals("R1", picked.guid)
  end)

  it("includes content matches (pages) and de-duplicates against title matches", function()
    local items
    local orig = vim.ui.select
    vim.ui.select = function(its, opts, cb)
      items = { its = its, labels = vim.tbl_map(opts.format_item, its) }
      cb(nil)
    end
    thymer.config.collection = false -- all collections, to exercise merge + dedupe
    require("thymer.search").open({ query = "the", ui = true })
    wait_for(function() return items end)
    vim.ui.select = orig
    thymer.config.collection = "Notes"
    assert.equals(2, #items.its)
    assert.equals("R2", items.its[2].guid)
    assert.equals("Linux  · Notes  — dup of title match", items.labels[1])
    assert.equals("Intro Doc  · Books  — the editor combines power", items.labels[2])
  end)

  it("sends {} (not []) when a tool has no arguments", function()
    sync(client.call, "list_workspaces", {})
    local last = calls()[#calls()]
    assert.equals("table", type(last.args))
    assert.is_nil(next(last.args))
  end)

  it("limits search results to the configured collection", function()
    local items
    local orig = vim.ui.select
    vim.ui.select = function(its, _, cb) items = its; cb(nil) end
    require("thymer.search").open({ query = "the", ui = true }) -- default collection = Notes
    wait_for(function() return items end)
    vim.ui.select = orig
    assert.equals(1, #items)
    assert.equals("Linux", items[1].name) -- "Intro Doc" lives in Books and is filtered out
  end)

  it("opens a note as an editable markdown buffer with resolved wiki-links", function()
    require("thymer.note").clear_cache()
    require("thymer.note").open({ guid = "R1", name = "Linux" })
    wait_for(function() return vim.fn.bufnr("thymer://R1") ~= -1 end)
    local buf = vim.fn.bufnr("thymer://R1")
    wait_for(function() return #vim.api.nvim_buf_get_lines(buf, 0, -1, false) > 1 end)
    assert.same({ "# Linux", "", "## Arch", "- see [[Intro Doc]]", "- [x] ship it", "- [/] started one", "- b", "  - b1" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    assert.equals("markdown", vim.bo[buf].filetype)
    assert.equals("acwrite", vim.bo[buf].buftype) -- :w goes to Thymer, never to disk
    assert.is_true(vim.bo[buf].modifiable)
    assert.is_false(vim.bo[buf].modified)
    assert.equals("R1", vim.b[buf].thymer_guid)
    assert.equals(buf, vim.api.nvim_get_current_buf())
  end)

  it("reopening a note refreshes the same buffer instead of making another", function()
    local before = vim.fn.bufnr("thymer://R1")
    require("thymer.note").open({ guid = "R1", name = "Linux" })
    vim.wait(400)
    assert.equals(before, vim.fn.bufnr("thymer://R1"))
  end)

  it("caches collection names instead of asking on every search", function()
    local search = require("thymer.search")
    search.clear_cache()
    local function count_tool(name)
      local n = 0
      for _, c in ipairs(calls()) do if c.tool == name then n = n + 1 end end
      return n
    end
    local before = count_tool("list_collections")
    for _ = 1, 3 do sync(search.fetch, "the") end
    assert.equals(1, count_tool("list_collections") - before)
  end)

  it("an empty query does nothing", function()
    local called = false
    local orig = vim.ui.select
    vim.ui.select = function() called = true end
    require("thymer.search").open({ query = "", ui = true }) -- empty query: nothing happens
    vim.wait(200)
    vim.ui.select = orig
    assert.is_false(called)
  end)

  it(":ThymerNew creates the record in the chosen collection", function()
    local created
    thymer.config.on_created = function(r) created = r end
    require("thymer.new").create({ title = "  My note  ", collection = "books" })
    wait_for(function() return created end)
    assert.equals("My note", created.name)
    assert.equals("Books", created.collection)
    assert.equals("NEW1", created.guid)
    local last = calls()[#calls()]
    assert.equals("create_record", last.tool)
    assert.equals("C2", last.args.collection)
    assert.equals("My note", last.args.title)
    thymer.config.on_created = nil
  end)

  it(":ThymerNew defaults to the Notes collection without asking", function()
    local asked = false
    local orig = vim.ui.select
    vim.ui.select = function() asked = true end
    local created
    thymer.config.on_created = function(r) created = r end
    require("thymer.new").create({ title = "Default target" })
    wait_for(function() return created end)
    vim.ui.select = orig
    thymer.config.on_created = nil
    assert.is_false(asked)
    assert.equals("Notes", created.collection)
    assert.equals("C1", calls()[#calls()].args.collection)
  end)

  it(":ThymerNew never offers Journal when asking for a collection", function()
    thymer.config.collection = false
    local offered
    local orig = vim.ui.select
    vim.ui.select = function(items, _, cb) offered = vim.tbl_map(function(c) return c.name end, items); cb(nil) end
    require("thymer.new").create({ title = "x" })
    wait_for(function() return offered end)
    vim.ui.select = orig
    thymer.config.collection = "Notes"
    assert.same({ "Notes", "Books" }, offered)
  end)

  it(":ThymerNew rejects an unknown collection without creating anything", function()
    local before = #calls()
    require("thymer.new").create({ title = "x", collection = "nope" })
    vim.wait(400)
    local created = 0
    for i = before + 1, #calls() do
      if calls()[i].tool == "create_record" then created = created + 1 end
    end
    assert.equals(0, created)
  end)
end)
