local session_title = require("phenix_nvim.session_title")

session_title.reset()
assert(session_title.title("s-1") == "session 1")
assert(session_title.title("s-1") == "session 1")
assert(session_title.title("s-2") == "session 2")
assert(session_title.title(nil) == nil)
assert(session_title.title("") == nil)

local resume_calls = {}
local runtime = {
  on_event = function() return function() end end,
  status = function() return { connection = "ready" } end,
  list_sessions = function(callback)
    callback({ sessions = {
      { session_id = "opaque-a", title = "provider/model (opaque-a)" },
      { session_id = "opaque-b", title = "opaque-b" },
    } })
  end,
  resume_session = function(session_id, callback)
    resume_calls[#resume_calls + 1] = session_id
    callback({ session_id = session_id })
  end,
}
package.loaded["phenix_nvim.runtime"] = runtime
package.loaded["phenix_nvim.sessions"] = nil
session_title.reset()

local selected_items, selected_callback
local original_select = vim.ui.select
vim.ui.select = function(items, options, callback)
  selected_items, selected_callback = items, callback
  assert(options.prompt == "Phenix sessions")
end
local sessions = require("phenix_nvim.sessions")
local picked, pick_error
sessions.choose(function(value, error)
  picked, pick_error = value, error
end)
assert(vim.deep_equal(selected_items, { "session 1", "session 2" }))
selected_callback(nil)
assert(picked == nil and pick_error == nil and #resume_calls == 0)
sessions.choose(function(value, error)
  picked, pick_error = value, error
end)
selected_callback(selected_items[2])
assert(picked == "opaque-b" and pick_error == nil and resume_calls[1] == "opaque-b")

local notify_message
local original_notify = vim.notify
vim.notify = function(message) notify_message = message end
picked, pick_error = nil, nil
runtime.list_sessions = function(callback) callback({ sessions = {}, partial = true }) end
sessions.choose(function(value, error) picked, pick_error = value, error end)
assert(vim.deep_equal(selected_items, { "session 1", "session 2" }))
selected_callback(selected_items[1])
assert(picked == "opaque-a" and pick_error == nil and resume_calls[2] == "opaque-a")
notify_message = nil
runtime.list_sessions = function(callback) callback({ sessions = {} }) end
sessions.choose()
assert(notify_message == "No saved Phenix sessions")
vim.notify = original_notify
vim.ui.select = original_select

print("session titles and picker regressions passed")
