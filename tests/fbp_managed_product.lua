-- Installed, environment-free managed ACP journey, without a real key.
local frontend = require("phenix_nvim")
local runtime = require("phenix_nvim.runtime")
local config = require("phenix_nvim.config")
assert(config.get().command:match("/bin/phenix%-fbp%-managed%-acp$"))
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
assert(#methods.methods == 1, vim.inspect(methods))
local method = methods.methods[1]
assert(method.provider_id == "openrouter" and method.connection_id == "api")
assert(method.can_import == true and method.can_bind_environment == false)
assert(method.authenticated == false and type(method.profile_id) == "string")
local profile = method.profile_id
local caps, caperr = await(runtime.capabilities)
assert(caps and not caperr and caps.management.managed_session_selection == true)
assert(caps.session_operations.list and caps.session_operations.load)
local anonymous = caps.management.anonymous_models
assert(#anonymous == 1 and anonymous[1].provider_id == "ovhcloud-anonymous")
assert(anonymous[1].model_id == "Olala-v1.0-mini-7A1B" and anonymous[1].anonymous == true)
local original_select = vim.ui.select
local pick
vim.ui.select = function(items, opts, cb)
  assert(opts.title == "Phenix chat" and #items == 2)
  assert(opts.format_item(items[1]):find("remote, no key", 1, true))
  cb(items[pick])
end
pick = 2
local session, problem = await(runtime.new_session)
assert(not session and problem and problem.kind == "authentication_required", vim.inspect(problem))
pick = 0
local cancelled, cancel_problem = await(runtime.new_session)
assert(not cancelled and cancel_problem.kind == "cancelled")
local empty = assert(await(runtime.list_sessions))
assert(not empty.partial and #empty.sessions == 0)
pick = 1
local created, failed = await(runtime.new_session)
assert(created and not failed, vim.inspect(failed))
local id = assert(created.session_id)
vim.ui.select = original_select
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
