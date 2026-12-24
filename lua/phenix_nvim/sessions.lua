local runtime = require("phenix_nvim.runtime")
local session_title = require("phenix_nvim.session_title")
local util = require("phenix_nvim.util")

local M = {}
local generation = 0
local connection_state = runtime.status().connection

runtime.on_event(function(kind, status)
  if kind ~= "status" then
    return
  end
  local next_state = status.connection
  if connection_state == "ready" and next_state ~= "ready" then
    generation = generation + 1
  end
  connection_state = next_state
end)

function M.new(callback)
  runtime.new_session(callback)
end

function M.resume(session_id, callback)
  runtime.resume_session(session_id, callback)
end

function M.close(session_id, callback)
  session_id = session_id or runtime.active_session()
  if session_id == nil then
    util.safe_call(callback, nil, { message = "no active Phenix session" })
    return
  end
  runtime.close_session(session_id, callback)
end

function M.choose(callback)
  generation = generation + 1
  local picker_generation = generation
  runtime.list_sessions(function(result, error)
    if picker_generation ~= generation then
      return
    end
    if error ~= nil then
      if callback ~= nil then
        util.safe_call(callback, nil, error)
      else
        util.notify(error.message or vim.inspect(error), vim.log.levels.ERROR)
      end
      return
    end
    local source = result and (result.sessions or result) or {}
    local sessions = {}
    for _, item in ipairs(source) do sessions[#sessions + 1] = item end
    if result and result.partial then
      local seen = {}
      for _, item in ipairs(sessions) do seen[item.session_id or item.id] = true end
      for _, session_id in ipairs(session_title.ids()) do
        if not seen[session_id] then
          sessions[#sessions + 1] = { session_id = session_id }
          seen[session_id] = true
        end
      end
    end
    if #sessions == 0 then
      if callback ~= nil then
        util.safe_call(callback, nil, nil)
      else
        util.notify("No saved Phenix sessions", vim.log.levels.INFO)
      end
      return
    end
    local choices, by_title = {}, {}
    for _, item in ipairs(sessions) do
      local session_id = item.session_id or item.id
      if type(session_id) == "string" and session_id ~= "" then
        local title = session_title.title(session_id)
        choices[#choices + 1] = title
        by_title[title] = session_id
      end
    end
    vim.ui.select(choices, {
      prompt = "Phenix sessions",
    }, function(title)
      if picker_generation ~= generation then
        return
      end
      local session_id = title ~= nil and by_title[title] or nil
      if session_id == nil then
        util.safe_call(callback, nil, nil)
        return
      end
      runtime.resume_session(session_id, function(value, resume_error)
        if picker_generation ~= generation then
          return
        end
        if callback ~= nil then
          util.safe_call(callback, resume_error == nil and session_id or nil, resume_error)
        elseif resume_error ~= nil then
          util.notify(resume_error.message or vim.inspect(resume_error), vim.log.levels.ERROR)
        end
      end)
    end)
  end)
end

return M
