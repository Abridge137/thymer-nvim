local client = require("thymer.client")
local render = require("thymer.render")

local M = {}

local names = {} -- record guid -> title, shared across opens
local MAX_REFS = 30

local function title_of(props)
  local t = type(props) == "table" and props.properties and props.properties.Title
  local v = t and t.value
  return type(v) == "table" and type(v[2]) == "string" and v[2] or nil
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

local function show(record, lines)
  local bufname = "thymer://" .. record.guid
  local buf = vim.fn.bufnr(bufname)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(true, true)
    vim.api.nvim_buf_set_name(buf, bufname)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].swapfile = false
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].filetype = "markdown"
    vim.b[buf].thymer_guid = record.guid
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false -- read-only: write-back is not implemented
  vim.bo[buf].modified = false
  vim.api.nvim_set_current_buf(buf)
  return buf
end

--- Open a record in a read-only markdown buffer.
--- @param record { guid: string, name?: string }
function M.open(record)
  client.wcall("get_line_items", { record = record.guid }, function(err, data)
    if err then
      return vim.notify("Thymer: could not read note: " .. err, vim.log.levels.ERROR)
    end
    local items = type(data) == "table" and data.items or {}
    local wanted = render.refs(items)
    table.insert(wanted, 1, record.guid)
    resolve(wanted, function()
      local title = names[record.guid] or (type(data) == "table" and data.record_name) or record.name
      local lines = render.render(items, { names = names, title = title })
      show(record, lines)
    end)
  end)
end

--- Forget cached titles (they go stale when notes are renamed).
function M.clear_cache()
  names = {}
end

return M
