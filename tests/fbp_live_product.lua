-- Live acceptance of the installed real ACP launcher and editor projection.
-- Only synthetic test prompts are sent by the workflow; no local tools granted.
local frontend = require("phenix_nvim")
local runtime = require("phenix_nvim.runtime")
local config = require("phenix_nvim.config")
local transcript = require("phenix_nvim.transcript.model")
local launcher = config.get().command
assert(launcher:match("/bin/phenix%-fbp%-acp$"), "not the installed real FBP launcher")
assert(vim.fn.executable(launcher) == 1, "missing launcher")
frontend.setup({ auto_connect = false })
local session, problem
runtime.new_session(function(result, err) session, problem = result, err end)
assert(vim.wait(30000, function() return session or problem end, 20), "ACP session timeout")
assert(session and not problem, vim.inspect(problem))
local id = assert(session.session_id)
local response, failure
runtime.prompt(id, { { kind = "text", text = "Reply with a short greeting." } }, function(result, err)
  response, failure = result, err
end)
assert(vim.wait(180000, function() return response or failure end, 20), "ACP prompt did not settle")
if failure and failure.code == -32603 and failure.provider_code == "Unavailable" then
  runtime.disconnect()
  print("INCONCLUSIVE: upstream unavailable, rate limited or timed out")
  vim.cmd("cquit 75")
end
assert(response and not failure and response.stop_reason == "end_turn", vim.inspect(failure))
local state = assert(runtime.session_state().sessions[id], "missing session projection")
local view = assert(transcript.rebuild(state))
local text = {}
for _, key in ipairs(view.order) do
  local node = view.nodes[key]
  if node.role == "assistant" and type(node.text) == "string" and node.text:match("%S") then
    text[#text + 1] = node.text
  end
end
assert(#text > 0, "real provider produced no assistant text")
assert((vim.uv.fs_stat(vim.fs.joinpath(assert(vim.env.PHENIX_FBP_STATE), id,
  "conversation.sqlite")) or {}).type == "file", "missing durable journal")
runtime.disconnect()
print("Real FBP ACP: settled inference and durable editor projection passed")
