-- ACP notifications must feed the existing rich transcript model unchanged.
local adapter = require("phenix_client.transcript").new()
local model = require("phenix_nvim.transcript.model")
local function update(id, kind, fields)
  fields.sessionUpdate = kind
  assert(adapter:apply({ type = "session.updated", session_id = id, update = fields }))
end
update("s1", "user_message_chunk", {
  messageId = "run-1:user",
  content = { type = "text", text = "hello" },
})
update("s1", "tool_call", {
  toolCallId = "call-1", title = "echo", status = "pending",
})
update("s1", "tool_call_update", {
  toolCallId = "call-1", status = "completed",
  content = { { type = "content", content = { type = "text", text = "HELLO" } } },
})
update("s1", "agent_message_chunk", {
  messageId = "run-1",
  content = { type = "text", text = "mock:" },
})
update("s1", "agent_message_chunk", {
  messageId = "run-1",
  content = { type = "text", text = "HELLO" },
})
local snapshot = adapter:session("s1")
assert(snapshot.session.session_id == "s1")
assert(snapshot.through_sequence == #snapshot.updates)
local projection, err = model.rebuild(snapshot)
assert(projection and not err, tostring(err))
local nodes = {}
for _, key in ipairs(projection.order) do
  nodes[#nodes + 1] = projection.nodes[key]
end
assert(nodes[1].kind == "message" and nodes[1].role == "user")
assert(nodes[1].text == "hello")
local has_tool, assistant = false, nil
for _, node in ipairs(nodes) do
  if node.kind == "tool" then
    assert(node.call_id == "call-1" and node.state == "completed")
    has_tool = true
  elseif node.kind == "message" and node.role == "assistant" then
    assistant = node
  end
end
assert(has_tool)
assert(assistant and assistant.text == "mock:HELLO")
update("s2", "user_message_chunk", {
  messageId = "run-1:user",
  content = { type = "text", text = "separate" },
})
assert(adapter:session("s1").through_sequence == 5)
assert(adapter:session("s2").through_sequence == 1)
local snapshot2 = adapter:session("s2")
assert(model.rebuild(snapshot2) ~= nil)
assert(not adapter:apply({ type = "session.updated", session_id = "s1",
  update = { sessionUpdate = "unknown", content = {type = "text", text="x"} } }))
assert(adapter:session("s1").through_sequence == 5)
for _, value in ipairs({ "one", "two" }) do
  update("standard-acp", "user_message_chunk", { content = { type = "text", text = value } })
  update("standard-acp", "agent_message_chunk", { content = { type = "text", text = "answer " } })
  update("standard-acp", "agent_message_chunk", { content = { type = "text", text = value } })
end
local standard = assert(model.rebuild(adapter:session("standard-acp")))
local hydrated = {}
for _, key in ipairs(standard.order) do
  local node = standard.nodes[key]
  hydrated[#hydrated + 1] = { node.role, node.text }
end
assert(vim.deep_equal(hydrated, {
  { "user", "one" }, { "assistant", "answer one" },
  { "user", "two" }, { "assistant", "answer two" },
}), vim.inspect(hydrated))
print("P1 ACP notifications project into existing rich transcript model")

-- Only the unmatched admission echo can be replaced. A later turn and its
-- assistant text must stay intact across a failed attempt and cold replay.
local function chunk(kind, value, meta)
  update("retry", kind .. "_message_chunk", { content = { type = "text", text = value }, _meta = meta })
end
assert(not adapter:interrupt("retry", 0, "missing"))
chunk("user", "greet")
local live = assert(model.rebuild(adapter:session("retry")))
assert(adapter:interrupt("retry", 0, "Turn failed."))
assert(model.sync(live, adapter:session("retry")))
assert(#live.order == 1 and live.nodes[live.order[1]].kind == "diagnostic")
chunk("user", "greet")
chunk("agent", "answer")
chunk("agent", "Interrupted turn 0\nPrompt: greet", { ["io.github.matthis-k.phenix-ai/recovery"] = true })
assert(model.sync(live, adapter:session("retry")))
assert(#live.order == 4 and live.nodes[live.order[2]].role == "user")
assert(live.nodes[live.order[3]].text == "answer")
assert(live.nodes[live.order[4]].kind == "diagnostic")
local before = adapter:sequence("retry")
chunk("user", "again")
chunk("agent", "partial")
assert(adapter:interrupt("retry", before, "Turn cancelled."))
local rebuilt = assert(model.rebuild(adapter:session("retry")))
assert(#rebuilt.order == 7 and rebuilt.nodes[rebuilt.order[6]].text == "partial")
assert(rebuilt.nodes[rebuilt.order[7]].message == "Turn cancelled.")
local buffer = require("phenix_nvim.transcript.buffer")
buffer.render_projection(rebuilt)
local lines = vim.api.nvim_buf_get_lines(buffer.ensure(), 0, -1, false)
assert(vim.tbl_contains(lines, "Prompt: greet") and vim.tbl_contains(lines, "answer"))
print("Interrupted attempts stay separate from completed and partial answers")
