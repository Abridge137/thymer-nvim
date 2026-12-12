local render = require("thymer.render")

local function item(guid, type_, text, o)
  o = o or {}
  return {
    guid = guid, type = type_, text = text or "", parent_guid = o.parent or "REC",
    children = o.kids or {}, meta_properties = o.meta or {}, done = o.done or false,
    segments = o.segs or ((text and text ~= "") and { { type = "text", text = text } } or {}),
  }
end

describe("thymer.render", function()
  it("rebuilds nesting from children, ignoring flat-list order", function()
    local lines = render.render({
      item("l1", "ulist", "child", { parent = "h" }),
      item("h", "heading", "Title", { meta = { hsize = 2 }, kids = { "l1" } }),
    })
    assert.same({ "## Title", "- child" }, lines)
  end)

  it("indents children of list items and numbers consecutive olist siblings", function()
    local lines = render.render({
      item("a", "olist", "one", { kids = { "a1" } }),
      item("a1", "ulist", "nested", { parent = "a" }),
      item("b", "olist", "two"),
      item("t", "text", "break"),
      item("c", "olist", "again"),
    })
    assert.same({ "1. one", "   - nested", "2. two", "break", "1. again" }, lines)
  end)

  it("renders tasks with their done state", function()
    local lines = render.render({ item("a", "task", "open"), item("b", "task", "closed", { done = true }) })
    assert.same({ "- [ ] open", "- [x] closed" }, lines)
  end)

  it("keeps bold/italic markers tight around the words, spaces outside", function()
    local lines = render.render({
      item("a", "olist", "", { segs = { { type = "bold", text = "Antes de escribir " }, { type = "code", text = "g" }, { type = "text", text = ", ok" } } }),
    })
    assert.same({ "1. **Antes de escribir** `g`, ok" }, lines)
  end)

  it("renders code blocks from their children, with language", function()
    local lines = render.render({
      item("b", "block", "", { meta = { language = "bash" }, kids = { "c1", "c2" } }),
      item("c1", "text", "mise use python@3.12", { parent = "b" }),
      item("c2", "text", "mise install", { parent = "b" }),
    })
    assert.same({ "```bash", "mise use python@3.12", "mise install", "```" }, lines)
  end)

  it("renders links, wiki-links (resolved or raw), datetimes and quotes", function()
    local lines = render.render({
      item("a", "text", "", { segs = {
        { type = "linkobj", text = { link = "https://x.dev", title = "X" } },
        { type = "text", text = " " },
        { type = "ref", text = "G1" },
        { type = "text", text = " " },
        { type = "ref", text = "G2" },
        { type = "text", text = " " },
        { type = "datetime", text = { d = "20261210", formatted = "Thu Dec 10" } },
      } }),
      item("q", "quote", "wise words"),
    }, { names = { G1 = "Neovim" } })
    assert.same({ "[X](https://x.dev) [[Neovim]] [[G2]] Thu Dec 10", "> wise words" }, lines)
  end)

  it("marks things that cannot be shown instead of inventing content", function()
    local lines = render.render({
      item("t", "table", "", { kids = { "r1", "r2" } }),
      item("r1", "table-row", "", { parent = "t" }),
      item("r2", "table-row", "", { parent = "t" }),
      item("i", "image", "", { meta = { filename = "bornfire.png" } }),
      item("f", "artifact", "", { meta = { filename = "cheatsheet.html" } }),
    })
    assert.matches("^%[table: 2 rows", lines[1])
    assert.equals("[image: bornfire.png]", lines[2])
    assert.equals("[artifact: cheatsheet.html]", lines[3])
  end)

  it("walks into unknown container types and keeps blank text items as blank lines", function()
    local lines = render.render({
      item("d", "document", "", { kids = { "x" } }),
      item("x", "text", "inside", { parent = "d" }),
      item("e", "text", ""),
    })
    assert.same({ "", "inside", "" }, lines)
  end)

  it("survives a parent/child cycle and still shows every item once", function()
    local lines = render.render({
      item("a", "text", "first", { parent = "b", kids = { "b" } }),
      item("b", "text", "second", { parent = "a", kids = { "a" } }),
    })
    assert.same({ "first", "second" }, lines)
  end)

  it("renders collection links whose ref text is a table", function()
    local lines = render.render({
      item("a", "text", "", { segs = {
        { type = "ref", text = { title = "Examples", guid = "C1" } },
        { type = "ref", text = { viewId = "V1", guid = "C2" } },
      } }),
    }, { names = { C2 = "Books" } })
    assert.same({ "[[Examples]][[Books]]" }, lines)
    assert.same({ "C1", "C2" }, render.refs({ item("a", "text", "", { segs = { { type = "ref", text = { guid = "C1" } }, { type = "ref", text = { guid = "C2" } } } }) }))
  end)

  it("lists every referenced record once", function()
    local refs = render.refs({
      item("a", "text", "", { segs = { { type = "ref", text = "G1" }, { type = "ref", text = "G1" } } }),
      item("b", "linkbtn", "", { meta = { itemref = "G2" } }),
      item("c", "ref", "", { meta = { itemref = "G1" } }),
    })
    assert.same({ "G1", "G2" }, refs)
  end)

  it("prepends the title when given", function()
    assert.same({ "# My note", "", "hi" }, render.render({ item("a", "text", "hi") }, { title = "My note" }))
  end)
end)
