-- :Phenix model on a host that binds one model to a conversation.
local source = debug.getinfo(1, "S").source:sub(2)
local tree = dofile(vim.fs.joinpath(vim.fs.dirname(source), "tree_driver.lua"))
local calls, switchable, answer = {}, false, nil
local function offer(model)
  return { anonymous = true, provider_id = "claude-code", connection_id = "local",
    protocol_id = "claude-code", model_id = model }
end
local haiku, opus = offer("haiku"), offer("opus")
package.loaded["phenix_client.acp"] = {
  new = function()
    return {
      start = function(_, cb)
        cb({ session_operations = { new = true, load = true, send = true, cancel = true },
          management = { managed_session_selection = true, session_model_switch = switchable,
            anonymous_models = { haiku, opus } } })
      end,
      call = function(_, method, params, cb)
        calls[#calls + 1] = method
        if method == "credentials.capabilities" then
          cb({ profiles = {} })
        elseif method == "providers.list" then
          cb({ providers = {} })
        elseif method == "sessions.new" then
          assert(vim.deep_equal(params.selection, haiku))
          cb({ session_id = "managed-" .. #calls })
        elseif method == "sessions.load" then
          calls.switched = params
          cb({ session_id = params.session_id })
        elseif method == "sessions.send" then
          answer = cb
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
vim.cmd("runtime plugin/phenix.lua")
local frontend = require("phenix_nvim")
frontend.setup({ auto_connect = true, command = "fake-managed-acp" })
local runtime = require("phenix_nvim.runtime")
local sidebar = require("phenix_nvim.sidebar")

vim.cmd("Phenix new")
local surface = assert(sidebar.current_surface())
assert(not tree.open() and surface.session_id == nil)

-- Cancelling is not an error and creates nothing.
vim.cmd("Phenix model")
tree.press("q")
assert(surface.session_id == nil and #notices == 0, vim.inspect(notices))
assert(not vim.tbl_contains(calls, "sessions.new"))

-- Choosing creates a conversation in the window that asked for it.
vim.cmd("Phenix model")
tree.pick("Claude Code", "haiku")
local first = surface.session_id
assert(first and runtime.active_session() == first and #notices == 0, vim.inspect(notices))
assert(runtime.status().model_name == "Claude Code / haiku")

-- An older host fixes the model: say so, never replace the conversation.
vim.cmd("Phenix model")
assert(not tree.open() and surface.session_id == first)
assert(#notices == 1 and notices[1]:find(":Phenix session new", 1, true), vim.inspect(notices))

-- A new chat opens at once. It needs a model only before the first send.
vim.cmd("Phenix session new")
assert(not tree.open() and surface.session_id == nil and runtime.active_session() == nil)
assert(runtime.status().model_name == nil and vim.api.nvim_buf_get_name(0):find("compose", 1, true))
vim.cmd("Phenix model")
tree.pick("Claude Code", "haiku")
assert(surface.session_id and surface.session_id ~= first)

-- A current host continues the same conversation with the chosen model.
runtime.disconnect()
switchable, notices = true, {}
vim.cmd("Phenix session new")
vim.cmd("Phenix model")
tree.pick("Claude Code", "haiku")
local id = surface.session_id
vim.cmd("Phenix model")
tree.press("q")
assert(calls.switched == nil and #notices == 0)
vim.cmd("Phenix model")
tree.enter("opus")
assert(calls.switched.session_id == id and vim.deep_equal(calls.switched.selection, opus))
assert(surface.session_id == id and runtime.status().model_name == "Claude Code / opus")
assert(notices[1] == "Phenix model: Claude Code / opus", vim.inspect(notices))

-- Not while an answer is being written.
runtime.prompt(id, { { kind = "text", text = "hi" } })
assert(runtime.status().execution_state == "running")
vim.cmd("Phenix model")
assert(not tree.open() and notices[2]:find(":Phenix cancel", 1, true), vim.inspect(notices))
answer({ stop_reason = "end_turn" })
assert(runtime.status().execution_state == nil)
frontend.disconnect()
print("Managed :Phenix model starts a conversation or continues it with another model")
