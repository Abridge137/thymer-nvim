--- Convert Thymer line items into markdown lines.
---
--- get_line_items returns a flat list where nesting lives in each item's
--- `children` (GUIDs, in order) and `parent_guid`. The markdown that Thymer's
--- own get_record returns loses that nesting, so we rebuild the tree here.
local M = {}

local tasks = require("thymer.tasks")

local LIST_INDENT = { ulist = "  ", task = "  ", olist = "   " }

--- Wrap `body` in markdown markers while keeping surrounding spaces outside
--- them (Thymer stores "bold " with its trailing space; `**bold **` is invalid).
local function wrap(text, marker)
  local lead, body, trail = text:match("^(%s*)(.-)(%s*)$")
  if body == "" then
    return text
  end
  return lead .. marker .. body .. marker .. trail
end

local function inline(segments, names)
  local out = {}
  for _, s in ipairs(segments or {}) do
    local t = s.text
    local kind = s.type
    if kind == "bold" then
      out[#out + 1] = wrap(tostring(t), "**")
    elseif kind == "italic" then
      out[#out + 1] = wrap(tostring(t), "*")
    elseif kind == "code" then
      out[#out + 1] = "`" .. tostring(t) .. "`"
    elseif kind == "linkobj" and type(t) == "table" then
      out[#out + 1] = ("[%s](%s)"):format(t.title or t.link or "", t.link or "")
    elseif kind == "ref" then
      -- a record guid, or a table {title=, guid=} / {viewId=, guid=} for collections
      local guid = type(t) == "table" and t.guid or t
      local label = names[guid] or (type(t) == "table" and t.title) or guid
      out[#out + 1] = "[[" .. tostring(label) .. "]]"
    elseif kind == "datetime" and type(t) == "table" then
      out[#out + 1] = t.formatted or ""
    elseif kind == "mention" then
      out[#out + 1] = "@" .. tostring(t)
    elseif kind == "icon" then
      -- decorative icon name (e.g. "ti-layout-columns"): nothing to show
    elseif type(t) == "string" then
      out[#out + 1] = (t:gsub("\r?\n", " "))
    end
  end
  return table.concat(out)
end

local function meta(item)
  local m = item.meta_properties
  return type(m) == "table" and m or {}
end

--- GUIDs of every record referenced by wiki-links, block refs or link buttons.
function M.refs(items)
  local seen, out = {}, {}
  local function add(g)
    if type(g) == "string" and g ~= "" and not seen[g] then
      seen[g] = true
      out[#out + 1] = g
    end
  end
  for _, it in ipairs(items) do
    for _, s in ipairs(it.segments or {}) do
      if s.type == "ref" then
        add(type(s.text) == "table" and s.text.guid or s.text)
      end
    end
    if it.type == "ref" or it.type == "linkbtn" then
      add(meta(it).itemref)
    end
  end
  return out
end

local EDITABLE = { text = true, heading = true, ulist = true, olist = true, task = true, quote = true }

--- True when re-writing the item from markdown would lose information
--- (icons, mentions, dates, multi-line text, links to collection views).
local function lossy(it)
  for _, s in ipairs(it.segments or {}) do
    local k, t = s.type, s.text
    if k == "icon" or k == "mention" or k == "datetime" then
      return true
    end
    if k == "ref" and type(t) == "table" and t.viewId then
      return true
    end
    if type(t) == "string" and t:find("\n", 1, true) then
      return true
    end
  end
  return false
end

--- Render and also return, per output line, what it came from.
--- map[i] is nil for synthetic lines (spacing), otherwise
--- { guid, type, editable, lossy, indent, title? }.
--- @param items table[] flat line items of one record
--- @param opts? { names?: table<string,string>, title?: string }
--- @return string[] lines, table map
function M.render_map(items, opts)
  opts = opts or {}
  local names = opts.names or {}
  local by, children_of = {}, {}
  for _, it in ipairs(items) do
    by[it.guid] = it
  end
  local roots = {}
  for _, it in ipairs(items) do
    if not by[it.parent_guid] then
      roots[#roots + 1] = it
    end
    local kids = {}
    for _, g in ipairs(it.children or {}) do
      if by[g] then
        kids[#kids + 1] = by[g]
      end
    end
    children_of[it.guid] = kids
  end

  local out, map = {}, {}
  local visited = {}
  --- `editable` marks lines the buffer may modify; others are shown read-only.
  local function push(line, it, editable)
    out[#out + 1] = line
    if it then
      map[#out] = {
        guid = it.guid,
        type = it.type,
        editable = editable and not lossy(it) or false,
        lossy = lossy(it),
        indent = #(line:match("^%s*")),
      }
    end
  end
  local function blank_before()
    if #out > 0 and out[#out] ~= "" then
      push("")
    end
  end
  local walk

  local function walk_list(list, indent)
    local n = 0
    for _, it in ipairs(list) do
      n = it.type == "olist" and n + 1 or 0
      walk(it, indent, n)
    end
  end

  walk = function(it, indent, n)
    if visited[it.guid] then
      return -- malformed data can contain cycles (A -> B -> A); never loop
    end
    visited[it.guid] = true
    local t = it.type
    local text = inline(it.segments, names)
    local kids = children_of[it.guid] or {}
    local child_indent = indent

    if t == "heading" then
      local level = math.min(math.max(tonumber(meta(it).hsize) or 1, 1), 6)
      blank_before()
      push(("#"):rep(level) .. " " .. text, it, true)
    elseif t == "ulist" then
      push(indent .. "- " .. text, it, true)
    elseif t == "olist" then
      push(("%s%d. %s"):format(indent, n, text), it, true)
    elseif t == "task" then
      push(("%s- [%s] %s"):format(indent, tasks.char[tasks.of_item(it)] or " ", text), it, true)
    elseif t == "quote" then
      push(indent .. "> " .. text, it, true)
    elseif t == "block" or t == "ascii-banner" then
      local lines = {}
      if t == "block" then
        for _, k in ipairs(kids) do
          visited[k.guid] = true -- consumed as code lines, not an orphan
          vim.list_extend(lines, vim.split(k.text or "", "\n", { plain = true }))
        end
        kids = {}
      else
        lines = vim.split(it.text or "", "\n", { plain = true })
      end
      push(indent .. "```" .. (t == "block" and meta(it).language or ""), it, false)
      for _, l in ipairs(lines) do
        push(indent .. l, it, false)
      end
      push(indent .. "```", it, false)
    elseif t == "image" then
      push(("%s[image: %s]"):format(indent, meta(it).filename or "unnamed"), it, false)
    elseif t == "artifact" then
      push(("%s[artifact: %s]"):format(indent, meta(it).filename or "unnamed"), it, false)
    elseif t == "ref" or t == "linkbtn" then
      local g = meta(it).itemref
      push(indent .. "[[" .. (names[g] or g or "?") .. "]]", it, false)
    elseif t == "query" then
      push(indent .. "> query: " .. (meta(it).filter_expr or ""), it, false)
    elseif t == "table" then
      -- Thymer does not expose table cell contents through the API.
      push(("%s[table: %d rows — cell contents are not available through the Thymer API]"):format(indent, #kids), it, false)
      for _, k in ipairs(kids) do
        visited[k.guid] = true
      end
      kids = {}
    elseif t == "table-row" then
      return
    else
      -- text, document and any container type we do not know: show its text
      -- (blank lines are real empty text items) and keep walking its children.
      push(text ~= "" and (indent .. text) or "", it, t == "text")
    end

    if LIST_INDENT[t] then
      child_indent = indent .. LIST_INDENT[t]
    end
    walk_list(kids, child_indent)
  end

  if opts.title then
    push("# " .. opts.title)
    push("")
    map[1] = { title = true, editable = false }
    map[2] = { title = true, editable = false }
  end
  walk_list(roots, "")
  -- Items no root reaches (e.g. a parent/child cycle) are shown, not dropped.
  local orphans = {}
  for _, it in ipairs(items) do
    if not visited[it.guid] and it.type ~= "table-row" then
      orphans[#orphans + 1] = it
    end
  end
  walk_list(orphans, "")
  return out, map
end

--- @return string[] lines
function M.render(items, opts)
  return (M.render_map(items, opts))
end

return M
