-- Drive the open folder picker with its own keys, as a user would.
local M = {}

local function wait(label, condition)
  assert(vim.wait(150000, condition, 10), label .. "\n" .. table.concat(M.lines(), "\n"))
end

function M.open() return vim.bo.filetype == "phenix-tree" end

function M.lines() return vim.api.nvim_buf_get_lines(0, 0, -1, false) end

function M.press(key)
  local map = vim.fn.maparg(key, "n", false, true)
  assert(map.buffer == 1 and map.callback, "no picker key " .. key)
  map.callback()
end

-- Choose the row that starts with `label`, waiting until it is offered.
function M.enter(label)
  wait("picker did not open", M.open)
  local row
  wait("not offered: " .. label, function()
    for index, line in ipairs(M.lines()) do
      if vim.startswith(line:gsub("^ ✓", "  "):sub(4), label) then row = index return true end
    end
  end)
  vim.api.nvim_win_set_cursor(0, { row, 0 })
  M.press("<CR>")
end

-- Starts at the top, whichever folder the picker opened in.
function M.pick(folder, entry)
  wait("picker did not open", M.open)
  M.press("h")
  M.enter(folder .. "/")
  M.enter(entry)
end

return M
