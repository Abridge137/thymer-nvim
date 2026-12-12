--- Minimal MCP-over-HTTP client for the Thymer desktop app.
--- Uses curl through vim.system, so it has no plugin dependencies.
local M = {}

M.config = {
  url = "http://127.0.0.1:13100/mcp",
  timeout = 10, -- seconds, per request
  workspace = nil, -- workspace GUID; resolved from list_workspaces when nil
}

local state = { sid = nil, workspace = nil, next_id = 0 }

local function next_id()
  state.next_id = state.next_id + 1
  return state.next_id
end

--- Forget the cached session and workspace (e.g. after Thymer restarts).
function M.reset()
  state.sid = nil
  state.workspace = nil
end

--- POST one JSON-RPC message. cb(err, {status=, sid=, body=})
local function post(body, sid, cb)
  local cmd = {
    "curl", "-s", "-m", tostring(M.config.timeout), "-i",
    "-H", "Content-Type: application/json",
    "-H", "Accept: application/json, text/event-stream",
  }
  if sid then
    vim.list_extend(cmd, { "-H", "MCP-Session-Id: " .. sid })
  end
  vim.list_extend(cmd, { M.config.url, "--data-binary", "@-" })

  vim.system(cmd, { stdin = vim.json.encode(body), text = true }, function(res)
    if res.code ~= 0 then
      return cb(("Thymer is unreachable (curl exit %d). Is the desktop app running?"):format(res.code))
    end
    local head, payload = res.stdout:match("^(.-)\r?\n\r?\n(.*)$")
    if not head then
      return cb("Unexpected response from Thymer")
    end
    local status = tonumber(head:match("^HTTP/%S+%s+(%d+)"))
    local new_sid = head:match("[Mm][Cc][Pp]%-[Ss]ession%-[Ii][Dd]:%s*([^\r\n]+)")
    cb(nil, { status = status, sid = new_sid, body = payload })
  end)
end

local function decode(s)
  if s == nil or s == "" then
    return nil
  end
  local ok, v = pcall(vim.json.decode, s, { luanil = { object = true, array = true } })
  return ok and v or nil
end

local function ensure_session(cb)
  if state.sid then
    return cb(nil)
  end
  local init = {
    jsonrpc = "2.0", id = next_id(), method = "initialize",
    params = { protocolVersion = "2025-03-26", capabilities = vim.empty_dict(), clientInfo = { name = "thymer.nvim", version = "0.1.0" } },
  }
  post(init, nil, function(err, res)
    if err then
      return cb(err)
    end
    if res.status ~= 200 or not res.sid then
      return cb("Thymer rejected the MCP handshake (HTTP " .. tostring(res.status) .. ")")
    end
    post({ jsonrpc = "2.0", method = "notifications/initialized" }, res.sid, function(err2)
      if err2 then
        return cb(err2)
      end
      state.sid = res.sid
      cb(nil)
    end)
  end)
end

--- Call an MCP tool. cb(err, data) runs on the main loop; data is the decoded
--- JSON the tool returned (or a raw string when the tool does not return JSON).
function M.call(tool, args, cb)
  local function finish(err, data)
    vim.schedule(function()
      cb(err, data)
    end)
  end

  local function attempt(retry)
    ensure_session(function(err)
      if err then
        return finish(err)
      end
      local msg = { jsonrpc = "2.0", id = next_id(), method = "tools/call", params = { name = tool, arguments = (args and next(args)) and args or vim.empty_dict() } }
      post(msg, state.sid, function(err2, res)
        if err2 then
          return finish(err2)
        end
        -- Session lost (Thymer restarted): re-handshake once.
        if (res.status == 400 or res.status == 404) and retry then
          M.reset()
          return attempt(false)
        end
        local rpc = decode(res.body)
        if res.status ~= 200 or not rpc then
          return finish("Thymer returned HTTP " .. tostring(res.status))
        end
        if rpc.error then
          return finish(rpc.error.message or "MCP error")
        end
        local text = rpc.result and rpc.result.content and rpc.result.content[1] and rpc.result.content[1].text
        if rpc.result and rpc.result.isError then
          return finish(text or "Tool error")
        end
        finish(nil, decode(text) or text)
      end)
    end)
  end

  attempt(true)
end

--- Resolve the workspace GUID (config override, cache, or the focused one).
function M.workspace(cb)
  local ws = M.config.workspace or state.workspace
  if ws then
    return cb(nil, ws)
  end
  M.call("list_workspaces", {}, function(err, data)
    if err then
      return cb(err)
    end
    local guid = type(data) == "table" and data.active_workspace_guid
    if not guid then
      return cb("No active Thymer workspace found")
    end
    state.workspace = guid
    cb(nil, guid)
  end)
end

--- Call a workspace-scoped tool; injects the workspace argument.
function M.wcall(tool, args, cb)
  M.workspace(function(err, ws)
    if err then
      return cb(err)
    end
    M.call(tool, vim.tbl_extend("force", { workspace = ws }, args or {}), cb)
  end)
end

return M
