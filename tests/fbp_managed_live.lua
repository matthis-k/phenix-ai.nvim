-- Installed managed editor, synthetic text only. Let the native host decide
-- whether a transport outage is inconclusive. Never retry a failed turn.
local frontend = require("phenix_nvim")
local runtime = require("phenix_nvim.runtime")
local sidebar = require("phenix_nvim.sidebar")
local compose = require("phenix_nvim.compose.buffer")
local transcript = require("phenix_nvim.transcript.model")
assert(require("phenix_nvim.config").get().command:match("/bin/phenix%-fbp%-managed%-acp$"))
assert(vim.fn.exists(":Phenix") == 2)
for _, name in ipairs({ "OPENROUTER_API_KEY", "PHENIX_FBP_PROVIDER", "PHENIX_FBP_MODEL",
  "PHENIX_FBP_CREDENTIAL", "PHENIX_FBP_CONNECTION", "PHENIX_FBP_PROTOCOL", "PHENIX_FBP_STATE" }) do
  assert(vim.env[name] == nil, "unexpected provider configuration")
end

local function wait(label, condition)
  assert(vim.wait(30000, condition, 15), label .. " / " .. vim.inspect(runtime.status()))
end
-- Exercise the same picker and WinEnter callbacks as an attached UI.
local ui = require("phenix_nvim.ui.auth")
local select_provider = ui.select
ui.select = function(items, opts, cb)
  assert(opts.title == "Phenix chat", "unexpected selection")
  local offer = items[1]
  assert(offer.anonymous and offer.provider_id == "ovhcloud-anonymous"
    and offer.connection_id == "api" and offer.protocol_id == "chat-completions"
    and offer.model_id == "Olala-v1.0-mini-7A1B")
  opts.force_native = true
  return select_provider(items, opts, cb)
end
local function choose(key)
  wait("provider picker did not open", function() return vim.bo.filetype == "phenix-auth" end)
  local map = vim.fn.maparg(key, "n", false, true)
  assert(map.buffer == 1 and map.callback, "missing provider picker mapping")
  map.callback()
end

-- Observe the actual prompt callback without replacing the transport.
local prompt, settled, problem = runtime.prompt, nil, nil
runtime.prompt = function(session, content, cb)
  return prompt(session, content, function(value, err)
    settled, problem = value, err
    cb(value, err)
  end)
end
vim.cmd("Phenix new")
local surface = assert(sidebar.current_surface())
sidebar.focus_compose(surface)
local buffer = compose.ensure(surface.compose)
local greeting = "Reply with a short greeting."
local function draft()
  return table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), "\n")
end
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { greeting })
vim.cmd("Phenix send")
choose("q")
assert(vim.api.nvim_get_current_buf() == buffer and draft() == greeting and not surface.session_id)
vim.cmd("Phenix send")
choose("1")
ui.select = select_provider
wait("managed session was not bound to the sidebar", function() return surface.session_id end)
local id = surface.session_id
assert(vim.wait(160000, function() return settled or problem end, 20), "prompt timeout")
if problem and problem.code == -32603 and problem.provider_code == "Unavailable" then
  assert(draft() == greeting, "failed prompt was discarded")
  frontend.disconnect()
  print("INCONCLUSIVE: upstream unavailable, rate limited or timed out")
  vim.cmd("cquit 75")
end
assert(settled and not problem and settled.stop_reason == "end_turn", vim.inspect(problem))
wait("compose buffer was not cleared", function() return draft() == "" end)
local function projection()
  local session = runtime.session_state().sessions[id]
  if not session then return end
  local view = transcript.rebuild(session)
  local users, text = 0, {}
  for _, key in ipairs(view.order) do
    local node = view.nodes[key]
    if node.role == "user" and node.text == greeting then users = users + 1 end
    if node.role == "assistant" and type(node.text) == "string" then
      text[#text + 1] = node.text
    end
  end
  if users == 1 and table.concat(text):match("%S") then return table.concat(text) end
end
wait("missing real assistant reply", projection)
local answer = projection()
local function rendered()
  local current = sidebar.current_surface()
  if not current or current.session_id ~= id then return end
  local win = current.transcript_win
  if not win or not vim.api.nvim_win_is_valid(win) then return end
  local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
  local text = table.concat(lines, "\n")
  return text:find(greeting, 1, true) and text:find(answer, 1, true)
end
wait("live reply missing from visible transcript", rendered)
sidebar.close()
frontend.disconnect()
assert(not projection(), "old projection survived disconnect")
local original_select = vim.ui.select
vim.ui.select = function(items, opts, cb)
  assert(opts.prompt == "Phenix sessions" and #items == 1 and items[1].session_id == id)
  cb(items[1])
end
vim.cmd("Phenix session select")
wait("restart did not restore the same visible reply", function()
  return runtime.active_session() == id and projection() == answer and rendered()
end)
vim.ui.select, runtime.prompt = original_select, prompt
frontend.disconnect()
print("PASSED managed inference, native picker cancellation, rendered reply and process restart")
