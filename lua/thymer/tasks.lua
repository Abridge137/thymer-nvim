--- Task statuses <-> the character inside a markdown checkbox: `- [x] text`.
--- Thymer tasks are not just done/open; this keeps every status visible and editable.
local M = {}

M.char = {
  none = " ", done = "x", started = "/", canceled = "-",
  blocked = "w", important = "!", discuss = "?", starred = "*",
  billable = "$", alert = "a",
}

M.status = {}
for status, ch in pairs(M.char) do
  M.status[ch] = status
end
M.status["X"] = "done"

--- The status of a line item (older data only has the `done` flag).
function M.of_item(it)
  local s = it.taskstatus
  if type(s) == "string" and s ~= "" then
    return s
  end
  return it.done and "done" or "none"
end

return M
