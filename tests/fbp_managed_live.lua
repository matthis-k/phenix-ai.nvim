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
local selected, cancelled, id
local original_select = vim.ui.select
vim.ui.select = function(items, opts, cb)
  if opts.prompt == "Phenix sessions" then
    assert(#items == 1 and items[1].session_id == id)
    cb(items[1])
    return
  end
  assert(opts.title == "Phenix chat", "unexpected selection")
  if not cancelled then
    cancelled = true
    cb(nil)
    return
  end
  for _, item in ipairs(items) do
    if item.anonymous == true and item.provider_id == "ovhcloud-anonymous"
      and item.connection_id == "api" and item.protocol_id == "chat-completions"
      and item.model_id == "Olala-v1.0-mini-7A1B" then
      assert(not selected, "unexpected provider reselection")
      selected = true
      cb(item)
      return
    end
  end
  error("expected anonymous model unavailable")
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
wait("provider picker did not open", function() return cancelled end)
assert(draft() == greeting and not surface.session_id and not selected)
vim.cmd("Phenix send")
assert(vim.wait(160000, function() return settled or problem end, 20), "prompt timeout")
assert(selected, "provider selection bypassed")
id = assert(surface.session_id)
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
frontend.disconnect()
assert(not projection(), "old projection survived disconnect")
vim.cmd("Phenix session select")
wait("restart did not restore the same reply", function()
  return runtime.active_session() == id and projection() == answer
end)
vim.ui.select, runtime.prompt = original_select, prompt
frontend.disconnect()
print("PASSED managed inference, draft cancellation, streamed reply and process restart")
