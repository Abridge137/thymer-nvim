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
