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
local session, problem = await(runtime.new_session)
assert(not session and problem and problem.kind == "authentication_required", vim.inspect(problem))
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
print("Managed FBP editor: environment-free discovery, durable identity and fail-closed auth passed")
