local render = require("thymer.render")
local plan = require("thymer.plan")

local function item(guid, type_, text, o)
  o = o or {}
  return {
    guid = guid, type = type_, text = text or "", parent_guid = o.parent or "REC",
    children = o.kids or {}, meta_properties = o.meta or {}, done = o.done or false,
    segments = o.segs or ((text and text ~= "") and { { type = "text", text = text } } or {}),
  }
end

-- H (2)
--   - a
--   - b
--     - b1
--   para
-- 1. one
-- 2. two
local function fixture()
  local items = {
    item("H", "heading", "Intro", { meta = { hsize = 2 }, kids = { "a", "b", "p" } }),
    item("a", "ulist", "a", { parent = "H" }),
    item("b", "ulist", "b", { parent = "H", kids = { "b1" } }),
    item("b1", "ulist", "b1", { parent = "b" }),
    item("p", "text", "para", { parent = "H" }),
    item("o1", "olist", "one"),
    item("o2", "olist", "two"),
    item("t", "task", "todo"),
  }
  local lines, map = render.render_map(items, { title = "Note" })
  return { lines = lines, map = map, items = items, record = "REC" }, lines
end

local function edited(lines, fn)
  local copy = vim.deepcopy(lines)
  fn(copy)
  return copy
end

local function find(lines, text)
  for i, l in ipairs(lines) do
    if l:find(text, 1, true) then return i end
  end
  error("line not found: " .. text)
end

