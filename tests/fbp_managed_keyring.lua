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
local function find(connection)
  for _, entry in ipairs(await(runtime.list_authentication_methods).methods) do
    if entry.provider_id .. "/" .. entry.connection_id == connection then return entry end
  end
  error("missing " .. connection)
end
local browser = find("openai/chatgpt")
assert(not browser.authenticated and not browser.can_import)
local attempt = await(function(cb) runtime.authenticate(browser, nil, cb) end)
assert(attempt.kind == "openbrowser" and attempt.url:find("https://auth.openai.com/api/accounts/authorize?", 1, true) == 1)
assert(attempt.url:find("client_id=dynamic_agent_client", 1, true))
assert(attempt.url:find("code_challenge_method=S256", 1, true))
assert(not attempt.url:find("code_verifier", 1, true))
assert(await(function(cb) runtime.poll_authentication(browser, attempt.attempt_id, cb) end).kind == "pending")
assert(await(function(cb) runtime.cancel_authentication(browser, attempt.attempt_id, cb) end).kind == "cancelled")
assert(not find("openai/chatgpt").authenticated)
assert(find("openai/api").can_import)
local method = find("openrouter/api")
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
local reopened = find("openrouter/api")
assert(reopened.profile_id == method.profile_id and not reopened.authenticated)
local result = await(function(cb)
  runtime.revoke_credential(method.provider_id, method.connection_id, method.profile_id, cb)
end)
assert(result.revoked and read().code == 1, "managed revocation left an item in the keyring")
runtime.disconnect()
print("PASSED ChatGPT browser challenge and cancellation, disposable keyring storage, replacement, unbound credential denial and ACP revocation")
