-- Exercise the actual FBP executable through the existing Lua client SDK.
-- No legacy runtime aliases, provider calls or editor-side tool execution.
local api = require("phenix_client")
local acp = require("phenix_client.acp")
local transcript = require("phenix_client.transcript")
local renderer = require("phenix_nvim.transcript.model")
local binary = assert(vim.env.PHENIX_FBP_BIN, "pinned FBP executable required")
local root = assert(vim.env.PHENIX_FBP_STATE, "private state root required")

local function receive(invoke, label)
  local done, value, failure = false, nil, nil
  invoke(function(v, e)
    assert(not done, label .. ": duplicate callback")
    done, value, failure = true, v, e
  end)
  assert(vim.wait(30000, function() return done end, 10), label .. ": timed out")
  assert(not failure, label .. ": " .. vim.inspect(failure))
  return assert(value, label .. ": missing result")
end

local function connect(profile, directory)
  local backend = acp.new({ command = binary, args = { "acp-fake", profile, directory } })
  local client = api.new(backend)
  local events, projection = {}, transcript.new()
  client:on("session.updated", function(event)
    events[#events + 1] = event
    projection:apply(event)
  end)
  local features = receive(function(cb) client:start(cb) end, "initialize")
  assert(features.session_operations.load == true)
  assert(features.management.models == false, "no invented model catalog")
  return client, backend, events, projection
end

local function close(client, backend)
  local job = assert(backend.job)
  client:close()
  assert(vim.fn.jobwait({ job }, 5000)[1] ~= -1, "ACP process did not exit")
end

local function text(events, id)
  local chunks = {}
  for _, event in ipairs(events) do
    if event.session_id == id and event.update.sessionUpdate == "agent_message_chunk" then
      chunks[#chunks + 1] = event.update.content.text
    end
  end
  return table.concat(chunks)
end

local function check_tools(events, id, expected)
  local pending, complete = {}, 0
  for _, event in ipairs(events) do
    if event.session_id == id then
      local update = event.update
      if update.sessionUpdate == "tool_call" then
        assert(not pending[update.toolCallId], "duplicate tool call")
        pending[update.toolCallId] = true
      elseif update.sessionUpdate == "tool_call_update" and update.status == "completed" then
        assert(pending[update.toolCallId], "unpaired tool completion")
        pending[update.toolCallId] = nil
        complete = complete + 1
      end
    end
  end
  assert(complete == expected and next(pending) == nil, "missing tool exchanges")
end

for _, profile in ipairs({ "local", "advanced" }) do
  local directory = root .. "/" .. profile
  assert(vim.fn.mkdir(directory, "p", 448) == 1)
  local client, backend, events = connect(profile, directory)
  local id = receive(function(cb) client:new_session(cb) end, "session/new").session_id
  assert(type(id) == "string" and id ~= "")
  for _, prompt in ipairs({ "ab", "cd" }) do
    local result = receive(function(cb) client:send(id, prompt, cb) end, "session/prompt")
    assert(result.stop_reason == "end_turn")
  end
  assert(text(events, id) == "fake: ababfake: cdcd", vim.inspect(events))
  check_tools(events, id, 2)
  close(client, backend)

  local restored, restored_backend, replay, projection = connect(profile, directory)
  local loaded = receive(function(cb) restored:load_session(id, cb) end, "session/load")
  assert(loaded.session_id == id)
  assert(text(replay, id) == "fake: ababfake: cdcd", vim.inspect(replay))
  check_tools(replay, id, 2)
  local model = assert(renderer.rebuild(assert(projection:session(id))))
  local users, tools = 0, 0
  for _, key in ipairs(model.order) do
    local node = model.nodes[key]
    if node.role == "user" then users = users + 1 end
    if node.kind == "tool" then tools = tools + 1 end
  end
  assert(users == 2 and tools == 2, "replayed rich transcript lost user/tool records")
  local result = receive(function(cb) restored:send(id, "ef", cb) end, "restored prompt")
  assert(result.stop_reason == "end_turn")
  assert(text(replay, id) == "fake: ababfake: cdcdfake: efef")
  check_tools(replay, id, 3)
  close(restored, restored_backend)
end

print("Pinned FBP ACP Lua client acceptance passed for P1 and P2 fixtures")