describe("thymer.plan", function()
  it("plans nothing when nothing changed", function()
    local st, lines = fixture()
    local p = plan.plan(st, lines)
    assert.same({}, p.ops)
    assert.same({}, p.errors)
  end)

  it("updates only the line that changed", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) l[find(l, "- a")] = "- a edited **x**" end))
    assert.same({}, p.errors)
    assert.equals(1, #p.ops)
    assert.equals("update", p.ops[1].op)
    assert.equals("a", p.ops[1].guid)
    assert.equals("a edited **x**", p.ops[1].content)
    assert.is_nil(p.ops[1].type)
  end)

  it("keeps the heading level and strips list prefixes from content", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l)
      l[find(l, "## Intro")] = "## Intro v2"
      l[find(l, "1. one")] = "1. uno"
    end))
    assert.same({}, p.errors)
    local by = {}
    for _, op in ipairs(p.ops) do by[op.guid] = op end
    assert.equals("Intro v2", by.H.content)
    assert.equals(2, by.H.heading_size)
    assert.equals("uno", by.o1.content)
  end)

  it("ignores olist renumbering and nothing else", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) l[find(l, "2. two")] = "7. two" end))
    assert.same({}, p.ops)
  end)

  it("changes the item type when the prefix changes", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) l[find(l, "para")] = "- para" end))
    assert.equals("ulist", p.ops[1].type)
    assert.equals("para", p.ops[1].content)
  end)

  it("deletes leaf lines, children before parents", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l)
      table.remove(l, find(l, "- b1"))
      table.remove(l, find(l, "- b"))
    end))
    assert.same({}, p.errors)
    assert.same({ "b1", "b" }, vim.tbl_map(function(o) return o.guid end, p.ops))
  end)

  it("refuses to delete an item and keep its children", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) table.remove(l, find(l, "- b")) end))
    assert.equals(1, #p.errors)
    assert.matches("has children", p.errors[1]) -- any error aborts the whole save
  end)

  it("inserts a sibling after the previous line, same parent", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) table.insert(l, find(l, "- a") + 1, "- a2") end))
    assert.same({}, p.errors)
    assert.equals("create", p.ops[1].op)
    assert.equals("ulist", p.ops[1].type)
    assert.equals("a2", p.ops[1].content)
    assert.equals("a", p.ops[1].after)
    assert.equals("H", p.ops[1].parent)
  end)

  it("makes a deeper-indented new line the first child of the previous list item", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) table.insert(l, find(l, "- a") + 1, "  - a-child") end))
    assert.equals("a", p.ops[1].parent)
    assert.is_nil(p.ops[1].after)
  end)

  it("makes a line right under a heading its first child", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) table.insert(l, find(l, "## Intro") + 1, "fresh") end))
    assert.equals("H", p.ops[1].parent)
    assert.is_nil(p.ops[1].after)
    assert.equals("text", p.ops[1].type)
  end)

  it("treats a replaced line with a different indent as delete plus insert, not a move", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) l[find(l, "- a")] = "  - totally different" end))
    assert.same({}, p.errors)
    local kinds = vim.tbl_map(function(o) return o.op end, p.ops)
    table.sort(kinds)
    assert.same({ "create", "delete" }, kinds)
  end)

  it("climbs back out of a nested list when the new line is less indented", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) table.insert(l, find(l, "b1") + 1, "- after-b") end))
    assert.equals("b", p.ops[1].after) -- sibling of b, placed after its subtree
    assert.equals("H", p.ops[1].parent)
  end)

  it("chains consecutive inserted lines onto each other", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l)
      table.insert(l, find(l, "- a") + 1, "- n1")
      table.insert(l, find(l, "- a") + 2, "- n2")
    end))
    assert.equals("a", p.ops[1].after)
    assert.equals("new:1", p.ops[2].after)
  end)

  it("puts a new heading at the top level after the previous item's root ancestor", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) table.insert(l, find(l, "para") + 1, "## Next") end))
    assert.equals("create", p.ops[1].op)
    assert.equals("heading", p.ops[1].type)
    assert.equals(2, p.ops[1].heading_size)
    assert.equals("H", p.ops[1].after)
    assert.is_nil(p.ops[1].parent)
  end)

  it("rejects what cannot be written back faithfully", function()
    local st, lines = fixture()
    local function errs(fn) return plan.plan(st, edited(lines, fn)).errors end
    assert.matches("title line", errs(function(l) l[1] = "# Renamed" end)[1])
    assert.matches("indentation", errs(function(l) l[find(l, "- a")] = "  - a" end)[1])
    assert.matches("code blocks", errs(function(l) table.insert(l, #l + 1, "```lua") end)[1])
  end)

  it("renders every task status with its own checkbox character", function()
    local items = {}
    local statuses = { "none", "done", "started", "canceled", "blocked", "important", "discuss", "starred", "billable", "alert" }
    for i, st in ipairs(statuses) do
      local t = item("t" .. i, "task", st)
      t.taskstatus = st
      t.done = st == "done"
      items[#items + 1] = t
    end
    assert.same({ "- [ ] none", "- [x] done", "- [/] started", "- [-] canceled", "- [w] blocked", "- [!] important", "- [?] discuss", "- [*] starred", "- [$] billable", "- [a] alert" },
      render.render(items, {}))
  end)

  it("changes a task's status without touching its text", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) l[find(l, "todo")] = "- [x] todo" end))
    assert.same({}, p.errors)
    assert.same({ { op = "status", guid = "t", status = "done", line = find(lines, "todo") } }, p.ops)
  end)

  it("editing a task's text keeps its status (no status op)", function()
    local items = { item("t", "task", "work") }
    items[1].taskstatus = "started"
    local lines, map = render.render_map(items, {})
    assert.equals("- [/] work", lines[1])
    local p = plan.plan({ lines = lines, map = map, items = items, record = "REC" }, { "- [/] work harder" })
    assert.equals(1, #p.ops)
    assert.equals("update", p.ops[1].op)
  end)

  it("creates a new task and then sets its status", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) table.insert(l, #l + 1, "- [!] urgent thing") end))
    assert.same({}, p.errors)
    assert.equals("create", p.ops[1].op)
    assert.equals("task", p.ops[1].type)
    assert.equals("urgent thing", p.ops[1].content)
    assert.same({ op = "status", guid = p.ops[1].key, status = "important", line = p.ops[2].line }, p.ops[2])
  end)

  it("turning a bullet into a checked task changes the type, then sets the status", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) l[find(l, "- a")] = "- [x] a" end))
    assert.same({}, p.errors)
    assert.equals("update", p.ops[1].op)
    assert.equals("task", p.ops[1].type)
    assert.equals("status", p.ops[2].op)
    assert.equals("done", p.ops[2].status)
  end)

  it("allows editing a task that is already completed", function()
    local items = { item("t", "task", "todo", { done = true }) }
    local lines, map = render.render_map(items, {})
    assert.equals("- [x] todo", lines[1])
    local p = plan.plan({ lines = lines, map = map, items = items, record = "REC" }, { "- [x] todo more" })
    assert.same({}, p.errors)
    assert.equals("todo more", p.ops[1].content)
  end)

  it("rejects edits to read-only items and lossy lines", function()
    local items = {
      item("img", "image", "", { meta = { filename = "a.png" } }),
      item("d", "text", "", { segs = { { type = "text", text = "due " }, { type = "datetime", text = { formatted = "Thu Dec 10" } } } }),
    }
    local lines, map = render.render_map(items, {})
    local st = { lines = lines, map = map, items = items, record = "REC" }
    local e1 = plan.plan(st, { "[image: b.png]", lines[2] }).errors
    assert.matches("read.only", e1[1])
    local e2 = plan.plan(st, { lines[1], "due soon" }).errors
    assert.matches("markdown would lose", e2[1])
  end)

  it("treats a synthetic spacing line that gets text as an insertion", function()
    -- a heading after other content gets a blank line before it that Thymer does not have
    local items = { item("t", "text", "intro"), item("h", "heading", "Title", { meta = { hsize = 1 } }) }
    local lines, map = render.render_map(items, {})
    assert.same({ "intro", "", "# Title" }, lines)
    assert.is_nil(map[2])
    local st = { lines = lines, map = map, items = items, record = "REC" }
    local p = plan.plan(st, { "intro", "typed in spacing", "# Title" })
    assert.same({}, p.errors)
    assert.equals(1, #p.ops)
    assert.equals("create", p.ops[1].op)
    assert.equals("t", p.ops[1].after)
    local gone = plan.plan(st, { "intro", "# Title" }) -- deleting the spacing line is a no-op
    assert.same({}, gone.ops)
    assert.same({}, gone.errors)
  end)

  it("collects wiki-link names from changed content for later resolution", function()
    local st, lines = fixture()
    local p = plan.plan(st, edited(lines, function(l) l[find(l, "- a")] = "- see [[Linux]] and [[Neovim]]" end))
    assert.same({ "Linux", "Neovim" }, p.links)
  end)

  it("parses the line shapes it needs", function()
    local P = plan.parse
    assert.same({ type = "task", content = "x", indent = 2, status = "done" }, P("  - [x] x"))
    assert.equals("started", P("- [/] y").status)
    assert.equals("ulist", P("- [y] not a status").type) -- unknown marker: plain bullet text
    assert.equals("ulist", P("- [x](https://a.dev)").type) -- a link, not a checkbox
    assert.equals("olist", P("12. twelve").type)
    assert.equals("quote", P("> q").type)
    assert.equals("text", P("plain").type)
    assert.equals(3, P("### h").size)
  end)
end)
