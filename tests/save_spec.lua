local PORT = 18766
local server, backup_dir
local notes = {}

local function curl(path)
  local out = vim.system({ "curl", "-s", "http://127.0.0.1:" .. PORT .. path }, { text = true }):wait().stdout
  return out ~= "" and vim.json.decode(out) or nil
end
local function state() return curl("/state") end
local function calls() return curl("/") end
local function wait_for(cond, ms) assert(vim.wait(ms or 4000, cond, 20), "timed out") end
local function texts()
  return vim.tbl_map(function(i) return i.type .. ":" .. i.text end, state())
end

-- Open the fixture note and return its buffer.
local function open_note()
  curl("/reset")
  require("thymer.note").clear_cache()
  local note = require("thymer.note")
  local before = vim.fn.bufnr("thymer://R1")
  if before ~= -1 then vim.api.nvim_buf_delete(before, { force = true }) end
  note.open({ guid = "R1", name = "Linux" })
  wait_for(function() return vim.fn.bufnr("thymer://R1") ~= -1 and note.state(vim.fn.bufnr("thymer://R1")) end)
  return vim.fn.bufnr("thymer://R1")
end

-- :write and wait for the notification that ends the save.
local function save(buf, bang)
  notes = {}
  vim.api.nvim_set_current_buf(buf)
  vim.cmd(bang and "silent! write!" or "silent! write")
  wait_for(function() return #notes > 0 end)
  return notes[#notes]
end
local function lines(buf) return vim.api.nvim_buf_get_lines(buf, 0, -1, false) end
local function set(buf, fn) local l = lines(buf); fn(l); vim.api.nvim_buf_set_lines(buf, 0, -1, false, l) end
local function line_of(buf, text) for i, l in ipairs(lines(buf)) do if l:find(text, 1, true) then return i end end error("no line: " .. text) end
local function writes()
  local n = 0
  for _, c in ipairs(calls()) do
    if c.tool == "update_line_item" or c.tool == "create_line_item" or c.tool == "trash_line_item" then n = n + 1 end
  end
  return n
end

describe("thymer save", function()
  before_each(function()
    if server then return end
    backup_dir = vim.fn.tempname()
    server = vim.system({ "python3", "-I", "tests/fake_mcp.py", tostring(PORT) })
    vim.wait(500)
    require("thymer").setup({ url = "http://127.0.0.1:" .. PORT .. "/mcp", backup_dir = backup_dir })
    local orig = vim.notify
    vim.notify = function(msg, level) notes[#notes + 1] = { msg = msg, level = level } end
    vim.api.nvim_create_autocmd("VimLeavePre", { callback = function() server:kill(15); vim.notify = orig end })
  end)

  it("sends only the edited line, backs the note up first, and reloads", function()
    local buf = open_note()
    set(buf, function(l) l[line_of(buf, "ship it")] = "- [x] ship it today" end)
    assert.is_true(vim.bo[buf].modified)
    local n = save(buf)
    assert.matches("saved: 1 updated, 0 created, 0 deleted", n.msg)
    local ws = vim.tbl_filter(function(c) return c.tool == "update_line_item" end, calls())
    assert.equals(1, #ws)
    assert.equals("t1", ws[1].args.line_item)
    assert.equals("ship it today", ws[1].args.content)
    assert.is_false(vim.bo[buf].modified)
    assert.equals(1, #vim.fn.glob(backup_dir .. "/R1-*.json", false, true))
    local saved = vim.json.decode(table.concat(vim.fn.readfile(vim.fn.glob(backup_dir .. "/R1-*.json", false, true)[1]), "\n"))
    assert.equals("ship it", saved.items[3].text) -- the backup holds the content from before the save
  end)

  it("creates new lines in the right place", function()
    local buf = open_note()
    local after_see, after_b1 = line_of(buf, "- see") + 1, line_of(buf, "  - b1") + 1
    set(buf, function(l)
      table.insert(l, after_b1, "  - b2") -- sibling of b1 (insert the later line first)
      table.insert(l, after_see, "- brand new")
    end)
    local n = save(buf)
    assert.matches("2 created", n.msg)
    assert.same({ "heading:Arch", "ulist:see ", "ulist:brand new", "task:ship it", "task:started one", "ulist:b", "ulist:b1", "ulist:b2" }, texts())
  end)

  it("deletes leaf lines, children before their parent", function()
    local buf = open_note()
    set(buf, function(l)
      table.remove(l, line_of(buf, "  - b1"))
      table.remove(l, line_of(buf, "- b"))
    end)
    local n = save(buf)
    assert.matches("2 deleted", n.msg)
    local order = vim.tbl_filter(function(c) return c.tool == "trash_line_item" end, calls())
    assert.same({ "b1", "b" }, { order[1].args.line_item, order[2].args.line_item })
    assert.same({ "heading:Arch", "ulist:see ", "task:ship it", "task:started one" }, texts())
  end)

  it("refuses unsupported edits and writes nothing", function()
    local buf = open_note()
    local before = writes()
    set(buf, function(l) l[1] = "# Renamed title" end) -- renaming the note is not supported
    local n = save(buf)
    assert.equals(vim.log.levels.ERROR, n.level)
    assert.matches("nothing was written", n.msg)
    assert.matches("title line is read.only", n.msg)
    assert.equals(before, writes())
    assert.is_true(vim.bo[buf].modified) -- your edit is still there
  end)

  it("changes task statuses and creates tasks with a status", function()
    local buf = open_note()
    set(buf, function(l)
      l[line_of(buf, "started one")] = "- [x] started one" -- started -> done
      l[line_of(buf, "ship it")] = "- [ ] ship it" -- done -> reopened
      table.insert(l, #l + 1, "- [!] brand new urgent")
    end)
    local n = save(buf)
    assert.matches("1 created, 0 deleted, 3 task status", n.msg)
    local by = {}
    for _, i in ipairs(state()) do by[i.text] = i end
    assert.equals("done", by["started one"].taskstatus)
    assert.equals("none", by["ship it"].taskstatus)
    assert.equals("important", by["brand new urgent"].taskstatus)
    assert.equals("task", by["brand new urgent"].type)
    local st = vim.tbl_filter(function(c) return c.tool == "set_task_status" end, calls())
    assert.equals(3, #st)
    assert.is_truthy(line_of(buf, "- [!] brand new urgent")) -- the reloaded buffer shows the new status
  end)

  it("refuses to overwrite edits made in Thymer meanwhile, unless forced with :w!", function()
    local buf = open_note()
    set(buf, function(l) l[line_of(buf, "- b")] = "- b renamed" end)
    curl("/touch")
    local n = save(buf)
    assert.matches("changed in Thymer", n.msg)
    assert.equals(0, writes())
    local forced = save(buf, true)
    assert.matches("saved: 1 updated", forced.msg)
  end)

  it("resolves [[Title]] links to guids before sending", function()
    local buf = open_note()
    set(buf, function(l) l[line_of(buf, "- b")] = "- b links to [[Neovim]]" end)
    save(buf)
    local up = vim.tbl_filter(function(c) return c.tool == "update_line_item" end, calls())
    assert.equals("b links to [[R3]]", up[1].args.content)
  end)

  it("refuses links to notes that do not exist", function()
    local buf = open_note()
    set(buf, function(l) l[line_of(buf, "- b")] = "- b links to [[Nope Nope]]" end)
    local n = save(buf)
    assert.matches("unknown link %[%[Nope Nope%]%]", n.msg)
    assert.equals(0, writes())
  end)

  it("says so when there is nothing to save", function()
    local buf = open_note()
    local n = save(buf)
    assert.matches("no changes", n.msg)
    assert.equals(0, writes())
  end)

  it("discards edits and reloads with :ThymerReload", function()
    local buf = open_note()
    set(buf, function(l) l[line_of(buf, "- b")] = "- scribble" end)
    vim.api.nvim_set_current_buf(buf)
    vim.cmd("runtime plugin/thymer.lua")
    vim.cmd("ThymerReload")
    wait_for(function() return not vim.bo[buf].modified end)
    assert.is_truthy(line_of(buf, "- b"))
    assert.is_false(vim.bo[buf].modified)
  end)
end)
