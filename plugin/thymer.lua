if vim.g.loaded_thymer then
  return
end
vim.g.loaded_thymer = true

vim.api.nvim_create_user_command("ThymerSearch", function(cmd)
  require("thymer").search({ query = cmd.args ~= "" and cmd.args or nil })
end, { nargs = "*", desc = "Search Thymer notes" })

vim.api.nvim_create_user_command("ThymerNew", function(cmd)
  require("thymer").new({ title = cmd.args ~= "" and cmd.args or nil })
end, { nargs = "*", desc = "Create a Thymer note" })

vim.api.nvim_create_user_command("ThymerReload", function()
  local buf = vim.api.nvim_get_current_buf()
  if not require("thymer.note").state(buf) then
    return vim.notify("Thymer: this is not a Thymer note buffer", vim.log.levels.WARN)
  end
  require("thymer.note").reload(buf)
end, { desc = "Discard edits and reload the note from Thymer" })
