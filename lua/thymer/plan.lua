--- Turn the difference between the rendered buffer and the edited buffer into
--- a list of Thymer operations. Pure: no I/O, so it is easy to test.
---
--- Only lines that changed produce operations; untouched content is never
--- rewritten. Anything that cannot be written back faithfully is reported as an
--- error and the whole save is refused before anything is sent.
local M = {}

local tasks = require("thymer.tasks")

local LIST = { ulist = true, olist = true, task = true }

--- Parse one buffer line into { type, content, indent, size?, done? }.
function M.parse(line)
  local indent = #line:match("^%s*")
  local body = line:gsub("^%s+", "")
  local hashes, rest = body:match("^(#+)%s+(.*)$")
  if hashes and #hashes <= 6 then
    return { type = "heading", size = #hashes, content = rest, indent = indent }
  end
  if body:match("^```") then
    return { type = "fence", content = body, indent = indent }
  end
  local box, text = body:match("^[-*+]%s+%[(.)%]%s+(.*)$")
  if not box then
    box = body:match("^[-*+]%s+%[(.)%]$")
    text = box and ""
  end
  if box and tasks.status[box] then
    return { type = "task", content = text, indent = indent, status = tasks.status[box] }
  end
  local item = body:match("^[-*+]%s+(.*)$") or (body:match("^[-*+]$") and "")
  if item then
    return { type = "ulist", content = item, indent = indent }
  end
  local num = body:match("^%d+[.)]%s+(.*)$")
  if num then
    return { type = "olist", content = num, indent = indent }
  end
  local quote = body:match("^>%s?(.*)$")
  if quote then
    return { type = "quote", content = quote, indent = indent }
  end
  return { type = "text", content = body, indent = indent }
end

--- Line-level alignment between two line lists.
--- @return table pa orig index -> new index (nil if deleted)
--- @return table pb new index -> orig index (nil if inserted)
--- @return table modified new index -> true when paired through a changed hunk
local function align(a, b)
  local hunks = vim.diff(table.concat(a, "\n") .. "\n", table.concat(b, "\n") .. "\n", { result_type = "indices", algorithm = "myers" })
  local pa, pb, modified = {}, {}, {}
  local ia, ib = 1, 1
  local function pair(i, j, mod)
    pa[i], pb[j] = j, i
    modified[j] = mod or nil
  end
  for _, h in ipairs(hunks) do
    local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
    local a_start = ca == 0 and sa + 1 or sa
    local b_start = cb == 0 and sb + 1 or sb
    while ia < a_start do
      pair(ia, ib)
      ia, ib = ia + 1, ib + 1
    end
    for k = 0, math.min(ca, cb) - 1 do
      pair(a_start + k, b_start + k, true)
    end
    ia, ib = a_start + ca, b_start + cb
  end
  while ia <= #a do
    pair(ia, ib)
    ia, ib = ia + 1, ib + 1
  end
  return pa, pb, modified
end

--- @param st { lines: string[], map: table, items: table[], record: string }
--- @param new_lines string[]
--- @return { ops: table[], errors: string[], links: string[] }
function M.plan(st, new_lines)
  local orig, map = st.lines, st.map
  local by = {}
  for _, it in ipairs(st.items) do
    by[it.guid] = it
  end
  local pa, pb, modified = align(orig, new_lines)
  local errors, updates, creates, deletes, statuses = {}, {}, {}, {}, {}
  local function err(fmt, ...)
    errors[#errors + 1] = fmt:format(...)
  end
  local function short(s)
    s = s:gsub("%s+", " ")
    return #s > 40 and (s:sub(1, 40) .. "…") or s
  end

  -- indentation of each item's first rendered line, for placing new lines
  local item_indent = {}
  for i, info in pairs(map) do
    if info.guid and not item_indent[info.guid] then
      item_indent[info.guid] = info.indent
    end
  end

  -- A hunk pairs lines positionally, but a replaced line that also changed its
  -- indentation is really "delete this, add that". Only when the text is the
  -- same and just the indentation moved is it an (unsupported) move.
  for j = 1, #new_lines do
    local i = pb[j]
    local info = i and modified[j] and map[i]
    if info and info.editable then
      local was, now = M.parse(orig[i]), M.parse(new_lines[j])
      if was.indent ~= now.indent and (was.content ~= now.content or was.type ~= now.type) then
        pa[i], pb[j], modified[j] = nil, nil, nil
      end
    end
  end

  -- 1) modifications -------------------------------------------------------
  local inserted = {} -- new line index -> true
  for j, line in ipairs(new_lines) do
    local i = pb[j]
    if not i then
      inserted[j] = true
    elseif modified[j] then
      local info = map[i]
      if info == nil then
        inserted[j] = true -- synthetic spacing line that now has content
      elseif info.title then
        err("line %d: the title line is read-only", j)
      elseif not info.editable then
        err("line %d: '%s' cannot be edited from the buffer%s", j, short(orig[i]), info.lossy and " (it holds icons, mentions, dates or line breaks that markdown would lose)" or " (read-only item)")
      else
        local was, now = M.parse(orig[i]), M.parse(line)
        if now.type == "fence" then
          err("line %d: code blocks cannot be created from the buffer", j)
        elseif was.indent ~= now.indent then
          err("line %d: moving items by changing indentation is not supported yet", j)
        else
          if was.type ~= now.type or was.content ~= now.content or was.size ~= now.size then
            updates[#updates + 1] = {
              op = "update", guid = info.guid, content = now.content,
              type = was.type ~= now.type and now.type or nil,
              heading_size = now.type == "heading" and now.size or nil,
              line = j,
            }
          end
          -- status of a task (or of a line that just became one)
          local before = was.type == "task" and was.status or "none"
          if now.type == "task" and now.status ~= before then
            statuses[#statuses + 1] = { op = "status", guid = info.guid, status = now.status, line = j }
          end
        end
      end
    end
  end

  -- 2) deletions -----------------------------------------------------------
  local doomed, emitted = {}, {}
  for i = 1, #orig do
    if not pa[i] then
      local info = map[i]
      if info and info.title then
        err("the title line cannot be deleted")
      elseif info and not info.editable then
        err("'%s' cannot be deleted from the buffer (read-only item)", short(orig[i]))
      elseif info then
        doomed[info.guid] = true
      end
    end
  end
  for i = #orig, 1, -1 do
    local info = map[i]
    if info and info.guid and doomed[info.guid] and not pa[i] then
      local it = by[info.guid]
      for _, c in ipairs(it and it.children or {}) do
        if by[c] and not doomed[c] then
          err("'%s' has children that are not deleted; delete them too", short(orig[i]))
          break
        end
      end
      if not emitted[info.guid] then -- an item spans several lines (fences): one delete op
        emitted[info.guid] = true
        deletes[#deletes + 1] = { op = "delete", guid = info.guid }
      end
    end
  end

  -- 3) insertions ----------------------------------------------------------
  local nodes = {}
  local function node_of(guid)
    if not nodes[guid] then
      local it = by[guid]
      nodes[guid] = {
        key = guid, type = it and it.type or "text",
        parent = it and it.parent_guid ~= st.record and by[it.parent_guid] and it.parent_guid or nil,
        indent = item_indent[guid] or 0,
      }
    end
    return nodes[guid]
  end
  local last -- node of the nearest previous line that has an item
  local n_new = 0
  for j, line in ipairs(new_lines) do
    if inserted[j] then
      local now = M.parse(line)
      local prev_i, next_i = pb[j - 1], pb[j + 1]
      local pinfo, ninfo = prev_i and map[prev_i], next_i and map[next_i]
      if line:match("^%s*$") and false then
        -- (blank insertions are real empty text items; handled like any text)
      end
      if now.type == "fence" then
        err("line %d: code blocks cannot be created from the buffer", j)
      elseif pinfo and ninfo and pinfo.guid and pinfo.guid == ninfo.guid and not pinfo.editable then
        err("line %d: cannot insert inside a read-only item (code block, banner, table…)", j)
      else
        local place = {}
        if now.type == "heading" then
          if last then
            local a = last
            while a.parent do
              a = node_of(a.parent)
            end
            place = { after = a.key }
          end
        elseif last == nil then
          place = {}
        elseif last.type == "heading" or (LIST[last.type] and now.indent > last.indent) then
          place = { parent = last.key }
        else
          local a = last
          while a.parent and LIST[node_of(a.parent).type] and a.indent > now.indent do
            a = node_of(a.parent)
          end
          place = { after = a.key, parent = a.parent }
        end
        n_new = n_new + 1
        local key = "new:" .. n_new
        creates[#creates + 1] = {
          op = "create", key = key, type = now.type, content = now.content,
          heading_size = now.type == "heading" and now.size or nil,
          parent = place.parent, after = place.after, line = j,
        }
        if now.type == "task" and now.status ~= "none" then
          statuses[#statuses + 1] = { op = "status", guid = key, status = now.status, line = j }
        end
        nodes[key] = { key = key, type = now.type, parent = place.parent, indent = now.indent }
        last = nodes[key]
      end
    else
      local info = map[pb[j]]
      if info and info.guid then
        last = node_of(info.guid)
      end
    end
  end

  local ops = {}
  vim.list_extend(ops, updates)
  vim.list_extend(ops, creates)
  vim.list_extend(ops, statuses)
  vim.list_extend(ops, deletes)

  -- wiki-links used by changed or new content, to be resolved before writing
  local links, seen = {}, {}
  for _, op in ipairs(ops) do
    for name in (op.content or ""):gmatch("%[%[(.-)%]%]") do
      if not seen[name] then
        seen[name] = true
        links[#links + 1] = name
      end
    end
  end
  return { ops = ops, errors = errors, links = links }
end

return M
