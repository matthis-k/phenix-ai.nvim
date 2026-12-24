-- Installed, environment-free managed ACP journey, without a real key.
local frontend = require("phenix_nvim")
local runtime = require("phenix_nvim.runtime")
local config = require("phenix_nvim.config")
local advanced = config.get().command:match("/bin/phenix%-fbp%-advanced%-acp$") ~= nil
assert(advanced or config.get().command:match("/bin/phenix%-fbp%-managed%-acp$"))
assert(vim.env.OPENROUTER_API_KEY == nil and vim.env.PHENIX_FBP_CREDENTIAL == nil)
frontend.setup({ auto_connect = false })
local function await(invoke)
  local done, result, problem = false, nil, nil
  invoke(function(value, err) result, problem, done = value, err, true end)
  assert(vim.wait(30000, function() return done end, 20), "managed ACP operation timed out")
  return result, problem
end
local methods, err = await(runtime.list_authentication_methods)
assert(methods and not err, vim.inspect(err))
local by_connection = {}
for _, entry in ipairs(methods.methods) do
  local key = entry.provider_id .. "/" .. entry.connection_id
  assert(not by_connection[key], "ambiguous managed grant")
  by_connection[key] = entry
end
local method = assert(by_connection["openrouter/api"])
local api = assert(by_connection["openai/api"])
local browser = assert(by_connection["openai/chatgpt"])
assert(api.can_import and not api.can_bind_environment and api.profile_id ~= method.profile_id)
assert(browser.kind == "OAuthAuthorizationCode" and browser.method_id == "chatgpt-sign-in")
assert(not browser.can_import and not browser.can_bind_environment and not browser.authenticated)
assert(browser.profiles[1].id ~= api.profile_id)
assert(method.provider_id == "openrouter" and method.connection_id == "api")
assert(method.can_import == true and method.can_bind_environment == false)
assert(method.authenticated == false and type(method.profile_id) == "string")
local profile = method.profile_id
local caps, caperr = await(runtime.capabilities)
assert(caps and not caperr and caps.management.managed_session_selection == true)
assert(caps.session_operations.list and caps.session_operations.load)
if advanced then
  assert(caps.harness == "advanced" and caps.management.advanced.approval == "once")
  assert(caps.management.advanced.context_turns == 12)
  assert(vim.deep_equal(caps.management.advanced.tools, { "history-search", "workspace-list", "workspace-read" }))
else
  assert(not caps.management.advanced and not caps.harness)
end
assert(not caps.last_turn)
local anonymous = caps.management.anonymous_models
assert(#anonymous == 4 and anonymous[1].provider_id == "ovhcloud-anonymous")
assert(anonymous[1].model_id == "Olala-v1.0-mini-7A1B" and anonymous[1].anonymous == true)
for index, model in ipairs({ "sonnet", "opus", "haiku" }) do
  assert(anonymous[index + 1].provider_id == "claude-code" and anonymous[index + 1].model_id == model)
end
local tree = dofile(assert(vim.api.nvim_get_runtime_file("share/phenix-ai.nvim/tree_driver.lua", false)[1]))
local function choose(drive)
  return await(function(cb) runtime.new_session(cb) drive() end)
end
local cancelled, cancel_problem = choose(function()
  tree.enter("ChatGPT/")
  assert(vim.wait(5000, function()
    return table.concat(tree.lines(), "\n"):find("Sign in with ChatGPT", 1, true)
  end, 10), table.concat(tree.lines(), "\n"))
  tree.press("h")
  tree.press("q")
end)
assert(not cancelled and cancel_problem.kind == "cancelled")
local empty = assert(await(runtime.list_sessions))
assert(not empty.partial and #empty.sessions == 0)
-- A native picker entering the compose window on close must not supersede
-- the session it just selected. Exercise this offline even during outages.
local ui = require("phenix_nvim.ui.auth")
local select_provider = ui.select
ui.select = function(items, opts, cb)
  opts.force_native = true
  return select_provider(items, opts, cb)
end
local function picker()
  assert(vim.wait(5000, function() return vim.bo.filetype == "phenix-auth" end, 10))
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
vim.cmd("Phenix auth")
local providers = picker()
assert(providers[3]:match("1  openai$") and providers[4]:match("2  openrouter$"), vim.inspect(providers))
assert(providers[5]:find("no sign-in method", 1, true))
-- The account accepts only a typed key, so the next step asks for it.
local util = require("phenix_nvim.util")
local input_secret, asked = util.input_secret, nil
util.input_secret = function(prompt, cb) asked = prompt cb(nil) end
vim.fn.maparg("2", "n", false, true).callback()
assert(vim.wait(5000, function() return asked end, 10) and asked:find("API key", 1, true))
util.input_secret = input_secret
vim.cmd("Phenix new")
local surface = assert(require("phenix_nvim.sidebar").current_surface())
local created, failed = await(function(cb)
  frontend.new_session(cb)
  tree.pick("OVHcloud", "Olala-v1.0-mini-7A1B")
end)
ui.select = select_provider
assert(created and not failed, vim.inspect(failed))
local id = assert(created.session_id)
assert(surface.session_id == id and vim.api.nvim_get_current_win() == surface.compose_win)
-- Invalid credentials must be rejected before reaching any remote verifier.
local invalid, denial = await(function(cb) runtime.authenticate(method, "bad\nkey", cb) end)
assert(not invalid and denial, "invalid secret was accepted")
runtime.disconnect()
-- Wait for the host to relinquish its root lock before restarting.
assert(vim.wait(5000, function()
  local status = runtime.status()
  return status.connection == "disconnected"
end, 20))
local registry = vim.fs.joinpath(vim.env.XDG_STATE_HOME, "phenix", "fbp-managed",
  ".accounts", "openrouter.api.uuid")
assert(table.concat(vim.fn.readfile(registry), "") == profile, "account identity not persisted")
local listed, issue = await(runtime.list_sessions)
assert(listed and not issue and not listed.partial, vim.inspect(issue))
assert(#listed.sessions == 1 and listed.sessions[1].session_id == id)
local loaded, load_error = await(function(cb) runtime.resume_session(id, cb) end)
assert(loaded and not load_error and runtime.active_session() == id, vim.inspect(load_error))
runtime.disconnect()
print("Managed editor passed discovery, explicit selection, cancellation, restart, listing and reload")
