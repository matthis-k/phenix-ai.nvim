local picker = require("phenix_nvim.managed_selection")
local methods = function(callback)
  callback({ methods = {
    { provider_id = "openrouter", connection_id = "api", profile_id = "one",
      authenticated = true, profiles = {{id = "one", label = "Personal", status = "Authenticated"}} },
    { provider_id = "openrouter", connection_id = "api", profile_id = "two",
      authenticated = false, profiles = {{id = "two", status = {Unavailable = {reason = "missing"}}}} },
  }})
end
local seen = {}
local client = {}
function client:get_provider_models(provider, connection, options, callback)
  assert(provider == "openrouter" and connection == "api" and options.profile_id == "one")
  seen[#seen + 1] = options.cursor or "first"
  if not options.cursor then
    callback({profile_id = "one", revision = 7, next_cursor = "7:1", models = {
      {id = "not-allowed", connection_id = "api", protocol_id = "chat-completions", selectable = false},
    }})
  else
    assert(options.cursor == "7:1")
    callback({profile_id = "one", revision = 7, models = {
      {id = "chosen/model", connection_id = "api", protocol_id = "chat-completions", selectable = true},
    }})
  end
end
local count = 0
local result, err
picker.choose(client, methods, function(items, _, callback)
  count = count + 1
  assert(#items == 1)
  callback(items[1])
end, function(value, problem) result, err = value, problem end)
assert(not err and result and result.profile_id == "one" and result.model_id == "chosen/model")
assert(result.revision == 7 and count == 3 and #seen == 2)

picker.choose(client, function(callback) callback({methods = {}}) end,
  function() error("must not offer unauthenticated accounts") end,
  function(value, problem)
    assert(not value and problem.kind == "authentication_required")
  end)
picker.choose(client, methods, function(_, _, callback) callback(nil) end,
  function(value, problem) assert(not value and problem.kind == "cancelled") end)
print("Managed account/model picker passes")

local anonymous = {{
  anonymous = true, provider_id = "remote", connection_id = "api",
  protocol_id = "chat-completions", model_id = "test/model",
}}
function client:credential_capabilities(cb)
  cb({ profiles = {{ provider_id = "openrouter" }} })
end
local function no_key() error("anonymous choice must not inspect credentials") end
for _, action in ipairs({ "cancel", "forged", "select", "account" }) do
  local called = 0
  picker.choose(client, action == "account" and methods or no_key, function(items, opts, cb)
    if opts.title ~= "Phenix chat" then cb(items[1]); return end
    assert(#items == 2 and opts.format_item(items[1]):find("remote", 1, true))
    if action == "cancel" then cb(nil)
    elseif action == "forged" then cb(vim.deepcopy(items[1]))
    elseif action == "account" then cb(items[2])
    else cb(items[1]) end
  end, function(value, failure)
    called = called + 1
    if action == "select" then assert(not failure and vim.deep_equal(value, anonymous[1]))
    elseif action == "account" then assert(not failure and value.profile_id == "one")
    elseif action == "cancel" then assert(not value and failure.kind == "cancelled")
    else assert(not value and failure.kind == "denied") end
  end, anonymous)
  assert(called == 1)
end
