local client = require("thymer.client")

local M = {}

local function create(title, collection)
  client.wcall("create_record", { collection = collection.guid, title = title }, function(err, data)
    if err then
      return vim.notify("Thymer: could not create note: " .. err, vim.log.levels.ERROR)
    end
    local guid = type(data) == "table" and (data.guid or data.record_guid) or nil
    local record = { guid = guid, name = title, collection = collection.name, collection_guid = collection.guid }
    vim.notify(("Thymer: created '%s' in %s"):format(title, collection.name))
    local on_created = require("thymer").config.on_created
    if on_created then
      on_created(record)
    end
  end)
end

--- Create a note: ask for a title (unless given), then pick a collection.
--- opts.title, opts.collection (name or guid) skip the corresponding prompt.
--- Without opts.collection it uses config.collection ("Notes" by default).
function M.create(opts)
  opts = opts or {}
  local target = opts.collection
  if target == nil then
    target = require("thymer").config.collection
  end

  local function with_collection(title)
    client.wcall("list_collections", {}, function(err, data)
      if err then
        return vim.notify("Thymer: could not list collections: " .. err, vim.log.levels.ERROR)
      end
      local cols = type(data) == "table" and data.collections or {}
      if target then
        for _, c in ipairs(cols) do
          if c.guid == target or c.name:lower() == target:lower() then
            return create(title, c)
          end
        end
        return vim.notify("Thymer: unknown collection '" .. target .. "'", vim.log.levels.ERROR)
      end
      cols = vim.tbl_filter(function(c)
        return c.name ~= "Journal"
      end, cols)
      vim.ui.select(cols, { prompt = "Collection", format_item = function(c) return c.name end }, function(c)
        if c then
          create(title, c)
        end
      end)
    end)
  end

  if opts.title and vim.trim(opts.title) ~= "" then
    with_collection(vim.trim(opts.title))
  else
    vim.ui.input({ prompt = "New Thymer note: " }, function(title)
      if title and vim.trim(title) ~= "" then
        with_collection(vim.trim(title))
      end
    end)
  end
end

return M
