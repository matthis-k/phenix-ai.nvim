local frontend = require("phenix_nvim")
frontend.setup({ auto_connect = false })
local sidebar = require("phenix_nvim.sidebar")
local logs = require("phenix_nvim.logs")

local surface = assert(sidebar.open())
local transcript_win, compose_win = sidebar.windows(surface)
assert(transcript_win ~= nil and compose_win ~= nil)

for _, key in ipairs({ "i", "I", "a", "A", "o", "O", "s", "S", "C", "R", "c", "cc", "gI", "gi", "gR", "<Insert>" }) do
  vim.api.nvim_set_current_win(transcript_win)
  vim.cmd("stopinsert")
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(key, true, false, true), "xt", false)
  assert(vim.api.nvim_get_current_win() == compose_win, key .. " must focus the compose prompt")
  vim.cmd("stopinsert")
end

local notices = {}
local original_notify = vim.notify
vim.notify = function(message)
  notices[#notices + 1] = message
end
local tabs = vim.fn.tabpagenr("$")
logs.open("all")
assert(vim.fn.tabpagenr("$") == tabs, "unsupported logs must not leave an empty log tab")
assert(notices[#notices] == "Phenix logs are not available in this runtime.")
vim.notify = original_notify

print("prompt focus and unsupported logs UX passed")
