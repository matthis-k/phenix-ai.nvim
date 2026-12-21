-- Only the isolated, trusted live CI job may import its disposable key.
-- Take it out of the environment before spawning the ACP launcher.
assert(vim.env.GITHUB_ACTIONS == "true" and vim.env.DBUS_SESSION_BUS_ADDRESS)
assert(vim.env.XDG_STATE_HOME == vim.env.HOME .. "/state")
local key = assert(vim.env.OPENROUTER_API_KEY)
vim.env.OPENROUTER_API_KEY = nil
local runtime = require("phenix_nvim.runtime")
local function await(invoke)
  local result, failure
  invoke(function(value, err) result, failure = value, err end)
  assert(vim.wait(150000, function() return result or failure end, 15), "account operation timed out")
  if failure and failure.provider_code == "Unavailable" then
    runtime.disconnect()
    vim.cmd("cquit 75")
  end
  assert(result and not failure, "OpenRouter account operation failed")
  return result
end

local account
for _, entry in ipairs(await(runtime.list_authentication_methods).methods) do
  if entry.provider_id == "openrouter" and entry.connection_id == "api" then
    assert(not account and not entry.authenticated and entry.can_import)
    account = entry
  end
end
assert(account, "OpenRouter grant missing")
local login = await(function(cb) runtime.authenticate(account, key, cb) end)
key = nil
assert(login.verified, "OpenRouter key was not verified")

return function(items, opts, cb)
  if opts.prompt == "Phenix account for new session" then
    for _, entry in ipairs(items) do
      if entry.provider_id == "openrouter" and entry.connection_id == "api"
        and entry.profile_id == account.profile_id then return cb(entry) end
    end
    error("verified OpenRouter account missing")
  end
  if opts.prompt == "Phenix model for new session" then
    for _, entry in ipairs(items) do
      if entry.id == "openrouter/free" and entry.protocol_id == "chat-completions" then return cb(entry) end
    end
    for _, entry in ipairs(items) do
      if opts.format_item(entry) == "More models..." then return cb(entry) end
    end
    error("openrouter/free unavailable in catalog")
  end
  error("unexpected OpenRouter picker")
end
