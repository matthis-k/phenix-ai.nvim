-- Real editor command, compose buffer, ACP executable, streamed output,
-- tool projection, and a durable replay from a fresh ACP process.
local frontend = require("phenix_nvim")
local runtime = require("phenix_nvim.runtime")
local sidebar = require("phenix_nvim.sidebar")
local compose = require("phenix_nvim.compose.buffer")
local transcript = require("phenix_nvim.transcript.model")
local function wait(label, predicate)
  assert(vim.wait(15000, predicate, 15), label .. ": " .. vim.inspect(runtime.status()))
end
if vim.env.PHENIX_FBP_TEST_BIN then
  frontend.setup({
    command = vim.env.PHENIX_FBP_TEST_BIN,
    args = { "acp-fake", "local", assert(vim.env.PHENIX_FBP_REVIEW_STATE) },
  })
else
  assert(require("phenix_nvim.config").get().command:match("/bin/phenix%-fbp%-review%-acp$"))
end
assert(vim.fn.exists(":Phenix") == 2, "missing installed editor command")
vim.cmd("Phenix new")
local surface
wait("compose window not ready", function()
  surface = sidebar.current_surface()
  return surface and surface.compose
end)
local buffer = compose.ensure(surface.compose)
local first, second = "Hello from Neovim.", "A second turn."
local function projection()
  local id = surface.session_id
  local session = id and runtime.session_state().sessions[id]
  return session and transcript.rebuild(session)
end
local function seen(prompt)
  local rendered = projection()
  if not rendered then return false end
  local users, response, tools = 0, false, 0
  for _, key in ipairs(rendered.order) do
    local node = rendered.nodes[key]
    if node.role == "user" and node.text == prompt then users = users + 1 end
    if node.role == "assistant" and node.text == "fake: " .. prompt .. prompt then response = true end
    if node.kind == "tool" then tools = tools + 1 end
  end
  return users == 1 and response and tools >= (prompt == second and 2 or 1)
end
for _, prompt in ipairs({ first, second }) do
  sidebar.focus_compose(surface)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { prompt })
  vim.cmd("Phenix send")
  wait("missing frontend transcript or tool output", function() return seen(prompt) end)
  wait("compose did not clear", function()
    return vim.deep_equal(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), { "" })
  end)
end
local id = assert(surface.session_id)
frontend.disconnect()
vim.cmd("Phenix session load " .. id)
wait("could not restore both turns without duplicating a user prompt", function()
  surface = sidebar.current_surface() or surface
  return surface.session_id == id and seen(first) and seen(second)
end)
if vim.env.PHENIX_FBP_TEST_SCREEN then
  local lines = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local visible = vim.api.nvim_win_get_buf(win)
    vim.list_extend(lines, vim.api.nvim_buf_get_lines(visible, 0, -1, false))
  end
  assert(vim.fn.writefile(lines, vim.env.PHENIX_FBP_TEST_SCREEN) == 0)
end
frontend.disconnect()
print("Phenix FBP preview: editor commands, tool output, two turns and durable reload passed")
