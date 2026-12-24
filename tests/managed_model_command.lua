-- :Phenix model on a host that fixes the model when a conversation is created.
local calls = {}
local offer = {
  anonymous = true, provider_id = "claude-code", connection_id = "local",
  protocol_id = "claude-code", model_id = "haiku",
}
package.loaded["phenix_client.acp"] = {
  new = function()
    return {
      start = function(_, cb)
        cb({ session_operations = { new = true, load = true, send = true, cancel = true },
          management = { managed_session_selection = true, credentials = true,
            anonymous_models = { offer } } })
      end,
      call = function(_, method, params, cb)
        calls[#calls + 1] = method
        if method == "credentials.capabilities" then
          cb({ profiles = {} })
        elseif method == "sessions.new" then
          assert(vim.deep_equal(params.selection, offer))
          cb({ session_id = "managed-" .. #calls })
        else
          cb(nil, { kind = "unsupported", message = method })
        end
      end,
      subscribe = function() return function() end end,
      close = function() end,
    }
  end,
}
local notices = {}
vim.notify = function(message) notices[#notices + 1] = message end
local pickers, accept = 0, false
require("phenix_nvim.ui.auth").select = function(items, _, cb)
  pickers = pickers + 1
  cb(accept and items[1] or nil)
end
vim.cmd("runtime plugin/phenix.lua")
local frontend = require("phenix_nvim")
frontend.setup({ auto_connect = true, command = "fake-managed-acp" })
local runtime = require("phenix_nvim.runtime")
local sidebar = require("phenix_nvim.sidebar")

vim.cmd("Phenix new")
local surface = assert(sidebar.current_surface())
assert(pickers == 0 and surface.session_id == nil)

-- Cancelling is not an error and creates nothing.
vim.cmd("Phenix model")
assert(pickers == 1 and surface.session_id == nil and #notices == 0, vim.inspect(notices))
assert(not vim.tbl_contains(calls, "sessions.new"))

-- Choosing creates a conversation in the window that asked for it.
accept = true
vim.cmd("Phenix model")
local first = surface.session_id
assert(pickers == 2 and first and runtime.active_session() == first and #notices == 0,
  vim.inspect(notices))

-- The model is fixed from then on: say how to change it, never replace the
-- conversation.
vim.cmd("Phenix model")
assert(pickers == 2 and surface.session_id == first)
assert(#notices == 1 and notices[1]:find(":Phenix session new", 1, true), vim.inspect(notices))

vim.cmd("Phenix session new")
assert(pickers == 3 and surface.session_id ~= first)
frontend.disconnect()
print("Managed :Phenix model starts a conversation and keeps existing ones")
