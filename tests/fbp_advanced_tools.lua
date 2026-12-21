-- Installed SDK, actual ACP permission dialogs and real project resources.
-- Only this isolated test explicitly selects the deterministic provider.
local frontend = require("phenix_nvim")
local runtime = require("phenix_nvim.runtime")
local ui = require("phenix_nvim.ui.auth")
local function await(invoke)
  local done, result, problem = false, nil, nil
  invoke(function(value, err) result, problem, done = value, err, true end)
  assert(vim.wait(10000, function() return done end, 10), "ACP timed out")
  assert(result and not problem, vim.inspect(problem))
  return result
end
frontend.setup({ command = assert(arg[1]), args = {
  "run", "--frontend", "acp", "--profile", "advanced", "--provider", "fake", "--ephemeral",
  "--workspace", vim.fn.getcwd(),
} })
local id = await(runtime.new_session).session_id
local key, prompted, select = nil, 0, ui.select
ui.select = function(items, opts, cb)
  assert(opts.title == "Phenix permission")
  assert(items[1].optionId == "deny" and items[2].optionId == "allow")
  opts.force_native = true
  local dialog = select(items, opts, cb)
  local lines = vim.api.nvim_buf_get_lines(dialog.buffer, 0, -1, false)
  assert(table.concat(lines):find("sample.txt", 1, true))
  assert(lines[vim.api.nvim_win_get_cursor(0)[1]]:find("Deny", 1, true))
  prompted = prompted + 1
  vim.schedule(function() vim.fn.maparg(key, "n", false, true).callback() end)
  return dialog
end
local function send(text)
  return await(function(cb) runtime.prompt(id, { { kind = "text", text = text } }, cb) end)
end
for i, decision in ipairs({ "<CR>", "2", "q" }) do
  key = decision
  local reply = send("read")
  assert(reply.stop_reason == "end_turn" and reply.turn.tool_calls == 1)
  assert(reply.turn.failed_tools == (i == 2 and 0 or 1))
  assert(prompted == i and reply.turn.last_input_tokens == nil)
  local rendered = vim.inspect(runtime.session_state().sessions[id])
  assert((rendered:find("synthetic-file-data", 1, true) ~= nil) == (i >= 2))
  assert(vim.deep_equal(await(runtime.capabilities).last_turn, reply.turn))
end
local report, notify = nil, vim.notify
vim.notify = function(message) report = message end
vim.cmd("Phenix usage")
assert(vim.wait(2000, function() return report end))
assert(report:find("1 failed", 1, true) and report:find("? input / ? output", 1, true))
vim.notify = notify
local recalled = send("recall")
assert(recalled.turn.failed_tools == 0 and prompted == 3)
assert(vim.inspect(runtime.session_state().sessions[id]):find("excerpt", 1, true))
ui.select = select
runtime.disconnect()
print("PASSED Advanced permission, one-time read, denial, dismissal, recall and usage")
