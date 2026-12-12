local client = require("thymer.client")

local M = {}

local names_cache -- collection guid -> name; collections rarely change

--- Map collection guid -> name, so results can show where a note lives.
--- Cached: only refetched when a result mentions a collection we do not know.
local function collection_names(known_guids, cb)
  if names_cache then
    local complete = true
    for _, g in ipairs(known_guids) do
      if not names_cache[g] then
        complete = false
        break
      end
    end
    if complete then
      return cb(names_cache)
    end
  end
  client.wcall("list_collections", {}, function(err, data)
    local names = {}
    if not err and type(data) == "table" then
      for _, c in ipairs(data.collections or {}) do
        names[c.guid] = c.name
      end
      names_cache = names
    end
    cb(names) -- names are cosmetic: degrade to empty on error
  end)
end

--- Open the session, resolve the workspace and load collection names in the
--- background, so the first keystroke does not pay for them.
function M.warm()
  client.workspace(function(err)
    if not err then
      collection_names({}, function() end)
    end
  end)
end

function M.clear_cache()
  names_cache = nil
end

--- Merge title matches (matching_records) with content matches (pages) into one
--- de-duplicated list of records. Content matches carry a text snippet.
local function collect(data)
  local out, seen = {}, {}
  local function add(guid, name, collection_guid, snippet, type_)
    if not guid then
      return
    end
    if seen[guid] then
      if snippet and not seen[guid].snippet then
        seen[guid].snippet = snippet
      end
      return
    end
    local item = { guid = guid, name = name or "(untitled)", collection_guid = collection_guid, snippet = snippet, type = type_ }
    seen[guid] = item
    out[#out + 1] = item
  end
  if type(data) ~= "table" then
    return out
  end
  for _, r in ipairs(data.matching_records or {}) do
    add(r.guid, r.name, r.collection_guid, nil, r.type)
  end
  for _, p in ipairs(data.pages or {}) do
    local first = p.items and p.items[1]
    add(p.record_guid, p.record_name, p.collection_guid, first and first.text)
  end
  return out
end

M._collect = collect

--- Query Thymer and return the records to show: title and content matches,
--- merged, limited to config.collection, with their collection name attached.
--- cb(err, items)
function M.fetch(query, cb)
  local config = require("thymer").config
  client.wcall("search", { query = query, limit = config.limit }, function(err, data)
    if err then
      return cb(err)
    end
    local records = collect(data)
    if #records == 0 then
      return cb(nil, {})
    end
    local guids = {}
    for _, r in ipairs(records) do
      guids[#guids + 1] = r.collection_guid
    end
    collection_names(guids, function(names)
      local target = config.collection
      local items = {}
      for _, r in ipairs(records) do
        r.collection = names[r.collection_guid]
        -- Restrict to the configured collection (guid or name); false = everything.
        if not target or r.collection_guid == target or (r.collection and r.collection:lower() == tostring(target):lower()) then
          items[#items + 1] = r
        end
      end
      cb(nil, items)
    end)
  end)
end

local function label(item)
  local text = item.name
  if item.collection then
    text = text .. "  · " .. item.collection
  end
  if item.snippet then
    text = text .. "  — " .. item.snippet:gsub("%s+", " "):sub(1, 60)
  end
  return text
end

--- Live picker (snacks): opens empty and searches Thymer as you type.
local function live_picker(opts, on_select)
  M.warm()
  return Snacks.picker.pick({
    title = "Thymer",
    live = true,
    supports_live = true,
    search = opts.query,
    preview = "none",
    layout = { preset = "select" },
    finder = function(_, ctx)
      return function(cb)
        local query = vim.trim(ctx.filter.search or "")
        if query == "" then
          return
        end
        ctx.async:sleep(require("thymer").config.debounce) -- a newer keystroke aborts this task
        local done, err, found
        M.fetch(query, function(e, items)
          err, found, done = e, items, true
          pcall(function()
            ctx.async:resume()
          end)
        end)
        if not done then
          ctx.async:suspend()
        end
        if err then
          return vim.schedule(function()
            vim.notify("Thymer search failed: " .. err, vim.log.levels.ERROR)
          end)
        end
        for _, item in ipairs(found or {}) do
          cb({ text = label(item), record = item })
        end
      end
    end,
    format = function(item)
      local r = item.record
      local chunks = { { r.name } }
      if r.collection then
        chunks[#chunks + 1] = { "  · " .. r.collection, "Comment" }
      end
      if r.snippet then
        chunks[#chunks + 1] = { "  — " .. r.snippet:gsub("%s+", " "):sub(1, 60), "Comment" }
      end
      return chunks
    end,
    confirm = function(picker, item)
      picker:close()
      if item then
        vim.schedule(function()
          on_select(item.record)
        end)
      end
    end,
  })
end

--- Search records and let the user pick one.
--- With snacks.nvim it opens a live picker (no prompt first); otherwise it asks
--- for the query and uses vim.ui.select.
--- opts.query: initial/explicit query; opts.on_select(record): override the
--- default action; opts.ui = true: force the vim.ui fallback.
function M.open(opts)
  opts = opts or {}
  local config = require("thymer").config
  local on_select = opts.on_select or config.on_select

  if not opts.ui and _G.Snacks and Snacks.picker then
    return live_picker(opts, on_select)
  end

  local function run(query)
    if not query or vim.trim(query) == "" then
      return
    end
    M.fetch(query, function(err, items)
      if err then
        return vim.notify("Thymer search failed: " .. err, vim.log.levels.ERROR)
      end
      if #items == 0 then
        return vim.notify(("Thymer: no notes in %s match '%s'"):format(config.collection or "any collection", query))
      end
      vim.ui.select(items, { prompt = "Thymer", format_item = label }, function(choice)
        if choice then
          on_select(choice)
        end
      end)
    end)
  end

  if opts.query then
    run(opts.query)
  else
    vim.ui.input({ prompt = "Thymer search: " }, run)
  end
end

return M
