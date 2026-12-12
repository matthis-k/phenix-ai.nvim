-- Only run on an isolated CI bus with a new profile and an unlocked,
-- disposable Secret Service. No provider requests or personal credentials.
assert(vim.env.GITHUB_ACTIONS == "true" and vim.env.DBUS_SESSION_BUS_ADDRESS)
assert(vim.env.XDG_STATE_HOME == vim.env.HOME .. "/state")
assert(vim.fn.isdirectory(vim.env.XDG_STATE_HOME .. "/phenix") == 0)
local runtime = require("phenix_nvim.runtime")
local function await(invoke)
  local done, result, problem = false, nil, nil
  invoke(function(value, err) result, problem, done = value, err, true end)
  assert(vim.wait(15000, function() return done end, 10), "managed operation timed out")
  assert(result and not problem, vim.inspect(problem))
  return result
end
local method = assert(await(runtime.list_authentication_methods).methods[1])
assert(method.provider_id == "openrouter" and method.connection_id == "api")
assert(not method.authenticated)
local slot = "fbp.account.openrouter.api." .. method.profile_id
local function read()
  return vim.system({ "secret-tool", "lookup", "application", "phenix",
    "phenix-credential-slot", slot }):wait(10000)
end
assert(read().code == 1, "expected a new, empty credential slot")
-- Write deliberately unbound test bytes. They must never authorize a chat.
for _, value in ipairs({ "fixture-one", "fixture-two" }) do
  local written = vim.system({ "phenix-agent", "credential", "save", "--source", "keyring:" .. slot },
    { stdin = value }):wait(10000)
  assert(written.code == 0, written.stderr)
  local stored = read()
  assert(stored.code == 0 and vim.trim(stored.stdout) == value, "wrong Secret Service value")
end
runtime.disconnect()
local reopened = assert(await(runtime.list_authentication_methods).methods[1])
assert(reopened.profile_id == method.profile_id and not reopened.authenticated)
local result = await(function(cb)
  runtime.revoke_credential(method.provider_id, method.connection_id, method.profile_id, cb)
end)
assert(result.revoked and read().code == 1, "managed revocation left an item in the keyring")
runtime.disconnect()
print("PASSED disposable keyring storage, replacement, unbound credential denial and ACP revocation")
