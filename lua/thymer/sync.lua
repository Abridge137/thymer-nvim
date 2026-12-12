--- Write buffer edits back to Thymer (:w on a thymer:// buffer).
---
--- Order of safety: plan (pure) -> refuse if anything is unsupported -> resolve
--- [[links]] -> refuse if the note changed in Thymer meanwhile -> back it up ->
--- apply -> reload from the server so the buffer shows the truth.
local client = require("thymer.client")
local plan = require("thymer.plan")
local note = require("thymer.note")

local M = {}

local function say(msg, level)
  vim.notify("Thymer: " .. msg, level or vim.log.levels.INFO)
end

local function is_guid(s)
  return #s == 26 and s:match("^%w+$") ~= nil
end

--- Map each [[Name]] to a record guid. cb(err, map)
local function resolve_links(link_names, st, cb)
  local rev = {}
  for guid, name in pairs(st.names) do
    local k = name:lower()
    rev[k] = rev[k] or {}
    table.insert(rev[k], guid)
  end
  local out, queue = {}, {}
  for _, name in ipairs(link_names) do
    local known = rev[name:lower()]
    if is_guid(name) then
      out[name] = name
    elseif known and #known == 1 then
      out[name] = known[1]
    else
      queue[#queue + 1] = name
    end
  end
  local function step(i)
    local name = queue[i]
    if not name then
      return cb(nil, out)
    end
    client.wcall("search", { query = name, limit = 20 }, function(err, data)
      if err then
        return cb(err)
      end
      local hits = {}
      for _, r in ipairs(type(data) == "table" and data.matching_records or {}) do
        if r.name and r.name:lower() == name:lower() then
          hits[#hits + 1] = r
        end
      end
      if #hits == 0 then
        return cb(("unknown link [[%s]]: no note has that title"):format(name))
      elseif #hits > 1 then
        return cb(("ambiguous link [[%s]]: %d notes have that title"):format(name, #hits))
      end
      out[name] = hits[1].guid
      step(i + 1)
    end)
  end
  step(1)
end

--- Save the note's current content so a bad write can be repaired by hand.
local function backup(st, items)
  local dir = require("thymer").config.backup_dir or (vim.fn.stdpath("state") .. "/thymer/backups")
  if vim.fn.mkdir(dir, "p") == 0 and vim.fn.isdirectory(dir) == 0 then
    return nil, "could not create " .. dir
  end
  local path = ("%s/%s-%s.json"):format(dir, st.record, os.date("%Y%m%d-%H%M%S"))
  local f, err = io.open(path, "w")
  if not f then
    return nil, err
  end
  f:write(vim.json.encode({ record = st.record, name = st.name, items = items }))
  f:close()
  return path
end

--- Run the operations in order, stopping at the first failure.
--- cb(err, counts)
local function apply(ops, st, cb)
  local created, counts = {}, { update = 0, create = 0, delete = 0, status = 0 }
  local function guid_of(key)
    if type(key) == "string" and key:match("^new:") then
      return created[key]
    end
    return key
  end
  local function step(i)
    local op = ops[i]
    if not op then
      return cb(nil, counts)
    end
    local function done(err, data)
      if err then
        return cb(("%s failed: %s"):format(op.op, err), counts)
      end
      if op.op == "create" then
        if type(data) ~= "table" or not data.guid then
          return cb("create returned no guid", counts)
        end
        created[op.key] = data.guid
      end
      counts[op.op] = counts[op.op] + 1
      step(i + 1)
    end
    if op.op == "update" then
      client.wcall("update_line_item", { line_item = op.guid, content = op.content, type = op.type, heading_size = op.heading_size }, done)
    elseif op.op == "create" then
      local parent, after = guid_of(op.parent), guid_of(op.after)
      if (op.parent and not parent) or (op.after and not after) then
        return cb("an earlier create did not return its guid", counts)
      end
      client.wcall("create_line_item", { record = st.record, type = op.type, content = op.content, heading_size = op.heading_size, parent = parent, after = after }, done)
    elseif op.op == "status" then
      local guid = guid_of(op.guid)
      if not guid then
        return cb("an earlier create did not return its guid", counts)
      end
      client.wcall("set_task_status", { line_item = guid, status = op.status }, done)
    else
      client.wcall("trash_line_item", { line_item = op.guid }, done)
    end
  end
  step(1)
end

--- Save a Thymer buffer. force = true (`:w!`) skips the "changed in Thymer" check.
function M.save(buf, force)
  local st = note.state(buf)
  if not st then
    return false
  end
  if st.saving then
    say("a save is already running", vim.log.levels.WARN)
    return false
  end

  local p = plan.plan(st, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  if #p.errors > 0 then
    say("not saved, nothing was written:\n  • " .. table.concat(p.errors, "\n  • "), vim.log.levels.ERROR)
    return false
  end
  if #p.ops == 0 then
    vim.bo[buf].modified = false
    say("no changes to save")
    return true
  end

  st.saving = true
  local function fail(msg)
    st.saving = false
    say("not saved, " .. msg, vim.log.levels.ERROR)
  end

  resolve_links(p.links, st, function(lerr, map)
    if lerr then
      return fail(lerr)
    end
    for _, op in ipairs(p.ops) do
      if op.content then
        op.content = op.content:gsub("%[%[(.-)%]%]", function(n)
          return "[[" .. (map[n] or n) .. "]]"
        end)
      end
    end
    client.wcall("get_line_items", { record = st.record }, function(ferr, data)
      if ferr then
        return fail(ferr)
      end
      local current = type(data) == "table" and data.items or {}
      if not force and note.signature(current) ~= st.sig then
        return fail("this note changed in Thymer after you opened it. `:w!` overwrites it anyway; `:ThymerReload` discards your edits and reloads.")
      end
      local path, berr = backup(st, current)
      if not path then
        return fail("could not write a backup first (" .. tostring(berr) .. ")")
      end
      apply(p.ops, st, function(aerr, counts)
        st.saving = false
        note.reload(buf, function(rerr)
          local summary = ("%d updated, %d created, %d deleted"):format(counts.update, counts.create, counts.delete)
          if counts.status > 0 then
            summary = summary .. (", %d task status"):format(counts.status)
          end
          if aerr then
            say(("save stopped (%s). Applied so far: %s. Reloaded from Thymer; backup: %s"):format(aerr, summary, path), vim.log.levels.ERROR)
          elseif rerr then
            say(("saved (%s) but reloading failed: %s"):format(summary, rerr), vim.log.levels.WARN)
          else
            say("saved: " .. summary)
          end
        end)
      end)
    end)
  end)
  return true
end

return M
