local client = require("thymer.client")
local render = require("thymer.render")

local M = {}

local names = {} -- record guid -> title, shared across opens
local states = {} -- bufnr -> state of the note shown there
local MAX_REFS = 30

local function title_of(props)
  local t = type(props) == "table" and props.properties and props.properties.Title
  local v = t and t.value
  return type(v) == "table" and type(v[2]) == "string" and v[2] or nil
end

--- A fingerprint of a note's content, to notice edits made in Thymer meanwhile.
function M.signature(items)
  local parts = {}
  for _, it in ipairs(items) do
    parts[#parts + 1] = table.concat({ it.guid, it.type, it.text or "", it.done and "1" or "0", #(it.children or {}) }, "\31")
  end
  return table.concat(parts, "\30")
end

--- Resolve titles for guids we have not seen yet. cb() runs when all are done.
local function resolve(guids, cb)
  local todo = {}
  for _, g in ipairs(guids) do
    if not names[g] and #todo < MAX_REFS then
      todo[#todo + 1] = g
    end
  end
  local pending = #todo
  if pending == 0 then
    return cb()
  end
  for _, g in ipairs(todo) do
    client.wcall("get_record_properties", { record = g }, function(_, props)
      names[g] = title_of(props) -- a failed lookup just leaves the raw guid
      pending = pending - 1
      if pending == 0 then
        cb()
      end
    end)
  end
end

--- Fetch a note and render it. cb(err, state)
function M.load(record, cb)
  client.wcall("get_line_items", { record = record.guid }, function(err, data)
    if err then
      return cb(err)
    end
    local items = type(data) == "table" and data.items or {}
    local wanted = render.refs(items)
    table.insert(wanted, 1, record.guid)
    resolve(wanted, function()
      local title = names[record.guid] or (type(data) == "table" and data.record_name) or record.name
      local lines, map = render.render_map(items, { names = names, title = title })
      cb(nil, { record = record.guid, name = title, items = items, lines = lines, map = map, names = names, sig = M.signature(items) })
    end)
  end)
end

function M.state(buf)
  return states[buf]
end

local function set_lines(buf, lines)
  local ul = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1 -- do not let `u` travel back to a previous server state
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  vim.bo[buf].undolevels = ul
end

local function show(st)
  local bufname = "thymer://" .. st.record
  local buf = vim.fn.bufnr(bufname)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buf, bufname)
    vim.bo[buf].buftype = "acwrite" -- :w is handled by us, never written to disk
    vim.bo[buf].swapfile = false
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].filetype = "markdown"
    vim.b[buf].thymer_guid = st.record
    vim.api.nvim_create_autocmd("BufWriteCmd", {
      buffer = buf,
      callback = function()
        require("thymer.sync").save(buf, vim.v.cmdbang == 1)
      end,
    })
    vim.api.nvim_create_autocmd("BufWipeout", {
      buffer = buf,
      callback = function()
        states[buf] = nil
      end,
    })
  end
  states[buf] = st
  set_lines(buf, st.lines)
  vim.api.nvim_set_current_buf(buf)
  return buf
end

--- Open a record in a markdown buffer. `:w` writes your edits back to Thymer.
--- @param record { guid: string, name?: string }
function M.open(record)
  local existing = vim.fn.bufnr("thymer://" .. record.guid)
  if existing ~= -1 and vim.bo[existing].modified then
    vim.api.nvim_set_current_buf(existing)
    return vim.notify("Thymer: kept your unsaved edits. :w saves, :ThymerReload discards them.", vim.log.levels.WARN)
  end
  M.load(record, function(err, st)
    if err then
      return vim.notify("Thymer: could not read note: " .. err, vim.log.levels.ERROR)
    end
    show(st)
  end)
end

--- Re-read the note from Thymer into an existing buffer, discarding edits.
--- cb(err) runs afterwards.
function M.reload(buf, cb)
  local old = states[buf]
  if not old then
    return cb and cb("not a Thymer buffer")
  end
  M.load({ guid = old.record, name = old.name }, function(err, st)
    if err then
      return cb and cb(err) or vim.notify("Thymer: reload failed: " .. err, vim.log.levels.ERROR)
    end
    states[buf] = st
    local cursors = {}
    for _, win in ipairs(vim.fn.win_findbuf(buf)) do
      cursors[win] = vim.api.nvim_win_get_cursor(win)
    end
    set_lines(buf, st.lines)
    for win, pos in pairs(cursors) do
      pos[1] = math.min(pos[1], #st.lines)
      pcall(vim.api.nvim_win_set_cursor, win, pos)
    end
    if cb then
      cb(nil)
    end
  end)
end

--- Forget cached titles (they go stale when notes are renamed).
function M.clear_cache()
  names = {}
end

return M
