local M = {}

local titles = {}
local order = {}
local next_number = 0

function M.title(session_id)
  if type(session_id) ~= "string" or session_id == "" then
    return nil
  end
  local title = titles[session_id]
  if title == nil then
    next_number = next_number + 1
    title = "session " .. next_number
    titles[session_id] = title
    order[#order + 1] = session_id
  end
  return title
end

function M.ids()
  return vim.deepcopy(order)
end

function M.reset()
  titles = {}
  order = {}
  next_number = 0
end

return M
