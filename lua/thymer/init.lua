local M = {}

M.config = {
  url = "http://127.0.0.1:13100/mcp",
  workspace = nil, -- GUID; nil = the focused workspace
  limit = 50,
  debounce = 100, -- ms to wait after the last keystroke before searching
  --- Collection (name or GUID) where :ThymerNew creates notes. Set to false to
  --- be asked each time (Journal is never offered: its entries are per-date).
  collection = "Notes",
  --- Called with the record the user picked in :ThymerSearch.
  --- Default: open it in a read-only markdown buffer.
  on_select = function(record)
    require("thymer.note").open(record)
  end,
  --- Called with the record after :ThymerNew creates it. Default: open it.
  on_created = function(record)
    if record.guid then
      require("thymer.note").open(record)
    end
  end,
  --- Where pre-save backups of a note go. Default: stdpath("state")/thymer/backups
  backup_dir = nil,
}

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  local client = require("thymer.client")
  client.config.url = M.config.url
  client.config.workspace = M.config.workspace
  client.reset()
  require("thymer.search").clear_cache()
end

function M.search(opts)
  require("thymer.search").open(opts)
end

function M.new(opts)
  require("thymer.new").create(opts)
end

return M
