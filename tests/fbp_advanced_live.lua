-- Remote probe for the installed Advanced package. The only approval is
-- for a fresh synthetic file. Never run this in the caller's project.
local runtime = require("phenix_nvim.runtime")
local sidebar = require("phenix_nvim.sidebar")
local compose = require("phenix_nvim.compose.buffer")
local transcript = require("phenix_nvim.transcript.model")
local ui = require("phenix_nvim.ui.auth")
assert(require("phenix_nvim.config").get().command:match("/bin/phenix%-fbp%-advanced%-acp$"))
-- A distribution may already have connected in its initial directory.
-- Start a fresh launcher only after changing to the synthetic project.
runtime.disconnect()
local project = vim.fn.tempname()
assert(vim.fn.mkdir(project, "", 448) == 1)
project = assert(vim.uv.fs_realpath(project))
local nonce = "PHX-SYNTHETIC-" .. vim.fn.sha256(tostring(vim.uv.hrtime())):sub(1, 16)
assert(vim.fn.writefile({ nonce }, project .. "/sample.txt", "b") == 0)
vim.api.nvim_set_current_dir(project)
local selection, approved, rejected = false, false, false
local select_account = dofile(assert(vim.api.nvim_get_runtime_file("share/phenix-ai.nvim/fbp_openrouter.lua", false)[1]))
local destination = "openrouter / openrouter/free"
local expected = 'Share with ' .. destination .. ' · root "' .. project .. '" · project / workspace-read · "sample.txt"'
local original = ui.select
ui.select = function(items, opts, cb)
  if opts.title == "Phenix permission" then
    if not approved and opts.prompt == expected and items[2].optionId == "allow"
      and items[2].kind == "allow_once" then
      approved = true
      cb(items[2])
    else
      rejected = true
      cb(nil)
    end
    return
  end
  if opts.title == "Phenix Advanced · project reads ask first" then
    assert(items[1].anonymous and not items[#items].anonymous)
    selection = true
    return cb(items[#items])
  end
  return select_account(items, opts, cb)
end
local send, settled, problem = runtime.prompt, nil, nil
runtime.prompt = function(session, content, cb)
  return send(session, content, function(value, err)
    settled, problem = value, err
    cb(value, err)
  end)
end
vim.cmd("Phenix new")
local surface = assert(sidebar.current_surface())
sidebar.focus_compose(surface)
local buffer = compose.ensure(surface.compose)
local prompt = "Call the project/workspace-read function with the single argument value set to sample.txt. Return only the exact file contents. Do not guess."
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { prompt })
vim.cmd("Phenix send")
assert(vim.wait(270000, function() return settled or problem end, 20), "Advanced turn timed out")
ui.select, runtime.prompt = original, send
assert(selection and surface.session_id)
if problem and problem.code == -32603 and problem.provider_code == "Unavailable" then
  assert(vim.api.nvim_buf_get_lines(buffer, 0, -1, false)[1] == prompt)
  runtime.disconnect()
  print("INCONCLUSIVE upstream unavailable in Advanced")
  vim.cmd("cquit 75")
end
assert(settled and settled.stop_reason == "end_turn" and settled.turn, vim.inspect(problem))
local id = surface.session_id
local function answer()
  local session = runtime.session_state().sessions[id]
  if not session then return "" end
  local view = transcript.rebuild(session)
  local parts = {}
  for _, key in ipairs(view.order) do
    local node = view.nodes[key]
    if node.role == "assistant" then parts[#parts + 1] = node.text or "" end
  end
  return table.concat(parts)
end
if approved and not rejected then
  assert(settled.turn.tool_calls >= 1 and settled.turn.failed_tools == 0,
    "approved file operation failed in the host")
end
local text = answer()
assert(text:match("%S"), "no assistant text")
if settled.turn.tool_calls == 0 or rejected or not text:find(nonce, 1, true) then
  assert(not text:find(nonce, 1, true) or approved, "unapproved file disclosure")
  runtime.disconnect()
  print("INCONCLUSIVE Advanced received a real answer but the model did not complete the exact file task")
  vim.cmd("cquit 76")
end
assert(approved and settled.turn.tool_calls == 1 and settled.turn.failed_tools == 0)
local function visible()
  local current = sidebar.current_surface()
  if not current or current.session_id ~= id then return end
  local win = current.transcript_win
  if not win or not vim.api.nvim_win_is_valid(win) then return end
  local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
  return table.concat(lines, "\n"):find(nonce, 1, true)
end
assert(vim.wait(5000, visible, 20), "missing visible synthetic reply")
sidebar.close()
runtime.disconnect()
local select = vim.ui.select
vim.ui.select = function(items, opts, cb)
  assert(opts.prompt == "Phenix sessions" and #items == 1 and items[1] == "session 1")
  cb(items[1])
end
vim.cmd("Phenix session select")
assert(vim.wait(30000, function() return visible() and answer() == text end, 20), "lost saved reply")
vim.ui.select = select
runtime.disconnect()
print("PASSED Advanced live inference, one approved file, exact synthetic token, visible reply and replay")
